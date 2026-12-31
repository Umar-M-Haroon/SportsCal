//
//  GameViewModel.swift
//  SportsCal
//
//  Created by Umar Haroon on 8/13/22.
//

import Foundation
import SwiftUI
import SportsCalModel
import OrderedCollections
import Network
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
import Sentry
import os
#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(WidgetKit) && !WIDGET_EXTENSION
import WidgetKit
#endif

// MARK: - GameWithTeams
// Pre-computed game with team data to avoid expensive lookups during rendering
public struct GameWithTeams: Identifiable, Hashable {
    public var id: String { game.id }
    public let game: Game
    public let homeTeam: Team?
    public let awayTeam: Team?
}

// MARK: - GameDateSection
// Identifiable wrapper for date-grouped game sections (fixes ForEach index crash)
public struct GameDateSection: Identifiable {
    public var id: DateComponents { date }
    public let date: DateComponents
    public let games: [GameWithTeams]
}

@MainActor
@Observable
public class GameViewModel: NSObject {

    // Performance: Limit the number of games displayed at once
    // Users can adjust date filters to see different time windows
    static let maxDisplayedGames = 500

    // MARK: - Disk-cache schema version
    /// Bump when Game, LiveScore, or any cached Codable shape changes so previously
    /// persisted `games.cache` / `teams.cache` / `live.cache` files are invalidated
    /// instead of out-voting freshly parsed responses.
    nonisolated static let cacheSchemaVersion = 3

    /// Versioned base name for `Cache.saveToDisk(with:)` — no `.cache` suffix (it appends).
    /// `nonisolated` so background-task helpers (which run outside the main actor)
    /// can build cache paths without hopping actors.
    nonisolated static func cacheStem(base: String) -> String {
        "\(base)-v\(cacheSchemaVersion)"
    }

    /// Full filename including extension, used when reading directly or purging.
    nonisolated static func cacheFilename(base: String) -> String {
        "\(cacheStem(base: base)).cache"
    }

    /// Snapshot of bundled baseline assets used when no on-disk cache exists yet.
    /// Either side may be nil; callers handle each independently.
    /// `@unchecked`: plain value data (SportsCalModel's types aren't annotated
    /// `Sendable` yet) handed once from the detached cache reader to main.
    struct BundledBaseline: @unchecked Sendable {
        let liveScore: LiveScore?
        let teams: [Team]?
    }

    /// Loads bundled baseline JSON resources, if present in the app bundle. Both
    /// `baseline-schedule.json` and `baseline-teams.json` are optional — first-launch
    /// experience improves whenever a release ships with these resources baked in.
    /// Generate fresh files at release-cut time via Scripts/refresh-baseline.sh.
    nonisolated static func loadBundledBaselineSnapshot() -> BundledBaseline? {
        let bundle = Bundle.main
        var liveScore: LiveScore?
        var teams: [Team]?
        if let url = bundle.url(forResource: "baseline-schedule", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            liveScore = try? NetworkHandler.sharedDecoder.decode(LiveScore.self, from: data)
        }
        if let url = bundle.url(forResource: "baseline-teams", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            teams = try? NetworkHandler.sharedDecoder.decode([Team].self, from: data)
        }
        if liveScore == nil && teams == nil { return nil }
        return BundledBaseline(liveScore: liveScore, teams: teams)
    }

    /// Background-task-safe schedule + teams refresh. Hits the same endpoints the
    /// foreground path uses, persists fresh `LiveScore` and `[Team]` snapshots to
    /// the on-disk caches, and never touches `@Observable` state — so it's safe to
    /// invoke from a `.backgroundTask(.appRefresh:)` handler where no view-model
    /// instance is alive.
    ///
    /// On the next foreground launch, `init` reads these files at line ~556 and the
    /// user sees today's schedule on the first frame, even after the app sat closed
    /// for hours or days.
    nonisolated static func refreshCachesInBackground() async {
        do {
            // Per-sport slices first; `/schedules` only when the server predates them.
            if try await refreshSlicesInBackground() {
                let teams = Cache<String, [Team]>()
                teams.insert(try await NetworkHandler.getTeams(), for: "teams")
                try teams.saveToDisk(with: cacheStem(base: "teams"))
                AppLogger.networking.info("Background refresh: persisted teams + schedule slices")
                return
            }
            // Revalidate against the snapshot already on disk: a 304 means it is still
            // current and there is nothing to download or rewrite. Only send the ETag
            // when that file actually exists, so a 304 can't leave us with no cache.
            let scheduleURL = NetworkHandler.scheduleURL()
            let gamesFileExists = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                .map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(cacheFilename(base: "games")).path) } ?? false
            if !gamesFileExists { ScheduleETagStore.clear() }
            let etag = gamesFileExists ? ScheduleETagStore.etag(for: scheduleURL) : nil
            async let scheduleTask = NetworkHandler.fetchSchedule(url: scheduleURL, ifNoneMatch: etag)
            async let teamsTask = NetworkHandler.getTeams()
            let (scheduleResult, fetchedTeams) = try await (scheduleTask, teamsTask)

            if case .fresh(let snapshot, let newETag) = scheduleResult {
                // Clear first, set after the atomic write: the ETag must never describe
                // a snapshot that isn't the one on disk.
                ScheduleETagStore.clear()
                let games = Cache<String, LiveScore>()
                games.insert(snapshot, for: "games")
                try games.saveToDisk(with: cacheStem(base: "games"))
                ScheduleETagStore.store(newETag, for: scheduleURL)
                await MainActor.run { backgroundSnapshot = snapshot }
            }

            let teams = Cache<String, [Team]>()
            teams.insert(fetchedTeams, for: "teams")
            try teams.saveToDisk(with: cacheStem(base: "teams"))

