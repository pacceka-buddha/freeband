import SwiftData
import SwiftUI

/// The alarms the band keeps (docs/ALARMS.md). Opening the screen and pulling it down read them, and
/// every change reads them again: the page shows the band's own list, never what it should be.
struct AlarmsView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    @StateObject private var alarms = AlarmList()
    /// Another session had the band when the screen opened.
    @State private var isWaiting = false
    @State private var editor: Editor?

    /// The open editor: for this alarm, or for a new one.
    private struct Editor: Identifiable {
        let id = UUID()
        var alarm: MiAlarms.Alarm?
    }

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var busy: Bool { alarms.isWorking || link.phase.isBusy }
    private var locked: Bool { busy || alarms.isOld || alarms.list == nil }

    private var sorted: [MiAlarms.Alarm] {
        (alarms.list?.alarms ?? []).sorted {
            ($0.settings.hour, $0.settings.minute, $0.id) < ($1.settings.hour, $1.settings.minute, $1.id)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                if let message = alarms.message {
                    Card { Text(message).textStyle(.body).foregroundStyle(.textPrimary) }
                }
                if let list = alarms.list {
                    Group {
                        if list.alarms.isEmpty {
                            Card { Text("No alarms on the band").textStyle(.body).foregroundStyle(.textPrimary) }
                        } else {
                            ListCard {
                                ForEach(sorted) { alarm in row(alarm, isLast: alarm.id == sorted.last?.id) }
                            }
                        }
                    }
                    .disabled(locked)
                    .opacity(alarms.isOld ? 0.5 : 1)
                    if alarms.isOld { Footnote(String(localized: "This list may be out of date.")) }
                    Footnote(String(localized: "Alarms live on the band and vibrate without your phone.")
                        + (list.limit.map { " " + String(localized: "There is room for \($0).") } ?? ""))
                } else if busy {
                    Footnote(String(localized: "Reading from the band…"))
                }
                Footnote(String(localized: "Setting alarms from Freeband hasn't been tried on a Smart Band 9 yet. Check each one on the band, and set a second alarm elsewhere when it matters."))
                if !busy, alarms.list != nil || alarms.message != nil {
                    Button(String(localized: "Read the alarms again")) { update() }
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
        .navigationTitle(String(localized: "Alarms"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { editor = Editor() } label: { Image(systemName: "plus") }
                .disabled(locked)
                .accessibilityLabel(Text("New alarm"))
        }
        .onAppear {
            isWaiting = link.phase.isBusy
            if !isWaiting { update() }
            if DebugScreen.scrollTarget == "alarm-editor" { editor = Editor(alarm: sorted.first { $0.settings.isSmart }) }
        }
        .onChange(of: link.phase.isBusy) { _, isBusy in
            guard isWaiting, !isBusy else { return }
            isWaiting = false
            update()
        }
        .sheet(item: $editor) { editor in
            AlarmEditor(alarm: editor.alarm) { update($0) }
        }
    }

    private func update(_ change: MiAlarms.Change? = nil) {
        if let band = matches.first { model.updateAlarms(alarms, on: band, change) }
    }

    private func row(_ alarm: MiAlarms.Alarm, isLast: Bool) -> some View {
        let settings = alarm.settings
        return HStack(spacing: FBSpace.s) {
            Button { editor = Editor(alarm: alarm) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.time).textStyle(.figureM)
                        .foregroundStyle(settings.isOn ? Color.textPrimary : Color.textSecondary)
                    Group {
                        Text(settings.days)
                        if settings.isSmart { Text("Smart wake") }
                    }
                    .textStyle(.subhead).foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, FBSpace.xs)
                .padding(.leading, FBSpace.s)
                .frame(minHeight: FBSize.row)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.fbRow)
            .accessibilityHint(Text("Opens the alarm to change it"))
            if alarms.changing == alarm.id {
                ProgressView().frame(width: FBSize.minTarget, height: FBSize.minTarget)
            } else {
                Toggle(settings.time, isOn: Binding { settings.isOn } set: { on in
                    var new = settings
                    new.isOn = on
                    update(.edit(alarm, new))
                })
                .labelsHidden()
                .tint(.good)
            }
        }
        .padding(.trailing, FBSpace.s)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(.hairline).frame(height: FBStroke.hairline).padding(.leading, FBSpace.s)
            }
        }
    }
}

/// Time, repeat and smart wake of a new alarm or one the band has. Saving closes the sheet; the page
/// behind it then says what the band made of it.
private struct AlarmEditor: View {
    let alarm: MiAlarms.Alarm?
    let send: (MiAlarms.Change) -> Void

    private enum Kind: Hashable { case once, daily, days, bandOwn }

