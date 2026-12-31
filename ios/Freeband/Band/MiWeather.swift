import Foundation

/// The weather on the band: Command{10, …}, payload in field 12. Messages, order and what is known
/// about them: docs/WEATHER.md.
enum MiWeather {
    static let type: UInt64 = 10

    enum Subtype {
        static let current: UInt64 = 0, daily: UInt64 = 1, hourly: UInt64 = 2, request: UInt64 = 3
        static let places: UInt64 = 5, setPlaces: UInt64 = 6, addPlace: UInt64 = 7, removePlaces: UInt64 = 8
        static let settings: UInt64 = 10
    }

    /// An entry in the band's list of places.
    struct Place: Equatable {
        let code: String
        /// As the band gave it, so it goes back unchanged.
        let raw: Data

        init(code: String, name: String) {
            var place = PBWriter()
            place.string(1, code)
            place.string(2, name)
            self.code = code
            raw = place.data
        }

        init?(raw: Data) {
            guard let code = PBMessage(raw)?.blobs[1].flatMap({ String(data: $0, encoding: .utf8) }), !code.isEmpty else { return nil }
            self.code = code
            self.raw = raw
        }
    }

    static func place(_ city: WeatherCity) -> Place { Place(code: code(city), name: city.name) }
    /// The band doesn't check the number, but it has to be the same for the same city.
    static func code(_ city: WeatherCity) -> String { "accu:\(city.id)" }

    // MARK: places

    static let askPlaces = command(Subtype.places)
    static func add(_ place: Place) -> Data { command(Subtype.addPlace) { $0.bytes(5, place.raw) } }
    static func remove(_ places: [Place]) -> Data { command(Subtype.removePlaces) { $0.message(4, list(places)) } }
    static func order(_ places: [Place]) -> Data { command(Subtype.setPlaces) { $0.message(4, list(places)) } }

    private static func list(_ places: [Place]) -> PBWriter {
        var list = PBWriter()
        for place in places { list.bytes(1, place.raw) }
        return list
    }

    /// The band's places in its order; none when the answer carries no list. nil when there is a
    /// list that can't be read: adding to it could put the same place in twice.
    static func places(_ message: PBMessage) -> [Place]? {
        guard message.fieldNumbers.contains(12) else { return [] }
        guard let payload = message.message(12) else { return nil }
        guard payload.fieldNumbers.contains(4) else { return payload.fieldNumbers.isEmpty ? [] : nil }
        guard let list = payload.blobs[4], let fields = PBFields(list)?.fields else { return nil }
        let places = fields.compactMap { $0.number == 1 && $0.wire == 2 ? Place(raw: $0.bytes) : nil }
        return places.count == fields.count ? places : nil
    }

    // MARK: weather

    /// Only the unit the band shows; what is sent is always °C.
    static func settings(fahrenheit: Bool) -> Data {
        command(Subtype.settings) { weather in
            var settings = PBWriter()
            settings.varint(1, fahrenheit ? 2 : 1)
            weather.message(6, settings)
        }
    }

    static func current(_ report: WeatherReport, _ city: WeatherCity, zone: TimeZone) -> Data {
        command(Subtype.current) { weather in
            var current = PBWriter()
            current.message(1, metadata(report, city, zone))
            current.varint(2, condition(report.now.code))
            current.message(3, value(celsius, whole(report.now.temperature)))
            current.message(4, value("%", whole(report.now.humidity)))
            current.message(5, wind(report.now.windSpeed, report.now.windDirection))
            current.message(6, value("", whole(report.now.uv)))
            current.message(7, airQuality(report.now.airQuality))
            current.message(8, PBWriter())  // no warnings
            weather.message(1, current)
        }
    }

