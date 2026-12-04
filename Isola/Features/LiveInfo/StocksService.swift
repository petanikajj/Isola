import AppKit
import Foundation
import Observation

nonisolated struct Quote: Identifiable, Equatable, Sendable {
    let symbol: String
    let name: String
    let price: Double
    let changePercent: Double
    let sparkline: [Double]
    /// When the price was last traded; hours old while the market is closed.
    var time: Date? = nil

    var id: String { symbol }
    /// As shown: -0.04 reads as no change, not as a red "-0.0%".
    private var shownPercent: Double { (changePercent * 10).rounded() / 10 }
    var isUp: Bool { shownPercent >= 0 }

    /// "358.54", "59,764", "0.5123", "0.000012": fewer decimals as the price grows.
    var priceText: String {
        let size = abs(price)
        let digits = size >= 1000 ? 0 : size >= 1 ? 2 : size >= 0.01 ? 4 : 6
        return price.formatted(.number.precision(.fractionLength(digits)))
    }

    var percentText: String { String(format: "%+.1f%%", isUp ? abs(shownPercent) : shownPercent) }

    /// Decodes Yahoo's chart JSON. Nil when there is no usable price (unknown symbol, error body).
    static func parse(data: Data) -> Quote? {
        guard let response = try? JSONDecoder().decode(ChartResponse.self, from: data),
              let result = response.chart.result?.first,
              let price = result.meta.regularMarketPrice else { return nil }
        let meta = result.meta
        // chartPreviousClose is the close before the 1-day range, i.e. yesterday's close.
        let previous = meta.chartPreviousClose ?? meta.previousClose ?? price
        return Quote(symbol: meta.symbol, name: meta.shortName ?? meta.longName ?? meta.symbol, price: price,
                     changePercent: previous > 0 ? (price - previous) / previous * 100 : 0,
                     sparkline: result.indicators.quote.first?.close?.compactMap { $0 } ?? [],
                     time: meta.regularMarketTime.map(Date.init(timeIntervalSince1970:)))
    }
}

// Decoding types only; nonisolated so the JSON work can run off the main actor.
nonisolated private struct ChartResponse: Decodable {
    struct Chart: Decodable { let result: [Result]? }
    struct Result: Decodable {
        let meta: Meta
        let indicators: Indicators
    }
    struct Meta: Decodable {
        let symbol: String
        let shortName: String?
        let longName: String?
        let regularMarketPrice: Double?
        let regularMarketTime: Double?
        let chartPreviousClose: Double?
        let previousClose: Double?
    }
    struct Indicators: Decodable { let quote: [Closes] }
    struct Closes: Decodable { let close: [Double?]? }
    let chart: Chart
}

@Observable final class StocksService {
    static let symbolName = "chart.line.uptrend.xyaxis"
    private static let alertsKey = "isola.priceAlerts"

    /// Latest good quote per watchlist symbol. Kept across failures so the UI can show stale prices.
    private(set) var quotes: [String: Quote] = [:]
    /// Consecutive refreshes that returned nothing; drives backoff and the "offline" note.
    private(set) var failures = 0
    /// Symbols Yahoo answered without a price (a typo, usually).
    private(set) var notFound: Set<String> = []
    /// Some symbols could not be refreshed; their old quotes are kept.
    private(set) var isStale = false

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var plan: PollPlan?

    private struct PollPlan: Equatable {
        let active: Bool
        let interval: TimeInterval
        let symbols: [String]
    }

    init(model: IslandModel, preferences: Preferences, defaults: UserDefaults = .standard) {
        self.model = model
        self.preferences = preferences
        self.defaults = defaults
    }

    var watchlist: [String] { preferences.watchlist }

    func quote(for symbol: String) -> Quote? { quotes[symbol] }

    func start() {
        guard !started else { return }
        started = true
        track()
    }

    /// Menu bar label for the first watchlist symbol.
    func label(for kind: MenuBarItemKind) -> MenuBarLabel? {
        guard kind == .stocks else { return nil }
        guard let symbol = preferences.watchlist.first else { return MenuBarLabel(symbol: Self.symbolName, text: "Add symbol") }
        guard let quote = quotes[symbol] else { return MenuBarLabel(symbol: Self.symbolName, text: "—") }
        return MenuBarLabel(symbol: Self.symbolName,
                            text: "\(symbol) \(quote.priceText) \(quote.percentText)",
                            tint: quote.isUp ? .systemGreen : .systemRed)
    }

    // MARK: Polling

    /// Polls only while something shows these prices. Re-armed whenever those settings change.
    var isActive: Bool {
        preferences.isEnabled(.liveInfo)
            && (preferences.showsMenuBarItem(.stocks) || preferences.alertEnabled(.priceMove))
            && !preferences.watchlist.isEmpty
    }

    /// The alert alone can wait; a price in the menu bar can't.
    var interval: TimeInterval { preferences.showsMenuBarItem(.stocks) ? 60 : 900 }

