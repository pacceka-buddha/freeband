// Body details, daily goals and the goal alert (docs/BODY-GOALS.md). Every value here is made up.
// Part of the protocol tests: main.swift merges these into what check_vectors.py recomputes.
import Foundation

private func goalNoon(_ day: String) -> Date { ISO8601DateFormatter().date(from: day + "T12:00:00Z")! }

private func goalMessage(_ type: UInt64, _ subtype: UInt64, status: UInt64? = 0, field: Int? = nil, body: PBWriter? = nil) -> Data {
    var command = PBWriter()
    command.varint(1, type)
    command.varint(2, subtype)
    if let field, let body {
        var health = PBWriter()
        health.message(field, body)
        command.message(10, health)
    }
    if let status { command.varint(100, status) }
    return command.data
}

/// health(10).goalNotification(13), with a field the app doesn't know.
private func alertReply(_ enabled: [UInt64], _ second: UInt64 = 0, type: UInt64 = 8) -> Data {
    var body = PBWriter()
    for value in enabled { body.varint(1, value) }
    body.varint(2, second)
    body.string(7, "abc")
    return goalMessage(type, 21, field: 13, body: body)
}

/// health(10).goalsConfig(38). The first goal of the list has a second field, and the message ends with
/// fields of both fixed widths: all must come back as they were.
private func goalsReply(_ current: [UInt64], _ supported: [UInt64] = [1, 2, 3, 4], broken: Bool = false) -> Data {
    var body = PBWriter()
    for (at, id) in current.enumerated() {
        var goal = PBWriter()
        goal.varint(1, id)
        if at == 0 { goal.varint(2, 300) }
        body.message(1, goal)
    }
    for id in supported {
        var goal = PBWriter()
        goal.varint(1, id)
        body.message(2, goal)
    }
    if broken { body.bytes(1, Data([0x10, 0x01])) }
    var bytes = body.data
    bytes.append(contentsOf: [0x2D, 1, 2, 3, 4])                    // field 5, wire type 5
    bytes.append(contentsOf: [0x31, 1, 2, 3, 4, 5, 6, 7, 8])        // field 6, wire type 1
    var health = PBWriter()
    health.bytes(38, bytes)
    var command = PBWriter()
    command.varint(1, 8)
    command.varint(2, 42)
    command.message(10, health)
    command.varint(100, 0)
    return command.data
}

private func goalWord(_ result: MiGoals.SendResult) -> String { "\(result)" }
private func goalWord(_ result: MiGoals.Result) -> String {
    switch result {
    case .done: return "done"
    case .unchanged(let answer): return "unchanged \(answer)"
    case .unknown: return "unknown"
    case .notSent: return "not sent"
    case .failed(let trouble): return "failed \(trouble)"
    }
}
private func goalWord(_ value: Int?) -> String { value.map { "\($0)" } ?? "-" }
private func goalWord(_ profile: Profile) -> String {
    "\(goalWord(profile.age))/\(goalWord(profile.birthDate))/\(profile.sex)/\(goalWord(profile.heightCm.map { Int($0) }))/"
        + [profile.stepGoal, profile.calorieGoal, profile.standingGoal, profile.movingGoal].map { goalWord($0) }.joined(separator: ",")
}

private func sendRun(_ details: MiGoals.Details, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let exchange = MiGoals.send(details) { ends.append(goalWord($0)) }
    return conversation(exchange, events) + ends
}

private func settingRun(_ setting: MiGoals.Setting, _ new: UInt64?, _ events: [BandEvent]) -> [String] {
    var ends: [String] = []
    let exchange = MiGoals.exchange(setting, change: new) { value, result in
        ends.append((value.map { "\($0)" } ?? "nil") + ": " + goalWord(result))
    }
    return conversation(exchange, events) + ends
}

