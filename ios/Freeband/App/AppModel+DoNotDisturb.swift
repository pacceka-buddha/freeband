import SwiftUI

// The Do Not Disturb page's state and the session behind it (docs/DO-NOT-DISTURB.md).

extension MiSchedule.Time {
    /// The time on a day without a clock change, for showing and picking it.
    var date: Date { MiAlarms.Settings.date(hour: hour, minute: minute) }

    /// "22:00" or "10:00 PM", as the phone shows times.
    var text: String { FBFormat.time(date) }

    init(_ date: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let clock = calendar.dateComponents([.hour, .minute], from: date)
        self.init(hour: clock.hour ?? 0, minute: clock.minute ?? 0)
    }
}

/// The setting as the band last reported it, for as long as the page is open.
@MainActor
final class DoNotDisturbState: ObservableObject {
    /// nil until the band has reported it.
    @Published private(set) var setting: MiDoNotDisturb.Setting?
    /// Something may have changed since `setting` was read, and reading it again didn't work.
    @Published private(set) var isOld = false
    /// What came of the last try, when there is something to say.
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    /// The mode that is being set.
    @Published private(set) var changing: MiSchedule.Mode?
    /// The band has reported the smart mode. Only then is it offered.
    @Published private(set) var hasSmart = false

    fileprivate func begin(_ change: MiDoNotDisturb.Change?) {
        isWorking = true
        message = nil
        changing = change?.applied(to: MiSchedule(mode: .off)).mode
    }

    fileprivate func end(_ message: String?) {
        isWorking = false
        changing = nil
        self.message = message
    }

    fileprivate func show(_ setting: MiDoNotDisturb.Setting?) {
        if let setting {
            self.setting = setting
            if setting.schedule.mode == .smart { hasSmart = true }
        }
        isOld = setting == nil
    }
}

extension AppModel {
    /// Reads the band's Do Not Disturb into `state`; with a change, makes it and reads it again.
    /// The page only ever shows what the band answered.
    func updateDoNotDisturb(_ state: DoNotDisturbState, on band: Band, _ change: MiDoNotDisturb.Change? = nil) {
        guard !state.isWorking else { return }
        let seen = state.setting?.schedule
        state.begin(change)
        if DemoData.isActive {
            let (setting, result) = MiDoNotDisturb.demo(change, on: state.setting)
            state.show(setting)
            state.end(Self.text(result, change, setting, lost: nil))
            return
        }
        let exchange = MiDoNotDisturb.exchange(change, seen: seen) { [weak self] setting, result in
            var lost: String?
            if case .failed(let error)? = self?.link.lastOutcome { lost = error.message }
            state.show(setting)
            state.end(Self.text(result, change, setting, lost: lost))
        }
        guard start(band, .exchange(exchange)) else {
            state.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    /// `setting` is what the band reported last, `lost` why the session failed, if it did.
    private static func text(_ result: MiDoNotDisturb.Result, _ change: MiDoNotDisturb.Change?,
                             _ setting: MiDoNotDisturb.Setting?, lost: String?) -> String? {
        switch result {
        case .done:
            guard change != nil, let schedule = setting?.schedule else { return nil }
            switch schedule.mode {
            case .off: return String(localized: "The band reports Do Not Disturb off.")
            case .on: return String(localized: "The band reports Do Not Disturb on.")
            case .smart: return String(localized: "The band reports Do Not Disturb in smart mode.")
            case .scheduled:
                guard let start = schedule.start, let end = schedule.end else { return nil }
                return String(localized: "The band reports Do Not Disturb scheduled from \(start.text) to \(end.text).")
            }
        case .unchanged(.refused): return String(localized: "The band refused the change. Do Not Disturb is as it was.")
        case .unchanged(.silent): return String(localized: "The band didn't answer the change. Do Not Disturb is as it was.")
        case .unchanged: return String(localized: "The band answered, but Do Not Disturb is as it was.")
        case .different: return String(localized: "The band now reports something else than what was asked for. This is what it reports.")
        case .unknown:
            let unknown = String(localized: "Do Not Disturb couldn't be read after the change. Read it again before you rely on it.")
            return lost.map { $0 + " " + unknown } ?? unknown
        case .notSent(.changed):
            return String(localized: "Do Not Disturb on the band had changed, so nothing was sent. This is how it is now.")
        case .notSent(.unreadable):
            return String(localized: "Freeband can't read this band's Do Not Disturb, so there is nothing to change here. The log in Diagnostics has the band's answer.")
        case .notShared:
            return String(localized: "This band doesn't share its Do Not Disturb with Freeband. Change it on the band itself.")
        case .failed(.refused(let status)):
            return String(localized: "This band's Do Not Disturb can't be read: the band refused (code \(Int(clamping: status))).")
        case .failed(.silent):
            return String(localized: "The band didn't answer, so its Do Not Disturb couldn't be read.")
        case .failed(.interrupted):
            return lost ?? BandLink.LinkError.notRead.message
        }
    }
}

/// A made-up setting for demo data, and a band that does what it is asked. A DEBUG build takes
/// `-simulate-dnd silent`, `notshared`, `unreadable` or `smart` for the other ways a band can answer.
extension MiDoNotDisturb {
    static func demo(_ change: Change?, on current: Setting?) -> (Setting?, Result) {
        var setting = current ?? Setting(schedule: MiSchedule(mode: .scheduled, start: .init(hour: 22, minute: 0),
                                                              end: .init(hour: 7, minute: 0)))
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let at = args.firstIndex(of: "-simulate-dnd"), at + 1 < args.count {
            switch args[at + 1] {
            case "silent": return (nil, .failed(.silent))
            case "notshared": return (nil, .notShared)
            case "unreadable": return (nil, .notSent(.unreadable))
            case "smart" where current == nil:
                setting.schedule.mode = .smart
                setting.repeatDays = 127
            default: break
            }
        }
        #endif
        if let change { setting.schedule = change.applied(to: setting.schedule) }
        return (setting, .done)
    }
}
