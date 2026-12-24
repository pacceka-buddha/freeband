import Foundation

// What to write to Apple Health and what to take out again, worked out from what the store has now
// and what was written before. No HealthKit calls and no store in here (ios/tests/health-export).

/// The ledger stores a kind by its place in this list: add new ones at the end.
enum HealthExportKind: String, Codable, CaseIterable, Sendable {
    case steps, activeEnergy, heartRate, restingHeartRate, heartRateVariability, oxygen, sleep

    var code: UInt8 { UInt8(Self.allCases.firstIndex(of: self) ?? 0) }

    init?(code: UInt8) {
        guard Self.allCases.indices.contains(Int(code)) else { return nil }
        self = Self.allCases[Int(code)]
    }

    static func mask(_ kinds: some Sequence<HealthExportKind>) -> Int { kinds.reduce(0) { $0 | 1 << Int($1.code) } }
}

struct HealthExportSample: Equatable, Sendable {
    let namespace: UUID
    let kind: HealthExportKind
    let start: Date
    let end: Date
    /// Count, kilocalories, beats per minute, percent, rounded SDNN milliseconds, or a Freeband StageKind raw value for sleep.
    let value: Int

    /// Whole seconds: what tells two samples of a kind apart, and what the ledger keeps.
    init(namespace: UUID, kind: HealthExportKind, start: Date, end: Date, value: Int) {
        self.namespace = namespace
        self.kind = kind
        self.start = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded())
        self.end = Date(timeIntervalSince1970: end.timeIntervalSince1970.rounded())
        self.value = value
    }

    var key: HealthExportEntry.Key { .init(namespace: namespace, kind: kind, start: start) }

    /// The namespace is random; neither a MAC address nor a local SwiftData ID leaves the app.
    var identifier: String { Self.identifier(namespace, kind, start) }

    static func identifier(_ namespace: UUID, _ kind: HealthExportKind, _ start: Date) -> String {
        "\(prefix(namespace))\(kind.rawValue).\(Int64(start.timeIntervalSince1970))"
    }

    static func prefix(_ namespace: UUID) -> String { "freeband.v1.\(namespace.uuidString.lowercased())." }
}

/// What the ledger knows of one entry in Apple Health.
struct HealthExportEntry: Equatable, Sendable {
    struct Key: Hashable, Comparable, Sendable {
        let namespace: UUID
        let kind: HealthExportKind
        let start: Date

        static func < (a: Key, b: Key) -> Bool {
            if a.kind != b.kind { return a.kind.code < b.kind.code }
            return a.start == b.start ? a.namespace.uuidString < b.namespace.uuidString : a.start < b.start
        }
    }

    let namespace: UUID
    let kind: HealthExportKind
    let start: Date
    var end: Date
    var value: Int
    var version: Int
    var state: State

    /// Pending: asked for, and not known whether HealthKit did it.
    enum State: UInt8, Sendable { case savePending = 0, saved, deletePending, deleted }

    var key: Key { Key(namespace: namespace, kind: kind, start: start) }
    var identifier: String { HealthExportSample.identifier(namespace, kind, start) }
    var isThere: Bool { state != .deleted }

