import Foundation

// The data copy people can download from their Xiaomi account -> one draft per local day. The
// format, and what was measured on a real copy, is in docs/MIFITNESS-EXPORT.md.
// Foundation only and no I/O: bytes in, days out (ios/tests/mifitness).

/// How rows made from an import are told from the band's own: by their source id.
enum ImportSource {
    static let miFitness = "mifitness"

    static func isImported(_ sourceID: String) -> Bool { sourceID.hasPrefix(miFitness) }

    static func summaryID(_ day: DayKey) -> String { "\(miFitness)-day-\(day.string)" }
    static func sleepID(_ bedTime: Date) -> String { "\(miFitness)-sleep-\(Int(bedTime.timeIntervalSince1970))" }
    static func workoutID(_ start: Date) -> String { "\(miFitness)-workout-\(Int(start.timeIntervalSince1970))" }
}

/// What an import has for one local day besides its minutes.
struct ImportedRecords: Codable, Equatable, Sendable {
    var summary: DaySummaryDraft?
    var sleeps: [SleepDraft] = []
    var workouts: [WorkoutDraft] = []
}

/// One local day of an import. The minutes stay packed (see `Packed`): two years of unpacked
/// ones would be over 100 MB.
struct ImportedDayDraft: Equatable, Sendable {
    var day: DayKey
    var tzOffsetMinutes: Int
    var steps: Data
    var distance: Data
    var kcal: Data
    var heartRate: Data
    var records: ImportedRecords

    /// This day with `newer` over it: its values where it has any, ours where it doesn't. The same
    /// copy again gives the same day.
    func merged(with newer: ImportedDayDraft) -> ImportedDayDraft {
        guard newer != self else { return self }
        var out = newer
        out.steps = Self.over(steps, newer.steps, width: 2)
        out.distance = Self.over(distance, newer.distance, width: 2)
        out.kcal = Self.over(kcal, newer.kcal, width: 1)
        out.heartRate = Self.over(heartRate, newer.heartRate, width: 1)
        out.records.summary = newer.records.summary ?? records.summary
        let sleepIDs = Set(newer.records.sleeps.map(\.sourceFileID))
        out.records.sleeps = (newer.records.sleeps + records.sleeps.filter { !sleepIDs.contains($0.sourceFileID) })
            .sorted { $0.bedTime < $1.bedTime }
        let workoutIDs = Set(newer.records.workouts.map(\.sourceFileID))
        out.records.workouts = (newer.records.workouts + records.workouts.filter { !workoutIDs.contains($0.sourceFileID) })
            .sorted { $0.start < $1.start }
        return out
    }

    private static func over(_ old: Data, _ new: Data, width: Int) -> Data {
        guard !new.isEmpty else { return old }
        guard old.count == new.count else { return new }
        var out = [UInt8](new)
        let base = [UInt8](old)
        for i in stride(from: 0, to: out.count, by: width) where out[i ..< i + width].allSatisfy({ $0 == 0xFF }) {
            for j in i ..< i + width { out[j] = base[j] }
        }
        return Data(out)
    }

    var hasMinutes: Bool { !steps.isEmpty || !kcal.isEmpty || !heartRate.isEmpty }

    /// The minutes unpacked, to merge with the band's.
    var minutePart: MinuteDayDraft {
        var s = MinuteSeries(day: day, tzOffsetMinutes: tzOffsetMinutes)
        s.steps = Packed.unpack16(steps, count: MinuteSeries.slots)
        s.distance = Packed.unpack16(distance, count: MinuteSeries.slots)
        s.kcal = Packed.unpack8(kcal, count: MinuteSeries.slots)
        s.heartRate = Packed.unpack8(heartRate, count: MinuteSeries.slots)
        return MinuteDayDraft(series: s, sourceFileIDs: [ImportSource.miFitness])
    }

