import Combine
import SwiftUI
import UIKit

// Weather on the band: the settings, the network and the moments it is sent (docs/WEATHER.md).

extension Band {
    /// Only the model it is meant to be tested on; the messages are the same on the other bands.
    var supportsWeather: Bool { Self.family(name: name, model: model) == .band9 }
}

/// The Weather page's settings and what became of the last tries.
@MainActor
final class WeatherCenter: ObservableObject {
    struct Settings: Codable, Equatable {
        var isOn = false
        var city: WeatherCity?
        var fahrenheit = Locale.current.measurementSystem == .us
    }

    /// The last weather a band got.
    struct Delivery: Codable, Equatable {
        var at: Date
        var cityID: Int
        var fahrenheit: Bool
        var report: WeatherReport
        /// The band answered.
        var isConfirmed = true
        /// The band took the days as well.
        var hasForecast = true
    }

    enum Trouble: Equatable {
        case offline, service, unreadable, outOfReach
        case band(WeatherPush.Result)

        init(_ error: Error) {
            switch error as? OpenMeteo.Failure {
            case .offline?: self = .offline
            case .refused?: self = .service
            case .unreadable?, nil: self = .unreadable
            }
        }
    }

    @Published fileprivate(set) var settings = Settings() { didSet { save(settings, "weather.settings") } }
    /// The latest forecast, for the city it was asked for.
    @Published fileprivate(set) var report: WeatherReport? { didSet { save(report, "weather.report") } }
    @Published fileprivate(set) var deliveries: [UUID: Delivery] = [:] { didSet { save(deliveries, "weather.deliveries") } }
    @Published fileprivate(set) var isWorking = false
    /// Why the last try didn't work; nil when it did.
    @Published fileprivate(set) var trouble: Trouble?

    /// Codes of the cities Freeband put on each band and hasn't seen gone.
    fileprivate var onBand: [UUID: Set<String>] = [:] { didSet { save(onBand, "weather.onBand") } }
    fileprivate var lastAttempt: Date?
    fileprivate var work: Task<Void, Never>?
    /// The settings changed while something was on its way.
    fileprivate var again = false
    fileprivate var watchers: Set<AnyCancellable> = []
    private var background = UIBackgroundTaskIdentifier.invalid
    /// Made-up weather: nothing is stored, asked or sent.
    let isDemo: Bool

    init(isDemo: Bool) {
        self.isDemo = isDemo
        if isDemo {
            settings = Settings(isOn: true, city: Self.demoCities[0], fahrenheit: false)
            report = Self.demoReport()
            return
        }
        settings = Self.load("weather.settings") ?? settings
        report = Self.load("weather.report")
        deliveries = Self.load("weather.deliveries") ?? [:]
        onBand = Self.load("weather.onBand") ?? [:]
    }

    /// What the page shows as sent: only what this band got, for the city and unit picked now.
    func delivery(_ band: UUID) -> Delivery? {
        if isDemo, deliveries.isEmpty, let city = settings.city, let report {
            return Delivery(at: report.fetchedAt, cityID: city.id, fahrenheit: settings.fahrenheit, report: report)
        }
        guard let sent = deliveries[band], sent.cityID == settings.city?.id, sent.fahrenheit == settings.fahrenheit else { return nil }
        return sent
    }

    private func save(_ value: some Encodable, _ key: String) {
        guard !isDemo, let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// The app is awake for something else; this keeps it so until the weather is through.
    fileprivate func beginBackground(_ expired: @escaping @MainActor () -> Void) {
        endBackground()
        background = UIApplication.shared.beginBackgroundTask(withName: "Weather") { [weak self] in
            expired()
            self?.endBackground()
        }
    }

    fileprivate func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    // MARK: network

    /// Nothing is kept between requests: no cookies, no cache. iOS would add the phone's languages
    /// and versions to every request; these say nothing about the user.
    private static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.timeoutIntervalForRequest = 10
        options.timeoutIntervalForResource = 15
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.httpAdditionalHeaders = ["Accept-Language": "en", "User-Agent": "Freeband"]
        return URLSession(configuration: options)
    }()

