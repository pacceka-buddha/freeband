import Foundation
import HealthKit
import SwiftData

// The export against a stand-in for Apple Health: a first export of 620 imported days, cut short and
// taken up again, repeated, and everything else that must not leave an entry there twice. The days
// are made up, as many and as full as those of a real import.

/// Keeps what HealthKit is documented to keep: of entries with one sync identifier the one with the
/// highest version. One with a version that is there already changes nothing.
final class FakeHealth: HealthKitWriting, @unchecked Sendable {
    struct Object: Equatable {
        let kind: HealthExportKind, start: Date, end: Date, value: Int, version: Int
    }

    private let lock = NSLock()
    private var stored: [String: Object] = [:]
    private var calls = 0
    private var log: [(id: String, version: Int)] = []
    private var gone: [String] = []
    private var denied: Set<HealthExportKind> = []
    private var refusal: (any Error)?
    private var failing: (call: Int, error: any Error, arrives: Bool)?
    private var hook: (call: Int, run: @Sendable () async -> Void)?

    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    var objects: [String: Object] { locked { stored } }
    var sent: [(id: String, version: Int)] { locked { log } }
    var deleted: [String] { locked { gone } }
    func deny(_ kinds: Set<HealthExportKind>) { locked { denied = kinds } }
    func refuse(_ error: any Error) { locked { refusal = error } }
    func forgetCalls() { locked { log = []; gone = []; calls = 0 } }
    /// The nth call from now fails; `arrives`: although its entries are stored.
    func fail(call: Int, _ error: any Error, arrives: Bool = false) { locked { failing = (calls + call, error, arrives) } }
    func during(call: Int, _ run: @escaping @Sendable () async -> Void) { locked { hook = (calls + call, run) } }

    let available = true
    func status(for kind: HealthExportKind) -> HKAuthorizationStatus { locked { denied.contains(kind) ? .sharingDenied : .sharingAuthorized } }
    func requestAuthorization() async throws { if let error = locked({ refusal }) { throw error } }

    private struct Call {
        var error: (any Error)?
        var arrives = true
        var run: (@Sendable () async -> Void)?
    }

    private func call() async -> Call {
        let now = locked { () -> Call in
            calls += 1
            var now = Call()
            if let f = failing, f.call == calls {
                now.error = f.error
                now.arrives = f.arrives
                failing = nil
            }
            if let h = hook, h.call == calls {
                now.run = h.run
                hook = nil
            }
            return now
        }
        await now.run?()
        return now
    }

    func save(_ writes: [HealthExportWrite]) async throws {
        let now = await call()
        locked {
            for w in writes {
                log.append((w.sample.identifier, w.version))
                guard now.arrives, w.version > stored[w.sample.identifier]?.version ?? 0 else { continue }
                stored[w.sample.identifier] = Object(kind: w.sample.kind, start: w.sample.start, end: w.sample.end, value: w.sample.value, version: w.version)
            }
        }
        if let error = now.error { throw error }
    }

    func delete(identifiers: [String], kind: HealthExportKind) async throws {
        let now = await call()
        locked {
            gone += identifiers
            if now.arrives { for id in identifiers where stored[id]?.kind == kind { stored[id] = nil } }
        }
        if let error = now.error { throw error }
    }

    func own(from: Date, to: Date) async throws -> [String] { locked { stored.filter { $0.value.start >= from && $0.value.start < to }.map(\.key) } }
    func deleteOwn(from: Date, to: Date) async throws { locked { stored = stored.filter { $0.value.start < from || $0.value.start >= to } } }
}

struct Injected: Error {}

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "  \(detail())")")
}

// MARK: made-up days

let tz = 120
let firstDay = DayKey(string: "2023-06-01")!
let importedCount = 620

func moment(_ day: DayKey, _ minute: Int) -> Date { day.start(offsetMinutes: tz).addingTimeInterval(TimeInterval(minute * 60)) }