    /// Minutes with any value.
    var recordCount: Int {
        let s = [UInt8](steps), d = [UInt8](distance), k = [UInt8](kcal), h = [UInt8](heartRate)
        return (0 ..< MinuteSeries.slots).filter { i in
            (i < h.count && h[i] != 0xFF) || (i < k.count && k[i] != 0xFF)
                || (2 * i + 1 < s.count && (s[2 * i] != 0xFF || s[2 * i + 1] != 0xFF))
                || (2 * i + 1 < d.count && (d[2 * i] != 0xFF || d[2 * i + 1] != 0xFF))
        }.count
    }
}

/// Everything one copy holds.
struct MiFitnessImport: Equatable, Sendable {
    /// Oldest first.
    var days: [ImportedDayDraft] = []
    /// Rows that belong to a key Freeband reads.
    var rows = 0
    /// Such rows that made no sense and were left out.
    var badRows = 0
    /// Days Xiaomi's daily report has steps for, and on how many the minutes add up to the same.
    var reportedStepDays = 0
    var matchingStepDays = 0

    var sleepCount: Int { days.reduce(0) { $0 + $1.records.sleeps.count } }
    var workoutCount: Int { days.reduce(0) { $0 + $1.records.workouts.count } }
}

/// Reads the CSV files of a copy, a piece at a time, in any order. `Uid` (the Xiaomi account) and
/// the device ids are never looked at.
struct MiFitnessExport {
    /// The files of the copy Freeband reads, by the end of their names.
    static let fileNames = ["hlth_center_fitness_data.csv", "hlth_center_aggregated_fitness_data.csv", "hlth_center_sport_record.csv"]

    static func reads(fileName: String) -> Bool { fileNames.contains { fileName.hasSuffix($0) } }

    enum Failure: Error, Equatable {
        /// A quote that never closes, or a row far longer than any real one.
        case damaged
    }

    /// 2010 to 2099: a time outside is a damaged row.
    private static let validTime = 1_262_304_000 ..< 4_102_444_800
    private static let validOffset = -56 ... 56

    /// One UTC day of minutes. They move to local days in `finish`, when every offset is known.
    private struct UTCDay {
        var steps = [UInt16](repeating: Packed.none16, count: MinuteSeries.slots)
        var distance = [UInt16](repeating: Packed.none16, count: MinuteSeries.slots)
        var kcal = [UInt8](repeating: Packed.none8, count: MinuteSeries.slots)
        var heartRate = [UInt8](repeating: Packed.none8, count: MinuteSeries.slots)
    }

    private struct Report {
        var steps: Int?
        var activeCalories: Int?
        var hrAvg: Int?
        var hrMax: Int?
        var hrMin: Int?
        var hrResting: Int?
    }

    private struct Night {
        var bed: Int
        var wake: Int
        var offset: Int
        var staged: Bool
        var deep: Int
        var light: Int
        var rem: Int?
        var awake: Int
        var wakeCount: Int?
        var segments: [StageSegment]
    }

    private var minutes: [Int: UTCDay] = [:]
    private var reports: [Int: Report] = [:]
    private var restingRows: [Int: Int] = [:]
    /// By bed time.
    private var nights: [Int: Night] = [:]
    /// By start.
    private var workouts: [Int: WorkoutDraft] = [:]
    /// UTC offset in minutes by the time it was seen.
    private var offsets: [Int: Int] = [:]
    private var rows = 0
    private var badRows = 0

    private var csv = CSVReader()
    private var table: Table?

    init() {}

    // MARK: reading

    /// Call before the first piece of each file.
    mutating func startFile() {
        csv = CSVReader()
        table = nil
    }

    /// The next piece of the current file. False when the file turned out not to be one Freeband
    /// reads: the rest of it needn't be fed.
    @discardableResult
    mutating func feed(_ chunk: some Sequence<UInt8>) throws -> Bool {
        var reader = csv
        csv = CSVReader()
        defer { csv = reader }
        var known = true
        try reader.feed(chunk) { row in
            guard known else { return }
            known = take(row)
        }
        return known
    }

    /// The end of the current file (its last line may have no line break). False when it wasn't one
    /// Freeband reads.
    @discardableResult
    mutating func endFile() throws -> Bool {
        defer { table = nil }
        var reader = csv
        csv = CSVReader()
        try reader.finish { row in _ = take(row) }
        return table != nil
    }

