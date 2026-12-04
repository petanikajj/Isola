import Foundation
import Observation

/// Open-Meteo forecast response. Keys are snake_case in the API (`temperature_2m` becomes `temperature2m`).
nonisolated struct Forecast: Decodable {
    struct Current: Decodable {
        var temperature2m: Double
        var apparentTemperature: Double
        var weatherCode: Int
        var isDay: Int
        var windSpeed10m: Double
        var relativeHumidity2m: Int
    }
    struct Minutely: Decodable {
        var time: [String]
        var precipitation: [Double?]
        var precipitationProbability: [Int?]
    }
    struct Hourly: Decodable {
        var time: [String]
        var temperature2m: [Double?]
        var weatherCode: [Int?]
        var precipitationProbability: [Int?]
    }
    struct Daily: Decodable {
        var time: [String]
        // Open-Meteo can send null entries (e.g. no sunrise in polar regions).
        var weatherCode: [Int?]
        var temperature2mMax: [Double?]
        var temperature2mMin: [Double?]
        var sunrise: [String?]
        var sunset: [String?]
    }

    var utcOffsetSeconds: Int
    var current: Current
    var minutely15: Minutely
    var hourly: Hourly
    var daily: Daily
}

/// What the UI needs, with Open-Meteo's offset-less local timestamps resolved to real dates.
nonisolated struct Weather: Equatable {
    struct Current: Equatable {
        var temperature: Double, feelsLike: Double, code: Int, isDay: Bool, wind: Double, humidity: Int
    }
    struct Hour: Equatable, Identifiable {
        var id: Int, hour: Int, temperature: Double, code: Int, isDay: Bool, rainChance: Int
    }
    struct Day: Equatable, Identifiable {
        var id: Int, weekday: String, code: Int, low: Double, high: Double
    }
    struct Slot: Equatable { var start: Date, precipitation: Double, probability: Int, code: Int? = nil }

    var current: Current
    var hours: [Hour]
    var days: [Day]
    var slots: [Slot]

    static func make(from f: Forecast, now: Date) -> Weather {
        let zone = TimeZone(secondsFromGMT: f.utcOffsetSeconds) ?? .gmt
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = zone
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"

        let c = f.current
        let current = Current(temperature: c.temperature2m, feelsLike: c.apparentTemperature, code: c.weatherCode,
                              isDay: c.isDay == 1, wind: c.windSpeed10m, humidity: c.relativeHumidity2m)

        let h = f.hourly
        var hours: [Hour] = []
        for (i, time) in h.time.enumerated() where hours.count < 12 {
            guard let start = parser.date(from: time), start > now.addingTimeInterval(-3600),
                  i < h.temperature2m.count, let t = h.temperature2m[i],
                  i < h.weatherCode.count, let code = h.weatherCode[i] else { continue }
            // Same-format local strings compare chronologically.
            let day = f.daily.time.firstIndex(of: String(time.prefix(10)))
            let isDay = day.flatMap { d -> Bool? in
                guard d < f.daily.sunrise.count, d < f.daily.sunset.count,
                      let rise = f.daily.sunrise[d], let set = f.daily.sunset[d] else { return nil }
                return time >= rise && time < set
            } ?? true
            hours.append(Hour(id: i, hour: Int(time.dropFirst(11).prefix(2)) ?? 0, temperature: t, code: code,
                              isDay: isDay,
                              rainChance: i < h.precipitationProbability.count ? h.precipitationProbability[i] ?? 0 : 0))
        }

        let d = f.daily
        // Days with a null code/min/max are skipped.
        let days = d.time.indices.compactMap { i -> Day? in
            guard i < d.weatherCode.count, i < d.temperature2mMin.count, i < d.temperature2mMax.count,
                  let code = d.weatherCode[i], let low = d.temperature2mMin[i], let high = d.temperature2mMax[i] else { return nil }
            return Day(id: i, weekday: i == 0 ? "Today" : (parser.date(from: d.time[i] + "T12:00").map(weekday(zone)) ?? ""),
                       code: code, low: low, high: high)
        }

        let m = f.minutely15
        // The quarter hours carry no weather code of their own: theirs is the hour's ("2026-11-27T21").
        let codes = Dictionary(zip(h.time, h.weatherCode).map { ($0.prefix(13), $1) }, uniquingKeysWith: { a, _ in a })
        let slots = m.time.indices.compactMap { i -> Slot? in
            guard let start = parser.date(from: m.time[i]) else { return nil }
            func value<T>(_ list: [T?]) -> T? { i < list.count ? list[i] : nil }
            return Slot(start: start, precipitation: value(m.precipitation) ?? 0,
                        probability: value(m.precipitationProbability) ?? 0, code: codes[m.time[i].prefix(13)] ?? nil)
        }
        return Weather(current: current, hours: hours, days: days, slots: slots)
    }

    private static func weekday(_ zone: TimeZone) -> (Date) -> String {
        { date in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1]
        }
    }
}

