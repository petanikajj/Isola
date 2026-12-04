import Testing
import Foundation
@testable import Isola

struct WeatherTests {
    // Trimmed Open-Meteo response for Prague.
    static let fixture = """
    {"utc_offset_seconds":3600,"timezone":"Europe/Prague","current":{"time":"2026-11-27T21:45","interval":900,"temperature_2m":-1.3,"apparent_temperature":-4.9,"weather_code":3,"is_day":0,"wind_speed_10m":6.8,"relative_humidity_2m":82},"minutely_15":{"time":["2026-11-27T21:45","2026-11-27T22:00","2026-11-27T22:15","2026-11-27T22:30"],"precipitation":[0.0,0.0,0.0,null],"precipitation_probability":[0,0,0,null]},"hourly":{"time":["2026-11-27T00:00","2026-11-27T01:00","2026-11-27T02:00","2026-11-27T03:00"],"temperature_2m":[-1.4,-1.4,-1.4,-1.5],"weather_code":[71,71,3,71],"precipitation_probability":[93,83,98,65]},"daily":{"time":["2026-11-27","2026-11-28"],"weather_code":[77,3],"temperature_2m_max":[-0.2,0.3],"temperature_2m_min":[-1.8,-2.5],"sunrise":["2026-11-27T07:33","2026-11-28T07:35"],"sunset":["2026-11-27T16:05","2026-11-28T16:05"]}}
    """

    private func decode() throws -> Forecast {
        try WeatherService.decoder().decode(Forecast.self, from: Data(Self.fixture.utf8))
    }

    @Test func decodesForecast() throws {
        let f = try decode()
        #expect(f.utcOffsetSeconds == 3600)
        #expect(f.current.temperature2m == -1.3)
        #expect(f.current.relativeHumidity2m == 82)
        #expect(f.minutely15.precipitation.last! == nil)
        #expect(f.daily.temperature2mMax == [-0.2, 0.3])
    }

    @Test func buildsWeather() throws {
        // 2026-11-27 00:30 in Prague (UTC+1).
        let w = Weather.make(from: try decode(), now: Date(timeIntervalSince1970: 1795735800))
        #expect(w.current.isDay == false)
        #expect(w.hours.count == 4)
        #expect(w.hours[0].hour == 0 && w.hours[0].code == 71 && !w.hours[0].isDay && w.hours[0].rainChance == 93)
        #expect(w.days.map(\.weekday) == ["Today", "Sat"])
        #expect(w.slots.count == 4 && w.slots[3].precipitation == 0)
        // 21:50 local: every fixture hour is in the past.
        #expect(Weather.make(from: try decode(), now: Date(timeIntervalSince1970: 1795812600)).hours.isEmpty)
    }

