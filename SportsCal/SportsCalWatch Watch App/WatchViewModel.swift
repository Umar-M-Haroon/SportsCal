//
//  WatchViewModel.swift
//  SportsCalWatch
//
//  Manages data fetching via HTTP polling, local caching, and haptic score alerts.
//  No WebSocket — Watch suspends too aggressively for persistent connections.
//

import Foundation
import SwiftUI
import Combine
import SportsCalModel
import WatchKit
import WidgetKit

@Observable
final class WatchViewModel {
    /// One per process: the app's scenes and the background refresh task share it.
    static let shared = WatchViewModel()

    var games: [Game] = []
    var liveGames: [Game] = []
    var teams: [Team] = []
    var isLoading = false
    /// When the data on screen was last fetched successfully (possibly in a previous launch).
    var lastUpdated: Date?
    /// The most recent schedule or live fetch failed; the last good data is still shown.
    var lastFetchFailed = false

    // Preferences synced from iPhone via WatchConnectivity
    var enabledSports: Set<SportType> = Set(SportType.allCases)
    var favoriteTeams: Set<String> = []
    var hiddenCompetitions: Set<String> = []

    // Polling
    private var previousScores: [String: (home: String, away: String)] = [:]
    private var consecutiveFailures = 0
    private var didInitialLoad = false
    private var scheduleTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var lastScheduleAttempt: Date?
    private var lastLiveAttempt: Date?

    var hasLiveGames: Bool { !liveGames.isEmpty }

    /// The empty state an empty list shows (nil: still loading the first time).
    func emptyState(whenLoaded: WatchEmptyState) -> WatchEmptyState? {
        WatchEmptyState.forList(hasEverLoaded: lastUpdated != nil, isLoading: isLoading,
                                failed: lastFetchFailed, noSports: enabledSports.isEmpty,
                                whenLoaded: whenLoaded)
    }

    /// The data on screen is older than `WatchGameLogic.staleAfter`.
    var isStale: Bool {
        guard let lastUpdated else { return false }
        return Date().timeIntervalSince(lastUpdated) > WatchGameLogic.staleAfter
    }

    /// Seconds until the next foreground poll (see `WatchGameLogic.pollInterval`).
    var pollInterval: TimeInterval {
        WatchGameLogic.pollInterval(hasLiveGames: hasLiveGames, consecutiveFailures: consecutiveFailures)
    }

    // MARK: - Filtered Views