    private static func get(_ url: URL) async throws -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(from: url) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw OpenMeteo.Failure.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OpenMeteo.Failure.refused(status) }
        return data
    }

    func cities(_ text: String) async throws -> [WeatherCity] {
        guard !isDemo else { return Self.demoCities.filter { $0.name.localizedCaseInsensitiveContains(text) } }
        guard let url = OpenMeteo.searchURL(text) else { return [] }
        return try OpenMeteo.cities(try await Self.get(url))
    }

    /// The forecast, and the air quality with it where that can be had: weather goes without it.
    fileprivate func fetch(_ city: WeatherCity) async throws -> WeatherReport {
        async let air = try? OpenMeteo.airQuality(try await Self.get(OpenMeteo.airQualityURL(city)))
        let report = try OpenMeteo.report(try await Self.get(OpenMeteo.forecastURL(city)), fetchedAt: Date())
        guard let air = await air else { return report }
        return report.adding(air)
    }

    // MARK: demo

    static let demoCities = [
        WeatherCity(id: 2_950_159, name: "Berlin", region: "Germany", latitude: 52.52, longitude: 13.41),
        WeatherCity(id: 745_044, name: "Istanbul", region: "Türkiye", latitude: 41.01, longitude: 28.95),
        WeatherCity(id: 3_413_829, name: "Reykjavik", region: "Capital Region, Iceland", latitude: 64.14, longitude: -21.9),
    ]

    private static func demoReport() -> WeatherReport {
        let now = Date()
        return WeatherReport(fetchedAt: now, now: .init(temperature: -2.4, code: 2, humidity: 81, windSpeed: 3.1, windDirection: 240, uv: 0.4,
                                                         airQuality: 42),
                             hours: [], days: [.init(date: WeatherReport.date(of: now, in: .current), highest: 1.2, lowest: -4.6, code: 71,
                                                     sunrise: nil, sunset: nil)])
    }

    fileprivate func demoDelivery(_ band: UUID) {
        guard let city = settings.city else { return }
        let new = Self.demoReport()
        report = new
        deliveries[band] = Delivery(at: Date(), cityID: city.id, fahrenheit: settings.fahrenheit, report: new)
    }
}

extension AppModel {
    // MARK: the page

    func setWeather(on: Bool) {
        guard weather.settings.city != nil || !on else { return }
        changeWeather { $0.isOn = on }
    }

    func setWeather(fahrenheit: Bool) { changeWeather { $0.fahrenheit = fahrenheit } }

    /// Picking a city is what turns weather on.
    func setWeather(city: WeatherCity) {
        changeWeather {
            $0.city = city
            $0.isOn = true
        }
    }

    private func changeWeather(_ change: (inout WeatherCenter.Settings) -> Void) {
        var settings = weather.settings
        change(&settings)
        guard settings != weather.settings else { return }
        if settings.city != weather.settings.city { weather.report = nil }
        weather.settings = settings
        weather.trouble = nil
        if settings.isOn {
            sendWeather("settings changed")
        } else {
            weather.again = false
            weather.work?.cancel()
            link.stopWeather()
        }
    }

    // MARK: when

