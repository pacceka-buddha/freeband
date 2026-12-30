import SwiftData
import SwiftUI

/// The apps on the band: tap one to open it, the bin removes it after a question, and a button
/// installs an .rpk file from Files (docs/BAND-APPS.md). Nothing but asking again is offered until
/// the band has listed its apps.
struct BandAppsView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel

    var body: some View {
        BandAppsPage(bandID: bandID, list: model.appList(for: bandID))
    }
}

private struct BandAppsPage: View {
    let bandID: UUID
    @ObservedObject var list: BandAppList

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    /// Another session had the band when the screen opened.
    @State private var isWaiting = false
    @State private var picking = false
    /// The app the question is about; it stays while the dialog closes.
    @State private var removing: MiApps.App?
    @State private var isAsking = false

    init(bandID: UUID, list: BandAppList) {
        self.bandID = bandID
        self.list = list
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var busy: Bool { list.isWorking || link.phase.isBusy }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                if let message = list.message {
                    Card { Text(message).textStyle(.body).foregroundStyle(.textPrimary) }
                }
                if let install = list.install { progress(install) }
                if let apps = list.apps {
                    if apps.isEmpty {
                        Footnote(String(localized: "The band lists no apps."))
                    } else {
                        ListCard {
                            ForEach(apps) { app in row(app, isLast: app.id == apps.last?.id) }
                        }
                        .disabled(busy || list.isOld)
                        .opacity(list.isOld ? 0.5 : 1)
                    }
                    if !list.isOld {
                        Button(String(localized: "Install an app")) { picking = true }
                            .buttonStyle(.fbSecondary)
                            .disabled(busy)
                    }
                    Footnote(String(localized: "Tap an app to open it on the band. An app is installed from an .rpk file in Files."))
                } else if busy, list.install == nil {
                    Footnote(String(localized: "Reading from the band…"))
                }
                if !busy, list.apps != nil || list.message != nil {
                    Button(String(localized: "Read the list again")) { update() }
                        .buttonStyle(.fbTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .fbScreen()
        .navigationTitle(String(localized: "Apps"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !list.isWorking else { return }
            isWaiting = link.phase.isBusy
            if !isWaiting { update() }
        }
        .onChange(of: link.phase.isBusy) { _, isBusy in
            guard isWaiting, !isBusy else { return }
            isWaiting = false
            update()
        }
        // An upload takes a while, and iOS may hold it up once the screen is off.
        .onChange(of: list.install != nil, initial: true) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sheet(isPresented: $picking) {
            FilePicker { urls in
                picking = false
                if let url = urls.first { install(url) }
                PickedFiles.discard(urls)
            }
        }
        .confirmationDialog(String(localized: "Remove \(removing?.title ?? "") from the band?"),
                            isPresented: $isAsking, titleVisibility: .visible, presenting: removing) { app in
            Button(String(localized: "Remove \(app.title)"), role: .destructive) { update(.remove(app)) }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text("The app and what it saved on the band are deleted. To have it again, install its file.")
        }
    }

    private func update(_ change: MiApps.Change? = nil) {
        if let band = matches.first { model.updateApps(list, on: band, change) }
    }

    private func install(_ url: URL) {
        guard let band = matches.first else { return }
        do {
            // The size first: a large file is not read at all.
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= RpkFile.sizeLimit else { throw RpkFile.Problem.tooBig }
            let file = try RpkFile(try Data(contentsOf: url))
            model.installApp(file, list, on: band)
        } catch let problem as RpkFile.Problem {
            list.refuse(problem.message)
        } catch {
            list.refuse(String(localized: "Couldn't read that file."))
        }
    }

    private func progress(_ install: BandAppList.Install) -> some View {
        Card {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                Text("Installing \(install.name)…")
                    .textStyle(.body)
                    .foregroundStyle(.textPrimary)
                if install.isSettling {
                    Text("The file is on the band. Waiting for the band to install it.")
                        .textStyle(.subhead)
                        .foregroundStyle(.textSecondary)
                } else {
                    ProgressView(value: Double(install.percent), total: 100)
                        .tint(.textPrimary)
                    Text("Keep Freeband open and the band close.")
                        .textStyle(.subhead)
                        .foregroundStyle(.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func row(_ app: MiApps.App, isLast: Bool) -> some View {
        HStack(spacing: 0) {
            Button { update(.open(app)) } label: {
                ListRow(title: app.title, subtitle: String(localized: "Version \(Int(clamping: app.version))"),
                        systemImage: "app", accessory: .none, showsDivider: false)
            }
            .buttonStyle(.fbRow)
            .accessibilityHint(Text("Opens it on the band"))
            if list.change?.app.package == app.package {
                ProgressView().frame(width: FBSize.minTarget, height: FBSize.minTarget)
            } else if app.canRemove {
                Button {
                    removing = app
                    isAsking = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(.textSecondary)
                        .frame(width: FBSize.minTarget, height: FBSize.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove \(app.title)"))
            }
        }
        .padding(.trailing, FBSpace.xxs)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.leading, FBSpace.s)
            }
        }
    }
}
