import Foundation
import HealthKit
import SwiftData

/// One run of the export, kept for the screen and the log.
struct HealthExportRun: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case first, again
        /// Goes on where one was cut short.
        case resumed
    }

    enum Outcome: String, Codable, Sendable {
        case running, finished
        /// Some kinds could not be written.
        case partly
        case stopped, failed
    }

    var kind: Kind
    var started: Date
    var outcome = Outcome.running
    var seconds = 0.0
    var days = 0
    /// By HealthExportKind raw value.
    var written: [String: Int] = [:]
    var removed = 0
    /// Of all of them, asked for before by a run that was cut short.
    var again = 0
    var heldDays = 0

    var writtenCount: Int { written.values.reduce(0, +) }

    mutating func update(_ t: HealthExportTally) {
        seconds = t.seconds
        days = t.days
        written = Dictionary(uniqueKeysWithValues: t.written.map { ($0.key.rawValue, $0.value) })
        removed = t.removed
        again = t.again
        heldDays = t.heldDays
    }
}

/// What Apple Health has from this app, next to what the app says it wrote.
struct HealthExportCheck: Equatable, Sendable {
    var found = 0
    /// Entries whose identifier is there more than once.
    var twice = 0
    /// Entries from an earlier installation, or a band that was removed.
    var others = 0
    var expected = 0
}

/// Export to Apple Health (docs/APPLE-HEALTH.md): when it runs, and what the screen shows of it.
/// The work itself is HealthExporter's, off the main thread and one run at a time.
@MainActor
final class HealthExportService: ObservableObject {
    enum Access { case ready, demo, noHealthApp, notSigned }

    enum Problem: Equatable { case nothingAllowed, refused, unavailable, failed, removal, check }

    @Published private(set) var enabled = false
    @Published private(set) var withImported = false
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var permissions: [HealthExportKind: HKAuthorizationStatus] = [:]
    /// The newest last.
    @Published private(set) var runs: [HealthExportRun] = []
    /// The run that is on, once it knows what there is to do.
    @Published private(set) var progress: HealthExportTally?
    @Published private(set) var isWaiting = false
    @Published private(set) var problem: Problem?
    /// Removing or checking, 0 to 1.
    @Published private(set) var otherWork: Double?
    @Published private(set) var lastCheck: HealthExportCheck?
    /// iOS said so when asked for access.
    @Published private var turnedAway = false

    /// A sync is on, or the store is being filled: what is there now isn't all of it.
    var isBusy: () -> Bool = { false }
    /// Counts and times only.
    var log: (String) -> Void = { _ in }

    private let context: ModelContext
    private let writer: any HealthKitWriting
    private let demo: Bool
    private let signed: Bool
    private var everEnabled = false
    private var task: Task<Void, Never>?
    private var wanted = false
    private var asked = false
    /// Until the app is in front: a long export would use up the seconds a background sync gets.
    private var paused = true

    static let keptRuns = 10

    init(context: ModelContext, demo: Bool, writer: any HealthKitWriting = HealthKitWriter(), signed: Bool = SignedCopy.usesHealth) {
        self.context = context
        self.writer = writer
        self.demo = demo
        self.signed = signed
        guard let s = try? context.fetch(FetchDescriptor<HealthExportSettings>()).first else { return }
        enabled = s.enabled
        everEnabled = s.everEnabled
        withImported = s.withImported
        lastSuccess = s.lastSuccess
        runs = (try? JSONDecoder().decode([HealthExportRun].self, from: s.runs)) ?? []
        // The app was closed in the middle of it.
        if let last = runs.indices.last, runs[last].outcome == .running { runs[last].outcome = .stopped }
    }

    var access: Access {
        if demo { return .demo }
        if !writer.available { return .noHealthApp }
        return signed && !turnedAway ? .ready : .notSigned
    }

    var isRunning: Bool { task != nil }
    /// There may be entries of this app in Apple Health.
    var hasWritten: Bool { everEnabled }

    private func change(_ edit: (HealthExportSettings) -> Void) {
        guard let settings = try? HealthExportSettings.current(context) else { return }
        edit(settings)
        try? context.save()
    }

    func refresh() {
        guard access == .ready else { return permissions = [:] }
        permissions = Dictionary(uniqueKeysWithValues: HealthExportKind.allCases.map { ($0, writer.status(for: $0)) })
    }

    // MARK: switches

