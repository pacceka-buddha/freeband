import Foundation

// The export's plan and mapping without a store: what is written, corrected and removed, and which
// samples a day gives. All values are made up.

var failures = 0
func check(_ name: String, _ ok: Bool) {
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(name)")
}

let namespace = UUID(uuidString: "A75B0BF5-4F98-4FF1-B70D-EA7A1993F44E")!
let day = DayKey(string: "2025-05-05")!
let start = day.start(offsetMinutes: 120)
func at(_ minute: Int) -> Date { start.addingTimeInterval(TimeInterval(minute * 60)) }
func steps(_ minute: Int, _ value: Int) -> HealthExportSample {
    HealthExportSample(namespace: namespace, kind: .steps, start: at(minute), end: at(minute + 1), value: value)
}
let whole = [HealthExportScope(kind: .steps, start: start, end: at(1440))]
func saved(_ entries: [HealthExportEntry]) -> [HealthExportEntry] {
    entries.map { var e = $0; e.state = e.state == .deletePending ? .deleted : .saved; return e }
}
typealias Plan = HealthExportPlanner

// MARK: the plan

let first = try Plan.reconcile(samples: [steps(1, 10), steps(2, 20)], entries: [], scopes: whole)
check("new samples are saved", first.changes == [.save(steps(1, 10), version: 1), .save(steps(2, 20), version: 1)])
check("asked for before anything happens", first.entries.allSatisfy { $0.state == .savePending })
let retry = try Plan.reconcile(samples: [steps(1, 10), steps(2, 20)], entries: first.entries, scopes: whole)
check("a save that was cut short is repeated with its version", retry.changes == first.changes)
let quiet = try Plan.reconcile(samples: [steps(1, 10), steps(2, 20)], entries: saved(first.entries), scopes: whole)
check("nothing new, nothing sent", quiet.changes.isEmpty)
let corrected = try Plan.reconcile(samples: [steps(1, 12)], entries: saved(first.entries), scopes: whole)
check("a new value gets a new version", corrected.changes.contains(.save(steps(1, 12), version: 2)))
check("what is gone is deleted", corrected.changes.contains { if case .delete(let e) = $0 { e.identifier == steps(2, 20).identifier } else { false } })
let outside = try Plan.reconcile(samples: [], entries: saved(first.entries), scopes: [])
check("days without a source are left alone", outside.changes.isEmpty)
let cut = try Plan.reconcile(samples: [], entries: corrected.entries.filter { $0.state == .deletePending }, scopes: [])
check("a removal that was cut short is repeated", cut.changes.count == 1)
let back = try Plan.reconcile(samples: [steps(2, 20)], entries: saved(corrected.entries), scopes: [])
check("what comes back gets a higher version", back.changes == [.save(steps(2, 20), version: 2)])
let later = try Plan.reconcile(samples: [steps(3, 5)], entries: [], scopes: whole, firstVersion: 900)
check("the first version can be raised", later.changes == [.save(steps(3, 5), version: 900)])
do {
    _ = try Plan.reconcile(samples: [steps(1, 1), steps(1, 2)], entries: [], scopes: [])
    check("two samples can't share a name", false)
} catch { check("two samples can't share a name", true) }

// MARK: the ledger's bytes

let utc = HealthExportEntry.utcDay(at(1))
let packed = HealthExportEntry.pack(corrected.entries)
check("18 bytes an entry", packed.count == corrected.entries.count * 18)
check("entries come back as they were", HealthExportEntry.unpack(packed, namespace: namespace, utcDay: utc) == corrected.entries)
check("damaged bytes are refused", HealthExportEntry.unpack(packed.dropLast(), namespace: namespace, utcDay: utc) == nil)
check("the name holds the namespace, the kind and the time",
      steps(1, 1).identifier == "freeband.v1.a75b0bf5-4f98-4ff1-b70d-ea7a1993f44e.steps.\(Int(at(1).timeIntervalSince1970))")

// MARK: a day's steps

func series(_ values: [Int: Int], records: Range<Int> = 0 ..< 0) -> MinuteSeries {
    var s = MinuteSeries(day: day, tzOffsetMinutes: 120)
    for m in records { s.steps[m] = 0 }
    for (m, v) in values { s.steps[m] = v }
    return s
}
func mapped(_ s: MinuteSeries?, _ total: Int?, end: Int = 1440) -> [HealthExportSample] {
    HealthExportMapping.steps(s, total: total, start: start, end: at(end), namespace: namespace)
}
check("a minute each, none for zero", mapped(series([5: 10, 6: 0, 7: 3]), 13) == [steps(5, 10), steps(7, 3)])
let more = mapped(series([600: 10], records: 500 ..< 700), 110)
check("the rest of the day's total goes where nothing was recorded",
      more.count == 2 && more.map(\.value).reduce(0, +) == 110 && more[1].start == at(700) && more[1].end == at(1440))
check("the total alone covers the day so far", mapped(nil, 500, end: 600).map { [$0.start, $0.end] } == [[at(0), at(600)]])
check("a total below the minutes adds nothing", mapped(series([5: 10]), 4) == [steps(5, 10)])
check("no room, no second count", mapped(series([5: 10], records: 0 ..< 1440), 40) == [steps(5, 10)])
check("minutes after the total was read count", mapped(series([700: 4]), nil, end: 600) == [steps(700, 4)])

