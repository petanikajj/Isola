import Foundation
import Testing
@testable import Isola

struct StocksTests {
    // Trimmed from a real Yahoo chart response (AAPL, 1d/5m).
    private let aapl = Data("""
    {"chart":{"result":[{"meta":{"currency":"USD","symbol":"AAPL","exchangeName":"NMS",
      "instrumentType":"EQUITY","regularMarketPrice":358.54,"chartPreviousClose":355.58,
      "previousClose":355.58,"shortName":"Apple Inc.","longName":"Apple Inc."},
      "timestamp":[1795802000,1795802300,1795802600,1795802900],
      "indicators":{"quote":[{"close":[357.85,356.40,null,358.54]}]}}],"error":null}}
    """.utf8)

    // Trimmed from a real Yahoo chart response (BTC-USD, 1d/5m).
    private let btc = Data("""
    {"chart":{"result":[{"meta":{"currency":"USD","symbol":"BTC-USD","instrumentType":"CRYPTOCURRENCY",
      "regularMarketPrice":59763.96,"chartPreviousClose":60495.95,"previousClose":60495.95,
      "shortName":"Bitcoin USD"},
      "timestamp":[1795802000,1795802300,1795802600],
      "indicators":{"quote":[{"close":[60560.578125,null,60458.69140625]}]}}],"error":null}}
    """.utf8)

    @Test func parsesStockQuote() throws {
        let quote = try #require(Quote.parse(data: aapl))
        #expect(quote.symbol == "AAPL")
        #expect(quote.name == "Apple Inc.")
        #expect(quote.price == 358.54)
        #expect(abs(quote.changePercent - 0.832) < 0.01)
        #expect(quote.sparkline == [357.85, 356.40, 358.54])
        #expect(quote.isUp)
    }

    @Test func parsesCryptoQuoteAndDropsNullCloses() throws {
        let quote = try #require(Quote.parse(data: btc))
        #expect(quote.name == "Bitcoin USD")
        #expect(abs(quote.changePercent - (-1.21)) < 0.01)
        #expect(!quote.isUp)
        #expect(quote.sparkline.count == 2)
    }

    @Test func rejectsErrorBodies() {
        let unknown = Data(#"{"chart":{"result":null,"error":{"code":"Not Found","description":"No data"}}}"#.utf8)
        #expect(Quote.parse(data: unknown) == nil)
        #expect(Quote.parse(data: Data("<html>blocked</html>".utf8)) == nil)
    }

    @Test func formatsPriceAndPercent() throws {
        let stock = try #require(Quote.parse(data: aapl))
        // Separators follow the user's locale, so compare against the same formatter.
        #expect(stock.priceText == 358.54.formatted(.number.precision(.fractionLength(2))))
        #expect(stock.percentText == "+0.8%")
        let coin = try #require(Quote.parse(data: btc))
        #expect(coin.priceText == 59763.96.formatted(.number.precision(.fractionLength(0))))
        #expect(coin.percentText == "-1.2%")
    }

    @Test func retryBacksOffToFifteenMinutes() {
        #expect(StocksService.retryDelay(failures: 0) == 60)
        #expect(StocksService.retryDelay(failures: 1) == 120)
        #expect(StocksService.retryDelay(failures: 2) == 240)
        #expect(StocksService.retryDelay(failures: 10) == 900)
    }

    @Test func priceAlertFiresAboveFivePercentWithTwentyHourCooldown() {
        let morning = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(!StocksService.priceAlertDue(changePercent: 4.9, lastAlert: nil, now: morning))
        #expect(StocksService.priceAlertDue(changePercent: -5.2, lastAlert: nil, now: morning))
        #expect(!StocksService.priceAlertDue(changePercent: 6, lastAlert: morning, now: morning.addingTimeInterval(19 * 3600)))
        #expect(StocksService.priceAlertDue(changePercent: 6, lastAlert: morning, now: morning.addingTimeInterval(21 * 3600)))
    }

    @Test func lastSessionsMoveIsNotAnnouncedAgain() throws {
        let friday = Date(timeIntervalSince1970: 1_800_000_000), saturday = friday + 21 * 3600
        #expect(StocksService.priceAlertDue(changePercent: 6, time: friday, lastAlert: nil, now: friday + 60))
        #expect(!StocksService.priceAlertDue(changePercent: 6, time: friday, lastAlert: friday, now: saturday))
        let timed = String(decoding: aapl, as: UTF8.self).replacingOccurrences(of: "\"currency\"", with: "\"regularMarketTime\":1795802900,\"currency\"")
        #expect(Quote.parse(data: Data(timed.utf8))?.time == Date(timeIntervalSince1970: 1_795_802_900))
    }

    @Test func unknownSymbolIsNotStale() throws {
        let quote = try #require(Quote.parse(data: aapl))
        func missing(_ answers: [String: Quote?], known: Set<String> = []) -> (notFound: Set<String>, stale: Bool) {
            StocksService.missing(["AAPL", "APPL"], answers: answers, known: known)
        }
        #expect(missing(["AAPL": quote, "APPL": nil]) == (["APPL"], false))
        #expect(missing(["AAPL": quote]) == ([], true))                       // APPL not reached
        #expect(missing(["AAPL": nil, "APPL": nil], known: ["AAPL"]) == (["APPL"], true))
        #expect(missing([:]) == ([], true))
    }

    @Test func formatsSmallNumbers() {
        func quote(_ price: Double, _ percent: Double = 0) -> Quote {
            Quote(symbol: "X", name: "X", price: price, changePercent: percent, sparkline: [])
        }
        func number(_ v: Double, _ digits: Int) -> String { v.formatted(.number.precision(.fractionLength(digits))) }
        #expect(quote(-37.63).priceText == number(-37.63, 2))
        #expect(quote(0.5).priceText == number(0.5, 4))
        #expect(quote(0.000012).priceText == number(0.000012, 6))
        #expect(quote(1, -0.01).percentText == "+0.0%" && quote(1, -0.01).isUp)
        #expect(quote(1, -0.06).percentText == "-0.1%" && !quote(1, -0.06).isUp)
    }
}

@MainActor
final class StocksPollingTests {
    private let box = DefaultsBox()

    @Test func pollsOnlyForChosenSymbolsAndSlowlyForTheAlert() {
        let p = Preferences(defaults: box.make())
        let stocks = StocksService(model: IslandModel(), preferences: p, defaults: box.make())
        #expect(!stocks.isActive)   // nobody chose a symbol yet
        p.watchlist = ["AAPL"]
        #expect(stocks.isActive && stocks.interval == 900)
        p.menuBarItems = [.stocks]
        #expect(stocks.interval == 60)
    }

    @Test func alertTimesAreStoredOnlyWhenOneFires() {
        let d = box.make(), model = IslandModel()
        d.set(["OLD": 1.0], forKey: "isola.priceAlerts")
        let stocks = StocksService(model: model, preferences: Preferences(defaults: box.make()), defaults: d)
        func quote(_ percent: Double) -> [String: Quote] {
            ["X": Quote(symbol: "X", name: "X", price: 1, changePercent: percent, sparkline: [], time: .now)]
        }
        stocks.checkPriceAlerts(quote(1))
        #expect(d.dictionary(forKey: "isola.priceAlerts")?.keys.sorted() == ["OLD"])
        stocks.checkPriceAlerts(quote(6))
        #expect(d.dictionary(forKey: "isola.priceAlerts")?.keys.sorted() == ["X"])   // and what is too old to matter is gone
        #expect(model.current?.id == "alert.price.X")
    }
}
