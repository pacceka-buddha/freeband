import Foundation

/// Apple Health: what the export needs to know of the app (docs/APPLE-HEALTH.md).
@MainActor
extension AppModel {
    func connectHealth() {
        healthExport.isBusy = { [weak self] in self?.isStoreBusy ?? true }
        healthExport.log = { [weak self] in self?.link.note($0) }
    }
}