            AppLogger.networking.info("Background refresh: persisted \(fetchedTeams.count) teams + schedule snapshot")
        } catch {
            AppLogger.networking.error("Background refresh failed: \(error.localizedDescription)")
        }
    }

    /// The slice half of `refreshCachesInBackground`. False when the server has no slice
    /// endpoint, so the caller falls back to `/schedules`.
    nonisolated private static func refreshSlicesInBackground() async throws -> Bool {
        let cached: LiveScore? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent(cacheFilename(base: "games")) }
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? NetworkHandler.sharedDecoder.decode(Cache<String, LiveScore>.self, from: $0) }?
            .staleValue(for: "games")?.value
        if cached == nil { SliceETagStore.clear() }
        guard let outcome = try await ScheduleSliceSync.refresh(wanted: ScheduleSliceSync.currentWantedKeys(), cached: cached) else {
            return false
        }
        guard outcome.changed else { return true }
        SliceETagStore.clear()
        ScheduleETagStore.clear()
        let games = Cache<String, LiveScore>()
        games.insert(outcome.snapshot, for: "games")
        try games.saveToDisk(with: cacheStem(base: "games"))
        SliceETagStore.store(outcome.etags, base: NetworkHandler.baseURL())
        await MainActor.run { backgroundSnapshot = outcome.snapshot }
        return true
    }

    /// A schedule the background refresh wrote to disk while the app was suspended.
    /// The stored ETags now describe it, not the older snapshot still in memory, so
    /// revalidating would get a 304 and keep the old games on screen until a pull to
    /// refresh. The next fetch adopts it first (see `adoptBackgroundSnapshot`).
    static var backgroundSnapshot: LiveScore?

    /// Puts a background-refreshed schedule in memory and on screen, so the validators
    /// the next fetch sends match what is actually displayed.
    private func adoptBackgroundSnapshot() async {
        guard let snapshot = Self.backgroundSnapshot else { return }
        Self.backgroundSnapshot = nil
        gameCache?.insert(snapshot, for: "games")
        await applySnapshotIncrementally(snapshot)
        isShowingStaleCache = false
    }

    nonisolated static func purgeLegacyCacheFiles() {
        let fm = FileManager.default
        guard let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let currentFilenames: Set<String> = ["games", "teams", "live", "launch-board"]
            .map { cacheFilename(base: $0) }
            .reduce(into: []) { $0.insert($1) }
        if let contents = try? fm.contentsOfDirectory(atPath: dir.path) {
            for name in contents where name.hasSuffix(".cache") && !currentFilenames.contains(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    /// Test hook: when true, skip network fetches and websocket setup at init.
    /// Used by snapshot tests to keep fixture data intact.
    static var isSnapshotTesting: Bool = false

    var appStorage: UserDefaultStorage
    var engagementTracker: EngagementTracker?
    // The schedule collections observe by hand. `@Observable` now compares old and
    // new values before notifying, and for these that is an element-by-element walk
    // of thousands of games on every live tick (the bulk of the Mac's idle main-thread
    // time). Any write here is a real change, so notify unconditionally, as the macro
    // used to.
    var totalGames: [Game]? {
        get {
            access(keyPath: \.totalGames)
            return _totalGamesStorage
        }
        set {
            withMutation(keyPath: \.totalGames) { _totalGamesStorage = newValue }
        }
        _modify {
            access(keyPath: \.totalGames)
            _$observationRegistrar.willSet(self, keyPath: \.totalGames)
            defer { _$observationRegistrar.didSet(self, keyPath: \.totalGames) }
            yield &_totalGamesStorage
        }
    }
    @ObservationIgnored private var _totalGamesStorage: [Game]? = nil
    var filteredGames: [Game]? {
        get {
            access(keyPath: \.filteredGames)
            return _filteredGamesStorage
        }
        set {
            withMutation(keyPath: \.filteredGames) { _filteredGamesStorage = newValue }
        }
        _modify {
            access(keyPath: \.filteredGames)
            _$observationRegistrar.willSet(self, keyPath: \.filteredGames)
            defer { _$observationRegistrar.didSet(self, keyPath: \.filteredGames) }
            yield &_filteredGamesStorage
        }
    }
    @ObservationIgnored private var _filteredGamesStorage: [Game]? = nil
    /// Backing cache for `calendarGames`. Invalidated (set nil) at the single
    /// `filterSports` chokepoint whenever the calendar source set can change.
    @ObservationIgnored private var _calendarGamesCache: [Game]?
    /// All games for the Calendar/Browse tabs (every sport, minus hidden soccer
    /// competitions), sorted by date. Built lazily on first access and memoized:
    /// the Calendar tab is usually not on screen at launch, so eagerly sorting
    /// ~45k games on every `filterSports` was pure waste (a dominant -Onone launch
    /// cost). Reading `totalGames` / `hiddenCompetitions` here keeps SwiftUI
    /// observation wired so the calendar repaints when the source actually changes.
    var calendarGames: [Game]? {
        guard let total = totalGames else { return nil }
        if let cached = _calendarGamesCache { return cached }
        let hiddenCompetitions = GameFilterContext(appStorage: appStorage).hiddenCompetitions
        let built = total.filter { game in
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague), league.isSoccer || league.isRacing || league.isCricket else { return true }
            return !hiddenCompetitions.contains(league.leagueName)
        }.sorted { ($0.standardDate ?? .now) < ($1.standardDate ?? .now) }
        _calendarGamesCache = built
        return built
    }
    /// Backing memo for `nextGame(forTeamID:)`, invalidated alongside `_calendarGamesCache`.
    @ObservationIgnored private var _nextGameByTeamID: (builtAt: Date, games: [String: Game])?
    /// A game counts as "next" until this long after kickoff, so one in progress still shows.
    private static let nextGameGrace: TimeInterval = 4 * 60 * 60

    /// The soonest game for a team that kicked off no more than `nextGameGrace` ago.
    /// The Mac sidebar asks this once per followed team on every render; scanning all of
    /// `totalGames` per row, per render, was a main-thread hang on every live tick. One
    /// pass indexes every team instead. Reading `totalGames` keeps observation wired.
    func nextGame(forTeamID id: String) -> Game? {
        guard let total = totalGames else { return nil }
        let now = Date()
        // Data changes drop the memo, but the grace window slides with the clock even
        // when nothing changes, so it also expires on its own after a few minutes.
        if let cached = _nextGameByTeamID, now.timeIntervalSince(cached.builtAt) < 5 * 60 {
            return cached.games[id]
        }
        let cutoff = now.addingTimeInterval(-Self.nextGameGrace)
        var best: [String: Game] = [:]
        for game in total {
            guard let date = game.standardDate, date >= cutoff else { continue }
            for teamID in [game.idHomeTeam, game.idAwayTeam].compactMap({ $0 }) where !teamID.isEmpty {
                if let current = best[teamID]?.standardDate, current <= date { continue }
                best[teamID] = game
            }
        }
        _nextGameByTeamID = (now, best)
        return best[id]
    }
    var teamString: String? = ""
    var favoriteGames: [Game]?
    var favoriteGamesWithTeams: [GameWithTeams] = []
    var sortedGames: Array<(key: DateComponents, value: Array<Game>)> = []
    var sortedGamesWithTeams: [GameDateSection] = []
    var networkState: NetworkState = .loading
    /// True while the device has no network path. Drives the offline banner / empty-state.
    var isOffline: Bool = false
    /// Timestamp of the last fully-successful fetch, for the "showing data from …" label.
    var lastSuccessfulFetch: Date?
    /// True while the schedule on screen came from a disk cache older than its 12h
    /// lifetime (launch after a long gap). Cleared by the next successful schedule
    /// fetch or 304 revalidation. `lastSuccessfulFetch` carries the cache's age.
    var isShowingStaleCache: Bool = false
    /// True when we're showing cached data because the live feed is unreachable:
    /// we have games AND we're either offline, the last fetch failed, or we're on an
    /// expired cache with no refresh in flight to replace it.
    var showsStaleBanner: Bool {
        (isOffline || networkState == .failed || (isShowingStaleCache && !isFetching))
            && (totalGames?.isEmpty == false)
    }
    /// True when offline with no cached games — a full-screen placeholder reads
    /// better than an empty list.
    var showsOfflinePlaceholder: Bool {
        isOffline && (totalGames?.isEmpty ?? true)
    }
    var currentLiveInfo: LiveScore?
    /// `contentSignature` of whatever is in `currentLiveInfo`, so the live socket can
    /// tell "nothing I display changed" without a deep equality walk over the snapshot.
    @ObservationIgnored private var currentLiveSignature: Int?
    var currentlyLiveSports: [SportType] = []
    var liveGameCountsBySport: [SportType: Int] = [:]
    var liveEventsWithTeams: [GameWithTeams] = []
    var todayGames: [Game] = []
    var todayGamesWithTeams: [GameWithTeams] = []
    var todayFavoriteGamesWithTeams: [GameWithTeams] = []
    var todayOtherGamesBySport: [SportType: [GameWithTeams]] = [:]
    var todayAllGamesBySport: [SportType: [GameWithTeams]] = [:]
    var f1Standings: F1Standings?
    var worldCup: WorldCupEnrichment?

    var favorites: Favorites
    var teams: [Team] = []
    var teamsDict: [String? : [Team]] = [:]
    var teamsDictName: [String? : [Team]] = [:]
    // Optimized O(1) lookup caches - maps team ID directly to Team (not array)
    var teamByID: [String: Team] = [:]
    var teamByName: [String: Team] = [:]
    var restartTimer: Timer?
    var gamesDict: [SportType: [Game]] {
        get {
            access(keyPath: \.gamesDict)
            return _gamesDictStorage
        }
        set {
            withMutation(keyPath: \.gamesDict) { _gamesDictStorage = newValue }
        }
        _modify {
            access(keyPath: \.gamesDict)
            _$observationRegistrar.willSet(self, keyPath: \.gamesDict)
            defer { _$observationRegistrar.didSet(self, keyPath: \.gamesDict) }
            yield &_gamesDictStorage
        }
    }
    @ObservationIgnored private var _gamesDictStorage: [SportType: [Game]] = [:]
    
    var webSocketTask: URLSessionWebSocketTask?
    private var webSocketSession: URLSession?
    /// Developer "replay a game as live" is active. While true, the normal live-socket
    /// reconnect/ensure paths stand down so they don't clobber the replay stream.
    var isReplaying: Bool = false
    /// The game currently being replayed (used by the dev UI / Live Activity start).
    var replayingGame: Game?

    // MARK: Replay status (developer UI)
    enum ReplayPhase: String {
        case fetching = "Fetching plays…"
        case streaming = "Streaming"
        case ended = "Ended"
        case failed = "Failed"
    }
    /// Where the replay's play-by-play was sourced from ("Local server" / "Production").
    enum ReplaySource: String { case localServer = "Local server", production = "Production" }
    var replayPhase: ReplayPhase?
    var replaySource: ReplaySource?
    var replayTotalPlays: Int = 0
    var replayFramesReceived: Int = 0
    /// Coalesces `updateLiveData()` invocations arriving within ~250 ms of each other.
    /// During busy live windows several sports can each push within a few hundred ms,
    /// and `updateLiveData()` does ~10 array recompositions per call; batching them
    /// keeps the main thread free for scroll.
    private var pendingLiveUpdate: Task<Void, Never>?
    /// How long a persisted `/live` entry stays valid. Live scores go stale fast, so
    /// this is deliberately far shorter than the 12h default the schedule/teams caches
    /// use — and it has to be passed explicitly wherever the entry is written, or a
    /// relaunch would treat hours-old scores as current.
    static let liveCacheEntryLifetime: TimeInterval = 15 * 60

    private var gameCache: Cache<String, LiveScore>?
    private var teamCache: Cache<String, [Team]>?
    private var liveCache: Cache<String, LiveScore>?
    /// Reads + decodes the on-disk caches (or the bundled baseline) off the main actor
    /// at launch, then applies them on main. Every network path that mutates games or
    /// teams awaits this first, so a slow cache decode can never land on top of (and
    /// roll back) fresher network data.
    @ObservationIgnored private var launchCacheTask: Task<Void, Never>?
    /// Cache for makeGameWithTeams() results, keyed by game ID
    @ObservationIgnored private var gameWithTeamsCache: [String: GameWithTeams] = [:]
    /// Compound key for `gamesWithTeamsDateCache` so cached entries built under one
    /// filter state survive when the user toggles to another and back. Filter-only
    /// changes used to wipe every visible day's cached `[GameWithTeams]`.
    private struct DateCacheKey: Hashable {
        let date: Date
        let filterHash: Int
    }
    /// Cache for gamesWithTeams(for:) results, keyed by (day, filterHash). Filled
    /// lazily, a day at a time, as days are shown (see `userPrefGamesByDay`); not
    /// observed, since filling it during a view update must not invalidate views
    /// (`dayContentRevision` carries content changes).
    @ObservationIgnored private var gamesWithTeamsDateCache: [DateCacheKey: [GameWithTeams]] = [:] {
        // Every path that clears this has changed the games; the day dots and the
        // day buckets follow.
        didSet {
            // The day buckets and dots stay until the next filter pass replaces them:
            // every path that changes the games runs one, and a pass in flight serves
            // them (a few ms stale) rather than recomputing on the main thread.
            if gamesWithTeamsDateCache.isEmpty {
                nextGameBySportCache = [:]
            }
        }
    }
    /// The user-preference games bucketed by day, without team lookups, for one filter
    /// state. `sortByDate` used to resolve teams for every such game on every pass
    /// (20k+ lookups, most of the pass) to fill `gamesWithTeamsDateCache` for days
    /// nobody opened; now `gamesWithTeams(for:)` resolves a day the first time it's shown.
    @ObservationIgnored private var userPrefGamesByDay: (filterHash: Int, days: [Date: [Game]])?
    /// `nextGame(for:after:)` per (sport, day, filter state): each miss is a pass over
    /// every game, and the Mac board asks for every sport with nothing today on each
    /// redraw, including every live tick.
    @ObservationIgnored private var nextGameBySportCache: [String: Game?] = [:]
    /// `datesWithGames()` for one filter state — a pass over every game, so built once.
    @ObservationIgnored private var datesWithGamesCache: (filterHash: Int, dates: Set<DateComponents>)?
    /// Bumped whenever the per-day `[GameWithTeams]` contents change in place — a live
    /// merge patching scores, or a full rebuild. Views that memoize a day's partition
    /// key on this; count + first/last ID alone can't see a score change, which froze
    /// schedule rows at their pre-game state while the Live section kept ticking.
    private(set) var dayContentRevision = 0
    /// Snapshot of the current filter state's hash. Recomputed at each filterSports()
    /// call; reads/writes against the date cache use this to scope entries.
    private var currentFilterStateHash: Int = 0
    /// Whether a network fetch is currently in progress (visible to views for loading state).
    var isFetching: Bool { networkFetchTask != nil }
    private var networkFetchTask: Task<Void, Never>?
    var wsReconnectAttempts = 0
    /// Set when the last WS failure was a fatal oversized-frame error. Reconnecting
    /// can't fix it, so the reconnect path falls back to a slow REST live refresh
    /// instead of hammering the normal 2–60s backoff curve. Cleared on any clean
    /// receive / forced reconnect.
    @ObservationIgnored private var wsFatalFrameError = false
    /// Tracks current network reachability so the WebSocket reconnect loop can pause
    /// while offline and resume immediately when the path comes back, instead of
    /// burning attempts against an unreachable host.
    nonisolated(unsafe) private var pathMonitor: NWPathMonitor?
    var hasNetworkPath: Bool = true
    
    var currentPushToStartToken: String?
    /// The single `pushToStartTokenUpdates` listener and favorites/college observers
    /// (see `registerPushToStartIfNeeded`), and the last registration sent.
    @ObservationIgnored private var pushToStartTokenTask: Task<Void, Never>?
    @ObservationIgnored private var pushToStartObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastPushToStartRegistration: (key: String, at: Date)?
    var liveEvents: [Game] = []

    /// All live events regardless of sport preferences (used by calendar)
    var allLiveEvents: [Game] = []

    // MARK: - Batch Live Data Update
    // All 9 derived properties are recomputed in one pass to avoid redundant per-access recalculation.

    func updateLiveData() {
        let start = appStorage.debugMode ? CFAbsoluteTimeGetCurrent() : 0

        // Resolved once and shared by the three passes below, each of which used to
        // re-read (and re-parse) the competition preferences per game.
        let context = GameFilterContext(appStorage: appStorage)

        let computedLiveEvents = computeLiveEvents(context: context)
        let computedLiveEventsWithTeams = computedLiveEvents.compactMap { makeGameWithTeams($0) }
        let computedAllLiveEvents = computeAllLiveEvents()
        let computedCurrentlyLiveSports = computeCurrentlyLiveSports(context: context)
        let computedLiveGameCounts = computeLiveGameCountsBySport(context: context)
        let computedTodayGames = computeTodayGames()
        let computedTodayGamesWithTeams = computedTodayGames.compactMap { makeGameWithTeams($0) }
        let computedTodayFavorites = computedTodayGamesWithTeams.filter { favorites.contains($0.game) }
        let computedTodayOther = computeTodayOtherGamesBySport(todayGamesWithTeams: computedTodayGamesWithTeams)
        let live = LiveFixtureIndex(live: computedLiveEvents, schedule: computedTodayGames)
        let computedTodayAll = computeTodayAllGamesBySport(todayGamesWithTeams: computedTodayGamesWithTeams, live: live)

        // Batch-assign all stored properties — SwiftUI coalesces into one update
        liveEvents = computedLiveEvents
        liveEventsWithTeams = computedLiveEventsWithTeams
        allLiveEvents = computedAllLiveEvents
        currentlyLiveSports = computedCurrentlyLiveSports
        liveGameCountsBySport = computedLiveGameCounts
        todayGames = computedTodayGames
        todayGamesWithTeams = computedTodayGamesWithTeams
        todayFavoriteGamesWithTeams = computedTodayFavorites
        todayOtherGamesBySport = computedTodayOther
        todayAllGamesBySport = computedTodayAll

        if appStorage.debugMode {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
            AppLogger.viewModel.debug("updateLiveData: \(String(format: "%.1f", elapsed))ms — live: \(computedLiveEvents.count), allLive: \(computedAllLiveEvents.count), today: \(computedTodayGames.count), todayFavs: \(computedTodayFavorites.count), sports: \(computedCurrentlyLiveSports.map(\.displayName))")
        }
    }

    /// Debounced wrapper around `updateLiveData()`. A 250 ms window is short enough
    /// that score updates still feel responsive (the next server tick lands well
    /// within human reaction time) but long enough to collapse the 3–4 messages/sec
    /// burst seen during multi-sport live windows.
    private func scheduleLiveDataUpdate() {
        pendingLiveUpdate?.cancel()
        pendingLiveUpdate = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.updateLiveData()
        }
    }

    /// Whether a soccer game's league passes the sport-enable gate. Soccer is
    /// admitted when the user has enabled all of Soccer, OR when they've opted into
    /// the World Cup specifically and this is the World Cup league.
    func soccerGamePassesEnableGate(_ league: Leagues) -> Bool {
        if appStorage.shouldShowSoccer { return true }
        if appStorage.shouldShowWorldCup && league == .FIFA_World_Cup { return true }
        return false
    }

    private func computeCurrentlyLiveSports(context: GameFilterContext) -> [SportType] {
        var sports: [SportType] = []
        if (appStorage.shouldShowSoccer || appStorage.shouldShowWorldCup), let events = currentLiveInfo?.soccer?.events, !events.isEmpty {
            let filtered = events.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return league.isSoccer && context.soccerPassesEnableGate(league) && !context.hiddenCompetitions.contains(league.leagueName)
            }
            if !filtered.isEmpty { sports.append(.soccer) }
        }
        if appStorage.shouldShowMLB, let events = currentLiveInfo?.mlb?.events, !events.isEmpty {
            sports.append(.mlb)
        }
        let basketball = appStorage.basketballPreference
        if basketball.isOn, let events = currentLiveInfo?.nba?.events, !events.isEmpty {
            let filtered = events.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                if !league.isBasketball || context.hiddenCompetitions.contains(league.leagueName) { return false }
                return basketball.admits(league)
            }
            if !filtered.isEmpty { sports.append(.basketball) }
        }
        if context.football.isOn, let events = currentLiveInfo?.nfl?.events,
           !footballGames(events, context: context).isEmpty {
            sports.append(.nfl)
        }
        if appStorage.shouldShowNHL, let events = currentLiveInfo?.nhl?.events, !events.isEmpty {
            sports.append(.hockey)
        }
        if appStorage.shouldShowGolf, let events = currentLiveInfo?.golf?.events,
           !applyCoverage(hidingCompetitions(events, context: context), sport: .golf).isEmpty {
            sports.append(.golf)
        }
        if appStorage.shouldShowTennis, let events = currentLiveInfo?.tennis?.events,
           !applyCoverage(hidingCompetitions(events, context: context), sport: .tennis).isEmpty {
            sports.append(.tennis)
        }
        if appStorage.shouldShowRacing, let events = currentLiveInfo?.racing?.events,
           !hidingCompetitions(events, context: context).isEmpty {
            sports.append(.racing)
        }
        if appStorage.shouldShowCricket, let events = currentLiveInfo?.cricket?.events,
           !hidingCompetitions(events, context: context).isEmpty {
            sports.append(.cricket)
        }
        return sports
    }

    private func computeLiveGameCountsBySport(context: GameFilterContext) -> [SportType: Int] {
        var counts: [SportType: Int] = [:]

        if let soccerEvents = currentLiveInfo?.soccer?.events {
            let filteredSoccer = soccerEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return league.isSoccer && context.soccerPassesEnableGate(league) && !context.hiddenCompetitions.contains(league.leagueName)
            }
            if !filteredSoccer.isEmpty {
                counts[.soccer] = filteredSoccer.count
            }
        }

        if let mlbEvents = currentLiveInfo?.mlb?.events {
            let filteredMLB = mlbEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }
            if !filteredMLB.isEmpty {
                counts[.mlb] = filteredMLB.count
            }
        }

        if let nbaEvents = currentLiveInfo?.nba?.events {
            let filteredNBA = nbaEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return league.isBasketball && !context.hiddenCompetitions.contains(league.leagueName)
            }
            if !filteredNBA.isEmpty {
                counts[.basketball] = filteredNBA.count
            }
        }

        if let nflEvents = currentLiveInfo?.nfl?.events {
            let filteredNFL = footballGames(nflEvents, context: context)
            if !filteredNFL.isEmpty {
                counts[.nfl] = filteredNFL.count
            }
        }

        if let nhlEvents = currentLiveInfo?.nhl?.events {
            let filteredNHL = nhlEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }
            if !filteredNHL.isEmpty {
                counts[.hockey] = filteredNHL.count
            }
        }

        if let golfEvents = currentLiveInfo?.golf?.events {
            // Same coverage tier as the live list, or the badge counts events the
            // board never shows.
            let filteredGolf = applyCoverage(golfEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return !context.hiddenCompetitions.contains(league.leagueName)
            }, sport: .golf)
            if !filteredGolf.isEmpty {
                counts[.golf] = filteredGolf.count
            }
        }

        if let tennisEvents = currentLiveInfo?.tennis?.events {
            let filteredTennis = applyCoverage(hidingCompetitions(tennisEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }, context: context), sport: .tennis)
            if !filteredTennis.isEmpty {
                counts[.tennis] = filteredTennis.count
            }
        }

        if let racingEvents = currentLiveInfo?.racing?.events {
            // Racing spans several series (F1, NASCAR), each hideable like a golf tour.
            let filteredRacing = hidingCompetitions(racingEvents.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }, context: context)
            if !filteredRacing.isEmpty {
                counts[.racing] = filteredRacing.count
            }
        }

        if let cricketEvents = currentLiveInfo?.cricket?.events {
            let filteredCricket = hidingCompetitions(cricketEvents.filter(\.isKnownLeague), context: context)
            if !filteredCricket.isEmpty {
                counts[.cricket] = filteredCricket.count
            }
        }

        return counts
    }

    private func computeTodayGames() -> [Game] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!

        return (filteredGames ?? []).filter { game in
            // For multi-session events (F1), check if any session falls on today
            if !game.sessionDates.isEmpty {
                return game.sessionDates.contains { date in
                    date >= today && date < tomorrow
                }
            }
            guard let gameDate = game.standardDate else { return false }
            return gameDate >= today && gameDate < tomorrow
        }
    }

    private func computeTodayOtherGamesBySport(todayGamesWithTeams: [GameWithTeams]) -> [SportType: [GameWithTeams]] {
        let nonFavorites = todayGamesWithTeams.filter { gameWithTeams in
            !favorites.contains(gameWithTeams.game)
        }
        var grouped: [SportType: [GameWithTeams]] = [:]
        for gameWithTeams in nonFavorites {
            guard let leagueString = gameWithTeams.game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            if grouped[sport] != nil {
                grouped[sport]?.append(gameWithTeams)
            } else {
                grouped[sport] = [gameWithTeams]
            }
        }
        return grouped
    }

    private func computeTodayAllGamesBySport(todayGamesWithTeams: [GameWithTeams], live: LiveFixtureIndex) -> [SportType: [GameWithTeams]] {
        let nonLive = todayGamesWithTeams.filter { !live.contains($0.game) }
        var grouped: [SportType: [GameWithTeams]] = [:]
        for gameWithTeams in nonLive {
            guard let leagueString = gameWithTeams.game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            grouped[sport, default: []].append(gameWithTeams)
        }
        // Sort each group: favorites first, then by game date
        for (sport, games) in grouped {
            grouped[sport] = games.sorted { a, b in
                let aFav = favorites.contains(a.game)
                let bFav = favorites.contains(b.game)
                if aFav != bFav { return aFav }
                return (a.game.standardDate ?? .distantPast) < (b.game.standardDate ?? .distantPast)
            }
        }
        return grouped
    }

    private func computeLiveEvents(context: GameFilterContext) -> [Game] {
        var games: [Game] = []
        if appStorage.shouldShowSoccer || appStorage.shouldShowWorldCup {
            var soccerGames = currentLiveInfo?.soccer?.events
            soccerGames = soccerGames?.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return league.isSoccer && context.soccerPassesEnableGate(league) && !context.hiddenCompetitions.contains(league.leagueName)
            }
            if let soccerGames {
                games.append(contentsOf: applyFavoritesFilter(soccerGames, favoritesOnly: appStorage.favoritesOnlySoccer, context: context))
            }
        }
        if appStorage.shouldShowMLB {
            var baseballGames = currentLiveInfo?.mlb?.events
            baseballGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return true }
                return false
            })
            if let baseballGames {
                games.append(contentsOf: applyFavoritesFilter(baseballGames, favoritesOnly: appStorage.favoritesOnlyMLB, context: context))
            }
        }
        let basketball = appStorage.basketballPreference
        if basketball.isOn {
            var basketballGames = currentLiveInfo?.nba?.events
            basketballGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else {
                    return true
                }
                if !league.isBasketball || context.hiddenCompetitions.contains(league.leagueName) { return true }
                return !basketball.admits(league)
            })
            if let basketballGames {
                games.append(contentsOf: applyFavoritesFilter(basketballGames, favoritesOnly: appStorage.favoritesOnlyNBA, context: context))
            }
        }
        if context.football.isOn {
            let nflGames = currentLiveInfo?.nfl.map { footballGames($0.events, context: context) }
            if let nflGames {
                games.append(contentsOf: applyFavoritesFilter(nflGames, favoritesOnly: appStorage.favoritesOnlyNFL, context: context))
            }
        }
        if appStorage.shouldShowNHL {
            var nhlGames = currentLiveInfo?.nhl?.events
            nhlGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return true }
                return false
            })
            if let nhlGames {
                games.append(contentsOf: applyFavoritesFilter(nhlGames, favoritesOnly: appStorage.favoritesOnlyNHL, context: context))
            }
        }
        if appStorage.shouldShowGolf {
            var golfGames = currentLiveInfo?.golf?.events
            golfGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return true }
                // Golf now spans several tours (PGA, DP World, LIV…), each hideable
                // on its own like a soccer competition.
                return context.hiddenCompetitions.contains(league.leagueName)
            })
            if let golfGames {
                games.append(contentsOf: applyFavoritesFilter(applyCoverage(golfGames, sport: .golf), favoritesOnly: appStorage.favoritesOnlyGolf, context: context))
            }
        }
        if appStorage.shouldShowTennis {
            var tennisGames = currentLiveInfo?.tennis?.events
            tennisGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return true }
                return false
            })
            if let tennisGames {
                games.append(contentsOf: applyFavoritesFilter(applyCoverage(hidingCompetitions(tennisGames, context: context), sport: .tennis), favoritesOnly: appStorage.favoritesOnlyTennis, context: context))
            }
        }
        if appStorage.shouldShowRacing {
            var racingGames = currentLiveInfo?.racing?.events
            racingGames?.removeAll(where: { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return true }
                return false
            })
            if let racingGames {
                games.append(contentsOf: applyFavoritesFilter(hidingCompetitions(racingGames, context: context), favoritesOnly: appStorage.favoritesOnlyRacing, context: context))
            }
        }
        if appStorage.shouldShowCricket, let cricketGames = currentLiveInfo?.cricket?.events.filter(\.isKnownLeague) {
            games.append(contentsOf: applyFavoritesFilter(hidingCompetitions(cricketGames, context: context), favoritesOnly: appStorage.favoritesOnlyCricket, context: context))
        }
        return Array(OrderedSet(games))
    }

    private func computeAllLiveEvents() -> [Game] {
        let allSportEvents: [[Game]?] = [
            currentLiveInfo?.nba?.events,
            currentLiveInfo?.mlb?.events,
            currentLiveInfo?.soccer?.events,
            currentLiveInfo?.nfl?.events,
            currentLiveInfo?.nhl?.events,
            currentLiveInfo?.golf?.events,
            currentLiveInfo?.tennis?.events,
            currentLiveInfo?.racing?.events,
            currentLiveInfo?.cricket?.events
        ]
        let hiddenCompetitions = GameFilterContext(appStorage: appStorage).hiddenCompetitions
        let games = allSportEvents.compactMap { $0 }.flatMap { $0 }.filter { game in
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { return false }
            if league.isSoccer || league.isRacing || league.isCricket {
                return !hiddenCompetitions.contains(league.leagueName)
            }
            return true
        }
        return Array(OrderedSet(games))
    }

    init(appStorage: UserDefaultStorage, favorites: Favorites, totalGames: [Game]? = nil, filteredGames: [Game]? = nil, teamString: String? = "", favoriteGames: [Game]? = nil, sortedGames: Array<(key: DateComponents, value: Array<Game>)> = [], networkState: NetworkState = .loading) {
        self.appStorage = appStorage
        self.favorites = favorites
        self._totalGamesStorage = totalGames
        self._filteredGamesStorage = filteredGames
        self.teamString = teamString
        self.favoriteGames = favoriteGames
        self.sortedGames = sortedGames
        self.networkState = networkState
        self._gamesDictStorage = [:]
        
        // In-memory caches start empty; the disk copies are read off-main below. The
        // live cache used to be created only when the disk read *failed*, so on every
        // normal launch it stayed nil and its inserts / `dumpCaches` were silent no-ops.
        self.gameCache = Cache<String, LiveScore>()
        self.teamCache = Cache<String, [Team]>()
        self.liveCache = Cache<String, LiveScore>(entryLifetime: Self.liveCacheEntryLifetime)

        // Call super.init() after all stored properties are initialized
        super.init()

        if GameViewModel.isSnapshotTesting {
            self.networkState = .loaded
            return
        }

        Self.installDecodeDiagnostics()

        // Delegate callbacks (`didCloseWith`) touch main-actor state and schedule a
        // run-loop Timer, so they must be delivered on main.
        self.webSocketSession = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

        // The games cache is a multi-MB JSON snapshot; reading and decoding it inline
        // here blocked the first frame. Do it on the cooperative pool and apply it on
        // main via `setGames`. Until it lands `networkState` stays `.loading`; the fetch
        // below is a background refresh, so a cache that decodes before the network
        // answers still means no loading flash once the list is up.
        // The network and disk reads start here, not inside the main-actor tasks below:
        // those only run once the first frame is built (~0.7s on an iPhone simulator),
        // and everything queued behind them used to wait that long to begin.
        if Self.prefetchesAtLaunch {
            LaunchPrefetch.start()
        }
        // Snapshot-first: the small launch board puts today's games on screen while the
        // full cache decodes alongside it.
        let full = Task.detached(priority: .userInitiated) {
            GameViewModel.readLaunchCaches()
        }
        let board = Task.detached(priority: .userInitiated) {
            GameViewModel.readLaunchBoard()
        }
        launchCacheTask = Task { [weak self] in
            if let board = await board.value {
                self?.applyLaunchBoard(board)
            }
            let loaded = await full.value
            self?.applyLaunchCaches(loaded)
        }
        getInfo(backgroundRefresh: true)
        observeServerEnvironmentChanges()
        startPathMonitor()

        // Note: With @Observable, changes to appStorage properties are automatically tracked
        // No need for manual observation like the old objectWillChange.sink pattern
    }

    deinit {
        pathMonitor?.cancel()
    }

    /// Rate limiter state for `installDecodeDiagnostics`: when each distinct summary
    /// was last sent to Sentry as an event.
    nonisolated private static let decodeIssueReportTimes = OSAllocatedUnfairLock(initialState: [String: Date]())
    /// Minimum gap between Sentry events for the same decode summary.
    nonisolated static let decodeIssueReportInterval: TimeInterval = 60 * 60

    /// Routes SportsCalModel's lenient-decoding recoveries (a skipped game, a dropped
    /// enrichment blob) to Sentry, which otherwise never hears about them: the decode
    /// succeeds, so nothing throws.
    ///
    /// Every report becomes a breadcrumb, so it rides along with any later error. A
    /// `captureMessage` is sent at most once an hour per distinct summary — the same
    /// broken game arrives in every 5s live frame and every schedule fetch, and one
    /// event per occurrence would flood the project. Idempotent; the handler is called
    /// on the decoding thread, hence the lock.
    nonisolated static func installDecodeDiagnostics() {
        ModelDecodeDiagnostics.issueHandler = { summary in
            let crumb = Breadcrumb(level: .warning, category: "decode")
            crumb.message = summary
            SentrySDK.addBreadcrumb(crumb)

            // Key on the summary minus its "First: …" examples, which vary with the
            // index of the bad element; the bucket/count part identifies the problem.
            let key = String(summary.components(separatedBy: " First: ").first?.prefix(200) ?? "")
            let now = Date()
            let shouldCapture = decodeIssueReportTimes.withLock { times -> Bool in
                if let last = times[key], now.timeIntervalSince(last) < decodeIssueReportInterval {
                    return false
                }
                times[key] = now
                return true
            }
            if shouldCapture {
                SentrySDK.capture(message: summary) { scope in
                    scope.setLevel(.warning)
                    scope.setTag(value: "lenient-decode", key: "kind")
                }
            }
        }
    }

    /// What `init` found on disk (or in the bundle) to show before the first fetch.
    /// `@unchecked`: plain value data (SportsCalModel's types aren't annotated
    /// `Sendable` yet) handed once from the detached cache reader to main.
    // MARK: - Launch board (snapshot-first launch)

    /// The small snapshot shown before the full schedule cache decodes: the games from
    /// yesterday through the next two days, plus anything live, with their teams.
    /// Decoding it takes a few ms instead of ~0.9s for the full 30MB+ cache.
    struct LaunchBoard: Codable {
        var schedule: LiveScore
        var teams: [Team]
        var writtenAt: Date
    }

    /// True while the board shows the launch snapshot rather than the full schedule.
    /// The full cache (or a fetch) replaces it, and nothing is written back from it.
    @ObservationIgnored private(set) var isShowingLaunchBoard = false
    @ObservationIgnored private var applyingLaunchBoard = false
    /// The schedule last handed to `setGames`, for writing the launch board.
    @ObservationIgnored private var latestSchedule: LiveScore?

    nonisolated static var launchBoardURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(cacheFilename(base: "launch-board"))
    }

    nonisolated static func readLaunchBoard() -> LaunchBoard? {
        let token = Perf.begin("launchBoardDecode")
        defer { Perf.end("launchBoardDecode", token) }
        guard let url = launchBoardURL else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let board = try NetworkHandler.sharedDecoder.decode(LaunchBoard.self, from: data)
            // Only today's board is worth showing; an old one would flash wrong days.
            guard Date().timeIntervalSince(board.writtenAt) < 60 * 60 * 18 else { return nil }
            return board
        } catch {
            if Perf.printsTimings {
                FileHandle.standardOutput.write(Data("PERF launchBoard unavailable: \(error)\n".utf8))
            }
            return nil
        }
    }

    /// Writes the launch board from the latest full schedule. Called with the other
    /// coalesced side effects (at most once a minute) and when backgrounding.
    private func writeLaunchBoard() {
        guard !isShowingLaunchBoard, let schedule = latestSchedule, let url = Self.launchBoardURL else {
            Perf.event("launchBoardWriteSkipped")
            return
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let from = calendar.date(byAdding: .day, value: -1, to: today),
              let to = calendar.date(byAdding: .day, value: 3, to: today) else { return }
        let liveIDs = Set(liveEvents.map(\.id))
        let board = schedule.filteringGames { game in
            if liveIDs.contains(game.id) || game.strStatus == "in" { return true }
            guard let date = game.standardDate else { return false }
            return date >= from && date < to
        }
        var teamIDs = Set<String>()
        for game in [board.nba, board.mlb, board.soccer, board.nfl, board.nhl, board.golf, board.tennis, board.racing, board.cricket]
            .compactMap({ $0?.events }).joined() {
            if let id = game.idHomeTeam { teamIDs.insert(id) }
            if let id = game.idAwayTeam { teamIDs.insert(id) }
        }
        let teams = self.teams.filter { $0.idTeam.map(teamIDs.contains) ?? false }
        let snapshot = LaunchBoard(schedule: board, teams: teams, writtenAt: Date())
        Task.detached(priority: .utility) {
            do {
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
                Perf.event("launchBoardWritten")
            } catch {
                if Perf.printsTimings {
                    FileHandle.standardOutput.write(Data("PERF launchBoard write failed: \(error)\n".utf8))
                }
            }
        }
    }

    struct LaunchCaches: @unchecked Sendable {
        /// Games from the on-disk cache, possibly past their lifetime.
        var games: LiveScore?
        /// When the cached games were written (the last successful schedule fetch).
        var gamesStoredAt: Date?
        /// The cached games are older than the cache's lifetime.
        var gamesExpired = false
        var teams: [Team]?
        /// Games/teams came from the bundled baseline, not the disk cache.
        var baseline: BundledBaseline?
    }

    /// Reads and decodes the on-disk caches. Pure I/O + decode, no actor state — runs
    /// on a detached task at launch.
    ///
    /// Expired entries are still returned (flagged): yesterday's snapshot is far
    /// closer to the truth than the bundled baseline, which is cut at release time and
    /// can be weeks old. The baseline is only consulted when there is no disk cache.
    nonisolated static func readLaunchCaches() -> LaunchCaches {
        let perfToken = Perf.begin("launchCacheDecode")
        defer { Perf.end("launchCacheDecode", perfToken) }
        // Delete any cache files from prior schema versions so a stale on-disk copy
        // can never out-vote a fresh fetch. Bump Self.cacheSchemaVersion whenever
        // Game/LiveScore gains or changes fields.
        purgeLegacyCacheFiles()

        var result = LaunchCaches()
        if let cacheFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let gameFileURL = cacheFolder.appendingPathComponent(cacheFilename(base: "games"))
            let teamFileURL = cacheFolder.appendingPathComponent(cacheFilename(base: "teams"))
            do {
                let cache = try NetworkHandler.sharedDecoder.decode(Cache<String, LiveScore>.self, from: Data(contentsOf: gameFileURL))
                if let entry = cache.staleValue(for: "games") {
                    result.games = entry.value
                    result.gamesStoredAt = entry.storedAt
                    result.gamesExpired = entry.isExpired
                }
            } catch {
                AppLogger.viewModel.error("Games cache load failed: \(error.localizedDescription)")
            }
            do {
                let cache = try NetworkHandler.sharedDecoder.decode(Cache<String, [Team]>.self, from: Data(contentsOf: teamFileURL))
                result.teams = cache.staleValue(for: "teams")?.value
            } catch {
                AppLogger.viewModel.error("Teams cache load failed: \(error.localizedDescription)")
            }
        }
        // No usable snapshot on disk: any stored ETag now describes data we don't
        // have, and sending it could earn a 304 that leaves the app empty.
        if result.games == nil {
            ScheduleETagStore.clear()
        }
        // First-launch fallback: if no disk cache exists yet, fall through to a
        // bundled baseline snapshot so the very first app open still shows games
        // instead of a spinner. Stale-by-design — getInfo() refreshes within seconds.
        if result.games == nil || result.teams == nil {
            result.baseline = loadBundledBaselineSnapshot()
        }
        return result
    }

    /// Applies `readLaunchCaches()`'s result on main. Never overwrites data a fetch has
    /// already delivered (the fetch paths await this task, so that's belt and braces).
    /// Shows the launch board. Skipped if real data already arrived.
    func applyLaunchBoard(_ board: LaunchBoard) {
        guard totalGames?.isEmpty ?? true else {
            if Perf.printsTimings { Perf.event("launchBoardSkipped") }
            return
        }
        if teams.isEmpty, !board.teams.isEmpty {
            teams = board.teams
            buildTeamLookupCaches()
        }
        isShowingLaunchBoard = true
        applyingLaunchBoard = true
        // No widget/Spotlight work from a partial schedule.
        setGames(result: board.schedule, skipSideEffects: true)
        applyingLaunchBoard = false
        if networkState == .loading { networkState = .loaded }
        Perf.event("launchBoardShown")
    }

    func applyLaunchCaches(_ loaded: LaunchCaches) {
        // Teams *before* games. setGames() runs a full filterSports pass (snapshot
        // write + Spotlight index + 45k filter/sort); doing it before teams exist
        // produced a wasted teams-less first pass that immediately re-ran once teams
        // arrived. Teams-first makes that first pass correct.
        // The launch board carried only its own games' teams; take the full set.
        if teams.isEmpty || isShowingLaunchBoard {
            if let cachedTeams = loaded.teams, !cachedTeams.isEmpty {
                teams = cachedTeams
                teamCache?.insert(cachedTeams, for: "teams")
                buildTeamLookupCaches()
            } else if let baselineTeams = loaded.baseline?.teams, !baselineTeams.isEmpty {
                teams = baselineTeams
                buildTeamLookupCaches()
            }
        }
        guard totalGames?.isEmpty ?? true || isShowingLaunchBoard else { return }
        isShowingLaunchBoard = false
        var hasCachedData = false
        if let games = loaded.games {
            gameCache?.insert(games, for: "games")
            setGames(result: games)
            lastSuccessfulFetch = loaded.gamesStoredAt
            isShowingStaleCache = loaded.gamesExpired
            hasCachedData = true
        } else if let baselineGames = loaded.baseline?.liveScore {
            setGames(result: baselineGames)
            hasCachedData = true
        }
        // Show the cached games right away instead of the loading spinner. A fetch that
        // already failed keeps its `.failed` so the stale banner still shows.
        if hasCachedData, networkState == .loading {
            networkState = .loaded
        }
    }

    /// Watches network reachability so the WebSocket reconnect loop can wait while
    /// offline and force-reconnect the moment the path is restored.
    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handlePathUpdate(satisfied: satisfied)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.sportscal.pathmonitor"))
        self.pathMonitor = monitor
    }

    /// Applies a network-path change: tracks offline state and, on restore,
    /// resets the backoff and forces an immediate WebSocket reconnect.
    @MainActor
    func handlePathUpdate(satisfied: Bool) {
        let wasOffline = !hasNetworkPath
        hasNetworkPath = satisfied
        isOffline = !satisfied
        if satisfied && wasOffline {
            if appStorage.debugMode {
                AppLogger.networking.info("Network path restored — forcing WebSocket reconnect")
            }
            wsReconnectAttempts = 0
            restartTimer?.invalidate()
            restartTimer = nil
            ensureWebSocketConnected()
        }
    }

    /// Listens for `.serverEnvironmentDidChange` and, on a switch, drops
    /// live/schedule caches, reconnects the WebSocket, deregisters every
    /// push-to-start and Live Activity token against the **previous** host,
    /// and then re-registers against the new one.
    ///
    /// The deregister-before-register order is what stops duplicate Live
    /// Activities: without it, both servers' Redis instances retain the same
    /// install's registrations until TTL expiry, and each independently fires
    /// push-to-start when a favorited team next goes live.
    private func observeServerEnvironmentChanges() {
        NotificationCenter.default.addObserver(
            forName: .serverEnvironmentDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let previousBaseURL = notification.userInfo?["previousBaseURL"] as? String
            AppLogger.networking.info("Server environment changed → \(NetworkHandler.resolvedEnvironment.rawValue); re-fetching and re-registering (previous: \(previousBaseURL ?? "—"))")
            // Drop WebSocket so it reconnects against the new host.
            self.webSocketTask?.cancel()
            self.webSocketTask = nil
            self.getInfo(backgroundRefresh: false)
            #if canImport(ActivityKit) && os(iOS)
            Task { @MainActor in
                if let previousBaseURL {
                    await self.deregisterTokens(against: previousBaseURL)
                }
                self.sendPushToStartRegistration()
                await self.reRegisterAllLiveActivities()
            }
            #endif
        }
    }

    #if canImport(ActivityKit) && os(iOS)
    /// Best-effort cleanup against the host we just left. Failures are logged
    /// (the previous host may be unreachable — e.g. Mac asleep, Tailscale off)
    /// but never block re-registration on the new host. Server TTLs are the
    /// fallback if the deregister never reaches the previous server.
    @MainActor
    private func deregisterTokens(against previousBaseURL: String) async {
        if let pts = currentPushToStartToken {
            do {
                try await NetworkHandler.deregisterPushToStart(token: pts, previousBaseURL: previousBaseURL)
                AppLogger.liveActivity.info("Deregistered push-to-start token against \(previousBaseURL)")
            } catch {
                AppLogger.liveActivity.notice("Push-to-start deregister failed against \(previousBaseURL): \(error.localizedDescription)")
            }
        }
        for activity in Activity<LiveSportActivityAttributes>.activities {
            guard let tokenData = activity.pushToken else { continue }
            let tokenString = tokenData.map { String(format: "%02x", $0) }.joined()
            do {
                try await NetworkHandler.deregisterLiveActivity(token: tokenString, previousBaseURL: previousBaseURL)
                AppLogger.liveActivity.info("Deregistered activity token \(tokenString.prefix(12))... against \(previousBaseURL)")
            } catch {
                AppLogger.liveActivity.notice("Activity deregister failed against \(previousBaseURL): \(error.localizedDescription)")
            }
        }
    }
    #endif

    /// Re-posts each active Live Activity's push token to the newly-resolved server.
    /// Gaps until the next update cycle are acceptable — this is a developer tool.
    @MainActor
    private func reRegisterAllLiveActivities() async {
        #if canImport(ActivityKit) && os(iOS)
        let activities = Activity<LiveSportActivityAttributes>.activities
        var successes = 0
        var lastTokenPrefix: String?
        for activity in activities {
            guard let tokenData = activity.pushToken else { continue }
            let tokenString = tokenData.map { String(format: "%02x", $0) }.joined()
            lastTokenPrefix = String(tokenString.prefix(12))
            do {
                try await NetworkHandler.subscribeToLiveActivityUpdate(
                    token: tokenString,
                    eventID: activity.attributes.eventID,
                    homeTeam: activity.attributes.homeTeam,
                    awayTeam: activity.attributes.awayTeam,
                    alerts: GameViewModel.activityAlertsAllowed
                )
                successes += 1
            } catch {
                PushRegistrationDiagnostics.shared.recordFailure(
                    env: NetworkHandler.resolvedEnvironment,
                    tokenPrefix: lastTokenPrefix,
                    error: "LA re-register failed: \(error.localizedDescription)"
                )
                AppLogger.liveActivity.error("LA re-register failed for \(activity.attributes.eventID): \(error.localizedDescription)")
            }
        }
        if successes > 0 || !activities.isEmpty {
            PushRegistrationDiagnostics.shared.recordSuccess(
                env: NetworkHandler.resolvedEnvironment,
                tokenPrefix: lastTokenPrefix ?? "—",
                liveActivities: successes
            )
        }
        #endif
    }
    
    private func handleLiveGames() async throws {
        AppLogger.networking.info("Getting live games")
        var liveInfo: LiveScore
        if let prefetched = LaunchPrefetch.takeLive() {
            liveInfo = try await prefetched.value
        } else {
            liveInfo = try await NetworkHandler.getLiveSnapshot()
        }
        // The merge needs the cached schedule to merge into.
        await launchCacheTask?.value
        // Merge live scores into schedule before filtering out completed games
        mergeLiveIntoSchedule(liveInfo)
        refetchIfLiveGamesVanished(from: liveInfo)
        liveInfo.removeNonStarting()
        liveInfo.removeOtherInfo()
        // While the socket is up it owns `currentLiveInfo`, because that value is now
        // the baseline every subsequent delta is applied to — and the server computes
        // its diffs against the snapshot *it* last sent, not against this REST payload.
        // Overwriting the baseline out of band would strand every game the next delta
        // doesn't happen to mention: the server won't resend them (their signatures
        // haven't moved), so they'd sit at the /live value until the socket reconnects.
        // The schedule merge above still runs, so the REST fetch isn't wasted.
        if webSocketTask == nil {
            liveInfo = Self.carryingRecords(into: liveInfo, from: currentLiveInfo)
            self.currentLiveInfo = liveInfo
            currentLiveSignature = liveInfo.contentSignature
        }
        updateLiveData()
        if let liveInfo = currentLiveInfo {
            liveCache?.insert(liveInfo, for: "live")
            Cache.writeToDiskDetached(value: liveInfo, for: "live", name: Self.cacheStem(base: "live"), entryLifetime: Self.liveCacheEntryLifetime)
        }
    }
    
    private func handleTeams() async throws {
        AppLogger.networking.info("Getting teams")
        let fetchedTeams: [Team]
        if let prefetched = LaunchPrefetch.takeTeams() {
            fetchedTeams = try await prefetched.value
        } else {
            fetchedTeams = try await NetworkHandler.getTeams()
        }
        // Let the launch cache land first so it can't overwrite these fresher teams.
        await launchCacheTask?.value
        self.teams = fetchedTeams
        buildTeamLookupCaches()
        teamCache?.insert(self.teams, for: "teams")
        Cache.writeToDiskDetached(value: self.teams, for: "teams", name: Self.cacheStem(base: "teams"))
    }

    /// Builds optimized O(1) lookup caches for teams
    /// This replaces multiple dictionary lookups with single hash table access
    private func buildTeamLookupCaches() {
        // Invalidate GameWithTeams cache since team data changed
        gameWithTeamsCache.removeAll()
        gamesWithTeamsDateCache.removeAll()

        // Build legacy dictionaries for backwards compatibility
        var teamsDict = Dictionary(grouping: self.teams, by: \.idTeam)
        teamsDict = teamsDict.mapValues { teams in
            return Array(Set(teams))
        }
        self.teamsDict = teamsDict

        var teamsDictName = Dictionary(grouping: self.teams, by: \.strTeam)
        teamsDictName = teamsDictName.mapValues { teams in
            return Array(Set(teams))
        }
        self.teamsDictName = teamsDictName

        // Build optimized O(1) lookup caches
        // These map directly to a single Team instead of an array
        var byID: [String: Team] = [:]
        var byName: [String: Team] = [:]

        byID.reserveCapacity(teams.count)
        byName.reserveCapacity(teams.count)

        for team in teams {
            if let id = team.idTeam {
                byID[id] = team
            }
            if let name = team.strTeam {
                byName[name] = team
            }
            // Also index by each alternate name (comma-separated)
            if let alternate = team.strAlternate {
                for altName in alternate.components(separatedBy: ", ") {
                    let trimmed = altName.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        byName[trimmed] = team
                    }
                }
            }
        }

        self.teamByID = byID
        self.teamByName = byName

        if appStorage.debugMode {
            AppLogger.viewModel.debug("Built team lookup caches: \(byID.count) by ID, \(byName.count) by name")
        }
    }
    
    private func handleLiveWebsocket() {
        // No session means the VM was built without networking (snapshot/unit
        // tests) — never fall through to URLSession.shared and open a real socket.
        guard let session = webSocketSession else { return }
        wsReconnectAttempts = 0
        openLiveSocket(session: session, context: "connect")
    }

    /// Replaces the live socket with a fresh one and starts reading from it.
    ///
    /// The single entry point for (re)opening `/ws` — the initial connect and the
    /// backoff timer used to carry duplicated copies of this, whose error paths
    /// cleared `webSocketTask` and reconnected unconditionally. When a socket had
    /// already been replaced, its dying loop would nil out the *new* socket (orphaning
    /// it, still open) and schedule a second reconnect on top of the one already made.
    /// Now each loop is bound to the task it was started for and only tears down state
    /// that still belongs to it.
    private func openLiveSocket(session: URLSession, context: String) {
        // Cancel the outgoing socket so its receive loop ends and the server drops it.
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        let task = NetworkHandler.connectWebSocketForLive(session: session)
        webSocketTask = task
        task.resume()
        Task { @MainActor [weak self] in
            do {
                try await self?.receiveMessages(from: task)
            } catch {
                self?.handleLiveSocketFailure(of: task, error: error, context: context)
            }
        }
    }

    /// Error path of a live socket's receive loop. Ignored unless `task` is still the
    /// current socket: a loop for a socket that has since been replaced or deliberately
    /// disconnected is expected to fail and must not touch its successor.
    /// - Parameters:
    ///   - task: the socket whose loop failed.
    ///   - error: what ended the loop.
    ///   - context: label for the log line.
    func handleLiveSocketFailure(of task: URLSessionWebSocketTask, error: Error, context: String) {
        guard webSocketTask === task else {
            task.cancel(with: .goingAway, reason: nil)
            return
        }
        AppLogger.networking.error("WebSocket receive error (\(context)): \(error.localizedDescription)")
        task.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        wsFatalFrameError = NetworkHandler.isOversizedFrameError(error)
        reconnectWebSocketOnly()
    }

    // MARK: - Developer replay

    /// Developer-only: replay a completed game as if it were live. Reconnects the live
    /// WebSocket to the server's `/replay/:eventID` endpoint, sends the selected game as
    /// the shell, and lets the normal receive→merge→liveEvents→LiveActivity pipeline drive
    /// the rest. Requires the app to be pointed at a local/dev server (the endpoint is
    /// dev-gated). Team sports only (NBA/NFL/NHL/MLB/soccer).
    /// First WS frame sent to `/replay`: the game shell plus client-fetched plays.
    private struct ReplayHandshakePayload: Encodable {
        let shell: Game
        let plays: [Play]
    }

    /// Result of probing whether a game can be replayed — the play-by-play and where it came from.
    struct ReplayAvailability {
        let plays: [Play]
        let source: ReplaySource
    }

    /// Probes whether a game has play-by-play to replay: current server first, then production.
    /// Pure (no state mutation) so the dev UI can call it per row to gate the Replay button.
    /// Returns `nil` when no play-by-play is available anywhere.
    func checkReplayAvailability(for game: Game) async -> ReplayAvailability? {
        guard let eventID = game.idEvent, !eventID.isEmpty else { return nil }
        let slugs = replayESPNSlugs(for: game)
        if let cached = try? await NetworkHandler.fetchPlayByPlay(
            eventID: eventID, sport: slugs?.sport, league: slugs?.league
        ), !cached.plays.isEmpty {
            return ReplayAvailability(plays: cached.plays, source: .localServer)
        }
        if let cached = try? await NetworkHandler.fetchPlayByPlayFromProduction(
            eventID: eventID, sport: slugs?.sport, league: slugs?.league
        ), !cached.plays.isEmpty {
            return ReplayAvailability(plays: cached.plays, source: .production)
        }
        return nil
    }

    /// Replay a game. `availability` should be supplied by the dev UI (which has already
    /// confirmed play-by-play exists); when nil, this probes for it and fails if none is found.
    func startReplay(game: Game, speed: Double = 8.0, availability: ReplayAvailability? = nil) {
        guard webSocketSession != nil else {
            AutoFollowLogger.shared.log("Replay: no WebSocket session (networking disabled)", level: .error)
            return
        }
        guard let eventID = game.idEvent, !eventID.isEmpty else {
            AutoFollowLogger.shared.log("Replay: game has no event ID", level: .error)
            return
        }

        isReplaying = true
        replayingGame = game
        replayPhase = .fetching
        replaySource = availability?.source
        replayTotalPlays = 0
        replayFramesReceived = 0
        AutoFollowLogger.shared.log("Replay: preparing \(game.strHomeTeam) vs \(game.strAwayTeam)…", level: .info)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let resolved: ReplayAvailability?
            if let availability {
                resolved = availability
            } else {
                resolved = await self.checkReplayAvailability(for: game)
            }
            // Bail if the user already stopped, or nothing came back.
            guard self.isReplaying else { return }
            guard let resolved, !resolved.plays.isEmpty else {
                AutoFollowLogger.shared.log("Replay: no play-by-play available for this game (tried local + production)", level: .error)
                self.replayPhase = .failed
                self.isReplaying = false
                self.replayingGame = nil
                return
            }
            self.replaySource = resolved.source
            self.beginReplayStream(game: game, eventID: eventID, plays: resolved.plays, speed: speed)
        }
    }

    /// ESPN (sport, league) slugs for a team-sport game, used to fetch its play-by-play.
    private func replayESPNSlugs(for game: Game) -> (sport: String, league: String)? {
        guard let idLeague = game.idLeague, let leagueInt = Int(idLeague),
              let league = Leagues(rawValue: leagueInt) else { return nil }
        if league.isBasketball { return ("basketball", league.espnSlug ?? "nba") }
        if league.isFootball, let slug = league.espnSlug { return ("football", slug) }
        if league == .nhl { return ("hockey", "nhl") }
        if league == .mlb { return ("baseball", "mlb") }
        if league.isSoccer, let slug = league.espnSlug { return ("soccer", slug) }
        return nil
    }

    private func beginReplayStream(game: Game, eventID: String, plays: [Play], speed: Double) {
        guard let session = webSocketSession else { return }
        replayTotalPlays = plays.count
        replayFramesReceived = 0
        replayPhase = .streaming
        NetworkHandler.replayTarget = (eventID: eventID, speed: speed)

        restartTimer?.invalidate()
        restartTimer = nil
        wsReconnectAttempts = 0
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil

        let task = NetworkHandler.connectWebSocketForLive(session: session)
        webSocketTask = task
        task.resume()

        // Send the shell + plays as the first frame; the server paces them back as LiveScore.
        let payload = ReplayHandshakePayload(shell: game, plays: plays)
        if let data = try? JSONEncoder().encode(payload),
           let string = String(data: data, encoding: .utf8) {
            task.send(.string(string)) { error in
                if let error {
                    AppLogger.networking.error("Replay handshake send failed: \(error.localizedDescription)")
                }
            }
        }
        AutoFollowLogger.shared.log("Replay started: \(game.strHomeTeam) vs \(game.strAwayTeam) — \(plays.count) plays at \(speed)x", level: .success)

        Task { @MainActor [weak self] in
            do {
                try await self?.receiveMessages(from: task)
            } catch {
                // Stream ended or errored. During replay we do NOT auto-reconnect (that
                // would re-dial /replay without a shell and loop); just drop the socket and
                // reset state so the UI doesn't lie about an active replay.
                // Only if this is still the replay socket — after stopReplay() the live
                // socket has taken over and must be left alone.
                guard let self, self.isReplaying, self.webSocketTask === task else { return }
                self.webSocketTask = nil
                self.isReplaying = false
                self.replayingGame = nil
                self.replayPhase = self.replayFramesReceived > 0 ? .ended : .failed
                NetworkHandler.replayTarget = nil
                AutoFollowLogger.shared.log("Replay ended after \(self.replayFramesReceived)/\(self.replayTotalPlays) frames", level: .warning)
                AppLogger.networking.info("Replay stream ended: \(error.localizedDescription)")
            }
        }
    }

    /// Stops an in-progress replay and returns the live socket to normal `/ws` behavior.
    func stopReplay() {
        guard isReplaying else { return }
        isReplaying = false
        replayingGame = nil
        replayPhase = nil
        replaySource = nil
        replayTotalPlays = 0
        replayFramesReceived = 0
        NetworkHandler.replayTarget = nil
        restartTimer?.invalidate()
        restartTimer = nil
        wsReconnectAttempts = 0
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        AutoFollowLogger.shared.log("Replay stopped — resuming live", level: .info)
        handleLiveWebsocket()
    }

    /// Clears a finished replay's status badge (no-op while a replay is active).
    func clearReplayStatus() {
        guard !isReplaying else { return }
        replayPhase = nil
        replaySource = nil
        replayTotalPlays = 0
        replayFramesReceived = 0
    }

    func reconnectWebSocketOnly() {
        // Replay drives its own (non-reconnecting) socket — never auto-reconnect over it.
        guard !isReplaying else { return }
        // While the network path is down, don't burn attempts — the path-monitor
        // callback in `startPathMonitor` will reset attempts and force a reconnect
        // the moment connectivity returns.
        guard hasNetworkPath else {
            if appStorage.debugMode {
                AppLogger.networking.info("WebSocket reconnect deferred — network path unsatisfied")
            }
            return
        }
        wsReconnectAttempts += 1
        // Fatal oversized-frame error: the server is pushing a frame larger than the
        // client cap, so reconnecting just reproduces the same failure on the next
        // frame. Don't hammer the socket — pull live data over REST (HTTP is gzip'd
        // and has no frame cap) and retry the socket on a slow fixed interval until
        // the server-side payload shrinks back under the cap.
        let delay: TimeInterval
        if wsFatalFrameError {
            AppLogger.networking.warning("WebSocket frame exceeds client cap — falling back to REST live refresh; slow socket retry in 300s")
            Task { @MainActor [weak self] in try? await self?.handleLiveGames() }
            delay = 300
        } else {
            // Quadratic backoff capped at 60s: 2, 8, 18, 32, 50, 60, 60... — keep retrying
            // forever so a long outage doesn't permanently silence live updates.
            delay = WebSocketBackoff.delaySeconds(forAttempt: wsReconnectAttempts)
        }
        if appStorage.debugMode {
            AppLogger.networking.info("WebSocket reconnect attempt \(self.wsReconnectAttempts) in \(delay)s")
        }
        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            // Scheduled on the main run loop (every caller is main-actor), so the
            // callback runs on main.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restartTimer = nil
                guard !self.isReplaying, let session = self.webSocketSession else { return }
                self.openLiveSocket(session: session, context: "reconnect")
            }
        }
    }
    
    func shouldAddTask(sport: SportType) -> Bool {
        switch sport {
        case .basketball:
            return appStorage.shouldShowNBA
        case .soccer:
            return appStorage.shouldShowSoccer || appStorage.shouldShowWorldCup
        case .hockey:
            return appStorage.shouldShowNHL
        case .mlb:
            return appStorage.shouldShowMLB
        case .nfl:
            return appStorage.shouldShowNFL || appStorage.shouldShowCFB
        case .golf:
            return appStorage.shouldShowGolf
        case .tennis:
            return appStorage.shouldShowTennis
        case .racing:
            return appStorage.shouldShowRacing
        case .cricket:
            return appStorage.shouldShowCricket
        }
    }
    
    fileprivate func handleGames() async throws {
        // Single aggregated fetch — server already returns the full LiveScore from one
        // Redis-cached endpoint, so per-sport fan-out was redundant.
        // NetworkHandler.handleCall is nonisolated, so the network + JSONDecoder run on
        // the cooperative thread pool, not main.
        AppLogger.networking.info("Requesting full schedule snapshot")
        // The ETag decision depends on what the launch cache produced.
        await launchCacheTask?.value
        await adoptBackgroundSnapshot()

        if try await handleGameSlices() { return }
        // The server predates per-sport slices: the all-sports blob, as before.

        // Revalidate the snapshot we hold. The ETag is only sent when that snapshot is
        // actually in memory, so a 304 always has something to fall back on; without
        // one, any stored validator is stale and is dropped.
        let scheduleURL = NetworkHandler.scheduleURL()
        let cachedSnapshot = gameCache?.staleValue(for: "games")?.value
        if cachedSnapshot == nil { ScheduleETagStore.clear() }
        let etag = cachedSnapshot != nil ? ScheduleETagStore.etag(for: scheduleURL) : nil

        switch try await NetworkHandler.fetchSchedule(url: scheduleURL, ifNoneMatch: etag) {
        case .notModified:
            AppLogger.networking.info("Schedule not modified (304) — keeping cached snapshot")
            // Normally already on screen from launch; nothing to decode or re-filter.
            if totalGames?.isEmpty ?? true, let cachedSnapshot {
                setGames(result: cachedSnapshot)
            }
            isShowingStaleCache = false
        case .fresh(let snapshot, let newETag):
            await applySnapshotIncrementally(snapshot)
            isShowingStaleCache = false

            gameCache?.insert(snapshot, for: "games")
            // The old validator no longer describes what will be on disk. Set the new
            // one only once the atomic write has landed (see ScheduleETagStore).
            ScheduleETagStore.clear()
            // Encode + write off the main actor — the snapshot is multi-MB and this ran
            // inline on every schedule fetch (Sentry: JSONWriter hangs after /schedules).
            Cache.writeToDiskDetached(value: snapshot, for: "games", name: Self.cacheStem(base: "games")) {
                ScheduleETagStore.store(newETag, for: scheduleURL)
            }
        }
    }

    /// Fetches the schedule one sport at a time (`ScheduleSliceSync`). False when the
    /// server has no slice endpoint, so `handleGames` falls back to `/schedules`.
    private func handleGameSlices() async throws -> Bool {
        let cachedSnapshot = gameCache?.staleValue(for: "games")?.value
        if cachedSnapshot == nil { SliceETagStore.clear() }
        let wanted = ScheduleSliceSync.currentWantedKeys()
        guard let outcome = try await ScheduleSliceSync.refresh(wanted: wanted, cached: cachedSnapshot) else {
            SliceETagStore.clear()
            return false
        }
        guard outcome.changed else {
            AppLogger.networking.info("Schedule slices not modified (304) — keeping cached snapshot")
            if totalGames?.isEmpty ?? true, let cachedSnapshot {
                setGames(result: cachedSnapshot)
            }
            isShowingStaleCache = false
            return true
        }
        AppLogger.networking.info("Schedule slices refreshed: \(wanted.map(\.rawValue).joined(separator: ","))")
        await applySnapshotIncrementally(outcome.snapshot)
        isShowingStaleCache = false
        let favorites = self.favorites
        FavoriteSlices.update(from: outcome.snapshot) { favorites.contains($0) }

        gameCache?.insert(outcome.snapshot, for: "games")
        // Validators describe what is on disk: clear now, store once the write lands.
        SliceETagStore.clear()
        ScheduleETagStore.clear()
        let base = NetworkHandler.baseURL()
        Cache.writeToDiskDetached(value: outcome.snapshot, for: "games", name: Self.cacheStem(base: "games")) {
            SliceETagStore.store(outcome.etags, base: base)
        }
        return true
    }

    /// Fetches the slices a preference change just asked for (a sport turned on, college
    /// football, NASCAR) instead of waiting for the next refresh. Only when the snapshot
    /// in hand is slice-based: the all-sports one already holds everything.
    private func fetchMissingSlicesIfNeeded() {
        // `filterSports` runs on every live tick; while offline a missing slice would
        // otherwise start a refresh on each one.
        if let last = lastMissingSliceFetch, Date().timeIntervalSince(last) < 30 { return }
        let held = SliceETagStore.etags(base: NetworkHandler.baseURL())
        guard !held.isEmpty, networkFetchTask == nil else { return }
        let wanted = Set(ScheduleSliceSync.currentWantedKeys())
        guard !wanted.isSubset(of: Set(held.keys)) else { return }
        lastMissingSliceFetch = Date()
        getInfo(backgroundRefresh: true)
    }
    @ObservationIgnored private var lastMissingSliceFetch: Date?

    /// Order sports for incremental reveal: sports the user has favorites in render first,
    /// then user-enabled sports, then disabled sports (still loaded so the calendar has data).
    /// Favorite-sport detection scans the snapshot once — fast because we're walking arrays
    /// we just decoded.
    private func prioritizedSports(in snapshot: LiveScore) -> [SportType] {
        let favoriteNames = favorites.teams
        var favoriteSports: Set<SportType> = []
        if !favoriteNames.isEmpty {
            for sport in SportType.allCases {
                guard let events = snapshot.event(for: sport)?.events else { continue }
                let hasFavorite = events.contains { game in
                    favoriteNames.contains(game.strHomeTeam) || favoriteNames.contains(game.strAwayTeam)
                }
                if hasFavorite { favoriteSports.insert(sport) }
            }
        }
        let allCases = SportType.allCases
        let withFav = allCases.filter { favoriteSports.contains($0) }
        let enabled = allCases.filter { shouldAddTask(sport: $0) && !favoriteSports.contains($0) }
        let disabled = allCases.filter { !shouldAddTask(sport: $0) && !favoriteSports.contains($0) }
        return withFav + enabled + disabled
    }

    /// Reveals the freshly-fetched snapshot one sport at a time so SwiftUI can paint
    /// favorites within the first frame after the response lands. Each iteration runs
    /// a per-sport mutation, then yields so the run-loop commits a frame before the
    /// next slice starts. A final filterSports(force:true) reconcile guarantees
    /// end-state consistency with the legacy single-shot setGames path.
    @MainActor
    private func applySnapshotIncrementally(_ snapshot: LiveScore) async {
        // Reveal-from-empty is only for the FIRST paint, when the Games tab is still
        // blank and favorites should appear ASAP. On a refresh we already have a full
        // list on screen — rebuilding `totalGames` from [] would wipe every section
        // for a frame per sport until its slice lands. The World Cup hero is the most
        // visible casualty: its games ride the soccer slice, so until soccer is
        // reached `worldCupGamesWithTeams` is empty and the hero collapses (or, on a
        // non-today matchday page, unmounts entirely), reading as a flash. When data
        // is already present, swap to the new snapshot in one shot (also cheaper: one
        // filter pass, not N).
        if !(totalGames?.isEmpty ?? true) {
            setGames(result: snapshot)
            return
        }

        let order = prioritizedSports(in: snapshot)

        // Reset team-resolution caches up front so per-slice GameWithTeams lookups
        // pick up the new state immediately.
        gameWithTeamsCache.removeAll()
        gamesWithTeamsDateCache.removeAll()

        var accumulated: [Game] = []
        var firstSliceRendered = false

        for sport in order {
            let sportGames = snapshot.event(for: sport)?.events ?? []
            gamesDict[sport] = sportGames

            // F1 standings ride along with the racing slice
            if sport == .racing, let standings = snapshot.f1Standings {
                f1Standings = standings
            }
            // World Cup enrichment (bracket + Golden Boot) rides along with the soccer slice
            if sport == .soccer, let wc = snapshot.worldCup {
                worldCup = wc
            }

            // An empty sport doesn't change the visible list — appending nothing and
            // re-running the filter would just repaint the identical Games tab and
            // burn a frame. Skip straight to the next slice.
            guard !sportGames.isEmpty else { continue }
            accumulated.append(contentsOf: sportGames)
            totalGames = accumulated

            // Progressive paint of the Games tab only. calendarGames (Calendar tab,
            // not on screen during this load) is intentionally NOT recomputed here:
            // doing it per slice meant 8 filter+sorts over a growing array — the
            // dominant cost in the load-time hang. The single authoritative
            // filterSports(force:) below rebuilds it once at end-state.
            filteredGames = filterAndSortGamesFromUserPreferences(games: getGamesFromUserPreferences())

            if !firstSliceRendered {
                networkState = .loaded
                firstSliceRendered = true
            }

            // Let SwiftUI commit a frame before we move to the next sport.
            await Task.yield()
        }

        // Final reconcile: rebuilds sport-counts cache, runs handleSearch / sortByDate /
        // setFavorites / updateLiveData / widget snapshot / Spotlight indexing / intent
        // donation. skipLiveUpdate=false so live-event-with-teams views see fresh data.
        filterSports(force: true, skipLiveUpdate: false)
    }
    
    @objc
    private func getData() async {
        let fetchToken = Perf.begin("fetch")
        defer { Perf.end("fetch", fetchToken) }
        let phase1 = Perf.begin("fetchTeamsLive")
        // Phase 1: Fetch teams + live snapshot first (fast), then connect WebSocket immediately.
        // This ensures live games appear without waiting for full schedule fetch.
        var fetchFailed = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask {
                do { try await self.handleTeams(); return false }
                catch { AppLogger.networking.error("handleTeams failed: \(error.localizedDescription)"); return true }
            }
            group.addTask {
                do { try await self.handleLiveGames(); return false }
                catch { AppLogger.networking.error("handleLiveGames failed: \(error.localizedDescription)"); return true }
            }
            var failed = false
            for await taskFailed in group { failed = failed || taskFailed }
            return failed
        }
        Perf.end("fetchTeamsLive", phase1)
        // Re-run after both teams and live data are available so live events render with team badges
        updateLiveData()
        // Reconcile any running Live Activities against the freshly fetched REST snapshot,
        // so activities catch up after the phone was offline without waiting for the next WS push.
        #if canImport(ActivityKit) && os(iOS)
        try? await updateLiveActivities()
        #endif
        // Connect WebSocket only if there are live/upcoming games
        ensureWebSocketConnected()

        // Phase 2: Fetch full schedules (slower, per-sport)
        let phase2 = Perf.begin("fetchSchedule")
        defer { Perf.end("fetchSchedule", phase2) }
        do { try await self.handleGames() }
        catch {
            AppLogger.networking.error("handleGames failed: \(error.localizedDescription)")
            fetchFailed = true
        }
        // Re-evaluate WebSocket now that we have schedule data
        ensureWebSocketConnected()
        #if canImport(ActivityKit) && os(iOS)
        registerPushToStartIfNeeded()
        observeLiveActivities()
        preCacheFavoriteTeamBadges()
        #endif
        appStorage.cleanupExpiredAutoFollows(games: totalGames ?? [])
        reconcileWorldCupFollows()
        reconcileAutoFollowHelpers()
        if fetchFailed {
            networkState = .failed
        } else {
            networkState = .loaded
            lastSuccessfulFetch = Date()
        }
        networkFetchTask = nil
    }

    struct WebSocketReceiveTimeout: Error {}

    /// `URLSessionWebSocketTask.receive()` bounded by a liveness check. A bare
    /// `receive()` can hang indefinitely when the server disappears without a close
    /// frame (server restart, NAT/Wi-Fi drop) — no error is thrown, so the reconnect
    /// path never fires and live updates silently freeze at the last value.
    ///
    /// Silence alone isn't death: the server only sends when the snapshot changes, and
    /// a lone game in an intermission can go quiet for minutes. So after
    /// `timeoutSeconds` without a frame the socket is pinged, and only a missing pong
    /// throws (the caller reconnects). A live socket answers and the wait goes on,
    /// without the multi-MB full frame a reconnect costs.
    nonisolated static func receive(
        _ webSocket: URLSessionWebSocketTask,
        timeoutSeconds: TimeInterval
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withReceiveTimeout(
            seconds: timeoutSeconds,
            receive: { try await webSocket.receive() },
            ping: { onPong in
                webSocket.sendPing { error in
                    if error == nil { onPong() }
                }
            },
            abort: { webSocket.cancel(with: .goingAway, reason: nil) }
        )
    }

    /// How long a ping has to come back before the socket counts as dead.
    nonisolated static let pongDeadline: TimeInterval = 10

    /// Runs `receive`; after each `seconds` of waiting, `ping`s, and throws
    /// `WebSocketReceiveTimeout` when no pong arrives within `pongSeconds`, calling
    /// `abort` to unblock the pending receive.
    ///
    /// The abort is what makes the timeout real. `URLSessionWebSocketTask.receive()` is
    /// a bare continuation over the completion-handler API with no cancellation
    /// handler, and a task group waits for every child before it returns — so when only
    /// the group was cancelled, the timeout's throw sat behind a receive that never
    /// came back. The socket looked connected (`webSocketTask` non-nil) and delivered
    /// nothing: `ensureWebSocketConnected` declined to reopen it and `handleLiveGames`
    /// left `currentLiveInfo` to it, so the Live page could sit at one tick ("End 1st",
    /// Dec 2026, Mac) for the rest of a game. Cancelling the socket ends the receive.
    nonisolated static func withReceiveTimeout<Value: Sendable>(
        seconds: TimeInterval,
        pongSeconds: TimeInterval = pongDeadline,
        receive: @escaping @Sendable () async throws -> Value,
        ping: @escaping @Sendable (_ onPong: @escaping @Sendable () -> Void) -> Void,
        abort: @escaping @Sendable () -> Void
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask {
                // Only while the receive is pending: a receive that already returned is
                // past this scope, so cancelling the group then leaves the socket alone.
                try await withTaskCancellationHandler {
                    try await receive()
                } onCancel: {
                    abort()
                }
            }
            group.addTask {
                while true {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    // A flag, not an awaited continuation: on a dead connection the pong
                    // handler may never run, and awaiting it would hang the same way.
                    let pong = WebSocketPongFlag()
                    ping { pong.set() }
                    try await Task.sleep(nanoseconds: UInt64(pongSeconds * 1_000_000_000))
                    guard pong.isSet else { throw WebSocketReceiveTimeout() }
                }
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw WebSocketReceiveTimeout() }
            return result
        }
    }

    /// Decodes one live-socket payload, accepting both wire formats.
    ///
    /// `/ws?frames=v2` answers with a `LiveFrame` envelope; `/replay`, `/livedebug` and
    /// any server older than the delta protocol answer with a bare `LiveScore`. Probing
    /// for the envelope first and falling back means the client can ask for v2
    /// unconditionally — pointed at an old server it simply keeps getting full frames.
    /// The order matters: `LiveScore`'s fields are all optional, so an envelope decoded
    /// as one would succeed and yield an empty snapshot.
    ///
    /// Only the *envelope* attempt is tolerated failing — that's the version probe. A
    /// payload that is neither shape is a real protocol error and throws, so it reaches
    /// `receiveMessages`' caller and tears the socket down for a reconnect. Swallowing
    /// it would be worse than a crash: the server has already advanced its sequence on
    /// the successful send, so it never resends that content, and the client would sit
    /// on a live-looking socket delivering nothing until the payload changed again.
    nonisolated static func decodeLiveFrame(_ data: Data) throws -> LiveFrame {
        if let envelope = try? NetworkHandler.sharedDecoder.decode(LiveFrame.self, from: data) {
            return envelope
        }
        let bare = try NetworkHandler.sharedDecoder.decode(LiveScore.self, from: data)
        return LiveFrame(seq: 0, kind: .full, live: bare)
    }

    /// Reads `webSocket` until it fails or stops being the current socket.
    ///
    /// Bound to one task rather than re-reading `webSocketTask` each iteration: a loop
    /// that followed the property would silently start draining a replacement socket,
    /// leaving two loops on it.
    /// - Parameter webSocket: the socket this loop owns.
    /// - Throws: whatever ends the read; the caller decides whether to reconnect.
    func receiveMessages(from webSocket: URLSessionWebSocketTask) async throws {
        while webSocketTask === webSocket {
            // Tight window when we expect live pushes (server sends ≤5s apart during
            // live games); generous otherwise so the 60s idle heartbeat isn't read as
            // a dead socket. Either way a truly stalled connection reconnects instead
            // of freezing forever.
            let timeout: TimeInterval = liveEvents.isEmpty ? 75 : 20
            let webSocketMessage = try await Self.receive(webSocket, timeoutSeconds: timeout)
            #if canImport(ActivityKit) && os(iOS)
            // A successful receive while reconnect attempts are outstanding means the
            // socket just recovered (e.g. from the silent-death timeout). The server
            // may have lost — or never received — our per-activity update tokens, so
            // re-register them now rather than waiting for the next foreground.
            if wsReconnectAttempts > 0 {
                reRegisterAllActivityTokens()
            }
            #endif
            wsReconnectAttempts = 0 // Reset on successful receive
            wsFatalFrameError = false // A frame came through under the cap — clear the fallback latch
            switch webSocketMessage {
            case .string(let jsonString):
                if let jsonData = jsonString.data(using: .utf8) {
                    // Decode off the main actor. A plain `Task {}` here would inherit
                    // this method's main-actor isolation and run the synchronous decode
                    // right back on main; it has to be detached to reach the pool.
                    // 1-2 MB LiveScore decodes pushed every 5s during live games were
                    // visibly stuttering scrolls. Detached tasks don't inherit
                    // cancellation, so forward it explicitly.
                    let decodeTask = Task.detached(priority: .userInitiated) {
                        try GameViewModel.decodeLiveFrame(jsonData)
                    }
                    let frame = try await withTaskCancellationHandler {
                        try await decodeTask.value
                    } onCancel: {
                        decodeTask.cancel()
                    }
                    // The socket may have been replaced while we were decoding; this
                    // frame then belongs to a stream nobody is following any more.
                    guard webSocketTask === webSocket else { break }

                    // The games this frame actually carries. On a delta that's just the
                    // handful that moved, which is what makes the merge below cheap;
                    // on a full frame it's everything, as before.
                    let incoming = frame.live
                    let resolved: LiveScore?
                    switch frame.kind {
                    case .full:
                        resolved = incoming
                    case .delta:
                        // A delta against nothing is meaningless — the server only sends
                        // one to a client it has already been sent a full frame, but a
                        // reconnect race could still land here. Wait for the next full.
                        resolved = currentLiveInfo?.applying(delta: incoming, removed: frame.removed)
                    }
                    guard let newLiveInfo = resolved else { break }

                    // Merge live scores (including completed games) into schedule before
                    // filtering. Passing `incoming` rather than the merged snapshot is
                    // deliberate: the two lookup tables the merge builds cover only the
                    // games it has been given, so on a delta they hold a handful of
                    // entries rather than every live game. The walk over `totalGames`
                    // itself is unchanged — still O(scheduled games) per tick — so this
                    // shrinks the setup, not the scan.
                    mergeLiveIntoSchedule(incoming)
                    refetchIfLiveGamesVanished(from: newLiveInfo)

                    var pruned = newLiveInfo
                    pruned.removeNonStarting()
                    pruned.removeOtherInfo()
                    pruned = Self.carryingRecords(into: pruned, from: currentLiveInfo)
                    // No withAnimation: this fires every ~5s during live games and used to
                    // bundle all 10 batch-assigned @Observable mutations into a single SwiftUI
                    // animation transaction, re-evaluating observer bodies mid-scroll and
                    // visibly stuttering the list. Score-text updates don't visibly animate
                    // inside List rows; @Observable still propagates the changes without it.
                    //
                    // Compared by signature rather than `!=`: `LiveScore`'s synthesized
                    // equality bottoms out in `Game`'s, which walks ~45 fields per game
                    // including several arrays — a deep walk over the whole snapshot, on
                    // the main actor, every tick.
                    let signature = pruned.contentSignature
                    if signature != currentLiveSignature {
                        currentLiveSignature = signature
                        self.currentLiveInfo = pruned
                    }
                    if isReplaying { replayFramesReceived += 1 }
                    scheduleLiveDataUpdate()
                    #if canImport(ActivityKit) && os(iOS)
                    Task { @MainActor in
                        try await updateLiveActivities()
                        checkAutoFollowedGamesForLiveStart()
                    }
                    #endif
                }
            case .data(_):
                break
            @unknown default:
                break
            }
        }
    }
    
    /// Merges live WebSocket data into totalGames so schedule rows reflect current scores/status.
    /// Called before removeNonStarting() so completed games also get their final scores merged.
    /// `fresh` with each game's team records ("7-2") filled in from `previous` where a
    /// tick came without them. Not every source and merge path carries records, so the
    /// record line under a live row blinked out and back between ticks.
    static func carryingRecords(into fresh: LiveScore, from previous: LiveScore?) -> LiveScore {
        guard let previous else { return fresh }
        var result = fresh
        let buckets: [WritableKeyPath<LiveScore, LiveEvent?>] = [\.soccer, \.nba, \.nhl, \.mlb, \.nfl]
        for keyPath in buckets {
            guard let events = result[keyPath: keyPath]?.events,
                  events.contains(where: { $0.homeRecord == nil || $0.awayRecord == nil }) else { continue }
            var before: [String: Game] = [:]
            for game in previous[keyPath: keyPath]?.events ?? [] {
                if let id = game.idEvent { before[id] = game }
            }
            var touched = false
            let carried = events.map { game -> Game in
                guard game.homeRecord == nil || game.awayRecord == nil,
                      let id = game.idEvent, let old = before[id],
                      old.homeRecord != nil || old.awayRecord != nil else { return game }
                touched = true
                return game.updated(homeRecord: game.homeRecord ?? old.homeRecord,
                                    awayRecord: game.awayRecord ?? old.awayRecord)
            }
            if touched { result[keyPath: keyPath] = LiveEvent(events: carried) }
        }
        return result
    }

    /// A game the schedule still shows as under way that the live feed no longer
    /// carries never got its final tick (the socket was closed in the background, or
    /// the server dropped it with a delta's `removed`, or `/live` already pruned it).
    /// The merge has overwritten the schedule's own copy, so only a schedule refetch can
    /// bring the final back; ask for one, at most every `strandedRefetchInterval`.
    ///
    /// The feed names team-sport games by ESPN id and the schedule by TheSportsDB's, so
    /// a departed game is found in the schedule the way the merge found it (`liveMatches`).
    /// Matching ids alone never found one, and this never fired for those sports.
    ///
    /// A refetch can land before the server's schedule has the final (its live feed
    /// moves faster than its schedule merge), which answers 304 with the game still
    /// under way. So a stranded game is kept and retried on later snapshots until its
    /// row shows done, for up to `strandedRetryWindow`.
    func refetchIfLiveGamesVanished(from snapshot: LiveScore, now: Date = Date()) {
        guard !strandedLiveGames(after: snapshot, now: now).isEmpty else { return }
        if let last = lastStrandedRefetch, now.timeIntervalSince(last) < Self.strandedRefetchInterval { return }
        lastStrandedRefetch = now
        AppLogger.networking.info("A live game left the feed without a final; refetching the schedule")
        getInfo(backgroundRefresh: true)
    }

    /// The bookkeeping half of `refetchIfLiveGamesVanished`: records what `snapshot`
    /// carries and returns the live event IDs of games that have left the feed while
    /// their schedule row still looks under way.
    func strandedLiveGames(after snapshot: LiveScore, now: Date = Date()) -> Set<String> {
        guard let games = totalGames, !games.isEmpty, !isReplaying else { return [] }
        var liveIDs = Set<String>()
        for events in [snapshot.nba?.events, snapshot.mlb?.events, snapshot.soccer?.events,
                       snapshot.nfl?.events, snapshot.nhl?.events, snapshot.golf?.events,
                       snapshot.tennis?.events, snapshot.racing?.events, snapshot.cricket?.events] {
            for game in events ?? [] {
                guard let id = game.idEvent else { continue }
                liveIDs.insert(id)
                strandedSince[id] = nil
                // Only games this process has seen under way: a schedule row the feed
                // never carried (a league without live coverage) must not refetch
                // forever, and the feed's finished and upcoming games aren't news.
                if !game.hasDoneStatus { seenLiveGames[id] = game }
            }
        }
        let gone = seenLiveGames.filter { !liveIDs.contains($0.key) }
        guard !gone.isEmpty else { return [] }

        let goneGames = Array(gone.values)
        var stillUnderway = Set<String>()
        for (index, departed) in Self.liveMatches(live: goneGames, schedule: games) {
            guard let id = departed.idEvent, Self.looksUnderway(games[index], now: now) else { continue }
            stillUnderway.insert(id)
        }
        for id in gone.keys {
            let firstSeenGone = strandedSince[id] ?? now
            // A game that left with its final already merged is done with; so is one that
            // has stayed stranded past the retry window (the server never finished it).
            if !stillUnderway.contains(id) || now.timeIntervalSince(firstSeenGone) > Self.strandedRetryWindow {
                seenLiveGames[id] = nil
                strandedSince[id] = nil
                stillUnderway.remove(id)
            } else {
                strandedSince[id] = firstSeenGone
            }
        }
        return stillUnderway
    }

    static let strandedRefetchInterval: TimeInterval = 90
    /// How long a game that left the feed unfinished keeps asking for the schedule.
    static let strandedRetryWindow: TimeInterval = 20 * 60
    @ObservationIgnored private var lastStrandedRefetch: Date?
    /// Games in the live feed at some point this session, by live event ID, until they
    /// leave it with their row done (or give up, see `strandedSince`).
    @ObservationIgnored private var seenLiveGames: [String: Game] = [:]
    /// When each departed-but-unfinished game was first found gone.
    @ObservationIgnored private var strandedSince: [String: Date] = [:]

    /// Started and not done, by the same rule the rows use: a score or progress
    /// text, no final status, and a start time already past.
    nonisolated static func looksUnderway(_ game: Game, now: Date = Date()) -> Bool {
        guard !game.hasDoneStatus else { return false }
        if let start = game.standardDate, start > now { return false }
        if game.strStatus == "in" { return true }
        return game.intHomeScore != nil || game.intAwayScore != nil || game.strProgress?.isEmpty == false
    }

    /// Which schedule row each live game updates: index into `schedule` → live copy.
    ///
    /// By event ID first (reliable for F1/golf/tennis, where team names change). The
    /// team sports' live feed is ESPN's and carries ESPN ids (`401893011`) while their
    /// schedule rows carry TheSportsDB's (`2592101`), so a live game no row shares an id
    /// with falls back to its fixture: league, both teams, kickoff within three hours
    /// (`LiveFixtureIndex.fixtureMatches`, the rule the Live section and the server's
    /// schedule merge use). Matching by id alone never merged those games at all: the
    /// row kept whatever in-game state the last schedule download had, and showed it
    /// again ("3rd, 2–3") once the finished game left the Live section. The time
    /// window keeps the same matchup on another day (today's Avs–Wild, Tuesday's
    /// Avs–Wild) from taking the score.
    nonisolated static func liveMatches(live: [Game], schedule: [Game]) -> [Int: Game] {
        guard !live.isEmpty, !schedule.isEmpty else { return [:] }
        var liveByEventID: [String: Game] = [:]
        for game in live {
            if let eventID = game.idEvent { liveByEventID[eventID] = game }
        }
        var matches: [Int: Game] = [:]
        var matchedLiveIDs = Set<String>()
        for index in schedule.indices {
            guard let eventID = schedule[index].idEvent, let match = liveByEventID[eventID] else { continue }
            matches[index] = match
            matchedLiveIDs.insert(eventID)
        }
        let unmatched = live.filter { game in
            guard let eventID = game.idEvent else { return true }
            return !matchedLiveIDs.contains(eventID)
        }
        guard !unmatched.isEmpty else { return matches }
        let byFixture = LiveFixtureIndex.fixtureMatches(
            live: unmatched, schedule: schedule, excluding: Set(matches.keys)
        )
        matches.merge(byFixture) { byID, _ in byID }
        return matches
    }

    func mergeLiveIntoSchedule(_ liveScore: LiveScore) {
        guard var games = totalGames, !games.isEmpty else { return }

        let allLive = [liveScore.nba?.events, liveScore.mlb?.events, liveScore.soccer?.events,
                       liveScore.nfl?.events, liveScore.nhl?.events, liveScore.golf?.events,
                       liveScore.tennis?.events, liveScore.racing?.events, liveScore.cricket?.events]
            .compactMap { $0 }.flatMap { $0 }
        guard !allLive.isEmpty else { return }

        let matches = Self.liveMatches(live: allLive, schedule: games)
        guard !matches.isEmpty else { return }

        // Keyed by the game's identity *before* the merge, because that is the identity
        // every derived collection still holds. For a game with an `idEvent` the two are
        // the same, but `Game.id`'s fallback for one without is synthesized from the
        // fixture's fields — including `strAwayTeam`, which the merge below takes from
        // the live feed — so a merge can rename the very key the patch has to match on.
        // Keying on the post-merge id silently patched nothing in that case, leaving the
        // row at its stale score until the next full filter pass.
        var changedByID: [String: Game] = [:]
        for (i, live) in matches.sorted(by: { $0.key < $1.key }) {
            let scheduled = games[i]

            // Only update if the live data has meaningful status (not pre-game)
            guard live.strStatus != "pre" && live.strStatus != "NS" else { continue }

            // Only update if something actually changed. Linescores and the situation
            // count too: a tennis game won mid-set or a new count/runner in baseball
            // moves neither the score nor the status, and skipping those left Browse and
            // team pages with a stale set score and diamond.
            if scheduled.intHomeScore == live.intHomeScore &&
               scheduled.intAwayScore == live.intAwayScore &&
               scheduled.strStatus == live.strStatus &&
               scheduled.strProgress == live.strProgress &&
               scheduled.isCompleted == live.isCompleted &&
               // Compared as the rebuild below would merge them (a nil live copy keeps
               // the scheduled one), so an unchanged game isn't rebuilt every tick.
               scheduled.homeLinescores == (live.homeLinescores ?? scheduled.homeLinescores) &&
               scheduled.awayLinescores == (live.awayLinescores ?? scheduled.awayLinescores) &&
               scheduled.situation == live.situation &&
               // Tennis serve / tiebreak points, and a golf board below an unchanged
               // leader, move nothing above either.
               scheduled.scoreboardExtras == (live.scoreboardExtras ?? scheduled.scoreboardExtras) &&
               scheduled.leaderboardEntries == (live.leaderboardEntries ?? scheduled.leaderboardEntries) { continue }

            games[i] = Game(
                idLiveScore: scheduled.idLiveScore, idEvent: scheduled.idEvent,
                idLeague: scheduled.idLeague,
                idHomeTeam: scheduled.idHomeTeam, idAwayTeam: scheduled.idAwayTeam,
                strHomeTeam: scheduled.strHomeTeam, strAwayTeam: live.strAwayTeam,
                strHomeTeamBadge: live.strHomeTeamBadge ?? scheduled.strHomeTeamBadge,
                strAwayTeamBadge: live.strAwayTeamBadge ?? scheduled.strAwayTeamBadge,
                intHomeScore: live.intHomeScore ?? scheduled.intHomeScore,
                intAwayScore: live.intAwayScore ?? scheduled.intAwayScore,
                strStatus: live.strStatus ?? scheduled.strStatus,
                strProgress: live.strProgress ?? scheduled.strProgress,
                strTimestamp: scheduled.strTimestamp,
                lastPlay: live.lastPlay ?? scheduled.lastPlay,
                homeLinescores: live.homeLinescores ?? scheduled.homeLinescores,
                awayLinescores: live.awayLinescores ?? scheduled.awayLinescores,
                homeLeaders: live.homeLeaders ?? scheduled.homeLeaders,
                awayLeaders: live.awayLeaders ?? scheduled.awayLeaders,
                isCompleted: live.isCompleted ?? scheduled.isCompleted,
                isoDate: scheduled.isoDate,
                leaderboardEntries: live.leaderboardEntries ?? scheduled.leaderboardEntries,
                // Keep the schedule's F1 enrichment (teams, gaps, Q1–Q3, race distance)
                // that a live tick's ESPN-only sessions don't carry.
                sessions: live.sessions?.carryingEnrichment(from: scheduled.sessions) ?? scheduled.sessions,
                venueName: live.venueName ?? scheduled.venueName,
                homeRecord: live.homeRecord ?? scheduled.homeRecord,
                awayRecord: live.awayRecord ?? scheduled.awayRecord,
                circuitInfo: live.circuitInfo ?? scheduled.circuitInfo,
                // Par and hole pars come with the live board; purse / cut only with
                // the schedule's enrichment.
                golfCourseInfo: live.golfCourseInfo?.withContext(from: scheduled.golfCourseInfo) ?? scheduled.golfCourseInfo,
                // College ranks come only from ESPN: a team that drops out of the
                // Top 25 must lose its number, not keep the schedule's stale one.
                homeSeed: Game.mergedSeed(fresh: live.homeSeed, stale: scheduled.homeSeed, idLeague: scheduled.idLeague),
                awaySeed: Game.mergedSeed(fresh: live.awaySeed, stale: scheduled.awaySeed, idLeague: scheduled.idLeague),
                // College football sections key off these; dropping them moved a game
                // out of its conference section the moment it went live.
                homeConference: live.homeConference ?? scheduled.homeConference,
                awayConference: live.awayConference ?? scheduled.awayConference,
                // Tennis: the draw decides which tour view a match appears under, and
                // mixed doubles appears under both. Rebuilding the game without it would
                // drop a live mixed-doubles match out of the Women's tab the moment its
                // first score arrived.
                tournamentName: scheduled.tournamentName ?? live.tournamentName,
                round: scheduled.round ?? live.round,
                drawSlug: scheduled.drawSlug ?? live.drawSlug,
                playoff: live.playoff ?? scheduled.playoff,
                endDate: scheduled.endDate ?? live.endDate,
                // The team page groups by these. Rebuilding without them sent a live
                // playoff game back to "Regular Season" for the duration of the game.
                season: scheduled.season ?? live.season,
                seasonPhase: live.seasonPhase ?? scheduled.seasonPhase,
                // Football's week and soccer's matchday, for the hubs' round grouping.
                sportsDBRound: scheduled.sportsDBRound ?? live.sportsDBRound,
                // Live-only: the live copy's or none, never a stale scheduled one.
                situation: live.situation,
                excitement: live.excitement ?? scheduled.excitement,
                // Whole, so a fresh board's nil winner isn't papered over by a stale one.
                scoreboardExtras: live.scoreboardExtras ?? scheduled.scoreboardExtras,
                homeAbbreviation: live.homeAbbreviation ?? scheduled.homeAbbreviation,
                awayAbbreviation: live.awayAbbreviation ?? scheduled.awayAbbreviation
            )
            changedByID[scheduled.id] = games[i]
        }

        guard !changedByID.isEmpty else { return }
        totalGames = games
        patchDerivedCollections(changedByID: changedByID)
    }

    /// Propagates changed games into every derived collection *in place*, instead of
    /// discarding the caches and re-deriving everything from scratch.
    ///
    /// The old path emptied `gameWithTeamsCache` and `gamesWithTeamsDateCache` and then
    /// ran `filterSports(force: true)`, which re-filters and re-groups `totalGames`,
    /// re-sorts them, resolves `GameWithTeams` for every displayed game against a cache
    /// that was just emptied, and rebuilds the whole per-day cache — twice over, since
    /// `sortByDate` walks the user-preference games a second time. On the main actor,
    /// for every score change, as often as every 2s.
    ///
    /// None of that is needed for a live update. A score change can't move a game into
    /// or out of the filtered set (the filters key off dates and leagues, and the merge
    /// deliberately preserves the scheduled timestamp), and it can't change which teams
    /// a game resolves to — so the existing `GameWithTeams` can keep its teams and swap
    /// only its `game`. Membership and order are therefore untouched, and the update is
    /// O(changed) rather than O(all games).
    ///
    /// The one thing this doesn't reconsider is favourites membership for individual
    /// sports, where `Favorites.matches` consults the leaderboard: a followed player
    /// climbing into a tournament's field mid-round won't pull that tournament into a
    /// favourites-only list until the next full fetch reconciles.
    /// - Parameter changedByID: each changed game, keyed by the identity it had *before*
    ///   the merge — the identity the derived collections are still holding. See the note
    ///   at the call site for why that isn't always the same as the new game's `id`.
    func patchDerivedCollections(changedByID: [String: Game]) {
        guard !changedByID.isEmpty else { return }
        if isFilterPassInFlight {
            patchesDuringFilterPass.merge(changedByID) { _, new in new }
        }

        func patch(_ list: inout [Game]) {
            for index in list.indices {
                if let replacement = changedByID[list[index].id] { list[index] = replacement }
            }
        }
        func patch(_ list: inout [GameWithTeams]) {
            for index in list.indices {
                guard let replacement = changedByID[list[index].id] else { continue }
                list[index] = GameWithTeams(
                    game: replacement,
                    homeTeam: list[index].homeTeam,
                    awayTeam: list[index].awayTeam
                )
            }
        }

        for sport in Array(gamesDict.keys) {
            guard var sportGames = gamesDict[sport] else { continue }
            patch(&sportGames)
            gamesDict[sport] = sportGames
        }
        if var filtered = filteredGames {
            patch(&filtered)
            filteredGames = filtered
        }
        if var favoriteList = favoriteGames {
            patch(&favoriteList)
            favoriteGames = favoriteList
        }
        patch(&favoriteGamesWithTeams)

        for index in sortedGames.indices {
            patch(&sortedGames[index].value)
        }
        for index in sortedGamesWithTeams.indices {
            var sectionGames = sortedGamesWithTeams[index].games
            patch(&sectionGames)
            sortedGamesWithTeams[index] = GameDateSection(
                date: sortedGamesWithTeams[index].date,
                games: sectionGames
            )
        }
        // Merges keep each game's date, so only the changed games' days need patching.
        if var buckets = userPrefGamesByDay {
            let calendar = Calendar.current
            let touchedDays = Set(changedByID.values.compactMap { $0.standardDate.map { calendar.startOfDay(for: $0) } })
            for day in touchedDays {
                guard var dayGames = buckets.days[day] else { continue }
                patch(&dayGames)
                buckets.days[day] = dayGames
            }
            userPrefGamesByDay = buckets
        }
        for key in Array(gamesWithTeamsDateCache.keys) {
            guard var dayGames = gamesWithTeamsDateCache[key] else { continue }
            patch(&dayGames)
            gamesWithTeamsDateCache[key] = dayGames
        }
        dayContentRevision &+= 1
        for (previousID, replacement) in changedByID {
            guard let cached = gameWithTeamsCache[previousID] else { continue }
            let entry = GameWithTeams(
                game: replacement,
                homeTeam: cached.homeTeam,
                awayTeam: cached.awayTeam
            )
            // Re-file under the replacement's own identity. Normally that is the key we
            // just read; when the merge renamed a synthesized id, leaving the entry at
            // the old key would strand it — nothing looks it up again, and the next
            // lookup under the new id would miss and re-resolve the teams.
            if replacement.id != previousID { gameWithTeamsCache[previousID] = nil }
            gameWithTeamsCache[replacement.id] = entry
        }

        // The calendar's memo is keyed off nothing finer than "the games changed", and
        // rebuilding it is lazy, so dropping it is cheap and keeps it honest.
        _calendarGamesCache = nil
        // Live merges keep each game's date and teams, so the next-game ranking holds;
        // swap in the fresh copies rather than rescanning the schedule on every tick
        // (the Mac sidebar asks for every followed team on each render).
        if var nextGames = _nextGameByTeamID {
            for (teamID, game) in nextGames.games {
                if let replacement = changedByID[game.id] { nextGames.games[teamID] = replacement }
            }
            _nextGameByTeamID = nextGames
        }
        rebuildSportCountsCache()
        // The old path reached these through `filterSports`. They're coalesced to at
        // most once a minute now, but they still have to be *asked* for, or the widget
        // snapshot and Spotlight index would only ever refresh from a user-driven
        // filter change or the backgrounding flush.
        scheduleDerivedSideEffects()
    }

    /// Test-only: seed fixture data for snapshot rendering. Bypasses network fetch,
    /// marks state as loaded, and triggers filterSports so derived state (today's
    /// games, sorted sections, etc.) is populated.
    func applySnapshotFixtures(games: [Game], liveEvents: [Game] = [], teams: [Team] = [], f1Standings: F1Standings? = nil, worldCup: WorldCupEnrichment? = nil) {
        networkFetchTask?.cancel()
        networkFetchTask = nil
        self.totalGames = games
        self.liveEvents = liveEvents
        self.teams = teams
        buildTeamLookupCaches()
        if let standings = f1Standings {
            self.f1Standings = standings
        }
        if let worldCup {
            self.worldCup = worldCup
        }
        // Group games by sport so filterSports picks them up
        self.gamesDict = Dictionary(grouping: games, by: { game in
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { return .basketball }
            return SportType(league: league)
        })
        filterSports(force: true, skipLiveUpdate: true)
        networkState = .loaded
    }

    func setGames(result: LiveScore, skipLiveUpdate: Bool = false, skipSideEffects: Bool = false) {
        let perfToken = Perf.begin("setGames")
        defer { Perf.end("setGames", perfToken) }
        latestSchedule = result
        if !applyingLaunchBoard { isShowingLaunchBoard = false }
        // Invalidate caches since games changed
        gameWithTeamsCache.removeAll()
        gamesWithTeamsDateCache.removeAll()

        let snapshotGames = [result.nhl?.events, result.nfl?.events, result.soccer?.events, result.mlb?.events, result.nba?.events, result.golf?.events, result.tennis?.events, result.racing?.events, result.cricket?.events]
            .compactMap({$0})
            .flatMap({$0})
        // Days the user browsed outside the snapshot's window survive a refresh; they
        // used to vanish here and stay blank until relaunch.
        totalGames = reapplyingHistory(to: reapplyingOnDemandDays(to: snapshotGames))
        TeamsManager.shared.updateCollegeTeams(from: result.nfl?.events ?? [])
        if let standings = result.f1Standings {
            f1Standings = standings
        }
        if let wc = result.worldCup {
            worldCup = wc
        }
        filterSports(force: true, skipLiveUpdate: skipLiveUpdate)
    }
    
    // MARK: - On-demand date loading

    /// Days (yyyyMMdd) already fetched on-demand, so we don't re-hit the network
    /// for the same empty day. Not observed — pure bookkeeping.
    @ObservationIgnored private var onDemandFetchedDays: Set<String> = []
    /// The games each on-demand day brought in, keyed by day start, so `setGames` can put
    /// them back after a refresh replaces `totalGames`.
    @ObservationIgnored private var onDemandGamesByDay: [Date: [Game]] = [:]
    @ObservationIgnored private var onDemandDebounce: Task<Void, Never>?

    private static var onDemandDayKeyFormatter: DateFormatter { NetworkHandler.dayKeyFormatter }

    /// Called when the user navigates to a date. If we have no games loaded for
    /// that day (it's outside the cached /schedules window) and we haven't already
    /// fetched it, pull that day's multi-sport schedule on demand and merge it in.
    /// Debounced so rapid scrubbing only fetches the day the user settles on.
    @MainActor
    func ensureGamesLoaded(for date: Date) {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let key = Self.onDemandDayKeyFormatter.string(from: dayStart)
        // The month around a day before the schedule's window, for its neighbours' dots
        // (the day itself comes whole from the fetch below). Not for days inside it:
        // launch would pay for the start of every month.
        if dayStart < Self.historyBoundary() {
            requestHistory(forMonthContaining: dayStart)
        }
        guard !onDemandFetchedDays.contains(key) else { return }

        // The cached /schedules blob is authoritative (and enriched) for the live
        // window — today through ~3 weeks ahead. Within that window only fetch a
        // day that's completely empty. For PAST days and the far future, always
        // fetch: prod prunes/partially-covers those (e.g. soccer present but no
        // basketball), and the old "skip if ANY game that day" check let those
        // gaps stand. The fetch then *replaces* that day (see mergeOnDemandGames),
        // so partial coverage is filled without duplicating.
        let today = calendar.startOfDay(for: Date())
        let daysFromToday = calendar.dateComponents([.day], from: today, to: dayStart).day ?? 0
        let hasGamesThatDay = (totalGames ?? []).contains { game in
            game.standardDate.map { calendar.isDate($0, inSameDayAs: dayStart) } ?? false
        }
        if daysFromToday >= 0, daysFromToday <= 21, hasGamesThatDay { return }

        onDemandDebounce?.cancel()
        onDemandDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            guard !self.onDemandFetchedDays.contains(key) else { return }
            do {
                let result = try await NetworkHandler.getSchedule(forDate: dayStart)
                self.onDemandFetchedDays.insert(key)
                self.mergeOnDemandGames(result, for: dayStart)
            } catch {
                AppLogger.viewModel.error("On-demand schedule fetch failed for \(key): \(error.localizedDescription)")
            }
        }
    }

    /// Merges an on-demand day's games into `totalGames` and rebuilds derived
    /// state. The fetched set is authoritative for `date`, so existing non-World-Cup
    /// games on that day are dropped first (fills gaps + avoids cross-source dupes);
    /// World Cup games are preserved (they carry separate enrichment).
    @MainActor
    private func mergeOnDemandGames(_ result: LiveScore, for date: Date) {
        let incoming = [result.nhl?.events, result.nfl?.events, result.soccer?.events,
                        result.mlb?.events, result.nba?.events, result.golf?.events,
                        result.tennis?.events, result.racing?.events, result.cricket?.events]
            .compactMap { $0 }
            .flatMap { $0 }
        guard !incoming.isEmpty else { return }
        onDemandGamesByDay[Calendar.current.startOfDay(for: date)] = incoming

        let before = totalGames ?? []
        let games = replacingDay(date, with: incoming, in: before)
        guard games.count != before.count || games.map(\.id) != before.map(\.id) else { return }
        gameWithTeamsCache.removeAll()
        gamesWithTeamsDateCache.removeAll()
        totalGames = games
        filterSports(force: true, skipLiveUpdate: true)
    }

    /// `games` with `date`'s games replaced by `incoming` (World Cup games kept: they
    /// carry enrichment the per-day fetch doesn't), without duplicating any ID.
    private func replacingDay(_ date: Date, with incoming: [Game], in games: [Game]) -> [Game] {
        let calendar = Calendar.current
        let worldCupID = String(Leagues.FIFA_World_Cup.rawValue)
        var result = games
        result.removeAll { game in
            game.idLeague != worldCupID
                && (game.standardDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false)
        }
        let existingIDs = Set(result.map(\.id))
        result.append(contentsOf: incoming.filter { !existingIDs.contains($0.id) })
        return result
    }

    // MARK: - Schedule history

    /// Games older than the snapshot's window that screens asked for, by ID. Re-added
    /// after each refresh (`setGames`), so a team page stays complete across live ticks.
    @ObservationIgnored private var historyGames: [String: Game] = [:]
    /// Each distinct ask, fetched once per session (failed asks are forgotten so a
    /// later visit retries). Concurrent asks share the task.
    @ObservationIgnored private var historyTasks: [ScheduleHistoryRequest: Task<Void, Never>] = [:]

    /// Loads `request`'s older games into `totalGames` (and so into every screen that
    /// reads it). Returns once they're merged; cheap to call again.
    @MainActor
    func loadHistory(_ request: ScheduleHistoryRequest) async {
        guard !request.keys.isEmpty, totalGames != nil else { return }
        if let task = historyTasks[request] {
            await task.value
            return
        }
        let task = Task { @MainActor [weak self] in
            let games = await Self.fetchHistory(request)
            guard let self else { return }
            guard let games else {
                self.historyTasks[request] = nil
                return
            }
            self.mergeHistory(games)
        }
        historyTasks[request] = task
        await task.value
    }

    /// Fire-and-forget `loadHistory`, for `onAppear`-style call sites.
    @MainActor
    func requestHistory(_ request: ScheduleHistoryRequest) {
        Task { await loadHistory(request) }
    }

    /// Older games for local days `from...to` across the slices the app shows. A no-op
    /// for days the schedule already covers (the last two weeks and everything ahead).
    @MainActor
    func requestHistory(from: Date, to: Date) {
        let hotStart = Self.historyBoundary()
        guard from < hotStart else { return }
        requestHistory(ScheduleHistoryRequest(keys: ScheduleSliceSync.currentWantedKeys(),
                                              from: from, to: min(to, hotStart)))
    }

    /// The first local day the schedule's slices fully cover (they keep the last two
    /// weeks, by UTC day, so one day of margin).
    nonisolated static func historyBoundary(now: Date = Date()) -> Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: -13, to: calendar.startOfDay(for: now)) ?? now
    }

    /// `requestHistory(from:to:)` for the whole month around `date` (one request per
    /// month, however the user pages).
    @MainActor
    func requestHistory(forMonthContaining date: Date) {
        let calendar = Calendar.current
        guard let month = calendar.dateInterval(of: .month, for: date) else { return }
        requestHistory(from: month.start, to: month.end.addingTimeInterval(-1))
    }

    /// `request` across its keys, concurrently. Nil if any fetch failed.
    private nonisolated static func fetchHistory(_ request: ScheduleHistoryRequest) async -> [Game]? {
        do {
            return try await withThrowingTaskGroup(of: [Game].self) { group in
                for key in request.keys {
                    group.addTask {
                        guard let part = try await NetworkHandler.fetchScheduleHistory(key, request: request) else { return [] }
                        return [part.nhl, part.nfl, part.soccer, part.mlb, part.nba, part.golf,
                                part.tennis, part.racing, part.cricket].compactMap { $0?.events }.flatMap { $0 }
                    }
                }
                var all: [Game] = []
                for try await part in group { all.append(contentsOf: part) }
                return all
            }
        } catch {
            AppLogger.viewModel.error("History fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    @MainActor
    private func mergeHistory(_ games: [Game]) {
        guard !games.isEmpty else { return }
        for game in games where historyGames[game.id] == nil {
            historyGames[game.id] = game
        }
        let before = totalGames ?? []
        let merged = reapplyingHistory(to: before)
        guard merged.count != before.count else { return }
        gameWithTeamsCache.removeAll()
        gamesWithTeamsDateCache.removeAll()
        totalGames = merged
        filterSports(force: true, skipLiveUpdate: true)
    }

    /// `games` plus every history game it doesn't already have. The snapshot's copy of
    /// a game wins: it's the fresher one. Days fetched whole on demand
    /// (`onDemandGamesByDay`) are left to that fetch, which is authoritative for its day
    /// and carries ESPN IDs: adding history's copies would show those games twice.
    private func reapplyingHistory(to games: [Game]) -> [Game] {
        guard !historyGames.isEmpty else { return games }
        let present = Set(games.lazy.map(\.id))
        let calendar = Calendar.current
        let ownedDays = Set(onDemandGamesByDay.keys)
        let missing = historyGames.values.filter { game in
            guard !present.contains(game.id) else { return false }
            guard !ownedDays.isEmpty, let date = game.standardDate else { return true }
            return !ownedDays.contains(calendar.startOfDay(for: date))
        }
        return missing.isEmpty ? games : games + missing
    }

    /// Re-applies the on-demand days the snapshot doesn't own: past days and those more
    /// than three weeks out. Inside the window the snapshot is fresher, so it wins.
    private func reapplyingOnDemandDays(to games: [Game]) -> [Game] {
        guard !onDemandGamesByDay.isEmpty else { return games }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var result = games
        for (day, incoming) in onDemandGamesByDay {
            let offset = calendar.dateComponents([.day], from: today, to: day).day ?? 0
            if offset >= 0 && offset <= 21 {
                // The snapshot now covers it; forget it so a later visit re-checks.
                onDemandGamesByDay[day] = nil
                onDemandFetchedDays.remove(Self.onDemandDayKeyFormatter.string(from: day))
                continue
            }
            result = replacingDay(day, with: incoming, in: result)
        }
        return result
    }

    func handleSports(force: Bool = false) {
        if force {
            totalGames = totalGames?.filter({ game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }) ?? []
            gamesDict = Dictionary(grouping: totalGames ?? [], by: { game in
                SportType(league: Leagues.init(rawValue: Int(game.idLeague!)!)!)
            })
        }
    }
    
    /// Preference reads that are constant across one pass over the game list, resolved
    /// once up front instead of per game.
    ///
    /// `hiddenCompetitions` and `favoritesOnlyCompetitions` are `@AppStorage` properties
    /// of type `[String]`, which reach UserDefaults through the retroactive
    /// `Array: RawRepresentable` conformance — so every *read* pulls a string out of
    /// UserDefaults and runs a freshly allocated `JSONDecoder` over it. They were being
    /// read inside per-game filter closures, in a function that runs several times per
    /// filter pass, in a pass that ran on every live tick. As `Set`s the membership
    /// tests are O(1) as well, rather than a linear scan.
    struct GameFilterContext {
        let hiddenCompetitions: Set<String>
        let favoritesOnlyCompetitions: Set<String>
        let showSoccer: Bool
        let showWorldCup: Bool
        let football: FootballPreference

        init(appStorage: UserDefaultStorage) {
            hiddenCompetitions = Set(appStorage.hiddenCompetitions)
            favoritesOnlyCompetitions = Set(appStorage.favoritesOnlyCompetitions)
            showSoccer = appStorage.shouldShowSoccer
            showWorldCup = appStorage.shouldShowWorldCup
            football = appStorage.footballPreference
        }

        /// Whether a soccer game's league passes the sport-enable gate. Soccer is
        /// admitted when the user has enabled all of Soccer, OR when they've opted into
        /// the World Cup specifically and this is the World Cup league.
        func soccerPassesEnableGate(_ league: Leagues) -> Bool {
            if showSoccer { return true }
            return showWorldCup && league == .FIFA_World_Cup
        }
    }

    // MARK: - Preference filtering (pure, runs off the main actor)

    /// Everything a filter pass reads, captured as values on the main actor so the
    /// pass itself can run in the background. `gamesDict` and the sets are
    /// copy-on-write, so taking the snapshot costs a few retains.
    struct FilterInputs: @unchecked Sendable {
        let gamesDict: [SportType: [Game]]
        let context: GameFilterContext
        let showMLB, showNHL, showGolf, showTennis, showRacing, showCricket: Bool
        let basketball: BasketballPreference
        let favoritesOnlySoccer, favoritesOnlyMLB, favoritesOnlyNBA, favoritesOnlyNFL, favoritesOnlyNHL: Bool
        let favoritesOnlyGolf, favoritesOnlyTennis, favoritesOnlyRacing, favoritesOnlyCricket: Bool
        let coverageGolf: EventCoverage
        let coverageTennis: EventCoverage
        let window: GameDateWindow
        let favorites: FavoritesMatcher
    }

    func makeFilterInputs() -> FilterInputs {
        FilterInputs(
            gamesDict: gamesDict,
            context: GameFilterContext(appStorage: appStorage),
            showMLB: appStorage.shouldShowMLB, showNHL: appStorage.shouldShowNHL,
            showGolf: appStorage.shouldShowGolf, showTennis: appStorage.shouldShowTennis,
            showRacing: appStorage.shouldShowRacing, showCricket: appStorage.shouldShowCricket,
            basketball: appStorage.basketballPreference,
            favoritesOnlySoccer: appStorage.favoritesOnlySoccer, favoritesOnlyMLB: appStorage.favoritesOnlyMLB,
            favoritesOnlyNBA: appStorage.favoritesOnlyNBA, favoritesOnlyNFL: appStorage.favoritesOnlyNFL,
            favoritesOnlyNHL: appStorage.favoritesOnlyNHL, favoritesOnlyGolf: appStorage.favoritesOnlyGolf,
            favoritesOnlyTennis: appStorage.favoritesOnlyTennis, favoritesOnlyRacing: appStorage.favoritesOnlyRacing,
            favoritesOnlyCricket: appStorage.favoritesOnlyCricket,
            coverageGolf: appStorage.coverage(for: .golf),
            coverageTennis: appStorage.coverage(for: .tennis),
            window: GameDateWindow(appStorage: appStorage),
            favorites: favorites.matcher
        )
    }

    func getGamesFromUserPreferences() -> [Game] {
        Self.userPrefGames(makeFilterInputs())
    }

    /// The games the user's sport, league, coverage and favorites settings admit.
    nonisolated static func userPrefGames(_ inputs: FilterInputs) -> [Game] {
        let context = inputs.context
        let favorites = inputs.favorites
        let gamesDict = inputs.gamesDict
        func favoritesFiltered(_ games: [Game], _ favoritesOnly: Bool) -> [Game] {
            applyFavoritesFilter(games, favoritesOnly: favoritesOnly, context: context, favorites: favorites)
        }
        var allGames: [Game] = []
        if context.showSoccer || context.showWorldCup {
            let soccerGames = (gamesDict[.soccer] ?? []).filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                return league.isSoccer
                    && context.soccerPassesEnableGate(league)
                    && !context.hiddenCompetitions.contains(league.leagueName)
            }
            allGames.append(contentsOf: favoritesFiltered(soccerGames, inputs.favoritesOnlySoccer))
        }
        if inputs.showMLB {
            allGames.append(contentsOf: favoritesFiltered(gamesDict[.mlb] ?? [], inputs.favoritesOnlyMLB))
        }
        let basketball = inputs.basketball
        if basketball.isOn, let basketballGames = gamesDict[.basketball] {
            let filtered = basketballGames.filter { game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { return false }
                if !league.isBasketball || context.hiddenCompetitions.contains(league.leagueName) { return false }
                return basketball.admits(league)
            }
            allGames.append(contentsOf: favoritesFiltered(filtered, inputs.favoritesOnlyNBA))
        }
        if context.football.isOn {
            let games = footballGames(gamesDict[.nfl] ?? [], context: context, favorites: favorites)
            allGames.append(contentsOf: favoritesFiltered(games, inputs.favoritesOnlyNFL))
        }
        if inputs.showNHL {
            allGames.append(contentsOf: favoritesFiltered(gamesDict[.hockey] ?? [], inputs.favoritesOnlyNHL))
        }
        if inputs.showGolf {
            let games = applyCoverage(hidingCompetitions(gamesDict[.golf] ?? [], context: context),
                                      coverage: inputs.coverageGolf, favorites: favorites)
            allGames.append(contentsOf: favoritesFiltered(games, inputs.favoritesOnlyGolf))
        }
        if inputs.showTennis {
            let games = applyCoverage(hidingCompetitions(gamesDict[.tennis] ?? [], context: context),
                                      coverage: inputs.coverageTennis, favorites: favorites)
            allGames.append(contentsOf: favoritesFiltered(games, inputs.favoritesOnlyTennis))
        }
        if inputs.showRacing {
            let games = hidingCompetitions(gamesDict[.racing] ?? [], context: context)
            allGames.append(contentsOf: favoritesFiltered(games, inputs.favoritesOnlyRacing))
        }
        if inputs.showCricket {
            let games = hidingCompetitions(gamesDict[.cricket] ?? [], context: context)
            allGames.append(contentsOf: favoritesFiltered(games, inputs.favoritesOnlyCricket))
        }
        return allGames
    }

    /// Games from the football bucket the user wants: NFL and college are switched on
    /// separately, and college is cut down to its coverage (followed teams always pass).
    func footballGames(_ games: [Game], context: GameFilterContext) -> [Game] {
        Self.footballGames(games, context: context, favorites: favorites.matcher)
    }

    nonisolated static func footballGames(_ games: [Game], context: GameFilterContext,
                                          favorites: FavoritesMatcher) -> [Game] {
        games.filter { game in
            guard let league = game.idLeague.flatMap({ Int($0) }).flatMap(Leagues.init(rawValue:)),
                  league.isFootball,
                  !context.hiddenCompetitions.contains(league.leagueName) else { return false }
            return context.football.admits(game) { favorites.matches(game) }
        }
    }

    /// Drops games whose league the user hid in "Visible golf competitions" and the like.
    /// Soccer and basketball do this inline; the individual sports skipped it entirely,
    /// so their per-tour toggles did nothing.
    private func hidingCompetitions(_ games: [Game], context: GameFilterContext) -> [Game] {
        Self.hidingCompetitions(games, context: context)
    }

    nonisolated static func hidingCompetitions(_ games: [Game], context: GameFilterContext) -> [Game] {
        guard !context.hiddenCompetitions.isEmpty else { return games }
        return games.filter { !$0.isInHiddenCompetition(context.hiddenCompetitions) }
    }

    /// Drops tennis/golf events below the user's coverage for `sport` (Grand Slams / big
    /// events / everything). Followed players always pass. No-op for `.everything`.
    func applyCoverage(_ games: [Game], sport: SportType) -> [Game] {
        Self.applyCoverage(games, coverage: appStorage.coverage(for: sport), favorites: favorites.matcher)
    }

    nonisolated static func applyCoverage(_ games: [Game], coverage: EventCoverage,
                                          favorites: FavoritesMatcher) -> [Game] {
        guard coverage != .everything else { return games }
        // Favorite lookup is the expensive half, so only pay it for games coverage drops.
        return games.filter { $0.passesCoverage(coverage) || favorites.matches($0) }
    }

    private func applyFavoritesFilter(_ games: [Game], favoritesOnly: Bool, context: GameFilterContext) -> [Game] {
        Self.applyFavoritesFilter(games, favoritesOnly: favoritesOnly, context: context, favorites: favorites.matcher)
    }

    nonisolated static func applyFavoritesFilter(_ games: [Game], favoritesOnly: Bool, context: GameFilterContext,
                                                 favorites: FavoritesMatcher) -> [Game] {
        if favoritesOnly {
            return games.filter { favorites.matches($0) }
        }
        let perLeague = context.favoritesOnlyCompetitions
        guard !perLeague.isEmpty else { return games }
        return games.filter { game in
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague),
                  perLeague.contains(league.leagueName) else { return true }
            return favorites.matches(game)
        }
    }

    /// The date span the "show games within…" settings admit, as two `Date`s.
    ///
    /// `showGame` decided this per game, and each of its sixteen arms called
    /// `Calendar.dateComponents` — one of the more expensive things in Foundation —
    /// once per game per filter pass, to compare against settings that are fixed for
    /// the whole pass. Resolving the boundaries once turns the per-game test into two
    /// `Date` comparisons.
    ///
    /// The duration bounds are exclusive, derived to match the old whole-unit
    /// arithmetic exactly: `days <= 7` admits anything up to (but not including) 8 days
    /// out, because `dateComponents` truncates. `earliestIsInclusive` covers the one
    /// case where that isn't the rule — see its own note. Equivalence was checked by
    /// sweeping every (past, future, hidePast) combination against the old
    /// implementation at 3-hour granularity over ±400 days: 819,328 cases, no
    /// divergence. The `.sixMonths` future case really does bound at two months — that
    /// quirk is in the original and is preserved here deliberately; this change is
    /// about where the comparison happens, not what it
    /// decides.
    struct GameDateWindow {
        let earliest: Date
        let latest: Date
        /// Whether a game landing exactly on `earliest` is admitted. True only in the
        /// hide-past case, where the old code tested `timeIntervalSinceNow < 0` and so
        /// let a game starting at this very instant through; the duration bounds were
        /// derived from truncating whole-unit arithmetic and are exclusive.
        let earliestIsInclusive: Bool

        init(appStorage: UserDefaultStorage, now: Date = Date()) {
            let calendar = Calendar.current
            earliestIsInclusive = appStorage.hidePastEvents

            if appStorage.hidePastEvents {
                earliest = now
            } else {
                let past = appStorage.hidePastGamesDuration
                let bound: Date?
                switch past {
                case .oneDay:     bound = calendar.date(byAdding: .day, value: -2, to: now)
                case .oneWeek:    bound = calendar.date(byAdding: .day, value: -8, to: now)
                case .twoWeeks:   bound = calendar.date(byAdding: .day, value: -15, to: now)
                case .threeWeeks: bound = calendar.date(byAdding: .day, value: -22, to: now)
                case .oneMonth:   bound = calendar.date(byAdding: .month, value: -2, to: now)
                case .twoMonths:  bound = calendar.date(byAdding: .month, value: -3, to: now)
                case .sixMonths:  bound = calendar.date(byAdding: .month, value: -7, to: now)
                case .oneYear:    bound = calendar.date(byAdding: .month, value: -13, to: now)
                }
                earliest = bound ?? now
            }

            let future = appStorage.durations
            let bound: Date?
            switch future {
            case .oneDay:     bound = calendar.date(byAdding: .day, value: 1, to: now)
            case .oneWeek:    bound = calendar.date(byAdding: .day, value: 8, to: now)
            case .twoWeeks:   bound = calendar.date(byAdding: .day, value: 15, to: now)
            case .threeWeeks: bound = calendar.date(byAdding: .day, value: 22, to: now)
            case .oneMonth:   bound = calendar.date(byAdding: .month, value: 1, to: now)
            case .twoMonths:  bound = calendar.date(byAdding: .month, value: 2, to: now)
            case .sixMonths:  bound = calendar.date(byAdding: .month, value: 2, to: now)
            case .oneYear:    bound = calendar.date(byAdding: .month, value: 12, to: now)
            }
            latest = bound ?? now
        }

        func admits(_ date: Date) -> Bool {
            let passesLowerBound = earliestIsInclusive ? date >= earliest : date > earliest
            return passesLowerBound && date < latest
        }
    }

    func filterAndSortGamesFromUserPreferences(games: [Game]) -> [Game] {
        Self.filterAndSort(games, window: GameDateWindow(appStorage: appStorage))
    }

    /// The games inside the "show games within…" window, in start order.
    nonisolated static func filterAndSort(_ games: [Game], window: GameDateWindow) -> [Game] {
        games.filter { game in
            // `effectiveEndDate` (not `standardDate`) so a multi-session F1 weekend is
            // judged on race day rather than on Friday practice.
            guard let date = game.effectiveEndDate else { return false }
            return window.admits(date)
        }
        .sorted { lhs, rhs in
            lhs.standardDate ?? .now < rhs.standardDate ?? .now
        }
    }
    
    /// Hash of every filter knob that affects which games getGamesFromUserPreferences()
    /// returns. Used to scope `gamesWithTeamsDateCache` so cached `[GameWithTeams]`
    /// entries built under one filter state survive when the user toggles a sport
    /// filter and back.
    private func computeFilterStateHash() -> Int {
        var hasher = Hasher()
        hasher.combine(appStorage.shouldShowSoccer)
        hasher.combine(appStorage.shouldShowWorldCup)
        hasher.combine(appStorage.shouldShowMLB)
        hasher.combine(appStorage.shouldShowNBA)
        hasher.combine(appStorage.shouldShowWNBA)
        hasher.combine(appStorage.shouldShowCBB)
        hasher.combine(appStorage.shouldShowNFL)
        hasher.combine(appStorage.shouldShowCFB)
        hasher.combine(appStorage.cfbSelection)
        hasher.combine(appStorage.shouldShowNHL)
        hasher.combine(appStorage.shouldShowGolf)
        hasher.combine(appStorage.shouldShowTennis)
        hasher.combine(appStorage.shouldShowRacing)
        hasher.combine(appStorage.shouldShowCricket)
        hasher.combine(appStorage.favoritesOnlyNBA)
        hasher.combine(appStorage.favoritesOnlyNFL)
        hasher.combine(appStorage.favoritesOnlyNHL)
        hasher.combine(appStorage.favoritesOnlySoccer)
        hasher.combine(appStorage.favoritesOnlyMLB)
        hasher.combine(appStorage.favoritesOnlyGolf)
        hasher.combine(appStorage.favoritesOnlyTennis)
        hasher.combine(appStorage.favoritesOnlyRacing)
        hasher.combine(appStorage.favoritesOnlyCricket)
        hasher.combine(appStorage.coverageTennis)
        hasher.combine(appStorage.coverageGolf)
        for comp in appStorage.hiddenCompetitions { hasher.combine(comp) }
        for team in favorites.teams { hasher.combine(team) }
        return hasher.finalize()
    }

    func filterSports(searchString: String? = nil, force: Bool = false, skipLiveUpdate: Bool = false, skipSideEffects: Bool = false) {
        let perfToken = Perf.begin("filterSports")
        defer { Perf.end("filterSports", perfToken) }
        fetchMissingSlicesIfNeeded()
        // Refresh filter-state hash so subsequent reads/writes use the right scope.
        currentFilterStateHash = computeFilterStateHash()

        if appStorage.debugMode {
            AppLogger.viewModel.debug("Sports filter changed — NFL:\(self.appStorage.shouldShowNFL) NBA:\(self.appStorage.shouldShowNBA) NHL:\(self.appStorage.shouldShowNHL) Soccer:\(self.appStorage.shouldShowSoccer) MLB:\(self.appStorage.shouldShowMLB) Golf:\(self.appStorage.shouldShowGolf) Tennis:\(self.appStorage.shouldShowTennis) Racing:\(self.appStorage.shouldShowRacing) Cricket:\(self.appStorage.shouldShowCricket)")
        }
        if force {
            totalGames = totalGames?.filter({ game in
                guard let leagueString = game.idLeague,
                      let intLeague = Int(leagueString),
                      let _ = Leagues(rawValue: intLeague) else { return false }
                return true
            }) ?? []
            gamesDict = Dictionary(grouping: totalGames ?? [], by: { game in
                SportType(league: Leagues.init(rawValue: Int(game.idLeague!)!)!)
            })
        }

        // Requests made while a pass is in flight coalesce into the next one; anything
        // one of them asked for (a live update, side effects) still happens.
        pendingFilterOptions.merge(searchString: searchString, skipLiveUpdate: skipLiveUpdate,
                                   skipSideEffects: skipSideEffects)
        let inputs = makeFilterInputs()
        let hash = currentFilterStateHash
        filterGeneration &+= 1
        let generation = filterGeneration

        if Self.filtersSynchronously {
            applyFilterPass(Self.runFilterPass(inputs), filterHash: hash)
            return
        }
        // The pass (preference filter, window, sort, day buckets) used to run here on
        // the main actor: 60-470ms per data change or settings toggle. It now runs on
        // a snapshot in the background; only publishing the result touches main.
        isFilterPassInFlight = true
        filterPassTask?.cancel()
        filterPassTask = Task { @MainActor [weak self] in
            let output = await Task.detached(priority: .userInitiated) {
                GameViewModel.runFilterPass(inputs)
            }.value
            guard let self, !Task.isCancelled, generation == self.filterGeneration else { return }
            self.applyFilterPass(output, filterHash: hash)
        }
    }

    /// The app itself, not tests or an extension (the widget compiles this file too).
    static var prefetchesAtLaunch: Bool {
        !filtersSynchronously && Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Whether filter passes run inline (tests and snapshot fixtures read the results
    /// right after calling `filterSports`).
    static var filtersSynchronously: Bool {
        isSnapshotTesting || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    struct FilterPassOptions {
        var searchString: String?
        var skipLiveUpdate = true
        var skipSideEffects = true
        var isEmpty = true

        mutating func merge(searchString: String?, skipLiveUpdate: Bool, skipSideEffects: Bool) {
            if searchString != nil || isEmpty { self.searchString = searchString }
            self.skipLiveUpdate = self.skipLiveUpdate && skipLiveUpdate
            self.skipSideEffects = self.skipSideEffects && skipSideEffects
            isEmpty = false
        }
    }

    struct FilterPassOutput: @unchecked Sendable {
        let filtered: [Game]
        let sort: SortResult
    }

    @ObservationIgnored private var filterPassTask: Task<Void, Never>?
    @ObservationIgnored private var filterGeneration = 0
    @ObservationIgnored private var pendingFilterOptions = FilterPassOptions()
    /// Live merges that landed while a pass was computing from an older snapshot;
    /// re-applied to its result so scores never step backwards.
    @ObservationIgnored private var patchesDuringFilterPass: [String: Game] = [:]
    @ObservationIgnored private(set) var isFilterPassInFlight = false

    nonisolated static func runFilterPass(_ inputs: FilterInputs) -> FilterPassOutput {
        let userPref = Perf.measure("fs.prefs") { userPrefGames(inputs) }
        let filtered = Perf.measure("fs.filterSort") { filterAndSort(userPref, window: inputs.window) }
        let sort = Perf.measure("fs.sortByDate") { computeSort(filtered: filtered, userPref: userPref) }
        return FilterPassOutput(filtered: filtered, sort: sort)
    }

    private func applyFilterPass(_ output: FilterPassOutput, filterHash: Int) {
        let token = Perf.begin("filterApply")
        defer { Perf.end("filterApply", token) }
        let options = pendingFilterOptions
        pendingFilterOptions = FilterPassOptions()
        isFilterPassInFlight = false

        filteredGames = output.filtered
        // Invalidate the memoized calendar set — it's rebuilt lazily on next access
        // (Calendar/Browse tab), not eagerly here. filterSports is the single
        // chokepoint for every change that affects calendar membership (data
        // fetches and filter/competition toggles), so nil-ing here is sufficient.
        _calendarGamesCache = nil
        _nextGameByTeamID = nil
        rebuildSportCountsCache()
        AppLogger.viewModel.info("Total games: \(self.totalGames?.count ?? 0), filtered: \(self.filteredGames?.count ?? 0)")
        handleSearch(searchString: options.searchString)
        applySort(output.sort, filterHash: filterHash)
        setFavorites()
        // Scores that changed while the pass computed from an older snapshot.
        if !patchesDuringFilterPass.isEmpty {
            let patches = patchesDuringFilterPass
            patchesDuringFilterPass = [:]
            patchDerivedCollections(changedByID: patches)
        }
        if !options.skipLiveUpdate {
            updateLiveData()
        }
        // The widget snapshot, Spotlight reindex, and intent donation are skipped
        // on the throwaway cached launch pass — getInfo()'s fetch reconcile runs
        // moments later and does them once against fresh data, instead of 2-3×.
        guard !options.skipSideEffects else { return }
        scheduleDerivedSideEffects()
    }

    // MARK: - Publishing derived state outside the app

    /// Minimum spacing between runs of the widget-snapshot / Spotlight / Siri work.
    private static let sideEffectMinimumInterval: TimeInterval = 60

    @ObservationIgnored private var lastSideEffectRun: Date = .distantPast
    @ObservationIgnored private var pendingSideEffects: Task<Void, Never>?

    /// Coalesces the work that publishes derived state to the rest of the system.
    ///
    /// Each piece is cheap next to a user action and ruinous next to a live tick: the
    /// widget snapshot is a JSON encode plus an atomic file write, the Spotlight pass
    /// builds a `CSSearchableItem` for every filtered game, and the donation pass walks
    /// two days of fixtures. `mergeLiveIntoSchedule` reaches `filterSports` on every
    /// score change — as often as every 2s on a busy evening — so running them inline
    /// meant running them continuously. WidgetKit also meters reloads against a daily
    /// budget, so hammering it left the widget *staler* than not poking it at all.
    ///
    /// Leading edge: the first call after a quiet period runs at once, so a user
    /// toggling a sport filter sees the widget follow. Calls inside the window collapse
    /// into a single trailing run.
    private func scheduleDerivedSideEffects() {
        let elapsed = Date().timeIntervalSince(lastSideEffectRun)
        if elapsed >= Self.sideEffectMinimumInterval {
            pendingSideEffects?.cancel()
            pendingSideEffects = nil
            runDerivedSideEffects()
            return
        }
        // A run is already queued for the end of this window; it will pick up whatever
        // the latest state is when it fires, so there's nothing to add.
        guard pendingSideEffects == nil else { return }
        let delay = Self.sideEffectMinimumInterval - elapsed
        pendingSideEffects = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pendingSideEffects = nil
            self.runDerivedSideEffects()
        }
    }

    /// Runs the side effects now, ignoring the coalescing window. For moments where
    /// freshness matters more than the budget — notably backgrounding, which is exactly
    /// when the widget snapshot needs to be current.
    func flushDerivedSideEffects() {
        pendingSideEffects?.cancel()
        pendingSideEffects = nil
        runDerivedSideEffects()
    }

    private func runDerivedSideEffects() {
        // A partial schedule must not reach the widget snapshot, Spotlight or the
        // launch board; the full cache's setGames runs these moments later.
        guard !isShowingLaunchBoard else { return }
        lastSideEffectRun = Date()
        writeLaunchBoard()

        // Write trimmed snapshot for widget extension off main actor.
        // With "Hide past events" on (the default) `filteredGames` starts at *now*, so
        // games already under way today would vanish from the widget the moment they
        // tip off. Add today's started games back from the unwindowed preference list.
        var widgetGames = filteredGames ?? []
        if appStorage.hidePastEvents {
            let now = Date()
            let startOfToday = Calendar.current.startOfDay(for: now)
            // Today's day cache already holds exactly the preference-filtered games for
            // today, patched in place by live merges; re-running the full preference
            // filter here cost ~0.5s of main thread per run on a big schedule.
            let startedToday = gamesWithTeams(for: now).lazy.map(\.game).filter { game in
                guard let date = game.standardDate else { return false }
                return date >= startOfToday && date < now
            }
            widgetGames = Array(startedToday) + widgetGames
        }
        let snapshotGames = widgetGames
        let snapshotTeams = teams
        Task.detached(priority: .utility) {
            let changed = WidgetDataStore.writeSnapshot(games: snapshotGames, teams: snapshotTeams)
            #if canImport(WidgetKit) && !WIDGET_EXTENSION
            // Only the widgets that read the snapshot, and only when it changed: this runs
            // after every live tick, and Standings fetches from the network on reload.
            if changed {
                for kind in ["SportsWidget", "GolfLeaderboardWidget", "F1WeekendWidget", "TeamFixtureWidget"] {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            }
            #endif
        }

        // Index games in Spotlight off main actor
        #if !WIDGET_EXTENSION
        let spotlightGames = snapshotGames
        let spotlightFavorites = favorites.teams
        let spotlightSuggested = engagementTracker?.suggestedTeamNames(excluding: spotlightFavorites) ?? []
        Task.detached(priority: .utility) {
            SpotlightIndexer.indexGames(spotlightGames, favorites: spotlightFavorites, suggestedTeams: spotlightSuggested)
        }

        // Donate intents for proactive Siri suggestions
        donateIntents(games: snapshotGames, suggestedTeams: spotlightSuggested)
        #endif
    }
    #if !WIDGET_EXTENSION
    private func donateIntents(games: [Game], suggestedTeams: Set<String> = []) {
        let favoriteTeams = favorites.teams
        let enabledSports = appStorage.enabledSports
        Task.detached(priority: .utility) {
            let manager = IntentDonationManager.shared

            // Donate TrackGameIntent for favorite and suggested teams with upcoming games today/tomorrow
            let calendar = Calendar.current
            let now = Date()
            guard let endDate = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)) else { return }

            for game in games {
                guard let gameDate = game.standardDate,
                      gameDate >= now && gameDate < endDate else { continue }
                let isHomeFav = favoriteTeams.contains(game.strHomeTeam)
                let isAwayFav = favoriteTeams.contains(game.strAwayTeam)
                let isHomeSuggested = suggestedTeams.contains(game.strHomeTeam)
                let isAwaySuggested = suggestedTeams.contains(game.strAwayTeam)
                guard isHomeFav || isAwayFav || isHomeSuggested || isAwaySuggested else { continue }

                let teamName: String
                if isHomeFav {
                    teamName = game.strHomeTeam
                } else if isAwayFav {
                    teamName = game.strAwayTeam
                } else if isHomeSuggested {
                    teamName = game.strHomeTeam
                } else {
                    teamName = game.strAwayTeam
                }
                var intent = TrackGameIntent()
                intent.team = TeamEntity(id: teamName, name: teamName)
                try? await manager.donate(intent: intent)
            }

            // Donate OpenSportIntent for enabled sports
            for sport in enabledSports {
                var intent = OpenSportIntent()
                intent.sport = SportAppEnum(sportType: sport)
                try? await manager.donate(intent: intent)
            }
        }
    }
    #endif

    /// - Parameter userPrefGames: `getGamesFromUserPreferences()` for the current state,
    ///   when the caller already has it (filterSports does), so the pass isn't repeated.
    /// What a filter pass derives from the filtered and preference games: the date
    /// sections and the per-day buckets. Pure, so it runs off the main actor.
    struct SortResult: @unchecked Sendable {
        let limitedSorted: [(key: DateComponents, value: [Game])]
        let gamesByDay: [Date: [Game]]
        let datesWithGames: Set<DateComponents>
    }

    func sortByDate(userPrefGames knownUserPrefGames: [Game]? = nil) {
        let result = Self.computeSort(filtered: filteredGames ?? [],
                                      userPref: knownUserPrefGames ?? getGamesFromUserPreferences())
        applySort(result, filterHash: currentFilterStateHash)
    }

    nonisolated static func computeSort(filtered: [Game], userPref: [Game]) -> SortResult {
        // Bucketed on the local-day index rather than a `DateComponents` key: building
        // and hashing a calendar-carrying `DateComponents` per game was main-thread cost
        // on every filter pass (Sentry SPORTS-CAL-98/9C, under setGames → filterSports).
        // Same buckets, same in-day order, and day-index order is date order.
        var days = LocalDayCache()
        var byDay: [Int: [Game]] = [:]
        for game in filtered {
            // For multi-session events (F1), group by the effective end date (Race day).
            // A golf tournament also has an end date now, but it belongs under its first
            // round rather than jumping to Sunday.
            let gameDate = (game.isRace ? game.effectiveEndDate : game.standardDate) ?? game.standardDate ?? .now
            byDay[days.index(for: gameDate), default: []].append(game)
        }
        let sorted: [(key: DateComponents, value: [Game])] = byDay
            .sorted { $0.key < $1.key }
            .map { (key: days.sectionComponents(forIndex: $0.key), value: $0.value) }

        // Performance: Limit total games displayed to prevent UI freezing
        var limitedSorted: Array<(key: DateComponents, value: Array<Game>)> = []
        var totalCount = 0
        for section in sorted {
            if totalCount >= maxDisplayedGames { break }
            let remainingSlots = maxDisplayedGames - totalCount
            if section.value.count <= remainingSlots {
                limitedSorted.append(section)
                totalCount += section.value.count
            } else {
                // Partial section to reach the limit
                limitedSorted.append((key: section.key, value: Array(section.value.prefix(remainingSlots))))
                break
            }
        }

        // The per-day buckets behind `gamesWithTeams(for:)` and the day strip's dots
        // (`datesWithGames()`), from ALL preference games (not the limited set).
        // Bucketed by integer day index: hashing a calendar-carrying DateComponents
        // (or a Date) per game was most of this loop over 20k+ games.
        var gamesByDayIndex: [Int: [Game]] = [:]
        for game in userPref {
            guard let gameDate = game.standardDate else { continue }
            gamesByDayIndex[days.index(for: gameDate), default: []].append(game)
        }
        var gamesByDay: [Date: [Game]] = Dictionary(minimumCapacity: gamesByDayIndex.count)
        var datesWithGames = Set<DateComponents>(minimumCapacity: gamesByDayIndex.count)
        for (dayIndex, games) in gamesByDayIndex {
            datesWithGames.insert(days.dayComponents(forIndex: dayIndex))
            gamesByDay[days.startOfDay(forIndex: dayIndex)] = games.sorted {
                ($0.standardDate ?? .distantPast) < ($1.standardDate ?? .distantPast)
            }
        }
        return SortResult(limitedSorted: limitedSorted, gamesByDay: gamesByDay, datesWithGames: datesWithGames)
    }

    /// Publishes a `SortResult`; resolves teams only for the (at most 500) listed games.
    private func applySort(_ result: SortResult, filterHash hash: Int) {
        let sortedWithTeams = result.limitedSorted.compactMap { (key, games) -> GameDateSection? in
            let gamesWithTeams = games.compactMap { makeGameWithTeams($0) }
            // Only include sections that have at least one game with team data
            guard !gamesWithTeams.isEmpty else { return nil }
            return GameDateSection(date: key, games: gamesWithTeams)
        }
        // Keep only the current filter generation: the only reader,
        // `gamesWithTeams(for:)`, always looks up `currentFilterStateHash`.
        gamesWithTeamsDateCache = [:]
        userPrefGamesByDay = (hash, result.gamesByDay)
        // After the cache refill: emptying it above clears this memo (see its didSet).
        datesWithGamesCache = (hash, result.datesWithGames)
        dayContentRevision &+= 1

        // Plain assignment: inside `withAnimation` the observation willSet made SwiftUI
        // flush a transaction and update its graph synchronously, in the middle of this
        // pass (most of sortByDate's main-thread time).
        sortedGames = result.limitedSorted
        sortedGamesWithTeams = sortedWithTeams
    }

    func setFavorites() {
        favoriteGames = filteredGames?.filter({favorites.contains($0)})
        // Pre-compute favorites with team data
        favoriteGamesWithTeams = (favoriteGames ?? []).compactMap { makeGameWithTeams($0) }
    }
    
    func resolveGameWithTeams(_ game: Game) -> GameWithTeams? {
        return makeGameWithTeams(game)
    }

    // MARK: - Per-Date Helpers (used by DayPage)

    /// Returns all sport-preference-filtered games for a specific date.
    /// Unlike sortedGamesWithTeams, this does NOT apply time-of-day filtering,
    /// so morning games remain visible in the afternoon.
    func gamesWithTeams(for date: Date) -> [GameWithTeams] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let key = DateCacheKey(date: start, filterHash: currentFilterStateHash)

        // Check date cache first (filled a day at a time, below)
        if let cached = gamesWithTeamsDateCache[key] {
            return cached
        }
        // The day's games are already bucketed: resolve just this day's teams.
        if let buckets = userPrefGamesByDay {
            if buckets.filterHash == key.filterHash {
                let result = (buckets.days[start] ?? []).compactMap { makeGameWithTeams($0) }
                gamesWithTeamsDateCache[key] = result
                return result
            }
            // A filter pass is on its way with the new state: show the previous one
            // for those few ms instead of a full preference pass on the main thread.
            if isFilterPassInFlight {
                return (buckets.days[start] ?? []).compactMap { makeGameWithTeams($0) }
            }
        }

        // Cache miss — compute and store
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let userPrefGames = getGamesFromUserPreferences()
        let result = userPrefGames
            .filter { $0.occursOn(dayStart: start, dayEnd: end) }
            .sorted { ($0.standardDate ?? .distantPast) < ($1.standardDate ?? .distantPast) }
            .compactMap { makeGameWithTeams($0) }
        gamesWithTeamsDateCache[key] = result
        return result
    }

    /// Returns favorite games with teams for a specific date.
    func favoriteGamesWithTeams(for date: Date) -> [GameWithTeams] {
        gamesWithTeams(for: date).filter { favorites.contains($0.game) }
    }

    /// Returns non-favorite games grouped by sport for a specific date.
    func otherGamesBySport(for date: Date) -> [SportType: [GameWithTeams]] {
        let nonFavorites = gamesWithTeams(for: date).filter { !favorites.contains($0.game) }
        var grouped: [SportType: [GameWithTeams]] = [:]
        for gwt in nonFavorites {
            guard let leagueString = gwt.game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            grouped[sport, default: []].append(gwt)
        }
        return grouped
    }

    /// Returns the total number of games for a date across ALL sports (ignoring sport filter preferences).
    func totalGameCount(for date: Date) -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return 0 }
        return (totalGames ?? []).filter { $0.occursOn(dayStart: start, dayEnd: end) }.count
    }

    /// Returns the next upcoming game of a specific sport after a given date.
    /// Searches filteredGames so it respects user sport preferences.
    func nextGame(for sport: SportType, after date: Date) -> Game? {
        let calendar = Calendar.current
        let startOfNextDay = calendar.startOfDay(for: date).addingTimeInterval(86400)
        let key = "\(sport.rawValue)|\(startOfNextDay.timeIntervalSinceReferenceDate)|\(currentFilterStateHash)"
        if let cached = nextGameBySportCache[key] { return cached }
        let next = (filteredGames ?? [])
            .filter { $0.sportType == sport && ($0.standardDate ?? .distantPast) >= startOfNextDay }
            .min(by: { ($0.standardDate ?? .distantFuture) < ($1.standardDate ?? .distantFuture) })
        nextGameBySportCache[key] = next
        return next
    }

    private struct AllGamesDayKey: Equatable {
        let day: Date
        let revision: Int
        let count: Int
    }
    /// One day of `allGamesWithTeams(for:)`: search asks on every keystroke.
    @ObservationIgnored private var allGamesDayCache: (key: AllGamesDayKey, games: [GameWithTeams])?

    /// Every game on a date, sport and favorites preferences ignored, in start order.
    /// Search uses it to say which matches the filters hide. The last day asked for is
    /// memoized until the schedule changes (`dayContentRevision`), so typing doesn't
    /// rescan `totalGames`.
    func allGamesWithTeams(for date: Date) -> [GameWithTeams] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let total = totalGames ?? []
        let key = AllGamesDayKey(day: start, revision: dayContentRevision, count: total.count)
        if let cached = allGamesDayCache, cached.key == key { return cached.games }
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let games = total
            .filter { $0.occursOn(dayStart: start, dayEnd: end) }
            .sorted { ($0.standardDate ?? .distantPast) < ($1.standardDate ?? .distantPast) }
            .compactMap { makeGameWithTeams($0) }
        allGamesDayCache = (key, games)
        return games
    }

    /// Returns games for a date that exist in totalGames but NOT in filteredGames, grouped by sport.
    /// These are the games hidden by sport filter preferences.
    func hiddenGamesBySport(for date: Date) -> [SportType: [GameWithTeams]] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [:] }

        let filteredIDs = Set((filteredGames ?? []).compactMap(\.idEvent))

        let hiddenGames = (totalGames ?? []).filter { game in
            guard let gameDate = game.standardDate else { return false }
            guard gameDate >= start && gameDate < end else { return false }
            // Exclude games already shown (in filteredGames)
            if let eventID = game.idEvent, filteredIDs.contains(eventID) { return false }
            return true
        }

        var grouped: [SportType: [GameWithTeams]] = [:]
        for game in hiddenGames {
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            if let gwt = makeGameWithTeams(game) {
                grouped[sport, default: []].append(gwt)
            }
        }
        return grouped
    }

    /// Pre-computed sport counts per date (avoids recomputing for every day chip).
    /// Keyed by "yyyy-MM-dd" string for fast lookup.
    var sportCountsByDate: [String: [SportType: Int]] = [:]

    /// Rebuilds the sport-counts-per-date cache from filteredGames.
    ///
    /// Runs inside every `filterSports` pass, i.e. on every live tick, over the whole
    /// filtered list (tens of thousands of games). It used to call
    /// `Calendar.startOfDay` *and* `DateFormatter.string(from:)` once per game — both
    /// allocate `DateComponents` and neither is cheap, and together they were the
    /// `_CalendarGregorian.dateComponents` main-thread hang Sentry reports after a
    /// schedule fetch. Those games only span a few hundred distinct days, so the
    /// expensive conversion is memoized per local day and the per-game work drops to
    /// integer arithmetic.
    func rebuildSportCountsCache() {
        var result: [String: [SportType: Int]] = [:]
        var keyCache = DayKeyCache()
        for game in filteredGames ?? [] {
            guard let gameDate = game.standardDate else { continue }
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            let key = keyCache.key(for: gameDate)
            result[key, default: [:]][sport, default: 0] += 1
        }
        sportCountsByDate = result
    }

    /// Memoizes the `Date` → `"yyyy-MM-dd"` local-day-key conversion.
    ///
    /// The day a date falls in is derived arithmetically from its UTC offset, which is
    /// a far cheaper call than `startOfDay`; the formatter only runs the first time a
    /// given day is seen. Correct across DST because the offset is resolved per date
    /// rather than assumed constant.
    struct DayKeyCache {
        private var cache: [Int: String] = [:]
        /// Deliberately the *formatter's* zone, not `Calendar.current.timeZone`: the
        /// bucket index and the string it maps to have to agree on where a day starts.
        private let timeZone = GameViewModel.sportCountDateFormatter.timeZone ?? .current

        mutating func key(for date: Date) -> String {
            let offset = timeZone.secondsFromGMT(for: date)
            let dayIndex = Int(floor((date.timeIntervalSince1970 + Double(offset)) / 86_400))
            if let cached = cache[dayIndex] { return cached }
            let key = GameViewModel.sportCountDateFormatter.string(from: date)
            cache[dayIndex] = key
            return key
        }
    }

    fileprivate static let sportCountDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Returns game counts per sport for a specific date (used for density heatmap on day chips).
    func gameCountsBySport(for date: Date) -> [SportType: Int] {
        let key = Self.sportCountDateFormatter.string(from: date)
        return sportCountsByDate[key] ?? [:]
    }

    /// Returns the set of dates that have sport-preference-filtered games — the same games
    /// `gamesWithTeams(for:)` shows on a day. Not `filteredGames`: that applies the
    /// hide-past window, which marked today and every past day "no games" in the day strip
    /// (dots and VoiceOver) while the pages themselves still listed their games.
    func datesWithGames() -> Set<DateComponents> {
        if let cached = datesWithGamesCache,
           cached.filterHash == currentFilterStateHash || isFilterPassInFlight {
            return cached.dates
        }
        var days = LocalDayCache()
        var dates = Set<DateComponents>()
        for game in getGamesFromUserPreferences() {
            guard let gameDate = game.standardDate else { continue }
            dates.insert(days.dayComponents(forIndex: days.index(for: gameDate)))
        }
        datesWithGamesCache = (currentFilterStateHash, dates)
        return dates
    }

    /// Memoizes the per-local-day `Calendar` conversions for one pass over the games.
    ///
    /// `startOfDay` and `dateComponents` each allocate and neither is cheap; called once
    /// per game over tens of thousands of games they were main-thread hang time on every
    /// filter pass. The games span a few hundred days, so each conversion runs once per
    /// day, keyed by an integer day index derived from the date's UTC offset (resolved
    /// per date, so DST is handled). Results equal the direct `Calendar.current` calls.
    struct LocalDayCache {
        private let calendar = Calendar.current
        private var firstDate: [Int: Date] = [:]
        private var starts: [Int: Date] = [:]
        private var dayComps: [Int: DateComponents] = [:]
        private var sectionComps: [Int: DateComponents] = [:]

        /// The local-day index of `date`; remembers `date` as that day's sample.
        mutating func index(for date: Date) -> Int {
            let offset = calendar.timeZone.secondsFromGMT(for: date)
            let index = Int(floor((date.timeIntervalSince1970 + Double(offset)) / 86_400))
            if firstDate[index] == nil { firstDate[index] = date }
            return index
        }

        /// `calendar.startOfDay(for:)` of the day `index` names.
        mutating func startOfDay(forIndex index: Int) -> Date {
            if let cached = starts[index] { return cached }
            let start = calendar.startOfDay(for: firstDate[index] ?? .now)
            starts[index] = start
            return start
        }

        /// `[.day, .month, .year]` components of the day `index` names.
        mutating func dayComponents(forIndex index: Int) -> DateComponents {
            if let cached = dayComps[index] { return cached }
            let components = calendar.dateComponents([.day, .month, .year], from: firstDate[index] ?? .now)
            dayComps[index] = components
            return components
        }

        /// `[.day, .year, .month, .calendar]` components — the section keys `sortByDate` uses.
        mutating func sectionComponents(forIndex index: Int) -> DateComponents {
            if let cached = sectionComps[index] { return cached }
            let components = calendar.dateComponents([.day, .year, .month, .calendar], from: firstDate[index] ?? .now)
            sectionComps[index] = components
            return components
        }
    }

    // MARK: - Up Next Helpers (used by DayPage empty state)

    /// Returns the next date after `date` that has filtered games.
    func nextDateWithGames(after date: Date) -> Date? {
        let calendar = Calendar.current
        let dayEnd = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date)
        return (filteredGames ?? [])
            .compactMap(\.standardDate)
            .filter { $0 >= dayEnd }
            .min()
            .map { calendar.startOfDay(for: $0) }
    }

    /// Returns the next game involving any favorited team after `date`.
    func nextFavoriteGame(after date: Date, favorites: Favorites) -> GameWithTeams? {
        guard !favorites.teams.isEmpty else { return nil }
        let calendar = Calendar.current
        let dayEnd = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date)
        return (filteredGames ?? [])
            .filter { game in
                guard let gameDate = game.standardDate, gameDate >= dayEnd else { return false }
                return favorites.contains(game)
            }
            .min { ($0.standardDate ?? .distantFuture) < ($1.standardDate ?? .distantFuture) }
            .flatMap { makeGameWithTeams($0) }
    }

    /// Returns a compact summary of filtered games on a date (sport + count), sorted by count descending.
    func gameSummary(for date: Date) -> [(sport: SportType, count: Int)] {
        let games = gamesWithTeams(for: date)
        var counts: [SportType: Int] = [:]
        for gwt in games {
            guard let leagueString = gwt.game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            counts[sport, default: 0] += 1
        }
        return counts
            .map { (sport: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    /// Returns live events for a specific sport regardless of user preferences
    func liveEventsForSport(_ sport: SportType) -> [Game] {
        let events: [Game]?
        switch sport {
        case .soccer:     events = currentLiveInfo?.soccer?.events
        case .basketball: events = currentLiveInfo?.nba?.events
        case .hockey:     events = currentLiveInfo?.nhl?.events
        case .mlb:        events = currentLiveInfo?.mlb?.events
        case .nfl:        events = currentLiveInfo?.nfl?.events
        case .golf:       events = currentLiveInfo?.golf?.events
        case .tennis:     events = currentLiveInfo?.tennis?.events
        case .racing:     events = currentLiveInfo?.racing?.events
        case .cricket:     events = currentLiveInfo?.cricket?.events
        }
        return (events ?? []).filter { game in
            guard let leagueString = game.idLeague,
                  let intLeague = Int(leagueString),
                  let _ = Leagues(rawValue: intLeague) else { return false }
            return true
        }
    }

    private func makeGameWithTeams(_ game: Game) -> GameWithTeams? {
        // The cache is for the teams (the expensive part); the game is always the one
        // passed in. Serving the cached game let a stale copy win: a render during the
        // filter pass that follows a refetch refilled the cache from the old buckets,
        // and finished games kept showing their last live state (Q4) until the next fetch.
        if let cached = gameWithTeamsCache[game.id] {
            return GameWithTeams(game: game, homeTeam: cached.homeTeam, awayTeam: cached.awayTeam)
        }
        let result: GameWithTeams?
        if game.isIndividualSport {
            result = GameWithTeams(game: game, homeTeam: nil, awayTeam: nil)
        } else {
            guard let (homeTeam, awayTeam) = getTeams(for: game) else { return nil }
            result = GameWithTeams(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
        }
        if let result {
            gameWithTeamsCache[result.id] = result
        }
        return result
    }

    /// Public wrapper so World Cup hub views can resolve teams for a game.
    func gameWithTeams(for game: Game) -> GameWithTeams? {
        makeGameWithTeams(game)
    }

    @ObservationIgnored private var _wcGamesCache: [GameWithTeams] = []
    @ObservationIgnored private var _wcGamesCacheSignature: Int = .min

    /// All FIFA World Cup games (league 4429) wrapped with resolved teams, sorted by date.
    ///
    /// Memoized: the WC hero reads this on every body render — including every
    /// WebSocket live tick — and the resolve (sort + `makeGameWithTeams` team
    /// lookups across the whole ~104-match tournament) is far too heavy to redo
    /// each frame. We rebuild only when the WC fixtures or their live state
    /// actually change. The filter + cheap signature hash still run each call so
    /// reading `totalGames` keeps SwiftUI observation wired up.
    var worldCupGamesWithTeams: [GameWithTeams] {
        let wcID = String(Leagues.FIFA_World_Cup.rawValue)
        let wcGames = (totalGames ?? []).filter { $0.idLeague == wcID }

        var hasher = Hasher()
        hasher.combine(wcGames.count)
        for game in wcGames {
            hasher.combine(game.idEvent)
            hasher.combine(game.intHomeScore)
            hasher.combine(game.intAwayScore)
            hasher.combine(game.strStatus)
            hasher.combine(game.strProgress)
        }
        let signature = hasher.finalize()
        if signature == _wcGamesCacheSignature { return _wcGamesCache }

        let resolved = wcGames
            .sorted { ($0.standardDate ?? .distantFuture) < ($1.standardDate ?? .distantFuture) }
            .compactMap { makeGameWithTeams($0) }
        _wcGamesCache = resolved
        _wcGamesCacheSignature = signature
        return resolved
    }

    /// Resolve a World Cup game (and its teams) by ESPN event ID, for bracket navigation.
    func worldCupGameWithTeams(eventID: String) -> GameWithTeams? {
        guard let game = (totalGames ?? []).first(where: { $0.idEvent == eventID }) else { return nil }
        return makeGameWithTeams(game)
    }

    func getTeams(for game: Game) -> (home: Team, away: Team)? {
        let strHomeTeam = game.strHomeTeam
        let strAwayTeam = game.strAwayTeam

        let idHomeTeam = game.idHomeTeam
        let idAwayTeam = game.idAwayTeam

        // Individual sports (golf/tennis) don't have team IDs — create synthetic teams
        guard let idHomeTeam else {
            let homeTeam = Team(idTeam: game.idEvent ?? strHomeTeam, strTeam: strHomeTeam, strTeamShort: nil, strAlternate: nil, strTeamBadge: game.strHomeTeamBadge)
            let awayTeam = Team(idTeam: idAwayTeam ?? game.idEvent ?? strAwayTeam, strTeam: strAwayTeam, strTeamShort: nil, strAlternate: nil, strTeamBadge: game.strAwayTeamBadge)
            return (homeTeam, awayTeam)
        }

        // College football teams aren't in the `/teams` directory. A name lookup there
        // only finds the *basketball* entry of the same school ("Vanderbilt Commodores",
        // ESPN id 238, no abbreviation), which rendered the full name hyphenated across
        // the row and a made-up code ("BCO" for BYU). Build both sides from the game:
        // its own `ncaaf-` ID and ESPN's abbreviation.
        // Cricket sides aren't in the directory either.
        if game.isCollegeFootball || game.isCricket {
            let homeTeam = Team(idTeam: idHomeTeam, strTeam: strHomeTeam, strTeamShort: game.teamCode(home: true), strAlternate: nil, strTeamBadge: game.strHomeTeamBadge)
            let awayTeam = Team(idTeam: game.idAwayTeam ?? strAwayTeam, strTeam: strAwayTeam, strTeamShort: game.teamCode(home: false), strAlternate: nil, strTeamBadge: game.strAwayTeamBadge)
            return (homeTeam, awayTeam)
        }

        guard let idAwayTeam else {
            let homeTeam = Team(idTeam: idHomeTeam, strTeam: strHomeTeam, strTeamShort: nil, strAlternate: nil, strTeamBadge: game.strHomeTeamBadge)
            let awayTeam = Team(idTeam: game.idEvent ?? strAwayTeam, strTeam: strAwayTeam, strTeamShort: nil, strAlternate: nil, strTeamBadge: game.strAwayTeamBadge)
            return (homeTeam, awayTeam)
        }

        // OPTIMIZED: Use O(1) lookup caches first (single hash table access)
        // Validate ID-based matches by name to avoid ESPN ID ↔ TheSportsDB ID collisions

        // Try to find home team using optimized cache
        var foundHomeTeam: Team? = {
            if let byID = teamByID[idHomeTeam], byID.strTeam == strHomeTeam { return byID }
            if let byName = teamByName[strHomeTeam] { return byName }
            // Fallback to legacy lookup (rare)
            if let byID = Team.getTeamInfoFrom(teamDict: self.teamsDict, teamID: idHomeTeam), byID.strTeam == strHomeTeam { return byID }
            return Team.getTeamInfoFrom(teamDict: self.teamsDictName, teamName: strHomeTeam)
        }()

        // Final fallback: Create team from game data if not found. Derive a sensible
        // abbreviation so an unmatched team never renders as first-3-chars ("NEW").
        if foundHomeTeam == nil {
            foundHomeTeam = Team(
                idTeam: idHomeTeam,
                strTeam: strHomeTeam,
                strTeamShort: game.teamCode(home: true),
                strAlternate: nil,
                strTeamBadge: game.strHomeTeamBadge
            )
        }

        // Try to find away team using optimized cache
        var foundAwayTeam: Team? = {
            if let byID = teamByID[idAwayTeam], byID.strTeam == strAwayTeam { return byID }
            if let byName = teamByName[strAwayTeam] { return byName }
            // Fallback to legacy lookup (rare)
            if let byID = Team.getTeamInfoFrom(teamDict: self.teamsDict, teamID: idAwayTeam), byID.strTeam == strAwayTeam { return byID }
            return Team.getTeamInfoFrom(teamDict: self.teamsDictName, teamName: strAwayTeam)
        }()

        // Final fallback: Create team from game data if not found. Derive a sensible
        // abbreviation so an unmatched team never renders as first-3-chars ("NEW").
        if foundAwayTeam == nil {
            foundAwayTeam = Team(
                idTeam: idAwayTeam,
                strTeam: strAwayTeam,
                strTeamShort: game.teamCode(home: false),
                strAlternate: nil,
                strTeamBadge: game.strAwayTeamBadge
            )
        }

        guard let homeTeam = foundHomeTeam, let awayTeam = foundAwayTeam else {
            SentrySDK.capture(error: ModelErrors.unknownTeam(game))
            return nil
        }

        return (homeTeam, awayTeam)
    }

    func retry() {
        networkFetchTask = nil
        getInfo()
    }

    /// Ensures the WebSocket is connected only when there are live or upcoming games.
    /// Call on foreground resume and after schedule updates.
    func ensureWebSocketConnected() {
        // A developer replay owns the socket; don't tear it down or reconnect to live.
        guard !isReplaying else { return }
        if shouldWebSocketBeActive() {
            // The socket's URL says whether it carries college games; reopen it when the
            // user has switched college football on or off since it was opened.
            if webSocketTask != nil, NetworkHandler.socketIncludesCollege != NetworkHandler.wantsCollegeFootball {
                disconnectWebSocket()
            }
            guard webSocketTask == nil else { return }
            wsReconnectAttempts = 0
            handleLiveWebsocket()
        } else {
            disconnectWebSocket()
        }
    }

    /// Returns true if there are live games or games starting within 2 hours.
    private func shouldWebSocketBeActive() -> Bool {
        // Always connect if we already have live events
        if !allLiveEvents.isEmpty { return true }

        let now = Date()
        let twoHoursFromNow = now.addingTimeInterval(2 * 60 * 60)
        let fourHoursAgo = now.addingTimeInterval(-4 * 60 * 60)

        // Check if any filtered game is live or starting soon
        for game in filteredGames ?? [] {
            if game.strStatus == "in" { return true }
            if let date = game.standardDate, date >= fourHoursAgo && date <= twoHoursFromNow {
                return true
            }
        }
        return false
    }

    /// Cleanly disconnects the WebSocket and cancels any pending reconnect.
    private func disconnectWebSocket() {
        restartTimer?.invalidate()
        restartTimer = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }
    
    func handleSearch(searchString: String?) {
        if let searchString, isValidSearchString(searchString: searchString) {
            filteredGames = filteredGames?
                .filter({ game in
                    if game.isIndividualSport {
                        // Anyone in the field, not just the leader in strAwayTeam; tennis
                        // and golf also match the tournament name.
                        return game.strHomeTeam.localizedCaseInsensitiveContains(searchString) ||
                            game.strAwayTeam.localizedCaseInsensitiveContains(searchString) ||
                            (game.tournamentName ?? "").localizedCaseInsensitiveContains(searchString) ||
                            (game.leaderboardEntries ?? []).contains { $0.name.localizedCaseInsensitiveContains(searchString) }
                    }
                    guard let (homeTeam, awayTeam) = getTeams(for: game) else { return false }
                    return (homeTeam.strTeamShort ?? "").localizedCaseInsensitiveContains(searchString) ||
                    (homeTeam.strTeam ?? "").localizedCaseInsensitiveContains(searchString) ||
                    (awayTeam.strTeamShort ?? "").localizedCaseInsensitiveContains(searchString) ||
                    (awayTeam.strTeam ?? "").localizedCaseInsensitiveContains(searchString)
                })
        }
    }
    func isValidSearchString(searchString: String) -> Bool {
        return !searchString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func getInfo(backgroundRefresh: Bool = false) {
        // Guard against concurrent fetches — don't start a new one if already in progress
        guard networkFetchTask == nil else { return }
        // Only show loading spinner if we have no cached data to display
        if !backgroundRefresh {
            networkState = .loading
        }
        restartTimer?.invalidate()
        restartTimer = nil
        networkFetchTask = Task {
            await getData()
            // getData clears this on its happy path; clear again here so a thrown
            // or cancelled fetch can never leave the guard above permanently
            // swallowing every future refresh (foreground + pull-to-refresh alike).
            networkFetchTask = nil
        }
    }

    /// Starts a refresh (or joins the one in flight) and returns when it finishes.
    /// For `.refreshable`, whose spinner should stay up until the data has arrived.
    /// - Parameter backgroundRefresh: see `getInfo(backgroundRefresh:)`.
    func refresh(backgroundRefresh: Bool = true) async {
        getInfo(backgroundRefresh: backgroundRefresh)
        await networkFetchTask?.value
    }

    /// Minimum gap between automatic foreground refreshes.
    static let foregroundRefreshInterval: TimeInterval = 2 * 60

    /// Foreground-resume refresh. Skips the fetch when the last successful one is
    /// recent (app-switcher bounces used to re-download the full schedule each time),
    /// and never shows the loading state over data that's already on screen.
    /// - Parameter now: injectable clock for tests.
    /// - Returns: whether a refresh was started.
    @discardableResult
    func refreshOnForegroundIfNeeded(now: Date = Date()) -> Bool {
        if let last = lastSuccessfulFetch,
           now.timeIntervalSince(last) < Self.foregroundRefreshInterval,
           networkState != .failed,
           Self.backgroundSnapshot == nil {
            refreshLiveScores()
            return false
        }
        let hasData = !(totalGames?.isEmpty ?? true)
        getInfo(backgroundRefresh: hasData)
        return true
    }
    
    /// Just the live snapshot (small), for a resume inside the full-refresh throttle:
    /// scores move in two minutes even when the schedule doesn't.
    /// Its own task, not `networkFetchTask`: a pull to refresh started meanwhile must
    /// still run the full fetch rather than join this one.
    private func refreshLiveScores() {
        guard networkFetchTask == nil, liveRefreshTask == nil, !Self.isSnapshotTesting else { return }
        liveRefreshTask = Task {
            do { try await handleLiveGames() }
            catch { AppLogger.networking.error("Foreground live refresh failed: \(error.localizedDescription)") }
            liveRefreshTask = nil
        }
    }
    @ObservationIgnored private var liveRefreshTask: Task<Void, Never>?

    /// iOS suspends a backgrounded app's socket without closing it, so on return it
    /// looks connected while delivering nothing until its receive timeout (up to 75s),
    /// and `handleLiveGames` defers to it meanwhile. Closing it on the way out means
    /// the resume opens a fresh one, whose first frame is a full snapshot.
    func suspendWebSocketForBackground() {
        guard !isReplaying else { return }
        disconnectWebSocket()
    }

    func dumpCaches() throws {
        teamCache?.deleteAll()
        gameCache?.deleteAll()
        liveCache?.deleteAll()
        try gameCache?.saveToDisk(with: Self.cacheStem(base: "games"))
        try teamCache?.saveToDisk(with: Self.cacheStem(base: "teams"))
        try liveCache?.saveToDisk(with: Self.cacheStem(base: "live"))
        // The schedule cache is gone, so its validator must go too.
        ScheduleETagStore.clear()
        getInfo()
    }
}

extension GameViewModel: @preconcurrency URLSessionWebSocketDelegate {
    /// Delivered on the main queue (the session's `delegateQueue` is `.main`), which
    /// is what makes touching main-actor state and scheduling the reconnect Timer on
    /// the current run loop valid here. Before, a `nil` delegate queue ran this on a
    /// URLSession background queue: the state writes raced main, and the Timer was
    /// added to a run loop that never ran, so the reconnect never fired.
    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        // A socket we replaced or disconnected on purpose also reports its close;
        // only the current one should trigger a reconnect.
        guard self.webSocketTask === webSocketTask else { return }
        // Replay streams end with a close; their receive loop owns that teardown.
        guard !isReplaying else { return }
        self.webSocketTask = nil
        // Only reconnect WebSocket — don't refetch all data
        reconnectWebSocketOnly()
    }
}
#if canImport(ActivityKit) && os(iOS)
extension GameViewModel {
    func configureDataForLiveActivity(game: Game, homeTeam: Team, awayTeam: Team) async throws -> (attributes: LiveSportActivityAttributes, contentState: LiveSportActivityAttributes.ContentState) {
        // Prefer the full team name over the short code. Short codes collide across
        // sports (both Philadelphia 76ers and Philadelphia Flyers use "PHI"), and the
        // widget reads the badge file by exact filename — so an activity attributed
        // as "PHI" will pick up whichever Philly team's badge was cached last. Full
        // team names like "Philadelphia Flyers" are unique and disambiguate cleanly.
        guard let homeTeamName = homeTeam.strTeam ?? homeTeam.strTeamShort,
              let rawAwayTeamName = awayTeam.strTeam ?? awayTeam.strTeamShort else { throw ModelErrors.unknownTeam(game) }
        // Races and golf: the "away team" is the leader when you tap Follow; label the
        // activity with the series ("Formula 1") instead of freezing that driver into its
        // attributes. Golf follows a favourite player in the field by name instead, so the
        // activity (and the server's pushes, which read it back) carries their line.
        let favoriteGolfer = game.golfTour == nil ? nil : (game.leaderboardEntries ?? [])
            .first { favorites.containsPlayer($0.name) }?.name
        let awayTeamName = game.usesLeaderboardActivity
            ? (favoriteGolfer ?? LiveSportActivityAttributes.raceSubtitle(for: game)) : rawAwayTeamName
        let homeShort = game.usesLeaderboardActivity
            ? (game.golfTour != nil ? "GOLF" : LiveActivityRace.seriesCode(for: game)) : homeTeam.strTeamShort
        let awayShort = game.usesLeaderboardActivity ? nil : awayTeam.strTeamShort

        // Download and cache badge images independently (don't require both to succeed)
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.Komodo.SportsCal") {
            await withTaskGroup(of: Void.self) { group in
                for team in [homeTeam, awayTeam] {
                    group.addTask {
                        await Self.downloadAndCacheBadge(team: team, containerURL: containerURL)
                    }
                }
            }
        }

        let initialContentState = LiveSportActivityAttributes.ContentState.make(for: game, standings: f1Standings, following: awayTeamName)
        let activityAttributes = LiveSportActivityAttributes(
            homeTeam: homeTeamName,
            awayTeam: awayTeamName,
            eventID: game.idEvent ?? "",
            homeTeamShort: homeShort,
            awayTeamShort: awayShort,
            displaysHomeFirst: game.displaysHomeFirst ? true : nil,
            homeColorHex: game.isIndividualSport ? nil : game.homeTeamColor,
            awayColorHex: game.isIndividualSport ? nil : game.awayTeamColor,
            homeBadgeURL: game.isIndividualSport ? nil : game.strHomeTeamBadge,
            awayBadgeURL: game.isIndividualSport ? nil : game.strAwayTeamBadge,
            sport: game.sportType?.rawValue
        )
        return (activityAttributes, initialContentState)
    }
    func requestActivity(game: Game, homeTeam: Team, awayTeam: Team) {
        // A Live Activity's score is an Int pair; cricket's "287/6" needs its own payload
        // (TODO: LiveActivityCricket). Until then, no activity rather than a 0–0 one.
        guard !game.isCricket else { return }
        Task { @MainActor in
            do {
                let (activityAttributes, initialContentState) = try await configureDataForLiveActivity(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
                // Use the modern ActivityContent API. relevanceScore matters when multiple
                // activities are alive — iOS picks the highest-scored one for compact and
                // surfaces others as minimal pills. Apple's WWDC samples use small values
                // (e.g. 50, 100); the elapsed-seconds approach I tried earlier was orders
                // of magnitude larger and may have been ignored or clamped.
                //
                // Use the game's start time to differentiate: more recently started ⇒
                // higher relevance ⇒ promoted to compact, with the older one as minimal.
                let staleDate = Date().addingTimeInterval(60 * 60 * 8) // 8h iOS max
                let gameStart = game.standardDate ?? Date()
                let elapsedMinutes = max(0, Date().timeIntervalSince(gameStart) / 60)
                // Score in 0...100, decaying with elapsed minutes. A just-started game
                // scores 100; one that's been live for 100+ minutes scores 0.
                let relevance = max(0, 100 - elapsedMinutes)
                let content = ActivityContent(
                    state: initialContentState,
                    staleDate: staleDate,
                    relevanceScore: relevance
                )

                // Idempotent funnel: iOS ActivityKit does not collapse two requests
                // with identical attributes; calling `request` twice for the same
                // eventID would spawn two activities. Check existing activities
                // first and forward to `update` if one is already alive.
                let existingIDs = Activity<LiveSportActivityAttributes>.activities.map { $0.attributes.eventID }
                switch LiveActivityRequestPlanner.plan(existingEventIDs: existingIDs, for: activityAttributes.eventID) {
                case .updateExisting:
                    guard let existing = Activity<LiveSportActivityAttributes>.activities
                        .first(where: { $0.attributes.eventID == activityAttributes.eventID }) else { return }
                    await existing.update(content)
                    // Re-arm the token listener; the underlying AsyncSequence dedups
                    // re-registrations server-side via the install-ID key.
                    observePushTokenUpdates(for: existing)
                    if appStorage.debugMode {
                        AutoFollowLogger.shared.log("Live activity already present — updated in place for \(activityAttributes.eventID)", level: .info)
                    }
                    AppLogger.liveActivity.info("Idempotent update for existing activity \(activityAttributes.eventID)")
                case .createNew:
                    let activity = try Activity.request(
                        attributes: activityAttributes,
                        content: content,
                        pushType: .token
                    )
                    if appStorage.debugMode {
                        AutoFollowLogger.shared.log("Live activity started, observing push token updates...", level: .success)
                    }
                    observePushTokenUpdates(for: activity)
                    // Telemetry lives in the app target only; ContentView turns
                    // this into the install-once activation event.
                    NotificationCenter.default.post(name: .liveActivityStartedFromApp, object: nil)
                }
            } catch {
                if appStorage.debugMode {
                    AutoFollowLogger.shared.log("Live activity request failed: \(error.localizedDescription)", level: .error)
                }
                AppLogger.liveActivity.error("Failed to request live activity: \(error.localizedDescription)")
            }
        }
    }

    /// Observes push token updates for a single Live Activity and registers with the server.
    /// The token may arrive asynchronously after Activity.request(), so we must use the stream.
    private func observePushTokenUpdates(for activity: Activity<LiveSportActivityAttributes>) {
        let eventID = activity.attributes.eventID
        let homeTeam = activity.attributes.homeTeam
        let awayTeam = activity.attributes.awayTeam
        let isDebug = appStorage.debugMode
        Task.detached {
            for await tokenData in activity.pushTokenUpdates {
                let tokenString = tokenData.map { String(format: "%02x", $0) }.joined()
                if isDebug {
                    await MainActor.run {
                        AutoFollowLogger.shared.log("Push token received for \(homeTeam) vs \(awayTeam): \(tokenString.prefix(12))...", level: .success)
                    }
                }
                AppLogger.liveActivity.info("Registering push token for event \(eventID) (\(homeTeam) vs \(awayTeam)): \(tokenString.prefix(12))...")
                await Self.registerActivityToken(
                    token: tokenString,
                    eventID: eventID,
                    homeTeam: homeTeam,
                    awayTeam: awayTeam,
                    isDebug: isDebug
                )
            }
        }
    }

    /// POSTs a per-activity update token to the server, retrying with backoff.
    /// The previous fire-once POST only logged on failure — a single transient
    /// network error then left the server without the token, so `APNSJob` had
    /// nothing to push to and the Lock Screen activity froze at its start state
    /// until the next foreground re-registration. Retrying closes that window;
    /// WS-reconnect and foreground re-registration remain the longer-term net.
    nonisolated static func registerActivityToken(
        token: String,
        eventID: String,
        homeTeam: String,
        awayTeam: String,
        isDebug: Bool
    ) async {
        let backoffSeconds: [UInt64] = [0, 2, 5, 15, 30]
        for (attempt, delay) in backoffSeconds.enumerated() {
            if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000_000) }
            do {
                try await NetworkHandler.subscribeToLiveActivityUpdate(token: token, eventID: eventID, homeTeam: homeTeam, awayTeam: awayTeam,
                                                                       alerts: activityAlertsAllowed)
                AppLogger.liveActivity.info("Registered activity update token for \(eventID) (attempt \(attempt + 1))")
                if isDebug {
                    await MainActor.run {
                        AutoFollowLogger.shared.log("Server registered activity token OK (\(homeTeam) vs \(awayTeam))", level: .success)
                    }
                }
                return
            } catch {
                AppLogger.liveActivity.error("Activity token registration attempt \(attempt + 1) failed for \(eventID): \(error.localizedDescription)")
                if isDebug {
                    await MainActor.run {
                        AutoFollowLogger.shared.log("Activity token registration attempt \(attempt + 1) failed: \(error.localizedDescription)", level: .error)
                    }
                }
            }
        }
        AppLogger.liveActivity.error("Gave up registering activity token for \(eventID) after \(backoffSeconds.count) attempts — will retry on WS reconnect / foreground")
    }

    /// Re-registers push tokens for any already-running Live Activities (e.g. after app relaunch).
    func observeLiveActivities() {
        for activity in Activity<LiveSportActivityAttributes>.activities {
            AppLogger.liveActivity.info("Re-observing existing activity for event \(activity.attributes.eventID)")
            observePushTokenUpdates(for: activity)
            // Backfill badges for activities started via push-to-start, where the opponent
            // may not have been a favorite and thus never cached.
            cacheBadgesForActivity(activity)
        }
    }

    /// Long-running observer that hands every newly-spawned Live Activity off to
    /// `observePushTokenUpdates` for token registration. Critical for the
    /// background-launch case: when a push-to-start arrives, iOS wakes the app
    /// process and creates the Activity, but the user never foregrounds. Without
    /// this listener, the per-activity push token would only be POSTed to the
    /// server once the user opened the app, and the activity would sit at its
    /// initial state with no updates until then.
    ///
    /// Called once from `SportsCalApp.init()` so the subscription is alive
    /// before iOS creates the push-to-start activity. The Task lives for the
    /// whole process lifetime; iOS will stop scheduling us once the activity
    /// stream is idle and the background-launch budget runs out.
    func startActivityUpdatesListener() {
        AppLogger.liveActivity.info("Starting Activity<>.activityUpdates listener for background push-to-start handling")
        Task.detached(priority: .userInitiated) { [weak self] in
            for await activity in Activity<LiveSportActivityAttributes>.activityUpdates {
                AppLogger.liveActivity.info("[activityUpdates] new activity for event \(activity.attributes.eventID) — observing push token")
                await self?.reconcileDuplicateActivities(for: activity)
                await MainActor.run {
                    self?.observePushTokenUpdates(for: activity)
                    self?.cacheBadgesForActivity(activity)
                }
            }
        }
    }

    /// Race-resolution for the case where a user-initiated `Activity.request`
    /// and a server-initiated push-to-start both land for the same eventID.
    /// ActivityKit will surface both; we keep one and end the rest.
    ///
    /// Tiebreaker: prefer the activity that already has a push token (the
    /// server can only drive updates on that one). If multiple or none have
    /// tokens, keep the oldest by `activity.id` (stable, no clock skew).
    @MainActor
    private func reconcileDuplicateActivities(for newlySpawned: Activity<LiveSportActivityAttributes>) async {
        let eventID = newlySpawned.attributes.eventID
        let group = Activity<LiveSportActivityAttributes>.activities
            .filter { $0.attributes.eventID == eventID }
        guard group.count > 1 else { return }

        let keeper = group.first(where: { $0.pushToken != nil })
            ?? group.min(by: { $0.id < $1.id })!
        for activity in group where activity.id != keeper.id {
            AppLogger.liveActivity.info("[reconcile] ending duplicate activity \(activity.id) for event \(eventID), keeping \(keeper.id)")
            if appStorage.debugMode {
                AutoFollowLogger.shared.log("Ended duplicate live activity for \(eventID)", level: .info)
            }
            await activity.end(activity.content, dismissalPolicy: .immediate)
        }
    }

    /// Whether Live Activities may alert on scores and clutch moments: a Pro perk
    /// (`ProFeature.goalAlerts`). Read at send time, so a retry after a purchase gets it.
    /// The widget extension never registers tokens.
    nonisolated static var activityAlertsAllowed: Bool {
        #if WIDGET_EXTENSION
        return false
        #else
        return SubscriptionManager.shared.canUse(.goalAlerts)
        #endif
    }

    /// Re-POSTs the current pushToken for every active Live Activity to the server,
    /// refreshing the Redis registration TTL. Call from foreground transitions and the
    /// BGAppRefresh handler — without this, a quiet stretch (or a denied background grant)
    /// can let the server-side registration expire and silence the activity.
    func reRegisterAllActivityTokens() {
        let isDebug = appStorage.debugMode
        for activity in Activity<LiveSportActivityAttributes>.activities {
            guard let tokenData = activity.pushToken else { continue }
            let tokenString = tokenData.map { String(format: "%02x", $0) }.joined()
            let eventID = activity.attributes.eventID
            let homeTeam = activity.attributes.homeTeam
            let awayTeam = activity.attributes.awayTeam
            AppLogger.liveActivity.info("Re-registering activity token for \(eventID): \(tokenString.prefix(12))...")
            Task.detached {
                await Self.registerActivityToken(
                    token: tokenString,
                    eventID: eventID,
                    homeTeam: homeTeam,
                    awayTeam: awayTeam,
                    isDebug: isDebug
                )
            }
        }
    }

    /// Resolves `homeTeam`/`awayTeam` attribute strings back to `Team` objects so their
    /// badges can be cached.
    ///
    /// Prefers eventID-based resolution: looking the game up by `eventID` and using its
    /// `getTeams(for:)` result eliminates the "Philly" ambiguity — a name lookup of "Philly"
    /// could resolve to either the 76ers or the Flyers (whichever was indexed last), but the
    /// game's own team IDs are unambiguous. Falls back to name lookup only when the activity's
    /// eventID isn't in our current data set (e.g., a stale activity from a previous app run).
    ///
    /// Also writes a copy of the badge under the literal attribute string. The widget reads
    /// the badge file by exact filename (`attributes.awayTeam`), so if the activity was
    /// started with a name that isn't `strTeam`/`strTeamShort`, the literal-name copy
    /// ensures the widget still finds an image instead of falling back to initials.
    private func cacheBadgesForActivity(_ activity: Activity<LiveSportActivityAttributes>) {
        let eventID = activity.attributes.eventID
        let homeTeam = activity.attributes.homeTeam
        let awayTeam = activity.attributes.awayTeam
        Task {
            guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.Komodo.SportsCal") else { return }
            let missing = { [homeTeam, awayTeam].contains { !FileManager.default.fileExists(atPath: containerURL.appendingPathComponent($0).path) } }
            guard missing() else { return }
            defer {
                // The card was drawn before the logos existed; re-send the same content
                // so it redraws with them instead of waiting for the next score change.
                Task { await activity.update(activity.content) }
            }

            // A push-started activity wakes the app before any games have loaded: the
            // attributes carry the logo URLs, so fetch those directly.
            for (name, url) in [(homeTeam, activity.attributes.homeBadgeURL), (awayTeam, activity.attributes.awayBadgeURL)] {
                guard let url, !FileManager.default.fileExists(atPath: containerURL.appendingPathComponent(name).path) else { continue }
                await Self.downloadBadge(from: url, names: [name], containerURL: containerURL)
            }
            guard missing() else { return }

            // Prefer eventID-based resolution — sport context disambiguates short names.
            let allGames = (totalGames ?? []) + allLiveEvents
            if !eventID.isEmpty,
               let game = allGames.first(where: { $0.idEvent == eventID }),
               let (resolvedHome, resolvedAway) = getTeams(for: game) {
                await Self.writeBadge(name: homeTeam, team: resolvedHome, containerURL: containerURL)
                await Self.writeBadge(name: awayTeam, team: resolvedAway, containerURL: containerURL)
                return
            }

            // Fallback: name lookup. Ambiguous for shared shorthand like "Philly", but
            // better than no badge at all.
            for name in [homeTeam, awayTeam] {
                guard let team = teamByName[name] ?? teamsDictName[name]?.first else { continue }
                await Self.writeBadge(name: name, team: team, containerURL: containerURL)
            }
        }
    }

    /// Writes the team's badge under its canonical names AND a literal copy at `name`,
    /// covering the case where the activity attribute string isn't a canonical name.
    private static func writeBadge(name: String, team: Team, containerURL: URL) async {
        await downloadAndCacheBadge(team: team, containerURL: containerURL)
        let literalURL = containerURL.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: literalURL.path),
           let canonicalName = team.strTeam ?? team.strTeamShort {
            let canonicalURL = containerURL.appendingPathComponent(canonicalName)
            if let data = try? Data(contentsOf: canonicalURL) {
                try? data.write(to: literalURL)
            }
        }
    }
    
    /// Registers for push-to-start Live Activity tokens and sends them to the server
    /// along with the user's favorite teams and auto-followed event IDs.
    ///
    /// Runs after every schedule fetch, so it must be idempotent: the token listener
    /// and the favorites/college observers start once per view model. Each call used
    /// to start another endless `pushToStartTokenUpdates` loop (every loop re-sends the
    /// current token at once) and add two more observers, so after N fetches every
    /// token callback or favorites change sent N registrations: one install sent
    /// ~1,500 in a day, all rejected by the server's write limit.
    func registerPushToStartIfNeeded() {
        guard currentPushToStartPayload() != nil else { return }

        if appStorage.debugMode {
            AutoFollowLogger.shared.log("Registering push-to-start (favorites: \(favorites.teams.count), events: \(appStorage.autoFollowEventIDs.count))")
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if pushToStartTokenTask == nil {
            pushToStartTokenTask = Task { @MainActor [weak self] in
                for await token in Activity<LiveSportActivityAttributes>.pushToStartTokenUpdates {
                    guard let self else { return }
                    let tokenString = token.map { String(format: "%02x", $0) }.joined()
                    self.currentPushToStartToken = tokenString
                    if self.appStorage.debugMode {
                        AutoFollowLogger.shared.log("Got push-to-start token: \(tokenString.prefix(12))...", level: .success)
                    }
                    await self.postPushToStartRegistration(token: tokenString, reason: "token")
                }
            }
        } else if let token = currentPushToStartToken {
            // Already listening: just make sure the server has the current state.
            // Skipped as a duplicate unless something changed or it's been a while.
            Task { @MainActor in await self.postPushToStartRegistration(token: token, reason: "fetch") }
        }

        guard pushToStartObservers.isEmpty else { return }
        // Re-register when favorites change, or college football is switched on or off
        // (the registration says whether this install wants college Live Activities).
        for name in [Notification.Name.favoritesDidChange, .collegeFootballSwitchDidChange] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.sendPushToStartRegistration()
                }
            }
            pushToStartObservers.append(observer)
        }
    }

    /// Pure registration decision for the current app state — see
    /// `PushToStartRegistrationPlanner` for the rules.
    func currentPushToStartPayload() -> PushToStartPayload? {
        PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: appStorage.autoFollowFavorites,
            favoriteTeams: favorites.pushToStartKeys,
            autoFollowEventIDs: appStorage.autoFollowEventIDs
        )
    }

    /// The one place a push-to-start registration is sent. Drops a request identical to
    /// the last one sent (same token, favorites, events and college flag) for
    /// `PushToStartRegistrationPlanner.repeatInterval`, so bursts collapse to one.
    @MainActor
    private func postPushToStartRegistration(token: String, reason: String) async {
        let payload = currentPushToStartPayload()
        let favoritesList = payload?.favorites ?? []
        let eventIDs = payload?.eventIDs ?? []
        let key = PushToStartRegistrationPlanner.key(
            token: token, payload: payload, collegeFootball: NetworkHandler.wantsCollegeFootball,
            server: NetworkHandler.baseURL()
        )
        let now = Date()
        guard PushToStartRegistrationPlanner.shouldSend(key: key, last: lastPushToStartRegistration, now: now) else {
            if appStorage.debugMode {
                AutoFollowLogger.shared.log("Push-to-start unchanged, not re-sent (\(reason))")
            }
            return
        }
        // Claimed before the await so a second caller in the same burst sees it.
        lastPushToStartRegistration = (key, now)
        do {
            try await NetworkHandler.registerPushToStart(token: token, favorites: favoritesList, eventIDs: eventIDs)
            if appStorage.debugMode {
                AutoFollowLogger.shared.log("Server registered push-to-start OK (\(reason))", level: .success)
            }
            AppLogger.liveActivity.info("Registered push-to-start token with \(favoritesList.count) favorites, \(eventIDs.count) auto-follow events")
            PushRegistrationDiagnostics.shared.recordSuccess(
                env: NetworkHandler.resolvedEnvironment,
                tokenPrefix: String(token.prefix(12)),
                liveActivities: Activity<LiveSportActivityAttributes>.activities.count
            )
        } catch {
            // Let the next trigger retry instead of waiting out the repeat interval.
            if lastPushToStartRegistration?.key == key { lastPushToStartRegistration = nil }
            if appStorage.debugMode {
                AutoFollowLogger.shared.log("Server registration failed: \(error.localizedDescription)", level: .error)
            }
            AppLogger.liveActivity.error("Failed to register push-to-start: \(error.localizedDescription)")
            PushRegistrationDiagnostics.shared.recordFailure(
                env: NetworkHandler.resolvedEnvironment,
                tokenPrefix: String(token.prefix(12)),
                error: error.localizedDescription
            )
        }
    }

    /// Sends the current push-to-start token, favorites, and auto-follow event IDs to the server.
    private func sendPushToStartRegistration() {
        guard currentPushToStartPayload() != nil else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if let cachedToken = currentPushToStartToken {
            Task { @MainActor in await self.postPushToStartRegistration(token: cachedToken, reason: "changed") }
        } else {
            // No token yet: the listener sends one as soon as it arrives, with the
            // state as it is then. Make sure the listener is running.
            registerPushToStartIfNeeded()
        }
    }

    /// Keeps `autoFollowEventIDs` in sync with the one-tap "Follow World Cup" toggle.
    /// `followWorldCup` is the source of truth; the concrete WC event IDs are recomputed
    /// from the current game list each fetch so new knockout fixtures get followed as the
    /// bracket fills in (and so date-based cleanup doesn't permanently drop them).
    /// Re-registers push-to-start only when the followed set actually changes.
    func reconcileWorldCupFollows() {
        guard appStorage.followWorldCup else { return }
        let wcIDs = appStorage.worldCupEventIDsToFollow(from: totalGames ?? [])
        guard !wcIDs.isEmpty else { return }
        let existing = appStorage.autoFollowEventIDs
        let missing = wcIDs.subtracting(existing)
        guard !missing.isEmpty else { return }
        appStorage.autoFollowEventIDs = existing.union(missing)
        if appStorage.debugMode {
            AutoFollowLogger.shared.log("Follow World Cup: added \(missing.count) matches to auto-follow", level: .success)
        }
        sendAutoFollowRegistration()
    }

    /// Keeps `autoFollowEventIDs` holding every game the auto-follow helpers call for:
    /// NFL night games in the windows picked under Settings › Notifications (Thursday,
    /// Sunday, Monday night) and every game of the playoffs picked there (NFL, College
    /// Football Playoff), so each starts a Live Activity on its own. One pass for every
    /// helper, so switching one off drops only games no other helper still wants. Runs
    /// after every fetch, so flexed games, newly set matchups and kickoff times are
    /// picked up, and right after a toggle changes. Re-registers push-to-start only
    /// when the followed set actually changes.
    func reconcileAutoFollowHelpers() {
        let games = totalGames ?? []
        let slots = appStorage.autoFollowPrimetimeSlots
        let playoffs = appStorage.autoFollowPlayoffs
        let added = appStorage.helperAddedEventIDs
        guard !slots.isEmpty || !playoffs.isEmpty || !added.isEmpty else { return }
        let wanted = AutoFollowHelpers.wantedEventIDs(in: games, slots: slots, playoffs: playoffs)
        let known = Set(games.compactMap(\.idEvent))
        let followed = appStorage.autoFollowEventIDs
        let next = AutoFollowHelpers.reconcile(followed: followed, added: added, wanted: wanted, known: known)
        if next.added != added { appStorage.helperAddedEventIDs = next.added }
        guard next.followed != followed else { return }
        appStorage.autoFollowEventIDs = next.followed
        if appStorage.debugMode {
            AutoFollowLogger.shared.log("Big games: now following \(next.added.count) prime-time and playoff games", level: .success)
        }
        sendAutoFollowRegistration()
    }

    /// Called from AutoFollowButton when the user toggles auto-follow for a game.
    func sendAutoFollowRegistration() {
        if appStorage.debugMode {
            AutoFollowLogger.shared.log("Re-registering push-to-start (auto-follow changed)")
        }
        sendPushToStartRegistration()
    }

    /// Pre-caches badge images for specific teams to the app group container.
    func preCacheBadges(homeTeam: Team, awayTeam: Team) {
        Task {
            guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.Komodo.SportsCal") else { return }
            for team in [homeTeam, awayTeam] {
                await Self.downloadAndCacheBadge(team: team, containerURL: containerURL)
            }
        }
    }

    /// One-shot purge of every top-level file in the App Group container. Earlier
    /// versions of `downloadAndCacheBadge` wrote each team's badge under every
    /// alternate name, which caused cross-team file collisions on shared shorthand
    /// like "Philly", "PHI", or "NY" — whichever team was cached last won. Existing
    /// installs still have those polluted files on disk; this purges them once so
    /// the new canonical-name-only caching can rewrite cleanly. Self-disables via
    /// the `badgePurgeV3` UserDefaults flag.
    static func purgeStaleAppGroupBadgesIfNeeded() {
        let defaults = UserDefaults(suiteName: "group.Komodo.SportsCal")
        guard defaults?.bool(forKey: "badgePurgeV3") != true else { return }
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.Komodo.SportsCal") {
            let fm = FileManager.default
            if let contents = try? fm.contentsOfDirectory(
                at: containerURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in contents {
                    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if !isDirectory {
                        try? fm.removeItem(at: url)
                    }
                }
            }
        }
        defaults?.set(true, forKey: "badgePurgeV3")
        AppLogger.liveActivity.info("Purged stale App Group badge files (one-shot v3)")
    }

    /// Pre-caches badge images for all favorite teams to the app group container.
    func preCacheFavoriteTeamBadges() {
        let autoFollow = appStorage.autoFollowEventIDs
        guard !favorites.teams.isEmpty || !autoFollow.isEmpty else { return }

        Task {
            guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.Komodo.SportsCal") else { return }

            // Resolve teams on the main actor before fanning out — teamByName is main-isolated.
            let teams = favorites.teams.compactMap { teamByName[$0] }
            // Every game the server might start an activity for in the next two days
            // (a favourite plays, or it's auto-followed): both sides, opponents and
            // college teams included, saved under the names the activity will carry.
            let now = Date()
            let horizon = now.addingTimeInterval(48 * 60 * 60)
            let sides: [(name: String, team: Team)] = (totalGames ?? []).filter { game in
                guard !game.isIndividualSport, let start = game.standardDate,
                      start > now.addingTimeInterval(-4 * 60 * 60), start < horizon else { return false }
                return favorites.contains(game) || game.idEvent.map(autoFollow.contains) == true
            }.flatMap { game -> [(name: String, team: Team)] in
                guard let (home, away) = getTeams(for: game) else { return [] }
                return [(game.strHomeTeam, home), (game.strAwayTeam, away)]
            }
            await withTaskGroup(of: Void.self) { group in
                for team in teams {
                    group.addTask {
                        await Self.downloadAndCacheBadge(team: team, containerURL: containerURL)
                    }
                }
                for side in sides {
                    group.addTask {
                        await Self.writeBadge(name: side.name, team: side.team, containerURL: containerURL)
                    }
                }
            }
        }
    }

    /// Downloads a team's badge and writes it to the app group container under every name
    /// the widget might look up by (short name AND full name). Server push-to-start attributes
    /// use full team names while locally-started activities use short names — caching under both
    /// ensures the widget finds the badge regardless of which path started the activity.
    static func downloadAndCacheBadge(team: Team, containerURL: URL) async {
        // Only cache under canonical names (`strTeamShort`, `strTeam`). Alternates
        // get shared between teams — e.g., both "Philadelphia 76ers" and
        // "Philadelphia Flyers" list "Philly" as an alternate, so writing under
        // alternates causes the second-cached team to overwrite the first and the
        // wrong logo shows up in the widget. The activity-side path
        // (`cacheBadgesForActivity`) writes a per-activity literal-name copy when
        // the attribute string isn't canonical, which preserves Brighton-style
        // recovery without the cross-sport collision.
        let fileNames = Set([team.strTeamShort, team.strTeam].compactMap { $0 }.filter { !$0.isEmpty })
        guard !fileNames.isEmpty else { return }

        // Skip if already cached under all names
        if fileNames.allSatisfy({ FileManager.default.fileExists(atPath: containerURL.appendingPathComponent($0).path) }) {
            return
        }

        guard let badgeString = team.strTeamBadge else { return }
        await downloadBadge(from: badgeString, names: Array(fileNames), containerURL: containerURL)
    }

    /// Downloads a logo, shrinks it to at most 180px (Live Activities run under a
    /// tight memory cap and ESPN logos come at 500px), and writes it under each name.
    static func downloadBadge(from badgeString: String, names: [String], containerURL: URL) async {
        guard let badgeURL = URL(string: badgeString.contains("thesportsdb.com") ? badgeString + "/tiny" : badgeString) else { return }
        do {
            let (data, _) = try await URLSession.shared.data(for: URLRequest(url: badgeURL, cachePolicy: .returnCacheDataElseLoad))
            guard let image = UIImage(data: data) else {
                AppLogger.liveActivity.notice("Badge data is not a valid image for \(names.joined(separator: ","))")
                return
            }
            let output = downsizedPNG(image, maxPixels: 180) ?? data
            for name in names {
                try? output.write(to: containerURL.appendingPathComponent(name))
            }
        } catch {
            AppLogger.liveActivity.notice("Badge download failed for \(names.joined(separator: ",")): \(error.localizedDescription)")
        }
    }

    private static func downsizedPNG(_ image: UIImage, maxPixels: CGFloat) -> Data? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > maxPixels else { return nil }
        let ratio = maxPixels / longest
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: (pixelWidth * ratio).rounded(), height: (pixelHeight * ratio).rounded())
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Client-side fallback: auto-start Live Activity for auto-followed games that go live
    func checkAutoFollowedGamesForLiveStart() {
        let autoFollowIDs = appStorage.autoFollowEventIDs
        guard !autoFollowIDs.isEmpty else { return }

        var allLive = liveEvents
        if appStorage.debugMode {
            allLive += debugFakeGames.filter { $0.strStatus == "in" }
            AutoFollowLogger.shared.log("Checking \(autoFollowIDs.count) auto-follow IDs against \(allLive.count) live events")
        }

        for game in allLive {
            guard let eventID = game.idEvent,
                  autoFollowIDs.contains(eventID),
                  game.strStatus == "in" else { continue }

            // Don't start if already following
            if Activity<LiveSportActivityAttributes>.activities.contains(where: { $0.attributes.eventID == eventID }) {
                continue
            }

            guard let (homeTeam, awayTeam) = getTeams(for: game) else { continue }
            if appStorage.debugMode {
                AutoFollowLogger.shared.log("Auto-starting live activity for \(eventID) (\(game.strHomeTeam) vs \(game.strAwayTeam))", level: .success)
            }
            requestActivity(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
            appStorage.removeAutoFollow(eventID)
            AppLogger.liveActivity.info("Auto-started Live Activity for auto-followed event \(eventID)")
        }
    }

    func updateLiveActivities() async throws {
        // Built from `currentLiveInfo`, not `allLiveEvents`: the socket handler calls
        // this right after storing a frame, while `allLiveEvents` is only refreshed by
        // the debounced `updateLiveData()` 250 ms later. Reading it here applied the
        // *previous* snapshot — one tick stale while the socket is up, but on returning
        // to the app it is whatever the app last saw before it was backgrounded, so the
        // first frame rewound a pushed-up-to-date activity (4th quarter → 3rd) until
        // the next frame put it back.
        let freshLiveEvents = computeAllLiveEvents()
        let lookup = LiveActivityMatcher.buildLookup(from: freshLiveEvents, f1Standings: f1Standings)
        for activity in Activity<LiveSportActivityAttributes>.activities {
            let previousState = activity.contentState
            if let newState = LiveActivityMatcher.resolveUpdate(
                eventID: activity.attributes.eventID,
                homeTeam: activity.attributes.homeTeam,
                awayTeam: activity.attributes.awayTeam,
                currentState: previousState,
                in: lookup
            ) {
                // A finished game drops to the bottom (relevance 0) and leaves the Lock
                // Screen after 30 minutes, so a game starting next takes the top spot
                // and the Dynamic Island. A live game keeps the relevance it started with
                // (newer starts rank higher, see `requestActivity`).
                // Team sports only: a golf round or an F1 session also reads `post`
                // while the tournament / weekend goes on.
                let isTeamSport = ![SportType.golf, .racing, .tennis].contains(activity.attributes.sportType)
                if isTeamSport, LiveActivityMatcher.isFinished(newState) {
                    await activity.end(
                        ActivityContent(state: newState, staleDate: nil, relevanceScore: 0),
                        dismissalPolicy: .after(Date().addingTimeInterval(30 * 60))
                    )
                } else {
                    await activity.update(ActivityContent(
                        state: newState,
                        staleDate: activity.content.staleDate,
                        relevanceScore: activity.content.relevanceScore
                    ))
                }
                // Foreground-only: when the app is open the WebSocket drives these
                // updates, so a score going up means a goal/score just happened —
                // give the device a haptic. (On the lock screen the server's
                // alerting APNS push handles the vibration instead.) Gated to the
                // same low-frequency sports as the server so basketball etc. don't
                // buzz on every basket.
                let scoreWentUp = newState.homeScore > previousState.homeScore
                    || newState.awayScore > previousState.awayScore
                let eventID = activity.attributes.eventID
                let home = activity.attributes.homeTeam.lowercased()
                let away = activity.attributes.awayTeam.lowercased()
                let sport = freshLiveEvents.first { game in
                    if let id = game.idEvent, id == eventID { return true }
                    return game.strHomeTeam.lowercased() == home
                        && game.strAwayTeam.lowercased() == away
                }?.sportType
                if scoreWentUp, sport?.alertsOnScoreChange == true, Self.activityAlertsAllowed {
                    AppHaptic.goal.fire()
                }
            }
        }
    }
}
#endif

