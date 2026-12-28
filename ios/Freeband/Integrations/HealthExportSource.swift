import Foundation
import SwiftData

/// One band's stored days as Apple Health samples, and the ledger of what was written
/// (docs/APPLE-HEALTH.md). Every call opens its own context, so all of it runs off the main thread,
/// and only as many days are in memory as are asked for.
struct HealthExportSource: Sendable {
    let container: ModelContainer
    let bandID: UUID
    let namespace: UUID
    /// Nothing older is exported.
    let since: Date?
    let withImported: Bool
    let firstVersion: Int
    /// What may be written.
    let kinds: Set<HealthExportKind>

    /// One UTC day whose entries may not match the store.
    struct Day: Equatable, Sendable {
        let utcDay: Int
        let stamp: Int64
        /// Kinds left as they are, because a file for the day can't be read.
        let held: Int
    }

    enum Failure: Error { case ledger }

    /// Bump when the same rows yield other samples: every day is then looked at again.
    /// 2: a small rest of a day's steps is no longer spread over hours.
    /// 3: active calories by the minute, in place of one sample a day.
    private static let version = 3

    /// The kinds an activity file (type 0) says something about, by its subtype and detail type.
    private static func kinds(ofFile subtype: Int, _ detail: Int) -> [HealthExportKind] {
        switch (subtype, detail) {
        case (0, 0): [.steps, .heartRate, .oxygen]
        case (0, 1): [.steps, .activeEnergy, .restingHeartRate]
        case (3, _), (8, _): [.sleep, .heartRateVariability, .heartRate, .oxygen]
        case (6, _): [.heartRate, .oxygen]
        default: []
        }
    }

    // MARK: what changed

    private struct Local {
        var stamp: UInt64 = 0
        /// The band itself has something for the day.
        var own = false
    }