    @Environment(\.dismiss) private var dismiss
    @State private var time: Date
    @State private var kind: Kind
    @State private var days: Int
    @State private var isOn: Bool
    @State private var isSmart: Bool

    init(alarm: MiAlarms.Alarm?, send: @escaping (MiAlarms.Change) -> Void) {
        self.alarm = alarm
        self.send = send
        let settings = alarm?.settings ?? MiAlarms.Settings(hour: 7, minute: 0, repeats: .once, isOn: true, isSmart: false)
        _time = State(initialValue: MiAlarms.Settings.date(hour: settings.hour, minute: settings.minute))
        _isOn = State(initialValue: settings.isOn)
        _isSmart = State(initialValue: settings.isSmart)
        switch settings.repeats {
        case .once: _kind = State(initialValue: .once); _days = State(initialValue: 0)
        case .daily: _kind = State(initialValue: .daily); _days = State(initialValue: 0)
        case .days(let days): _kind = State(initialValue: .days); _days = State(initialValue: days)
        case .other: _kind = State(initialValue: .bandOwn); _days = State(initialValue: 0)
        }
    }

    /// What Save would send; nil while no day is chosen.
    private var settings: MiAlarms.Settings? {
        let repeats: MiAlarms.Repeat?
        switch kind {
        case .once: repeats = .once
        case .daily: repeats = .daily
        case .days: repeats = MiAlarms.repeats(on: days)
        case .bandOwn: repeats = alarm?.settings.repeats
        }
        guard let repeats else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let clock = calendar.dateComponents([.hour, .minute], from: time)
        guard let hour = clock.hour, let minute = clock.minute else { return nil }
        return MiAlarms.Settings(hour: hour, minute: minute, repeats: repeats, isOn: isOn, isSmart: isSmart)
    }

    private var kinds: [Kind] {
        let all: [Kind] = [.once, .daily, .days]
        if case .other? = alarm?.settings.repeats { return all + [.bandOwn] }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: alarm == nil ? String(localized: "New alarm") : String(localized: "Change alarm"))
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.m) {
                    DatePicker(String(localized: "Time"), selection: $time, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    SectionHeader(title: String(localized: "Repeat"))
                    SegmentedPicker(String(localized: "Repeat"), selection: $kind, options: kinds) { kind in
                        switch kind {
                        case .once: String(localized: "Once")
                        case .daily: String(localized: "Every day")
                        case .days: String(localized: "Chosen days")
                        case .bandOwn: String(localized: "As on the band")
                        }
                    }
                    if kind == .days { DayPicker(days: $days) }
                    ListCard {
                        if alarm != nil { ListRow(title: String(localized: "Alarm on"), accessory: .toggle($isOn)) }
                        ListRow(title: String(localized: "Smart wake"), accessory: .toggle($isSmart), showsDivider: false)
                    }
                    Footnote(String(localized: "With smart wake, the band looks for light sleep in the 10 minutes before the alarm and may wake you then."))
                    if let alarm {
                        FBDestructiveButton(title: String(localized: "Delete alarm"),
                                            confirmTitle: String(localized: "Delete \(alarm.settings.time)"),
                                            message: String(localized: "The alarm \(alarm.settings.title) is deleted from the band.")) {
                            finish(.delete(alarm))
                        }
                    }
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.bottom, FBSpace.m)
            }
            .fbPinnedPrimary(String(localized: "Save"), isEnabled: settings != nil && settings != alarm?.settings) {
                guard let settings else { return }
                finish(alarm.map { .edit($0, settings) } ?? .add(settings))
            }
        }
        .fbSheet(.form)
    }

    private func finish(_ change: MiAlarms.Change) {
        dismiss()
        send(change)
    }
}

/// Seven days to turn on and off, from the first day of the user's week.
private struct DayPicker: View {
    /// One bit per day, Monday 1 to Sunday 64.
    @Binding var days: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let calendar = Calendar.current
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: FBSpace.xxs), count: dynamicTypeSize.isAccessibilitySize ? 3 : 7),
                  spacing: FBSpace.xxs) {
            ForEach(MiAlarms.week(from: calendar.firstWeekday), id: \.self) { day in
                let isOn = days & 1 << day != 0
                Button { days ^= 1 << day } label: {
                    Text(calendar.shortWeekdaySymbols[MiAlarms.nameIndex(day)])
                        .textStyle(.button)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Color.onAction : Color.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: FBSize.minTarget)
                        .background(isOn ? Color.action : Color.surface, in: RoundedRectangle(cornerRadius: FBRadius.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.weekdaySymbols[MiAlarms.nameIndex(day)])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: days)
    }
}
