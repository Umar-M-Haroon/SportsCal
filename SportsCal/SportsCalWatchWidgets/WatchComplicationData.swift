//
//  WatchComplicationData.swift
//  SportsCalWatchWidgets
//
//  Where the team and Smart Stack complications get their data. Reads whatever the
//  watch app shares (favorites, the app-group widget snapshot) and otherwise uses the
//  extension's existing fetch, `NetworkHandler.getWidgetScheduleFor` — the same call
//  the schedule complication already makes. No new endpoint or fetch layer.
//
//  Note: on watchOS the watch app and this extension don't share an app group yet,
//  so the app-group reads come back empty until watch-data adds one. Until then the
//  extension falls back to its own standard defaults and to the network.
//

import Foundation
import SportsCalModel
import os

/// A team the extension has seen, kept so the (synchronous) recommendations and the
/// entity query can name teams without a network round trip.
struct KnownTeam: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var shortName: String?
    var sport: String?
}

enum WatchComplicationData {
    static let appGroup = "group.Komodo.SportsCal"
    private static let knownTeamsKey = "complication.knownTeams"
    private static let maxKnownTeams = 80

    /// App group first (once watch-data adds it), then this process's own defaults.
    private static var stores: [UserDefaults] {
        [UserDefaults(suiteName: appGroup), UserDefaults.standard].compactMap { $0 }
    }

    // MARK: Favorites

    struct FavoriteSet: Sendable {
        var ids: Set<String> = []
        /// Lowercased names (the phone syncs favorites to the watch as names).
        var names: Set<String> = []
        var isEmpty: Bool { ids.isEmpty && names.isEmpty }
    }

    /// The followed teams, from the first store that has any. Accepts both shapes the
    /// "Favorites" key takes: the `[String]` of names the phone syncs to the watch, and
    /// the `{ids, legacy, collegeNames}` dictionary `Favorites` writes after migrating.
    static func favorites() -> FavoriteSet {
        for store in stores {
            let raw = store.object(forKey: "Favorites")
            var set = FavoriteSet()
            if let names = raw as? [String] {
                set.names = Set(names.map { $0.lowercased() })
            } else if let dict = raw as? [String: Any] {
                set.ids = Set(dict["ids"] as? [String] ?? [])
                set.names = Set((dict["legacy"] as? [String] ?? []).map { $0.lowercased() })
                let college = dict["collegeNames"] as? [String: String] ?? [:]
                set.names.formUnion(college.values.map { $0.lowercased() })
            }
            if !set.isEmpty { return set }
        }
        return FavoriteSet()
    }

    /// Display names of the followed teams (IDs resolved through the teams cache).
    static func favoriteNames(_ favorites: FavoriteSet = favorites()) -> [String] {
        let manager = TeamsManager.shared
        let fromIDs = favorites.ids.compactMap { manager.team(byID: $0)?.strTeam }
        let known = knownTeams()
        let fromNames = favorites.names.map { lower in
            known.first { $0.name.lowercased() == lower }?.name
                ?? manager.team(byNameOrAlias: lower)?.strTeam
                ?? lower.capitalized
        }
        var seen = Set<String>()
        return (fromIDs + fromNames).filter { seen.insert($0.lowercased()).inserted }.sorted()
    }

    static func isFavorite(_ name: String, in favorites: FavoriteSet) -> Bool {
        if favorites.names.contains(name.lowercased()) { return true }
        if let id = TeamsManager.shared.teamID(forName: name), favorites.ids.contains(id) { return true }
        return false
    }

    static func isFavorite(_ game: Game, in favorites: FavoriteSet) -> Bool {
        guard !game.isIndividualSport else { return false }
        return isFavorite(game.strHomeTeam, in: favorites) || isFavorite(game.strAwayTeam, in: favorites)
    }

    // MARK: Known teams

    static func knownTeams() -> [KnownTeam] {
        guard let data = UserDefaults.standard.data(forKey: knownTeamsKey),
              let teams = try? JSONDecoder().decode([KnownTeam].self, from: data) else { return [] }
        return teams
    }

