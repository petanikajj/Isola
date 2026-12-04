import SwiftUI

struct WeatherPopover: View {
    @Environment(WeatherService.self) private var service
    @Environment(\.inMenuPanel) private var inPanel

    var body: some View {
        Group {
            if let place = service.placeName {
                if let weather = service.weather {
                    content(place: place, weather: weather)
                } else {
                    Text(service.isStale ? "Weather is unavailable offline." : "Loading…")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            } else {
                Text(missingPlaceText)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
        .onAppear { service.locator.requestAccess() }
        .padding(12)
        .frame(width: inPanel ? IslandLayout.panelCardWidth : 280)
    }

    private var missingPlaceText: String {
        guard service.usesLocation else { return "Choose your city in Settings → Menu Bar → Weather, Sports & Stocks" }
        return service.locator.isDenied
            ? "Allow Isola in System Settings → Privacy & Security → Location Services, or choose a city in Settings."
            : "Finding your location…"
    }

    private func content(place: String, weather w: Weather) -> some View {
        let c = w.current
        let info = WeatherService.condition(code: c.code, isDay: c.isDay)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(place).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if service.isStale { Text("Offline").font(.system(size: 10)).foregroundStyle(.orange) }
            }
            HStack(spacing: 10) {
                Image(systemName: info.symbol).symbolRenderingMode(.multicolor).font(.system(size: 30))
                Text(service.degrees(c.temperature)).font(.system(size: 34, weight: .light)).monospacedDigit()
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.description).font(.system(size: 12, weight: .medium))
                    Text("Feels \(service.degrees(c.feelsLike)) · \(Int(c.wind.rounded())) km/h · \(c.humidity)%")
                        .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                let rain = w.hours.contains { $0.rainChance >= 10 }   // keep the rain line only when there is rain to show
                HStack(spacing: 2) {
                    ForEach(Array(w.hours.enumerated()), id: \.element.id) { i, h in
                        hour(h, rain: rain).staggered(i, offset: CGSize(width: 8, height: 0), step: 0.025)
                    }
                }
            }
            .contentMargins(.horizontal, 12, for: .scrollContent)
            .padding(.horizontal, -12)   // scroll to the card edge instead of clipping mid-air
            Divider()
            let low = w.days.map(\.low).min() ?? 0, high = w.days.map(\.high).max() ?? 1
            VStack(spacing: 5) {
                ForEach(Array(w.days.enumerated()), id: \.element.id) { i, d in
                    day(d, low: low, high: high).staggered(i + 3)   // after the hours have started
                }
            }
            // Open-Meteo's data is CC BY 4.0, which asks for credit where the data is shown.
            Link("Weather data by Open-Meteo.com", destination: URL(string: "https://open-meteo.com")!)
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    private func hour(_ h: Weather.Hour, rain: Bool) -> some View {
        VStack(spacing: 3) {
            Text(String(format: "%02d", h.hour)).font(.system(size: 10)).foregroundStyle(.secondary)
            Image(systemName: WeatherService.condition(code: h.code, isDay: h.isDay).symbol)
                .symbolRenderingMode(.multicolor).font(.system(size: 14)).frame(height: 16)
            Text(service.degrees(h.temperature)).font(.system(size: 11)).monospacedDigit()
            if rain {
                Text(h.rainChance >= 10 ? "\(h.rainChance)%" : " ")
                    .font(.system(size: 9)).foregroundStyle(.blue).monospacedDigit()
            }
        }
        .frame(width: 34)
    }

    private func day(_ d: Weather.Day, low: Double, high: Double) -> some View {
        HStack(spacing: 6) {
            Text(d.weekday).font(.system(size: 11)).frame(width: 40, alignment: .leading)
            Image(systemName: WeatherService.condition(code: d.code, isDay: true).symbol)
                .symbolRenderingMode(.multicolor).font(.system(size: 13)).frame(width: 20)
            Text(service.degrees(d.low)).font(.system(size: 11)).foregroundStyle(.secondary)
                .monospacedDigit().frame(width: 30, alignment: .trailing)
            GeometryReader { geo in
                let span = max(high - low, 1)
                let start = (d.low - low) / span, end = (d.high - low) / span
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.orange.gradient)
                            .frame(width: max(4, geo.size.width * (end - start)))
                            .offset(x: geo.size.width * start)
                    }
            }
            .frame(height: 4)
            Text(service.degrees(d.high)).font(.system(size: 11)).monospacedDigit()
                .frame(width: 30, alignment: .trailing)
        }
    }
}
