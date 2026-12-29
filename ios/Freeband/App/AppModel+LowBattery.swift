import Combine
import Foundation
import UserNotifications

/// The low battery alert (docs/STAY-CONNECTED.md section 4.2). The rule is LowBatteryAlerts; here
/// it is fed the levels read from the band and sends the notification.
@MainActor
extension AppModel {
    /// The switch, off by default, and the level it alerts at. Both apply to every band.
    static let lowBatteryKey = "lowBatteryAlert"
    static let lowBatteryLimitKey = "lowBatteryLimit"

    private static var lowBatteryAlerts = LowBatteryAlerts(store: .standard)

    /// Every level a session reads, as it arrives. It never starts a session of its own.
    func watchBattery() {
        link.$battery.compactMap { $0 }
            .sink { [weak self] level in
                // Both are set before the level is: the session's band, and whether it charges.
                guard let self, let id = self.link.bandID else { return }
                let charging = self.link.deviceState?.charging ?? false
                Task { await self.lowBatteryReading(id, level: level, charging: charging) }
            }
            .store(in: &watchers)
    }

    /// Shown in the app too (FindPhoneAlert is the notification delegate): without Stay
    /// connected, most syncs happen with the app in front.
    private func lowBatteryReading(_ bandID: UUID, level: Int, charging: Bool) async {
        guard !isDemo, let band = band(bandID) else { return }
        let defaults = UserDefaults.standard
        let limit = defaults.bool(forKey: Self.lowBatteryKey)
            ? defaults.object(forKey: Self.lowBatteryLimitKey) as? Int ?? LowBatteryAlerts.defaultLimit
            : nil
        guard Self.lowBatteryAlerts.reading(bandID, level: level, charging: charging, limit: limit), let limit else { return }
        var accepted = false
        defer { Self.lowBatteryAlerts.finished(bandID, limit: limit, accepted: accepted) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Low battery")
        content.body = String(localized: "The battery of \(band.shortName) is at \(level)%.")
        content.sound = .default
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard [.authorized, .provisional, .ephemeral].contains(status) else { return }
        do {
            try await center.add(UNNotificationRequest(identifier: "low-battery-\(bandID.uuidString)", content: content, trigger: nil))
            accepted = true
        } catch {
            link.note("low battery alert unavailable, retry on next sync")
        }
    }
}
