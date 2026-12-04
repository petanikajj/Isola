import SwiftUI

struct SportsPopover: View {
    @Environment(SportsService.self) private var service

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if sections.isEmpty {
                Text(service.selectedLeagues.isEmpty
                     ? "Pick leagues and teams in Settings → Menu Bar"
                     : "No games today")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 12)
            }
            ForEach(sections, id: \.league.path) { section in
                VStack(alignment: .leading, spacing: 4) {
                    Label(section.league.name, systemImage: section.league.symbol)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(section.games) { GameRow(game: $0, favorite: $0.involves(service.favorites)) }
                }
            }
            if service.isStale {
                Text("Offline · showing last data").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    /// Leagues in the user's order; within a league favorites first, then live, then by kick-off.
    private var sections: [(league: League, games: [Game])] {
        let favorites = service.favorites
        return service.selectedLeagues.compactMap { path in
            guard let league = SportsService.league(path) else { return nil }
            let games = service.games.filter { $0.league == path }.sorted { a, b in
                let ka = (a.involves(favorites) ? 0 : 1, a.isLive ? 0 : 1, a.sortDate)
                let kb = (b.involves(favorites) ? 0 : 1, b.isLive ? 0 : 1, b.sortDate)
                return ka < kb
            }
            return games.isEmpty ? nil : (league, games)
        }
    }
}

private extension Game {
    var sortDate: Date { if case .scheduled(let d) = status { d } else { .distantPast } }
}

private struct GameRow: View {
    let game: Game
    let favorite: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 2) { team(game.home); team(game.away) }
            status.frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(favorite ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
    }

    private func team(_ side: Game.Side) -> some View {
        HStack {
            Text(side.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            if case .scheduled = game.status {} else {
                Text("\(side.score)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch game.status {
        case .scheduled(let date):
            let time = Date.FormatStyle.dateTime.hour().minute()
            Text(date, format: Calendar.current.isDateInToday(date) ? time : time.weekday(.abbreviated))
                .font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.secondary)
        case .live(let clock):
            HStack(spacing: 4) {
                Circle().fill(.red).frame(width: 6, height: 6)
                Text(clock).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.red)
                    .lineLimit(2).multilineTextAlignment(.trailing)
            }
        case .final:
            Text(game.detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