// MARK: a day's active calories

func burned(_ minute: Int, _ value: Int) -> HealthExportSample {
    HealthExportSample(namespace: namespace, kind: .activeEnergy, start: at(minute), end: at(minute + 1), value: value)
}
func energy(_ values: [Int: Int], records: Range<Int> = 0 ..< 0) -> MinuteSeries {
    var s = MinuteSeries(day: day, tzOffsetMinutes: 120)
    for m in records { s.kcal[m] = 0 }
    for (m, v) in values { s.kcal[m] = v }
    return s
}
func kcal(_ s: MinuteSeries?, _ total: Int?, end: Int = 1440) -> [HealthExportSample] {
    HealthExportMapping.activeEnergy(s, total: total, start: start, end: at(end), namespace: namespace)
}
check("calories by the minute, none for zero", kcal(energy([5: 4, 6: 0, 700: 3]), 7) == [burned(5, 4), burned(700, 3)])
let lost = kcal(energy([600: 4], records: 500 ..< 700), 100)
check("calories of lost minutes go where nothing was recorded",
      lost.count == 2 && lost.map(\.value).reduce(0, +) == 100 && lost[1].start == at(700) && lost[1].end == at(1440))
check("without minutes the total covers the day so far", kcal(nil, 300, end: 600).map { [$0.start, $0.end] } == [[at(0), at(600)]])
check("minutes above the total stay as measured", kcal(energy([5: 9]), 4) == [burned(5, 9)])
check("nowhere for a rest, so none", kcal(energy([5: 9], records: 0 ..< 1440), 12) == [burned(5, 9)])

// The one sample a day that earlier versions wrote goes, whether or not minute 0 takes its name.
let oldDay = HealthExportSample(namespace: namespace, kind: .activeEnergy, start: at(0), end: at(1439), value: 7)
let oldEntries = saved(try Plan.reconcile(samples: [oldDay], entries: [], scopes: []).entries)
let energyScope = [HealthExportScope(kind: .activeEnergy, start: start, end: at(1440))]
let split = try Plan.reconcile(samples: kcal(energy([5: 4, 700: 3]), 7), entries: oldEntries, scopes: energyScope)
check("the day-long sample is removed", split.changes.count == 3 && split.changes.contains {
    if case .delete(let e) = $0 { e.identifier == oldDay.identifier } else { false } })
let reused = try Plan.reconcile(samples: kcal(energy([0: 4, 700: 3]), 7), entries: oldEntries, scopes: energyScope)
check("or replaced under its own name", reused.changes.count == 2 && reused.changes.contains(.save(burned(0, 4), version: 2)))
let again = try Plan.reconcile(samples: kcal(energy([0: 4, 700: 3]), 7), entries: saved(reused.entries), scopes: energyScope)
check("a repeat then sends nothing", again.changes.isEmpty)

// MARK: readings, sleep, HRV

var readings = MinuteSeries(day: day, tzOffsetMinutes: 120)
readings.heartRate[0] = 75
readings.heartRate[1] = 250
readings.spo2[0] = 97
let points = HealthExportMapping.readings(readings, namespace: namespace)
check("valid readings only, as points", points.count == 2 && points.allSatisfy { $0.start == start && $0.end == start })

let stages = [StageSegment(start: at(0), minutes: 2, stage: .light), StageSegment(start: at(2), minutes: 1, stage: .deep),
              StageSegment(start: at(3), minutes: 1, stage: .unknown), StageSegment(start: at(4), minutes: 2, stage: .light)]
let night = HealthExportMapping.sleep(stages, bed: at(0), wake: at(6), namespace: namespace)
check("a sample a stage, gaps stay gaps", night.map(\.start) == [at(0), at(2), at(4)] && night[0].end == at(2))
let plain = HealthExportMapping.sleep([], bed: at(0), wake: at(40), namespace: namespace)
check("a sleep without stages is one sample", plain.count == 1 && plain[0].end == at(40) && plain[0].value == Int(StageKind.unknown.rawValue))

let rr = RRSegment(tsRaw: Int64(start.timeIntervalSince1970), intervalsMs: (0 ..< 300).map { $0.isMultiple(of: 2) ? 920 : 1080 })
func hrv(_ s: RRSegment, wake: Int) -> [HealthExportSample] {
    HealthExportMapping.variability([s], bed: at(0), wake: at(wake), namespace: namespace)
}
let sdnn = hrv(rr, wake: 6)
check("SDNN from RR, not RMSSD", sdnn.count == 1 && sdnn[0].value == 80 && sdnn[0].start == at(0) && sdnn[0].end == at(5))
check("a window outside the sleep is left out", hrv(rr, wake: 3).isEmpty)
check("RR without a certain time is left out", hrv(RRSegment(tsRaw: 1, intervalsMs: rr.intervalsMs), wake: 6).isEmpty)
check("noisy RR is left out", hrv(RRSegment(tsRaw: rr.tsRaw, intervalsMs: (0 ..< 400).map { $0.isMultiple(of: 2) ? 500 : 1500 }), wake: 8).isEmpty)

print(failures == 0 ? "\nall ok" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
