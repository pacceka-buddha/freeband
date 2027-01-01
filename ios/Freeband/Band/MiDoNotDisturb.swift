import Foundation

/// When something on the band is on: the mode and, for a schedule, from when to when. Do Not
/// Disturb keeps it in fields 1, 2 and 3 of its message, and raise to wake seems to have the same
/// three (docs/DO-NOT-DISTURB.md 2.1).
struct MiSchedule: Hashable {
    enum Mode: UInt64, Hashable { case on = 0, scheduled = 1, off = 2, smart = 3 }

    struct Time: Hashable {
        var hour: Int
        var minute: Int
    }

    var mode: Mode
    /// Both are there in a schedule; otherwise the band may keep them or leave them out.
    var start: Time?
    var end: Time?

    init(mode: Mode, start: Time? = nil, end: Time? = nil) {
        self.mode = mode
        self.start = start
        self.end = end
    }

    /// nil when anything in the three fields isn't clear.
    init?(_ fields: PBFields) {
        guard fields.hasNoTwice(1...3), let mode = fields.varint(1).flatMap(Mode.init(rawValue:)) else { return nil }
        var times: [Int: Time] = [:]
        for field in fields.fields where field.number == 2 || field.number == 3 {
            guard field.wire == 2, let time = Self.time(field.bytes) else { return nil }
            times[field.number] = time
        }
        if mode == .scheduled, times.count < 2 { return nil }
        self.init(mode: mode, start: times[2], end: times[3])
    }

    private static func time(_ data: Data) -> Time? {
        guard let time = PBFields(data), time.hasNoTwice(1...2),
              let hour = time.varint(1), hour < 24, let minute = time.varint(2), minute < 60 else { return nil }
        return Time(hour: Int(hour), minute: Int(minute))
    }

    /// Puts into the band's own message only what differs from it.
    func write(into fields: inout PBFields) {
        if fields.varint(1) != mode.rawValue { fields.set(1, varint: mode.rawValue) }
        for (number, new) in [(2, start), (3, end)] {
            let old = fields.bytes(number)
            guard let new, new != old.flatMap(Self.time) else { continue }
            var time = old.flatMap { PBFields($0) } ?? PBFields()
            time.set(1, varint: UInt64(new.hour))
            time.set(2, varint: UInt64(new.minute))
            fields.set(number, bytes: time.data)
        }
    }
}

extension PBFields {
    /// None of these fields is there twice: which one counts would be a guess.
    fileprivate func hasNoTwice(_ numbers: ClosedRange<Int>) -> Bool {
        let known = fields.map(\.number).filter(numbers.contains)
        return Set(known).count == known.count
    }
}

/// The band's own Do Not Disturb: Command{2, 22 get / 23 set}, in system(4).timing_setting(11).
/// Messages, sources and rules: docs/DO-NOT-DISTURB.md. An answer that isn't understood whole
/// counts as none, and only the band's own answer says that a change worked.
enum MiDoNotDisturb {
    struct Setting: Equatable {
        var schedule: MiSchedule
        /// The band's repeat days as it sends them, nil when it doesn't. No source says which bit
        /// is which day, so they are never changed.
        var repeatDays: UInt64?
    }

    enum Change: Equatable {
        case off, on, smart
        case schedule(start: MiSchedule.Time, end: MiSchedule.Time)

        /// The schedule as it is to be afterwards. Off, on and smart leave the times alone.
        func applied(to old: MiSchedule) -> MiSchedule {
            var new = old
            switch self {
            case .off: new.mode = .off
            case .on: new.mode = .on
            case .smart: new.mode = .smart
            case .schedule(let start, let end): new = MiSchedule(mode: .scheduled, start: start, end: end)
            }
            return new
        }
    }

    /// Why a change must not be sent.
    enum Obstacle: Equatable {
        /// The band's answer couldn't be read.
        case unreadable
        /// The setting isn't the one the user was looking at.
        case changed
    }

