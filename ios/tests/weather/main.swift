import Foundation

// Open-Meteo's questions and answers, and when weather is due (docs/WEATHER.md sections 4 and 5).
// Prints what the app's code makes of made-up answers; check.py works out on its own what it should be.
// Build and run: the command in AGENTS.md, Tests.

func time(_ date: Date?) -> Any {
    if let date { return Int(date.timeIntervalSince1970) }
    return NSNull()
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var answers: [String: Any] = [:]
let plain = try! OpenMeteo.report(Data(contentsOf: folder.appendingPathComponent("plain.json")), fetchedAt: Date(timeIntervalSince1970: 1_798_196_879))
func index(_ value: Int?) -> Any { if let value { return value }; return NSNull() }
for file in try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
    let data = try! Data(contentsOf: file), name = file.deletingPathExtension().lastPathComponent
    if name.hasPrefix("cities") {
        do {
            answers[name] = try OpenMeteo.cities(data).map { [$0.id, $0.name, $0.region, $0.latitude, $0.longitude] as [Any] }
        } catch { answers[name] = "\(error)" }
        continue
    }
    if name.hasPrefix("air") {
        do {
            let report = plain.adding(try OpenMeteo.airQuality(data))
            let kept = try JSONDecoder().decode(WeatherReport.self, from: JSONEncoder().encode(report))
            answers[name] = [index(report.now.airQuality), report.hours.map { index($0.airQuality) },
                             report.days.map { index($0.airQuality) }, kept == report] as [Any]
        } catch { answers[name] = "\(error)" }
        continue
    }
    do {
        let report = try OpenMeteo.report(data, fetchedAt: Date(timeIntervalSince1970: 1_798_196_879))
        let now = report.now
        // It is kept between launches, so it has to survive that.
        let again = try JSONDecoder().decode(WeatherReport.self, from: JSONEncoder().encode(report))
        answers[name] = [
            "now": [now.temperature, now.code, now.humidity, now.windSpeed, now.windDirection, now.uv] as [Any],
            "hours": report.hours.map { [time($0.start), $0.temperature, $0.code, $0.windSpeed, $0.windDirection] as [Any] },
            "days": report.days.map { [$0.date, $0.highest, $0.lowest, $0.code, time($0.sunrise), time($0.sunset)] as [Any] },
            "sent": ["Pacific/Kiritimati", "UTC", "Pacific/Pago_Pago"].map { report.days(in: TimeZone(identifier: $0)!).map(\.date) },
            "kept": again == report,
        ] as [String: Any]
    } catch { answers[name] = "\(error)" }
}

let city = WeatherCity(id: 1, name: "Reykjavik", region: "", latitude: 64.13548, longitude: -21.89541)
let equator = WeatherCity(id: 2, name: "Quito", region: "", latitude: -0.0049, longitude: 0.005)

// Moments on a clock in Istanbul (UTC+3): 2026-12-25 at 14:00.
let istanbul = TimeZone(identifier: "Europe/Istanbul")!
let now = Date(timeIntervalSince1970: 1_798_196_400)
func ago(_ minutes: Double?, from moment: Date) -> Date? { minutes.map { moment.addingTimeInterval(-$0 * 60) } }
func due(_ sent: Double?, _ tried: Double?, at moment: Date = now) -> Bool {
    WeatherSchedule.isDue(lastSent: ago(sent, from: moment), lastAttempt: ago(tried, from: moment), now: moment, zone: istanbul)
}
let afterMidnight = Date(timeIntervalSince1970: 1_798_232_400 + 600)  // 00:10 on the 26th

let out: [String: Any] = [
    "answers": answers,
    "forecast_url": OpenMeteo.forecastURL(city).absoluteString,
    "forecast_url_zero": OpenMeteo.forecastURL(equator).absoluteString,
    "air_url": OpenMeteo.airQualityURL(city).absoluteString,
    "search_urls": ["  Reykjavik ", "São Paulo", "a&b=c+d#e/f?", "Ağrı", "x", " ", ""].map { OpenMeteo.searchURL($0)?.absoluteString ?? "nil" },
    "sky": (-1...100).map { OpenMeteo.sky($0).map { "\($0)" } ?? "nil" },
    // never sent; 49 and 51 minutes; a clock set back; tried 14 and 16 minutes ago
    "due": [due(nil, nil), due(49, nil), due(51, nil), due(-5, nil), due(nil, 14), due(nil, 16), due(51, 14), due(49, 16),
            // ten past twelve: from before midnight, and from after it
            due(15, nil, at: afterMidnight), due(5, nil, at: afterMidnight)],
    "request": [nil, 0.5, 1.5, -0.5].map { WeatherSchedule.answersRequest(lastSent: ago($0, from: now), now: now) },
    "good": [29, 31, 179, 181].flatMap { minutes in
        [WeatherSchedule.fresh, WeatherSchedule.usable].map { WeatherSchedule.isGood(ago(minutes, from: now)!, for: $0, now: now, zone: istanbul) }
    },
]
print(String(data: try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), encoding: .utf8)!)