    /// The current file's header has been read and is one Freeband knows.
    var knowsFile: Bool { table != nil }

    private enum Table {
        case fitness(key: Int, time: Int, value: Int)
        case daily(tag: Int, key: Int, time: Int, value: Int)
        case sport(key: Int, value: Int)

        init?(header: CSVReader.Row) {
            var names: [String: Int] = [:]
            for i in 0 ..< header.count { names[String(decoding: header[i], as: UTF8.self)] = i }
            guard names["Uid"] != nil || names["\u{FEFF}Uid"] != nil, let key = names["Key"], let time = names["Time"],
                  let value = names["Value"] else { return nil }
            if let tag = names["Tag"] {
                self = .daily(tag: tag, key: key, time: time, value: value)
            } else if names["Category"] != nil {
                self = .sport(key: key, value: value)
            } else {
                self = .fitness(key: key, time: time, value: value)
            }
        }
    }

    private mutating func take(_ row: CSVReader.Row) -> Bool {
        guard let table else {
            self.table = Table(header: row)
            return self.table != nil
        }
        switch table {
        case let .fitness(key, time, value):
            guard row.count > max(key, time, value) else {
                badRows += 1
                return true
            }
            takeMeasured(key: row[key], time: Self.integer(row[time]), json: row[value])
        case let .daily(tag, key, time, value):
            guard row.count > max(tag, key, time, value) else {
                badRows += 1
                return true
            }
            guard row[tag].elementsEqual(Name.dailyReport) else { return true }
            takeReport(key: row[key], time: Self.integer(row[time]), json: row[value])
        case let .sport(key, value):
            guard row.count > max(key, value) else {
                badRows += 1
                return true
            }
            count(takeWorkout(key: String(decoding: row[key], as: UTF8.self), json: row[value]))
        }
        return true
    }

    private enum Name {
        static let steps = Array("steps".utf8), distance = Array("distance".utf8), calories = Array("calories".utf8)
        static let heartRate = Array("heart_rate".utf8), resting = Array("resting_heart_rate".utf8)
        static let maxHR = Array("max_heart_rate".utf8), minHR = Array("min_heart_rate".utf8)
        static let sleep = Array("sleep".utf8), dailyReport = Array("daily_report".utf8)
        static let bpm = Array("bpm".utf8), time = Array("time".utf8), dateTime = Array("date_time".utf8), timezone = Array("timezone".utf8)
        static let hrAvg = Array("avg_hr".utf8), hrMax = Array("max_hr".utf8), hrMin = Array("min_hr".utf8), hrRest = Array("avg_rhr".utf8)
    }

    private mutating func count(_ good: Bool) {
        rows += 1
        if !good { badRows += 1 }
    }

    // MARK: fitness_data

    private mutating func takeMeasured(key: ArraySlice<UInt8>, time: Int?, json: ArraySlice<UInt8>) {
        if key.elementsEqual(Name.calories) {
            count(setMinute(time) { day, m in
                guard let v = Self.number(Name.calories, in: json), v >= 0 else { return false }
                Self.raise(&day.kcal[m], UInt8(clamping: min(v, 254)))
                return true
            })
        } else if key.elementsEqual(Name.heartRate) {
            count(setMinute(time) { day, m in
                guard let v = Self.number(Name.bpm, in: json), (1 ... 254).contains(v) else { return false }
                Self.raise(&day.heartRate[m], UInt8(v))
                return true
            })
        } else if key.elementsEqual(Name.steps) {
            count(setMinute(time) { day, m in
                guard let v = Self.number(Name.steps, in: json), v >= 0 else { return false }
                Self.raise(&day.steps[m], UInt16(clamping: min(v, 65_534)))
                if let d = Self.number(Name.distance, in: json), d >= 0 { Self.raise(&day.distance[m], UInt16(clamping: min(d, 65_534))) }
                return true
            })
        } else if key.elementsEqual(Name.sleep) {
            count(takeSleep(json))
        } else if key.elementsEqual(Name.resting) {
            guard let label = Self.number(Name.dateTime, in: json), Self.validTime.contains(label),
                  let v = ValidRange.hr(Self.number(Name.bpm, in: json)) else { return count(false) }
            restingRows[label / 86_400] = v
            count(true)
        } else if key.elementsEqual(Name.maxHR) || key.elementsEqual(Name.minHR) {
            // Only for the offset the band was in.
            guard let t = Self.number(Name.time, in: json) else { return }
            _ = noteOffset(Self.number(Name.timezone, in: json), at: t)
        }
    }

