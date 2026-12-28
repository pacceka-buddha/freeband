import Foundation

/// Open-Meteo's forecast and city search: what is asked and what the answers mean. No network
/// here (AppModel+Weather.swift). Terms, credit and what leaves the phone: docs/WEATHER.md section 4.
enum OpenMeteo {
    enum Failure: Error, Equatable {
        case offline
        /// The service refused or had an error of its own.
        case refused(Int)
        case unreadable
    }

    // MARK: questions

    static func forecastURL(_ city: WeatherCity) -> URL {
        url("https://api.open-meteo.com/v1/forecast", [
            ("latitude", degrees(city.latitude)), ("longitude", degrees(city.longitude)),
            ("current", "temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m,uv_index"),
            ("hourly", "temperature_2m,weather_code,wind_speed_10m,wind_direction_10m"),
            ("daily", "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            // Yesterday too: the city's date can be a day ahead of the phone's.
            ("past_days", "1"), ("forecast_days", "8"), ("forecast_hours", "24"),
            ("timezone", "auto"), ("timeformat", "unixtime"), ("wind_speed_unit", "ms"),
        ])
    }

    /// Another service of Open-Meteo, with the same rounded coordinates. Seven days is its most,
    /// and yesterday is asked for as in the forecast.
    static func airQualityURL(_ city: WeatherCity) -> URL {
        url("https://air-quality-api.open-meteo.com/v1/air-quality", [
            ("latitude", degrees(city.latitude)), ("longitude", degrees(city.longitude)),
            ("current", "us_aqi"), ("hourly", "us_aqi"), ("past_days", "1"), ("forecast_days", "7"),
            ("timezone", "auto"), ("timeformat", "unixtime"),
        ])
    }

    /// nil when the text is too short to search for. The names come back in English: asking for the
    /// app's language would tell something about the user.
    static func searchURL(_ text: String) -> URL? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return nil }
        return url("https://geocoding-api.open-meteo.com/v1/search",
                   [("name", name), ("count", "10"), ("language", "en"), ("format", "json")])
    }

    private static func url(_ address: String, _ items: [(String, String)]) -> URL {
        var parts = URLComponents(string: address)!
        parts.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves "+" as it is, and servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    private static func degrees(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // MARK: answers

    private struct Forecast: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let relative_humidity_2m: Double
            let weather_code: Int
            let wind_speed_10m: Double
            let wind_direction_10m: Double
            let uv_index: Double?
        }
        struct Hourly: Decodable {
            let time: [Double]
            let temperature_2m: [Double?]
            let weather_code: [Int?]
            let wind_speed_10m: [Double?]
            let wind_direction_10m: [Double?]
        }
        struct Daily: Decodable {
            let time: [Double]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let sunrise: [Double?]
            let sunset: [Double?]
        }
        let utc_offset_seconds: Double
        let current: Current
        let hourly: Hourly
        let daily: Daily
    }

    /// Hours and days end where the first value is missing. An answer without current conditions,
    /// without a day, or with something impossible in it is no answer.
    static func report(_ data: Data, fetchedAt: Date) throws -> WeatherReport {
        guard let answer = try? JSONDecoder().decode(Forecast.self, from: data) else { throw Failure.unreadable }
        let c = answer.current, h = answer.hourly, d = answer.daily
        guard Set([h.time.count, h.temperature_2m.count, h.weather_code.count, h.wind_speed_10m.count, h.wind_direction_10m.count]).count == 1,
              Set([d.time.count, d.weather_code.count, d.temperature_2m_max.count, d.temperature_2m_min.count, d.sunrise.count, d.sunset.count]).count == 1
        else { throw Failure.unreadable }

        let now = WeatherReport.Now(temperature: c.temperature_2m, code: c.weather_code, humidity: c.relative_humidity_2m,
                                    windSpeed: c.wind_speed_10m, windDirection: c.wind_direction_10m, uv: c.uv_index ?? 0)
        var hours: [WeatherReport.Hour] = []
        for i in h.time.indices {
            guard let temperature = h.temperature_2m[i], let code = h.weather_code[i],
                  let speed = h.wind_speed_10m[i], let direction = h.wind_direction_10m[i] else { break }
            hours.append(.init(start: Date(timeIntervalSince1970: h.time[i]), temperature: temperature, code: code,
                               windSpeed: speed, windDirection: direction))
        }
        var days: [WeatherReport.Day] = []
        for i in d.time.indices {
            guard let highest = d.temperature_2m_max[i], let lowest = d.temperature_2m_min[i], let code = d.weather_code[i] else { break }
            // Where the sun stays down both are the start of the day.
            var sun: (Date, Date)?
            if let rise = d.sunrise[i], let set = d.sunset[i], rise < set {
                sun = (Date(timeIntervalSince1970: rise), Date(timeIntervalSince1970: set))
            }
            days.append(.init(date: Int(((d.time[i] + answer.utc_offset_seconds) / 86_400).rounded(.down)),
                              highest: highest, lowest: lowest, code: code, sunrise: sun?.0, sunset: sun?.1))
        }
        let temperatures = [now.temperature] + hours.map(\.temperature) + days.flatMap { [$0.highest, $0.lowest] }
        let winds = [now.windSpeed] + hours.map(\.windSpeed)
        let directions = [now.windDirection] + hours.map(\.windDirection)
        let codes = [now.code] + hours.map(\.code) + days.map(\.code)
        guard !days.isEmpty, temperatures.allSatisfy({ (-95...65).contains($0) }), winds.allSatisfy({ (0...150).contains($0) }),
              directions.allSatisfy({ (0...360).contains($0) }), (0...100).contains(now.humidity), (0...30).contains(now.uv),
              codes.allSatisfy({ sky($0) != nil }) else { throw Failure.unreadable }
        return WeatherReport(fetchedAt: fetchedAt, now: now, hours: hours, days: days)
    }

    private struct Air: Decodable {
        struct Current: Decodable { let us_aqi: Double? }
        struct Hourly: Decodable {
            let time: [Double]
            let us_aqi: [Double?]
        }
        let utc_offset_seconds: Double
        let current: Current
        let hourly: Hourly
    }

    /// A day counts when at least this many of its hours have a value: the forecast ends in the
    /// middle of a day, and a night alone says little about one.
    static let airQualityHours = 12

    static func airQuality(_ data: Data) throws -> AirQuality {
        guard let answer = try? JSONDecoder().decode(Air.self, from: data),
              answer.hourly.time.count == answer.hourly.us_aqi.count else { throw Failure.unreadable }
        func index(_ value: Double?) -> Int? { value.flatMap { (0...999).contains($0) ? Int($0.rounded()) : nil } }
        var hours: [Int: Int] = [:]
        var days: [Int: [Int]] = [:]
        for (time, value) in zip(answer.hourly.time, answer.hourly.us_aqi) {
            guard let value = index(value), abs(time) < 1e11 else { continue }
            hours[Int(time)] = value
            days[Int(((time + answer.utc_offset_seconds) / 86_400).rounded(.down)), default: []].append(value)
        }
        return AirQuality(now: index(answer.current.us_aqi), hours: hours,
                          days: days.compactMapValues { $0.count >= airQualityHours ? $0.max() : nil })
    }

    private struct Search: Decodable {
        struct Place: Decodable {
            let id: Int
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let admin1: String?
        }
        let results: [Place]?
        let error: Bool?
    }

    /// The cities found, best match first; without a match the answer has no list at all.
    static func cities(_ data: Data) throws -> [WeatherCity] {
        guard let answer = try? JSONDecoder().decode(Search.self, from: data), answer.error != true else { throw Failure.unreadable }
        var seen = Set<Int>()
        return (answer.results ?? []).filter { !$0.name.isEmpty && seen.insert($0.id).inserted }.map { place in
            let region = [place.admin1, place.country].compactMap { $0 }.filter { !$0.isEmpty && $0 != place.name }
            return WeatherCity(id: place.id, name: place.name, region: region.joined(separator: ", "),
                               latitude: place.latitude, longitude: place.longitude)
        }
    }

    // MARK: weather codes

    /// The kinds of weather in Open-Meteo's table of codes.
    enum Sky: Equatable {
        case clear, partlyCloudy, overcast, fog, lightRain, rain, heavyRain, freezingRain, showers
        case lightSnow, snow, heavySnow, snowShowers, thunderstorm, hail
    }

    /// nil for a code that isn't in the table.
    static func sky(_ code: Int) -> Sky? {
        switch code {
        case 0, 1: return .clear
        case 2: return .partlyCloudy
        case 3: return .overcast
        case 45, 48: return .fog
        case 51, 53, 55, 61: return .lightRain
        case 63: return .rain
        case 65, 82: return .heavyRain
        case 56, 57, 66, 67: return .freezingRain
        case 80, 81: return .showers
        case 71, 77: return .lightSnow
        case 73: return .snow
        case 75, 86: return .heavySnow
        case 85: return .snowShowers
        case 95, 97: return .thunderstorm
        case 96, 99: return .hail
        default: return nil
        }
    }
}