    @Test func toleratesNullDailyValues() throws {
        let json = Self.fixture
            .replacingOccurrences(of: #""sunrise":["2026-11-27T07:33","2026-11-28T07:35"]"#, with: #""sunrise":[null,"2026-11-28T07:35"]"#)
            .replacingOccurrences(of: #""temperature_2m_max":[-0.2,0.3]"#, with: #""temperature_2m_max":[-0.2,null]"#)
        let f = try WeatherService.decoder().decode(Forecast.self, from: Data(json.utf8))
        #expect(f.daily.sunrise[0] == nil)
        let w = Weather.make(from: f, now: Date(timeIntervalSince1970: 1795735800))
        #expect(w.hours.count == 4 && w.hours.allSatisfy(\.isDay))   // no sunrise: assume day
        #expect(w.days.map(\.weekday) == ["Today"])                   // day with null max skipped
    }

    @Test func wmoMapping() {
        #expect(WeatherService.condition(code: 0, isDay: true).symbol == "sun.max.fill")
        #expect(WeatherService.condition(code: 0, isDay: false).symbol == "moon.stars.fill")
        #expect(WeatherService.condition(code: 2, isDay: false).symbol == "cloud.moon.fill")
        #expect(WeatherService.condition(code: 65, isDay: true).description == "Heavy rain")
        #expect(WeatherService.condition(code: 73, isDay: true).symbol == "cloud.snow.fill")
        #expect(WeatherService.condition(code: 95, isDay: true).symbol == "cloud.bolt.fill")
        #expect(WeatherService.condition(code: 42, isDay: true).description == "Unknown")
        for code in [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 99] {
            #expect(WeatherService.condition(code: code, isDay: true).description != "Unknown", "\(code)")
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func slot(_ minutes: Double, _ mm: Double, _ chance: Int = 0) -> Weather.Slot {
        .init(start: now.addingTimeInterval(minutes * 60), precipitation: mm, probability: chance)
    }

    @Test func rainFiresWhenDryThenWet() {
        let alert = WeatherService.rainAlert(now: now, slots: [slot(-5, 0), slot(10, 0), slot(25, 0.6), slot(40, 1)])
        #expect(alert?.minutes == 25)
        #expect(alert?.description == "Rain")
        #expect(WeatherService.rainAlert(now: now, slots: [slot(-5, 0), slot(20, 0, 70)])?.description == "Rain likely")
    }

    @Test func rainIgnoresCurrentOrDistantRain() {
        #expect(WeatherService.rainAlert(now: now, slots: [slot(-5, 0.3), slot(10, 1)]) == nil)
        #expect(WeatherService.rainAlert(now: now, slots: [slot(-5, 0), slot(50, 1)]) == nil)
        #expect(WeatherService.rainAlert(now: now, slots: [slot(-5, 0.05, 59), slot(15, 0.05, 59)]) == nil)
    }

    @Test func decodesGeocoding() throws {
        let json = """
        {"results":[{"id":1,"name":"Prague","latitude":50.08804,"longitude":14.42076,"country":"Czechia","admin1":"Prague"},\
        {"id":2,"name":"Nowhere","latitude":1,"longitude":2}]}
        """
        let places = try WeatherService.decodePlaces(Data(json.utf8))
        #expect(places == [WeatherPlace(name: "Prague, Czechia", latitude: 50.08804, longitude: 14.42076),
                           WeatherPlace(name: "Nowhere", latitude: 1, longitude: 2)])
        #expect(try WeatherService.decodePlaces(Data(#"{"generationtime_ms":0.2}"#.utf8)).isEmpty)
    }

    @Test func snowIsNotRain() {
        func snow(_ minutes: Double, _ code: Int) -> Weather.Slot {
            .init(start: now.addingTimeInterval(minutes * 60), precipitation: 1, probability: 90, code: code)
        }
        #expect(WeatherService.rainAlert(now: now, slots: [slot(-5, 0), snow(10, 71), snow(25, 86)]) == nil)
        #expect(WeatherService.rainAlert(now: now, slots: [snow(-5, 73), snow(10, 61)])?.minutes == 10)   // turns to rain
    }

    @Test func shortOrOddResponsesDoNotCrash() throws {
        let json = Self.fixture
            .replacingOccurrences(of: #""precipitation":[0.0,0.0,0.0,null]"#, with: #""precipitation":[0.5]"#)
            .replacingOccurrences(of: "2026-11-27T22:00", with: "2026-11-27T03:15")
            .replacingOccurrences(of: #""timezone":"#, with: #""_":"#)
        let f = try WeatherService.decoder().decode(Forecast.self, from: Data(json.utf8))
        let slots = Weather.make(from: f, now: now).slots
        #expect(slots.map(\.precipitation) == [0.5, 0, 0, 0])
        #expect(slots.map(\.code) == [nil, 71, nil, nil])   // the 03:00 hour's code; the others have no hour
    }

    @MainActor @Test func failedGeocodingKeepsTheName() {
        let prague = WeatherPlace(name: "Prague", latitude: 50.08, longitude: 14.43)
        #expect(WeatherLocator.located(name: nil, latitude: 50.09, longitude: 14.44, last: prague).name == "Prague")
        #expect(WeatherLocator.located(name: nil, latitude: 49.2, longitude: 16.61, last: prague).name == "Current location")
        #expect(WeatherLocator.located(name: "Brno", latitude: 49.2, longitude: 16.61, last: prague).name == "Brno")
    }
}
