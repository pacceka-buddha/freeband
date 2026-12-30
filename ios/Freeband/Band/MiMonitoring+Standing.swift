import Foundation

/// The band's reminder to stand up (docs/CAPABILITIES.md §9.4): {on 1, start 2, end 3, quiet 4,
/// stretch guide 5, quiet start 6, quiet end 7}, a time being {hour 1, minute 2}. It is one of the
/// settings in `MiMonitoring`, so the same rule holds: change the band's own bytes, keep every
/// field that isn't being changed.
extension MiMonitoring {
    /// A time of day as the band stores it.
    struct ClockTime: Hashable, Comparable {
        var hour: Int
        var minute: Int

        static func < (a: ClockTime, b: ClockTime) -> Bool { (a.hour, a.minute) < (b.hour, b.minute) }

        var isValid: Bool { (0..<24).contains(hour) && (0..<60).contains(minute) }
    }

    /// The reminder as the band reports it; nil where it reports nothing that can be read.
    struct Standing: Equatable {
        var on: Bool
        var start: ClockTime?
        var end: ClockTime?
        /// Whether there are no reminders for part of the day, meant for a lunch break.
        var quiet: Bool?
        var quietStart: ClockTime?
        var quietEnd: ClockTime?
    }

    /// What to change. nil leaves the band's value.
    struct StandingChange: Equatable {
        var on: Bool?
        var start: ClockTime?
        var end: ClockTime?
        var quiet: Bool?
        var quietStart: ClockTime?
        var quietEnd: ClockTime?
    }

    /// Times Freeband doesn't write: no source says what a band does with them.
    enum StandingProblem: Equatable {
        case endNotAfterStart, quietEndNotAfterStart, quietOutsideHours
    }

    /// Gadgetbridge's quiet period, for a band that reports none when it is turned on.
    static let defaultQuietStart = ClockTime(hour: 12, minute: 0)
    static let defaultQuietEnd = ClockTime(hour: 14, minute: 0)

    /// nil when the reply doesn't say whether the reminder is on.
    static func standing(_ body: Data) -> Standing? {
        guard let f = PBFields(body), let on = f.varint(1) else { return nil }
        return Standing(on: on == 1, start: time(f, 2), end: time(f, 3), quiet: f.varint(4).map { $0 == 1 },
                        quietStart: time(f, 6), quietEnd: time(f, 7))
    }

    private static func time(_ fields: PBFields, _ number: Int) -> ClockTime? {
        guard let inner = fields.bytes(number).flatMap(PBFields.init) else { return nil }
        let time = ClockTime(hour: Int(clamping: inner.varint(1) ?? 0), minute: Int(clamping: inner.varint(2) ?? 0))
        return time.isValid ? time : nil
    }

    /// The quiet period counts only while it is on. The hours and the quiet period may share an
    /// edge.
    static func problem(_ standing: Standing) -> StandingProblem? {
        if let start = standing.start, let end = standing.end, end <= start { return .endNotAfterStart }
        guard standing.quiet == true, let from = standing.quietStart, let to = standing.quietEnd else { return nil }
        if to <= from { return .quietEndNotAfterStart }
        if let start = standing.start, from < start { return .quietOutsideHours }
        if let end = standing.end, to > end { return .quietOutsideHours }
        return nil
    }

    /// What the screen shows: the band's values with the edits that aren't written yet over them.
    static func standing(_ band: Standing, with edit: StandingChange) -> Standing {
        var shown = band
        if let on = edit.on { shown.on = on }
        if let start = edit.start { shown.start = start }
        if let end = edit.end { shown.end = end }
        if let quiet = edit.quiet { shown.quiet = quiet }
        if let time = edit.quietStart { shown.quietStart = time }
        if let time = edit.quietEnd { shown.quietEnd = time }
        if edit.quiet == true {
            shown.quietStart = shown.quietStart ?? defaultQuietStart
            shown.quietEnd = shown.quietEnd ?? defaultQuietEnd
        }
        return shown
    }

    /// The edits as they go to the band: a quiet period turned on goes with the times shown for it.
    static func change(_ band: Standing, saving edit: StandingChange) -> StandingChange {
        var change = edit
        if edit.quiet == true {
            let shown = standing(band, with: edit)
            if band.quietStart == nil { change.quietStart = shown.quietStart }
            if band.quietEnd == nil { change.quietEnd = shown.quietEnd }
        }
        return change
    }

    /// The setting with these changes. nil (nothing to send) when the band didn't report the
    /// reminder, when a time can't be read or isn't one, or when new times would leave a `problem`.
    /// Turning something on or off by itself never moves a time.
    static func standing(_ body: Data, _ change: StandingChange) -> Data? {
        guard standing(body) != nil, var f = PBFields(body) else { return nil }
        if let on = change.on { f.set(1, varint: on ? 1 : 0) }
        if let quiet = change.quiet { f.set(4, varint: quiet ? 1 : 0) }
        let times = [(2, change.start), (3, change.end), (6, change.quietStart), (7, change.quietEnd)]
        for case (let number, let time?) in times {
            guard time.isValid else { return nil }
            var inner = PBFields()
            if let old = f.bytes(number) {
                // Bytes that can't be read are not replaced by a guess.
                guard let read = PBFields(old) else { return nil }
                inner = read
            }
            inner.set(1, varint: UInt64(time.hour))
            inner.set(2, varint: UInt64(time.minute))
            f.set(number, bytes: inner.data)
        }
        let newTimes = change.quiet == true || times.contains { $0.1 != nil }
        if newTimes, let after = standing(f.data), problem(after) != nil { return nil }
        return f.data
    }
}
