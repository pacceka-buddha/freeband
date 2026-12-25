import Foundation

/// The alarms on the band: Command{17, 0 list / 1 add / 2 change / 4 delete}, payload in field 19.
/// Messages, sources and rules: docs/ALARMS.md. Someone sleeps on this being right, so a list that
/// isn't understood whole counts as no list, and only the band's own list says that a change worked.
enum MiAlarms {
    enum Repeat: Hashable {
        case once, daily
        /// One bit per day, Monday 1 to Sunday 64. Never empty and never all seven, that is `daily`.
        case days(Int)
        /// A repeat that Freeband can keep but not set: the band's mode and days.
        case other(UInt64, UInt64?)
    }

    /// What Freeband understands of an alarm.
    struct Settings: Hashable {
        var hour: Int
        var minute: Int
        var repeats: Repeat
        var isOn: Bool
        /// The band may ring earlier when it finds light sleep.
        var isSmart: Bool
    }

    struct Alarm: Equatable, Identifiable {
        /// Given out by the band; 0 is one too.
        let id: UInt64
        var settings: Settings
    }

    struct List: Equatable {
        /// In the band's order.
        var alarms: [Alarm]
        /// How many alarms the band has room for; nil when it didn't say.
        var limit: Int?
    }

    enum Change: Equatable {
        case add(Settings), edit(Alarm, Settings), delete(Alarm)
    }

    /// Why a change must not be sent.
    enum Obstacle: Equatable {
        /// The band's list couldn't be read.
        case unreadable
        /// The alarms aren't the ones the user was looking at.
        case changed
        case full(Int)
        /// The band didn't say how many alarms it has room for.
        case noLimit
    }

    enum Result: Equatable {
        /// The band's own list is exactly what it should be.
        case done
        /// The list was read again and is as before.
        case unchanged(BandExchange.Answer)
        /// The list was read again and is neither as before nor as it should be.
        case different(missing: [Settings], unexpected: [Settings])
        /// The change went out, but the list couldn't be read afterwards.
        case unknown(BandExchange.Answer?)
        /// Nothing went out.
        case notSent(Obstacle)
        case failed(BandExchange.Trouble)
    }

    // MARK: the week

    static let everyDay = 127

    /// The band's days, 0 Monday to 6 Sunday, from the first day of the user's week
    /// (`Calendar.firstWeekday`, 1 Sunday to 7 Saturday).
    static func week(from firstWeekday: Int) -> [Int] {
        (0..<7).map { ($0 + firstWeekday + 5) % 7 }
    }

    /// Where a day stands in `Calendar`'s weekday names, which start with Sunday.
    static func nameIndex(_ day: Int) -> Int { (day + 1) % 7 }

    /// nil without a day.
    static func repeats(on days: Int) -> Repeat? {
        switch days {
        case everyDay: return .daily
        case 1..<everyDay: return .days(days)
        default: return nil
        }
    }

    // MARK: commands

    static let type: UInt64 = 17
    private static let field = 19
    private static let smart: UInt64 = 1, normal: UInt64 = 2

    static let listCommand = command(0)