func goalVectors() -> [String: Any] {
    let before = goalNoon("2026-06-14"), after = goalNoon("2026-06-15")   // the day before a birthday, and the day
    let man = Profile(age: 37, sex: .male, heightCm: 181, weightKg: 72.5, birthDate: 1989_06_15,
                      stepGoal: 8500, calorieGoal: 450, standingGoal: 11, movingGoal: 35)
    let woman = Profile(age: 26, sex: .female, heightCm: 163.6, weightKg: 58.4, maxHROverride: 191, birthDate: 2000_02_29,
                        stepGoal: 30000, calorieGoal: 2000, standingGoal: 6, movingGoal: 240)
    let manNow = MiGoals.details(of: man, now: before)!

    func without(_ change: (inout Profile) -> Void) -> String {
        var profile = man
        change(&profile)
        return MiGoals.missing(in: profile, now: before).map { "\($0)" }.joined(separator: " ")
            + (MiGoals.details(of: profile, now: before) == nil ? "" : " but sends")
    }
    var lowOverride = man
    lowOverride.maxHROverride = 90

    // Profile.swift: the birth date, and what stays readable.
    let old = try! JSONDecoder().decode(Profile.self, from: Data(#"{"age":40,"sex":"female","heightCm":170}"#.utf8))
    let round = try! JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(man))
    var typed = Profile(age: 36)
    var births = [goalWord(typed.birthYear(now: after))]
    for (year, month, day) in [(1990, 6, 15), (1990, 2, 29), (1992, 2, 29), (1990, nil, 1), (1990, 6, nil),
                               (1990, 6, 0), (1990, 13, 1), (nil, 6, 15)] as [(Int?, Int?, Int?)] {
        typed.setBirth(year: year, month: month, day: day, now: after)
        births.append(goalWord(typed))
    }
    var years: [String] = []
    for year in [1989, 1991, nil] as [Int?] {
        var profile = man
        profile.setBirthYear(year, now: after)
        years.append(goalWord(profile))
    }
    let form = Profile(age: 50, sex: .female, heightCm: 150)
    var untouched = form, retyped = form
    untouched.takeBandValues(of: man, ageChanged: false)
    retyped.takeBandValues(of: man, ageChanged: true)

    let accepted = goalMessage(8, 0), bare = goalMessage(8, 0, status: nil)
    // A reply that carries values back must not put them into the log either.
    var echoed = PBWriter()
    echoed.varint(1, 181)
    let echo = goalMessage(8, 0, field: 1, body: echoed)
    var lines: [String] = []
    let logged = MiGoals.send(manNow) { _ in }
    for reply in [echo, bare] { lines += logged.summary(PBMessage(reply)!) ?? ["whole"] }

    let on = alertReply([1]), off = alertReply([0], 1)
    let moving = goalsReply([2, 1, 3]), standing = goalsReply([4, 2, 1])
    func value(_ data: Data, _ setting: MiGoals.Setting) -> String {
        MiGoals.value(PBMessage(data)!, setting).map { "\($0)" } ?? "nil"
    }
    func changed(_ data: Data, _ setting: MiGoals.Setting, to new: UInt64) -> String {
        MiGoals.changed(PBMessage(data)!, setting, to: new).map(hex) ?? "nil"
    }

    return [
        "goal_cmds": [man, woman].flatMap { profile in
            [before, after].map { hex(MiGoals.command(MiGoals.details(of: profile, now: $0)!)) }
        },
        "goal_max_hr": [goalWord(MiGoals.maxHeartRate(of: man, now: before)), goalWord(MiGoals.maxHeartRate(of: man, now: after)),
                        goalWord(MiGoals.maxHeartRate(of: woman, now: after)), goalWord(MiGoals.maxHeartRate(of: lowOverride, now: after)),
                        goalWord(MiGoals.maxHeartRate(of: Profile(age: 40, maxHROverride: 180), now: after))],
        "goal_missing": [
            MiGoals.missing(in: Profile(), now: before).map { "\($0)" }.joined(separator: " "),
            without { _ in },
            without { $0.sex = .unknown },
            without { $0.birthDate = nil },
            without { $0.birthDate = 1990_02_29 },
            without { $0.birthDate = 2030_01_01 },
            without { $0.heightCm = nil },
            without { $0.weightKg = nil },
            without { $0.stepGoal = nil },
            without { $0.calorieGoal = nil },
            without { $0.standingGoal = nil },
            without { $0.movingGoal = 0 },
        ],
        "goal_log": [BandLogText.text(MiGoals.command(manNow)), BandLogText.text(accepted), BandLogText.text(echo),
                     BandLogText.text(Data([0x08, 0x08, 0x10, 0x00, 0xFF])), BandLogText.text(MiGoals.get(.alert)),
                     BandLogText.text(MiGoals.get(.third))],
        "goal_summary": lines,
        "goal_send": [
            sendRun(manNow, [.reply(accepted)]),
            sendRun(manNow, [.reply(bare)]),
            sendRun(manNow, [.reply(goalMessage(8, 0, status: 2))]),
            sendRun(manNow, [.silence, .silence]),
            // not confirmed, but the band answers the check: as a Smart Band 9 does
            sendRun(manNow, [.silence, .reply(on), .reply(goalMessage(2, 1, status: nil))]),
            sendRun(manNow, []),
            // answers to something else count for nothing
            sendRun(manNow, [.reply(on), .reply(goalMessage(2, 0)), .reply(accepted)]),
        ],
        "goal_alert_values": [on, off, alertReply([]), alertReply([1, 1]), alertReply([2]), alertReply([1], type: 9),
                              goalMessage(8, 21), moving].map { value($0, .alert) },
        "goal_alert_changed": [changed(on, .alert, to: 0), changed(off, .alert, to: 1), changed(alertReply([]), .alert, to: 1)],
        "goal_third_values": [moving, standing, goalsReply([2, 1]), goalsReply([3, 4]), goalsReply([2, 1, 3], [1, 2, 3]),
                              goalsReply([2, 1, 3], [1, 2, 4]), goalsReply([2, 1, 3], broken: true),
                              goalMessage(8, 42), on].map { value($0, .third) },
        "goal_third_changed": [changed(moving, .third, to: 4), changed(standing, .third, to: 3),
                               changed(goalsReply([2, 1]), .third, to: 4)],
        "goal_runs": [
            settingRun(.alert, nil, [.reply(on)]),
            settingRun(.alert, 0, [.reply(on), .reply(goalMessage(8, 22)), .resume, .reply(off)]),
            settingRun(.alert, 0, [.reply(on), .reply(goalMessage(8, 22, status: 1)), .resume, .reply(on)]),
            settingRun(.alert, 0, [.reply(on), .reply(goalMessage(8, 22, status: nil)), .resume, .reply(on)]),
            settingRun(.alert, 0, [.reply(on), .silence, .reply(on)]),
            settingRun(.alert, 0, [.reply(on), .silence, .reply(off)]),
            settingRun(.alert, 0, [.reply(on), .reply(goalMessage(8, 22)), .resume, .silence]),
            settingRun(.alert, 0, [.reply(on), .reply(goalMessage(8, 22))]),
            settingRun(.alert, 1, [.reply(on)]),
            settingRun(.alert, 0, [.reply(alertReply([]))]),
            settingRun(.alert, nil, [.reply(goalMessage(8, 21, status: 1))]),
            settingRun(.alert, nil, [.silence]),
            settingRun(.alert, 0, []),
            settingRun(.third, nil, [.reply(moving)]),
            settingRun(.third, 4, [.reply(moving), .reply(goalMessage(8, 43)), .resume, .reply(goalsReply([2, 1, 4]))]),
        ],
        "goal_profile_old": goalWord(old),
        "goal_profile_round": round == man,
        "goal_profile_days": ([(2, 1990), (2, 1992), (2, 1900), (2, 2000), (2, nil), (4, nil), (12, 1990), (0, nil)] as [(Int, Int?)])
            .map { Profile.days(inMonth: $0.0, year: $0.1) },
        "goal_profile_births": births,
        "goal_profile_years": years,
        "goal_profile_year_shown": [goalWord(Profile(age: 30, birthDate: 1989_06_15).birthYear(now: after)),
                                    goalWord(Profile(age: 30).birthYear(now: after)), goalWord(Profile().birthYear(now: after)),
                                    goalWord(Profile(age: 30, birthDate: 19891345).birthYear(now: after))],
        "goal_profile_ages": [goalWord(man.exactAge(on: before)), goalWord(man.exactAge(on: after)),
                              goalWord(Profile(birthDate: 2030_01_01).exactAge(on: after)), goalWord(Profile(birthDate: 5).exactAge(on: after))],
        "goal_profile_merge": [goalWord(untouched), goalWord(retyped)],
    ]
}