    /// Asks for write access, then exports.
    func enable() async {
        guard access == .ready else { return }
        problem = nil
        do {
            try await writer.requestAuthorization()
        } catch {
            if error.isMissingHealthEntitlement {
                turnedAway = true
                log("apple health: this copy isn't signed for it")
            } else {
                problem = .refused
            }
            return
        }
        change {
            $0.enabled = true
            $0.everEnabled = true
        }
        enabled = true
        everEnabled = true
        schedule(asked: true)
    }

    /// What is in Apple Health stays; turned on again, the export goes on from there.
    func disable() {
        change { $0.enabled = false }
        enabled = false
        stop()
    }

    func setWithImported(_ on: Bool) {
        change { $0.withImported = on }
        withImported = on
        schedule(asked: true)
    }

    // MARK: when it runs

    /// The app is in front.
    func resume() {
        paused = false
        schedule()
    }

    /// The app is leaving the screen. The entries on their way still arrive; the rest waits.
    func pause() { paused = true }

    /// Ends the run that is on. What it wrote is remembered.
    func stop() {
        wanted = false
        task?.cancel()
    }

    /// Something may have changed in the store. A run that is on goes on, and looks again after it.
    /// `asked`: by the user, who then wants to see that nothing was left to do.
    func schedule(asked: Bool = false) {
        guard enabled, access == .ready else { return }
        wanted = true
        if asked { self.asked = true }
        guard task == nil, !paused else { return }
        problem = nil
        task = Task { [weak self] in
            while let self, self.wanted, !Task.isCancelled {
                self.wanted = false
                await self.run()
            }
            self?.finishTask()
        }
    }

    private func finishTask() {
        task = nil
        progress = nil
        isWaiting = false
        if wanted { schedule() }
    }

