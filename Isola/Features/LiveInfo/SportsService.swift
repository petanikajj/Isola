import Foundation
import Observation

nonisolated struct League: Identifiable, Equatable {
    let path: String      // ESPN "sport/league"
    let name: String
    let symbol: String
    var id: String { path }
}

nonisolated struct Game: Identifiable, Equatable {
    struct Side: Equatable {
        var name: String; var short: String; var score: Int; var shortName = ""

        func isFavorite(_ favorites: [String]) -> Bool {
            favorites.contains { f in
                // Equality, not substring: "LA" must not match "Atlanta".
                let f = f.lowercased()
                return !f.isEmpty && [name, short, shortName].contains { $0.lowercased() == f }
            }
        }
    }
    enum Status: Equatable { case scheduled(Date), live(clock: String), final }

    let id: String
    let league: String     // League.path
    var home: Side
    var away: Side
    var status: Status
    var detail: String

    var isLive: Bool { if case .live = status { true } else { false } }
    var isScheduled: Bool { if case .scheduled = status { true } else { false } }
    var isSoccer: Bool { league.hasPrefix("soccer/") }
    var isBasketball: Bool { league.hasPrefix("basketball/") }

    func involves(_ favorites: [String]) -> Bool {
        home.isFavorite(favorites) || away.isFavorite(favorites)
    }
}

nonisolated struct ScoreEvent: Equatable {
    enum Kind: Equatable { case kickOff, score, fullTime }
    let game: Game
    let kind: Kind
}

@Observable final class SportsService {
    static let leagues: [League] = [
        .init(path: "soccer/eng.1", name: "Premier League", symbol: "soccerball"),
        .init(path: "soccer/esp.1", name: "LaLiga", symbol: "soccerball"),
        .init(path: "soccer/ger.1", name: "Bundesliga", symbol: "soccerball"),
        .init(path: "soccer/ita.1", name: "Serie A", symbol: "soccerball"),
        .init(path: "soccer/fra.1", name: "Ligue 1", symbol: "soccerball"),
        .init(path: "soccer/uefa.champions", name: "Champions League", symbol: "soccerball"),
        .init(path: "soccer/uefa.europa", name: "Europa League", symbol: "soccerball"),
        .init(path: "soccer/cze.1", name: "Czech First League", symbol: "soccerball"),
        .init(path: "soccer/usa.1", name: "MLS", symbol: "soccerball"),
        .init(path: "basketball/nba", name: "NBA", symbol: "basketball.fill"),
        .init(path: "hockey/nhl", name: "NHL", symbol: "hockey.puck.fill"),
        .init(path: "football/nfl", name: "NFL", symbol: "football.fill"),
        .init(path: "baseball/mlb", name: "MLB", symbol: "baseball.fill"),
    ]

    static func league(_ path: String) -> League? { leagues.first { $0.path == path } }

    private(set) var games: [Game] = []
    private(set) var isStale = false
    var selectedLeagues: [String] { preferences.sportsLeagues }
    var favorites: [String] { preferences.favoriteTeams }

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var loopLeagues: [String] = []
    @ObservationIgnored private var loopFavorites: [String] = []
    @ObservationIgnored private var started = false

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    func start() {
        guard !started else { return }
        started = true
        reconfigure()
    }

    // MARK: Polling

    private var isActive: Bool {
        preferences.isEnabled(.liveInfo)
            && (preferences.showsMenuBarItem(.sports)
                || (preferences.alertEnabled(.scoreChange) && !preferences.favoriteTeams.isEmpty))
            && !preferences.sportsLeagues.isEmpty
    }

