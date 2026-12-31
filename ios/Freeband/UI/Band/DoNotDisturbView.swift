import SwiftData
import SwiftUI

/// The band's own Do Not Disturb (docs/DO-NOT-DISTURB.md). Opening the page and pulling it down
/// read it, and every change reads it again: the page shows what the band reports, never what was
/// asked for.
struct DoNotDisturbView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    @StateObject private var state = DoNotDisturbState()
    /// Another session had the band when the page opened.
    @State private var isWaiting = false
    @State private var isEditing = false

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var busy: Bool { state.isWorking || link.phase.isBusy }
    private var locked: Bool { busy || state.isOld || state.setting == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                if let message = state.message {
                    Card { Text(message).textStyle(.body).foregroundStyle(.textPrimary) }
                }
                if let setting = state.setting {
                    ListCard { rows(setting.schedule) }
                        .disabled(locked)
                        .opacity(state.isOld ? 0.5 : 1)
                    if state.isOld { Footnote(String(localized: "This setting may be out of date.")) }
                    if setting.repeatDays != nil {
                        Footnote(String(localized: "The band also has repeat days for this. Freeband leaves them as they are."))
                    }
                } else if busy {
                    Footnote(String(localized: "Reading from the band…"))
                }
                Footnote(String(localized: "This is the band's own Do Not Disturb. It doesn't follow the Focus on your iPhone."))
                if !busy, state.setting != nil || state.message != nil {
                    Button(String(localized: "Read from the band again")) { update() }
                        .buttonStyle(.fbTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .refreshable {
            guard !busy else { return }
            update()
            await model.waitForSession(link.sessionToken)
        }
        .fbScreen()
        .navigationTitle(String(localized: "Do Not Disturb"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isWaiting = link.phase.isBusy
            if !isWaiting { update() }
            if DebugScreen.scrollTarget == "dnd-schedule" { isEditing = true }
        }
        .onChange(of: link.phase.isBusy) { _, isBusy in
            guard isWaiting, !isBusy else { return }
            isWaiting = false
            update()
        }
        .sheet(isPresented: $isEditing) {
            if let schedule = state.setting?.schedule {
                ScheduleEditor(current: schedule) { update(.schedule(start: $0, end: $1)) }
            }
        }
    }

    private func update(_ change: MiDoNotDisturb.Change? = nil) {
        if let band = matches.first { model.updateDoNotDisturb(state, on: band, change) }
    }

    @ViewBuilder private func rows(_ schedule: MiSchedule) -> some View {
        row(String(localized: "Off"), .off, in: schedule) { update(.off) }
        row(String(localized: "On"), .on, in: schedule) { update(.on) }
        row(String(localized: "Scheduled"), .scheduled, in: schedule, detail: times(schedule),
            opens: true, showsDivider: state.hasSmart) { isEditing = true }
        if state.hasSmart {
            row(String(localized: "Smart"), .smart, in: schedule, showsDivider: false) { update(.smart) }
        }
    }

    /// The band's times, only while it is on a schedule.
    private func times(_ schedule: MiSchedule) -> String? {
        guard schedule.mode == .scheduled, let start = schedule.start, let end = schedule.end else { return nil }
        return "\(start.text) – \(end.text)"
    }

    /// One mode, ticked when the band reports it. `opens` for the one that asks for more first.
    private func row(_ title: String, _ mode: MiSchedule.Mode, in schedule: MiSchedule, detail: String? = nil,
                     opens: Bool = false, showsDivider: Bool = true, action: @escaping () -> Void) -> some View {
        let isSelected = schedule.mode == mode
        return Button {
            if opens || !isSelected { action() }
        } label: {
            HStack(spacing: FBSpace.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).textStyle(.body).foregroundStyle(.textPrimary)
                    if let detail { Text(detail).textStyle(.subhead).foregroundStyle(.textSecondary) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if state.changing == mode {
                    ProgressView()
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.textPrimary)
                        .accessibilityHidden(true)
                }
                if opens {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, FBSpace.s)
            .padding(.vertical, FBSpace.xs)
            .frame(minHeight: FBSize.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(.fbRow)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.leading, FBSpace.s)
            }
        }
    }
}

/// Start and end of a schedule. Saving closes the sheet; the page behind it then says what the
/// band made of it. Raise to wake has the same two times.
private struct ScheduleEditor: View {
    let current: MiSchedule
    let save: (MiSchedule.Time, MiSchedule.Time) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var start: Date
    @State private var end: Date

    init(current: MiSchedule, save: @escaping (MiSchedule.Time, MiSchedule.Time) -> Void) {
        self.current = current
        self.save = save
        // The band's own times where they make a span, else a night.
        var span = (MiSchedule.Time(hour: 22, minute: 0), MiSchedule.Time(hour: 7, minute: 0))
        if let start = current.start, let end = current.end, start != end { span = (start, end) }
        _start = State(initialValue: span.0.date)
        _end = State(initialValue: span.1.date)
    }

    private var times: (start: MiSchedule.Time, end: MiSchedule.Time) { (MiSchedule.Time(start), MiSchedule.Time(end)) }

    /// Something to send: two different times that the band isn't set to already.
    private var canSave: Bool {
        let (start, end) = times
        return start != end && (current.mode != .scheduled || start != current.start || end != current.end)
    }

    private var note: String? {
        let (start, end) = times
        if start == end { return String(localized: "The start and end can't be the same time.") }
        return (end.hour, end.minute) < (start.hour, start.minute) ? String(localized: "Ends the next day.") : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: String(localized: "Schedule"))
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.m) {
                    ListCard {
                        picker(String(localized: "Starts"), $start)
                        Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.leading, FBSpace.s)
                        picker(String(localized: "Ends"), $end)
                    }
                    if let note { Footnote(note) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.m)
            }
            .fbPinnedPrimary(String(localized: "Save"), isEnabled: canSave) {
                let (start, end) = times
                dismiss()
                save(start, end)
            }
        }
        .fbSheet(.form)
    }

    /// The label beside the time, or above it with large text.
    private func picker(_ title: String, _ time: Binding<Date>) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: FBSpace.xs))
            : AnyLayout(HStackLayout(spacing: FBSpace.s))
        return layout {
            Text(title).textStyle(.body).foregroundStyle(.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            DatePicker(title, selection: time, displayedComponents: .hourAndMinute)
                .labelsHidden()
        }
        .padding(.horizontal, FBSpace.s)
        .padding(.vertical, FBSpace.xs)
        .frame(minHeight: FBSize.row)
    }
}
