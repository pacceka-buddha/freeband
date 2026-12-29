import SwiftUI

// The Apps screen's state and the sessions behind it (docs/BAND-APPS.md).

extension Band {
    /// Apps: only the model this is meant to be tried on.
    var supportsApps: Bool { Self.family(name: name, model: model) == .band9 }
}

extension MiApps.App {
    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? package : name
    }
}

extension RpkFile.Problem {
    var message: String {
        switch self {
        case .tooBig: String(localized: "That file is larger than 8 MB. Freeband installs only small apps.")
        case .notAZip: String(localized: "That isn't an app file. Pick an .rpk file.")
        case .noManifest: String(localized: "That file has no manifest.json, so it isn't a band app.")
        case .badManifest: String(localized: "The app's manifest.json can't be read, or has no package or name.")
        case .damaged: String(localized: "That file is damaged.")
        }
    }
}

/// The apps as the band last listed them, and what is on its way. Kept by AppModel, so that an
/// install goes on, and its result stays, when the screen is left.
@MainActor
final class BandAppList: ObservableObject {
    struct Install: Equatable {
        let name: String
        /// The share of the file the band has acknowledged.
        var percent = 0
        /// The whole file is there, and the band has yet to say what came of it.
        var isSettling = false
    }

    /// nil until the band has listed them.
    @Published private(set) var apps: [MiApps.App]?
    /// Something may have changed since `apps` was read, and reading it again didn't work.
    @Published private(set) var isOld = false
    /// What came of the last try, when there is something to say.
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    /// The change on its way to the band.
    @Published private(set) var change: MiApps.Change?
    @Published private(set) var install: Install?

    fileprivate func begin(_ change: MiApps.Change? = nil, install: Install? = nil) {
        isWorking = true
        self.change = change
        self.install = install
        message = nil
    }

    fileprivate func end(_ message: String?) {
        isWorking = false
        change = nil
        install = nil
        self.message = message
    }

    fileprivate func show(_ apps: [MiApps.App]?) {
        if let apps { self.apps = apps }
        isOld = apps == nil
    }

    fileprivate func progress(_ stage: BandInstall.Stage, _ percent: Int) {
        guard install != nil, stage != .over else { return }
        install?.percent = percent
        install?.isSettling = stage == .confirming || stage == .listingAgain
    }

    /// A file that was refused before anything went to the band.
    func refuse(_ message: String) {
        guard !isWorking else { return }
        self.message = message
    }
}

extension AppModel {
    func appList(for band: UUID) -> BandAppList {
        if let list = appLists[band] { return list }
        let list = BandAppList()
        appLists[band] = list
        return list
    }

    private var lostSession: String? {
        if case .failed(let error)? = link.lastOutcome { return error.message }
        return nil
    }