    /// Two rows for one minute (two devices) don't add up: the larger value stands.
    private static func raise<T: FixedWidthInteger & UnsignedInteger>(_ slot: inout T, _ value: T) {
        if slot == T.max || slot < value { slot = value }
    }

    private mutating func setMinute(_ time: Int?, _ set: (inout UTCDay, Int) -> Bool) -> Bool {
        guard let time, Self.validTime.contains(time) else { return false }
        return set(&minutes[time / 86_400, default: UTCDay()], time % 86_400 / 60)
    }

    /// `quarters`: the UTC offset in quarter hours. Returns it in minutes.
    private mutating func noteOffset(_ quarters: Int?, at time: Int) -> Int? {
        guard let quarters, Self.validOffset.contains(quarters), Self.validTime.contains(time) else { return nil }
        offsets[time] = quarters * 15
        return quarters * 15
    }

    // MARK: sleep

    private struct SleepJSON: Decodable {
        struct Item: Decodable {
            var start_time: Int
            var end_time: Int
            var state: Int
        }

        var bedtime: Int
        var wake_up_time: Int
        var timezone: Int?
        var sleep_deep_duration: Int?
        var sleep_light_duration: Int?
        var sleep_rem_duration: Int?
        var sleep_awake_duration: Int?
        var awake_count: Int?
        var has_stage: Bool?
        var has_rem: Bool?
        var items: [Item]?
    }

    private mutating func takeSleep(_ json: ArraySlice<UInt8>) -> Bool {
        guard let s = try? JSONDecoder().decode(SleepJSON.self, from: Data(json)),
              Self.validTime.contains(s.bedtime), s.wake_up_time > s.bedtime, s.wake_up_time - s.bedtime <= 86_400 else { return false }
        let offset = noteOffset(s.timezone, at: s.wake_up_time)
        // The band's unfinished copy of a night has the same bed time and an earlier end.
        if let known = nights[s.bedtime], known.wake >= s.wake_up_time { return true }
        let segments = (s.items ?? []).sorted { $0.start_time < $1.start_time }.compactMap { item -> StageSegment? in
            let minutes = (item.end_time - item.start_time + 30) / 60
            guard item.start_time >= s.bedtime, item.end_time <= s.wake_up_time, minutes > 0 else { return nil }
            return StageSegment(start: Date(timeIntervalSince1970: TimeInterval(item.start_time)), minutes: minutes, stage: Self.stage(item.state))
        }
        // Without stages every duration is 0, and without REM measurement REM is: missing, not none.
        nights[s.bedtime] = Night(bed: s.bedtime, wake: s.wake_up_time, offset: offset ?? Int.min, staged: s.has_stage ?? !segments.isEmpty,
                                  deep: s.sleep_deep_duration ?? 0, light: s.sleep_light_duration ?? 0,
                                  rem: s.has_rem == false ? nil : s.sleep_rem_duration, awake: s.sleep_awake_duration ?? 0,
                                  wakeCount: s.awake_count, segments: segments)
        return true
    }

    private static func stage(_ state: Int) -> StageKind {
        switch state {
        case 2: return .deep
        case 3: return .light
        case 4: return .rem
        case 5: return .awake
        default: return .unknown
        }
    }

    // MARK: aggregated_fitness_data