nonisolated private struct GeocodingResponse: Decodable {
    struct Result: Decodable { var name: String; var latitude: Double; var longitude: Double; var country: String? }
    var results: [Result]?
}

@Observable final class WeatherService {
    private(set) var weather: Weather?
    /// Last refresh failed; `weather` is the previous data.
    private(set) var isStale = false
    let locator: WeatherLocator

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var running: WeatherPlace?
    @ObservationIgnored private var rainNotified = false

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
        locator = WeatherLocator(preferences: preferences)
    }

    var placeName: String? { preferences.shownWeatherPlace?.name }
    var usesLocation: Bool { preferences.weatherUsesLocation }

    func start() {
        guard !started else { return }
        started = true
        locator.start()
        track()
    }

    /// Readings are in °C, whatever is shown.
    func degrees(_ celsius: Double) -> String { StatsFormat.temperature(celsius, unit: preferences.temperatureUnit) }

    /// Polls (every 15 min) while Live Info is on, since the weather tab is always in the panel; a place change
    /// restarts at once.
    private func track() {
        withObservationTracking {
            reconfigure()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    private func reconfigure() {
        let place = preferences.isEnabled(.liveInfo) ? preferences.shownWeatherPlace : nil
        guard place != running else { return }
        // A new name or a slightly different fix keeps the old reading visible until the refetch lands.
        let samePlace = place.flatMap { running?.isNear($0) } ?? false
        running = place
        loop?.cancel()
        loop = nil
        if !samePlace {
            weather = nil
            isStale = false
            rainNotified = false
        }
        guard let place else { return }
        loop = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self else { return }
                failures = await refresh(place) ? 0 : failures + 1
                // 15 min when fine; 30 s doubling up to 15 min while offline.
                let delay = failures == 0 ? 900 : min(900, 30 << min(failures - 1, 5))
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func refresh(_ place: WeatherPlace) async -> Bool {
        let url = Self.forecastURL(place: place)
        do {
            let result = try await Task.detached {
                let forecast: Forecast = try await Self.get(url)
                return Weather.make(from: forecast, now: .now)
            }.value
            guard running == place else { return true }
            weather = result
            isStale = false
            checkRain(result)
            return true
        } catch {
            if running == place { isStale = true }
            return false
        }
    }

    func label(for kind: MenuBarItemKind) -> MenuBarLabel? {
        guard kind == .weather else { return nil }
        guard preferences.shownWeatherPlace != nil else {
            return MenuBarLabel(symbol: "cloud.sun", text: usesLocation && !locator.isDenied ? "–" : "Set city")
        }
        guard let w = weather else { return MenuBarLabel(symbol: "cloud.sun", text: "–") }
        let c = w.current
        return MenuBarLabel(symbol: Self.condition(code: c.code, isDay: c.isDay).symbol,
                            text: degrees(c.temperature))
    }

    // MARK: Rain alert

    private func checkRain(_ w: Weather) {
        guard preferences.isEnabled(.liveInfo), preferences.alertEnabled(.rainSoon) else { return }
        // The forecast keeps announcing the same rain until it starts, so post once and re-arm when it clears.
        guard let rain = Self.rainAlert(now: .now, slots: w.slots) else { rainNotified = false; return }
        guard !rainNotified else { return }
        rainNotified = true
        model.post(IslandActivity(id: "alert.rain", priority: 25, duration: 6,
                                  kind: .message(symbol: "cloud.rain.fill", title: "Rain in \(rain.minutes) min",
                                                 subtitle: rain.description),
                                  tint: .accent, mark: .symbol("umbrella.fill")))
    }

    /// Rain (>= 0.1 mm or >= 60 %) due within 45 min while the current 15-minute slot is dry. Snow (WMO 71–77, 85, 86)
    /// counts as precipitation too, but isn't rain.
    nonisolated static func rainAlert(now: Date, slots: [Weather.Slot]) -> (minutes: Int, description: String)? {
        func wet(_ s: Weather.Slot) -> Bool {
            switch s.code {
            case (71...77)?, 85?, 86?: false
            default: s.precipitation >= 0.1 || s.probability >= 60
            }
        }
        if let current = slots.last(where: { $0.start <= now }), wet(current) { return nil }
        guard let next = slots.first(where: { $0.start > now && wet($0) }) else { return nil }
        let seconds = next.start.timeIntervalSince(now)
        guard seconds <= 45 * 60 else { return nil }
        let description = switch next.precipitation {
        case 2.5...: "Heavy rain"
        case 0.5...: "Rain"
        case 0.1...: "Light rain"
        default: "Rain likely"
        }
        return (max(1, Int((seconds / 60).rounded())), description)
    }

    // MARK: WMO codes

    nonisolated static func condition(code: Int, isDay: Bool) -> (description: String, symbol: String) {
        switch code {
        case 0: isDay ? ("Clear sky", "sun.max.fill") : ("Clear sky", "moon.stars.fill")
        case 1: isDay ? ("Mostly clear", "cloud.sun.fill") : ("Mostly clear", "cloud.moon.fill")
        case 2: isDay ? ("Partly cloudy", "cloud.sun.fill") : ("Partly cloudy", "cloud.moon.fill")
        case 3: ("Overcast", "cloud.fill")
        case 45: ("Fog", "cloud.fog.fill")
        case 48: ("Freezing fog", "cloud.fog.fill")
        case 51: ("Light drizzle", "cloud.drizzle.fill")
        case 53: ("Drizzle", "cloud.drizzle.fill")
        case 55: ("Heavy drizzle", "cloud.drizzle.fill")
        case 56, 57: ("Freezing drizzle", "cloud.sleet.fill")
        case 61: ("Light rain", "cloud.rain.fill")
        case 63: ("Rain", "cloud.rain.fill")
        case 65: ("Heavy rain", "cloud.heavyrain.fill")
        case 66, 67: ("Freezing rain", "cloud.sleet.fill")
        case 71: ("Light snow", "cloud.snow.fill")
        case 73: ("Snow", "cloud.snow.fill")
        case 75: ("Heavy snow", "cloud.snow.fill")
        case 77: ("Snow grains", "cloud.snow.fill")
        case 80, 81: isDay ? ("Rain showers", "cloud.sun.rain.fill") : ("Rain showers", "cloud.moon.rain.fill")
        case 82: ("Violent showers", "cloud.heavyrain.fill")
        case 85, 86: ("Snow showers", "cloud.snow.fill")
        case 95: ("Thunderstorm", "cloud.bolt.fill")
        case 96, 99: ("Thunderstorm with hail", "cloud.bolt.rain.fill")
        default: ("Unknown", "cloud.fill")
        }
    }

    // MARK: Network

    nonisolated static func forecastURL(place: WeatherPlace) -> URL {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(place.latitude)),
            .init(name: "longitude", value: String(place.longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m,relative_humidity_2m"),
            .init(name: "minutely_15", value: "precipitation,precipitation_probability"),
            .init(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "5"),
            .init(name: "forecast_minutely_15", value: "8"),
        ]
        return c.url!
    }

    static func searchPlaces(_ query: String) async throws -> [WeatherPlace] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: name), .init(name: "count", value: "6"),
                        .init(name: "language", value: "en"), .init(name: "format", value: "json")]
        let response: GeocodingResponse = try await Task.detached { [url = c.url!] in try await get(url) }.value
        return places(from: response)
    }

    nonisolated fileprivate static func places(from response: GeocodingResponse) -> [WeatherPlace] {
        (response.results ?? []).map {
            WeatherPlace(name: [$0.name, $0.country].compactMap { $0 }.joined(separator: ", "),
                         latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    nonisolated private static func get<T: Decodable>(_ url: URL) async throws -> T {
        try decoder().decode(T.self, from: try await HTTP.get(url))
    }

    /// Not `.convertFromSnakeCase`: it turns `temperature_2m` into `temperature2M`.
    nonisolated static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { keys in
            let parts = keys.last!.stringValue.split(separator: "_")
            let camel = String(parts.first ?? "") + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
            return AnyKey(stringValue: camel)
        }
        return decoder
    }

    /// Test hook: decode a geocoding payload.
    nonisolated static func decodePlaces(_ data: Data) throws -> [WeatherPlace] {
        places(from: try decoder().decode(GeocodingResponse.self, from: data))
    }
}

nonisolated private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
