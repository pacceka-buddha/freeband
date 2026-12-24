import SwiftUI

// The Watch faces screen's state and the session behind it (docs/WATCH-FACES.md).

extension Band {
    /// Listing, switching and deleting faces: only the model it is meant to be tested on. The
    /// messages are the same on the other bands, but a delete can't be undone.
    var supportsWatchFaces: Bool { Self.family(name: name, model: model) == .band9 }
}

extension MiWatchFaces.Face {
    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "Watch face \(id)") : name
    }
}

/// The faces as the band last listed them, for as long as the screen is open.
@MainActor
final class WatchFaceList: ObservableObject {
    /// nil until the band has listed them.
    @Published private(set) var faces: [MiWatchFaces.Face]?
    /// Something may have changed since `faces` was read, and reading it again didn't work.
    @Published private(set) var isOld = false
    /// What came of the last try, when there is something to say.
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    /// The change on its way to the band.
    @Published private(set) var change: MiWatchFaces.Change?

    fileprivate func begin(_ change: MiWatchFaces.Change?) {
        isWorking = true
        self.change = change
        message = nil
    }

    fileprivate func end(_ message: String?) {
        isWorking = false
        change = nil
        self.message = message
    }

    fileprivate func show(_ faces: [MiWatchFaces.Face]?) {
        if let faces { self.faces = faces }
        isOld = faces == nil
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