    static func daily(_ report: WeatherReport, _ city: WeatherCity, zone: TimeZone) -> Data {
        forecast(Subtype.daily, report, city, zone, report.days(in: zone).map { day in
            var entry = PBWriter()
            let sky = Int64(condition(day.code))
            entry.message(1, airQuality(day.airQuality))
            entry.message(2, range(sky, sky))
            // The highest first, as Mi Fitness sends it.
            entry.message(3, range(whole(day.highest), whole(day.lowest)))
            entry.string(4, celsius)
            var sun = PBWriter()
            sun.string(1, day.sunrise.map { time($0, zone) } ?? "")
            sun.string(2, day.sunset.map { time($0, zone) } ?? "")
            entry.message(5, sun)
            return entry
        })
    }

    static func hourly(_ report: WeatherReport, _ city: WeatherCity, zone: TimeZone) -> Data {
        forecast(Subtype.hourly, report, city, zone, report.hours.prefix(23).map { hour in
            var entry = PBWriter()
            entry.message(1, airQuality(hour.airQuality))
            entry.message(2, range(0, Int64(condition(hour.code))))
            entry.message(3, range(0, whole(hour.temperature)))
            entry.string(4, celsius)
            entry.message(6, wind(hour.windSpeed, hour.windDirection))
            return entry
        })
    }

    private static func forecast(_ subtype: UInt64, _ report: WeatherReport, _ city: WeatherCity, _ zone: TimeZone, _ entries: [PBWriter]) -> Data {
        command(subtype) { weather in
            var list = PBWriter()
            for entry in entries { list.message(1, entry) }
            var forecast = PBWriter()
            forecast.message(1, metadata(report, city, zone))
            forecast.message(2, list)
            weather.message(2, forecast)
        }
    }

    // MARK: parts

    private static let celsius = "℃"

    /// The US index with its category's name; without one, the form known to work on a Band 9.
    private static func airQuality(_ index: Int?) -> PBWriter {
        guard let index else { return value("Unknown", 0) }
        return value(airQualityName(index), Int64(index))
    }

    /// The EPA's six categories. "Unhealthy for Sensitive Groups" is shortened for the band's screen.
    static func airQualityName(_ index: Int) -> String {
        switch index {
        case ...50: return "Good"
        case ...100: return "Moderate"
        case ...150: return "Unhealthy for some"
        case ...200: return "Unhealthy"
        case ...300: return "Very unhealthy"
        default: return "Hazardous"
        }
    }

    private static func command(_ subtype: UInt64, _ fill: ((inout PBWriter) -> Void)? = nil) -> Data {
        var command = PBWriter()
        command.varint(1, type)
        command.varint(2, subtype)
        if let fill {
            var weather = PBWriter()
            fill(&weather)
            command.message(12, weather)
        }
        return command.data
    }

    private static func metadata(_ report: WeatherReport, _ city: WeatherCity, _ zone: TimeZone) -> PBWriter {
        var metadata = PBWriter()
        metadata.string(1, time(report.fetchedAt, zone))
        metadata.string(2, "")
        metadata.string(3, city.name)
        metadata.string(4, code(city))
        metadata.bool(5, false)
        return metadata
    }

    private static func value(_ unit: String, _ number: Int64) -> PBWriter {
        var value = PBWriter()
        value.string(1, unit)
        value.sint(2, number)
        return value
    }

    private static func range(_ from: Int64, _ to: Int64) -> PBWriter {
        var range = PBWriter()
        range.sint(1, from)
        range.sint(2, to)
        return range
    }

    private static func wind(_ speed: Double, _ direction: Double) -> PBWriter {
        value("\(whole(direction) % 360)", beaufort(speed))
    }

    private static func whole(_ value: Double) -> Int64 { Int64(value.rounded()) }

