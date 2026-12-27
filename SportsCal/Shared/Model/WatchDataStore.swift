//
//  WatchDataStore.swift
//  SportsCal
//
//  The Apple Watch's shared cache: the last games the watch app fetched (foreground
//  poll or background refresh), written to the watch's App Group container so the
//  watch complications (SportsCalWatchWidgets) read them instead of fetching.
//
//  Compiled into the watch app (writer) and the watch widget extension (reader).
//  The container is the watch's own: App Groups don't cross devices, so this never
//  meets the iPhone's `WidgetDataStore` file.
//
//  Games are already filtered for display by the watch app (sports, hidden
//  competitions, favourites-only, tennis/golf coverage) and slimmed by the server.
//

import Foundation
import SportsCalModel

nonisolated enum WatchDataStore {
    static let appGroup = "group.Komodo.SportsCal"
    static let fileName = "watch-snapshot.json"
    /// `WidgetDataStore`'s file name: the same bytes are written there too, so code that
    /// reads `WidgetDataStore.readSnapshot()` (shared with the iPhone widgets) finds the
    /// watch's games. `WidgetSnapshot` decodes it, ignoring the extra keys.
    static let widgetSnapshotFileName = "widget-snapshot.json"

    /// Widget kinds the watch app reloads / re-ranks after a visible change. Strings so
    /// this file doesn't depend on the complications' types.
    static let complicationKinds = ["SportsCalWatchWidget", "SportsCalWatchSmartStack", "SportsCalWatchTeamWidget"]
    /// Kinds whose Smart Stack relevance is recomputed after a visible change.
    static let relevanceKinds = ["SportsCalWatchSmartStack", "SportsCalWatchTeamWidget"]

    /// iPhone-synced Pro flag the watch app mirrors into `sharedPreferences`.
    static let isProKey = "watch.isPro"

    /// What the watch app last fetched.
    struct Snapshot: Codable, Sendable {
        /// The watch's games: today ± a couple of days plus followed teams' next games.
        var games: [Game]
        var teams: [Team]
        /// When the games were fetched.
        var updatedAt: Date
        /// The team names the watch follows (mirrored from the iPhone).
        var favorites: [String]
        /// When the watch app has asked watchOS to refresh next (a hint for timelines).
        var nextRefresh: Date?
    }

    /// Older than this, readers should treat live state as unknown (see `WatchGameLogic.staleAfter`).
    static let staleAfter: TimeInterval = 2 * 60 * 60

    /// The App Group container, or nil when the entitlement is missing (then the file
    /// lives in the app's own Caches and only the app sees it).
    static var sharedContainerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var fileURL: URL? {
        let base = sharedContainerURL
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent(fileName)
    }

    /// Preferences both watch processes can read. The watch app mirrors what the iPhone
    /// syncs into here (`WatchFeed.mirrorPreferences`); its own copy stays in `.standard`.
    static var sharedPreferences: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    // MARK: - Read

    /// The cached snapshot, or nil if there is none (or it's older than `maxAge`).
    static func read(maxAge: TimeInterval? = nil, now: Date = Date()) -> Snapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        if let maxAge, now.timeIntervalSince(snapshot.updatedAt) > maxAge { return nil }
        return snapshot
    }

    // MARK: - Write

    /// Writes `snapshot` and returns whether anything a complication shows changed
    /// since the last write (so the caller reloads timelines only then).
    @discardableResult
    static func write(_ snapshot: Snapshot) -> Bool {
        let previous = read()
        guard let url = fileURL, let data = try? JSONEncoder().encode(snapshot) else { return false }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return false
        }
        if let widgetURL = sharedContainerURL?.appendingPathComponent(widgetSnapshotFileName) {
            try? data.write(to: widgetURL, options: .atomic)
        }
        guard let previous else { return true }
        return previous.favorites.sorted() != snapshot.favorites.sorted()
            || displayChanged(old: previous.games, new: snapshot.games)
    }

    // MARK: - Change detection (pure)

    /// The fields of a game a complication or the watch list shows, as one line.
    static func displayLine(_ game: Game) -> String {
        var parts: [String] = []
        parts.reserveCapacity(10)
        parts.append(game.idEvent ?? "\(game.strHomeTeam)|\(game.strAwayTeam)")
        parts.append(game.strHomeTeam)
        parts.append(game.strAwayTeam)
        parts.append(game.strTimestamp ?? "")
        parts.append(game.strStatus ?? "")
        parts.append(game.strProgress ?? "")
        parts.append(game.intHomeScore ?? "")
        parts.append(game.intAwayScore ?? "")
        parts.append(game.isCompleted == true ? "done" : "")
        parts.append(game.leaderboardEntries?.prefix(3).map { "\($0.name)=\($0.score ?? "")" }.joined(separator: ",") ?? "")
        return parts.joined(separator: "|")
    }

    /// Whether the two game lists differ in anything shown (order-insensitive).
    static func displayChanged(old: [Game], new: [Game]) -> Bool {
        old.map(displayLine).sorted() != new.map(displayLine).sorted()
    }
}

/// The URL a watch complication opens the app with, so the app can count the tap
/// (`complication_tapped`). Attach with `.widgetURL(WatchDeepLink.complication(family:))`;
/// the app reads it in `onOpenURL`.
nonisolated enum WatchDeepLink {
    static let scheme = "scoreline-watch"

    /// `family`: circular, rectangular, inline or corner (the server allow-lists these).
    static func complication(family: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "complication"
        components.queryItems = [URLQueryItem(name: "family", value: family)]
        return components.url!
    }

    /// The family a complication URL carries ("unknown" if none), or nil for other URLs.
    static func complicationFamily(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "complication" else { return nil }
        let family = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "family" }?.value
        return family ?? "unknown"
    }
}
