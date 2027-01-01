import Foundation

// The Body and goals screen's state and the sessions behind it (docs/BODY-GOALS.md).

/// What the band has said, for as long as the screen is open.
@MainActor
final class BandGoals: ObservableObject {
    /// The goal alert and the third goal as the band last gave them. No entry, no row.
    @Published fileprivate(set) var values: [MiGoals.Setting: UInt64] = [:]
    @Published fileprivate(set) var isReading = false
    /// The setting that is being written.
    @Published fileprivate(set) var changing: MiGoals.Setting?
    @Published fileprivate(set) var isSending = false
    /// What came of the last try, when there is something to say.
    @Published var sendMessage: String?
    @Published fileprivate(set) var settingMessage: String?

    var isWorking: Bool { isReading || isSending || changing != nil }
}

extension AppModel {
    /// Reads the goal alert and the third goal. Nothing is changed.
    func readGoalSettings(_ goals: BandGoals, on band: Band) {
        guard !goals.isWorking else { return }
        goals.settingMessage = nil
        if DemoData.isActive {
            goals.values = [.alert: 1, .third: MiGoals.movingID]
            return
        }
        goals.isReading = true
        readGoalSettings(goals, on: band, MiGoals.Setting.allCases[...])
    }

    /// One session each: a band that doesn't answer one of them still gets asked the other.
    private func readGoalSettings(_ goals: BandGoals, on band: Band, _ rest: ArraySlice<MiGoals.Setting>) {
        guard let setting = rest.first else {
            goals.isReading = false
            return
        }
        let exchange = MiGoals.exchange(setting) { [weak self] value, result in
            // Without a connection the next one would fare no better. What was read before stays.
            if case .failed(.interrupted) = result {
                goals.settingMessage = self?.lostConnection
                goals.isReading = false
                return
            }
            goals.values[setting] = value
            // A moment for iOS to drop the connection that just ended.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self?.readGoalSettings(goals, on: band, rest.dropFirst())
            }
        }
        guard start(band, .exchange(exchange)) else {
            goals.isReading = false
            goals.settingMessage = String(localized: "Could not start. Check the band connection and try again.")
            return
        }
    }

    /// Writes one setting and reads it again. The row only ever shows what the band answered.
    func setGoalSetting(_ goals: BandGoals, on band: Band, _ setting: MiGoals.Setting, to new: UInt64) {
        guard !goals.isWorking, goals.values[setting] != new else { return }
        goals.settingMessage = nil
        if DemoData.isActive {
            goals.values[setting] = new
            return
        }
        goals.changing = setting
        let exchange = MiGoals.exchange(setting, change: new) { [weak self] value, result in
            goals.changing = nil
            // A session that failed before anything went out leaves the row as it was. After a write that
            // couldn't be read back the value is nil: the row goes until it is read again.
            if case .failed = result {} else { goals.values[setting] = value }
            goals.settingMessage = Self.text(result, lost: self?.lostConnection)
        }
        guard start(band, .exchange(exchange)) else {
            goals.changing = nil
            goals.settingMessage = String(localized: "Could not start. Check the band connection and try again.")
            return
        }
    }

    /// Sends the body details and goals, once, because the user said so.
    func sendBodyGoals(_ goals: BandGoals, on band: Band, _ details: MiGoals.Details) {
        guard !goals.isWorking else { return }
        goals.sendMessage = nil
        if DemoData.isActive {
            goals.sendMessage = Self.text(.accepted, lost: nil)
            return
        }
        goals.isSending = true
        let exchange = MiGoals.send(details) { [weak self] result in
            goals.isSending = false
            goals.sendMessage = Self.text(result, lost: self?.lostConnection)
        }
        guard start(band, .exchange(exchange)) else {
            goals.isSending = false
            goals.sendMessage = String(localized: "Could not start. Check the band connection and try again.")
            return
        }
    }

    /// Why the session failed, if it did.
    private var lostConnection: String {
        if case .failed(let error)? = link.lastOutcome { return error.message }
        return BandLink.LinkError.notRead.message
    }

    private static func text(_ result: MiGoals.SendResult, lost: String?) -> String {
        switch result {
        case .accepted:
            return String(localized: "The band accepted your details and goals. Freeband can't read them back, so check the goals on the band.")
        case .unclear:
            return String(localized: "The band answered, but didn't say whether it took your details and goals. Check the goals on the band.")
        case .refused(let status):
            return String(localized: "The band refused your details and goals (code \(Int(clamping: status))).")
        case .unconfirmed:
            return String(localized: "Sent. This band doesn't confirm it, so check the goals on the band.")
        case .silent:
            return String(localized: "The band didn't answer. It may or may not have your details and goals. Check the band, or send them again.")
        case .interrupted:
            return [lost, String(localized: "The band didn't confirm your details and goals. Send them again.")]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    /// nil when the row says it all.
    private static func text(_ result: MiGoals.Result, lost: String?) -> String? {
        switch result {
        case .done: return nil
        case .unchanged(.refused): return String(localized: "The band refused the change. The setting is as it was.")
        case .unchanged(.silent): return String(localized: "The band didn't answer. The setting is as it was.")
        case .unchanged: return String(localized: "The band answered, but the setting is as it was.")
        case .unknown:
            return String(localized: "The setting couldn't be read after the change. Read it again before you rely on it.")
        case .notSent: return String(localized: "Freeband didn't understand the band's answer, so nothing was changed.")
        case .failed(.refused(let status)):
            return String(localized: "The band refused to give the setting (code \(Int(clamping: status))).")
        case .failed(.silent): return BandLink.LinkError.timeout.message
        case .failed(.interrupted): return lost
        }
    }
}
