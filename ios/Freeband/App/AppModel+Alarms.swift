import SwiftUI

// The Alarms screen's state and the session behind it (docs/ALARMS.md).

extension Band {
    /// Only the model it is meant to be tested on: a wrong alarm means someone oversleeps.
    var supportsAlarms: Bool { Self.family(name: name, model: model) == .band9 }
}

extension MiAlarms.Settings {
    /// "07:30" or "7:30 AM", as the phone shows times.
    var time: String { FBFormat.time(Self.date(hour: hour, minute: minute)) }

    /// "Once", "Every day", "Mon, Tue and Fri".
    var days: String {
        switch repeats {
        case .once: return String(localized: "Once")
        case .daily: return String(localized: "Every day")
        case .days(let days):
            let names = Calendar.current.shortWeekdaySymbols
            return FBFormat.list(MiAlarms.week(from: Calendar.current.firstWeekday).filter { days & 1 << $0 != 0 }
                .map { names[MiAlarms.nameIndex($0)] })
        case .other: return String(localized: "A repeat set on the band")
        }
    }

    /// The alarm in a sentence: "07:30 (Every day)".
    var title: String { "\(time) (\(days))" }

    /// The time on a day without a clock change, for showing and picking it.
    static func date(hour: Int, minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: hour, minute: minute)) ?? Date()
    }
}

/// The alarms as the band last listed them, for as long as the screen is open.
@MainActor
final class AlarmList: ObservableObject {
    /// nil until the band has listed them.
    @Published private(set) var list: MiAlarms.List?
    /// Something may have changed since `list` was read, and reading it again didn't work.
    @Published private(set) var isOld = false
    /// What came of the last try, when there is something to say.
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    /// The alarm that is being changed.
    @Published private(set) var changing: UInt64?

    fileprivate func begin(_ change: MiAlarms.Change?) {
        isWorking = true
        message = nil
        switch change {
        case .edit(let alarm, _)?, .delete(let alarm)?: changing = alarm.id
        default: changing = nil
        }
    }

    fileprivate func end(_ message: String?) {
        isWorking = false
        changing = nil
        self.message = message
    }

    fileprivate func show(_ list: MiAlarms.List?) {
        if let list { self.list = list }
        isOld = list == nil
    }
}

extension AppModel {
    /// Reads the band's alarms into `alarms`; with a change, makes it and reads them again. The page
    /// only ever shows what the band answered.
    func updateAlarms(_ alarms: AlarmList, on band: Band, _ change: MiAlarms.Change? = nil) {
        guard !alarms.isWorking else { return }
        alarms.begin(change)
        let seen = alarms.list?.alarms ?? []
        if DemoData.isActive {
            let (list, result) = MiAlarms.demo(change, in: alarms.list ?? MiAlarms.demoList)
            alarms.show(list)
            alarms.end(Self.text(result, change, lost: nil))
            return
        }
        let exchange = MiAlarms.exchange(change, seen: seen) { [weak self] list, result in
            var lost: String?
            if case .failed(let error)? = self?.link.lastOutcome { lost = error.message }
            alarms.show(list)
            alarms.end(Self.text(result, change, lost: lost))
        }
        guard band.supportsAlarms, start(band, .exchange(exchange)) else {
            alarms.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    /// `lost` is why the session failed, if it did.
    private static func text(_ result: MiAlarms.Result, _ change: MiAlarms.Change?, lost: String?) -> String? {
        switch result {
        case .done:
            switch change {
            case .add(let alarm)?, .edit(_, let alarm)?:
                return alarm.isOn ? String(localized: "The band lists the alarm \(alarm.title), turned on.")
                    : String(localized: "The band lists the alarm \(alarm.title), turned off.")
            case .delete(let alarm)?: return String(localized: "The band no longer lists the alarm \(alarm.settings.title).")
            case nil: return nil
            }
        case .unchanged(.refused): return String(localized: "The band refused the change. Its alarms are as they were.")
        case .unchanged(.silent): return String(localized: "The band didn't answer. Its alarms are as they were.")
        case .unchanged: return String(localized: "The band answered, but its alarms are as they were.")
        case .different(let missing, let unexpected):
            func names(_ alarms: [MiAlarms.Settings]) -> String {
                FBFormat.list(alarms.map { $0.isOn ? $0.title : String(localized: "\($0.title), turned off") })
            }
            var parts = [String(localized: "The band's alarms are not what they should be now. Check them on the band.")]
            if !missing.isEmpty { parts.append(String(localized: "Missing: \(names(missing)).")) }
            if !unexpected.isEmpty { parts.append(String(localized: "Not expected: \(names(unexpected)).")) }
            return parts.joined(separator: " ")
        case .unknown:
            return String(localized: "The band's alarms couldn't be read after the change. Read them again before you rely on one.")
        case .notSent(.changed):
            return String(localized: "The alarms on the band were no longer the ones shown here, so nothing was changed. These are the alarms now.")
        case .notSent(.full(let limit)):
            return String(localized: "The band has room for \(limit) alarms, and all of it is used. Delete one first.")
        case .notSent(.noLimit):
            return String(localized: "The band didn't say how many alarms it has room for, so Freeband doesn't add one.")
        case .notSent(.unreadable):
            return String(localized: "Freeband doesn't understand the band's list of alarms, so it doesn't change any. The log in Diagnostics has the list.")
        case .failed(.refused(let status)):
            return String(localized: "The band refused to list its alarms (code \(Int(clamping: status))).")
        case .failed(.silent):
            return BandLink.LinkError.timeout.message
        case .failed(.interrupted):
            return lost ?? BandLink.LinkError.notRead.message
        }
    }
}

/// Made-up alarms for demo data, and a band that does what it is asked.
extension MiAlarms {
    static let demoList = List(alarms: [
        Alarm(id: 2, settings: Settings(hour: 9, minute: 0, repeats: .days(96), isOn: false, isSmart: false)),
        Alarm(id: 0, settings: Settings(hour: 6, minute: 45, repeats: .days(31), isOn: true, isSmart: true)),
        Alarm(id: 1, settings: Settings(hour: 22, minute: 30, repeats: .daily, isOn: true, isSmart: false)),
        Alarm(id: 3, settings: Settings(hour: 0, minute: 5, repeats: .once, isOn: true, isSmart: false)),
    ], limit: 10)

    static func demo(_ change: Change?, in list: List) -> (List, Result) {
        guard let change else { return (list, .done) }
        if let obstacle = obstacle(to: change, seen: list.alarms, in: list) { return (list, .notSent(obstacle)) }
        var list = list
        switch change {
        case .add(let settings):
            let id = (0...UInt64(list.alarms.count)).first { id in !list.alarms.contains { $0.id == id } } ?? 0
            list.alarms.append(Alarm(id: id, settings: settings))
        case .edit(let alarm, let settings): list.alarms = list.alarms.map { $0.id == alarm.id ? Alarm(id: $0.id, settings: settings) : $0 }
        case .delete(let alarm): list.alarms.removeAll { $0.id == alarm.id }
        }
        return (list, .done)
    }
}
