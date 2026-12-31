//
//  UserDefaultStorage.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 11/14/21.
//

import Foundation
import SwiftUI
import SportsCalModel

@Observable
class UserDefaultStorage {
    @ObservationIgnored @AppStorage("shouldShowNBA") var shouldShowNBA: Bool = false
    @ObservationIgnored @AppStorage("shouldShowNFL") var shouldShowNFL: Bool = false
    @ObservationIgnored @AppStorage("shouldShowNHL") var shouldShowNHL: Bool = false
    @ObservationIgnored @AppStorage("shouldShowSoccer") var shouldShowSoccer: Bool = false
    /// Dedicated World Cup opt-in: surfaces FIFA World Cup matches even when all of
    /// Soccer is left off. OR-ed into the soccer filter gate at the league level.
    @ObservationIgnored @AppStorage("shouldShowWorldCup") var shouldShowWorldCup: Bool = false
    @ObservationIgnored @AppStorage("shouldShowMLB") var shouldShowMLB: Bool = false
    @ObservationIgnored @AppStorage("shouldShowGolf") var shouldShowGolf: Bool = false
    @ObservationIgnored @AppStorage("shouldShowTennis") var shouldShowTennis: Bool = false
    @ObservationIgnored @AppStorage("shouldShowRacing") var shouldShowRacing: Bool = false
    @ObservationIgnored @AppStorage("shouldShowCricket") var shouldShowCricket: Bool = false
    @ObservationIgnored @AppStorage("shouldShowWNBA") var shouldShowWNBA: Bool = false
    /// College football, switched on separately from the NFL; both feed the football
    /// section. See `FootballPreference`.
    @ObservationIgnored @AppStorage("shouldShowCFB") var shouldShowCFB: Bool = false
    /// College basketball, switched on separately from the NBA (it used to ride on the
    /// NBA switch, so an NBA pick brought every college game). See `BasketballPreference`.
    @ObservationIgnored @AppStorage("shouldShowCBB") var shouldShowCBB: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyNBA") var favoritesOnlyNBA: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyNFL") var favoritesOnlyNFL: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyNHL") var favoritesOnlyNHL: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlySoccer") var favoritesOnlySoccer: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyMLB") var favoritesOnlyMLB: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyGolf") var favoritesOnlyGolf: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyTennis") var favoritesOnlyTennis: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyRacing") var favoritesOnlyRacing: Bool = false
    @ObservationIgnored @AppStorage("favoritesOnlyCricket") var favoritesOnlyCricket: Bool = false
    /// Which tennis/golf event tiers to show (Grand Slams / big events / everything).
    /// Followed players always show regardless. See `EventCoverage`.
    @ObservationIgnored @AppStorage("coverageTennis") var coverageTennis: EventCoverage = .default
    @ObservationIgnored @AppStorage("coverageGolf") var coverageGolf: EventCoverage = .default
    /// Which college games to show: the Top 25 and/or any set of conferences. Followed
    /// teams always show. Also decides the football section's sub-headings. See
    /// `CollegeFootballSelection`.
    @ObservationIgnored @AppStorage("cfbSelection") var cfbSelection: CollegeFootballSelection = .default
    @ObservationIgnored @AppStorage("shouldShowOnboarding") var shouldShowOnboarding: Bool = true
    @ObservationIgnored @AppStorage("hidesPastEvents") var hidePastEvents: Bool = true  // Hide past games by default for performance
    @ObservationIgnored @AppStorage("soonestOnTop") var soonestOnTop: Bool = true
    @ObservationIgnored @AppStorage("duration") var durations: Durations = .twoWeeks  // Show 2 weeks ahead (reasonable default)
    @ObservationIgnored @AppStorage("launches") var launches: Int = 0
    @ObservationIgnored @AppStorage("dateFormat") var dateFormat: Int = 1
    @ObservationIgnored @AppStorage("hidePastGamesDuration") var hidePastGamesDuration: Durations = .oneWeek  // When enabled, show past week
    @ObservationIgnored @AppStorage("showStartTime") var showStartTime: Bool = true
    @ObservationIgnored @AppStorage("debugMode") var debugMode: Bool = false
    @ObservationIgnored @AppStorage("showGameCountHUD") var showGameCountHUD: Bool = false
    @ObservationIgnored @AppStorage("showFilteredOutGames") var showFilteredOutGames: Bool = false
    @ObservationIgnored @AppStorage("hiddenCompetitions") var hiddenCompetitions: [String] = []
    /// League names already seeded into `hiddenCompetitions` by `seedDefaultHiddenCompetitions`.
    @ObservationIgnored @AppStorage("seededHiddenCompetitions") var seededHiddenCompetitions: [String] = []
    @ObservationIgnored @AppStorage("favoritesOnlyCompetitions") var favoritesOnlyCompetitions: [String] = []
    @ObservationIgnored @AppStorage("useRelativeValue") var useRelativeValue: Bool = false
    @ObservationIgnored @AppStorage("autoFollowFavorites") var autoFollowFavorites: Bool = true
    /// One-tap "Follow World Cup": when true, all upcoming FIFA World Cup matches are
    /// auto-followed for notifications. Source of truth — the concrete event IDs are
    /// recomputed each fetch (see GameViewModel.reconcileWorldCupFollows).
    @ObservationIgnored @AppStorage("followWorldCup") var followWorldCup: Bool = false
    /// Optional: restrict the World Cup follow to a single national team's matches
    /// (team name). Empty means follow every match.
    @ObservationIgnored @AppStorage("followWorldCupTeam") var followWorldCupTeam: String = ""
    @ObservationIgnored @AppStorage("showSuggestedForYou") var showSuggestedForYou: Bool = true
    @ObservationIgnored @AppStorage("serverEnvironment") var serverEnvironment: ServerEnvironment = .auto
    @ObservationIgnored @AppStorage("sportOrder") var sportOrder: [String] = []
    var orderedSports: [SportType] {
        let ordered = sportOrder.compactMap { SportType(rawValue: $0) }
        let remaining = SportType.allCases.filter { !ordered.contains($0) }
        return ordered + remaining
    }

    // MARK: - Auto-Follow Event IDs
    private static let autoFollowKey = "autoFollowEventIDs"
    private static let suiteName = "group.Komodo.SportsCal"

    /// Backed by the app group, so it isn't a stored property `@Observable` tracks on its
    /// own: the getter and setter register access/mutation by hand, so an Auto-Follow
    /// button flips the moment it's tapped instead of after the view is rebuilt.
    /// Writes from outside this object (Siri/widget intents write the key directly) are
    /// picked up by `autoFollowObservation`.
    var autoFollowEventIDs: Set<String> {
        get {
            access(keyPath: \.autoFollowEventIDs)
            let array = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.autoFollowKey) ?? []
            return Set(array)
        }
        set {
            withMutation(keyPath: \.autoFollowEventIDs) {
                UserDefaults(suiteName: Self.suiteName)?.set(Array(newValue), forKey: Self.autoFollowKey)
            }
        }
    }

    /// Key-value observation of the app-group key, so a follow added by an intent (in
    /// this process or the widget's) re-renders any open Auto-Follow button.
    @ObservationIgnored private var autoFollowObservation: NSKeyValueObservation?
    /// Held so the observed defaults object outlives `autoFollowObservation`.
    @ObservationIgnored private let observedSuite = UserDefaults(suiteName: suiteName)

    private func observeExternalAutoFollowChanges() {
        autoFollowObservation = observedSuite?
            .observe(\.autoFollowEventIDs, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.withMutation(keyPath: \.autoFollowEventIDs) {}
                }
            }
    }

    func addAutoFollow(_ eventID: String) {
        var ids = autoFollowEventIDs
        ids.insert(eventID)
        autoFollowEventIDs = ids
    }

    func removeAutoFollow(_ eventID: String) {
        var ids = autoFollowEventIDs
        ids.remove(eventID)
        autoFollowEventIDs = ids
    }

    func isAutoFollowing(_ eventID: String) -> Bool {
        autoFollowEventIDs.contains(eventID)
    }

    // MARK: - Auto-follow helpers (prime-time football, playoffs)

    private static let primetimeSlotsKey = "autoFollowPrimetimeSlots"
    private static let playoffsKey = "autoFollowPlayoffs"
    /// Kept from when prime-time was the only helper, so follows it added before the
    /// playoff toggles existed are still recognised as the helpers' own.
    private static let helperAddedKey = "autoFollowPrimetimeAddedIDs"

    /// The NFL night windows (Thursday, Sunday, Monday) whose games start a Live
    /// Activity on their own. Stored in the app group beside `autoFollowEventIDs`.
    var autoFollowPrimetimeSlots: Set<PrimetimeSlot> {
        get {
            let raw = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.primetimeSlotsKey) ?? []
            return Set(raw.compactMap(PrimetimeSlot.init(rawValue:)))
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(newValue.map(\.rawValue).sorted(), forKey: Self.primetimeSlotsKey)
            preferenceVersion &+= 1
        }
    }

    /// The playoffs (NFL, College Football Playoff) whose every game starts a Live
    /// Activity on its own.
    var autoFollowPlayoffs: Set<PlayoffFollow> {
        get {
            let raw = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.playoffsKey) ?? []
            return Set(raw.compactMap(PlayoffFollow.init(rawValue:)))
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(newValue.map(\.rawValue).sorted(), forKey: Self.playoffsKey)
            preferenceVersion &+= 1
        }
    }

    /// Event IDs the auto-follow helpers (prime-time, playoffs) put in
    /// `autoFollowEventIDs`, so switching one off unfollows only those, never a game
    /// followed by hand. One set for every helper: a game stays while any helper wants it.
    var helperAddedEventIDs: Set<String> {
        get { Set(UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.helperAddedKey) ?? []) }
        set { UserDefaults(suiteName: Self.suiteName)?.set(newValue.sorted(), forKey: Self.helperAddedKey) }
    }

    // MARK: - Free Reminder Allowance

    /// Favorite-team identifiers a free user has spent their game-start reminder
    /// allowance on. Backs `NotificationGate`'s free→Pro ladder. Stored in the
    /// app group so the count is consistent app-wide. Best-effort: removed when
    /// a game's reminders are cancelled, re-added on the next schedule.
    private static let freeReminderTeamsKey = "freeReminderTeamIDs"

    var freeReminderTeamIDs: Set<String> {
        get {
            let array = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.freeReminderTeamsKey) ?? []
            return Set(array)
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(Array(newValue), forKey: Self.freeReminderTeamsKey)
        }
    }

    /// Number of distinct favorite teams the free user has used game-start
    /// reminders on — the input to `NotificationGate.decision`.
    var freeReminderTeamCount: Int { freeReminderTeamIDs.count }

    func isFreeReminderTeamCounted(_ teamKey: String) -> Bool {
        freeReminderTeamIDs.contains(teamKey)
    }

    func recordFreeReminderTeam(_ teamKey: String) {
        var ids = freeReminderTeamIDs
        ids.insert(teamKey)
        freeReminderTeamIDs = ids
    }

    func releaseFreeReminderTeam(_ teamKey: String) {
        var ids = freeReminderTeamIDs
        ids.remove(teamKey)
        freeReminderTeamIDs = ids
    }

    // MARK: - Team Alerts

    /// Team IDs with "alert me when every game starts" turned on (team page toggle).
    /// `TeamAlertScheduler` turns these into pending game-start notifications.
    private static let teamAlertsKey = "teamAlertTeamIDs"

    var teamAlertTeamIDs: Set<String> {
        get {
            let array = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.teamAlertsKey) ?? []
            return Set(array)
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(Array(newValue), forKey: Self.teamAlertsKey)
        }
    }

    // MARK: - Soccer Alerts

    private static let soccerAlertKindsKey = "soccerAlertKinds"

    /// Which match alerts (lineups, goals, cards, HT/FT…) the server pushes for soccer
    /// teams with alerts on. Every kind until the user turns some off.
    var soccerAlertKinds: Set<SoccerAlertKind> {
        get {
            guard let raw = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.soccerAlertKindsKey) else {
                return Set(SoccerAlertKind.allCases)
            }
            return Set(raw.compactMap(SoccerAlertKind.init(rawValue:)))
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(newValue.map(\.rawValue).sorted(), forKey: Self.soccerAlertKindsKey)
        }
    }

    // MARK: - Golf Alerts

    private static let golfAlertKindsKey = "golfAlertKinds"

    /// Which alerts (teeing off, taking the lead, finishing) the server pushes for
    /// followed golfers. Taking the lead and finishing until the user changes them;
    /// teeing off is opt-in.
    var golfAlertKinds: Set<GolfAlertKind> {
        get {
            guard let raw = UserDefaults(suiteName: Self.suiteName)?.stringArray(forKey: Self.golfAlertKindsKey) else {
                return [.lead, .finish]
            }
            return Set(raw.compactMap(GolfAlertKind.init(rawValue:)))
        }
        set {
            UserDefaults(suiteName: Self.suiteName)?.set(newValue.map(\.rawValue).sorted(), forKey: Self.golfAlertKindsKey)
        }
    }

    /// Event IDs of upcoming/in-progress World Cup matches that should be auto-followed
    /// while `followWorldCup` is on. If `followWorldCupTeam` is set, only that team's
    /// matches are returned. Past games are excluded so cleanup doesn't fight us.
    func worldCupEventIDsToFollow(from games: [Game]) -> Set<String> {
        guard followWorldCup else { return [] }
        let now = Date()
        let team = followWorldCupTeam.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var ids: Set<String> = []
        for game in games {
            guard game.idLeague == String(Leagues.FIFA_World_Cup.rawValue),
                  let eventID = game.idEvent else { continue }
            // keep future + currently-live games
            if let date = game.standardDate, date < now, game.hasDoneStatus { continue }
            if !team.isEmpty {
                let home = game.strHomeTeam.lowercased()
                let away = game.strAwayTeam.lowercased()
                guard home.contains(team) || away.contains(team) else { continue }
            }
            ids.insert(eventID)
        }
        return ids
    }

    /// Remove auto-follow entries for games whose dates are in the past,
    /// and debug fake game IDs that no longer exist in the game list.
    func cleanupExpiredAutoFollows(games: [Game]) {
        let now = Date()
        let gameIDs = Set(games.compactMap(\.idEvent))
        let expired = autoFollowEventIDs.filter { eventID in
            // Remove debug fake IDs that are no longer in the game list
            if eventID.hasPrefix("debug-fake-") && !gameIDs.contains(eventID) {
                return true
            }
            guard let game = games.first(where: { $0.idEvent == eventID }),
                  let date = game.standardDate else { return false }
            return date < now
        }
        if !expired.isEmpty {
            var ids = autoFollowEventIDs
            for id in expired { ids.remove(id) }
            autoFollowEventIDs = ids
        }
    }

    // Stored property tracked by @Observable so chip filters react to changes
    var enabledSports: [SportType] = []

    /// Tracked tick that bumps whenever a preference that views read inline
    /// (e.g. `hiddenCompetitions`, `favoritesOnlyCompetitions`) changes — including
    /// remotely from `CloudSyncManager`. Views that read those `@ObservationIgnored
    /// @AppStorage` properties inline should reference `preferenceVersion` so they
    /// re-evaluate on change.
    private(set) var preferenceVersion: Int = 0

    func bumpPreferenceVersion() {
        preferenceVersion &+= 1
    }

    // MARK: - Focus Filter

    /// Whether a Focus Filter is currently overriding sport preferences.
    var focusFilterActive: Bool {
        UserDefaults(suiteName: Self.suiteName)?.bool(forKey: "focusFilterActive") ?? false
    }

    /// Returns the effective "should show" value for a sport, respecting Focus Filter overrides.
    func effectiveShouldShow(_ sport: SportType) -> Bool {
        if focusFilterActive {
            let defaults = UserDefaults(suiteName: Self.suiteName)
            switch sport {
            case .basketball: return defaults?.bool(forKey: "focus_shouldShowNBA") ?? true
            case .soccer:     return defaults?.bool(forKey: "focus_shouldShowSoccer") ?? true
            case .hockey:     return defaults?.bool(forKey: "focus_shouldShowNHL") ?? true
            case .mlb:        return defaults?.bool(forKey: "focus_shouldShowMLB") ?? true
            case .nfl:        return defaults?.bool(forKey: "focus_shouldShowNFL") ?? true
            case .golf:       return defaults?.bool(forKey: "focus_shouldShowGolf") ?? true
            case .tennis:     return defaults?.bool(forKey: "focus_shouldShowTennis") ?? true
            case .racing:     return defaults?.bool(forKey: "focus_shouldShowRacing") ?? true
            case .cricket:     return defaults?.bool(forKey: "focus_shouldShowCricket") ?? true
            }
        }
        return userShouldShow(sport)
    }

    /// The user's own preference for `sport`, ignoring any Focus Filter override.
    /// Call this when reading or writing what the user chose (e.g. a settings row
    /// or a one-tap "turn this on"), so an active Focus can't mask the real value.
    func userShouldShow(_ sport: SportType) -> Bool {
        switch sport {
        // Basketball is on when any of its leagues is, as football is.
        case .basketball: return basketballPreference.isOn
        case .soccer:     return shouldShowSoccer
        case .hockey:     return shouldShowNHL
        case .mlb:        return shouldShowMLB
        // Football is on when either league is: a college-only fan still gets the section.
        case .nfl:        return shouldShowNFL || shouldShowCFB
        case .golf:       return shouldShowGolf
        case .tennis:     return shouldShowTennis
        case .racing:     return shouldShowRacing
        case .cricket:     return shouldShowCricket
        }
    }

    /// Clears Focus Filter overrides (called when no Focus is active).
    func clearFocusFilter() {
        let defaults = UserDefaults(suiteName: Self.suiteName)
        defaults?.set(false, forKey: "focusFilterActive")
    }

    init() {
        seedDefaultHiddenCompetitions()
        migrateCollegeBasketballSwitch()
        // One-time cleanup: perform() used to set focusFilterActive
        // unconditionally and Focus deactivation never cleared it, leaving the
        // override stuck on and sport toggles unresponsive. A genuinely active
        // Focus re-asserts the flag on its next transition.
        let defaults = UserDefaults(suiteName: Self.suiteName)
        if defaults?.bool(forKey: "focusFilterStuckFlagCleanupDone") != true {
            defaults?.set(false, forKey: "focusFilterActive")
            defaults?.set(true, forKey: "focusFilterStuckFlagCleanupDone")
        }
        recomputeEnabledSports()
        observeExternalAutoFollowChanges()
    }

    /// College basketball got its own switch; an existing install keeps seeing it exactly
    /// when it did before (NBA on, competition not hidden). Fresh installs pick it in
    /// onboarding. Runs once: the key existing means it has been decided.
    private func migrateCollegeBasketballSwitch() {
        guard UserDefaults.standard.object(forKey: "shouldShowCBB") == nil else { return }
        let existingInstall = !shouldShowOnboarding
        shouldShowCBB = existingInstall && shouldShowNBA
            && !hiddenCompetitions.contains(Leagues.ncaaMBBTournament.leagueName)
    }

    /// Hides each `isHiddenByDefault` league the first time this build sees it, for new
    /// and existing users alike. Runs once per league so a user who turns one on keeps it.
    private func seedDefaultHiddenCompetitions() {
        let unseeded = Leagues.allCases
            .filter(\.isHiddenByDefault)
            .map(\.leagueName)
            .filter { !seededHiddenCompetitions.contains($0) }
        guard !unseeded.isEmpty else { return }
        hiddenCompetitions += unseeded.filter { !hiddenCompetitions.contains($0) }
        seededHiddenCompetitions += unseeded
    }

    /// Shows everything a followed team plays in: switches on each competition's sport
    /// (or its own toggle, for WNBA and college) and un-hides the competition itself, so
    /// following Arsenal also brings in the Champions League and the FA Cup even if
    /// those were hidden. Returns whether anything changed.
    @discardableResult
    func followCompetitions(_ leagues: [Leagues]) -> Bool {
        var changed = false
        for league in leagues {
            let toggle = Self.showToggle(for: league)
            if let toggle, !self[keyPath: toggle] {
                self[keyPath: toggle] = true
                changed = true
            }
            if let index = hiddenCompetitions.firstIndex(of: league.leagueName) {
                hiddenCompetitions.remove(at: index)
                changed = true
            }
        }
        if changed {
            syncHiddenCompetitions()
            recomputeEnabledSports()
        }
        return changed
    }

    /// The switch that shows a competition's games: its sport's, or its own for WNBA and
    /// college. Nil for competitions only their sport's enable gate covers.
    static func showToggle(for league: Leagues) -> ReferenceWritableKeyPath<UserDefaultStorage, Bool>? {
        if league.isSoccer { return \.shouldShowSoccer }
        if league.isCricket { return \.shouldShowCricket }
        switch league {
        case .nfl: return \.shouldShowNFL
        case .ncaaf: return \.shouldShowCFB
        case .nba: return \.shouldShowNBA
        case .wnba: return \.shouldShowWNBA
        case .ncaaMBBTournament: return \.shouldShowCBB
        case .mlb: return \.shouldShowMLB
        case .nhl: return \.shouldShowNHL
        default: return nil
        }
    }

    /// Whether a competition's games show: its switch is on and it isn't hidden.
    /// The inverse of what `followCompetitions` changes.
    func showsCompetition(_ league: Leagues) -> Bool {
        if hiddenCompetitions.contains(league.leagueName) { return false }
        guard let toggle = Self.showToggle(for: league) else { return true }
        return self[keyPath: toggle]
    }

    /// Sports whose competitions are switched on one by one, so picking two of them in
    /// onboarding hides the rest. Golf and tennis tours are hideable too (Settings →
    /// "Visible golf/tennis competitions", honoured by `hidingCompetitions`).
    static let perCompetitionSports: [SportType] = [.soccer, .cricket, .racing, .golf, .tennis]

    /// Makes the settings match onboarding's league map, the other way round from
    /// `followCompetitions(_:)`: a sport is on iff something in it was picked, and within
    /// soccer, cricket, racing, golf and tennis whatever wasn't picked is hidden so the
    /// feed starts with exactly the competitions chosen. A sport with nothing picked is
    /// switched off and its competitions are left as they were. The World Cup alone uses
    /// its own switch (`shouldShowWorldCup`) and leaves the rest of soccer off.
    /// The caller re-filters (`filterSports(force:)`).
    func applyOnboardingSelection(_ picked: Set<Leagues>) {
        shouldShowNFL = picked.contains(.nfl)
        shouldShowCFB = picked.contains(.ncaaf)
        shouldShowNBA = picked.contains(.nba)
        shouldShowWNBA = picked.contains(.wnba)
        shouldShowCBB = picked.contains(.ncaaMBBTournament)
        shouldShowMLB = picked.contains(.mlb)
        shouldShowNHL = picked.contains(.nhl)
        shouldShowWorldCup = picked.contains(.FIFA_World_Cup)
        shouldShowSoccer = picked.contains { $0.isSoccer && $0 != .FIFA_World_Cup }
        shouldShowCricket = picked.contains(where: \.isCricket)
        shouldShowRacing = picked.contains(where: \.isRacing)
        shouldShowGolf = picked.contains(where: \.isGolf)
        shouldShowTennis = picked.contains(where: \.isTennis)

        let pickedNames = Set(picked.map(\.leagueName))
        var hidden = hiddenCompetitions.filter { !pickedNames.contains($0) }
        for sport in Self.perCompetitionSports where userShouldShow(sport) {
            for league in Leagues.allCases where SportType(league: league) == sport && !picked.contains(league)
                && !hidden.contains(league.leagueName) {
                hidden.append(league.leagueName)
            }
        }
        hiddenCompetitions = hidden
        syncHiddenCompetitions()
        recomputeEnabledSports()
    }

    func recomputeEnabledSports() {
        enabledSports = orderedSports.filter { effectiveShouldShow($0) }
        syncSportPrefsToAppGroup()
        bumpPreferenceVersion()
        if shouldShowCFB != lastCollegeSwitch {
            // First pass only records the starting value; later flips tell push-to-start
            // registration (which says whether college Live Activities are wanted).
            if lastCollegeSwitch != nil {
                NotificationCenter.default.post(name: .collegeFootballSwitchDidChange, object: nil)
            }
            lastCollegeSwitch = shouldShowCFB
        }
    }

    /// `shouldShowCFB` as of the last `recomputeEnabledSports`, to notice it flipping.
    @ObservationIgnored private var lastCollegeSwitch: Bool?

    /// Reorders the sport list so `source` sits where `target` is (drag-to-reorder
    /// board columns / sidebar). Persists the full order and refreshes derived state.
    func moveSport(_ source: SportType, before target: SportType) {
        guard source != target else { return }
        var order = orderedSports
        guard let from = order.firstIndex(of: source) else { return }
        order.remove(at: from)
        let insertIndex = order.firstIndex(of: target) ?? order.count
        order.insert(source, at: insertIndex)
        sportOrder = order.map { $0.rawValue }
        recomputeEnabledSports()
    }

    /// Mirror sport preference flags to the shared app group so widgets can read them
    private func syncSportPrefsToAppGroup() {
        // Each app-group write is a round trip to cfprefsd and posts a defaults
        // change (which the iCloud sync listens to). This runs on every recompute,
        // usually with nothing changed, so write only the values that differ.
        guard let defaults = Self.appGroupDefaults else { return }
        func set(_ value: Any, forKey key: String) {
            if let current = defaults.object(forKey: key) as? NSObject, current.isEqual(value) { return }
            defaults.set(value, forKey: key)
        }
        set(shouldShowNBA, forKey: "shouldShowNBA")
        set(shouldShowNFL, forKey: "shouldShowNFL")
        set(shouldShowNHL, forKey: "shouldShowNHL")
        set(shouldShowSoccer, forKey: "shouldShowSoccer")
        set(shouldShowWorldCup, forKey: "shouldShowWorldCup")
        set(shouldShowMLB, forKey: "shouldShowMLB")
        set(shouldShowGolf, forKey: "shouldShowGolf")
        set(shouldShowTennis, forKey: "shouldShowTennis")
        set(shouldShowRacing, forKey: "shouldShowRacing")
        set(shouldShowCricket, forKey: "shouldShowCricket")
        set(shouldShowWNBA, forKey: "shouldShowWNBA")
        set(shouldShowCFB, forKey: "shouldShowCFB")
        set(shouldShowCBB, forKey: "shouldShowCBB")
        set(favoritesOnlyNBA, forKey: "favoritesOnlyNBA")
        set(favoritesOnlyNFL, forKey: "favoritesOnlyNFL")
        set(favoritesOnlyNHL, forKey: "favoritesOnlyNHL")
        set(favoritesOnlySoccer, forKey: "favoritesOnlySoccer")
        set(favoritesOnlyMLB, forKey: "favoritesOnlyMLB")
        set(favoritesOnlyGolf, forKey: "favoritesOnlyGolf")
        set(favoritesOnlyTennis, forKey: "favoritesOnlyTennis")
        set(favoritesOnlyRacing, forKey: "favoritesOnlyRacing")
        set(favoritesOnlyCricket, forKey: "favoritesOnlyCricket")
        set(coverageTennis.rawValue, forKey: "coverageTennis")
        set(coverageGolf.rawValue, forKey: "coverageGolf")
        set(cfbSelection.rawValue, forKey: CollegeFootballSelection.storageKey)
        set(hiddenCompetitions, forKey: "hiddenCompetitions")
        set(visibleMotorsportSeries, forKey: NetworkHandler.visibleMotorsportSeriesKey)
        set(favoritesOnlyCompetitions, forKey: "favoritesOnlyCompetitions")
    }

    private static let appGroupDefaults = UserDefaults(suiteName: suiteName)

    /// League names of the non-F1 racing series that aren't hidden. Widgets ask the
    /// server for those series only when this is non-empty (see `NetworkHandler`).
    var visibleMotorsportSeries: [String] {
        Leagues.allCases.filter(\.isMotorsportSeries).map(\.leagueName).filter { !hiddenCompetitions.contains($0) }
    }

    /// Sync just hiddenCompetitions to the shared app group (called from CompetitionView)
    func syncHiddenCompetitions() {
        let defaults = UserDefaults(suiteName: Self.suiteName)
        defaults?.set(hiddenCompetitions, forKey: "hiddenCompetitions")
        defaults?.set(visibleMotorsportSeries, forKey: NetworkHandler.visibleMotorsportSeriesKey)
        defaults?.set(favoritesOnlyCompetitions, forKey: "favoritesOnlyCompetitions")
        defaults?.set(sportOrder, forKey: "sportOrder")
        bumpPreferenceVersion()
    }

    func isFavoritesOnly(competition leagueName: String) -> Bool {
        favoritesOnlyCompetitions.contains(leagueName)
    }

    func setFavoritesOnly(competition leagueName: String, value: Bool) {
        if value {
            if !favoritesOnlyCompetitions.contains(leagueName) {
                favoritesOnlyCompetitions.append(leagueName)
            }
        } else {
            favoritesOnlyCompetitions.removeAll { $0 == leagueName }
        }
        let defaults = UserDefaults(suiteName: Self.suiteName)
        defaults?.set(favoritesOnlyCompetitions, forKey: "favoritesOnlyCompetitions")
        bumpPreferenceVersion()
    }

    func toggleSport(_ sport: SportType, enabled: Bool) {
        switch sport {
        // Turning basketball off turns off all its leagues; turning it on means the NBA.
        case .basketball:
            shouldShowNBA = enabled
            if !enabled { shouldShowWNBA = false; shouldShowCBB = false }
        case .soccer:     shouldShowSoccer = enabled
        case .hockey:     shouldShowNHL = enabled
        case .mlb:        shouldShowMLB = enabled
        // Turning football off turns off both leagues; turning it on means the NFL.
        case .nfl:
            shouldShowNFL = enabled
            if !enabled { shouldShowCFB = false }
        case .golf:       shouldShowGolf = enabled
        case .tennis:     shouldShowTennis = enabled
        case .racing:     shouldShowRacing = enabled
        case .cricket:     shouldShowCricket = enabled
        }
        // An explicit in-app toggle wins over a Focus Filter override —
        // otherwise the switch snaps back while a Focus is active.
        if focusFilterActive {
            let defaults = UserDefaults(suiteName: Self.suiteName)
            let focusKey: String
            switch sport {
            case .basketball: focusKey = "focus_shouldShowNBA"
            case .soccer:     focusKey = "focus_shouldShowSoccer"
            case .hockey:     focusKey = "focus_shouldShowNHL"
            case .mlb:        focusKey = "focus_shouldShowMLB"
            case .nfl:        focusKey = "focus_shouldShowNFL"
            case .golf:       focusKey = "focus_shouldShowGolf"
            case .tennis:     focusKey = "focus_shouldShowTennis"
            case .racing:     focusKey = "focus_shouldShowRacing"
            case .cricket:     focusKey = "focus_shouldShowCricket"
            }
            defaults?.set(enabled, forKey: focusKey)
        }
        recomputeEnabledSports()
    }

    func favoritesOnly(for sport: SportType) -> Bool {
        switch sport {
        case .basketball: return favoritesOnlyNBA
        case .soccer:     return favoritesOnlySoccer
        case .hockey:     return favoritesOnlyNHL
        case .mlb:        return favoritesOnlyMLB
        case .nfl:        return favoritesOnlyNFL
        case .golf:       return favoritesOnlyGolf
        case .tennis:     return favoritesOnlyTennis
        case .racing:     return favoritesOnlyRacing
        case .cricket:     return favoritesOnlyCricket
        }
    }

    func setFavoritesOnly(_ sport: SportType, value: Bool) {
        switch sport {
        case .basketball: favoritesOnlyNBA = value
        case .soccer:     favoritesOnlySoccer = value
        case .hockey:     favoritesOnlyNHL = value
        case .mlb:        favoritesOnlyMLB = value
        case .nfl:        favoritesOnlyNFL = value
        case .golf:       favoritesOnlyGolf = value
        case .tennis:     favoritesOnlyTennis = value
        case .racing:     favoritesOnlyRacing = value
        case .cricket:     favoritesOnlyCricket = value
        }
        syncSportPrefsToAppGroup()
    }

    /// Coverage for `sport`; `.everything` for sports without event tiers.
    func coverage(for sport: SportType) -> EventCoverage {
        switch sport {
        case .tennis: return coverageTennis
        case .golf:   return coverageGolf
        default:      return .everything
        }
    }

    /// Whether `game` clears `sport`'s coverage. `isFavorite` is only evaluated for games
    /// coverage would drop, since the favorite lookup is the expensive part.
    ///
    /// Football also applies the NFL / college switches here, so every view that filters
    /// through this gets the split without knowing about it.
    func admitsCoverage(_ game: Game, sport: SportType, isFavorite: () -> Bool) -> Bool {
        if sport == .nfl { return footballPreference.admits(game, isFavorite: isFavorite) }
        let coverage = coverage(for: sport)
        return coverage == .everything || game.passesCoverage(coverage) || isFavorite()
    }

    func setCoverage(_ coverage: EventCoverage, for sport: SportType) {
        switch sport {
        case .tennis: coverageTennis = coverage
        case .golf:   coverageGolf = coverage
        default:      return
        }
        syncSportPrefsToAppGroup()
        bumpPreferenceVersion()
    }

    /// NBA / WNBA / college switches, resolved once for a filter pass.
    var basketballPreference: BasketballPreference {
        BasketballPreference(showNBA: shouldShowNBA, showWNBA: shouldShowWNBA, showCollege: shouldShowCBB)
    }

    /// NFL / college switches and college coverage, resolved once for a filter pass.
    var footballPreference: FootballPreference {
        FootballPreference(showNFL: shouldShowNFL, showCollege: shouldShowCFB, college: cfbSelection)
    }

    func setCollegeSelection(_ selection: CollegeFootballSelection) {
        cfbSelection = selection
        syncSportPrefsToAppGroup()
        bumpPreferenceVersion()
    }

    func switchTo(sportType: SportType) {
        shouldShowNFL = false
        shouldShowCFB = false
        shouldShowNBA = false
        shouldShowWNBA = false
        shouldShowCBB = false
        shouldShowNHL = false
        shouldShowSoccer = false
        shouldShowMLB = false
        shouldShowGolf = false
        shouldShowTennis = false
        shouldShowRacing = false
        shouldShowCricket = false
        switch sportType {
        case .hockey:
            shouldShowNHL = true
        case .nfl:
            shouldShowNFL = true
        case .basketball:
            shouldShowNBA = true
        case .mlb:
            shouldShowMLB = true
        case .soccer:
            shouldShowSoccer = true
        case .golf:
            shouldShowGolf = true
        case .tennis:
            shouldShowTennis = true
        case .racing:
            shouldShowRacing = true
        case .cricket:
            shouldShowCricket = true
        }
        recomputeEnabledSports()
    }
}
extension Array: @retroactive RawRepresentable where Element: Codable {
    public init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let result = try? JSONDecoder().decode([Element].self, from: data)
        else {
            return nil
        }
        self = result
    }
    
    public var rawValue: String {
        guard let data = try? JSONEncoder().encode(self),
              let result = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return result
    }
}

extension Notification.Name {
    /// College football was switched on or off (see `UserDefaultStorage.recomputeEnabledSports`).
    static let collegeFootballSwitchDidChange = Notification.Name("collegeFootballSwitchDidChange")
}

/// Which basketball leagues are on: the NBA, the WNBA and college each have their own
/// switch, and the basketball section shows when any is on.
struct BasketballPreference: Equatable, Sendable {
    var showNBA: Bool
    var showWNBA: Bool
    var showCollege: Bool

    var isOn: Bool { showNBA || showWNBA || showCollege }

    /// Whether `league`'s games show (hidden competitions are checked separately).
    func admits(_ league: Leagues) -> Bool {
        switch league {
        case .wnba: showWNBA
        case .ncaaMBBTournament: showCollege
        default: showNBA
        }
    }
}

private extension UserDefaults {
    /// KVO handle for the auto-follow key: the property name must match the stored key.
    @objc dynamic var autoFollowEventIDs: [String]? { stringArray(forKey: "autoFollowEventIDs") }
}