    private mutating func takeReport(key: ArraySlice<UInt8>, time: Int?, json: ArraySlice<UInt8>) {
        let isSteps = key.elementsEqual(Name.steps), isCalories = key.elementsEqual(Name.calories), isHeart = key.elementsEqual(Name.heartRate)
        guard isSteps || isCalories || isHeart else { return }
        guard let time, Self.validTime.contains(time) else { return count(false) }
        // The label is local midnight written as UTC.
        let day = time / 86_400
        var report = reports[day] ?? Report()
        if isSteps {
            guard let v = Self.number(Name.steps, in: json), v >= 0 else { return count(false) }
            report.steps = v
        } else if isCalories {
            guard let v = Self.number(Name.calories, in: json), v >= 0 else { return count(false) }
            report.activeCalories = v
        } else {
            report.hrAvg = ValidRange.hr(Self.number(Name.hrAvg, in: json))
            report.hrMax = ValidRange.hr(Self.number(Name.hrMax, in: json))
            report.hrMin = ValidRange.hr(Self.number(Name.hrMin, in: json))
            report.hrResting = ValidRange.hr(Self.number(Name.hrRest, in: json))
        }
        reports[day] = report
        count(true)
    }

    // MARK: sport_record

    private struct SportJSON: Decodable {
        var start_time: Int
        var end_time: Int?
        var timezone: Int?
        var proto_type: Int?
        var duration: Double?
        var distance: Double?
        var corrected_distance: Double?
        var steps: Double?
        var calories: Double?
        var total_cal: Double?
        var avg_hrm: Double?
        var max_hrm: Double?
        var min_hrm: Double?
        var avg_pace: Double?
        var max_pace: Double?
        var avg_speed: Double?
        var max_speed: Double?
        var avg_cadence: Double?
        var max_cadence: Double?
        var train_effect: Double?
        var anaerobic_train_effect: Double?
        var vo2_max: Double?
        var recover_time: Double?
        var train_load: Double?
        var vitality: Double?
    }

    private mutating func takeWorkout(key: String, json: ArraySlice<UInt8>) -> Bool {
        guard let w = try? JSONDecoder().decode(SportJSON.self, from: Data(json)), Self.validTime.contains(w.start_time) else { return false }
        // 0 means "not measured".
        func real(_ v: Double?) -> Double? { v.flatMap { $0 > 0 && $0 < 1e9 ? $0 : nil } }
        func int(_ v: Double?) -> Int? { real(v).map { Int($0.rounded()) }.flatMap { $0 > 0 ? $0 : nil } }
        let active = int(w.duration) ?? 0
        var end = w.end_time ?? w.start_time
        // One real workout ends before it starts.
        if end <= w.start_time { end = w.start_time + active }
        guard end > w.start_time, end - w.start_time <= 7 * 86_400 else { return false }
        let start = Date(timeIntervalSince1970: TimeInterval(w.start_time))
        let offset = noteOffset(w.timezone, at: w.start_time)
        workouts[w.start_time] = WorkoutDraft(
            sourceFileID: ImportSource.workoutID(start), sport: Self.sport(key: key, protoType: w.proto_type), start: start,
            end: Date(timeIntervalSince1970: TimeInterval(end)), day: DayKey(index: 0), tzOffsetMinutes: offset ?? Int.min,
            activeSeconds: active > 0 ? active : end - w.start_time, distanceMeters: int(w.corrected_distance) ?? int(w.distance), steps: int(w.steps),
            calories: int(w.calories), totalCalories: int(w.total_cal), hrAvg: int(w.avg_hrm), hrMax: int(w.max_hrm),
            hrMin: int(w.min_hrm), paceAvg: int(w.avg_pace), paceBest: int(w.max_pace), speedAvg: real(w.avg_speed),
            speedMax: real(w.max_speed), cadenceAvg: int(w.avg_cadence), cadenceMax: int(w.max_cadence),
            aerobicEffect: real(w.train_effect), anaerobicEffect: real(w.anaerobic_train_effect), vo2max: int(w.vo2_max),
            recoveryHours: int(w.recover_time), load: int(w.train_load), vitality: int(w.vitality))
        return true
    }