    var todayGames: [Game] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        return games.filter { game in
            guard let date = game.standardDate else { return false }
            return date >= today && date < tomorrow
        }
    }

    var favoriteGames: [Game] {
        games.filter { isFavorite($0) }
            .sorted { ($0.standardDate ?? .distantFuture) < ($1.standardDate ?? .distantFuture) }
    }

    /// The freshest copy of `game` on screen: the further along of the live feed's and
    /// the schedule's (`WatchGameLogic.fresher`; the two lists can come from different
    /// requests), else the copy passed in. Detail screens hold the game they were opened
    /// with; this keeps them following the score.
    func current(_ game: Game) -> Game {
        let id = game.id
        let live = liveGames.first { $0.id == id }
        let scheduled = games.first { $0.id == id }
        switch (live, scheduled) {
        case let (live?, scheduled?): return WatchGameLogic.fresher(live, scheduled)
        default: return live ?? scheduled ?? game
        }
    }

    /// The live game double tap opens from the Live list: the first favourite, else
    /// the first live game, in the list's order.
    var topLiveGame: Game? {
        liveGames.first { isFavorite($0) } ?? liveGames.first
    }

    func isFavorite(_ game: Game) -> Bool {
        favoriteTeams.contains(game.strHomeTeam) || favoriteTeams.contains(game.strAwayTeam)
    }

    private func isFavoritesOnly(_ sport: SportType) -> Bool {
        let defaults = UserDefaults.standard
        switch sport {
        case .basketball: return defaults.bool(forKey: "favoritesOnlyNBA")
        case .soccer:     return defaults.bool(forKey: "favoritesOnlySoccer")
        case .hockey:     return defaults.bool(forKey: "favoritesOnlyNHL")
        case .mlb:        return defaults.bool(forKey: "favoritesOnlyMLB")
        case .nfl:        return defaults.bool(forKey: "favoritesOnlyNFL")
        case .golf:       return defaults.bool(forKey: "favoritesOnlyGolf")
        case .tennis:     return defaults.bool(forKey: "favoritesOnlyTennis")
        case .racing:     return defaults.bool(forKey: "favoritesOnlyRacing")
        case .cricket:     return defaults.bool(forKey: "favoritesOnlyCricket")
        }
    }

    /// Per-sport favorites-only plus tennis/golf event coverage (followed players always pass).
    func applyPerSportFavoritesFilter(_ games: [Game]) -> [Game] {
        let football = FootballPreference(defaults: .standard)
        return games.filter { game in
            guard let sport = game.sportType else { return true }
            let favorite = isFavorite(game)
            if isFavoritesOnly(sport) && !favorite { return false }
            // NFL / college switches, and college's Top 25 / conference coverage.
            if sport == .nfl { return football.admits(game) { favorite } }
            return game.passesCoverage(EventCoverage.stored(for: sport, in: .standard), isFavorite: favorite)
        }
    }

    func isLiveGame(_ game: Game) -> Bool {
        WatchGameLogic.isLive(game)
    }

    /// Sport toggles, hidden competitions, then per-sport favorites-only / coverage.
    func filterForDisplay(_ games: [Game]) -> [Game] {
        let visible = WatchGameLogic.visibleGames(
            games, enabledSports: enabledSports, hiddenCompetitions: hiddenCompetitions
        )
        return applyPerSportFavoritesFilter(visible)
    }

    // MARK: - Data Loading

    /// Called each time the scene becomes active. The first call loads preferences and the
    /// cache before fetching; later calls refresh (throttled), so launch fetches once.
    func becameActive() async {
        if !didInitialLoad {
            didInitialLoad = true
            await initialLoad()
        } else {
            await refreshOnWake()
        }
    }

    func initialLoad() async {
        loadPreferencesFromLocal()
        loadCachedData()
        await fetchSchedule()
    }

    func refreshOnWake() async {
        if hasLiveGames {
            if let last = lastLiveAttempt, Date().timeIntervalSince(last) < 10 { return }
            await fetchLiveScores()
        } else {
            if let last = lastScheduleAttempt, Date().timeIntervalSince(last) < 30 { return }
            await fetchSchedule()
        }
    }

    func poll() async {
        if hasLiveGames {
            await fetchLiveScores()
        } else if shouldRefreshSchedule() {
            await fetchSchedule()
        }
    }

    private func shouldRefreshSchedule() -> Bool {
        guard let last = lastUpdated else { return true }
        // Retry sooner after a failure (the poll interval already backs off).
        return lastFetchFailed || Date().timeIntervalSince(last) > 300 // 5 minutes
    }

    /// Fetches the schedule. A call made while a fetch is in flight joins it rather than
    /// starting another; `force` (preferences changed) cancels it and starts over.
    func fetchSchedule(force: Bool = false) async {
        if let running = scheduleTask {
            if force {
                running.cancel()
            } else {
                await running.value
                return
            }
        }
        let task = Task { await performScheduleFetch() }
        scheduleTask = task
        await task.value
        if scheduleTask == task { scheduleTask = nil }
    }

    private func performScheduleFetch() async {
        let sportTypes = Array(enabledSports)
        guard !sportTypes.isEmpty else { return }
        lastScheduleAttempt = Date()
        isLoading = true
        defer { isLoading = false }

        do {
            let (fetchedGames, fetchedTeams) = try await WatchFeed.fetchSchedule(
                sports: sportTypes,
                favorites: Array(favoriteTeams)
            )
            try Task.checkCancellation()

            let filteredGames = filterForDisplay(fetchedGames)
            games = filteredGames
            teams = fetchedTeams
            liveGames = filteredGames.filter { isLiveGame($0) }
            lastUpdated = Date()
            recordSuccess()
            persist()
        } catch {
            recordFailure(error)
        }
    }

    func fetchLiveScores() async {
        if let running = liveTask {
            await running.value
            return
        }
        let task = Task { await performLiveFetch() }
        liveTask = task
        await task.value
        liveTask = nil
    }

    /// `/watch/snapshot?scope=live`: the watch's sports only, games under way plus
    /// recent finals (so a game that just ended shows its final score) and kickoffs
    /// within the hour. Falls back to the full `/live` snapshot on an older server.
    /// Polled only while the app is active and a visible game is live.
    private func performLiveFetch() async {
        lastLiveAttempt = Date()
        do {
            let allLive = try await WatchFeed.fetchLive(
                sports: Array(enabledSports),
                favorites: Array(favoriteTeams)
            )

            // Detect score changes for haptics
            for game in allLive {
                checkForScoreChange(game)
            }

            liveGames = filterForDisplay(allLive.filter { isLiveGame($0) })
            games = WatchGameLogic.mergeLive(allLive, into: games)
            lastUpdated = Date()
            recordSuccess()
            persist()
        } catch {
            recordFailure(error)
        }
    }

    private func recordSuccess() {
        lastFetchFailed = false
        consecutiveFailures = 0
    }

    private func recordFailure(_ error: Error) {
        // A superseded (cancelled) fetch isn't a failure.
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        lastFetchFailed = true
        consecutiveFailures += 1
    }

    // MARK: - Haptic Score Alerts

    private func checkForScoreChange(_ game: Game) {
        guard let eventID = game.idEvent,
              let homeScore = game.intHomeScore,
              let awayScore = game.intAwayScore,
              isFavorite(game) else { return }

        let key = eventID
        if let previous = previousScores[key] {
            if previous.home != homeScore || previous.away != awayScore {
                let sportType = game.sportType
                if sportType == .soccer || sportType == .hockey || sportType == .nfl {
                    WKInterfaceDevice.current().play(.notification)
                } else {
                    WKInterfaceDevice.current().play(.click)
                }
            }
        }
        previousScores[key] = (home: homeScore, away: awayScore)
    }

    // MARK: - Background refresh

    /// The next background refresh the policy asked for (see `WatchRefreshPolicy`).
    private(set) var nextRefresh: Date?

    /// A `WKApplicationRefreshBackgroundTask`: load what we have, fetch, share it with
    /// the complications (reloading them only on a visible change), alert for followed
    /// scores the phone won't, and schedule the next one.
    func backgroundRefresh() async {
        loadPreferencesFromLocal()
        if !didInitialLoad {
            didInitialLoad = true
            loadCachedData()
        }
        let before = WatchDataStore.read()?.games ?? games
        await fetchSchedule()
        if !lastFetchFailed, WKApplication.shared().applicationState != .active {
            let changes = WatchScoreAlertPolicy.scoreChanges(old: before, new: games)
            WatchScoreAlertNotifier.notify(changes: changes, isFavorite: isFavorite)
        }
        scheduleNextRefresh()
    }

    /// Asks watchOS for the next background refresh (also called when the app leaves
    /// the foreground, so a refresh is always pending).
    func scheduleNextRefresh(now: Date = Date()) {
        let decision = WatchRefreshPolicy.next(now: now, games: games, isFavorite: isFavorite,
                                               consecutiveFailures: consecutiveFailures)
        nextRefresh = decision.date
        WatchBackgroundRefresh.schedule(at: decision.date)
    }

    // MARK: - Local Caching

    /// Writes what's on screen to the shared cache and reloads the complications if
    /// anything they show changed.
    private func persist() {
        let snapshot = WatchDataStore.Snapshot(
            games: games, teams: teams, updatedAt: lastUpdated ?? Date(),
            favorites: favoriteTeams.sorted(), nextRefresh: nextRefresh
        )
        if WatchDataStore.write(snapshot) {
            Self.complicationsDataChanged()
        }
    }

    /// Tells WidgetKit the shared data changed: re-rank Smart Stack relevance and
    /// recommendations, then reload timelines. Only after a visible change (budget).
    /// (`invalidateRelevance` is watchOS 11+, below the 26.2 deployment target.)
    static func complicationsDataChanged() {
        let center = WidgetCenter.shared
        center.invalidateConfigurationRecommendations()
        for kind in WatchDataStore.relevanceKinds {
            center.invalidateRelevance(ofKind: kind)
        }
        center.reloadAllTimelines()
    }

    /// The cache from before the shared store (3.8 and earlier), read once after updating.
    private static var legacyCacheURL: URL? {
        try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("watch-cache.json")
    }

    private func loadCachedData() {
        let shared = WatchDataStore.read().map { WatchCacheSnapshot(games: $0.games, teams: $0.teams, updatedAt: $0.updatedAt) }
        let legacy: WatchCacheSnapshot? = shared == nil ? Self.legacyCacheURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(WatchCacheSnapshot.self, from: $0) } : nil
        guard let snapshot = shared ?? legacy else { return }

        // Always show the cache rather than a blank screen; `isStale` marks it as old.
        // Stale "live" games are surely over, so they don't drive the live tab or polling.
        let isFresh = Date().timeIntervalSince(snapshot.updatedAt) < WatchGameLogic.staleAfter
        let visible = filterForDisplay(snapshot.games)
        games = visible
        teams = snapshot.teams
        liveGames = isFresh ? visible.filter { isLiveGame($0) } : []
        lastUpdated = snapshot.updatedAt
    }

    // MARK: - Preferences

    func loadPreferencesFromLocal() {
        let defaults = UserDefaults.standard

        // Load sport prefs synced via WatchConnectivity
        var sports = Set<SportType>()
        if defaults.bool(forKey: "shouldShowNBA") { sports.insert(.basketball) }
        if defaults.bool(forKey: "shouldShowSoccer") { sports.insert(.soccer) }
        if defaults.bool(forKey: "shouldShowNHL") { sports.insert(.hockey) }
        if defaults.bool(forKey: "shouldShowMLB") { sports.insert(.mlb) }
        if FootballPreference(defaults: defaults).isOn { sports.insert(.nfl) }
        if defaults.bool(forKey: "shouldShowGolf") { sports.insert(.golf) }
        if defaults.bool(forKey: "shouldShowTennis") { sports.insert(.tennis) }
        if defaults.bool(forKey: "shouldShowRacing") { sports.insert(.racing) }
        if defaults.bool(forKey: "shouldShowCricket") { sports.insert(.cricket) }

        if !sports.isEmpty {
            enabledSports = sports
        }

        // Load favorites (team names). Tolerate the phone's v2 dictionary shape too,
        // whose unresolved names sit under "legacy".
        if let favArray = defaults.stringArray(forKey: "Favorites") {
            favoriteTeams = Set(favArray)
        } else if let dict = defaults.dictionary(forKey: "Favorites"), let legacy = dict["legacy"] as? [String] {
            favoriteTeams = Set(legacy)
        }

        // Load hidden competitions
        if let hidden = defaults.stringArray(forKey: "hiddenCompetitions") {
            hiddenCompetitions = Set(hidden)
        }

        WatchFeed.mirrorPreferences(from: defaults)
    }

    func toggleSport(_ sport: SportType, enabled: Bool) {
        if enabled {
            enabledSports.insert(sport)
        } else {
            enabledSports.remove(sport)
        }
        saveSportPrefs()
        Task { await fetchSchedule(force: true) }
    }

    func removeFavorite(_ team: String) {
        setFavorite(team, false)
    }

    /// Follows or unfollows `team` on the watch: saved here (and in the App Group for
    /// the complications), sent to the iPhone as a change, and the schedule refetched
    /// so the team's next game comes along.
    func setFavorite(_ team: String, _ isFavorite: Bool) {
        guard favoriteTeams.contains(team) != isFavorite else { return }
        if isFavorite { favoriteTeams.insert(team) } else { favoriteTeams.remove(team) }
        saveFavorites()
        WatchSyncService.shared.sendFavoritesChange(added: isFavorite ? [team] : [],
                                                    removed: isFavorite ? [] : [team])
        Task { await fetchSchedule(force: true) }
    }

    /// First-run set-up on the watch (`WatchOnboardingView`): the sports and teams
    /// picked here, saved like Settings changes. Works with no iPhone in reach.
    func applySetup(sports: Set<SportType>, favorites: Set<String>) {
        enabledSports = sports
        saveSportPrefs()
        let added = favorites.subtracting(favoriteTeams)
        favoriteTeams.formUnion(favorites)
        saveFavorites()
        WatchSyncService.shared.sendFavoritesChange(added: added.sorted())
        UserDefaults.standard.set(true, forKey: Self.onboardingCompleteKey)
        Task { await fetchSchedule(force: true) }
    }

    static let onboardingCompleteKey = "watchOnboardingComplete"

    /// Whether the iPhone has synced sport choices yet (any `shouldShow…` key written).
    var hasSyncedSportPreferences: Bool {
        let defaults = UserDefaults.standard
        return ["shouldShowNBA", "shouldShowSoccer", "shouldShowNHL", "shouldShowMLB", "shouldShowNFL",
                "shouldShowGolf", "shouldShowTennis", "shouldShowRacing", "shouldShowCricket"]
            .contains { defaults.object(forKey: $0) != nil }
    }

    private func saveFavorites() {
        let defaults = UserDefaults.standard
        defaults.set(favoriteTeams.sorted(), forKey: "Favorites")
        WatchFeed.mirrorPreferences(from: defaults)
    }

    private func saveSportPrefs() {
        let defaults = UserDefaults.standard
        defaults.set(enabledSports.contains(.basketball), forKey: "shouldShowNBA")
        defaults.set(enabledSports.contains(.soccer), forKey: "shouldShowSoccer")
        defaults.set(enabledSports.contains(.hockey), forKey: "shouldShowNHL")
        defaults.set(enabledSports.contains(.mlb), forKey: "shouldShowMLB")
        // Football on the watch is one switch over two leagues: off clears both, on keeps
        // whichever the phone chose (a college-only fan stays college-only).
        if !enabledSports.contains(.nfl) {
            defaults.set(false, forKey: "shouldShowNFL")
            defaults.set(false, forKey: "shouldShowCFB")
        } else if !FootballPreference(defaults: defaults).isOn {
            defaults.set(true, forKey: "shouldShowNFL")
        }
        defaults.set(enabledSports.contains(.golf), forKey: "shouldShowGolf")
        defaults.set(enabledSports.contains(.tennis), forKey: "shouldShowTennis")
        defaults.set(enabledSports.contains(.racing), forKey: "shouldShowRacing")
        defaults.set(enabledSports.contains(.cricket), forKey: "shouldShowCricket")
        WatchFeed.mirrorPreferences(from: defaults)
    }
}

// MARK: - Cache Model

private struct WatchCacheSnapshot: Codable {
    let games: [Game]
    let teams: [Team]
    let updatedAt: Date
}
