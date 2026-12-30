import Foundation

/// What the user told us about themselves. Everything is optional ("unknown" by default); the
/// formulas fall back to population defaults and say so in their confidence reasons.
struct Profile: Equatable, Codable, Sendable {
    enum Sex: String, Codable, Sendable, CaseIterable {
        case male, female, unknown
    }

    var age: Int?
    var sex: Sex
    var heightCm: Double?
    var weightKg: Double?
    var maxHROverride: Int?
    var sleepNeedMinutes: Int?
    /// The whole birth date as the number YYYYMMDD, asked for the band (docs/BODY-GOALS.md). The
    /// formulas go on using `age`. Missing in profiles and backups saved before there was one.
    var birthDate: Int?
    /// The daily goals the user chose for the band; nil until they do.
    var stepGoal: Int?
    var calorieGoal: Int?
    /// Hours.
    var standingGoal: Int?
    /// Minutes.
    var movingGoal: Int?

    init(age: Int? = nil, sex: Sex = .unknown, heightCm: Double? = nil, weightKg: Double? = nil,
         maxHROverride: Int? = nil, sleepNeedMinutes: Int? = nil, birthDate: Int? = nil,
         stepGoal: Int? = nil, calorieGoal: Int? = nil, standingGoal: Int? = nil, movingGoal: Int? = nil) {
        self.age = age
        self.sex = sex
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.maxHROverride = maxHROverride
        self.sleepNeedMinutes = sleepNeedMinutes
        self.birthDate = birthDate
        self.stepGoal = stepGoal
        self.calorieGoal = calorieGoal
        self.standingGoal = standingGoal
        self.movingGoal = movingGoal
    }

    static let unknown = Profile()

    // MARK: birth date

    /// Birth years and dates are Gregorian, whatever calendar the phone shows.
    static var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func year(of date: Date) -> Int { gregorian.component(.year, from: date) }

    /// Days in a month; 31 without a month, 29 for a February without a year.
    static func days(inMonth month: Int, year: Int?) -> Int {
        let lengths = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month) else { return 31 }
        if month == 2, let year { return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28 }
        return lengths[month - 1]
    }

    /// Year, month and day of `birthDate`; nil when it isn't a date.
    var birthParts: (year: Int, month: Int, day: Int)? {
        guard let birthDate, birthDate > 0 else { return nil }
        let (year, month, day) = (birthDate / 10000, birthDate / 100 % 100, birthDate % 100)
        guard year >= 1900, (1...12).contains(month), day >= 1, day <= Self.days(inMonth: month, year: year) else { return nil }
        return (year, month, day)
    }

    /// The year the pickers show.
    func birthYear(now: Date) -> Int? { birthParts?.year ?? age.map { Self.year(of: now) - $0 } }

    /// A month and day belong to the year they were chosen with: another year drops them.
    mutating func setBirthYear(_ year: Int?, now: Date) {
        if year != birthYear(now: now) { birthDate = nil }
        age = year.map { Self.year(of: now) - $0 }
    }

    /// The whole date, or with a part missing none. The year counts on its own either way.
    mutating func setBirth(year: Int?, month: Int?, day: Int?, now: Date) {
        setBirthYear(year, now: now)
        birthDate = nil
        guard let year, let month, let day, (1...12).contains(month),
              day >= 1, day <= Self.days(inMonth: month, year: year) else { return }
        birthDate = year * 10000 + month * 100 + day
    }

    /// Completed years on `date`, from the whole date.
    func exactAge(on date: Date) -> Int? {
        guard let birth = birthParts else { return nil }
        let today = Self.gregorian.dateComponents([.year, .month, .day], from: date)
        guard let year = today.year, let month = today.month, let day = today.day else { return nil }
        let years = year - birth.year - ((month, day) < (birth.month, birth.day) ? 1 : 0)
        return years >= 0 ? years : nil
    }

    /// The band page keeps its own values in the same profile, perhaps chosen after the Profile form
    /// was opened: saving the form must not put older ones back. `ageChanged`: the form set another year.
    mutating func takeBandValues(of stored: Profile, ageChanged: Bool) {
        if !ageChanged {
            age = stored.age
            birthDate = stored.birthDate
        }
        stepGoal = stored.stepGoal
        calorieGoal = stored.calorieGoal
        standingGoal = stored.standingGoal
        movingGoal = stored.movingGoal
    }

    // MARK: derived values used by the formulas

    /// Age assumed when unknown, for max HR only (plan: Tanaka 208 - 0.7 x age).
    static let assumedAge = 35
    /// Sleep need when not set: 8 h (7-9 h is the usual adult recommendation).
    static let defaultSleepNeedMinutes = 480

    /// Override, else 208 - 0.7 x age, else the same with the assumed age.
    var maxHR: Double {
        if let maxHROverride, maxHROverride > 100 { return Double(maxHROverride) }
        return 208 - 0.7 * Double(age ?? Self.assumedAge)
    }

    var maxHRIsKnown: Bool { (maxHROverride ?? 0) > 100 || age != nil }

    /// Banister TRIMP weighting factor: 1.92 men, 1.67 women, 1.80 unknown (plan section 5).
    var trimpK: Double {
        switch sex {
        case .male: return 1.92
        case .female: return 1.67
        case .unknown: return 1.80
        }
    }

    var sleepNeed: Int { sleepNeedMinutes.flatMap { $0 >= 240 ? $0 : nil } ?? Self.defaultSleepNeedMinutes }

    // MARK: storage

    static let defaultsKey = "freeband.profile.v1"

    static func load(from defaults: UserDefaults = .standard) -> Profile {
        guard let data = defaults.data(forKey: defaultsKey),
              let profile = try? JSONDecoder().decode(Profile.self, from: data) else { return .unknown }
        return profile
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
