import SwiftUI

// The Watch faces screen's state and the sessions behind it (docs/WATCH-FACES.md).

extension Band {
    /// Listing, switching, deleting and installing faces: only the model it is meant to be tested
    /// on. The messages are the same on the other bands, but a delete can't be undone.
    var supportsWatchFaces: Bool { Self.family(name: name, model: model) == .band9 }
}

extension MiWatchFaces.Face {
    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "Watch face \(id)") : name
    }
}

extension WatchFaceFile {
    var title: String { name.isEmpty ? String(localized: "Watch face \(id)") : name }
}

extension WatchFaceFile.Problem {
    var message: String {
        switch self {
        case .tooBig: String(localized: "That file is larger than 16 MB. Freeband doesn't send it.")
        case .notAFace: String(localized: "That isn't a watch face file. Pick a .bin or .mwz file made for this band.")
        case .unsupportedFormat: String(localized: "That watch face has a format Freeband can't install.")
        case .noID: String(localized: "That watch face file has no id, so it can't be installed.")
        case .otherScreen(let width, let height):
            String(localized: "That face is made for another screen: its preview is \(width) × \(height), and a Smart Band 9's screen is 192 × 490. Nothing was sent.")
        case .noFaceInPackage: String(localized: "That package has no watch face in it.")
        case .severalInPackage: String(localized: "That package holds several watch faces, and Freeband can't tell which one is for this band. Unzip it and pick one .bin file.")
        case .damaged: String(localized: "That file is damaged.")
        }
    }
}

/// The faces as the band last listed them, and what is on its way. Kept while Freeband runs, so
/// that an install goes on, and its result stays, when the screen is left.
@MainActor
final class WatchFaceList: ObservableObject {
    struct Install: Equatable {
        let name: String
        /// The share of the file the band has acknowledged.
        var percent = 0
        /// The whole file is there, and the band has yet to say what came of it.
        var isSettling = false
    }

    private static var kept: [UUID: WatchFaceList] = [:]

    static func kept(for band: UUID) -> WatchFaceList {
        if let list = kept[band] { return list }
        let list = WatchFaceList()
        kept[band] = list
        return list
    }

    /// nil until the band has listed them.
    @Published private(set) var faces: [MiWatchFaces.Face]?
    /// Something may have changed since `faces` was read, and reading it again didn't work.
    @Published private(set) var isOld = false
    /// What came of the last try, when there is something to say.
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    /// The change on its way to the band.
    @Published private(set) var change: MiWatchFaces.Change?
    @Published private(set) var install: Install?
    /// Whether the screen is up.
    var isShown = false
    /// An install ended while the screen was away: its message is still to be seen.
    private var isUnseen = false

    fileprivate func begin(_ change: MiWatchFaces.Change? = nil, install: Install? = nil) {
        isWorking = true
        self.change = change
        self.install = install
        if !isUnseen || change != nil || install != nil { message = nil }
        isUnseen = false
    }

    fileprivate func end(_ message: String?) {
        isUnseen = install != nil && !isShown
        isWorking = false
        change = nil
        install = nil
        if let message { self.message = message }
    }

    fileprivate func show(_ faces: [MiWatchFaces.Face]?) {
        if let faces { self.faces = faces }
        isOld = faces == nil
    }