    static func minute(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 / 60).rounded(.down)) }

    // MARK: the ledger's bytes

    /// 18 bytes per entry, little-endian: kind u8 | state u8 | seconds into the UTC day u32 |
    /// length in seconds u32 | value i32 | version u32.
    static func pack(_ entries: [HealthExportEntry]) -> Data {
        var out = Data(capacity: entries.count * 18)
        for e in entries {
            let second = Int64(e.start.timeIntervalSince1970)
            out.append(e.kind.code)
            out.append(e.state.rawValue)
            Packed.appendLE(UInt32(clamping: second - Int64(utcDay(e.start)) * 86_400), to: &out)
            Packed.appendLE(UInt32(clamping: Int64(e.end.timeIntervalSince1970) - second), to: &out)
            Packed.appendLE(Int32(clamping: e.value), to: &out)
            Packed.appendLE(UInt32(clamping: e.version), to: &out)
        }
        return out
    }

    /// Nil when the bytes are not a ledger's.
    static func unpack(_ data: Data, namespace: UUID, utcDay: Int) -> [HealthExportEntry]? {
        let b = [UInt8](data)
        guard b.count % 18 == 0 else { return nil }
        var out: [HealthExportEntry] = []
        out.reserveCapacity(b.count / 18)
        for i in stride(from: 0, to: b.count, by: 18) {
            guard let kind = HealthExportKind(code: b[i]), let state = State(rawValue: b[i + 1]),
                  let second = Packed.readLE(UInt32.self, b, at: i + 2), let length = Packed.readLE(UInt32.self, b, at: i + 6),
                  let value = Packed.readLE(Int32.self, b, at: i + 10), let version = Packed.readLE(UInt32.self, b, at: i + 14) else { return nil }
            let start = Date(timeIntervalSince1970: TimeInterval(utcDay * 86_400 + Int(second)))
            out.append(HealthExportEntry(namespace: namespace, kind: kind, start: start, end: start.addingTimeInterval(TimeInterval(length)),
                                         value: Int(value), version: Int(version), state: state))
        }
        return out
    }

    static func utcDay(_ date: Date) -> Int { DayKey(date: date, offsetMinutes: 0).index }
}

/// A stretch of time whose sources were all read: what is in the ledger there and no longer in the
/// sources has to go. Outside of one nothing is ever removed.
struct HealthExportScope {
    let kind: HealthExportKind
    let start: Date
    let end: Date

    func contains(_ kind: HealthExportKind, _ time: Date) -> Bool { self.kind == kind && start <= time && time < end }
}

enum HealthExportChange: Equatable {
    case save(HealthExportSample, version: Int)
    case delete(HealthExportEntry)
}

enum HealthExportPlanner {
    enum PlanError: Error { case duplicateIdentifier, versionOverflow }

    /// The ledger as it has to be stored before any of the changes is made, and the changes. An
    /// entry whose last change is not known to have arrived is asked for again with the same
    /// version, which HealthKit takes for the same entry. `firstVersion`: of entries that are new.
    static func reconcile(samples: [HealthExportSample], entries: [HealthExportEntry], scopes: [HealthExportScope],
                          firstVersion: Int = 1) throws -> (entries: [HealthExportEntry], changes: [HealthExportChange]) {
        var byKey: [HealthExportEntry.Key: HealthExportEntry] = [:]
        for entry in entries where byKey.updateValue(entry, forKey: entry.key) != nil { throw PlanError.duplicateIdentifier }
        var changes: [HealthExportChange] = []
        var wanted = Set<HealthExportEntry.Key>()
        for sample in samples.sorted(by: { $0.start < $1.start }) {
            let key = sample.key
            guard wanted.insert(key).inserted else { throw PlanError.duplicateIdentifier }
            guard var entry = byKey[key] else {
                byKey[key] = HealthExportEntry(namespace: sample.namespace, kind: sample.kind, start: sample.start, end: sample.end,
                                               value: sample.value, version: firstVersion, state: .savePending)
                changes.append(.save(sample, version: firstVersion))
                continue
            }
            if entry.end != sample.end || entry.value != sample.value || entry.state == .deleted || entry.state == .deletePending {
                guard entry.version < Int(UInt32.max) else { throw PlanError.versionOverflow }
                entry.version = max(entry.version + 1, firstVersion)
                entry.end = sample.end
                entry.value = sample.value
                entry.state = .savePending
            }
            if entry.state == .savePending { changes.append(.save(sample, version: entry.version)) }
            byKey[key] = entry
        }
        for entry in entries where entry.isThere && !wanted.contains(entry.key) {
            // A removal that was cut short is asked for again wherever it is.
            guard entry.state == .deletePending || scopes.contains(where: { $0.contains(entry.kind, entry.start) }) else { continue }
            var gone = entry
            gone.state = .deletePending
            byKey[entry.key] = gone
            changes.append(.delete(gone))
        }
        return (byKey.values.sorted { $0.key < $1.key }, changes)
    }
}