    private func reconfigure() {
        let leagues = preferences.sportsLeagues
        let favorites = preferences.favoriteTeams
        let active = isActive
        withObservationTracking {
            _ = isActive
            _ = preferences.sportsLeagues
            _ = preferences.favoriteTeams
        } onChange: { [weak self] in
            Task { @MainActor in self?.reconfigure() }
        }
        if !active {
            loop?.cancel(); loop = nil; loopLeagues = []
            games = []   // next start re-baselines silently instead of diffing a stale snapshot
        } else if loop == nil || leagues != loopLeagues || favorites != loopFavorites {
            loop?.cancel()
            if leagues != loopLeagues { games = [] }
            loopLeagues = leagues
            loopFavorites = favorites   // a new favorite may be playing right now: don't sit out the old sleep
            loop = Task { [weak self] in
                var failures = 0
                while !Task.isCancelled {
                    guard let self else { return }
                    failures = await self.refresh(leagues) ? 0 : failures + 1
                    try? await Task.sleep(for: .seconds(self.delay(failures: failures)))
                }
            }
        }
    }

    /// 30 s while a relevant game is live, else 15 min (or until the next kick-off if sooner);
    /// failures back off exponentially up to 15 min.
    private func delay(failures: Int, now: Date = .now) -> TimeInterval {
        if failures > 0 { return min(900, 30 * pow(2, Double(failures - 1))) }
        return Self.delay(for: relevantGames, now: now)
    }

    nonisolated static func delay(for relevant: [Game], now: Date) -> TimeInterval {
        if relevant.contains(where: \.isLive) { return 30 }
        let next = relevant.compactMap { game -> TimeInterval? in
            if case .scheduled(let d) = game.status { return d.timeIntervalSince(now) }
            return nil
        }.filter { $0 > -10_800 }.min() ?? 900   // past its start but not live yet: kick-off is near
        return min(900, max(30, next))
    }

    private var relevantGames: [Game] {
        let favorites = preferences.favoriteTeams
        return favorites.isEmpty ? games : games.filter { $0.involves(favorites) }
    }

    /// Returns false when every league failed (offline); partial failures keep that league's old games.
    private func refresh(_ leagues: [String]) async -> Bool {
        let results = await withTaskGroup(of: (String, [Game]?).self) { group in
            for path in leagues { group.addTask { (path, try? await Self.fetch(path)) } }
            var out: [String: [Game]] = [:]
            for await (path, games) in group { if let games { out[path] = games } }
            return out
        }
        guard !Task.isCancelled, leagues == preferences.sportsLeagues else { return true }
        isStale = results.count < leagues.count
        guard !results.isEmpty else { return false }
        let old = games
        games = leagues.flatMap { path in results[path] ?? old.filter { $0.league == path } }
        if old.isEmpty == false, preferences.isEnabled(.liveInfo), preferences.alertEnabled(.scoreChange) {
            for event in Self.events(old: old, new: games, favorites: preferences.favoriteTeams) { post(event) }
        }
        return true
    }

    nonisolated private static func fetch(_ path: String) async throws -> [Game] {
        let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard")!
        return try parse(data: try await HTTP.get(url), league: path)
    }

    // MARK: Alerts

    private func post(_ event: ScoreEvent) {
        let g = event.game
        let subtitle = switch event.kind {
        case .kickOff: "Kick-off"
        case .fullTime: "Full time"
        case .score:
            if case .live(let clock) = g.status { "\(g.isSoccer ? "Goal" : "Score") · \(clock)" }
            else { g.isSoccer ? "Goal" : "Score" }
        }
        let mark = switch event.kind {
        case .kickOff: "play.fill"
        case .fullTime: "flag.checkered"
        case .score: "plus.circle.fill"
        }
        model.post(IslandActivity(
            id: "alert.score.\(g.id)", priority: 35, duration: 6,
            kind: .message(symbol: Self.league(g.league)?.symbol ?? "sportscourt",
                           title: "\(g.home.name) \(g.home.score) – \(g.away.score) \(g.away.name)",
                           subtitle: subtitle),
            tint: .green, mark: .symbol(mark)))
    }

    // MARK: Label