    /// "2026-12-25T14:07:59+04:00"; UTC is "+00:00", never "Z".
    static func time(_ moment: Date, _ zone: TimeZone) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return format.string(from: moment)
    }

    /// From m/s.
    static func beaufort(_ speed: Double) -> Int64 {
        let starts = [0.3, 1.6, 3.4, 5.5, 8.0, 10.8, 13.9, 17.2, 20.8, 24.5, 28.5, 32.7]
        return Int64(starts.filter { speed >= $0 }.count)
    }

    /// The band's code. Never above 33: a watch is known to crash on those.
    static func condition(_ code: Int) -> UInt64 {
        switch OpenMeteo.sky(code) {
        case .clear?: return 0
        case .partlyCloudy?: return 1
        case .overcast?, nil: return 2  // a report has no code outside the table
        case .showers?: return 3
        case .thunderstorm?: return 4
        case .hail?: return 5
        case .lightRain?: return 7
        case .rain?: return 8
        case .heavyRain?: return 9
        case .snowShowers?: return 13
        case .lightSnow?: return 14
        case .snow?: return 15
        case .heavySnow?: return 16
        case .fog?: return 18
        case .freezingRain?: return 19
        }
    }
}

/// Puts one city's weather on the band: its place first, then the weather (docs/WEATHER.md section 3).
/// BandLink sends and waits; this says what comes next, and has the lines for the log, which never
/// name a place.
final class WeatherPush {
    enum Step: Equatable {
        /// Send these and wait this long for the answers: `receive` for each, then `timedOut`.
        case send([Data], wait: TimeInterval)
        case finish
    }

    enum Result: Equatable {
        case sent
        /// Everything went out after the band had answered about its places, then it said nothing.
        case unconfirmed
        /// The current conditions are there, the band refused the days.
        case withoutForecast
        case refused(UInt64)
        /// The band didn't take the city, so it wouldn't show its weather.
        case cityRefused
        case unreadable
        case silent
        /// The session ended first: a lost connection, or something else needed the band.
        case interrupted

        var arrived: Bool { [.sent, .unconfirmed, .withoutForecast].contains(self) }
    }

    static let answerLimit: TimeInterval = 5
    static let weatherLimit: TimeInterval = 4

    private enum Stage { case ready, asking, changing, askingAgain, ordering, sending, over }
    private var stage = Stage.ready
    private let place: MiWeather.Place
    private let old: Set<String>
    private let weather: [Data]
    private let onEnd: (Result) -> Void
    private var result = Result.interrupted
    private var closed = false
    /// Changes to the list that still have to go out.
    private var changes: [Data] = []
    /// Subtypes whose answer is awaited.
    private var awaited: [UInt64] = []
    private var answers: [UInt64: UInt64] = [:]
    private var notes: [String] = []

    /// `old`: codes of cities Freeband put on this band before. `onEnd` is called once, also when
    /// the session is cut off.
    init(_ report: WeatherReport, _ city: WeatherCity, fahrenheit: Bool, old: Set<String> = [], zone: TimeZone = .current,
         onEnd: @escaping (Result) -> Void) {
        place = MiWeather.place(city)
        self.old = old.subtracting([place.code])
        weather = [MiWeather.settings(fahrenheit: fahrenheit), MiWeather.current(report, city, zone: zone),
                   MiWeather.daily(report, city, zone: zone), MiWeather.hourly(report, city, zone: zone)]
        self.onEnd = onEnd
    }

    /// The lines for the log since the last call.
    func takeNotes() -> [String] {
        defer { notes = [] }
        return notes
    }

    func start() -> Step {
        stage = .asking
        return send([MiWeather.askPlaces], wait: Self.answerLimit)
    }

    /// A type 10 command from the band. nil when it isn't an awaited answer, or more are.
    func receive(_ message: PBMessage) -> Step? {
        let subtype = message.varints[2] ?? 0
        guard message.varints[1] == MiWeather.type, let index = awaited.firstIndex(of: subtype) else { return nil }
        awaited.remove(at: index)
        let status = message.varints[100] ?? 0
        switch stage {
        case .asking, .askingAgain:
            // Not supported: the band keeps no list, but still wants to know the place.
            if status == 1, stage == .asking {
                notes.append("the band keeps no list of places")
                changes = [MiWeather.add(place)]
                stage = .ordering
                return next()
            }
            guard status == 0 else { return finish(.refused(status)) }
            guard let places = MiWeather.places(message) else { return finish(.unreadable) }
            return prepare(places)
        case .changing, .ordering:
            if status != 0 { notes.append("the band answered \(status) to 10/\(subtype)") }
            return next()
        case .sending:
            answers[subtype] = status
            return awaited.isEmpty ? end() : nil
        case .ready, .over:
            return nil
        }
    }