/// About 75 minutes with steps and 335 with a heart rate, a night, the day's totals. On every
/// 50th day the total is higher than the minutes by 400, and on another by 37, which is less than a
/// step a minute of the 103 without a record. Every tenth night has no stages.
func importedDay(_ n: Int) -> ImportedDayDraft {
    let day = firstDay.adding(days: n)
    var s = MinuteSeries(day: day, tzOffsetMinutes: tz)
    for m in 0 ..< 75 { s.steps[480 + m * 9] = 1 + (n + m) % 90; s.kcal[480 + m * 9] = 3 }
    for m in 0 ..< 335 { s.heartRate[m * 4] = 50 + (n * 7 + m) % 80 }
    let bed = moment(day, -60), wake = moment(day, 390)
    let stages: [(Int, StageKind)] = n % 10 == 9 ? [] : [(120, .light), (90, .deep), (10, .awake), (60, .rem), (170, .light)]
    var at = bed
    let segments = stages.map { minutes, stage in
        defer { at = at.addingTimeInterval(TimeInterval(minutes * 60)) }
        return StageSegment(start: at, minutes: minutes, stage: stage)
    }
    var records = ImportedRecords()
    records.summary = DaySummaryDraft(day: day, tzOffsetMinutes: tz, sourceFileID: ImportSource.summaryID(day), fileVersion: 0,
                                      steps: s.steps.compactMap { $0 }.reduce(0, +) + (n % 50 == 49 ? 400 : n % 50 == 24 ? 37 : 0), activeCalories: 300 + n % 40,
                                      hrResting: 52 + n % 9)
    records.sleeps = [SleepDraft(sourceFileID: ImportSource.sleepID(bed), kind: .imported, fileVersion: 0, day: day, tzOffsetMinutes: tz,
                                 bedTime: bed, wakeTime: wake, deepMinutes: 90, lightMinutes: 290, remMinutes: 60, awakeMinutes: 10,
                                 segments: segments, hrStart: nil, hrIntervalSeconds: 60, hrValues: [], spo2Start: nil,
                                 spo2IntervalSeconds: 60, spo2Values: [], wakeCount: 1, sleepQuality: nil, isNap: false, rr: [])]
    records.readings = [ManualReadingDraft(sourceFileID: ImportSource.readingID("heart_rate", moment(day, 1001)), ts: moment(day, 1001), day: day,
                                           kind: "heart_rate", value: 88)]
    return ImportedDayDraft(day: day, tzOffsetMinutes: tz, steps: Packed.pack16(s.steps), distance: Data(), kcal: Packed.pack8(s.kcal),
                            heartRate: Packed.pack8(s.heartRate), records: records)
}

/// Counted from the days themselves, not from what the export does.
let stepTotal = (0 ..< importedCount).map { importedDay($0).records.summary!.steps! - ($0 % 50 == 24 ? 37 : 0) }.reduce(0, +)
let expectedCounts: [HealthExportKind: Int] = [
    .steps: importedCount * 75 + importedCount / 50, .heartRate: importedCount * 336, .activeEnergy: importedCount * 76,
    .restingHeartRate: importedCount, .sleep: importedCount / 10 * 9 * 5 + importedCount / 10,
]

