import SwiftData
import SwiftUI

/// "Weather" on the Band tab: the city, or "Off".
struct WeatherRow: View {
    let bandID: UUID
    @ObservedObject var weather: WeatherCenter

    var body: some View {
        NavigationLink(value: Route.weather(bandID)) {
            ListRow(title: String(localized: "Weather"),
                    value: weather.settings.isOn ? weather.settings.city?.name : String(localized: "Off"), systemImage: "cloud.sun")
        }
        .buttonStyle(.fbRow)
    }
}

/// The city whose weather goes to the band, the unit, and what the band got last (docs/WEATHER.md).
struct WeatherView: View {
    let bandID: UUID

    @EnvironmentObject private var model: AppModel

    var body: some View { WeatherPage(bandID: bandID, weather: model.weather) }
}

private struct WeatherPage: View {
    let bandID: UUID
    @ObservedObject var weather: WeatherCenter

    @EnvironmentObject private var model: AppModel
    @State private var isSearching = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FBSpace.m) {
                ListCard {
                    ListRow(title: String(localized: "Weather on the band"), accessory: .toggle(isOn))
                    Button { isSearching = true } label: {
                        if let city = weather.settings.city {
                            ListRow(title: city.name, subtitle: city.region.isEmpty ? nil : city.region, value: String(localized: "Change"), showsDivider: false)
                        } else {
                            ListRow(title: String(localized: "City"), value: String(localized: "Choose"), showsDivider: false)
                        }
                    }
                    .buttonStyle(.fbRow)
                }
                Footnote(String(localized: "Open-Meteo gets the city's rounded coordinates and the text you search for, nothing about you or the band."))

                if weather.settings.isOn, weather.settings.city != nil {
                    SectionHeader(title: String(localized: "On the band"))
                    lastSent
                    SectionHeader(title: String(localized: "Temperature"))
                    SegmentedPicker(String(localized: "Temperature"), selection: unit, options: [false, true]) { $0 ? "°F" : "°C" }
                    Footnote(String(localized: "New weather goes to the band after a sync, about once an hour at most. With the app closed, iOS decides when that is; Stay connected makes it more regular."))
                    WeatherCredit(text: "Weather data by [Open-Meteo.com](https://open-meteo.com/), licence [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Freeband rounds the values and uses the band's own weather types.")
                    WeatherCredit(text: "Air quality: US index from [CAMS ENSEMBLE data](https://atmosphere.copernicus.eu/) through [Open-Meteo.com](https://open-meteo.com/).")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FBSpace.gutter)
            .padding(.bottom, FBSpace.xl)
        }
        .fbScreen()
        .navigationTitle(String(localized: "Weather"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isSearching) {
            CitySearch(weather: weather) { model.setWeather(city: $0) }
        }
    }

    /// Without a city there is nothing to turn on yet: ask for one.
    private var isOn: Binding<Bool> {
        Binding {
            weather.settings.isOn && weather.settings.city != nil
        } set: { on in
            if on, weather.settings.city == nil { isSearching = true } else { model.setWeather(on: on) }
        }
    }

    private var unit: Binding<Bool> {
        Binding { weather.settings.fahrenheit } set: { model.setWeather(fahrenheit: $0) }
    }

    private var lastSent: some View {
        Card {
            VStack(alignment: .leading, spacing: FBSpace.xs) {
                if let sent = weather.delivery(bandID) {
                    summary(sent)
                } else if !weather.isWorking {
                    Text("Nothing sent yet").textStyle(.body).foregroundStyle(.textPrimary)
                }
                if weather.isWorking {
                    HStack(spacing: FBSpace.xs) {
                        ProgressView()
                        Text("Sending the weather…").textStyle(.subhead).foregroundStyle(.textSecondary)
                    }
                } else {
                    if let trouble = weather.trouble {
                        Text(trouble.text).textStyle(.subhead).foregroundStyle(.textPrimary)
                    }
                    Button(String(localized: "Send now")) { model.sendWeather("send now") }
                        .buttonStyle(.fbTertiary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func summary(_ sent: WeatherCenter.Delivery) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(degrees(sent.report.now.temperature, sent.fahrenheit)).textStyle(.figureL).foregroundStyle(.textPrimary)
            if let sky = OpenMeteo.sky(sent.report.now.code) {
                Text(sky.title).textStyle(.body).foregroundStyle(.textPrimary)
            }
            if let today = sent.report.days(in: .current).first {
                Text("Highest \(degrees(today.highest, sent.fahrenheit)), lowest \(degrees(today.lowest, sent.fahrenheit))")
                    .textStyle(.subhead).foregroundStyle(.textSecondary)
            }
            if let index = sent.report.now.airQuality {
                Text("Air quality index \(index)").textStyle(.subhead).foregroundStyle(.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        Text("Sent \(moment(sent.at))").textStyle(.subhead).foregroundStyle(.textSecondary)
        if !sent.isConfirmed {
            Text("The band didn't confirm it.").textStyle(.subhead).foregroundStyle(.textSecondary)
        } else if !sent.hasForecast {
            Text("The band took the current weather but not the coming days.").textStyle(.subhead).foregroundStyle(.textSecondary)
        }
    }

    /// The band gets whole °C and converts them itself, so this starts from the same number.
    private func degrees(_ celsius: Double, _ fahrenheit: Bool) -> String {
        let whole = celsius.rounded()
        return Int((fahrenheit ? whole * 1.8 + 32 : whole).rounded()).formatted(.number) + (fahrenheit ? "°F" : "°C")
    }

    private func moment(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? FBFormat.time(date) : "\(FBFormat.shortDay(date)), \(FBFormat.time(date))"
    }
}

/// Credit with links, which both services ask for next to their data.
private struct WeatherCredit: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .textStyle(.subhead)
            .foregroundStyle(.textSecondary)
            .tint(.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Finds a city by name; picking one closes the sheet.
private struct CitySearch: View {
    let weather: WeatherCenter
    let pick: (WeatherCity) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// nil until the first answer.
    @State private var cities: [WeatherCity]?
    @State private var trouble: WeatherCenter.Trouble?
    @State private var attempt = 0
    @FocusState private var isTyping: Bool

    private struct Question: Equatable {
        let text: String
        let attempt: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: String(localized: "Choose a city"))
            ScrollView {
                VStack(alignment: .leading, spacing: FBSpace.m) {
                    TextField(String(localized: "City name"), text: $text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.words)
                        .submitLabel(.search)
                        .focused($isTyping)
                        .onSubmit { attempt += 1 }
                        .textStyle(.body)
                        .foregroundStyle(.textPrimary)
                        .padding(FBSpace.s)
                        .fbCardBackground()
                    if let trouble {
                        Footnote(trouble.text)
                        Button(String(localized: "Try again")) { attempt += 1 }.buttonStyle(.fbTertiary)
                    } else if let cities, cities.isEmpty {
                        Footnote(String(localized: "No city found. Check the spelling, or try a larger city nearby."))
                    } else if let cities {
                        ListCard {
                            ForEach(cities) { city in
                                Button {
                                    pick(city)
                                    dismiss()
                                } label: {
                                    ListRow(title: city.name, subtitle: city.region.isEmpty ? nil : city.region, accessory: .none,
                                            showsDivider: city.id != cities.last?.id)
                                }
                                .buttonStyle(.fbRow)
                            }
                        }
                    }
                    WeatherCredit(text: "City search by [Open-Meteo.com](https://open-meteo.com/) with names from [GeoNames](https://www.geonames.org/).")
                }
                .padding(.horizontal, FBSpace.gutter)
                .padding(.top, FBSpace.xs)
                .padding(.bottom, FBSpace.xl)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .fbSheet(.form)
        .onAppear { isTyping = true }
        .task(id: Question(text: text, attempt: attempt)) { await search() }
    }

    /// Waits for a pause in the typing, so not every letter is asked for.
    private func search() async {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else {
            cities = nil
            trouble = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        do {
            let found = try await weather.cities(text)
            guard !Task.isCancelled else { return }
            cities = found
            trouble = nil
        } catch {
            guard !Task.isCancelled else { return }
            trouble = WeatherCenter.Trouble(error)
        }
    }
}

extension WeatherCenter.Trouble {
    var text: String {
        switch self {
        case .offline: String(localized: "Open-Meteo can't be reached. Check the internet connection.")
        case .service: String(localized: "Open-Meteo has a problem at the moment. Try again later.")
        case .unreadable: String(localized: "Open-Meteo's answer couldn't be read.")
        case .outOfReach: String(localized: "The band couldn't be reached. It gets the weather after the next sync.")
        case .band(.cityRefused): String(localized: "The band didn't take the city.")
        case .band(.silent): String(localized: "The band didn't answer.")
        case .band: String(localized: "The band didn't take the weather.")
        }
    }
}

private extension OpenMeteo.Sky {
    var title: String {
        switch self {
        case .clear: String(localized: "Clear")
        case .partlyCloudy: String(localized: "Partly cloudy")
        case .overcast: String(localized: "Overcast")
        case .fog: String(localized: "Fog")
        case .lightRain: String(localized: "Light rain")
        case .rain: String(localized: "Rain")
        case .heavyRain: String(localized: "Heavy rain")
        case .freezingRain: String(localized: "Freezing rain")
        case .showers: String(localized: "Showers")
        case .lightSnow: String(localized: "Light snow")
        case .snow: String(localized: "Snow")
        case .heavySnow: String(localized: "Heavy snow")
        case .snowShowers: String(localized: "Snow showers")
        case .thunderstorm: String(localized: "Thunderstorm")
        case .hail: String(localized: "Thunderstorm with hail")
        }
    }
}