    func timedOut() -> Step {
        awaited = []
        switch stage {
        case .asking, .askingAgain: return finish(.silent)
        case .changing, .ordering:
            notes.append("no answer to the change")
            return next()
        case .sending: return end()
        case .ready, .over: return .finish
        }
    }

    /// The session is over, with or without an end to the conversation.
    func close() {
        guard !closed else { return }
        closed = true
        stage = .over
        onEnd(result)
    }

    private func prepare(_ places: [MiWeather.Place]) -> Step {
        let position = places.firstIndex { $0.code == place.code }
        notes.append("\(places.count) place(s) on the band, " + (position.map { "the city is number \($0 + 1)" } ?? "the city is not one of them"))
        if stage == .asking {
            // The same place twice crashes the weather app of a Band 8: start over with it.
            let doubled = places.filter { $0.code == place.code }.count > 1
            let leaving = places.filter { old.contains($0.code) || doubled && $0.code == place.code }
            if !leaving.isEmpty { changes.append(MiWeather.remove(leaving)) }
            if position == nil || doubled { changes.append(MiWeather.add(place)) }
            if !changes.isEmpty {
                stage = .changing
                return next()
            }
        }
        guard let position else { return finish(.cityRefused) }
        if position > 0 {
            changes = [MiWeather.order([places[position]] + places.filter { $0.code != place.code })]
        }
        stage = .ordering
        return next()
    }

    /// The next change to the list; after the last one, the list again or the weather.
    private func next() -> Step {
        if !changes.isEmpty { return send([changes.removeFirst()], wait: Self.answerLimit) }
        if stage == .changing {
            stage = .askingAgain
            return send([MiWeather.askPlaces], wait: Self.answerLimit)
        }
        stage = .sending
        return send(weather, wait: Self.weatherLimit)
    }

    private func end() -> Step {
        let current = answers[MiWeather.Subtype.current], daily = answers[MiWeather.Subtype.daily]
        notes.append("answers: " + [MiWeather.Subtype.settings, MiWeather.Subtype.current, MiWeather.Subtype.daily, MiWeather.Subtype.hourly]
            .map { "10/\($0) \(answers[$0].map(String.init) ?? "none")" }.joined(separator: ", "))
        if let current, current != 0 { return finish(.refused(current)) }
        if let daily, daily != 0 { return finish(.withoutForecast) }
        return finish(answers.isEmpty ? .unconfirmed : .sent)
    }

    private func send(_ commands: [Data], wait: TimeInterval) -> Step {
        awaited = commands.map { PBMessage($0)?.varints[2] ?? 0 }
        return .send(commands, wait: wait)
    }

    private func finish(_ result: Result) -> Step {
        self.result = result
        stage = .over
        return .finish
    }
}

/// What the log may say about a command.
enum BandLogText {
    /// The command whole. Weather (type 10) carries places and 8/0 the user's body details and goals
    /// (docs/BODY-GOALS.md), so of those only the size and status.
    static func text(_ body: Data) -> String {
        let command = PBMessage(body)
        let name = command.map { "\($0.varints[1] ?? 0)/\($0.varints[2] ?? 0)" } ?? "not a command"
        let isBody = command?.varints[1] == MiGoals.type && (command?.varints[2] ?? 0) == 0
            || body.starts(with: [0x08, 0x08, 0x10, 0x00])
        if command?.varints[1] == MiWeather.type || body.starts(with: [0x08, 0x0A]) || isBody {
            return "\(name), \(body.count) bytes" + (command?.varints[100].map { ", status \($0)" } ?? "")
        }
        return "\(name) " + body.map { String(format: "%02x", $0) }.joined()
    }
}
