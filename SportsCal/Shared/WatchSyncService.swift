//
//  WatchSyncService.swift
//  SportsCal (iOS)
//
//  iPhone-side WatchConnectivity handler.
//  Sends sport prefs, favorites, and hidden competitions to Watch.
//  Receives favorites changes from Watch.
//

#if os(iOS)
import Foundation
import WatchConnectivity
import Observation
import SportsCalModel
import ActivityKit

final class PhoneWatchSyncService: NSObject, WCSessionDelegate {
    static let shared = PhoneWatchSyncService()

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        observeProStatus()
    }

    // MARK: - Pro on the watch

    /// Context key the watch reads into `WatchProStatus`.
    static let watchProKey = "watch.isPro"
    /// Set when the watch asked for the paywall; the next foreground presents it.
    static let pendingPaywallKey = "watch.pendingPaywallRequest"

    /// Re-sends the context whenever Pro flips (purchase, restore, lapse), so the
    /// watch's layouts and accent follow without waiting for a preference change.
    private func observeProStatus() {
        #if !WIDGET_EXTENSION
        withObservationTracking {
            _ = SubscriptionManager.shared.isPro
        } onChange: {
            // A singleton: reach it again rather than capture self across threads.
            DispatchQueue.main.async {
                PhoneWatchSyncService.shared.syncAllPreferences()
                PhoneWatchSyncService.shared.observeProStatus()
            }
        }
        #endif
    }

    /// The app's Pro entitlement. This file also compiles into the widget extension,
    /// which has no SubscriptionManager (and never syncs the watch).
    private static var phoneIsPro: Bool {
        #if WIDGET_EXTENSION
        return false
        #else
        return SubscriptionManager.shared.isPro
        #endif
    }

    /// Whether the watch asked for the paywall since the last check; clears the request.
    /// Pro users never see it.
    func takePendingPaywallRequest() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.pendingPaywallKey) else { return false }
        defaults.removeObject(forKey: Self.pendingPaywallKey)
        return !Self.phoneIsPro
    }

    private func handleWatchPaywallRequest() {
        UserDefaults.standard.set(true, forKey: Self.pendingPaywallKey)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .watchRequestedPaywall, object: nil)
        }
    }

    // MARK: - Send Preferences to Watch

    /// Call this when sport prefs, favorites, or hidden competitions change.
    func syncAllPreferences() {
        guard WCSession.default.activationState == .activated else { return }

        let defaults = UserDefaults(suiteName: "group.Komodo.SportsCal")
        // Names, not the stored payload: since the v2 (ID-based) favorites schema the
        // "Favorites" key holds a dictionary, which `stringArray` read as nothing.
        let favorites = Favorites.storedTeamNames(in: defaults)
        let hidden = defaults?.stringArray(forKey: "hiddenCompetitions") ?? []

        let context: [String: Any] = [
            "shouldShowNBA": defaults?.bool(forKey: "shouldShowNBA") ?? false,
            "shouldShowSoccer": defaults?.bool(forKey: "shouldShowSoccer") ?? false,
            "shouldShowNHL": defaults?.bool(forKey: "shouldShowNHL") ?? false,
            "shouldShowMLB": defaults?.bool(forKey: "shouldShowMLB") ?? false,
            "shouldShowNFL": defaults?.bool(forKey: "shouldShowNFL") ?? false,
            "shouldShowCFB": defaults?.bool(forKey: "shouldShowCFB") ?? false,
            "shouldShowGolf": defaults?.bool(forKey: "shouldShowGolf") ?? false,
            "shouldShowTennis": defaults?.bool(forKey: "shouldShowTennis") ?? false,
            "shouldShowRacing": defaults?.bool(forKey: "shouldShowRacing") ?? false,
            "shouldShowCricket": defaults?.bool(forKey: "shouldShowCricket") ?? false,
            "favoritesOnlyNBA": defaults?.bool(forKey: "favoritesOnlyNBA") ?? false,
            "favoritesOnlySoccer": defaults?.bool(forKey: "favoritesOnlySoccer") ?? false,
            "favoritesOnlyNHL": defaults?.bool(forKey: "favoritesOnlyNHL") ?? false,
            "favoritesOnlyMLB": defaults?.bool(forKey: "favoritesOnlyMLB") ?? false,
            "favoritesOnlyNFL": defaults?.bool(forKey: "favoritesOnlyNFL") ?? false,
            "favoritesOnlyGolf": defaults?.bool(forKey: "favoritesOnlyGolf") ?? false,
            "favoritesOnlyTennis": defaults?.bool(forKey: "favoritesOnlyTennis") ?? false,
            "favoritesOnlyRacing": defaults?.bool(forKey: "favoritesOnlyRacing") ?? false,
            "favoritesOnlyCricket": defaults?.bool(forKey: "favoritesOnlyCricket") ?? false,
            "coverageTennis": EventCoverage.stored(for: .tennis, in: defaults).rawValue,
            "coverageGolf": EventCoverage.stored(for: .golf, in: defaults).rawValue,
            "cfbSelection": CollegeFootballSelection.stored(in: defaults).rawValue,
            "favorites": favorites,
            "hiddenCompetitions": hidden,
            // Effective Themes accent (0xRRGGBB, already Pro-gated); -1 = default.
            AppAccentReader.effectiveHexKey: AppAccentReader.effectiveHex(in: defaults) ?? -1,
            // Pro status for the watch's Pro extras (live layouts, accent). Key shared
            // with the watch's `WatchProStatus.isProKey`.
            Self.watchProKey: Self.phoneIsPro,
        ]

        let full = context
            .merging(attestationPayload()) { current, _ in current }
            .merging(alertCoveragePayload(defaults: defaults)) { current, _ in current }
        try? WCSession.default.updateApplicationContext(full)
    }

    // MARK: - Alert coverage

    /// What this phone already alerts the wrist about, so the watch's background score
    /// alerts don't double up (watch side: `PhoneAlertCoverage`). iPhone notifications and
    /// Live Activity alert updates both reach the paired watch.
    /// - Score alerts are Pro (`ProFeature.goalAlerts`), on the watch too.
    /// - Auto-follow starts a Live Activity for every followed team's game, which alerts
    ///   on scores for Pro (`GameViewModel.activityAlertsAllowed`), if Live Activities are on.
    /// - Soccer teams with alerts on get server goal pushes (`SoccerAlertRegistrar`).
    private func alertCoveragePayload(defaults: UserDefaults?) -> [String: Any] {
        #if WIDGET_EXTENSION
        // Not compiled with the Pro gate; the widget never syncs to the watch anyway.
        return [:]
        #else
        let entitled = SubscriptionManager.shared.canUse(.goalAlerts)
        let autoFollow = UserDefaults.standard.object(forKey: "autoFollowFavorites") as? Bool ?? true
        let activitiesOn = ActivityAuthorizationInfo().areActivitiesEnabled
        let kinds = defaults?.stringArray(forKey: "soccerAlertKinds")
        let goalsOn = kinds.map { $0.contains(SoccerAlertKind.goal.rawValue) } ?? true
        let teamIDs = Set(defaults?.stringArray(forKey: "teamAlertTeamIDs") ?? [])
        let soccerTeams = goalsOn ? NotificationGate.activeTeamAlertIDs(teamIDs, isPro: entitled).sorted() : []
        return [
            "watchAlerts.scoreAlertsEntitled": entitled,
            "watchAlerts.liveActivitiesAlertFavorites": entitled && autoFollow && activitiesOn,
            "watchAlerts.soccerGoalTeamIDs": soccerTeams,
        ]
        #endif
    }

    // MARK: - Attestation relay

    /// The watch's slice of the application context: a restricted session token
    /// minted by this phone on the watch's behalf.
    ///
    /// `updateApplicationContext` replaces the whole dictionary, so the token
    /// has to travel alongside the preferences rather than in a context of its
    /// own — sending it separately would wipe the prefs and vice versa.
    private func attestationPayload() -> [String: Any] {
        guard let relay = cachedRelay, relay.expiresAt.timeIntervalSinceNow > 60 else { return [:] }
        return [
            "attestToken": relay.token,
            "attestTokenExpiresAt": relay.expiresAt.timeIntervalSince1970,
        ]
    }

    private var cachedRelay: (token: String, expiresAt: Date)?

    /// Mints a watch token and pushes it across.
    ///
    /// Called on activation and after the app refreshes its own token, so the
    /// watch usually holds a live one before it ever needs it. Silent on
    /// failure by design: the relay is an enhancement, and a watch without a
    /// token falls back to the shared API key.
    func refreshAttestationToken() {
        guard WCSession.default.activationState == .activated else { return }
        Task {
            guard let relay = await Attestation.shared.proxyTokenForWatch() else { return }
            await MainActor.run {
                self.cachedRelay = relay
                self.syncAllPreferences()
            }
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            syncAllPreferences()
            refreshAttestationToken()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    // Receive favorites changes from Watch
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let action = message["action"] as? String else { return }

        if action == "requestAttestToken" {
            // The watch noticed its token is close to expiry and the phone is
            // reachable. Mint a fresh one rather than making it wait for the
            // next preference change to carry one across.
            refreshAttestationToken()
            return
        }

        if action == "requestPaywall" {
            handleWatchPaywallRequest()
            return
        }

        if action == Self.changeFavoritesAction {
            handleWatchFavoritesChange(message)
            return
        }

        // Pre-3.9 watches sent the whole list. Apply it as a change against what we
        // follow, so it goes through `Favorites` rather than over its stored payload.
        if action == "updateFavorites", let favorites = message["favorites"] as? [String] {
            let current = Set(Favorites.storedTeamNames())
            let wanted = Set(favorites)
            handleWatchFavoritesChange([
                "added": Array(wanted.subtracting(current)),
                "removed": Array(current.subtracting(wanted)),
            ])
        }
    }

    // Queued requests from the watch (sent while the phone app wasn't reachable).
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        switch userInfo["action"] as? String {
        case "requestPaywall": handleWatchPaywallRequest()
        case Self.changeFavoritesAction: handleWatchFavoritesChange(userInfo)
        default: break
        }
    }

    /// Teams followed or unfollowed on the watch (`added` / `removed`, team names).
    static let changeFavoritesAction = "changeFavorites"

    /// Hands a watch favourites change to the app, which applies it through its
    /// `Favorites` (see `SportsCalApp`): that resolves names to IDs, saves, and syncs
    /// the result back to the watch.
    private func handleWatchFavoritesChange(_ payload: [String: Any]) {
        let added = payload["added"] as? [String] ?? []
        let removed = payload["removed"] as? [String] ?? []
        guard !added.isEmpty || !removed.isEmpty else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .watchChangedFavorites, object: nil,
                                            userInfo: ["added": added, "removed": removed])
        }
    }
}

extension Notification.Name {
    /// The watch's "Get Pro on iPhone" row: ContentView presents the paywall.
    static let watchRequestedPaywall = Notification.Name("watchRequestedPaywall")
    /// Teams followed or unfollowed on the watch; userInfo `added` / `removed` ([String]).
    static let watchChangedFavorites = Notification.Name("watchChangedFavorites")
}
#endif
