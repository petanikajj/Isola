import SwiftUI

struct MenuBarPage: View {
    @Bindable var preferences: Preferences
    @State private var optionsFor: Feature?

    var body: some View {
        Form {
            Section {
                group(.menuBarStats)
            } footer: {
                Text("Off also removes Usage from the Isola menu bar panel. macOS hides items that don't fit beside the notch.")
            }
            Section {
                group(.liveInfo)
            } footer: {
                Text("Off also removes the Weather tab from the Isola menu bar panel.")
            }
            Section {
                ForEach(IslandAlertKind.allCases) { kind in
                    Toggle(kind.title, isOn: membership($preferences.islandAlerts, kind))
                        .disabled(!preferences.alertAvailable(kind))
                }
            } header: {
                Text("Island alerts")
            } footer: {
                Text("Short alerts that pop up in the island. Scores need a league and a favorite team, prices a symbol: add them under Weather, Sports & Stocks.")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $optionsFor) { feature in
            FeatureOptionsSheet(feature: feature) {
                LiveInfoOptions(preferences: preferences)
            }
        }
    }

    /// The feature's row, then a switch per menu bar item while it is on.
    @ViewBuilder
    private func group(_ feature: Feature) -> some View {
        FeatureRow(feature: feature, preferences: preferences) { optionsFor = $0 }
        if preferences.isEnabled(feature) {
            ForEach(MenuBarItemKind.allCases.filter { $0.feature == feature }) { kind in
                SubRow(title: kind.title, symbol: kind.symbol, isOn: membership($preferences.menuBarItems, kind))
            }
        }
    }
}

private struct LiveInfoOptions: View {
    @Bindable var preferences: Preferences

    var body: some View {
        WeatherSection(preferences: preferences)
        Section {
            ForEach(SportsService.leagues) { league in
                SubRow(title: league.name, symbol: league.symbol, isOn: Binding(
                    get: { preferences.sportsLeagues.contains(league.path) },
                    set: { on in
                        preferences.sportsLeagues.removeAll { $0 == league.path }
                        if on { preferences.sportsLeagues.append(league.path) }
                    }
                ))
            }
            StringListEditor(
                placeholder: "Favorite team", items: $preferences.favoriteTeams,
                normalize: { $0.trimmingCharacters(in: .whitespaces) }, caseInsensitive: true, reorderable: false
            )
        } header: {
            Text("Sports")
        } footer: {
            Text("Type teams as they appear in scores, e.g. Arsenal, LAL.")
        }
        Section {
            StringListEditor(
                placeholder: "Symbol, e.g. AAPL", items: $preferences.watchlist,
                normalize: { $0.trimmingCharacters(in: .whitespaces).uppercased() }, caseInsensitive: false, reorderable: true
            )
        } header: {
            Text("Stocks & Crypto")
        } footer: {
            Text("Yahoo Finance symbols, e.g. AAPL, ^GSPC, BTC-USD.")
        }
    }
}

private struct WeatherSection: View {
    @Bindable var preferences: Preferences
    @Environment(WeatherService.self) private var weather
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var failed = false
    @State private var search: Task<Void, Never>?

    var body: some View {
        Section {
            Toggle("Use my location", isOn: $preferences.weatherUsesLocation)
                .onChange(of: preferences.weatherUsesLocation) { _, on in
                    guard on else { return }
                    query = ""
                    runSearch("")   // ends a running search and clears its results
                    weather.locator.requestAccess()
                }
            if preferences.weatherUsesLocation {
                LabeledContent("Now showing", value: preferences.shownWeatherPlace?.name
                               ?? (preferences.isEnabled(.liveInfo) && !weather.locator.isDenied ? "Finding your location…" : "–"))
            } else {
                // One row: the field's prompt shows the current city.
                TextField("City", text: $query, prompt: Text(preferences.weatherPlace?.name ?? "Search for a city"))
                    .onChange(of: query) { _, text in runSearch(text) }
                if failed {
                    Text("Search failed. Check your connection.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(results, id: \.self) { place in
                    Button {
                        preferences.weatherPlace = place
                        query = ""
                        results = []
                    } label: {
                        Label(place.name, systemImage: "mappin.and.ellipse")
                    }
                    .buttonStyle(.plain)
                }
            }
            Picker("Temperature", selection: $preferences.temperatureUnit) {
                ForEach(TemperatureUnit.allCases) { Text($0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Weather")
        } footer: {
            if preferences.weatherUsesLocation && weather.locator.isDenied {
                Text("Location is off for Isola. Allow it in System Settings → Privacy & Security → Location Services.")
            }
        }
    }

    /// Debounced 0.4 s; a newer keystroke cancels the pending search.
    private func runSearch(_ text: String) {
        search?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else {
            results = []
            failed = false
            return
        }
        search = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                let found = try await WeatherService.searchPlaces(trimmed)
                guard !Task.isCancelled else { return }
                results = found
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