    func label(for kind: MenuBarItemKind) -> MenuBarLabel? {
        guard kind == .sports else { return nil }
        guard !preferences.sportsLeagues.isEmpty else { return MenuBarLabel(symbol: "sportscourt", text: "Pick league") }
        let relevant = relevantGames
        func symbol(_ g: Game) -> String { Self.league(g.league)?.symbol ?? "sportscourt" }
        if let g = relevant.first(where: \.isLive) {
            return MenuBarLabel(symbol: symbol(g), text: "\(g.home.short) \(g.home.score)–\(g.away.score) \(g.away.short)")
        }
        let upcoming = relevant.compactMap { g -> (Game, Date)? in
            if case .scheduled(let d) = g.status, d > .now { return (g, d) }
            return nil
        }.min { $0.1 < $1.1 }
        if let (g, date) = upcoming {
            return MenuBarLabel(symbol: symbol(g), text: Self.timeFormatter.string(from: date))
        }
        return MenuBarLabel(symbol: "sportscourt", text: "No games")
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    // MARK: Pure logic

    nonisolated private struct Scoreboard: Decodable {
        var events: [Maybe]?
        /// One event with missing fields must not cost the whole league.
        struct Maybe: Decodable {
            var event: Event?
            init(from decoder: any Decoder) throws { event = try? Event(from: decoder) }
        }
        struct Event: Decodable {
            var id: String
            var date: String
            var competitions: [Competition]
            var status: Status
        }
        struct Competition: Decodable { var competitors: [Competitor] }
        struct Competitor: Decodable {
            var homeAway: String
            var score: String?
            var team: Team
        }
        struct Team: Decodable { var displayName: String; var shortDisplayName: String?; var abbreviation: String? }
        struct Status: Decodable { var type: Kind }
        struct Kind: Decodable { var name: String?; var state: String; var detail: String?; var shortDetail: String? }
    }

    /// ESPN dates look like "2026-11-26T17:45Z" (no seconds), which ISO8601DateFormatter rejects.
    nonisolated private static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        return f.date(from: s) ?? f.date(from: s.replacingOccurrences(of: "Z", with: ":00Z"))
    }

    nonisolated static func parse(data: Data, league: String) throws -> [Game] {
        let board = try JSONDecoder().decode(Scoreboard.self, from: data)
        return (board.events ?? []).compactMap(\.event).compactMap { e in
            guard let c = e.competitions.first,
                  let home = c.competitors.first(where: { $0.homeAway == "home" }),
                  let away = c.competitors.first(where: { $0.homeAway == "away" }),
                  let start = date(e.date) else { return nil }
            let type = e.status.type
            if ["STATUS_POSTPONED", "STATUS_CANCELED"].contains(type.name) { return nil }
            let status: Game.Status = switch type.state {
            case "in": .live(clock: type.shortDetail ?? type.detail ?? "Live")
            case "post": .final
            default: .scheduled(start)
            }
            func side(_ c: Scoreboard.Competitor) -> Game.Side {
                Game.Side(name: c.team.displayName,
                          short: c.team.abbreviation ?? c.team.shortDisplayName ?? c.team.displayName,
                          score: Int(c.score ?? "") ?? 0, shortName: c.team.shortDisplayName ?? "")
            }
            return Game(id: e.id, league: league, home: side(home), away: side(away),
                        status: status, detail: type.detail ?? "")
        }
    }

    /// Kick-off, score changes and full time for favorite games already known in `old`
    /// (a game first seen mid-way through is not announced).
    nonisolated static func events(old: [Game], new: [Game], favorites: [String]) -> [ScoreEvent] {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return new.flatMap { g -> [ScoreEvent] in
            guard g.involves(favorites), let o = before[g.id] else { return [] }
            var out: [ScoreEvent] = []
            if o.isScheduled, g.isLive {   // scheduled -> final skips kick-off, only full time is announced
                out.append(ScoreEvent(game: g, kind: .kickOff))
            }
            // The favorite's own goals only (not conceded or taken back ones), and no alert per basket.
            let scored = [(o.home, g.home), (o.away, g.away)].contains { $1.score > $0.score && $1.isFavorite(favorites) }
            if o.isLive, g.status != .final, scored, !g.isBasketball {
                out.append(ScoreEvent(game: g, kind: .score))
            }
            if g.status == .final, o.status != .final { out.append(ScoreEvent(game: g, kind: .fullTime)) }
            return out
        }
    }
}