    private func mayGoOn() async -> Bool {
        while !Task.isCancelled, paused || isBusy() {
            if !isWaiting { isWaiting = true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if isWaiting { isWaiting = false }
        return !Task.isCancelled
    }

    private func run() async {
        guard await mayGoOn() else { return }
        refresh()
        let kinds = Set(HealthExportKind.allCases.filter { permissions[$0] == .sharingAuthorized })
        guard !kinds.isEmpty else { return problem = .nothingAllowed }
        guard let settings = try? HealthExportSettings.current(context), let bands = try? context.fetch(FetchDescriptor<Band>()) else { return problem = .failed }
        for band in bands where band.healthExportNamespace == nil {
            band.healthExportNamespace = UUID()
            if band.healthExportSince == nil { band.healthExportSince = settings.suppressBefore }
        }
        do { try context.save() } catch { return problem = .failed }
        let sources = bands.compactMap { band in
            band.healthExportNamespace.map {
                HealthExportSource(container: context.container, bandID: band.id, namespace: $0, since: band.healthExportSince,
                                   withImported: withImported, firstVersion: settings.firstVersion, kinds: kinds)
            }
        }

        let kind: HealthExportRun.Kind = switch runs.last?.outcome {
        case nil: .first
        case .finished: .again
        default: .resumed
        }
        var record = HealthExportRun(kind: kind, started: Date())
        let show = asked
        asked = false
        let writer = writer, new = record
        let gate: @Sendable () async -> Bool = { [weak self] in await self?.mayGoOn() ?? false }
        let report: @Sendable (HealthExportTally) async -> Void = { [weak self] tally in await self?.step(new, tally) }
        let work = Task.detached(priority: .utility) { await HealthExporter.run(sources, writer: writer, gate: gate, report: report) }
        let (tally, error) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }

        record.update(tally)
        switch error {
        case nil: record.outcome = tally.failed.isEmpty ? .finished : .partly
        case is CancellationError: record.outcome = .stopped
        case let error?:
            record.outcome = .failed
            problem = error.stopsHealthExport ? .unavailable : .failed
        }
        // Coming to the front with nothing new is no news.
        if tally.totalDays > 0 || show {
            keep(record)
            log(Self.line(record))
        }
        if record.outcome == .finished {
            lastSuccess = Date()
            change { $0.lastSuccess = lastSuccess }
        }
    }

    /// After every few days: should the app be closed now, the next run knows of this one.
    private func step(_ record: HealthExportRun, _ tally: HealthExportTally) {
        guard enabled else { return }
        progress = tally
        var record = record
        record.update(tally)
        keep(record)
    }

    private func keep(_ record: HealthExportRun) {
        if runs.last?.started == record.started { runs.removeLast() }
        runs = runs.suffix(Self.keptRuns - 1) + [record]
        change { $0.runs = (try? JSONEncoder().encode(runs)) ?? Data() }
    }

    /// For the log: how much and how long, never what.
    static func line(_ r: HealthExportRun) -> String {
        let kinds = HealthExportKind.allCases.compactMap { kind in r.written[kind.rawValue].map { "\(kind.rawValue) \($0)" } }
        return String(format: "apple health: %@ export %@, %d days, %d written, %d removed, %d of them asked for again, %.1f s",
                      r.kind.rawValue, r.outcome.rawValue, r.days, r.writtenCount, r.removed, r.again, r.seconds)
            + (kinds.isEmpty ? "" : " (\(kinds.joined(separator: ", ")))")
            + (r.heldDays > 0 ? ", \(r.heldDays) days wait for a file that can't be read" : "")
    }

    // MARK: data that goes

    /// Before local data is deleted: older days are not exported again. For a band that goes, this
    /// is kept for the day it is added again, when nothing here knows its entries any more.
    func dataWillBeDeleted(keepingBands: Bool) {
        guard everEnabled else { return }
        stop()
        let now = Date()
        change { $0.suppressBefore = now }
        guard keepingBands else { return }
        for band in (try? context.fetch(FetchDescriptor<Band>())) ?? [] { band.healthExportSince = now }
        try? context.save()
    }

    // MARK: what is there

    /// Stretches of time to ask for one after the other: everything before `days`, months, everything after.
    private static func spans(_ days: ClosedRange<Int>?) -> [(from: Date, to: Date)] {
        guard let days else { return [(.distantPast, .distantFuture)] }
        let starts = Array(stride(from: days.lowerBound, through: days.upperBound, by: 30)) + [days.upperBound + 1]
        var edges = starts.map { DayKey(index: $0).start(offsetMinutes: 0) }
        edges.insert(.distantPast, at: 0)
        edges.append(.distantFuture)
        return zip(edges, edges.dropFirst()).map { ($0, $1) }
    }

    /// Takes everything this app wrote out of Apple Health and turns the export off.
    func removeEverything() async {
        guard access == .ready, otherWork == nil else { return }
        let running = task
        disable()
        otherWork = 0
        defer { otherWork = nil }
        await running?.value
        problem = nil
        let container = context.container
        do {
            // Forgotten first: whatever is left if this is cut short is replaced, or removed the next time.
            let days = try await Task.detached {
                let days = try HealthExportSource.written(container).days
                try HealthExportSource.forget(container)
                return days
            }.value
            change {
                $0.raiseVersions()
                $0.suppressBefore = nil
                $0.lastSuccess = nil
                $0.runs = Data()
            }
            for band in (try? context.fetch(FetchDescriptor<Band>())) ?? [] { band.healthExportSince = nil }
            try context.save()
            runs = []
            lastSuccess = nil
            lastCheck = nil
            let spans = Self.spans(days)
            for (n, span) in spans.enumerated() {
                try await writer.deleteOwn(from: span.from, to: span.to)
                otherWork = Double(n + 1) / Double(spans.count)
            }
            log("apple health: everything Freeband wrote was removed")
        } catch {
            problem = .removal
            log("apple health: removing stopped, \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    /// Reads Freeband's own entries back and counts them.
    func check() async {
        guard access == .ready, otherWork == nil, task == nil else { return }
        otherWork = 0
        defer { otherWork = nil }
        problem = nil
        let container = context.container
        let prefixes = ((try? context.fetch(FetchDescriptor<Band>())) ?? []).compactMap { $0.healthExportNamespace.map(HealthExportSample.prefix) }
        do {
            let written = try await Task.detached { try HealthExportSource.written(container) }.value
            var result = HealthExportCheck(expected: written.count)
            let spans = Self.spans(written.days)
            for (n, span) in spans.enumerated() {
                // The same entry twice starts at the same time, so it is in the same stretch.
                let found = try await writer.own(from: span.from, to: span.to)
                result.found += found.count
                result.twice += found.count - Set(found).count
                result.others += found.filter { id in !prefixes.contains { id.hasPrefix($0) } }.count
                otherWork = Double(n + 1) / Double(spans.count)
            }
            lastCheck = result
            log("apple health: check found \(result.found) entries, \(result.expected) expected, \(result.twice) twice, \(result.others) from another installation")
        } catch {
            problem = .check
            log("apple health: check stopped, \((error as NSError).domain) \((error as NSError).code)")
        }
    }
}
