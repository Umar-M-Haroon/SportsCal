//
//  SearchToken.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 2/12/26.
//

import SwiftUI
import SportsCalModel

enum GameDay: String, Hashable {
    case today = "Today"
    case tomorrow = "Tomorrow"
}

enum SearchToken: Identifiable, Hashable {
    case sport(SportType)
    case live
    case favorites
    case team(String)
    case gameDay(GameDay)

    var id: String {
        switch self {
        case .sport(let sport): return "sport-\(sport.rawValue)"
        case .live: return "live"
        case .favorites: return "favorites"
        case .team(let name): return "team-\(name)"
        case .gameDay(let day): return "gameDay-\(day.rawValue)"
        }
    }

    @ViewBuilder
    var label: some View {
        switch self {
        case .sport(let sport):
            Label(sport.displayName, systemImage: sport.systemImage)
                .foregroundColor(sport.color)
        case .live:
            Label("Live", systemImage: "circle.fill")
                .foregroundColor(.red)
        case .favorites:
            Label("Favorites", systemImage: "star.fill")
                .foregroundColor(.yellow)
        case .team(let name):
            Label(name, systemImage: "person.fill")
        case .gameDay(let day):
            Label(day.rawValue, systemImage: "calendar")
        }
    }

    // MARK: - Suggestions

    static func suggestions(
        for searchText: String,
        currentTokens: [SearchToken],
        enabledSports: [SportType],
        favoriteTeams: Set<String>,
        hasLiveEvents: Bool
    ) -> [SearchToken] {
        var results: [SearchToken] = []

        if searchText.isEmpty {
            if hasLiveEvents {
                results.append(.live)
            }
            if !favoriteTeams.isEmpty {
                results.append(.favorites)
            }
            for sport in enabledSports {
                results.append(.sport(sport))
            }
            results.append(.gameDay(.today))
            results.append(.gameDay(.tomorrow))
        } else {
            let query = searchText.lowercased()

            for sport in enabledSports {
                if sport.capitalized.lowercased().contains(query) ||
                   sport.displayName.lowercased().contains(query) ||
                   sport.rawValue.lowercased().contains(query) {
                    results.append(.sport(sport))
                }
            }

            if hasLiveEvents && "live".contains(query) {
                results.append(.live)
            }

            if !favoriteTeams.isEmpty &&
               ("favorites".contains(query) || "starred".contains(query)) {
                results.append(.favorites)
            }

            if "today".contains(query) {
                results.append(.gameDay(.today))
            }
            if "tomorrow".contains(query) {
                results.append(.gameDay(.tomorrow))
            }

            for team in favoriteTeams.sorted() {
                if team.localizedCaseInsensitiveContains(searchText) {
                    results.append(.team(team))
                }
            }
        }

        results.removeAll { currentTokens.contains($0) }
        return results
    }

    // MARK: - Filtering

    static func filter(
        games: [GameWithTeams],
        tokens: [SearchToken],
        searchText: String,
        favorites: Favorites,
        liveGameIDs: Set<String>
    ) -> [GameWithTeams] {
        var result = games

        for token in tokens {
            switch token {
            case .sport(let sport):
                result = result.filter { $0.game.sportType == sport }
            case .live:
                result = result.filter { liveGameIDs.contains($0.game.id) }
            case .favorites:
                result = result.filter { favorites.contains($0.game) }
            case .team(let name):
                result = result.filter { matchesTeam($0, name: name) }
            case .gameDay(let day):
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: Date())
                let targetDate: Date
                switch day {
                case .today:
                    targetDate = today
                case .tomorrow:
                    targetDate = calendar.date(byAdding: .day, value: 1, to: today)!
                }
                let nextDay = calendar.date(byAdding: .day, value: 1, to: targetDate)!
                result = result.filter { gwt in
                    guard let gameDate = gwt.game.standardDate else { return false }
                    return gameDate >= targetDate && gameDate < nextDay
                }
            }
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            result = result.filter { matchesTeam($0, name: trimmed) }
        }

        return result
    }

    private static func matchesTeam(_ gwt: GameWithTeams, name: String) -> Bool {
        let game = gwt.game
        return game.strHomeTeam.localizedCaseInsensitiveContains(name) ||
               game.strAwayTeam.localizedCaseInsensitiveContains(name) ||
               (gwt.homeTeam?.strTeam ?? "").localizedCaseInsensitiveContains(name) ||
               (gwt.awayTeam?.strTeam ?? "").localizedCaseInsensitiveContains(name) ||
               (gwt.homeTeam?.strTeamShort ?? "").localizedCaseInsensitiveContains(name) ||
               (gwt.awayTeam?.strTeamShort ?? "").localizedCaseInsensitiveContains(name) ||
               (gwt.homeTeam?.strAlternate ?? "").localizedCaseInsensitiveContains(name) ||
               (gwt.awayTeam?.strAlternate ?? "").localizedCaseInsensitiveContains(name)
    }
}

// MARK: - Hidden matches

/// Why a game that matches the search isn't in the results.
enum HiddenMatchReason: Hashable {
    /// A favorites-only filter (per sport or per competition) keeps it out.
    case favoritesOnly
    /// Its sport is switched off, or the sport chip narrows to another one.
    case otherSports
    /// The Mac sidebar scope (a team, Live Now…) leaves it out.
    case outsideView
    /// League, competition or coverage settings — or a mix of reasons.
    case filters
}

/// Games that match the search but sit behind the user's filters, so the results can
/// say "3 more matches outside your favorites" instead of dropping them silently.
struct HiddenSearchMatches {
    let games: [GameWithTeams]
    /// The one reason they all share; `.filters` when the reasons differ.
    let reason: HiddenMatchReason

    var count: Int { games.count }
    var isEmpty: Bool { games.isEmpty }

    static let none = HiddenSearchMatches(games: [], reason: .filters)
}

extension SearchToken {
    /// The search matches among `candidates` (every game that day, filters ignored)
    /// that aren't already among `shown`.
    ///
    /// Matching runs first, so the cost per keystroke is the same text match the
    /// results already pay; only the few matches are then checked against `shown`. A
    /// shown live game's schedule copy (different id, same fixture) doesn't count.
    static func hiddenMatches(
        candidates: [GameWithTeams],
        shown: [GameWithTeams],
        tokens: [SearchToken],
        searchText: String,
        favorites: Favorites,
        liveGameIDs: Set<String>,
        reason: (Game) -> HiddenMatchReason
    ) -> HiddenSearchMatches {
        let hasQuery = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasQuery || !tokens.isEmpty, !candidates.isEmpty else { return .none }

        let matched = filter(games: candidates, tokens: tokens, searchText: searchText,
                             favorites: favorites, liveGameIDs: liveGameIDs)
        guard !matched.isEmpty else { return .none }

        var seen = Set(shown.map(\.id))
        let unseen = matched.filter { seen.insert($0.id).inserted }
        guard !unseen.isEmpty else { return .none }
        let copies = LiveFixtureIndex(live: shown.map(\.game), schedule: unseen.map(\.game))
        let hidden = unseen.filter { !copies.contains($0.game) }
        guard !hidden.isEmpty else { return .none }

        let reasons = Set(hidden.map { reason($0.game) })
        let summary = reasons.count == 1 ? reasons.first! : .filters
        return HiddenSearchMatches(games: hidden, reason: summary)
    }
}
