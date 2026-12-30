import SwiftData
import SwiftUI

/// The faces on the band: tap one to show it, the bin deletes it after a question, and a button
/// installs a face file from Files (docs/WATCH-FACES.md). Opening the screen reads the list, and
/// every change reads it again.
struct WatchFacesView: View {
    let bandID: UUID

    var body: some View {
        WatchFacesPage(bandID: bandID, list: .kept(for: bandID))
    }
}

private struct WatchFacesPage: View {
    let bandID: UUID
    @ObservedObject var list: WatchFaceList

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    /// Another session had the band when the screen opened.
    @State private var isWaiting = false
    /// The face the question is about; it stays while the dialog closes.
    @State private var deleting: MiWatchFaces.Face?
    @State private var isAsking = false
    @State private var picking = false
    /// The file the install question is about. The question is part of the page: a dialog has to wait
    /// for the file browser to be gone, and on an iPhone it never came up.
    @State private var picked: WatchFaceFile?

    init(bandID: UUID, list: WatchFaceList) {
        self.bandID = bandID
        self.list = list
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var busy: Bool { list.isWorking || link.phase.isBusy }
    /// nil when Freeband doesn't know this band's screen.
    private var screen: WatchFaceFile.Size? { matches.first.flatMap { WatchFaceFile.screen(ofBandNamed: $0.name) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                if let message = list.message {
                    Card { Text(message).textStyle(.body).foregroundStyle(.textPrimary) }
                }
                if let install = list.install { progress(install) }
                if let faces = list.faces {
                    ListCard {
                        ForEach(faces) { face in row(face, isLast: face.id == faces.last?.id) }
                    }
                    .disabled(busy || list.isOld)
                    .opacity(list.isOld ? 0.5 : 1)
                    if !list.isOld {
                        if let picked {
                            question(picked)
                        } else {
                            Button(String(localized: "Install a watch face")) { picking = true }
                                .buttonStyle(.fbSecondary)
                                .disabled(busy)
                        }
                    }
                    Footnote(String(localized: "Tap a face to show it on the band. The face on show and the ones built into the band have no bin: they can't be deleted."))
                    Footnote(String(localized: "A face is installed from a .bin or .mwz file in Files."))
                } else if busy, list.install == nil {
                    Footnote(String(localized: "Reading from the band…"))
                }
                if !busy, list.faces != nil || list.message != nil {
                    Button(String(localized: "Read the list again")) { update() }
                        .buttonStyle(.fbTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .fbScreen()
        .navigationTitle(String(localized: "Watch faces"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            list.isShown = true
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
        .onDisappear {
            list.isShown = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $picking) {
            FilePicker { urls in
                if let url = urls.first { read(url) }
                PickedFiles.discard(urls)
                picking = false
            }
        }
        .confirmationDialog(String(localized: "Delete \(deleting?.title ?? "") from the band?"),
                            isPresented: $isAsking, titleVisibility: .visible, presenting: deleting) { face in
            Button(String(localized: "Delete \(face.title)"), role: .destructive) { update(.delete(face)) }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text("Freeband can't put it back. To have it again, install its file, or use Mi Fitness.")
        }
    }

    private func update(_ change: MiWatchFaces.Change? = nil) {
        if let band = matches.first { model.updateWatchFaces(list, on: band, change) }
    }

    /// Reads and checks the picked file. Nothing goes to the band before the question is answered.
    private func read(_ url: URL) {
        do {
            // The size first: a large file is not read at all.
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= WatchFaceFile.sizeLimit else { throw WatchFaceFile.Problem.tooBig }
            picked = try WatchFaceFile(try Data(contentsOf: url), screen: screen,
                                       language: Locale.preferredLanguages.first ?? "en")
        } catch let problem as WatchFaceFile.Problem {
            list.refuse(problem.message)
        } catch {
            list.refuse(String(localized: "Couldn't read that file."))
        }
    }

    private func install(_ file: WatchFaceFile) {
        picked = nil
        if let band = matches.first { model.installWatchFace(file, list, on: band) }
    }

    /// What Freeband could and couldn't check about the file.
    private func warning(_ file: WatchFaceFile) -> String {
        let size = file.data.count.formatted(.byteCount(style: .file))
        if screen == nil {
            return String(localized: "\(size). Freeband doesn't know the size of this band's screen, so it can't tell whether the face fits. A face for another model may look wrong or not work. The band decides whether to take it.")
        }
        return file.preview != nil
            ? String(localized: "\(size). Its preview picture has the shape of this band's screen, but the file names no model, so Freeband can't tell which band it was made for. The band decides whether to take it.")
            : String(localized: "\(size). The file has no preview picture, so Freeband can't tell which screen it was made for. A face for another model may look wrong or not work. The band decides whether to take it.")
    }

    /// Asked before anything goes to the band.
    private func question(_ file: WatchFaceFile) -> some View {
        Card {
            VStack(alignment: .leading, spacing: FBSpace.s) {
                Text("Install \(file.title) on the band?")
                    .textStyle(.body)
                    .foregroundStyle(.textPrimary)
                Text(warning(file))
                    .textStyle(.subhead)
                    .foregroundStyle(.textSecondary)
                Button(String(localized: "Install \(file.title)")) { install(file) }
                    .buttonStyle(.fbPrimary)
                    .disabled(busy)
                Button(String(localized: "Cancel")) { picked = nil }
                    .buttonStyle(.fbTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func progress(_ install: WatchFaceList.Install) -> some View {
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

    private func row(_ face: MiWatchFaces.Face, isLast: Bool) -> some View {
        HStack(spacing: 0) {
            Button { if !face.isCurrent { update(.show(face)) } } label: {
                ListRow(title: face.title, subtitle: face.isCurrent ? String(localized: "On the band now") : nil,
                        systemImage: face.isCurrent ? "checkmark.circle.fill" : "circle", accessory: .none, showsDivider: false)
            }
            .buttonStyle(.fbRow)
            .accessibilityAddTraits(face.isCurrent ? .isSelected : [])
            if list.change?.face.id == face.id {
                ProgressView().frame(width: FBSize.minTarget, height: FBSize.minTarget)
            } else if face.canDelete, !face.isCurrent {
                Button {
                    deleting = face
                    isAsking = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(.textSecondary)
                        .frame(width: FBSize.minTarget, height: FBSize.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Delete \(face.title)"))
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