    enum Result: Equatable {
        /// The band reports what was asked for, or nothing was to be changed.
        case done
        /// Read again and as before.
        case unchanged(BandExchange.Answer)
        /// Read again and neither as before nor as asked for.
        case different
        /// The change went out, but the setting couldn't be read afterwards.
        case unknown(BandExchange.Answer?)
        /// Nothing went out.
        case notSent(Obstacle)
        /// The band answers other things, but not this: it doesn't share the setting.
        case notShared
        case failed(BandExchange.Trouble)
    }

    // MARK: commands

    static let type: UInt64 = 2
    private static let readSubtype: UInt64 = 22, writeSubtype: UInt64 = 23
    private static let system = 4, timingSetting = 11
    /// How long the band gets to answer a change. No source says that it answers at all.
    private static let changeWait: TimeInterval = 5

    static let readCommand = command(readSubtype)

    private static func command(_ subtype: UInt64, _ payload: PBWriter? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, type)
        command.varint(2, subtype)
        if let payload { command.message(system, payload) }
        return command.data
    }

    /// The band's own message with only what is new replaced; nil when its answer isn't clear.
    static func command(_ change: Change, for message: PBMessage) -> Data? {
        guard let current = setting(message), var fields = timing(message) else { return nil }
        change.applied(to: current.schedule).write(into: &fields)
        var payload = PBWriter()
        payload.bytes(timingSetting, fields.data)
        return command(writeSubtype, payload)
    }

    // MARK: the band's answers

    /// The timing_setting of an answer to the question, as it came.
    private static func timing(_ message: PBMessage) -> PBFields? {
        guard message.varints[1] == type, message.varints[2] == readSubtype,
              message.fieldNumbers.filter({ $0 == system }).count == 1,
              let payload = message.blobs[system].flatMap({ PBFields($0) }) else { return nil }
        let found = payload.fields.filter { $0.number == timingSetting }
        guard found.count == 1, found[0].wire == 2 else { return nil }
        return PBFields(found[0].bytes)
    }

    /// nil when it isn't the setting, or when anything in it that matters isn't clear.
    static func setting(_ message: PBMessage) -> Setting? {
        guard let fields = timing(message), let schedule = MiSchedule(fields), fields.hasNoTwice(4...5),
              fields.fields.allSatisfy({ !(4...5).contains($0.number) || $0.wire == 0 }) else { return nil }
        return Setting(schedule: schedule, repeatDays: fields.varint(4))
    }

    /// The band's yes or no. nil for a 2/23 the band sends on its own, which carries the setting
    /// and no status.
    static func answer(_ message: PBMessage) -> BandExchange.Answer? {
        if let status = message.varints[100] { return status == 0 ? .accepted : .refused(status) }
        let payload = message.blobs[system].flatMap { PBFields($0) }
        return payload?.bytes(timingSetting) == nil ? .unclear : nil
    }

    // MARK: asking and changing

    /// Reads the setting, and with a change makes it and reads again. `seen` is what the user
    /// decided on. `onEnd` gets what the band reported last (nil when it couldn't be read) and
    /// what became of the change.
    static func exchange(_ change: Change?, seen: MiSchedule?, onEnd: @escaping (Setting?, Result) -> Void) -> BandExchange {
        // No summary: the log then has every answer whole.
        BandExchange("do not disturb", question: readCommand, change: { message in
            guard let change, let current = setting(message)?.schedule, current == seen,
                  change.applied(to: current) != current else { return nil }
            return command(change, for: message)
        }, changeWait: changeWait, check: MiAuth.batteryCommand(), answer: answer, summary: { _ in nil }) { report in
            onEnd((report.sent ? report.after : report.before).flatMap(setting), result(of: change, seen: seen, report))
        }
    }

    static func result(of change: Change?, seen: MiSchedule?, _ report: BandExchange.Report) -> Result {
        let read = report.before.flatMap(setting)
        guard report.sent, let change, let before = read else {
            if report.trouble == .silent, report.connectionWorks { return .notShared }
            if let trouble = report.trouble { return .failed(trouble) }
            guard let read else { return .notSent(.unreadable) }
            return change != nil && read.schedule != seen ? .notSent(.changed) : .done
        }
        guard let after = report.after.flatMap(setting)?.schedule else { return .unknown(report.answer) }
        if change.applied(to: after) == after { return .done }
        return after == before.schedule ? .unchanged(report.answer ?? .silent) : .different
    }
}
