import SwiftUI

/// The band's reminder to stand up (docs/CAPABILITIES.md §9.4), on the Health monitoring screen.
/// The reminder's own switch is written at once. The times and the quiet period are written
/// together with a button, and only when they fit: a time wheel changes many times on its way to
/// the value meant, and hours and quiet period have to agree with each other.
struct StandingReminderSection: View {
    let band: Band
    /// The setting as the band last returned it.
    let data: Data

    @EnvironmentObject private var model: AppModel
    /// What is chosen here and not written yet.
    @State private var edit = MiMonitoring.StandingChange()

    var body: some View {
        if let reported = MiMonitoring.standing(data) {
            let shown = MiMonitoring.standing(reported, with: edit)
            Section {
                Toggle(String(localized: "Stand-up reminder"), isOn: Binding(get: { reported.on }, set: {
                    write(MiMonitoring.StandingChange(on: $0))
                }))
                Group {
                    if let start = shown.start, let end = shown.end {
                        timePicker(String(localized: "Reminders from"), start) {
                            edit.start = $0 == reported.start ? nil : $0
                        }
                        timePicker(String(localized: "Reminders until"), end) {
                            edit.end = $0 == reported.end ? nil : $0
                        }
                    }
                    if let quiet = shown.quiet {
                        Toggle(String(localized: "Quiet period"), isOn: Binding(get: { quiet }, set: {
                            // Off again as the band has it: the times chosen for it go too.
                            edit.quiet = $0 == reported.quiet ? nil : $0
                            if !$0 { (edit.quietStart, edit.quietEnd) = (nil, nil) }
                        }))
                        if quiet, let from = shown.quietStart, let to = shown.quietEnd {
                            timePicker(String(localized: "Quiet from"), from) {
                                edit.quietStart = $0 == reported.quietStart ? nil : $0
                            }
                            timePicker(String(localized: "Quiet until"), to) {
                                edit.quietEnd = $0 == reported.quietEnd ? nil : $0
                            }
                        }
                    }
                }
                .disabled(!reported.on)
                if edit != MiMonitoring.StandingChange() {
                    let change = MiMonitoring.change(reported, saving: edit)
                    Button(String(localized: "Save to band")) {
                        write(change)
                        // From here the rows show what the band answers.
                        edit = MiMonitoring.StandingChange()
                    }
                    .disabled(MiMonitoring.standing(data, change) == nil)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem = MiMonitoring.problem(shown) {
                        Text(Self.text(problem))
                        if edit == MiMonitoring.StandingChange() {
                            Text("Freeband doesn't know what the band does with these times.")
                        }
                    }
                    Text("The band reminds you to move when you have been still for a while, during these hours.")
                    if shown.quiet != nil {
                        Text("The quiet period, for a lunch break say, has no reminders.")
                    }
                }
            }
            .fbFormRow()
        }
    }

    private func write(_ change: MiMonitoring.StandingChange) {
        model.writeMonitoring(band, .standing, MiMonitoring.standing(data, change))
    }

    /// The band's times have no date or time zone, so they are picked on a clock without either.
    private func timePicker(_ title: String, _ time: MiMonitoring.ClockTime,
                            _ set: @escaping (MiMonitoring.ClockTime) -> Void) -> some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let selection = Binding(get: {
            Date(timeIntervalSinceReferenceDate: TimeInterval(time.hour * 3600 + time.minute * 60))
        }, set: { (date: Date) in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            set(MiMonitoring.ClockTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0))
        })
        return DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, .gmt)
    }

    private static func text(_ problem: MiMonitoring.StandingProblem) -> String {
        switch problem {
        case .endNotAfterStart: String(localized: "The end has to be later than the start.")
        case .quietEndNotAfterStart: String(localized: "The quiet period has to end later than it starts.")
        case .quietOutsideHours: String(localized: "The quiet period has to be within the reminder's hours.")
        }
    }
}