    /// Remembers teams (newest first, deduped by id) for recommendations and lookups.
    static func remember(_ teams: [KnownTeam]) {
        guard !teams.isEmpty else { return }
        var seen = Set<String>()
        let merged = (teams + knownTeams()).filter { seen.insert($0.id).inserted }.prefix(maxKnownTeams)
        if let data = try? JSONEncoder().encode(Array(merged)) {
            UserDefaults.standard.set(data, forKey: knownTeamsKey)
        }
    }

    /// Teams playing in `games`, as `KnownTeam`s, resolved against `teams` and the cache.
    static func knownTeams(in games: [Game], teams: [Team]) -> [KnownTeam] {
        games.filter { !$0.isIndividualSport }.flatMap { game -> [KnownTeam] in
            [(game.idHomeTeam, game.strHomeTeam, true), (game.idAwayTeam, game.strAwayTeam, false)].compactMap { id, name, home in
                let team = Team.getTeamInfoFrom(teams: teams, teamID: id, teamName: name)
                    ?? TeamsManager.shared.team(byNameOrAlias: name)
                guard let teamID = team?.idTeam ?? id, !teamID.isEmpty, !name.isEmpty else { return nil }
                return KnownTeam(id: teamID, name: team?.strTeam ?? name,
                                 shortName: team?.strTeamShort ?? game.teamCode(home: home),
                                 sport: game.sportType?.rawValue)
            }
        }
    }

    // MARK: Games

    struct Lookup {
        var games: [Game] = []
        var teams: [Team] = []
        var failed = false
    }

    /// Games involving any of `names`: the app-group snapshot when it covers them, else
    /// the widget schedule endpoint (which puts games for these exact names first), else
    /// a stale snapshot. Remembers the teams it sees.
    static func games(involving names: [String], limit: Int = 16) async -> Lookup {
        let wanted = Set(names.map { $0.lowercased() })
        func relevant(_ games: [Game]) -> [Game] {
            guard !wanted.isEmpty else { return games }
            return games.filter { game in
                !game.isIndividualSport && (wanted.contains(game.strHomeTeam.lowercased()) || wanted.contains(game.strAwayTeam.lowercased())
                    || refersToAny(game.strHomeTeam, wanted) || refersToAny(game.strAwayTeam, wanted))
            }
        }

        if let snapshot = WidgetDataStore.readSnapshot() {
            let hits = relevant(snapshot.games)
            if hits.contains(where: { ($0.standardDate ?? .distantPast) > Date() }) {
                remember(knownTeams(in: snapshot.games, teams: snapshot.teams))
                return Lookup(games: hits, teams: snapshot.teams)
            }
        }

        do {
            let result = try await NetworkHandler.getWidgetScheduleFor(sports: [], limit: limit, favorites: names)
            remember(knownTeams(in: result.games, teams: result.teams))
            return Lookup(games: relevant(result.games), teams: result.teams)
        } catch {
            AppLogger.widget.error("[watchComplication] fetch failed: \(error.localizedDescription)")
            if let stale = WidgetDataStore.readSnapshot(allowStale: true) {
                return Lookup(games: relevant(stale.games), teams: stale.teams, failed: true)
            }
            return Lookup(failed: true)
        }
    }

    /// Whether `name` is an alias of a team whose canonical name is in `wanted`.
    private static func refersToAny(_ name: String, _ wanted: Set<String>) -> Bool {
        guard let canonical = TeamsManager.shared.team(byNameOrAlias: name)?.strTeam?.lowercased() else { return false }
        return wanted.contains(canonical)
    }

    /// Upcoming and in-progress games of every followed team.
    static func favoriteGames() async -> (lookup: Lookup, favorites: FavoriteSet) {
        let favorites = favorites()
        let names = favoriteNames(favorites)
        guard !names.isEmpty else { return (Lookup(), favorites) }
        var lookup = await games(involving: names, limit: max(16, names.count * 3))
        lookup.games = lookup.games.filter { isFavorite($0, in: favorites) }
        return (lookup, favorites)
    }
}
