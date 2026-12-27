//
//  WatchSyncService.swift
//  SportsCalWatch
//
//  Watch-side WatchConnectivity handler.
//  Receives sport prefs, favorites, and hidden competitions from iPhone.
//  Sends favorites changes back to iPhone.
//

import Foundation
import Observation
import WatchConnectivity

@Observable
final class WatchSyncService: NSObject, WCSessionDelegate {
    static let shared = WatchSyncService()

    /// Called when preferences are updated from iPhone
    var onPreferencesUpdated: (() -> Void)?

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: - Sending to iPhone

    /// Tells the iPhone which teams were followed or unfollowed here. A change, not the
    /// whole list, so a watch set up on its own never wipes what the phone follows.
    /// Sent live when the phone is reachable, else queued for when it next is.
    func sendFavoritesChange(added: [String] = [], removed: [String] = []) {
        guard !added.isEmpty || !removed.isEmpty,
              WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let payload: [String: Any] = ["action": "changeFavorites", "added": added, "removed": removed]
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(payload)
            }
        } else {
            WCSession.default.transferUserInfo(payload)
        }
    }

    /// Asks the iPhone to show the Pro paywall the next time Scoreline is opened there.
    /// Sent live when the phone is reachable, else queued (`transferUserInfo`) so it
    /// lands whenever the phone app next runs. No purchase happens on the watch.
    func requestPaywallOnPhone() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let payload: [String: Any] = ["action": Self.requestPaywallAction]
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(payload)
            }
        } else {
            WCSession.default.transferUserInfo(payload)
        }
    }

    /// Message action the phone handles in `PhoneWatchSyncService`.
    static let requestPaywallAction = "requestPaywall"

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            // Read any queued application context
            applyContext(session.receivedApplicationContext)
            requestAttestTokenIfNeeded()
        }
    }

    /// Asks the phone to mint a fresh watch token when the one we hold is close
    /// to lapsing. Only possible while the phone is reachable; otherwise the
    /// token simply ages out and reads fall back to the shared API key.
    func requestAttestTokenIfNeeded() {
        guard WatchRelayedToken.needsRefresh(),
              WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["action": "requestAttestToken"], replyHandler: nil, errorHandler: nil)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        applyContext(applicationContext)
    }

    // MARK: - Apply Context

    private func applyContext(_ context: [String: Any]) {
        let defaults = UserDefaults.standard

        // Session token relayed by the phone. The watch cannot attest (no
        // DCAppAttestService on watchOS), so this is its only route to an
        // attested credential; absent one it falls back to the shared API key.
        if let token = context["attestToken"] as? String,
           let expiry = context["attestTokenExpiresAt"] as? TimeInterval {
            WatchRelayedToken.store(token, expiresAt: Date(timeIntervalSince1970: expiry))
        }

        // Sport preferences
        if let nba = context["shouldShowNBA"] as? Bool { defaults.set(nba, forKey: "shouldShowNBA") }
        if let soccer = context["shouldShowSoccer"] as? Bool { defaults.set(soccer, forKey: "shouldShowSoccer") }
        if let nhl = context["shouldShowNHL"] as? Bool { defaults.set(nhl, forKey: "shouldShowNHL") }
        if let mlb = context["shouldShowMLB"] as? Bool { defaults.set(mlb, forKey: "shouldShowMLB") }
        if let nfl = context["shouldShowNFL"] as? Bool { defaults.set(nfl, forKey: "shouldShowNFL") }
        if let cfb = context["shouldShowCFB"] as? Bool { defaults.set(cfb, forKey: "shouldShowCFB") }
        if let golf = context["shouldShowGolf"] as? Bool { defaults.set(golf, forKey: "shouldShowGolf") }
        if let tennis = context["shouldShowTennis"] as? Bool { defaults.set(tennis, forKey: "shouldShowTennis") }
        if let racing = context["shouldShowRacing"] as? Bool { defaults.set(racing, forKey: "shouldShowRacing") }
        if let cricket = context["shouldShowCricket"] as? Bool { defaults.set(cricket, forKey: "shouldShowCricket") }

        // Favorites-only per-sport
        if let v = context["favoritesOnlyNBA"] as? Bool { defaults.set(v, forKey: "favoritesOnlyNBA") }
        if let v = context["favoritesOnlySoccer"] as? Bool { defaults.set(v, forKey: "favoritesOnlySoccer") }
        if let v = context["favoritesOnlyNHL"] as? Bool { defaults.set(v, forKey: "favoritesOnlyNHL") }
        if let v = context["favoritesOnlyMLB"] as? Bool { defaults.set(v, forKey: "favoritesOnlyMLB") }
        if let v = context["favoritesOnlyNFL"] as? Bool { defaults.set(v, forKey: "favoritesOnlyNFL") }
        if let v = context["favoritesOnlyGolf"] as? Bool { defaults.set(v, forKey: "favoritesOnlyGolf") }
        if let v = context["favoritesOnlyTennis"] as? Bool { defaults.set(v, forKey: "favoritesOnlyTennis") }
        if let v = context["favoritesOnlyRacing"] as? Bool { defaults.set(v, forKey: "favoritesOnlyRacing") }
        if let v = context["favoritesOnlyCricket"] as? Bool { defaults.set(v, forKey: "favoritesOnlyCricket") }
        if let v = context["coverageTennis"] as? String { defaults.set(v, forKey: "coverageTennis") }
        if let v = context["coverageGolf"] as? String { defaults.set(v, forKey: "coverageGolf") }
        if let v = context["cfbSelection"] as? String { defaults.set(v, forKey: "cfbSelection") }

        // What the phone already alerts for, so background score alerts don't double up
        // (see `PhoneAlertCoverage`). Absent from phone builds before 3.9.
        if let v = context[PhoneAlertCoverage.entitledKey] as? Bool { defaults.set(v, forKey: PhoneAlertCoverage.entitledKey) }
        if let v = context[PhoneAlertCoverage.liveActivitiesKey] as? Bool { defaults.set(v, forKey: PhoneAlertCoverage.liveActivitiesKey) }
        if let v = context[PhoneAlertCoverage.soccerTeamsKey] as? [String] { defaults.set(v, forKey: PhoneAlertCoverage.soccerTeamsKey) }

        // Favorites
        if let favorites = context["favorites"] as? [String] {
            defaults.set(favorites, forKey: "Favorites")
        }

        // Hidden competitions
        if let hidden = context["hiddenCompetitions"] as? [String] {
            defaults.set(hidden, forKey: "hiddenCompetitions")
        }

        // Themes accent (already Pro-gated by the phone); -1 = default look.
        if let hex = context[AppAccentReader.effectiveHexKey] as? Int {
            if hex >= 0 {
                defaults.set(hex, forKey: AppAccentReader.effectiveHexKey)
            } else {
                defaults.removeObject(forKey: AppAccentReader.effectiveHexKey)
            }
        }

        // Pro status, with the accent kept alongside it for the complications. Older
        // phone builds don't send `watch.isPro`; leave the stored value alone then.
        if let isPro = context[WatchProStatus.isProKey] as? Bool {
            let hex = (context[AppAccentReader.effectiveHexKey] as? Int).flatMap { $0 >= 0 ? $0 : nil }
            WatchProStatus.store(isPro: isPro, accentHex: hex)
        }

        DispatchQueue.main.async { [weak self] in
            self?.onPreferencesUpdated?()
        }
    }
}