@main struct Test {
    @MainActor static func container() throws -> ModelContainer {
        try ModelContainer(for: Schema([Band.self, Sample.self, Webhook.self, ActivityBlob.self, MinuteDay.self, DaySummary.self,
                                        SleepRecord.self, SleepRR.self, ManualReading.self, DailyScore.self, Workout.self, ImportedDay.self,
                                        HealthExportDay.self, HealthExportSettings.self]),
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @MainActor static func service(_ c: ModelContainer, _ health: FakeHealth, signed: Bool = true) -> HealthExportService {
        let s = HealthExportService(context: c.mainContext, demo: false, writer: health, signed: signed)
        s.log = { print("     \($0)") }
        s.resume()
        return s
    }

    @MainActor static func settle(_ s: HealthExportService) async {
        while s.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @MainActor static func again(_ s: HealthExportService) async {
        s.schedule(asked: true)
        await settle(s)
    }

    static func counts(_ health: FakeHealth) -> [HealthExportKind: Int] {
        Dictionary(grouping: health.objects.values, by: \.kind).mapValues(\.count)
    }

    /// No two entries of a kind cover the same time.
    static func overlaps(_ health: FakeHealth) -> Int {
        var n = 0
        for (_, rows) in Dictionary(grouping: health.objects.values, by: \.kind) {
            let sorted = rows.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            for (a, b) in zip(sorted, sorted.dropFirst()) where b.start < a.end || a.start == b.start { n += 1 }
        }
        return n
    }

    static func sum(_ health: FakeHealth, _ kind: HealthExportKind, _ day: DayKey? = nil) -> Int {
        health.objects.values.filter { $0.kind == kind && (day == nil || DayKey(date: $0.start, offsetMinutes: tz) == day) }.map(\.value).reduce(0, +)
    }

    @MainActor static func fill(_ c: ModelContainer, _ band: UUID, _ days: [ImportedDayDraft]) async {
        let ingest = ActivityIngest(context: c.mainContext)
        _ = await ingest.store(imported: days, bandID: band)
        await ingest.applyImports()
    }

    /// The id of a made-up file of the band.
    static func file(_ day: DayKey, detail: UInt8, offset: Int = tz, minute: Int = 0) -> String {
        ActivityFileID(timestamp: UInt32(day.start(offsetMinutes: offset).timeIntervalSince1970) + UInt32(minute * 60),
                       tzQuarterHours: Int8(offset / 15), version: 4, type: 0, subtype: 0, detailType: detail).hex
    }

    /// A day the band itself recorded.
    @MainActor static func ownDay(_ c: ModelContainer, _ band: UUID, _ day: DayKey, steps: [Int: Int], rate: [Int: Int], total: Int) -> MinuteDay {
        var s = MinuteSeries(day: day, tzOffsetMinutes: tz)
        for (m, v) in steps { s.steps[m] = v }
        for (m, v) in rate { s.heartRate[m] = v }
        let row = MinuteDay(bandID: band, draft: MinuteDayDraft(series: s, sourceFileIDs: [file(day, detail: 0)]))
        c.mainContext.insert(row)
        c.mainContext.insert(DaySummary(bandID: band, draft: DaySummaryDraft(day: day, tzOffsetMinutes: tz, sourceFileID: file(day, detail: 1),
                                                                            fileVersion: 5, steps: total, activeCalories: 200, hrResting: 60)))
        try? c.mainContext.save()
        return row
    }

    @MainActor static func edit(_ row: MinuteDay, _ change: (inout MinuteSeries) -> Void) {
        var s = row.series
        change(&s)
        row.update(from: MinuteDayDraft(series: s, sourceFileIDs: row.sourceFileIDs))
    }

    @MainActor static func main() async throws {
        try await history()
        try await neighbours()
        try await corrections()
        try await limits()
        print(failures == 0 ? "\nall ok" : "\n\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: years of imported days

    @MainActor static func history() async throws {
        print("\n620 imported days")
        let c = try container(), context = c.mainContext
        let band = Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F")
        context.insert(band)
        try context.save()
        await fill(c, band.id, (0 ..< importedCount).map(importedDay))

        // Imported days only go along when asked for.
        let plain = FakeHealth(), off = service(c, plain)
        await off.enable()
        await settle(off)
        check("imported days stay out unless switched on", plain.objects.isEmpty && off.runs.last?.outcome == .finished)
        await off.removeEverything()
        check("the export can be taken back", !off.enabled && off.runs.isEmpty)

        let health = FakeHealth(), first = service(c, health)
        first.setWithImported(true)
        // Cut short in the middle, by the user or iOS, while entries are on their way.
        health.during(call: 200) { await MainActor.run { first.stop() } }
        await first.enable()
        await settle(first)
        let part = health.objects.count
        check("a run that is cut short says so", first.runs.map(\.outcome) == [.stopped] && first.runs[0].kind == .first, "\(first.runs)")
        check("and keeps what it wrote", part > 50_000 && first.runs[0].writtenCount == part, "\(part)")

        // The app is closed and opened again.
        let next = service(c, health)
        await again(next)
        check("the next run goes on from there", next.runs.last?.kind == .resumed && next.runs.last?.outcome == .finished)
        check("every kind has as many entries as the days have", counts(health) == expectedCounts, "\(counts(health))")
        check("no time is covered twice", overlaps(health) == 0, "\(overlaps(health))")
        check("the steps of every day add up", sum(health, .steps) == stepTotal, "\(sum(health, .steps)) \(stepTotal)")
        let energyTotal = (0 ..< importedCount).map { 300 + $0 % 40 }.reduce(0, +)
        check("and the active calories", sum(health, .activeEnergy) == energyTotal, "\(sum(health, .activeEnergy)) \(energyTotal)")
        check("and of one day whose minutes have fewer", sum(health, .steps, firstDay.adding(days: 49)) == importedDay(49).records.summary!.steps!)
        check("a few steps without a minute stay out", sum(health, .steps, firstDay.adding(days: 24)) == importedDay(24).records.summary!.steps! - 37)
        let versions = Dictionary(grouping: health.sent, by: \.id).mapValues { Set($0.map(\.version)).count }
        check("nothing was sent under a second version", versions.values.allSatisfy { $0 == 1 })
        let twice = health.sent.count - versions.count
        check("little was sent again", twice < 5000 && next.runs.last!.again >= twice, "\(twice)")

        health.forgetCalls()
        await again(next)
        check("a repeat run sends nothing", health.sent.isEmpty && health.deleted.isEmpty && next.runs.last?.kind == .again && next.runs.last?.days == 0)

        // An earlier version wrote those few steps over the stretch without a record.
        let odd = firstDay.adding(days: 24), ns = band.healthExportNamespace!
        let old = HealthExportSample(namespace: ns, kind: .steps, start: moment(odd, 1337), end: moment(odd, 1440).addingTimeInterval(-1), value: 37)
        try await health.save([HealthExportWrite(sample: old, version: 1)])
        for row in try context.fetch(FetchDescriptor<HealthExportDay>()) {
            if row.utcDay == HealthExportEntry.utcDay(old.start) {
                row.entries.append(HealthExportEntry.pack([HealthExportEntry(namespace: ns, kind: .steps, start: old.start, end: old.end,
                                                                             value: 37, version: 1, state: .saved)]))
            }
            row.stamp = 0
        }
        try context.save()
        let clean = health.objects.filter { $0.key != old.identifier }
        health.forgetCalls()
        await again(next)
        check("after an update that one entry goes, and nothing else changes",
              health.deleted == [old.identifier] && health.sent.isEmpty && health.objects == clean, "\(health.deleted.count) \(health.sent.count)")
        health.forgetCalls()
        await again(next)
        check("and a repeat sends nothing", health.sent.isEmpty && health.deleted.isEmpty && next.runs.last?.days == 0)

        let before = health.objects
        // iOS ends the app after Apple Health took the entries and before Freeband noted it.
        var grown = importedDay(3)
        var minutes = Packed.unpack16(grown.steps, count: MinuteSeries.slots)
        minutes[1300] = 41
        grown.steps = Packed.pack16(minutes)
        grown.records.summary?.steps = importedDay(3).records.summary!.steps! + 41
        await fill(c, band.id, [grown])
        let source = HealthExportSource(container: c, bandID: band.id, namespace: band.healthExportNamespace!, since: nil, withImported: true,
                                        firstVersion: try HealthExportSettings.current(context).firstVersion, kinds: Set(HealthExportKind.allCases))
        let days = try source.survey()
        check("one changed day is a handful of days to look at", (1 ... 6).contains(days.count), "\(days.count)")
        let writes = try source.prepare(days).changes.compactMap { if case .save(let s, let v) = $0 { HealthExportWrite(sample: s, version: v) } else { nil } }
        check("only what is new is sent", writes.map(\.sample.value) == [41], "\(writes.count)")
        try await health.save(writes)
        let settings = try HealthExportSettings.current(context)
        settings.runs = try JSONEncoder().encode([HealthExportRun(kind: .again, started: Date())])
        try context.save()
        let after = service(c, health)
        check("a run the app was closed in counts as cut short", after.runs.last?.outcome == .stopped)
        await again(after)
        check("asked for again, there once", after.runs.last?.again == 1 && health.objects.count == before.count + 1)
        check("under the version it had", Set(health.sent.filter { $0.id == writes.first?.sample.identifier }.map(\.version)).count == 1)
        check("the day has its new total", sum(health, .steps) == stepTotal + 41)

        // Everything that makes the rows again.
        let full = health.objects
        health.forgetCalls()
        _ = await ActivityIngest(context: context).reparseAll()
        await again(after)
        check("parsing everything again sends nothing", health.sent.isEmpty && health.deleted.isEmpty, "\(health.sent.count) \(health.deleted.count)")
        _ = ActivityIngest(context: context).removeImports(bandID: band.id)
        await again(after)
        check("removing the imported days leaves Apple Health alone", health.objects == full && health.deleted.isEmpty)
        await fill(c, band.id, (0 ..< importedCount).map { $0 == 3 ? grown : importedDay($0) })
        await again(after)
        check("importing them again adds nothing", health.objects == full && health.sent.isEmpty, "\(health.sent.count)")

        // A backup read into an empty Freeband on the same iPhone.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("health-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        try await BackupStore(context: context).write(to: url, app: "test", profile: .unknown)
        let fresh = try container()
        let ingest = ActivityIngest(context: fresh.mainContext)
        _ = try await BackupStore(context: fresh.mainContext).restore(FreebandBackup.read(url), ingest: ingest)
        await ingest.applyImports()
        let moved = service(fresh, health)
        moved.setWithImported(true)
        await moved.enable()
        await settle(moved)
        check("a restored backup replaces its entries", Set(health.objects.keys) == Set(full.keys), "\(health.objects.count) \(full.count)")
        check("by higher versions", health.objects.allSatisfy { $0.value.version > full[$0.key]?.version ?? .max })
        _ = try await BackupStore(context: context).restore(FreebandBackup.read(url), ingest: ActivityIngest(context: context))
        health.forgetCalls()
        await again(after)
        check("restoring over the same data sends nothing", health.sent.isEmpty, "\(health.sent.count)")

        await moved.check()
        check("the check finds each entry once", moved.lastCheck == HealthExportCheck(found: full.count, twice: 0, others: 0, expected: full.count),
              "\(String(describing: moved.lastCheck))")
        await moved.removeEverything()
        check("removing takes all of it", health.objects.isEmpty && !moved.enabled)
        await moved.enable()
        await settle(moved)
        check("and it can be written once more", counts(health)[.steps] == expectedCounts[.steps]! + 1 && moved.runs.last?.kind == .first)
    }

    // MARK: imported days next to one of the band's own

    @MainActor static func neighbours() async throws {
        print("\nimported days up to the band's first")
        let c = try container(), context = c.mainContext
        let band = Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F")
        context.insert(band)
        try context.save()
        await fill(c, band.id, (0 ..< 3).map(importedDay))
        let row = ownDay(c, band.id, firstDay.adding(days: 3), steps: [600: 50, 601: 60], rate: [600: 90], total: 110)
        let health = FakeHealth(), s = service(c, health)
        s.setWithImported(true)
        await s.enable()
        await settle(s)
        let before = health.objects
        check("both are written", Set(before.values.map { DayKey(date: $0.end, offsetMinutes: tz) }).count == 4)
        _ = ActivityIngest(context: context).removeImports(bandID: band.id)
        edit(row) { $0.steps[601] = nil; $0.steps[602] = 60 }
        try context.save()
        await again(s)
        let gone = Set(before.keys).subtracting(health.objects.keys)
        // Two: the step's minute, and the rest of the day's calories, which starts after the last record.
        check("with the import removed, only what the band changed goes",
              gone.count == 2 && health.objects.count == before.count
              && gone.allSatisfy { DayKey(date: before[$0]!.end, offsetMinutes: tz) == firstDay.adding(days: 3) }, "\(gone.count)")
    }

    // MARK: a few days of the band's own

    @MainActor static func corrections() async throws {
        print("\nthe band's own days")
        let c = try container(), context = c.mainContext
        let band = Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F")
        context.insert(band)
        let day = DayKey(string: "2025-05-01")!
        let row = ownDay(c, band.id, day, steps: [600: 50, 601: 60], rate: [600: 90, 700: 80], total: 110)
        let health = FakeHealth(), s = service(c, health)
        await s.enable()
        await settle(s)
        check("the band's days are written", counts(health) == [.steps: 2, .heartRate: 2, .activeEnergy: 1, .restingHeartRate: 1], "\(counts(health))")

        // Minute values arrive for a day that had only its total.
        edit(row) { $0.kcal[600] = 5; $0.kcal[601] = 6 }
        try context.save()
        await again(s)
        check("calories by the minute take the place of one sample",
              counts(health)[.activeEnergy] == 3 && sum(health, .activeEnergy) == 200 && overlaps(health) == 0, "\(counts(health))")

        // A live reading, then the band's record of the same minute.
        context.insert(Sample(bandID: band.id, draft: SampleDraft(kind: "live", ts: moment(day, 800).addingTimeInterval(20), heartRate: 101)))
        context.insert(Sample(bandID: band.id, draft: SampleDraft(kind: "live", ts: moment(day, 800).addingTimeInterval(25), heartRate: 103)))
        try context.save()
        await again(s)
        check("live readings are written", counts(health)[.heartRate] == 4)
        edit(row) { $0.heartRate[800] = 102; $0.steps[601] = nil; $0.steps[602] = 60 }
        try context.save()
        health.fail(call: 1, Injected())
        await again(s)
        check("a removal that failed is told", s.runs.last?.outcome == .partly && sum(health, .steps) == 110)
        await again(s)
        check("and repeated", sum(health, .steps) == 110 && counts(health)[.steps] == 2 && overlaps(health) == 0, "\(counts(health))")
        check("the record takes the place of live readings", counts(health)[.heartRate] == 3)

        // An error, although the entries arrived.
        edit(row) { $0.steps[603] = 7 }
        try context.save()
        health.fail(call: 1, Injected(), arrives: true)
        await again(s)
        await again(s)
        check("an answer that got lost makes no second entry", counts(health)[.steps] == 3 && overlaps(health) == 0)

        // iOS can't reach the health data, as with a locked phone.
        edit(row) { $0.steps[604] = 8; $0.heartRate[604] = 77 }
        try context.save()
        health.fail(call: 1, NSError(domain: HKErrorDomain, code: HKError.errorDatabaseInaccessible.rawValue))
        await again(s)
        check("a locked store ends the run", s.runs.last?.outcome == .failed && s.problem == .unavailable)
        await again(s)
        check("and the next one finishes it", s.runs.last?.kind == .resumed && sum(health, .steps) == 125 && s.problem == nil)

        // A file that can't be read says nothing about what is missing.
        let bad = ActivityBlob(bandID: band.id, id: ActivityFileID(timestamp: UInt32(moment(day, 700).timeIntervalSince1970), tzQuarterHours: 8,
                                                                   version: 4, type: 0, subtype: 0, detailType: 0), data: Data([0]))
        bad.parseStatus = ParseStatus.error.rawValue
        context.insert(bad)
        edit(row) { $0.steps[600] = nil; $0.heartRate[600] = nil }
        try context.save()
        health.forgetCalls()
        await again(s)
        check("nothing is removed while a file can't be read", health.deleted.isEmpty && s.runs.last!.heldDays > 0)
        context.delete(bad)
        try context.save()
        await again(s)
        check("then it is", !health.deleted.isEmpty && overlaps(health) == 0)

        // A flight: files of one day with two offsets.
        row.sourceFileIDs.append(file(day, detail: 0, offset: 330))
        row.updatedAt = Date()
        for total in try context.fetch(FetchDescriptor<DaySummary>()) { total.steps = 4200 }
        try context.save()
        await again(s)
        let steps = health.objects.values.filter { $0.kind == .steps }
        check("a day with two time zones keeps its total only", steps.count == 1 && steps[0].value == 4200, "\(steps)")
        check("less than 24 hours long", steps.allSatisfy { $0.end.timeIntervalSince($0.start) < 86_400 })

        // Data deleted here stays there, and older days don't come back.
        s.dataWillBeDeleted(keepingBands: true)
        await settle(s)
        ActivityIngest.deleteDerived(context: context, bandID: nil, includingScores: true)
        try context.save()
        let kept = health.objects
        health.forgetCalls()
        _ = ownDay(c, band.id, day.adding(days: 1), steps: [10: 5], rate: [:], total: 5)
        await again(s)
        check("deleting data here changes nothing there", health.objects == kept && health.sent.isEmpty)

        // The band removed and added again has a new name, so it starts from now.
        s.dataWillBeDeleted(keepingBands: false)
        await settle(s)
        context.delete(band)
        let same = Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F")
        context.insert(same)
        _ = ownDay(c, same.id, day, steps: [600: 50], rate: [600: 90], total: 50)
        await again(s)
        check("a band that is added again doesn't write its old days twice", health.objects == kept, "\(health.objects.count) \(kept.count)")
    }

    // MARK: permissions, signing, waiting

    @MainActor static func limits() async throws {
        print("\nwhat iOS allows")
        let c = try container()
        let band = Band(name: "Band 10 Pro", mac: "AA:BB:CC:DD:5E:6F")
        c.mainContext.insert(band)
        _ = ownDay(c, band.id, DayKey(string: "2025-05-01")!, steps: [600: 50], rate: [600: 90], total: 50)
        let health = FakeHealth(), s = service(c, health)

        // The band is syncing.
        var busy = true
        s.isBusy = { busy }
        health.deny([.heartRate])
        await s.enable()
        try await Task.sleep(for: .milliseconds(400))
        check("the export waits for a sync", s.isRunning && s.isWaiting && health.sent.isEmpty)
        busy = false
        await settle(s)
        check("without a permission the others go on", counts(health)[.steps] == 1 && counts(health)[.heartRate] == nil && s.runs.last?.outcome == .finished)
        check("waiting doesn't count as time", s.runs.last!.seconds < 0.4, "\(s.runs.last!.seconds)")
        health.forgetCalls()
        health.deny([])
        await again(s)
        check("a permission given later brings only its kind", Set(health.objects.values.map(\.kind)).contains(.heartRate) && health.sent.count == 1)
        health.deny(Set(HealthExportKind.allCases))
        await again(s)
        check("with none allowed it says so", s.problem == .nothingAllowed)
        health.deny([])
        s.pause()
        s.schedule()
        check("nothing starts in the background", !s.isRunning)

        let unsigned = service(c, health, signed: false)
        check("a copy signed without HealthKit says so and starts nothing", unsigned.access == .notSigned && !unsigned.isRunning)
        let empty = try container(), refusing = FakeHealth()
        refusing.refuse(NSError(domain: HKErrorDomain, code: HKError.errorAuthorizationDenied.rawValue))
        let turnedAway = service(empty, refusing)
        await turnedAway.enable()
        check("also when only iOS knows", turnedAway.access == .notSigned && !turnedAway.enabled)
        check("demo data never leaves", HealthExportService(context: empty.mainContext, demo: true, writer: refusing, signed: true).access == .demo)

        func profile(_ entitlements: String) -> Data {
            Data([0x30, 0x82]) + Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>".utf8) + Data([0, 1])
        }
        check("a profile with HealthKit", SignedCopy.allowsHealth(profile: profile("<key>com.apple.developer.healthkit</key><true/>")))
        check("a profile without", !SignedCopy.allowsHealth(profile: profile("<key>get-task-allow</key><true/>")))
        check("no profile, as from TestFlight", SignedCopy.allowsHealth(profile: nil))
    }
}