    /// Freeband's name for a sport: by Mi Fitness's key, else by the band's sport number.
    static func sport(key: String, protoType: Int?) -> String {
        switch key {
        case "outdoor_walking": return "outdoor_walking"
        case "indoor_running": return "treadmill"
        case "indoor_riding", "spinning_bike": return "indoor_cycling"
        case "free_training": return "freestyle"
        default: break
        }
        switch protoType {
        case 1: return "outdoor_running"
        case 2, 22: return "outdoor_walking"
        case 3: return "treadmill"
        case 6, 23: return "outdoor_cycling"
        case 7: return "indoor_cycling"
        case 11: return "elliptical"
        case 13: return "rowing"
        case 16: return "hiit"
        default: return key
        }
    }

    // MARK: finishing

    /// The days, oldest first. `fallbackOffset`: the UTC offset in minutes at a time, for a copy
    /// that names none.
    func finish(fallbackOffset: (Date) -> Int) -> MiFitnessImport {
        let seen = offsets.sorted { $0.key < $1.key }
        // The newest offset seen at or before the time; before the first one, the first.
        func offset(at time: Int) -> Int {
            guard let first = seen.first else { return fallbackOffset(Date(timeIntervalSince1970: TimeInterval(time))) / 15 * 15 }
            var lo = 0, hi = seen.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if seen[mid].key <= time { lo = mid + 1 } else { hi = mid }
            }
            return lo == 0 ? first.value : seen[lo - 1].value
        }

        // Minutes onto local days. Two of them share a clock minute only where a clock went back:
        // steps, distance and calories then add up, so the day's total stays right.
        var local: [Int: UTCDay] = [:]
        var dayOffset: [Int: Int] = [:]
        for (utcDay, values) in minutes.sorted(by: { $0.key < $1.key }) {
            // An offset can only change where one was noted: look it up once a quarter hour.
            for quarter in 0 ..< 96 {
                let from = quarter * 15
                let slots = from ..< from + 15
                guard slots.contains(where: { values.steps[$0] != Packed.none16 || values.kcal[$0] != Packed.none8 || values.heartRate[$0] != Packed.none8 })
                else { continue }
                let shift = offset(at: utcDay * 86_400 + from * 60)
                let first = utcDay * 1440 + from + shift
                let day = first / 1440, base = first % 1440
                dayOffset[day] = shift
                var target = local.removeValue(forKey: day) ?? UTCDay()
                for i in 0 ..< 15 {
                    let m = from + i, slot = base + i
                    Self.add(values.steps[m], to: &target.steps[slot])
                    Self.add(values.distance[m], to: &target.distance[slot])
                    Self.add(values.kcal[m], to: &target.kcal[slot])
                    if values.heartRate[m] != Packed.none8 { target.heartRate[slot] = values.heartRate[m] }
                }
                local[day] = target
            }
        }

        var records: [Int: ImportedRecords] = [:]
        for night in nights.values.sorted(by: { $0.bed < $1.bed }) {
            let shift = night.offset == Int.min ? offset(at: night.wake) : night.offset
            let bed = Date(timeIntervalSince1970: TimeInterval(night.bed)), wake = Date(timeIntervalSince1970: TimeInterval(night.wake))
            let day = DayKey(date: wake, offsetMinutes: shift)
            let heart = heartRate(from: night.bed, to: night.wake)
            records[day.index, default: ImportedRecords()].sleeps.append(SleepDraft(
                sourceFileID: ImportSource.sleepID(bed), kind: .imported, fileVersion: 0, day: day, tzOffsetMinutes: shift,
                bedTime: bed, wakeTime: wake, deepMinutes: night.staged ? night.deep : nil, lightMinutes: night.staged ? night.light : nil,
                remMinutes: night.staged ? night.rem : nil, awakeMinutes: night.staged ? night.awake : nil, segments: night.segments,
                hrStart: heart.isEmpty ? nil : Date(timeIntervalSince1970: TimeInterval(night.bed / 60 * 60)), hrIntervalSeconds: 60,
                hrValues: heart, spo2Start: nil, spo2IntervalSeconds: 60, spo2Values: [],
                wakeCount: night.staged ? night.wakeCount : nil, sleepQuality: nil,
                isNap: IngestMapper.isNap(bedTime: bed, wakeTime: wake, tzOffsetMinutes: shift), rr: []))
        }
        for (start, draft) in workouts.sorted(by: { $0.key < $1.key }) {
            var workout = draft
            if workout.tzOffsetMinutes == Int.min { workout.tzOffsetMinutes = offset(at: start) }
            workout.day = DayKey(date: workout.start, offsetMinutes: workout.tzOffsetMinutes)
            records[workout.day.index, default: ImportedRecords()].workouts.append(workout)
        }

