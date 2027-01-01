import Foundation

/// The body details and daily goals a band is told (Command{8, 0}), and the two goal settings it can
/// report: the goal alert (8/21, 8/22) and which goal is the third one (8/42, 8/43). Messages,
/// sources and rules: docs/BODY-GOALS.md.
///
/// 8/0 can't be read back and holds body values: it goes out only when the user says so, always
/// complete, and never into the log (`BandLogText`).
enum MiGoals {
    static let type: UInt64 = 8
    /// The band's payload field, `health`.
    private static let field = 10

    private static func command(_ subtype: UInt64, _ health: PBWriter? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, type)
        command.varint(2, subtype)
        if let health { command.message(field, health) }
        return command.data
    }

    // MARK: body details and goals

    /// Everything the message carries.
    struct Details: Equatable {
        var heightCm: Int
        var weightKg: Double
        /// YYYYMMDD.
        var birthDate: Int
        /// Male or female.
        var sex: Profile.Sex
        var maxHeartRate: Int
        var calories: Int
        var steps: Int
        var standingHours: Int
        var movingMinutes: Int
    }

    /// A value the user has yet to enter.
    enum Missing: CaseIterable { case sex, birthDate, height, weight, steps, calories, standing, moving }

    static func missing(in profile: Profile, now: Date) -> [Missing] {
        Missing.allCases.filter { value in
            switch value {
            case .sex: return profile.sex == .unknown
            case .birthDate: return profile.exactAge(on: now) == nil
            case .height: return !((profile.heightCm ?? 0) >= 1)
            case .weight: return !((profile.weightKg ?? 0) >= 1)
            case .steps: return (profile.stepGoal ?? 0) < 1
            case .calories: return (profile.calorieGoal ?? 0) < 1
            case .standing: return (profile.standingGoal ?? 0) < 1
            case .moving: return (profile.movingGoal ?? 0) < 1
            }
        }
    }

    /// The maximum heart rate set on the Profile page, else the profile's formula with the age on `now`.
    static func maxHeartRate(of profile: Profile, now: Date) -> Int? {
        var profile = profile
        guard let age = profile.exactAge(on: now) else { return nil }
        profile.age = age
        return Int(profile.maxHR.rounded())
    }

    /// nil unless every value is there: nothing is assumed for a band.
    static func details(of profile: Profile, now: Date) -> Details? {
        guard missing(in: profile, now: now).isEmpty, let maxHeartRate = maxHeartRate(of: profile, now: now),
              let height = profile.heightCm, let weight = profile.weightKg, let birthDate = profile.birthDate,
              let calories = profile.calorieGoal, let steps = profile.stepGoal,
              let standing = profile.standingGoal, let moving = profile.movingGoal else { return nil }
        return Details(heightCm: Int(height.rounded()), weightKg: weight, birthDate: birthDate, sex: profile.sex,
                       maxHeartRate: maxHeartRate, calories: calories, steps: steps,
                       standingHours: standing, movingMinutes: moving)
    }

    static func command(_ details: Details) -> Data {
        var height = PBWriter()
        height.varint(1, UInt64(details.heightCm))
        var info = height.data
        // Field 2, the weight, is a float (wire type 5), which PBWriter has no call for.
        info.append(2 << 3 | 5)
        withUnsafeBytes(of: Float(details.weightKg).bitPattern.littleEndian) { info.append(contentsOf: $0) }
        var rest = PBWriter()
        rest.varint(3, UInt64(details.birthDate))
        rest.varint(4, details.sex == .female ? 2 : 1)
        rest.varint(5, UInt64(details.maxHeartRate))
        rest.varint(6, UInt64(details.calories))
        rest.varint(7, UInt64(details.steps))
        rest.varint(9, UInt64(details.standingHours))
        rest.varint(11, UInt64(details.movingMinutes))
        info.append(rest.data)
        var health = PBWriter()
        health.bytes(1, info)
        return command(0, health)
    }

    enum SendResult: Equatable {
        /// Status 0.
        case accepted
        /// The band answered without saying yes or no.
        case unclear
        case refused(UInt64)
        /// No answer to this, though the band answers other things: it has the values or it doesn't, and
        /// only its own screen can tell. A Smart Band 9 answers like this (docs/BODY-GOALS.md 2.3).
        case unconfirmed
        /// The band answered nothing in time. It may have the values all the same.
        case silent
        /// The session ended first; whether anything arrived isn't known.
        case interrupted
    }

    /// Sends the message once and reads the band's answer to it. `onEnd` is called once.
    static func send(_ details: Details, onEnd: @escaping (SendResult) -> Void) -> BandExchange {
        // The message is the exchange's question: there is nothing to ask before or after it.
        BandExchange("body and goals", question: command(details), check: MiAuth.batteryCommand(), answer: { _ in nil }, summary: { message in
            guard message.varints[1] == type else { return nil }
            // The values stay out of the log, whatever the band sends back.
            return ["8/\(message.varints[2] ?? 0)" + (message.varints[100].map { ", status \($0)" } ?? ", no status")]
        }) { report in
            onEnd(sendResult(report))
        }
    }

    static func sendResult(_ report: BandExchange.Report) -> SendResult {
        switch report.trouble {
        case .silent?: return report.connectionWorks ? .unconfirmed : .silent
        case .refused(let status)?: return .refused(status)
        case .interrupted?: return .interrupted
        case nil: return report.before?.varints[100] == 0 ? .accepted : .unclear
        }
    }

    // MARK: goal alert and third goal

    enum Setting: CaseIterable {
        case alert, third

        var readSubtype: UInt64 { self == .alert ? 21 : 42 }
        var writeSubtype: UInt64 { readSubtype + 1 }
        /// Its field in `health`.
        var field: Int { self == .alert ? 13 : 38 }
    }

    /// The goal ids that can be the third goal; steps (1) and calories (2) are the other two.
    static let movingID: UInt64 = 3, standingID: UInt64 = 4

    static func get(_ setting: Setting) -> Data { command(setting.readSubtype) }

    private static func body(_ message: PBMessage, _ setting: Setting) -> PBFields? {
        guard message.varints[1] == type else { return nil }
        return message.message(field)?.blobs[setting.field].flatMap { PBFields($0) }
    }

    /// What the band says the setting is: the alert 0 off or 1 on, the third goal `movingID` or
    /// `standingID`. nil when that isn't clear, and then nothing is shown or written.
    static func value(_ message: PBMessage, _ setting: Setting) -> UInt64? {
        guard let body = body(message, setting) else { return nil }
        switch setting {
        case .alert:
            let enabled = body.fields.filter { $0.number == 1 }
            guard enabled.count == 1, enabled[0].wire == 0, enabled[0].varint <= 1 else { return nil }
            return enabled[0].varint
        case .third:
            guard let current = ids(body, 1), let supported = ids(body, 2),
                  supported.contains(movingID), supported.contains(standingID) else { return nil }
            let third = current.filter { $0 == movingID || $0 == standingID }
            return third.count == 1 ? third[0] : nil
        }
    }

    /// The goal ids of a list; nil when an entry isn't understood.
    private static func ids(_ body: PBFields, _ number: Int) -> [UInt64]? {
        var ids: [UInt64] = []
        for entry in body.fields where entry.number == number {
            guard entry.wire == 2, let id = PBFields(entry.bytes)?.varint(1) else { return nil }
            ids.append(id)
        }
        return ids
    }

    /// The command that writes `new`: the band's own message with only that changed. nil when the
    /// message holds no clear value.
    static func changed(_ message: PBMessage, _ setting: Setting, to new: UInt64) -> Data? {
        guard let old = value(message, setting), var body = body(message, setting) else { return nil }
        let bytes: Data
        switch setting {
        case .alert:
            body.set(1, varint: new)
            bytes = body.data
        case .third:
            bytes = encode(body.fields.map { entry in
                guard entry.number == 1, var goal = PBFields(entry.bytes), goal.varint(1) == old else { return entry }
                goal.set(1, varint: new)
                var patched = entry
                patched.bytes = goal.data
                return patched
            })
        }
        var health = PBWriter()
        health.bytes(setting.field, bytes)
        return command(setting.writeSubtype, health)
    }

    /// PBFields can't be put together from a list of fields; this writes one.
    private static func encode(_ fields: [PBFields.Field]) -> Data {
        var data = Data()
        func put(_ value: UInt64) {
            var rest = value
            while rest >= 0x80 {
                data.append(UInt8(rest & 0x7F) | 0x80)
                rest >>= 7
            }
            data.append(UInt8(rest))
        }
        for field in fields {
            put(UInt64(field.number) << 3 | UInt64(field.wire))
            if field.wire == 0 {
                put(field.varint)
                continue
            }
            if field.wire == 2 { put(UInt64(field.bytes.count)) }
            data.append(field.bytes)
        }
        return data
    }

    enum Result: Equatable {
        /// Read, or written and read back as wanted.
        case done
        /// Read again after the change, and it isn't what was wanted.
        case unchanged(BandExchange.Answer)
        /// The change went out, but the setting couldn't be read afterwards.
        case unknown
        /// Nothing went out: the band's answer wasn't clear.
        case notSent
        case failed(BandExchange.Trouble)
    }

    /// The band's yes or no to a write.
    static func answer(_ message: PBMessage) -> BandExchange.Answer {
        guard let status = message.varints[100] else { return .unclear }
        return status == 0 ? .accepted : .refused(status)
    }

    /// Reads a setting; with `new`, writes it and reads it again. `onEnd` gets the band's latest
    /// value, nil when there is none to show.
    static func exchange(_ setting: Setting, change new: UInt64? = nil,
                         onEnd: @escaping (UInt64?, Result) -> Void) -> BandExchange {
        var write: ((PBMessage) -> Data?)?
        if let new {
            write = { message in value(message, setting) == new ? nil : changed(message, setting, to: new) }
        }
        // Neither answer holds a body value, so the log has them whole: the first reads on a band show
        // what it really sends.
        return BandExchange(setting == .alert ? "goal alert" : "third goal", question: get(setting), change: write,
                            answer: { answer($0) }, summary: { _ in nil }) { report in
            onEnd((report.sent ? report.after : report.before).flatMap { value($0, setting) },
                  result(setting, new, report))
        }
    }

    static func result(_ setting: Setting, _ new: UInt64?, _ report: BandExchange.Report) -> Result {
        guard report.sent else {
            if let trouble = report.trouble { return .failed(trouble) }
            guard let new else { return .done }
            return report.before.flatMap { value($0, setting) } == new ? .done : .notSent
        }
        guard let now = report.after.flatMap({ value($0, setting) }) else { return .unknown }
        return now == new ? .done : .unchanged(report.answer ?? .silent)
    }
}
