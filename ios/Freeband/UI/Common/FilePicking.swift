import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system's file browser, handing over a copy of what was picked. A copy needs no standing
/// permission for the original, and can be read for as long as the work takes.
struct FilePicker: UIViewControllerRepresentable {
    /// Empty when the user cancelled.
    let done: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void

        init(done: @escaping ([URL]) -> Void) { self.done = done }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done([]) }
    }
}

/// Copies iOS made for Freeband.
enum PickedFiles {
    /// Deletes them once they have been read. Never touches a file outside Freeband's own folder.
    static func discard(_ files: [URL]) {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/"
        for file in files where file.resolvingSymlinksInPath().path.hasPrefix(home) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