    /// Reads the band's apps into `list`; with a change, makes it and reads them again. The list
    /// only ever shows what the band answered.
    func updateApps(_ list: BandAppList, on band: Band, _ change: MiApps.Change? = nil) {
        guard !list.isWorking else { return }
        list.begin(change)
        if DemoData.isActive {
            let (apps, result) = MiApps.demo(change, in: list.apps ?? MiApps.demoApps)
            list.show(apps)
            list.end(Self.text(result, change, lost: nil))
            return
        }
        let exchange = MiApps.exchange(change) { [weak self] apps, result in
            list.show(apps)
            list.end(Self.text(result, change, lost: self?.lostSession))
        }
        guard band.supportsApps, start(band, .exchange(exchange)) else {
            list.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    /// Puts the picked app on the band. "Installed" is said only on the band's word.
    func installApp(_ file: RpkFile, _ list: BandAppList, on band: Band) {
        guard !list.isWorking else { return }
        list.begin(install: BandAppList.Install(name: file.name))
        if DemoData.isActive {
            list.show(MiApps.demoInstall(file, in: list.apps ?? MiApps.demoApps))
            list.end(Self.text(.installed, file.name, lost: nil))
            return
        }
        let install = MiApps.install(file, onProgress: { stage, percent in
            list.progress(stage, percent)
        }, onEnd: { [weak self] apps, result in
            list.show(apps)
            list.end(Self.text(result, file.name, lost: self?.lostSession))
        })
        guard band.supportsApps, start(band, .install(install)) else {
            list.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    /// `lost` is why the session failed, if it did.
    private static func text(_ result: MiApps.Result, _ change: MiApps.Change?, lost: String?) -> String? {
        let name = change?.app.title ?? ""
        switch result {
        case .done:
            return change == nil ? nil : String(localized: "\(name) is removed from the band.")
        case .opened:
            return String(localized: "\(name) is open on the band.")
        case .askedToOpen:
            return String(localized: "The band was asked to open \(name). Look at the band.")
        case .openRefused:
            return String(localized: "The band refused to open \(name).")
        case .stillThere(.refused):
            return String(localized: "The band refused to remove \(name).")
        case .stillThere:
            return String(localized: "The band still has \(name).")
        case .unknown:
            if case .open? = change { return lost ?? BandLink.LinkError.notRead.message }
            return String(localized: "The band's list couldn't be read after the change. Read it again to see whether it worked.")
        case .notSent(.gone):
            return String(localized: "The band no longer has \(name).")
        case .notSent(.notRemovable):
            return String(localized: "\(name) can't be removed from the band.")
        case .notSent(.unreadable):
            return String(localized: "Freeband doesn't understand the band's list of apps. The log in Diagnostics has it.")
        case .failed(.refused(let status)):
            return String(localized: "The band refused to list its apps (code \(Int(clamping: status))).")
        case .failed(.silent):
            return String(localized: "The band didn't answer the request for its apps. Its firmware may not offer them.")
        case .failed(.interrupted):
            return lost ?? BandLink.LinkError.notRead.message
        }
    }

    private static func text(_ result: MiApps.InstallResult, _ name: String, lost: String?) -> String {
        switch result {
        case .installed:
            return String(localized: "\(name) is installed.")
        case .reportedUnread:
            return String(localized: "The band says \(name) is installed, but its list couldn't be read. Read it again to check.")
        case .reportedMissing:
            return String(localized: "The band says \(name) is installed, but doesn't list it.")
        case .failed(2):
            return String(localized: "\(name) didn't pass the band's check, so it isn't installed.")
        case .failed(let code):
            return String(localized: "The band couldn't install \(name) (code \(Int(clamping: code))).")
        case .unknown:
            return String(localized: "\(name) was sent, but the band didn't say whether it installed it. Read the list again.")
        case .stopped(let stop):
            return text(stop, name, lost: lost)
        }
    }

    private static func text(_ stop: BandInstall.Stop, _ name: String, lost: String?) -> String {
        switch stop {
        case .declined(1):
            return String(localized: "The band is busy, so \(name) wasn't installed. Try again in a moment.")
        case .declined(2):
            return String(localized: "The band already has \(name), so it wasn't installed again.")
        case .declined(3):
            return String(localized: "The band is full, so \(name) wasn't installed. Remove an app and try again.")
        case .declined(4):
            return String(localized: "The band's battery is too low to install \(name). Charge it and try again.")
        case .declined(5):
            return String(localized: "The band has a newer version of \(name), so this one wasn't installed.")
        case .declined(6):
            return String(localized: "The band doesn't support installing \(name).")
        case .declined(7):
            return String(localized: "The band has too many apps to install \(name). Remove one and try again.")
        case .declined(let code), .refused(_, let code):
            return String(localized: "The band refused to install \(name) (code \(Int(clamping: code))).")
        case .silent(.listing):
            return String(localized: "The band didn't answer the request for its apps. Its firmware may not offer them.")
        case .silent:
            return String(localized: "The band didn't answer, so \(name) wasn't installed.")
        case .interrupted:
            return String(localized: "\(name) wasn't installed. \(lost ?? BandLink.LinkError.disconnected.message)")
        case .cancelled:
            return String(localized: "The band stopped the upload, so \(name) isn't installed.")
        case .stalled:
            return String(localized: "The band stopped taking the file, so \(name) isn't installed. Bring the band closer and try again.")
        case .partlyThere:
            return String(localized: "The band still holds part of an earlier try, which Freeband can't continue. Restart the band and try again.")
        case .unreadable(.listing), .notWanted:
            return String(localized: "Freeband doesn't understand the band's list of apps. The log in Diagnostics has it.")
        case .unreadable, .wrongFile, .badSlice:
            return String(localized: "Freeband doesn't understand the band's answer, so \(name) wasn't installed. The log in Diagnostics has it.")
        }
    }
}

/// Made-up apps for demo data, and a band that does what it is asked.
extension MiApps {
    static let demoApps = [
        App(package: "com.example.timer", fingerprint: Data(), version: 3, canRemove: true, name: "Tea timer"),
        App(package: "com.example.dice", fingerprint: Data(), version: 1, canRemove: true, name: "Dice"),
        App(package: "com.example.builtin", fingerprint: Data(), version: 1, canRemove: false, name: "Calculator"),
    ]

    static func demo(_ change: Change?, in apps: [App]) -> ([App], Result) {
        guard let change else { return (apps, .done) }
        if let obstacle = obstacle(to: change, in: apps) { return (apps, .notSent(obstacle)) }
        switch change {
        case .open: return (apps, .opened)
        case .remove(let app): return (apps.filter { $0.package != app.package }, .done)
        }
    }

    static func demoInstall(_ file: RpkFile, in apps: [App]) -> [App] {
        apps.filter { $0.package != file.package }
            + [App(package: file.package, fingerprint: Data(), version: UInt64(file.versionCode),
                   canRemove: true, name: file.name)]
    }
}
