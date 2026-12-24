import Foundation

/// How far a run is, or how it went. Counts and time only: this is what the screen and the log show.
struct HealthExportTally: Equatable, Sendable {
    var days = 0
    var totalDays = 0
    var written: [HealthExportKind: Int] = [:]
    var removed = 0
    /// Of those, asked for before by a run that was cut short.
    var again = 0
    var failed: Set<HealthExportKind> = []
    /// Days with a file that can't be read.
    var heldDays = 0
    /// Without the time spent waiting for a sync or while the app was away.
    var seconds = 0.0

    var writtenCount: Int { written.values.reduce(0, +) }
}

enum HealthExporter {
    /// Days worked out and stored together. A run that is cut short asks again for at most these.
    static let span = 7
    /// Entries per HealthKit call.
    static let saves = 500, deletes = 250

    /// Brings Apple Health in line with the store. `gate` waits until it may go on and says no when
    /// the run has to end. The error is what ended the run early.
    static func run(_ sources: [HealthExportSource], writer: any HealthKitWriting, gate: @escaping @Sendable () async -> Bool,
                    report: @escaping @Sendable (HealthExportTally) async -> Void) async -> (tally: HealthExportTally, error: (any Error)?) {
        var run = Run(writer: writer, gate: gate)
        do {
            try await run.pass()
            let work = try sources.map { (source: $0, days: try $0.survey()) }
            run.tally.totalDays = work.reduce(0) { $0 + $1.days.count }
            run.tally.heldDays = work.reduce(0) { $0 + $1.days.filter { $0.held != 0 }.count }
            for (source, days) in work {
                for chunk in chunks(days) {
                    try await run.pass()
                    try await run.export(chunk, of: source)
                    run.tally.days += chunk.count
                    await report(run.measured)
                }
            }
            return (run.measured, nil)
        } catch {
            return (run.measured, error)
        }
    }

    private static func chunks(_ days: [HealthExportSource.Day]) -> [[HealthExportSource.Day]] {
        var out: [[HealthExportSource.Day]] = []
        for day in days {
            if let first = out.last?.first, first.utcDay - day.utcDay < span { out[out.count - 1].append(day) } else { out.append([day]) }
        }
        return out
    }

    private struct Run {
        let writer: any HealthKitWriting
        let gate: @Sendable () async -> Bool
        var tally = HealthExportTally()
        private let clock = ContinuousClock()
        private let started = ContinuousClock.now
        private var waited = Duration.zero

        init(writer: any HealthKitWriting, gate: @escaping @Sendable () async -> Bool) {
            self.writer = writer
            self.gate = gate
        }

        var measured: HealthExportTally {
            var t = tally
            let time = (clock.now - started - waited).components
            t.seconds = Double(time.seconds) + Double(time.attoseconds) / 1e18
            return t
        }

        mutating func pass() async throws {
            let asked = clock.now
            let goOn = await gate()
            waited += clock.now - asked
            guard goOn else { throw CancellationError() }
        }

        mutating func export(_ days: [HealthExportSource.Day], of source: HealthExportSource) async throws {
            let prepared = try source.prepare(days)
            tally.again += prepared.again
            var entries = Dictionary(uniqueKeysWithValues: prepared.entries.map { ($0.key, $0) })
            var problem: (any Error)?
            // What is gone goes first, so that nothing covers the same time twice in between.
            kinds: for kind in HealthExportKind.allCases where source.kinds.contains(kind) && !tally.failed.contains(kind) {
                var old: [HealthExportEntry] = [], new: [HealthExportWrite] = []
                for change in prepared.changes {
                    switch change {
                    case .delete(let entry) where entry.kind == kind: old.append(entry)
                    case .save(let sample, let version) where sample.kind == kind: new.append(HealthExportWrite(sample: sample, version: version))
                    default: break
                    }
                }
                do {
                    for start in stride(from: 0, to: old.count, by: HealthExporter.deletes) {
                        try await pass()
                        let batch = old[start ..< min(start + HealthExporter.deletes, old.count)]
                        try await writer.delete(identifiers: batch.map(\.identifier), kind: kind)
                        for entry in batch { entries[entry.key]?.state = .deleted }
                        tally.removed += batch.count
                    }
                    for start in stride(from: 0, to: new.count, by: HealthExporter.saves) {
                        try await pass()
                        let batch = Array(new[start ..< min(start + HealthExporter.saves, new.count)])
                        try await writer.save(batch)
                        for write in batch { entries[write.sample.key]?.state = .saved }
                        tally.written[kind, default: 0] += batch.count
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled || error.stopsHealthExport {
                        problem = error
                        break kinds
                    }
                    // The other kinds have nothing to do with it; this one is tried again next time.
                    tally.failed.insert(kind)
                }
            }
            // Also when it was cut short: what arrived need not be asked for again.
            try source.settle(days, Array(entries.values), done: problem == nil ? source.kinds.subtracting(tally.failed) : [])
            if let problem { throw problem }
        }
    }
}