        var out = MiFitnessImport(rows: rows, badRows: badRows)
        let reported = reports.filter { $0.value.steps != nil || $0.value.activeCalories != nil || $0.value.hrAvg != nil }
        for index in Set(local.keys).union(records.keys).union(reported.keys).union(restingRows.keys).sorted() {
            let day = DayKey(index: index)
            let shift = dayOffset[index] ?? records[index]?.sleeps.first?.tzOffsetMinutes ?? records[index]?.workouts.first?.tzOffsetMinutes
                ?? offset(at: index * 86_400)
            let values = local[index]
            var dayRecords = records[index] ?? ImportedRecords()
            dayRecords.summary = summary(day, offset: shift, minutes: values)
            if let total = reports[index]?.steps {
                out.reportedStepDays += 1
                if total == values.flatMap({ Self.sum($0.steps) }) ?? 0 { out.matchingStepDays += 1 }
            }
            out.days.append(ImportedDayDraft(
                day: day, tzOffsetMinutes: shift, steps: values.map { Self.packed($0.steps) } ?? Data(),
                distance: values.map { Self.packed($0.distance) } ?? Data(), kcal: values.map { Data($0.kcal) } ?? Data(),
                heartRate: values.map { Data($0.heartRate) } ?? Data(), records: dayRecords))
        }
        return out
    }

    /// The day's totals: Xiaomi's daily report, else what the minutes add up to.
    private func summary(_ day: DayKey, offset: Int, minutes: UTCDay?) -> DaySummaryDraft? {
        let report = reports[day.index]
        let pulse = (minutes?.heartRate ?? []).filter { $0 != Packed.none8 }.compactMap { ValidRange.hr(Int($0)) }
        let average = pulse.isEmpty ? nil : Int((Double(pulse.reduce(0, +)) / Double(pulse.count)).rounded())
        let draft = DaySummaryDraft(
            day: day, tzOffsetMinutes: offset, sourceFileID: ImportSource.summaryID(day), fileVersion: 0,
            steps: report?.steps ?? minutes.flatMap { Self.sum($0.steps) },
            activeCalories: report?.activeCalories ?? minutes.flatMap { Self.sum($0.kcal) },
            hrResting: restingRows[day.index] ?? report?.hrResting, hrMin: report?.hrMin ?? pulse.min(),
            hrMax: report?.hrMax ?? pulse.max(), hrAvg: report?.hrAvg ?? average)
        let empty = draft.steps == nil && draft.activeCalories == nil && draft.hrResting == nil && draft.hrAvg == nil
        return empty ? nil : draft
    }

    /// One value a minute from the minute of `bed`; 0 where nothing was measured. Empty when nothing was.
    private func heartRate(from bed: Int, to wake: Int) -> [Int] {
        var any = false
        let values = (bed / 60 ..< max((wake + 59) / 60, bed / 60)).map { minute -> Int in
            guard let v = minutes[minute / 1440]?.heartRate[minute % 1440], v != Packed.none8 else { return 0 }
            any = true
            return Int(v)
        }
        return any ? values : []
    }

    private static func add<T: FixedWidthInteger & UnsignedInteger>(_ value: T, to slot: inout T) {
        guard value != T.max else { return }
        guard slot != T.max else { return slot = value }
        let (sum, overflow) = slot.addingReportingOverflow(value)
        slot = overflow ? T.max - 1 : min(sum, T.max - 1)
    }

    private static func sum<T: FixedWidthInteger & UnsignedInteger>(_ values: [T]) -> Int? {
        var total: Int?
        for v in values where v != T.max { total = (total ?? 0) + Int(v) }
        return total
    }

    private static func packed(_ values: [UInt16]) -> Data {
        var out = Data(capacity: values.count * 2)
        for v in values {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8(v >> 8))
        }
        return out
    }

    // MARK: numbers

    static func integer(_ text: ArraySlice<UInt8>) -> Int? {
        var value = 0, digits = 0
        for c in text {
            guard c >= 48, c <= 57, digits < 18 else { return nil }
            value = value * 10 + Int(c - 48)
            digits += 1
        }
        return digits > 0 ? value : nil
    }

    /// The number under `key` in a flat JSON object, rounded. The half million minute rows are read
    /// with this: a JSON decoder for each would take most of the import's time.
    static func number(_ key: [UInt8], in json: ArraySlice<UInt8>) -> Int? {
        let quote = UInt8(ascii: "\""), space = UInt8(ascii: " ")
        var i = json.startIndex
        let end = json.endIndex
        while i + key.count + 2 < end {
            guard json[i] == quote, json[i + key.count + 1] == quote, json[(i + 1) ..< (i + 1 + key.count)].elementsEqual(key) else {
                i += 1
                continue
            }
            var j = i + key.count + 2
            while j < end, json[j] == space { j += 1 }
            guard j < end, json[j] == UInt8(ascii: ":") else {
                i += 1
                continue
            }
            j += 1
            while j < end, json[j] == space { j += 1 }
            let start = j
            while j < end, json[j] != UInt8(ascii: ","), json[j] != UInt8(ascii: "}"), json[j] != space { j += 1 }
            if let whole = integer(json[start ..< j]) { return whole }
            return Double(String(decoding: json[start ..< j], as: UTF8.self)).flatMap { $0.isFinite && abs($0) < 1e15 ? Int($0.rounded()) : nil }
        }
        return nil
    }
}