// MARK: - Live Activity no-ops (platforms without ActivityKit, e.g. macOS)
// macOS has no Live Activities / push-to-start, so the auto-follow + activity
// methods that shared views call are inert here. Mirrors the inverse of the
// `canImport(ActivityKit) && os(iOS)` extension above.
#if !(canImport(ActivityKit) && os(iOS))
extension GameViewModel {
    func requestActivity(game: Game, homeTeam: Team, awayTeam: Team) {}
    func startActivityUpdatesListener() {}
    func reRegisterAllActivityTokens() {}
    func reconcileWorldCupFollows() {}
    func reconcileAutoFollowHelpers() {}
    func sendAutoFollowRegistration() {}
    func preCacheBadges(homeTeam: Team, awayTeam: Team) {}
}
#endif

// MARK: - Debug Fake Game Injection
extension GameViewModel {
    /// Static storage for debug fake games.
    nonisolated(unsafe) private static var _debugFakeGames: [Game] = []

    /// Holds injected fake games for testing.
    var debugFakeGames: [Game] {
        get { Self._debugFakeGames }
        set { Self._debugFakeGames = newValue }
    }

    /// Injects a fake upcoming game and returns it.
    @discardableResult
    func injectFakeUpcomingGame(sport: SportType = .basketball) -> Game {
        let game = DebugGameFactory.createFakeUpcomingGame(sport: sport, secondsFromNow: 300)
        Self._debugFakeGames.append(game)

        // Register synthetic teams so getTeams(for:) works
        let (home, away) = DebugGameFactory.fakeTeams(for: game)
        if let id = home.idTeam { teamByID[id] = home }
        if let name = home.strTeam { teamByName[name] = home }
        if let id = away.idTeam { teamByID[id] = away }
        if let name = away.strTeam { teamByName[name] = away }

        // Merge into totalGames so it appears in the list
        if totalGames != nil {
            totalGames?.append(game)
        } else {
            totalGames = [game]
        }
        filterSports(force: true)

        AutoFollowLogger.shared.log("Created fake game: \(game.idEvent ?? "?") (\(game.strHomeTeam) vs \(game.strAwayTeam))", level: .info)
        return game
    }

