import SwiftData
import SwiftUI

/// What the band knows about its wearer (docs/BODY-GOALS.md): body details and daily goals, sent only
/// when the user says so, and the two goal settings a band can report. The values are the profile's,
/// kept as they are chosen.
struct BodyGoalsView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @Query private var matches: [Band]
    @StateObject private var goals = BandGoals()
    @State private var profile = Profile.load()
    /// The profile the stored scores were computed with.
    @State private var scored = Profile.load()
    /// Chosen before the whole birth date is there; 0 is not set.
    @State private var month = Profile.load().birthParts?.month ?? 0
    @State private var day = Profile.load().birthParts?.day ?? 0
    /// Another session had the band when the screen opened.
    @State private var isWaiting = false
    @State private var confirming = false
    @AppStorage(UnitSetting.storageKey) private var units = UnitSetting.system.rawValue

    init(bandID: UUID) {
        self.bandID = bandID
        _matches = Query(filter: #Predicate<Band> { $0.id == bandID })
    }

    private var band: Band? { matches.first }
    private var busy: Bool { goals.isWorking || link.phase.isBusy }
    private var unitSetting: UnitSetting { UnitSetting(rawValue: units) ?? .system }
    /// Set once the user has read, for this band, that sending replaces what Mi Fitness set.
    private var confirmedKey: String { "bodyGoals.confirmed.\(bandID.uuidString)" }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                aboutSection
                goalSection
                sendSection.id("send")
                bandSection.id("on-band")
            }
            .fbFormStyle()
            .debugScroll(proxy)
        }
        .navigationTitle(String(localized: "Body and goals"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reload()
            isWaiting = link.phase.isBusy
            if !isWaiting { read() }
        }
        .onChange(of: link.phase.isBusy) { _, isBusy in
            guard isWaiting, !isBusy else { return }
            isWaiting = false
            read()
        }
        .onChange(of: profile) { _, new in
            new.save()
            // What the last send said was about other values.
            goals.sendMessage = nil
        }
        .onDisappear {
            if (profile.age, profile.sex, profile.maxHROverride) != (scored.age, scored.sex, scored.maxHROverride) {
                scored = profile
                model.rescoreAll()
            }
        }
    }

    // MARK: sections

    private var aboutSection: some View {
        Section {
            SexPicker(selection: $profile.sex)
            BirthYearPicker(year: Binding(get: { profile.birthYear(now: Date()) ?? 0 },
                                          set: { setBirth(year: $0, month: month, day: day) }))
            Picker(String(localized: "Birth month"), selection: Binding(
                get: { month }, set: { setBirth(year: profile.birthYear(now: Date()) ?? 0, month: $0, day: day) })) {
                Text("Not set").tag(0)
                ForEach(1...12, id: \.self) { Text(verbatim: Self.monthNames[$0 - 1]).tag($0) }
            }
            Picker(String(localized: "Birth day"), selection: Binding(
                get: { day }, set: { setBirth(year: profile.birthYear(now: Date()) ?? 0, month: month, day: $0) })) {
                Text("Not set").tag(0)
                ForEach(1...Profile.days(inMonth: month, year: profile.birthYear(now: Date())), id: \.self) {
                    Text(verbatim: "\($0)").tag($0)
                }
            }
            HeightPicker(height: $profile.heightCm, units: unitSetting)
            WeightPicker(weight: $profile.weightKg, units: unitSetting)
            MaxHeartRatePicker(maxHR: $profile.maxHROverride)
        } header: {
            Text("About you")
        } footer: {
            VStack(alignment: .leading, spacing: FBSpace.xxs) {
                Text("The same values as on the Profile page in Freeband settings.")
                if profile.maxHROverride == nil, let rate = MiGoals.maxHeartRate(of: profile, now: Date()) {
                    Text("From age, the band gets \(FBFormat.bpm(Double(rate))).")
                }
            }
        }
        .fbFormRow()
    }

    private var goalSection: some View {
        Section {
            goalPicker(String(localized: "Steps"), $profile.stepGoal, stride(from: 1000, through: 30000, by: 500)) {
                FBFormat.number($0)
            }
            goalPicker(String(localized: "Calories"), $profile.calorieGoal, stride(from: 50, through: 2000, by: 50)) {
                String(localized: "\(FBFormat.number($0)) kcal")
            }
            goalPicker(String(localized: "Standing hours"), $profile.standingGoal, stride(from: 1, through: 18, by: 1)) {
                FBFormat.duration(minutes: Double($0 * 60))
            }
            goalPicker(String(localized: "Moving minutes"), $profile.movingGoal, stride(from: 10, through: 240, by: 5)) {
                FBFormat.duration(minutes: Double($0))
            }
        } header: {
            Text("Daily goals")
        }
        .fbFormRow()
    }

    private var sendSection: some View {
        let missing = MiGoals.missing(in: profile, now: Date())
        return Section {
            Button(goals.isSending ? String(localized: "Sending…") : String(localized: "Send to band")) { send() }
                .buttonStyle(.fbPrimary)
                .disabled(!missing.isEmpty || busy || band == nil)
                .confirmationDialog(String(localized: "Replace what Mi Fitness set?"), isPresented: $confirming,
                                    titleVisibility: .visible) {
                    Button(String(localized: "Send to band")) { send(confirmed: true) }
                } message: {
                    Text("The band takes these body details and goals in place of the ones set with Mi Fitness. Freeband can't read the old ones, so it can't put them back.")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        } footer: {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                if let message = goals.sendMessage {
                    Text(message).foregroundStyle(.textPrimary)
                }
                if !missing.isEmpty {
                    Text("Still needed: \(FBFormat.list(missing.map { Self.name($0) })).")
                }
                Text("Sending replaces the body details and goals set with Mi Fitness. Freeband can't read them from the band, so it sends all of them, and only when you tap Send to band.")
            }
        }
    }

    /// Rows only for what the band answered.
    private var bandSection: some View {
        Section {
            if let alert = goals.values[.alert] {
                HStack {
                    Toggle(String(localized: "Goal alerts"), isOn: Binding(
                        get: { alert == 1 }, set: { write(.alert, $0 ? 1 : 0) }))
                    if goals.changing == .alert { ProgressView() }
                }
                .disabled(busy)
            }
            if let third = goals.values[.third] {
                Picker(String(localized: "Third goal"), selection: Binding(get: { third }, set: { write(.third, $0) })) {
                    Text("Standing hours").tag(MiGoals.standingID)
                    Text("Moving minutes").tag(MiGoals.movingID)
                }
                .disabled(busy)
            }
            if goals.isReading {
                Text("Reading from the band…").foregroundStyle(.textSecondary)
            } else if !busy {
                Button(String(localized: "Read from the band again")) { read() }
            }
        } header: {
            Text("On the band")
        } footer: {
            VStack(alignment: .leading, spacing: FBSpace.xxs) {
                if let message = goals.settingMessage {
                    Text(message).foregroundStyle(.textPrimary)
                }
                Text("The goal alert and the third goal show up when the band reports them. A change goes to the band at once.")
            }
        }
        .fbFormRow()
    }

    private func goalPicker(_ title: String, _ value: Binding<Int?>, _ choices: StrideThrough<Int>,
                            _ text: @escaping (Int) -> String) -> some View {
        Picker(title, selection: Binding(get: { value.wrappedValue ?? 0 }, set: { value.wrappedValue = $0 == 0 ? nil : $0 })) {
            Text("Not set").tag(0)
            ForEach(Array(choices), id: \.self) { Text(verbatim: text($0)).tag($0) }
        }
    }

    // MARK: actions

    private static var monthNames: [String] {
        var calendar = Profile.gregorian
        calendar.locale = .current
        return calendar.standaloneMonthSymbols
    }

    private static func name(_ missing: MiGoals.Missing) -> String {
        switch missing {
        case .sex: String(localized: "Sex")
        case .birthDate: String(localized: "Birth date")
        case .height: String(localized: "Height")
        case .weight: String(localized: "Weight")
        case .steps: String(localized: "Steps")
        case .calories: String(localized: "Calories")
        case .standing: String(localized: "Standing hours")
        case .moving: String(localized: "Moving minutes")
        }
    }

    /// The profile may have been changed on its own page since this one was last on screen.
    private func reload() {
        profile = Profile.load()
        if let birth = profile.birthParts { (month, day) = (birth.month, birth.day) }
    }

    private func setBirth(year: Int, month: Int, day: Int) {
        self.month = month
        self.day = day > Profile.days(inMonth: month, year: year == 0 ? nil : year) ? 0 : day
        profile.setBirth(year: year == 0 ? nil : year, month: month == 0 ? nil : month,
                         day: self.day == 0 ? nil : self.day, now: Date())
    }

    private func read() {
        if let band { model.readGoalSettings(goals, on: band) }
    }

    private func write(_ setting: MiGoals.Setting, _ value: UInt64) {
        if let band { model.setGoalSetting(goals, on: band, setting, to: value) }
    }

    private func send(confirmed: Bool = false) {
        guard let band, let details = MiGoals.details(of: profile, now: Date()) else { return }
        guard confirmed || UserDefaults.standard.bool(forKey: confirmedKey) else {
            confirming = true
            return
        }
        UserDefaults.standard.set(true, forKey: confirmedKey)
        model.sendBodyGoals(goals, on: band, details)
    }
}

