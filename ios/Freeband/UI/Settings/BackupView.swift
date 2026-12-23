import SwiftUI

/// Settings › Move or back up all data: one file with everything, written or read (docs/BACKUP.md).
struct BackupView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.l) {
                Text("One file with everything Freeband keeps: for a new iPhone, for another copy of Freeband, or to be on the safe side.")
                    .textStyle(.body)
                    .foregroundStyle(.textBody)
                    .fixedSize(horizontal: false, vertical: true)
                BackupExportSection(job: model.backupExport)
                VStack(alignment: .leading, spacing: FBSpace.xs) {
                    SectionHeader(title: String(localized: "Bring it into this Freeband"))
                    RestoreSection(job: model.backupRestore) { router.addingBand = true }
                }
            }
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .fbScreen()
        .navigationTitle(String(localized: "All data"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct BackupExportSection: View {
    @ObservedObject var job: FileJob<URL>
    @EnvironmentObject private var model: AppModel
    @State private var share: ShareItem?

    var body: some View {
        VStack(alignment: .leading, spacing: FBSpace.xs) {
            SectionHeader(title: String(localized: "Save it to a file"))
            switch job.state {
            case .running(let done):
                JobProgress(title: String(localized: "Writing the file…"), done: done)
            case .idle, .done, .failed:
                Button(String(localized: "Make the file")) { model.startBackup() }
                    .buttonStyle(.fbSecondary(fullWidth: true))
                    .disabled(model.isDemo || model.ingestBusy)
            }
            if case .failed(let text) = job.state { ProblemLabel(text: text) }
            Footnote(model.isDemo ? String(localized: "Turn off demo data first.")
                                  : String(localized: "The file isn't locked and holds your health data: keep it somewhere only you can open. The band's key is not in it."))
        }
        .onAppear(perform: offer)
        .onChange(of: job.isRunning) { offer() }
        .sheet(item: $share, onDismiss: AppModel.discardBackupFile) { ActivitySheet(items: $0.urls) }
    }

    /// The finished file goes straight to the share sheet, once.
    private func offer() {
        guard case .done(let url) = job.state else { return }
        job.state = .idle
        share = ShareItem(urls: [url])
    }
}

/// Choosing a file, reading it and what came in. In settings and on the first screen.
struct RestoreSection: View {
    @ObservedObject var job: FileJob<RestoreOutcome>
    /// Offered when a band came in that has no key on this phone; nil where the key is asked for anyway.
    var addKey: (() -> Void)?

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: AppRouter
    @State private var picking = false
    /// The copy being read.
    @State private var file: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: FBSpace.s) {
            switch job.state {
            case .running(let done):
                JobProgress(title: String(localized: "Importing…"), done: done)
                Footnote(String(localized: "Keep Freeband open until this is done."))
            case .done(let outcome):
                result(outcome)
                chooseButton(String(localized: "Import another file"))
            case .idle, .failed:
                if case .failed(let text) = job.state { ProblemLabel(text: text) }
                if let file {
                    ListCard {
                        ListRow(title: file.lastPathComponent, systemImage: "doc.zipper", accessory: .none, showsDivider: false)
                    }
                    Button(String(localized: "Import this file")) { model.startRestore(file) }
                        .buttonStyle(.fbSecondary(fullWidth: true))
                        .disabled(model.isDemo || model.ingestBusy)
                } else {
                    chooseButton(String(localized: "Choose file"))
                }
                Footnote(String(localized: "Choose a file that Freeband made. It adds what is missing here and replaces nothing newer."))
            }
        }
        .sheet(isPresented: $picking) {
            FilePicker { urls in
                picking = false
                guard let url = urls.first else { return }
                take(url)
                model.startRestore(url)
            }
            .ignoresSafeArea()
        }
        .onAppear(perform: takeOpened)
        .onChange(of: router.openedFiles) { takeOpened() }
        .onChange(of: job.isRunning) { _, running in
            // AppModel deleted the copy when it was done with it.
            if !running { file = nil }
        }
    }

    private func chooseButton(_ title: String) -> some View {
        Button(title) { picking = true }
            .buttonStyle(.fbSecondary(fullWidth: true))
            .disabled(model.isDemo || model.ingestBusy)
    }

    @ViewBuilder private func result(_ outcome: RestoreOutcome) -> some View {
        Text(outcome.changedAnything ? String(localized: "Imported") : String(localized: "Everything in this file is already here"))
            .textStyle(.headline)
            .foregroundStyle(.textPrimary)
            .accessibilityAddTraits(.isHeader)
        if outcome.changedAnything {
            ListCard {
                fact(String(localized: "New bands"), outcome.newBands)
                fact(String(localized: "Files from the band"), outcome.files)
                fact(String(localized: "Imported days"), outcome.importedDays)
                fact(String(localized: "Readings"), outcome.readings + outcome.samples)
                fact(String(localized: "Days with scores"), outcome.scores, last: true)
            }
        }
        if let addKey, outcome.bands.contains(where: { Vault.bandKeys($0).isEmpty }) {
            Footnote(String(localized: "Everything can be looked at now. To sync, Freeband still needs the band's key."))
            Button(String(localized: "Add the band's key"), action: addKey)
                .buttonStyle(.fbTertiary)
        }
    }

    private func fact(_ title: String, _ value: Int, last: Bool = false) -> some View {
        ListRow(title: title, value: FBFormat.number(value), accessory: .none, showsDivider: !last)
    }

    /// A file shared to Freeband from another app: shown, and read when asked to.
    private func takeOpened() {
        guard let url = router.openedFiles.first, !job.isRunning else { return }
        router.openedFiles = []
        job.state = .idle
        take(url)
    }

    private func take(_ url: URL) {
        if file != url { drop() }
        file = url
    }

    private func drop() {
        if let file { PickedFiles.discard([file]) }
        file = nil
    }
}