/// Splits CSV (RFC 4180) into rows, a piece at a time. The row handed out is only valid during the
/// call: its storage is used again for the next one.
struct CSVReader {
    /// One row's fields, unquoted.
    struct Row {
        fileprivate(set) var bytes: [UInt8] = []
        fileprivate(set) var ends: [Int] = []

        var count: Int { ends.count }

        subscript(i: Int) -> ArraySlice<UInt8> { bytes[(i == 0 ? 0 : ends[i - 1]) ..< ends[i]] }
    }

    private enum State { case plain, quoted, quoteInQuoted }

    /// The longest real row is a night of a few kilobytes.
    static let longestRow = 1 << 20

    private var row = Row()
    private var state = State.plain

    mutating func feed(_ chunk: some Sequence<UInt8>, _ take: (Row) -> Void) throws {
        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")
        for byte in chunk {
            switch state {
            case .quoted:
                if byte == quote { state = .quoteInQuoted } else { row.bytes.append(byte) }
                if row.bytes.count > Self.longestRow { throw MiFitnessExport.Failure.damaged }
                continue
            case .quoteInQuoted:
                if byte == quote {
                    row.bytes.append(byte)
                    state = .quoted
                    continue
                }
                state = .plain
            case .plain:
                break
            }
            switch byte {
            case comma: row.ends.append(row.bytes.count)
            case lineFeed: endRow(take)
            case carriageReturn: break
            case quote where row.bytes.count == (row.ends.last ?? 0): state = .quoted
            default:
                row.bytes.append(byte)
                if row.bytes.count > Self.longestRow { throw MiFitnessExport.Failure.damaged }
            }
        }
    }

    mutating func finish(_ take: (Row) -> Void) throws {
        if state == .quoted { throw MiFitnessExport.Failure.damaged }
        state = .plain
        endRow(take)
    }

    private mutating func endRow(_ take: (Row) -> Void) {
        defer {
            row.bytes.removeAll(keepingCapacity: true)
            row.ends.removeAll(keepingCapacity: true)
        }
        guard !row.bytes.isEmpty || !row.ends.isEmpty else { return }
        row.ends.append(row.bytes.count)
        take(row)
    }
}