    /// Once, at launch. None of these wakes the phone for weather: they come with something else.
    func watchWeather() {
        link.onWeatherRequest = { [weak self] _ in
            guard let self, self.weather.work == nil else { return }
            let sent = self.selectedBand().flatMap { self.weather.delivery($0.id)?.at }
            if WeatherSchedule.answersRequest(lastSent: sent, now: Date()) { self.sendWeather("the band asks") }
        }
        link.$holdState.removeDuplicates().filter { $0 == .connected }
            .sink { [weak self] _ in Task { self?.sendWeatherIfDue("connected") } }
            .store(in: &weather.watchers)
        link.$deviceState.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { self?.sendWeatherIfDue("band state changed") } }
            .store(in: &weather.watchers)
    }

    /// After a sync, and when the band is there anyway: only when the last weather is old.
    /// `retrying`: also shortly after a try that failed; a finished sync says the band is there.
    func sendWeatherIfDue(_ reason: String, retrying: Bool = false) {
        guard weather.settings.isOn, !weather.isDemo, weather.work == nil, let band = selectedBand(), band.supportsWeather,
              WeatherSchedule.isDue(lastSent: weather.delivery(band.id)?.at, lastAttempt: retrying ? nil : weather.lastAttempt,
                                    now: Date(), zone: .current)
        else { return }
        // The night's summary for the band goes 1.5 s after a sync (writeBackSleep); it comes first.
        sendWeather(reason, after: 3)
    }

    /// Fetches a forecast unless there is a fresh one, waits for a moment without a session, and
    /// sends it. A sync that starts meanwhile goes first; its outcome never depends on this.
    func sendWeather(_ reason: String, after delay: TimeInterval = 0) {
        guard weather.settings.isOn, let band = selectedBand() else { return }
        if weather.isDemo { return weather.demoDelivery(band.id) }
        guard band.supportsWeather else { return }
        guard weather.work == nil else {
            weather.again = true
            return
        }
        weather.isWorking = true
        weather.lastAttempt = Date()
        link.note("weather: \(reason)")
        weather.beginBackground { [weak self] in
            self?.weather.work?.cancel()
            self?.link.stopWeather()
        }
        let id = band.id
        weather.work = Task {
            let trouble = await deliverWeather(to: id, after: delay)
            weather.work = nil
            weather.isWorking = false
            if !Task.isCancelled { weather.trouble = trouble }
            weather.endBackground()
            if weather.again {
                weather.again = false
                sendWeather("settings changed")
            }
        }
    }

    private func deliverWeather(to id: UUID, after delay: TimeInterval) async -> WeatherCenter.Trouble? {
        let settings = weather.settings
        guard let city = settings.city else { return nil }
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }

        var report = weather.report.flatMap { usable($0, WeatherSchedule.fresh) }
        if report == nil {
            do {
                let new = try await weather.fetch(city)
                guard weather.settings.city == city else { return nil }
                link.note("weather: forecast received")
                if new.now.airQuality == nil { link.note("weather: no air quality") }
                weather.report = new
                report = new
            } catch {
                guard !Task.isCancelled else { return nil }
                // Never the error's own text: it has the address with the coordinates.
                let failure = error as? OpenMeteo.Failure ?? .unreadable
                link.note("weather: no forecast (\(failure))")
                report = weather.report.flatMap { usable($0, WeatherSchedule.usable) }
                if report == nil { return WeatherCenter.Trouble(failure) }
            }
        }
        guard let report else { return nil }

        // A sync can take two minutes; a held session that lost the band may never open again.
        var waited = 0, interruptions = 0
        while !Task.isCancelled, weather.settings == settings {
            guard let band = band(id), let target = target(for: band) else { return .outOfReach }
            if !link.phase.isBusy, let result = await push(report, city, settings, to: target) {
                // Another session took the band, or the held one is opening again: after that.
                if result == .interrupted, interruptions < 2, link.phase.isBusy || link.holdState == .connecting {
                    interruptions += 1
                    continue
                }
                return result.arrived ? nil : result == .interrupted ? .outOfReach : .band(result)
            }
            waited += link.phase.isBusy ? 1 : 5
            guard waited < 150 else { return .outOfReach }
            try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }

    private func usable(_ report: WeatherReport, _ age: TimeInterval) -> WeatherReport? {
        WeatherSchedule.isGood(report.fetchedAt, for: age, now: Date(), zone: .current) ? report : nil
    }

    /// nil when the band can't be had at the moment.
    private func push(_ report: WeatherReport, _ city: WeatherCity, _ settings: WeatherCenter.Settings, to target: BandTarget) async -> WeatherPush.Result? {
        let code = MiWeather.code(city)
        let old = weather.onBand[target.id] ?? []
        let result: WeatherPush.Result? = await withCheckedContinuation { done in
            let push = WeatherPush(report, city, fahrenheit: settings.fahrenheit, old: old) { done.resume(returning: $0) }
            if !link.sendWeather(push, to: target) { done.resume(returning: nil) }
        }
        guard let result else { return nil }
        link.note("weather: \(result)")
        if result.arrived {
            weather.onBand[target.id] = [code]
            weather.deliveries[target.id] = .init(at: Date(), cityID: city.id, fahrenheit: settings.fahrenheit, report: report,
                                                    isConfirmed: result != .unconfirmed, hasForecast: result != .withoutForecast)
        } else {
            // It may have been added before the end.
            weather.onBand[target.id] = old.union([code])
        }
        return result
    }
}