private struct JobProgress: View {
    let title: String
    let done: Double

    var body: some View {
        VStack(alignment: .leading, spacing: FBSpace.s) {
            Text(title).textStyle(.headline).foregroundStyle(.textPrimary)
            ProgressView(value: min(max(done, 0), 1))
                .progressViewStyle(.linear)
                .tint(.textPrimary)
                .accessibilityLabel(Text(title))
        }
    }
}

/// The same from the first screen, on a new iPhone: history first, the band's key next.
struct RestoreSheet: View {
    /// The band's key comes next.
    let next: () -> Void
    /// Look at the history now, without a key.
    let later: () -> Void

    @EnvironmentObject private var model: AppModel

    var body: some View {
        RestoreSheetContent(job: model.backupRestore, next: next, later: later)
    }
}

private struct RestoreSheetContent: View {
    @ObservedObject var job: FileJob<RestoreOutcome>
    let next: () -> Void
    let later: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var hasBand: Bool {
        if case .done(let outcome) = job.state { !outcome.bands.isEmpty } else { false }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.l) {
                    Text("On the other iPhone: Band › Freeband settings › Move or back up all data. Send the file here with AirDrop or save it in Files.")
                        .textStyle(.body)
                        .foregroundStyle(.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                    RestoreSection(job: job)
                    if hasBand {
                        VStack(alignment: .leading, spacing: FBSpace.xs) {
                            Text("To sync, Freeband still needs the band's key.")
                                .textStyle(.body)
                                .foregroundStyle(.textBody)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(String(localized: "Add the key later"), action: later)
                                .buttonStyle(.fbTertiary)
                        }
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.xl)
            }
            .fbScreen()
            .navigationTitle(String(localized: "Restore from a file"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close")) { dismiss() }.disabled(job.isRunning)
                }
            }
            .modifier(Pinned(title: hasBand ? String(localized: "Add the band's key") : nil, isEnabled: true, action: next))
        }
        .interactiveDismissDisabled(job.isRunning)
    }
}