    /// After anything but a success the list is marked as old until it is read again.
    fileprivate func show(_ faces: [MiWatchFaces.Face]?, after result: MiWatchFaces.InstallResult) {
        show(faces)
        if result != .installed { isOld = true }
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
    /// Reads the band's faces into `list`; with a change, makes it and reads them again. The list
    /// only ever shows what the band answered.
    func updateWatchFaces(_ list: WatchFaceList, on band: Band, _ change: MiWatchFaces.Change? = nil) {
        guard !list.isWorking else { return }
        list.begin(change)
        if DemoData.isActive {
            let (faces, result) = MiWatchFaces.demo(change, in: list.faces ?? MiWatchFaces.demoFaces)
            list.show(faces)
            list.end(Self.text(result, change, lost: nil))
            return
        }
        let exchange = MiWatchFaces.exchange(change) { [weak self] faces, result in
            var lost: String?
            if case .failed(let error)? = self?.link.lastOutcome { lost = error.message }
            list.show(faces)
            list.end(Self.text(result, change, lost: lost))
        }
        guard band.supportsWatchFaces, start(band, .exchange(exchange)) else {
            list.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    /// Puts the picked face on the band. "Installed" is said only on the band's word.
    func installWatchFace(_ file: WatchFaceFile, _ list: WatchFaceList, on band: Band) {
        guard !list.isWorking else { return }
        list.begin(install: WatchFaceList.Install(name: file.title))
        if DemoData.isActive {
            list.show(MiWatchFaces.demoInstall(file, in: list.faces ?? MiWatchFaces.demoFaces), after: .installed)
            list.end(Self.text(.installed, file.title, lost: nil))
            return
        }
        link.note("watch face file: \(file.data.count) bytes, id \(file.id), version \(file.version), preview \(file.preview.map { "\($0.width)x\($0.height)" } ?? "none")")
        let install = MiWatchFaces.install(file, onProgress: { stage, percent in
            list.progress(stage, percent)
        }, onEnd: { [weak self] faces, result in
            var lost: String?
            if case .failed(let error)? = self?.link.lastOutcome { lost = error.message }
            list.show(faces, after: result)
            list.end(Self.text(result, file.title, lost: lost))
        })
        guard band.supportsWatchFaces, start(band, .install(install)) else {
            list.end(String(localized: "Could not start. Check the band connection and try again."))
            return
        }
    }

    private static func text(_ result: MiWatchFaces.InstallResult, _ name: String, lost: String?) -> String {
        switch result {
        case .installed:
            return String(localized: "\(name) is installed.")
        case .reportedUnread:
            return String(localized: "The band says the face \(name) is installed, but its list of faces couldn't be read. Read it again to check.")
        case .reportedMissing:
            return String(localized: "The band says the face \(name) is installed, but doesn't list it.")
        case .failed(0):
            return String(localized: "\(name) didn't pass the band's check, so it isn't installed.")
        case .failed(let code):
            return String(localized: "The band couldn't install the face \(name) (code \(Int(clamping: code))).")
        case .unknown:
            return String(localized: "\(name) was sent, but the band didn't say whether it installed it. Read the list again.")
        case .stopped(let stop):
            return text(stop, name, lost: lost)
        }
    }

    private static func text(_ stop: BandInstall.Stop, _ name: String, lost: String?) -> String {
        switch stop {
        case .declined(1):
            return String(localized: "The band is busy, so the face \(name) wasn't installed. Try again in a moment.")
        case .declined(2):
            return String(localized: "The band already has the face \(name), so it wasn't installed again.")
        case .declined(3):
            return String(localized: "The band is full, so the face \(name) wasn't installed. Delete a face and try again.")
        case .declined(4):
            return String(localized: "The band's battery is too low to install the face \(name). Charge it and try again.")
        case .declined(5):
            return String(localized: "The band has this face in the same or a newer version, so \(name) wasn't installed. To install this file, delete that face first.")
        case .declined(6):
            return String(localized: "The band doesn't support the face \(name).")
        case .declined(7):
            return String(localized: "The band has too many faces to take \(name). Delete one and try again.")
        case .declined(let code), .refused(_, let code):
            return String(localized: "The band refused to install the face \(name) (code \(Int(clamping: code))).")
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
            return String(localized: "Freeband doesn't understand the band's list of watch faces. The log in Diagnostics has it.")
        case .unreadable, .wrongFile, .badSlice:
            return String(localized: "Freeband doesn't understand the band's answer, so \(name) wasn't installed. The log in Diagnostics has it.")
        }
    }

    /// `lost` is why the session failed, if it did.
    private static func text(_ result: MiWatchFaces.Result, _ change: MiWatchFaces.Change?, lost: String?) -> String? {
        let name = change?.face.title ?? ""
        let deleting = if case .delete? = change { true } else { false }
        switch result {
        case .done:
            guard change != nil else { return nil }
            return deleting ? String(localized: "\(name) is deleted from the band.") : String(localized: "The band now shows \(name).")
        case .unchanged(.refused):
            return deleting ? String(localized: "The band refused to delete \(name).") : String(localized: "The band refused to show \(name).")
        case .unchanged(.silent):
            return deleting ? String(localized: "The band didn't answer, and still has \(name).")
                : String(localized: "The band didn't answer, and isn't showing \(name).")
        case .unchanged:
            return deleting ? String(localized: "The band answered, but still has \(name).")
                : String(localized: "The band answered, but isn't showing \(name).")
        case .unknown:
            return String(localized: "The band's list couldn't be read after the change. Read it again to see whether it worked.")
        case .notSent(.gone):
            return String(localized: "The band no longer has \(name).")
        case .notSent(.current):
            return String(localized: "The band is showing \(name) now, so it can't be deleted.")
        case .notSent(.builtIn):
            return String(localized: "\(name) is built into the band and can't be deleted.")
        case .notSent(.unreadable):
            return String(localized: "Freeband doesn't understand the band's list of watch faces. The log in Diagnostics has it.")
        case .failed(.refused(let status)):
            return String(localized: "The band refused to list its watch faces (code \(Int(clamping: status))).")
        case .failed(.silent):
            return BandLink.LinkError.timeout.message
        case .failed(.interrupted):
            return lost ?? BandLink.LinkError.notRead.message
        }
    }
}

/// Made-up faces for demo data, and a band that does what it is asked.
extension MiWatchFaces {
    static let demoFaces = [
        Face(id: "100000001", name: "Rings", isCurrent: false, canDelete: false),
        Face(id: "100000002", name: "Big digits", isCurrent: true, canDelete: false),
        Face(id: "100000003", name: "Two hands", isCurrent: false, canDelete: false),
        Face(id: "100000004", name: "Night sky", isCurrent: false, canDelete: true),
        Face(id: "100000005", name: "", isCurrent: false, canDelete: true),
    ]

    static func demoInstall(_ file: WatchFaceFile, in faces: [Face]) -> [Face] {
        faces.filter { $0.id != file.id } + [Face(id: file.id, name: file.name, isCurrent: false, canDelete: true)]
    }

    static func demo(_ change: Change?, in faces: [Face]) -> ([Face], Result) {
        guard let change else { return (faces, .done) }
        if let obstacle = obstacle(to: change, in: faces) { return (faces, .notSent(obstacle)) }
        switch change {
        case .show(let face):
            return (faces.map { Face(id: $0.id, name: $0.name, isCurrent: $0.id == face.id, canDelete: $0.canDelete) }, .done)
        case .delete(let face):
            return (faces.filter { $0.id != face.id }, .done)
        }
    }
}