    private func track() {
        let next = withObservationTracking {
            PollPlan(active: isActive, interval: interval, symbols: preferences.watchlist)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        guard next != plan else { return }
        plan = next
        pollTask?.cancel()
        pollTask = nil
        guard next.active else { return }
        pollTask = Task { [weak self] in
            // Debounce: rapid watchlist edits cancel this task before it fetches.
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(for: .seconds(max(next.interval, Self.retryDelay(failures: self.failures))))
            }
        }
    }

    /// 60 s while healthy; after failures, doubles per failure up to 15 min.
    nonisolated static func retryDelay(failures: Int) -> TimeInterval {
        failures == 0 ? 60 : min(60 * pow(2, Double(failures)), 900)
    }

    private func refresh() async {
        let symbols = preferences.watchlist
        let answers = await Task.detached { await Self.fetchAll(symbols) }.value
        // A cancelled or outdated fetch (watchlist edited meanwhile) must not write.
        guard !Task.isCancelled, symbols == preferences.watchlist else { return }
        let fresh = answers.compactMapValues { $0 }
        failures = fresh.isEmpty ? failures + 1 : 0
        (notFound, isStale) = Self.missing(symbols, answers: answers, known: Set(quotes.keys))
        guard !fresh.isEmpty else { return }
        for (symbol, quote) in fresh where quotes[symbol] != quote { quotes[symbol] = quote }
        quotes = quotes.filter { symbols.contains($0.key) }
        checkPriceAlerts(fresh)
    }

    /// A symbol that never had a price and was answered without one is unknown; every other gap makes the list stale.
    nonisolated static func missing(_ symbols: [String], answers: [String: Quote?],
                                    known: Set<String>) -> (notFound: Set<String>, stale: Bool) {
        let gaps = symbols.filter { (answers[$0] ?? nil) == nil }
        let notFound = gaps.filter { answers.keys.contains($0) && !known.contains($0) }
        return (Set(notFound), notFound.count < gaps.count)
    }

    /// Symbols Yahoo answered, with nil where it had no price; the rest could not be reached.
    nonisolated static func fetchAll(_ symbols: [String]) async -> [String: Quote?] {
        let maxConcurrent = 6
        return await withTaskGroup(of: (String, Quote??).self) { group in
            var result: [String: Quote?] = [:]
            var queue = symbols.makeIterator()
            for _ in 0..<maxConcurrent {
                guard let symbol = queue.next() else { break }
                group.addTask { (symbol, await fetch(symbol)) }
            }
            while let (symbol, quote) = await group.next() {
                if let quote { result.updateValue(quote, forKey: symbol) }
                if let next = queue.next() { group.addTask { (next, await fetch(next)) } }
            }
            return result
        }
    }

    /// `.some(nil)`: answered, but without a price.
    nonisolated static func fetch(_ symbol: String) async -> Quote?? {
        let encoded = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
        guard let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(encoded)?range=1d&interval=5m")
        else { return .some(nil) }
        do {
            return .some(Quote.parse(data: try await HTTP.get(url)))
        } catch URLError.badServerResponse {
            return .some(nil)
        } catch {
            return nil
        }
    }

    // MARK: Price alerts

    /// Pure rule: a move of 5% or more, at most once per symbol per 20 hours, and never Friday's move again
    /// on Saturday (`time` is the last trade).
    nonisolated static func priceAlertDue(changePercent: Double, time: Date? = nil, lastAlert: Date?, now: Date) -> Bool {
        guard abs(changePercent) >= 5 else { return false }
        if let time, now.timeIntervalSince(time) > 3600 { return false }
        guard let lastAlert else { return true }
        return now.timeIntervalSince(lastAlert) >= 20 * 3600
    }

    func checkPriceAlerts(_ fresh: [String: Quote]) {
        guard preferences.isEnabled(.liveInfo), preferences.alertEnabled(.priceMove) else { return }
        let now = Date.now
        let stored = defaults.dictionary(forKey: Self.alertsKey) as? [String: Double] ?? [:]
        var alerts = stored.filter { now.timeIntervalSince1970 - $0.value < 20 * 3600 }   // older ones mute nothing
        var fired = false
        for (symbol, quote) in fresh.sorted(by: { $0.key < $1.key }) {
            let last = alerts[symbol].map(Date.init(timeIntervalSince1970:))
            guard Self.priceAlertDue(changePercent: quote.changePercent, time: quote.time, lastAlert: last, now: now) else { continue }
            alerts[symbol] = now.timeIntervalSince1970
            fired = true
            model.post(IslandActivity(
                id: "alert.price.\(symbol)", priority: 25, duration: 6,
                kind: .message(symbol: quote.isUp ? "chart.line.uptrend.xyaxis" : "chart.line.downtrend.xyaxis",
                               title: "\(symbol) \(quote.percentText)", subtitle: quote.priceText),
                tint: quote.isUp ? .green : .red, mark: .symbol(quote.isUp ? "arrow.up" : "arrow.down")))
        }
        if fired { defaults.set(alerts, forKey: Self.alertsKey) }
    }
}
