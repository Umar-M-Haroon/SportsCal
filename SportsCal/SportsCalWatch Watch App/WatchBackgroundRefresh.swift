//
//  WatchBackgroundRefresh.swift
//  SportsCalWatch Watch App
//
//  Background refresh scheduling and the watch's network feed.
//
//  watchOS wakes the app for a `WKApplicationRefreshBackgroundTask` (SwiftUI's
//  `.backgroundTask(.appRefresh(_:))`, see `SportsCalWatchApp`). The handler is
//  `WatchViewModel.backgroundRefresh()`; `WatchRefreshPolicy` picks the next date.
//  One small request per refresh (`/watch/snapshot`), finished well inside the task's
//  time budget, so a plain data task does it (no background URLSession needed).
//

import Foundation
import SportsCalModel
import WatchKit
import os

enum WatchBackgroundRefresh {
    /// The `.appRefresh` identifier; watchOS hands it back as the task's `userInfo`.
    static let taskID = "com.scoreline.watch.refresh"

    static func schedule(at date: Date) {
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: date,
            userInfo: taskID as NSString
        ) { error in
            if let error {
                AppLogger.widget.error("[watch] background refresh not scheduled: \(error.localizedDescription)")
            }
        }
    }
}

/// Where the watch's games come from: `/watch/snapshot` (one slim request), falling
/// back to `/widget/schedule` + `/live` on a server that predates it.
enum WatchFeed {
    /// After a 404 from `/watch/snapshot`, the old endpoints are used until this passes,
    /// so an undeployed server costs one extra request every few hours, not every poll.
    private static var snapshotUnavailableUntil: Date?
    private static let retryUnavailableAfter: TimeInterval = 6 * 60 * 60

    private static var snapshotSupported: Bool {
        guard let until = snapshotUnavailableUntil else { return true }
        return Date() >= until
    }

    /// Today ± a couple of days for `sports`, live scores laid over them, plus each
    /// followed team's next game.
    static func fetchSchedule(sports: [SportType], favorites: [String]) async throws -> (games: [Game], teams: [Team]) {
        if snapshotSupported {
            do {
                let response = try await NetworkHandler.getWatchSnapshot(sports: sports, favorites: favorites)
                return (response.games, response.teams)
            } catch is NetworkHandler.WatchSnapshotUnavailable {
                snapshotUnavailableUntil = Date().addingTimeInterval(retryUnavailableAfter)
            }
        }
        return try await NetworkHandler.getWidgetScheduleFor(sports: sports, limit: 30, favorites: favorites)
    }

    /// Games under way, just finished or about to start, for the foreground live poll.
    static func fetchLive(sports: [SportType], favorites: [String]) async throws -> [Game] {
        if snapshotSupported {
            do {
                return try await NetworkHandler.getWatchSnapshot(sports: sports, favorites: favorites, liveOnly: true).games
            } catch is NetworkHandler.WatchSnapshotUnavailable {
                snapshotUnavailableUntil = Date().addingTimeInterval(retryUnavailableAfter)
            }
        }
        let live = try await NetworkHandler.getLiveSnapshot()
        return live.allGamesBySport.flatMap(\.games)
    }

    // MARK: - Teams to follow (set-up on the watch)

    /// Teams the watch can offer to follow for `sport`: everyone in its next games,
    /// grouped by league. One `/widget/schedule` request (stripped games, no badges),
    /// so following works on the watch alone, with no iPhone in reach. Asks for the whole
    /// sport whatever is saved: set-up runs before the sport choices are stored, and an
    /// unsaved `shouldShowNFL` reads false (`nfl=0`, no football teams at all).
    static func teamGroups(for sport: SportType) async throws -> [WatchTeamGroup] {
        let (games, _) = try await NetworkHandler.getWidgetScheduleFor(sports: [sport], limit: 200, everyCompetition: true)
        return WatchTeamGroup.groups(from: games, sport: sport)
    }

    // MARK: - Preferences for the complications

    /// The iPhone-synced preference keys the complications may read.
    static let mirroredKeys: [String] = [
        "shouldShowNBA", "shouldShowSoccer", "shouldShowNHL", "shouldShowMLB", "shouldShowNFL",
        "shouldShowCFB", "shouldShowGolf", "shouldShowTennis", "shouldShowRacing", "shouldShowCricket",
        "favoritesOnlyNBA", "favoritesOnlySoccer", "favoritesOnlyNHL", "favoritesOnlyMLB", "favoritesOnlyNFL",
        "favoritesOnlyGolf", "favoritesOnlyTennis", "favoritesOnlyRacing", "favoritesOnlyCricket",
        "coverageTennis", "coverageGolf", "cfbSelection",
        "Favorites", "FavoritePlayers", "hiddenCompetitions", "shouldShowWorldCup",
        NetworkHandler.visibleMotorsportSeriesKey,
        // Not the Pro flag / accent: `WatchProStatus` writes those to the suite itself.
    ]

    /// Copies the watch app's preferences into the App Group (`WatchDataStore.sharedPreferences`),
    /// where the widget extension can read them: its own `UserDefaults.standard` is a
    /// separate container that WatchConnectivity never fills.
    static func mirrorPreferences(from defaults: UserDefaults = .standard) {
        let shared = WatchDataStore.sharedPreferences
        guard shared !== defaults else { return }
        for key in mirroredKeys {
            if let value = defaults.object(forKey: key) {
                shared.set(value, forKey: key)
            } else {
                shared.removeObject(forKey: key)
            }
        }
    }
}

/// One league's teams in the watch's team picker.
struct WatchTeamGroup: Identifiable, Equatable, Sendable {
    let league: String
    let teams: [String]
    var id: String { league }

    /// The two sides of every team game in `games` of `sport`, deduplicated and sorted,
    /// grouped by league (largest league first, then by name). Placeholders ("TBD") and
    /// individual-sport entries are left out.
    static func groups(from games: [Game], sport: SportType) -> [WatchTeamGroup] {
        var byLeague: [String: Set<String>] = [:]
        for game in games where game.sportType == sport && !game.isIndividualSport {
            let league = game.strLeague.flatMap { $0.isEmpty ? nil : $0 }
                ?? game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))?.leagueName
                ?? sport.watchName
            for name in [game.strHomeTeam, game.strAwayTeam] {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !placeholders.contains(trimmed.lowercased()) else { continue }
                byLeague[league, default: []].insert(trimmed)
            }
        }
        return byLeague
            .map { WatchTeamGroup(league: $0.key, teams: $0.value.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) }
            .sorted { $0.teams.count != $1.teams.count ? $0.teams.count > $1.teams.count : $0.league < $1.league }
    }

    private static let placeholders: Set<String> = ["tbd", "tba", "tbc", "winner", "loser"]
}
