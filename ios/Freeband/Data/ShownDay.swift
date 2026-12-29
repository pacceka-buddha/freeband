import Foundation

/// Which of a day's rows count, and the numbers the screens take from them. In one place, so that
/// Today, Sleep, Trends and the exported files (DataExport.swift) can't say different things.
enum ShownDay {
    /// Of several daily summaries the one with the most steps, and of two with as many the later.
    static func counts(_ summary: DaySummary, over other: DaySummary?) -> Bool {
        (summary.steps ?? -1) >= (other?.steps ?? -1)
    }

    static func summary(_ rows: [DaySummary]) -> DaySummary? {
        rows.reduce(nil) { best, row in counts(row, over: best) ? row : best }
    }

    /// The night: the longest sleep that is not a nap. `rows`: the primary sleeps that end on the day.
    static func mainSleep(_ rows: [SleepRecord]) -> SleepRecord? {
        rows.filter { !$0.isNap }.max { $0.wakeTime.timeIntervalSince($0.bedTime) < $1.wakeTime.timeIntervalSince($1.bedTime) }
    }

    static func sleepMinutes(_ result: DayScoreResult?, _ night: SleepRecord?) -> Double? {
        result?.sleep.metrics?.totalSleepMinutes ?? night?.totalSleepMinutes.map(Double.init)
    }

    static func activeMinutes(_ result: DayScoreResult?) -> Int? {
        result?.strain.map { $0.zoneMinutes.dropFirst().reduce(0, +) }
    }

    static func restingHR(_ score: DailyScore?, _ summary: DaySummary?) -> Double? {
        score?.rhr ?? ValidRange.hr(summary?.hrResting).map(Double.init)
    }

    static func bloodOxygen(_ result: DayScoreResult?, _ summary: DaySummary?) -> Double? {
        result?.spo2?.average ?? ValidRange.spo2(summary?.spo2Avg).map(Double.init)
    }

    /// Hours with a stand, of the 24 the band marks; nil when it sent no such map, 0 when it stood in none.
    static func standHours(_ summary: DaySummary?) -> Int? { summary?.standingMask?.nonzeroBitCount }

    /// The band's vitality number (docs/ACTIVITY.md 6.2.1); only summaries of version 5 have one.
    static func vitality(_ summary: DaySummary?) -> Int? { summary?.vitalityCurrent }

    /// The 7 days ending on `day`, it last, of a number only some bands send; nil when none of them
    /// has it, so that such a band gets no empty tile.
    static func week(_ value: (DayKey) -> Double?, ending day: DayKey) -> [Double?]? {
        let week = (0 ..< 7).reversed().map { value(day.adding(days: -$0)) }
        return week.contains { $0 != nil } ? week : nil
    }

    /// How much of a day came with an import: nil for none, true for a part.
    static func partlyImported(minutes: MinuteDay?, summary: DaySummary?, night: SleepRecord?) -> Bool? {
        let imported = [minutes?.isImported,
                        summary.map { ImportSource.isImported($0.sourceFileID) },
                        night.map { ImportSource.isImported($0.sourceFileID) }].compactMap { $0 }
        guard imported.contains(true) || minutes?.hasImported == true else { return nil }
        return imported.contains(false)
    }
}