// The profile's rows, on this page and on the Profile page.

struct SexPicker: View {
    @Binding var selection: Profile.Sex

    var body: some View {
        Picker(String(localized: "Sex"), selection: $selection) {
            Text("Not set").tag(Profile.Sex.unknown)
            Text("Female").tag(Profile.Sex.female)
            Text("Male").tag(Profile.Sex.male)
        }
    }
}

struct BirthYearPicker: View {
    /// 0 is not set.
    @Binding var year: Int

    var body: some View {
        let currentYear = Profile.year(of: Date())
        Picker(String(localized: "Birth year"), selection: $year) {
            Text("Not set").tag(0)
            ForEach((1930...(currentYear - 10)).reversed(), id: \.self) { Text(verbatim: "\($0)").tag($0) }
        }
    }
}

struct HeightPicker: View {
    @Binding var height: Double?
    let units: UnitSetting

    var body: some View {
        Picker(String(localized: "Height"), selection: Binding(
            get: { Int((height ?? 0).rounded()) }, set: { height = $0 == 0 ? nil : Double($0) })) {
            Text("Not set").tag(0)
            ForEach(120...220, id: \.self) { cm in
                Text(Measurement(value: Double(cm), unit: UnitLength.centimeters)
                    .formatted(.measurement(width: .abbreviated, usage: .personHeight).locale(units.locale))).tag(cm)
            }
        }
    }
}

struct WeightPicker: View {
    @Binding var weight: Double?
    let units: UnitSetting

    var body: some View {
        Picker(String(localized: "Weight"), selection: Binding(
            get: { Int((weight ?? 0).rounded()) }, set: { weight = $0 == 0 ? nil : Double($0) })) {
            Text("Not set").tag(0)
            ForEach(35...200, id: \.self) { kg in
                Text(Measurement(value: Double(kg), unit: UnitMass.kilograms)
                    .formatted(.measurement(width: .abbreviated, usage: .personWeight).locale(units.locale))).tag(kg)
            }
        }
    }
}

struct MaxHeartRatePicker: View {
    @Binding var maxHR: Int?

    var body: some View {
        Picker(String(localized: "Maximum heart rate"), selection: Binding(
            get: { maxHR ?? 0 }, set: { maxHR = $0 == 0 ? nil : $0 })) {
            Text("From age").tag(0)
            ForEach(150...220, id: \.self) { Text(FBFormat.bpm(Double($0))).tag($0) }
        }
    }
}
