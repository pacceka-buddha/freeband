import Foundation

/// A place the user picked, with what the band and Open-Meteo need to know about it.
struct WeatherCity: Codable, Equatable, Identifiable {
    /// Its number at GeoNames.
    let id: Int
    let name: String
    /// "Ankara, Türkiye": where it is, to tell cities with the same name apart.
    let region: String
    /// Rounded to two decimals, about a kilometre: all that leaves the phone about the place.
    let latitude: Double
    let longitude: Double

    init(id: Int, name: String, region: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.region = region
        self.latitude = Self.rounded(latitude)
        self.longitude = Self.rounded(longitude)
    }

    private static func rounded(_ degrees: Double) -> Double { (degrees * 100).rounded() / 100 }
}

/// Current conditions and the forecast for one city. Temperatures in °C, wind in m/s, `code` as
/// Open-Meteo gives it.
struct WeatherReport: Codable, Equatable {
    struct Now: Codable, Equatable {
        let temperature: Double
        let code: Int
        let humidity: Double
        let windSpeed: Double
        let windDirection: Double
        let uv: Double
    }

    struct Hour: Codable, Equatable {
        let start: Date
        let temperature: Double
        let code: Int
        let windSpeed: Double
        let windDirection: Double
    }

    struct Day: Codable, Equatable {
        /// The date in the city, as days since 1970-01-01.
        let date: Int
        let highest: Double
        let lowest: Double
        let code: Int
        /// nil where the sun doesn't rise or set that day.
        let sunrise: Date?
        let sunset: Date?
    }

    let fetchedAt: Date
    let now: Now
    let hours: [Hour]
    let days: [Day]

    /// The date on a clock in `zone`, as days since 1970-01-01.
    static func date(of moment: Date, in zone: TimeZone) -> Int {
        Int(((moment.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: moment))) / 86_400).rounded(.down))
    }

    /// Seven days from the date on the phone's clock, which is the band's.
    func days(in zone: TimeZone) -> [Day] {
        let today = Self.date(of: fetchedAt, in: zone)
        return Array(days.filter { $0.date >= today }.prefix(7))
    }
}

/// When the band gets new weather (docs/WEATHER.md section 5).
enum WeatherSchedule {
    /// A sync in the background comes once an hour at most, so this has to be a little less.
    static let maxAge: TimeInterval = 50 * 60
    /// Between two tries nobody asked for.
    static let retry: TimeInterval = 15 * 60
    /// The band asks again within this time: it just got its answer.
    static let requestGap: TimeInterval = 60
    /// A forecast this fresh is sent again instead of a new one.
    static let fresh: TimeInterval = 30 * 60
    /// The oldest one worth sending when no new one can be had.
    static let usable: TimeInterval = 3 * 60 * 60

    static func isDue(lastSent: Date?, lastAttempt: Date?, now: Date, zone: TimeZone) -> Bool {
        if let lastAttempt, abs(now.timeIntervalSince(lastAttempt)) < retry { return false }
        guard let lastSent else { return true }
        return !isGood(lastSent, for: maxAge, now: now, zone: zone)
    }

    static func answersRequest(lastSent: Date?, now: Date) -> Bool {
        guard let lastSent else { return true }
        return abs(now.timeIntervalSince(lastSent)) >= requestGap
    }

    /// Whether something from `moment` still holds: not older than `age`, from today, and not from
    /// the future (the clock was set back).
    static func isGood(_ moment: Date, for age: TimeInterval, now: Date, zone: TimeZone) -> Bool {
        let elapsed = now.timeIntervalSince(moment)
        return elapsed >= 0 && elapsed < age
            && WeatherReport.date(of: moment, in: zone) == WeatherReport.date(of: now, in: zone)
    }
}
