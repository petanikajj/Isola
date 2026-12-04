import Testing
import Foundation
@testable import Isola

struct SportsTests {
    /// Minimal ESPN scoreboard shaped like the real payload (captured fields only).
    private func board(_ events: String) -> Data { Data(#"{"events":[\#(events)]}"#.utf8) }

    private func event(_ id: String, state: String, name: String = "STATUS_X", detail: String, short: String? = nil,
                       date: String = "2026-11-27T20:00Z",
                       home: (String, String, String), away: (String, String, String)) -> String {
        #"""
        {"id":"\#(id)","date":"\#(date)","status":{"type":{"name":"\#(name)","state":"\#(state)","detail":"\#(detail)","shortDetail":"\#(short ?? detail)"}},
         "competitions":[{"competitors":[
           {"homeAway":"home","score":"\#(home.2)","team":{"displayName":"\#(home.0)","abbreviation":"\#(home.1)"}},
           {"homeAway":"away","score":"\#(away.2)","team":{"displayName":"\#(away.0)","abbreviation":"\#(away.1)"}}]}]}
        """#
    }

    @Test func parsesStatesAndScores() throws {
        let data = board([
            event("1", state: "in", detail: "2:04 - OT", home: ("Nashville Predators", "NSH", "5"), away: ("Utah Mammoth", "UTA", "5")),
            event("2", state: "pre", detail: "Fri, November 27th at 4:00 PM EST", home: ("Minnesota Wild", "MIN", "0"), away: ("Colorado Avalanche", "COL", "0")),
            event("3", state: "post", detail: "Final", home: ("Boston Bruins", "BOS", "1"), away: ("Toronto Maple Leafs", "TOR", "3")),
            event("4", state: "pre", name: "STATUS_POSTPONED", detail: "Postponed", home: ("A", "A", "0"), away: ("B", "B", "0")),
        ].joined(separator: ","))
        let games = try SportsService.parse(data: data, league: "hockey/nhl")
        #expect(games.map(\.id) == ["1", "2", "3"])
        #expect(games[0].status == .live(clock: "2:04 - OT"))
        #expect(games[0].home.short == "NSH" && games[0].home.score == 5)
        #expect(games[1].status == .scheduled(Date(timeIntervalSince1970: 1_795_809_600)))
        #expect(games[2].status == .final && games[2].away.score == 3 && games[2].detail == "Final")
    }

    @Test func emptyBoard() throws {
        #expect(try SportsService.parse(data: Data(#"{"leagues":[]}"#.utf8), league: "soccer/cze.1").isEmpty)
    }

    private func game(_ id: String, _ status: Game.Status, _ h: Int, _ a: Int, league: String = "soccer/eng.1") -> Game {
        Game(id: id, league: league, home: .init(name: "Sparta Prague", short: "SPA", score: h),
             away: .init(name: "Slavia Prague", short: "SLA", score: a), status: status, detail: "")
    }

    @Test func favoriteMatching() {
        let g = game("1", .final, 0, 0)
        #expect(g.involves(["sparta prague"]) && g.involves(["SLA"]) && g.involves([" x", "SLAVIA PRAGUE"]))
        // Equality only: no substring matches.
        #expect(!g.involves(["sparta"]) && !g.involves(["SL"]) && !g.involves(["Prague"]))
        #expect(!g.involves(["Arsenal"]) && !g.involves([]) && !g.involves([""]))
        var named = g
        named.home.shortName = "Sparta"
        #expect(named.involves(["sparta"]))
    }

    @Test func scoreEvents() {
        let soon = Date.now.addingTimeInterval(60)
        let fav = ["Sparta Prague"]
        let sched = game("1", .scheduled(soon), 0, 0)
        let live0 = game("1", .live(clock: "1'"), 0, 0)
        let live1 = game("1", .live(clock: "67'"), 1, 0)
        let done = game("1", .final, 1, 0)

        #expect(SportsService.events(old: [sched], new: [live0], favorites: fav).map(\.kind) == [.kickOff])
        #expect(SportsService.events(old: [live0], new: [live1], favorites: fav).map(\.kind) == [.score])
        #expect(SportsService.events(old: [live1], new: [live1], favorites: fav).isEmpty)
        #expect(SportsService.events(old: [live1], new: [done], favorites: fav).map(\.kind) == [.fullTime])
        #expect(SportsService.events(old: [live0], new: [done], favorites: fav).map(\.kind) == [.fullTime])   // final score is in the full-time alert
        // Scheduled straight to final: full time only, no kick-off.
        #expect(SportsService.events(old: [sched], new: [done], favorites: fav).map(\.kind) == [.fullTime])
        #expect(SportsService.events(old: [done], new: [done], favorites: fav).isEmpty)
        // Not a favorite, no favorites chosen, or first seen mid-game: silent.
        #expect(SportsService.events(old: [live0], new: [live1], favorites: ["Arsenal"]).isEmpty)
        #expect(SportsService.events(old: [live0], new: [live1], favorites: []).isEmpty)
        #expect(SportsService.events(old: [], new: [live1], favorites: fav).isEmpty)
    }

    @Test func onlyTheFavoritesOwnScoreAlerts() {
        func events(_ from: (Int, Int), _ to: (Int, Int), league: String = "soccer/eng.1") -> [ScoreEvent] {
            SportsService.events(old: [game("1", .live(clock: "5'"), from.0, from.1, league: league)],
                                 new: [game("1", .live(clock: "6'"), to.0, to.1, league: league)], favorites: ["Sparta Prague"])
        }
        #expect(events((0, 0), (1, 0)).map(\.kind) == [.score])
        #expect(events((0, 0), (0, 1)).isEmpty)   // conceded
        #expect(events((1, 0), (0, 0)).isEmpty)   // taken back
        #expect(events((0, 0), (2, 0), league: "basketball/nba").isEmpty)
    }

    @Test func pollsSoonAroundKickOff() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func delay(_ start: TimeInterval) -> TimeInterval {
            SportsService.delay(for: [game("1", .scheduled(now + start), 0, 0)], now: now)
        }
        #expect(delay(-1) == 30)      // the start has passed, ESPN still says scheduled
        #expect(delay(300) == 300)
        #expect(delay(5000) == 900)
        #expect(delay(-4 * 3600) == 900)
    }

    @Test func aBrokenEventKeepsTheRest() throws {
        let good = event("1", state: "pre", detail: "", home: ("A", "A", "0"), away: ("B", "B", "0"))
        let bad = good.replacingOccurrences(of: #""displayName":"B""#, with: #""displayName":null"#)
        let games = try SportsService.parse(data: board([bad, good, #"{"id":"3"}"#].joined(separator: ",")), league: "x")
        #expect(games.map(\.id) == ["1"])
    }

    @Test func leaguesAreUnique() {
        #expect(Set(SportsService.leagues.map(\.path)).count == SportsService.leagues.count)
    }
}