    private static func command(_ subtype: UInt64, _ payload: PBWriter? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, type)
        command.varint(2, subtype)
        if let payload { command.message(field, payload) }
        return command.data
    }

    static func addCommand(_ settings: Settings) -> Data {
        var time = PBWriter()
        time.varint(1, UInt64(settings.hour))
        time.varint(2, UInt64(settings.minute))
        let (mode, days) = wire(settings.repeats)
        var details = PBWriter()
        details.message(2, time)
        details.varint(3, mode)
        if let days { details.varint(4, days) }
        details.bool(5, settings.isOn)
        details.varint(7, settings.isSmart ? smart : normal)
        var payload = PBWriter()
        payload.message(2, details)
        return command(1, payload)
    }

    /// The alarm as the band sent it, with only what is new replaced.
    private static func editCommand(_ entry: Entry, _ new: Settings) -> Data {
        let old = entry.settings
        var details = entry.details
        if new.hour != old.hour || new.minute != old.minute {
            var time = entry.time
            time.set(1, varint: UInt64(new.hour))
            time.set(2, varint: UInt64(new.minute))
            details.set(2, bytes: time.data)
        }
        if new.repeats != old.repeats {
            let (mode, days) = wire(new.repeats)
            details.set(3, varint: mode)
            if let days { details.set(4, varint: days) } else { details.remove(4) }
        }
        if new.isOn != old.isOn { details.set(5, varint: new.isOn ? 1 : 0) }
        if new.isSmart != old.isSmart { details.set(7, varint: new.isSmart ? smart : normal) }
        var alarm = entry.alarm
        alarm.set(2, bytes: details.data)
        var payload = PBWriter()
        payload.bytes(3, alarm.data)
        return command(2, payload)
    }

    static func deleteCommand(_ id: UInt64) -> Data {
        var ids = PBWriter()
        ids.varint(1, id)
        var payload = PBWriter()
        payload.message(5, ids)
        return command(4, payload)
    }

    private static func wire(_ repeats: Repeat) -> (mode: UInt64, days: UInt64?) {
        switch repeats {
        case .once: return (0, nil)
        case .daily: return (1, nil)
        case .days(let days): return (5, UInt64(days))
        case .other(let mode, let days): return (mode, days)
        }
    }

    // MARK: the band's list

    /// An alarm as it came, and what Freeband understands of it.
    private struct Entry {
        let id: UInt64
        let alarm, details, time: PBFields
        let settings: Settings
    }

    /// nil when it isn't a list, or when anything in it that matters isn't clear.
    static func list(_ message: PBMessage) -> List? {
        guard let (list, entries) = read(message) else { return nil }
        return List(alarms: entries.map { Alarm(id: $0.id, settings: $0.settings) }, limit: list.varint(2).map { Int(clamping: $0) })
    }

    private static func read(_ message: PBMessage) -> (PBFields, [Entry])? {
        guard message.varints[1] == type, let list = message.message(field)?.blobs[1].flatMap({ PBFields($0) }) else { return nil }
        var entries: [Entry] = []
        for item in list.fields where item.number == 1 {
            guard item.wire == 2, let entry = entry(item.bytes), !entries.contains(where: { $0.id == entry.id }) else { return nil }
            entries.append(entry)
        }
        return (list, entries)
    }

    private static func entry(_ data: Data) -> Entry? {
        guard let alarm = PBFields(data), isPlain(alarm, 1...2), let id = alarm.varint(1),
              let details = alarm.bytes(2).flatMap({ PBFields($0) }), isPlain(details, 2...7),
              let time = details.bytes(2).flatMap({ PBFields($0) }), isPlain(time, 1...2),
              let hour = time.varint(1), hour < 24, let minute = time.varint(2), minute < 60,
              let mode = details.varint(3), let on = details.varint(5), on <= 1 else { return nil }
        let settings = Settings(hour: Int(hour), minute: Int(minute), repeats: repeats(mode, details.varint(4)),
                                isOn: on == 1, isSmart: details.varint(7) == smart)
        return Entry(id: id, alarm: alarm, details: details, time: time, settings: settings)
    }

    /// None of these fields is there twice: which one counts would be a guess.
    private static func isPlain(_ message: PBFields, _ numbers: ClosedRange<Int>) -> Bool {
        let known = message.fields.map(\.number).filter(numbers.contains)
        return Set(known).count == known.count
    }

    private static func repeats(_ mode: UInt64, _ days: UInt64?) -> Repeat {
        switch mode {
        case 0: return .once
        case 1: return .daily
        case 4: return .days(31)
        case 5: return days.flatMap { repeats(on: Int(clamping: $0)) } ?? .other(mode, days)
        default: return .other(mode, days)
        }
    }

    /// The list for the log: a line per alarm, with the fields Freeband doesn't use after it.
    static func summary(_ message: PBMessage) -> [String]? {
        guard (message.varints[2] ?? 0) == 0, let (list, entries) = read(message) else { return nil }
        func rest(_ message: PBFields, without known: Set<Int>) -> String {
            message.fields.filter { !known.contains($0.number) }.map { field in
                " \(field.number)=" + (field.wire == 0 ? "\(field.varint)" : "\(field.bytes.count) bytes")
            }.joined()
        }
        let room = list.varint(2).map { "\($0)" } ?? "?"
        return ["\(entries.count) alarm(s), room for \(room)" + rest(list, without: [1, 2])]
            + entries.map { entry in
                func value(_ number: Int) -> String { entry.details.varint(number).map { "\($0)" } ?? "-" }
                return "  id \(entry.id) " + clock(entry.settings)
                    + " mode \(value(3)) days \(value(4)) on \(value(5)) smart \(value(7))"
                    + rest(entry.details, without: [2, 3, 4, 5, 7]) + rest(entry.alarm, without: [1, 2])
            }
    }

    private static func clock(_ settings: Settings) -> String {
        [settings.hour, settings.minute].map { $0 < 10 ? "0\($0)" : "\($0)" }.joined(separator: ":")
    }

    // MARK: changing

    static func obstacle(to change: Change, seen: [Alarm], in list: List) -> Obstacle? {
        func byID(_ alarms: [Alarm]) -> [Alarm] { alarms.sorted { $0.id < $1.id } }
        guard byID(seen) == byID(list.alarms) else { return .changed }
        switch change {
        case .add:
            guard let limit = list.limit else { return .noLimit }
            return list.alarms.count < limit ? nil : .full(limit)
        case .edit(let alarm, _), .delete(let alarm):
            return list.alarms.contains(alarm) ? nil : .changed
        }
    }

    /// The command for a change, from the list the band just sent; nil when nothing may or needs to go out.
    private static func command(for change: Change, seen: [Alarm], _ message: PBMessage) -> Data? {
        guard let list = list(message), obstacle(to: change, seen: seen, in: list) == nil else { return nil }
        switch change {
        case .add(let settings): return addCommand(settings)
        case .delete(let alarm): return deleteCommand(alarm.id)
        case .edit(let alarm, let settings):
            guard alarm.settings != settings, let entry = read(message)?.1.first(where: { $0.id == alarm.id }) else { return nil }
            return editCommand(entry, settings)
        }
    }

    /// The band's yes or no. nil for a message about another alarm than the one that was changed.
    static func answer(_ message: PBMessage, to change: Change?) -> BandExchange.Answer? {
        if let status = message.varints[100], status != 0 { return .refused(status) }
        let payload = message.message(field)
        if let error = payload?.varints[8] { return .refused(error) }
        if let id = payload?.varints[4] {
            if case .edit(let alarm, _)? = change, id != alarm.id { return nil }
            return .accepted
        }
        return message.varints[100] == 0 ? .accepted : .unclear
    }

    /// Reads the list, and with a change makes it and reads the list again. `seen` are the alarms the
    /// user decided on. `onEnd` gets the band's latest list (nil when it couldn't be read) and what
    /// became of the change.
    static func exchange(_ change: Change?, seen: [Alarm], onEnd: @escaping (List?, Result) -> Void) -> BandExchange {
        // A Band 9 answers a change with 17/2; some sources name 17/5 (docs/ALARMS.md 2.2).
        var others: Set<UInt64> = []
        if case .edit? = change { others = [5] }
        return BandExchange("alarms", question: listCommand, change: { message in
            change.flatMap { command(for: $0, seen: seen, message) }
        }, otherReplies: others, answer: { answer($0, to: change) }, summary: summary) { report in
            onEnd((report.sent ? report.after : report.before).flatMap(list), result(of: change, seen: seen, report))
        }
    }

    static func result(of change: Change?, seen: [Alarm], _ report: BandExchange.Report) -> Result {
        guard report.sent, let change, let before = report.before.flatMap(list) else {
            if let trouble = report.trouble { return .failed(trouble) }
            guard let list = report.before.flatMap(list) else { return .notSent(.unreadable) }
            return change.flatMap { obstacle(to: $0, seen: seen, in: list) }.map(Result.notSent) ?? .done
        }
        guard let after = report.after.flatMap(list) else { return .unknown(report.answer) }
        // The band may number its alarms anew, so what they are set to counts, not their ids.
        let old = before.alarms.map(\.settings), new = after.alarms.map(\.settings)
        var wanted = old
        switch change {
        case .add(let settings): wanted.append(settings)
        case .delete(let alarm): wanted = without(wanted, [alarm.settings])
        case .edit(let alarm, let settings): wanted = without(wanted, [alarm.settings]) + [settings]
        }
        let missing = without(wanted, new), unexpected = without(new, wanted)
        if missing.isEmpty, unexpected.isEmpty { return .done }
        if without(old, new).isEmpty, without(new, old).isEmpty { return .unchanged(report.answer ?? .silent) }
        return .different(missing: missing, unexpected: unexpected)
    }

    /// The first list without the second one's entries, each taken out once.
    private static func without(_ all: [Settings], _ some: [Settings]) -> [Settings] {
        var rest = all
        for settings in some {
            if let at = rest.firstIndex(of: settings) { rest.remove(at: at) }
        }
        return rest
    }
}
