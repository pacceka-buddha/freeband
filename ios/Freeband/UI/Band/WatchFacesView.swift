import SwiftData
import SwiftUI

/// The faces on the band: tap one to show it, the bin deletes it after a question
/// (docs/WATCH-FACES.md). Opening the screen reads the list, and every change reads it again.
struct WatchFacesView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    @StateObject private var list = WatchFaceList()
    /// Another session had the band when the screen opened.
    @State private var isWaiting = false
    /// The face the question is about; it stays while the dialog closes.
    @State private var deleting: MiWatchFaces.Face?
    @State private var isAsking = false

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var busy: Bool { list.isWorking || link.phase.isBusy }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                if let message = list.message {
                    Card { Text(message).textStyle(.body).foregroundStyle(.textPrimary) }
                }
                if let faces = list.faces {
                    ListCard {
                        ForEach(faces) { face in row(face, isLast: face.id == faces.last?.id) }
                    }
                    .disabled(busy || list.isOld)
                    .opacity(list.isOld ? 0.5 : 1)
                    Footnote(String(localized: "Tap a face to show it on the band. The face on show and the ones built into the band have no bin: they can't be deleted."))
                } else if busy {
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
            isWaiting = link.phase.isBusy
            if !isWaiting { update() }
        }
        .onChange(of: link.phase.isBusy) { _, isBusy in
            guard isWaiting, !isBusy else { return }
            isWaiting = false
            update()
        }
        .confirmationDialog(String(localized: "Delete \(deleting?.title ?? "") from the band?"),
                            isPresented: $isAsking, titleVisibility: .visible, presenting: deleting) { face in
            Button(String(localized: "Delete \(face.title)"), role: .destructive) { update(.delete(face)) }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { _ in
            Text("Freeband can't put it back. To have it again, install it with Mi Fitness.")
        }
    }

    private func update(_ change: MiWatchFaces.Change? = nil) {
        if let band = matches.first { model.updateWatchFaces(list, on: band, change) }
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