    /// Transitions a fake game to live status and triggers auto-follow check.
    func transitionFakeGameToLive(eventID: String) {
        guard let index = Self._debugFakeGames.firstIndex(where: { $0.idEvent == eventID }) else { return }
        let liveGame = DebugGameFactory.transitionToLive(Self._debugFakeGames[index])
        Self._debugFakeGames[index] = liveGame

        // Update in totalGames too
        if let totalIndex = totalGames?.firstIndex(where: { $0.idEvent == eventID }) {
            totalGames?[totalIndex] = liveGame
        }
        filterSports(force: true)

        AutoFollowLogger.shared.log("Fake game \(eventID) transitioned to LIVE", level: .success)

        // Trigger auto-follow check
        #if canImport(ActivityKit) && os(iOS)
        checkAutoFollowedGamesForLiveStart()
        #endif
    }

    /// Schedules auto-transition to live after a delay.
    func scheduleAutoTransitionToLive(eventID: String, delay: TimeInterval) {
        AutoFollowLogger.shared.log("Scheduling auto-transition for \(eventID) in \(Int(delay))s")
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.transitionFakeGameToLive(eventID: eventID)
            }
        }
    }

    /// Removes all fake games and cleans up.
    func clearDebugFakeGames() {
        let fakeIDs = Set(Self._debugFakeGames.compactMap(\.idEvent))
        totalGames?.removeAll { game in
            guard let id = game.idEvent else { return false }
            return fakeIDs.contains(id)
        }
        // Remove auto-follow entries for fake games
        for id in fakeIDs {
            appStorage.removeAutoFollow(id)
        }
        Self._debugFakeGames.removeAll()
        filterSports(force: true)
        AutoFollowLogger.shared.log("Cleared all debug fake games", level: .info)
    }
}

extension Notification.Name {
    /// The app itself started a Live Activity (Follow tap or a user-armed
    /// auto-follow) — not a server push-to-start.
    static let liveActivityStartedFromApp = Notification.Name("liveActivityStartedFromApp")
}


private extension Game {
    /// The game's league is one this build knows.
    var isKnownLeague: Bool {
        idLeague.flatMap { Int($0) }.flatMap(Leagues.init(rawValue:)) != nil
    }
}

/// Set from URLSession's pong callback, read by the live socket's liveness check
/// (`GameViewModel.withReceiveTimeout`).
private final class WebSocketPongFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