    /// The days to look at, newest first. Reads no values, only what tells whether a row changed.
    func survey() throws -> [Day] {
        let context = ModelContext(container)
        let id = bandID
        var local: [Int: Local] = [:]
        func add(_ day: Int, own: Bool, _ parts: [Int]) {
            local[day, default: Local()].stamp &+= Self.hash(parts)
            if own { local[day, default: Local()].own = true }
        }
        var minutes = FetchDescriptor<MinuteDay>(predicate: #Predicate { $0.bandID == id })
        minutes.propertiesToFetch = [\.dayIndex, \.sourceFileIDs, \.updatedAt]
        for r in try context.fetch(minutes) { add(r.dayIndex, own: !r.isImported, [1, Self.ms(r.updatedAt)]) }
        var summaries = FetchDescriptor<DaySummary>(predicate: #Predicate { $0.bandID == id })
        summaries.propertiesToFetch = [\.dayIndex, \.sourceFileID, \.updatedAt]
        for r in try context.fetch(summaries) { add(r.dayIndex, own: !ImportSource.isImported(r.sourceFileID), [2, Self.ms(r.updatedAt)]) }
        var sleeps = FetchDescriptor<SleepRecord>(predicate: #Predicate { $0.bandID == id })
        sleeps.propertiesToFetch = [\.dayIndex, \.sourceFileID, \.updatedAt, \.isPrimary]
        for r in try context.fetch(sleeps) {
            add(r.dayIndex, own: !ImportSource.isImported(r.sourceFileID), [3, Self.ms(r.updatedAt), r.isPrimary ? 1 : 0])
        }
        for r in try context.fetch(FetchDescriptor<ManualReading>(predicate: #Predicate { $0.bandID == id })) where Self.kind(of: r) != nil {
            add(r.dayIndex, own: !ImportSource.isImported(r.sourceFileID), [4, Self.ms(r.ts), r.value, Int(Self.kind(of: r)?.code ?? 0)])
        }
        for r in try context.fetch(FetchDescriptor<Sample>(predicate: #Predicate { $0.bandID == id && $0.kind == "live" }))
        where ValidRange.hr(r.heartRate) != nil {
            add(DayKey.current(r.ts).index, own: true, [5, Self.ms(r.ts), r.heartRate])
        }

        // A file that can't be read says nothing about its day, or the one before and after it.
        var held: [Int: Int] = [:]
        let parsed = ParseStatus.parsed.rawValue
        let unreadable = [ParseStatus.pending, .error, .crc].map(\.rawValue)
        for blob in try context.fetch(FetchDescriptor<ActivityBlob>(predicate: #Predicate { $0.bandID == id && $0.type == 0 && $0.parseStatus != parsed }))
        where unreadable.contains(blob.parseStatus) {
            let day = HealthExportEntry.utcDay(blob.ts)
            for d in day - 1 ... day + 1 { held[d, default: 0] |= HealthExportKind.mask(Self.kinds(ofFile: blob.subtype, blob.detailType)) }
        }

        let ns = namespace
        var rows = FetchDescriptor<HealthExportDay>(predicate: #Predicate { $0.namespace == ns })
        rows.propertiesToFetch = [\.utcDay, \.stamp, \.kinds]
        var ledger: [Int: (stamp: Int64, kinds: Int)] = [:]
        for r in try context.fetch(rows) { ledger[r.utcDay] = (r.stamp, r.kinds) }

        // A local day lies in at most two UTC days, and a night starts up to a day earlier.
        var wanted = Set<Int>()
        for (day, l) in local where l.own || withImported { wanted.formUnion(day - 2 ... day + 1) }
        let first = since.map(HealthExportEntry.utcDay) ?? Int.min
        let mask = HealthExportKind.mask(kinds)
        return wanted.filter { $0 >= first }.sorted(by: >).compactMap { utc in
            var parts = [Self.version, held[utc] ?? 0, since.map(Self.ms) ?? 0]
            for d in utc - 1 ... utc + 2 {
                if let l = local[d], l.own || withImported { parts += [d - utc, Int(Int64(bitPattern: l.stamp))] }
            }
            let stamp = Int64(bitPattern: Self.hash(parts))
            if let row = ledger[utc], row.stamp == stamp, row.kinds & mask == mask { return nil }
            return Day(utcDay: utc, stamp: stamp, held: held[utc] ?? 0)
        }
    }

    private static func ms(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

    /// Swift's own hashes differ from launch to launch.
    private static func hash(_ parts: [Int]) -> UInt64 {
        var h: UInt64 = 0x9E37_79B9_7F4A_7C15
        for part in parts {
            h = (h ^ UInt64(bitPattern: Int64(part))) &* 0xBF58_476D_1CE4_E5B9
            h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
            h ^= h >> 31
        }
        return h
    }

    // MARK: the ledger

    struct Prepared: Sendable {
        let entries: [HealthExportEntry]
        let changes: [HealthExportChange]
        /// Asked for before, without knowing whether it arrived.
        let again: Int
    }

    /// Works out the changes for these days and stores them as asked for, before any is made: a run
    /// that is cut short then knows what to ask for again.
    func prepare(_ days: [Day]) throws -> Prepared {
        let context = ModelContext(container)
        var active: [HealthExportEntry] = [], rest: [HealthExportEntry] = []
        let rows = try ledger(days, context)
        for day in days {
            guard let entries = try rows[day.utcDay].map({ row -> [HealthExportEntry] in
                guard let e = HealthExportEntry.unpack(row.entries, namespace: namespace, utcDay: day.utcDay) else { throw Failure.ledger }
                return e
            }) else { continue }
            for entry in entries { if writes(entry.kind, day) { active.append(entry) } else { rest.append(entry) } }
        }
        let found = try samples(days, context)
        let plan = try HealthExportPlanner.reconcile(samples: found.samples, entries: active, scopes: found.scopes, firstVersion: firstVersion)
        let all = rest + plan.entries
        if !plan.changes.isEmpty { try store(all, days, done: [], context) }
        let open = Set(active.filter { $0.state == .savePending || $0.state == .deletePending }.map(\.key))
        let again = plan.changes.filter {
            switch $0 {
            case .save(let sample, _): open.contains(sample.key)
            case .delete(let entry): open.contains(entry.key)
            }
        }.count
        return Prepared(entries: all, changes: plan.changes, again: again)
    }

    /// Stores what became of the changes. `done`: the kinds that need no other look until the days change.
    func settle(_ days: [Day], _ entries: [HealthExportEntry], done: Set<HealthExportKind>) throws {
        try store(entries, days, done: done, ModelContext(container))
    }

    private func writes(_ kind: HealthExportKind, _ day: Day) -> Bool {
        kinds.contains(kind) && day.held & HealthExportKind.mask([kind]) == 0
    }

    private func ledger(_ days: [Day], _ context: ModelContext) throws -> [Int: HealthExportDay] {
        guard let first = days.map(\.utcDay).min(), let last = days.map(\.utcDay).max() else { return [:] }
        let ns = namespace
        let rows = try context.fetch(FetchDescriptor<HealthExportDay>(
            predicate: #Predicate { $0.namespace == ns && $0.utcDay >= first && $0.utcDay <= last }))
        return Dictionary(rows.map { ($0.utcDay, $0) }) { a, _ in a }
    }

    private func store(_ entries: [HealthExportEntry], _ days: [Day], done: Set<HealthExportKind>, _ context: ModelContext) throws {
        let rows = try ledger(days, context)
        let byDay = Dictionary(grouping: entries) { HealthExportEntry.utcDay($0.start) }
        for day in days {
            let row = rows[day.utcDay] ?? HealthExportDay(namespace: namespace, utcDay: day.utcDay)
            if rows[day.utcDay] == nil { context.insert(row) }
            row.entries = HealthExportEntry.pack(byDay[day.utcDay] ?? [])
            row.stamp = day.stamp
            row.kinds = HealthExportKind.mask(done)
        }
        try context.save()
    }

    // MARK: samples

    private static func kind(of r: ManualReading) -> HealthExportKind? {
        switch r.kind {
        case "heart_rate" where ValidRange.hr(r.value) != nil: .heartRate
        case "spo2" where ValidRange.spo2(r.value) != nil: .oxygen
        default: nil
        }
    }

    /// What should be in Apple Health on these UTC days, and where everything else has to go.
    private func samples(_ days: [Day], _ context: ModelContext) throws -> (samples: [HealthExportSample], scopes: [HealthExportScope]) {
        guard let first = days.map(\.utcDay).min(), let last = days.map(\.utcDay).max() else { return ([], []) }
        let id = bandID, ns = namespace
        let lo = first - 1, hi = last + 2
        let from = DayKey(index: lo).start(offsetMinutes: 0), to = DayKey(index: hi).start(offsetMinutes: 0)

        let minutes = Dictionary(try context.fetch(FetchDescriptor<MinuteDay>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })).map { ($0.dayIndex, $0) }) { a, _ in a }
        // The newest file of a day has its last total.
        let summaries = Dictionary(try context.fetch(FetchDescriptor<DaySummary>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })).map { ($0.dayIndex, $0) }) {
                $0.updatedAt >= $1.updatedAt ? $0 : $1
            }
        let sleeps = Dictionary(grouping: try context.fetch(FetchDescriptor<SleepRecord>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let readings = Dictionary(grouping: try context.fetch(FetchDescriptor<ManualReading>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })), by: \.dayIndex)
        let imports = Dictionary(try context.fetch(FetchDescriptor<ImportedDay>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })).map { ($0.dayIndex, $0) }) { a, _ in a }
        let live = try context.fetch(FetchDescriptor<Sample>(
            predicate: #Predicate { $0.bandID == id && $0.kind == "live" && $0.ts >= from && $0.ts < to }, sortBy: [SortDescriptor(\.ts)]))
            .filter { ValidRange.hr($0.heartRate) != nil }
        let liveDays = Set(live.map { DayKey.current($0.ts).index })
        let files = Array(Set(summaries.values.map(\.sourceFileID)))
        let fetched = Dictionary(try context.fetch(FetchDescriptor<ActivityBlob>(
            predicate: #Predicate { $0.bandID == id && files.contains($0.fileID) })).map { ($0.fileID, $0.fetchedAt) }) { a, _ in a }

        var out: [HealthExportSample] = []
        var keys = Set<HealthExportEntry.Key>()
        var scopes: [HealthExportScope] = []
        var taken: [HealthExportKind: Set<Int64>] = [:]
        func add(_ sample: HealthExportSample) { if keys.insert(sample.key).inserted { out.append(sample) } }
        /// One reading a minute; the first source that has one wins.
        func add(reading kind: HealthExportKind, _ time: Date, _ value: Int) {
            guard taken[kind, default: []].insert(HealthExportEntry.minute(time)).inserted else { return }
            add(.init(namespace: ns, kind: kind, start: time, end: time, value: value))
        }
        func own(_ kinds: [HealthExportKind], _ start: Date, _ day: Int, _ offset: Int) {
            let end = DayKey(index: day + 1).start(offsetMinutes: offset)
            for kind in kinds { scopes.append(.init(kind: kind, start: max(start, since ?? .distantPast), end: end)) }
        }

        /// Whether the band itself has something for the day.
        func isOwn(_ day: Int) -> Bool {
            if liveDays.contains(day) { return true }
            if let row = minutes[day], !row.isImported { return true }
            if let row = summaries[day], !ImportSource.isImported(row.sourceFileID) { return true }
            if let rows = sleeps[day], rows.contains(where: { !ImportSource.isImported($0.sourceFileID) }) { return true }
            guard let rows = readings[day] else { return false }
            return rows.contains { Self.kind(of: $0) != nil && !ImportSource.isImported($0.sourceFileID) }
        }
        let exported = (lo ... hi).filter { withImported || isOwn($0) }
        for day in exported {
            let row = minutes[day], total = summaries[day]
            let series = row.flatMap { Self.isTimed($0, imports[day]) ? $0.series : nil }
            if let series { for s in HealthExportMapping.readings(series, namespace: ns) { add(reading: s.kind, s.start, s.value) } }
            if let row { own([.heartRate, .oxygen], row.dayKey.start(offsetMinutes: row.tzOffsetMinutes), day, row.tzOffsetMinutes) }
            if let offset = series?.tzOffsetMinutes ?? total?.tzOffsetMinutes ?? row?.tzOffsetMinutes {
                let key = DayKey(index: day)
                let start = key.start(offsetMinutes: offset), end = Self.end(key, offset)
                let read = total.map { fetched[$0.sourceFileID] ?? imports[day]?.importedAt ?? $0.updatedAt } ?? end
                for s in HealthExportMapping.steps(series, total: total?.steps, start: start, end: min(end, read), namespace: ns) { add(s) }
                for s in HealthExportMapping.activeEnergy(series, total: total?.activeCalories, start: start, end: min(end, read),
                                                          namespace: ns) { add(s) }
                own([.steps, .activeEnergy], start, day, offset)
            }
            if let total {
                let key = DayKey(index: day)
                let start = key.start(offsetMinutes: total.tzOffsetMinutes), end = Self.end(key, total.tzOffsetMinutes)
                let until = min(end, fetched[total.sourceFileID] ?? imports[day]?.importedAt ?? total.updatedAt)
                if until.timeIntervalSince(start) >= 1, let rate = ValidRange.hr(total.hrResting) {
                    add(.init(namespace: ns, kind: .restingHeartRate, start: start, end: until, value: rate))
                }
                own([.restingHeartRate], start, day, total.tzOffsetMinutes)
            }
        }
        for day in exported {
            for r in (readings[day] ?? []).sorted(by: { $0.ts < $1.ts }) {
                if let kind = Self.kind(of: r) { add(reading: kind, r.ts, r.value) }
            }
        }
        let nights = exported.flatMap { sleeps[$0] ?? [] }.filter(\.isPrimary).sorted { $0.bedTime < $1.bedTime }
        let beats = kinds.contains(.heartRateVariability) && nights.contains(where: \.hasRR) ? try context.fetch(FetchDescriptor<SleepRR>(
            predicate: #Predicate { $0.bandID == id && $0.dayIndex >= lo && $0.dayIndex <= hi })) : []
        var asleepUntil = Date.distantPast
        for night in nights {
            let bed = night.bedTime, wake = night.wakeTime
            for s in HealthExportMapping.sleep(StageSegment.unpack(night.stageTimeline), bed: bed, wake: wake, namespace: ns) where s.start >= asleepUntil {
                add(s)
                asleepUntil = s.end
            }
            if let rr = beats.first(where: { $0.sourceFileID == night.sourceFileID && $0.bedTime == bed }) {
                for s in HealthExportMapping.variability(rr.segments, bed: bed, wake: wake, namespace: ns) { add(s) }
            }
            for (kind, start, interval, values) in [(HealthExportKind.heartRate, night.hrStart, night.hrIntervalSeconds, night.hrValues),
                                                    (.oxygen, night.spo2Start, night.spo2IntervalSeconds, night.spo2Values)] {
                guard let start, interval > 0 else { continue }
                for (n, byte) in values.enumerated() {
                    let time = start.addingTimeInterval(TimeInterval(n * interval)), value = Int(byte)
                    guard time >= bed, time < wake,
                          kind == .heartRate ? ValidRange.hr(value) != nil : ValidRange.spo2(value) != nil else { continue }
                    add(reading: kind, time, value)
                }
            }
        }
        // A night starts on the day before the one it belongs to.
        for (day, rows) in Dictionary(grouping: nights, by: \.dayIndex) {
            let offset = rows[0].tzOffsetMinutes
            let evening = DayKey(index: day).start(offsetMinutes: offset).addingTimeInterval(-6 * 3600)
            own([.sleep, .heartRateVariability], min(rows.map(\.bedTime).min() ?? evening, evening), day, offset)
        }
        // Live readings can be seconds apart; each counts, unless the band's records have the minute.
        for r in live where !(taken[.heartRate]?.contains(HealthExportEntry.minute(r.ts)) ?? false) {
            add(.init(namespace: ns, kind: .heartRate, start: r.ts, end: r.ts, value: r.heartRate))
        }

        let wanted = Dictionary(uniqueKeysWithValues: days.map { ($0.utcDay, $0) })
        return (out.filter { s in
            guard let day = wanted[HealthExportEntry.utcDay(s.start)], writes(s.kind, day) else { return false }
            return s.start >= since ?? .distantPast
        }, scopes)
    }

    /// A second short of the whole day: Apple advises against samples of 24 hours or more.
    private static func end(_ day: DayKey, _ offset: Int) -> Date { day.start(offsetMinutes: offset).addingTimeInterval(86_399) }

    /// Whether the time of every minute is certain: a day has one UTC offset, so files written with
    /// another (a flight) leave some of its minutes hours off.
    private static func isTimed(_ row: MinuteDay, _ imported: ImportedDay?) -> Bool {
        row.sourceFileIDs.allSatisfy { id in
            if ImportSource.isImported(id) { return row.isImported || imported?.tzOffsetMinutes == row.tzOffsetMinutes }
            guard let quarters = UInt8(id.dropFirst(8).prefix(2), radix: 16) else { return false }
            return Int(Int8(bitPattern: quarters)) * 15 == row.tzOffsetMinutes && IngestMapper.fileOrder(id) % 60 == 0
        }
    }

    // MARK: every band's ledger

    /// How many entries should be in Apple Health, and the days they are on.
    static func written(_ container: ModelContainer) throws -> (count: Int, days: ClosedRange<Int>?) {
        let rows = try ModelContext(container).fetch(FetchDescriptor<HealthExportDay>(sortBy: [SortDescriptor(\.utcDay)]))
        var count = 0
        for row in rows {
            count += HealthExportEntry.unpack(row.entries, namespace: row.namespace, utcDay: row.utcDay)?.filter(\.isThere).count ?? 0
        }
        guard let first = rows.first, let last = rows.last else { return (count, nil) }
        return (count, first.utcDay ... last.utcDay)
    }

    static func forget(_ container: ModelContainer) throws {
        let context = ModelContext(container)
        try context.delete(model: HealthExportDay.self)
        try context.save()
    }
}
