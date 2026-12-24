//
//  UpsellCoordinator.swift
//  SportsCal
//
//  Central gatekeeper for contextual paywall prompts. Before this, the only
//  upsell paths were a feature-tap alert and explicit "Subscribe" buttons —
//  no timing, no frequency caps. This routes intent-ranked triggers through a
//  single throttle so we ask at high-intent moments without nagging (which, at
//  this app's scale, costs a review and word-of-mouth we can't spare).
//
//  Presentation is left to the caller via a `present` closure (some sites show
//  the RevenueCat paywall sheet, others a soft alert), so this stays free of
//  view state. The eligibility decision is a pure function (`UpsellPolicy`) for
//  unit-testing.
//

import Foundation

extension Notification.Name {
    /// Posted by deeply-nested call sites (e.g. the native ad card) that can't
    /// reach `sheetType` to ask ContentView to present the paywall. Used for
    /// *explicit* user upgrade taps, which are not throttled.
    static let requestPaywall = Notification.Name("requestPaywall")
}

/// A reason to consider showing a paywall, ranked by intent. Raw label is the
/// `trigger` field on `paywall_shown` telemetry.
enum UpsellTrigger: String {
    /// Right after onboarding completes — peak intent, the trial offer.
    case postOnboarding = "post_onboarding"
    /// User hit the free game-start reminder cap.
    case freeReminderCapHit = "free_reminder_cap"
    /// User opened a favorite team's game while it's live.
    case favoriteLiveGameOpened = "favorite_live_opened"
    /// Periodic re-ask for long-time free users.
    case nthSession = "nth_session"
    /// User tried to apply a theme (accent color or app icon) in Settings → Themes.
    case theme = "theme"
    /// User went past the free custom alert allowance (1 player with 1 rule) or
    /// tapped a locked Game Alerts situation.
    case customAlertCap = "custom_alert_cap"
    /// Tapped custom fantasy scoring or league import in the Fantasy hub.
    case fantasy = "fantasy"
    /// Started a Live Activity from the app (Follow on a live game): the game just
    /// landed on their Lock Screen. Contextual, throttled.
    case liveActivityStarted = "live_activity_started"
    /// Came back to the app while a Live Activity is running (usually one that
    /// auto-follow or Big Games started by push). Contextual, throttled.
    case liveActivityRunning = "live_activity_running"
    /// Turned on a Big Games auto-follow (NFL playoffs, the CFP, prime time) in
    /// Settings › Notifications. Contextual, throttled.
    case bigGamesEnabled = "big_games_enabled"
    /// Tapped a locked Live Activity style in Settings › Themes (explicit).
    case liveActivityStyle = "live_activity_style"

    // Direct opens: the user went looking for Pro. No throttling applies.
    /// Settings → Scoreline Pro.
    case settings = "settings"
    /// Mac About panel / Settings → About.
    case about = "about"
    /// The Mac menu bar extra's "Subscribe…" (free users see no live scores there).
    case menuBar = "menu_bar"
    /// "Remove ads" on a native ad card.
    case adCard = "ad_card"
    /// A paywall opened without a known reason (a hub's Pro alert, older paths).
    case direct = "direct"

    /// The Pro feature the paywall should lead with for this trigger, if any.
    var featured: PaywallFeature? {
        switch self {
        case .theme: return .themes
        case .liveActivityStarted, .liveActivityRunning, .bigGamesEnabled, .liveActivityStyle:
            return .liveActivityStyles
        case .customAlertCap: return .customAlerts
        case .fantasy: return .fantasy
        case .freeReminderCapHit: return .reminders
        case .adCard: return .adFree
        case .menuBar: return .menuBar
        #if os(macOS)
        case .favoriteLiveGameOpened: return .menuBar
        #else
        case .favoriteLiveGameOpened: return .scoreAlerts
        #endif
        default: return nil
        }
    }

    /// The paywall's header line for this moment, in place of the featured pitch.
    var headline: String? {
        switch self {
        case .liveActivityStarted, .liveActivityRunning:
            return String(localized: "Your game's on your Lock Screen. Make it yours.")
        case .bigGamesEnabled:
            return String(localized: "Every big game on your Lock Screen, your way.")
        default: return nil
        }
    }

    /// The post-onboarding trial offer is a one-time peak-intent moment, exempt
    /// from the day-cooldown (still bounded by the per-session cap).
    var respectsCooldown: Bool { self != .postOnboarding }
}

/// Pure throttle policy — no persistence, no UIKit.
enum UpsellPolicy {
    /// At most one hard paywall per app session.
    static let maxPerSession = 1
    /// Minimum days between contextual asks.
    static let cooldownDays: Double = 3

    static func shouldShow(
        trigger: UpsellTrigger,
        lastShownAt: Date?,
        sessionCount: Int,
        now: Date
    ) -> Bool {
        guard sessionCount < maxPerSession else { return false }
        if trigger.respectsCooldown, let last = lastShownAt {
            let days = now.timeIntervalSince(last) / 86_400
            guard days >= cooldownDays else { return false }
        }
        return true
    }
}

@Observable
final class UpsellCoordinator {
    static let shared = UpsellCoordinator()

    @ObservationIgnored private let defaults = UserDefaults.standard
    /// Resets each launch (in-memory) — enforces the per-session cap.
    @ObservationIgnored private var sessionCount = 0

    private init() {}

    private enum Keys {
        static let lastShown = "lastPaywallShownAt"
    }

    /// Consider showing a paywall for `trigger`. Returns true and invokes
    /// `present` iff the user is free, not suppressed, and within the throttle.
    /// Records the timestamp and hands the trigger to the paywall, which records
    /// `paywall_shown` when it appears.
    ///
    /// - Parameter suppressed: pass true to skip even an eligible prompt (e.g. a
    ///   live match is on screen and we don't want to interrupt it).
    @discardableResult
    func request(
        _ trigger: UpsellTrigger,
        suppressed: Bool = false,
        now: Date = Date(),
        present: () -> Void
    ) -> Bool {
        // Never upsell existing subscribers.
        guard !SubscriptionManager.shared.isPro else { return false }
        guard !suppressed else { return false }

        let last = defaults.object(forKey: Keys.lastShown) as? Date
        guard UpsellPolicy.shouldShow(
            trigger: trigger,
            lastShownAt: last,
            sessionCount: sessionCount,
            now: now
        ) else {
            return false
        }

        sessionCount += 1
        defaults.set(now, forKey: Keys.lastShown)
        pendingTrigger = trigger
        present()
        return true
    }

    /// For an explicit tap on a Pro-only action (e.g. applying a theme): always
    /// presents for free users — throttling a direct request would read as a
    /// broken button — but still records `paywall_shown` with the trigger and
    /// counts toward the session cap so a contextual ask doesn't follow it.
    @discardableResult
    func requestExplicit(
        _ trigger: UpsellTrigger,
        now: Date = Date(),
        present: () -> Void
    ) -> Bool {
        guard !SubscriptionManager.shared.isPro else { return false }
        sessionCount += 1
        defaults.set(now, forKey: Keys.lastShown)
        pendingTrigger = trigger
        present()
        return true
    }

    // MARK: - Trigger hand-off to the paywall

    /// Why the next paywall is opening. The paywall takes it when it appears and
    /// records `paywall_shown` itself, so direct opens (Settings, the ad card, the
    /// Mac menu bar) are counted too, and it can lead with the matching feature.
    @ObservationIgnored private var pendingTrigger: UpsellTrigger?

    /// Tags a direct open (no throttling: the user asked for it).
    func noteDirectOpen(_ trigger: UpsellTrigger) {
        pendingTrigger = trigger
    }

    /// The trigger for the paywall that's appearing now; `.direct` if none was noted.
    func takePendingTrigger() -> UpsellTrigger {
        defer { pendingTrigger = nil }
        return pendingTrigger ?? .direct
    }

    // MARK: - Live Activity moments

    /// When a notification, Live Activity, widget or link last opened a game.
    @ObservationIgnored private var lastExternalGameOpen: Date?

    /// A game opened from outside the app (tapping the Live Activity itself, a
    /// notification, a widget): the Live Activity ask stays out of the way for a bit.
    func noteGameOpenedExternally(now: Date = Date()) {
        lastExternalGameOpen = now
    }

    /// The Live Activity ask (a Live Activity started or running, Big Games turned on):
    /// the peak-excitement moment, so it leads with the Lock Screen styles. Throttled
    /// like any contextual ask, and asked at most once per install: every moment is a
    /// candidate until the throttle lets one through, then none are.
    @discardableResult
    func requestLiveActivityMoment(_ trigger: UpsellTrigger, now: Date = Date(), present: () -> Void) -> Bool {
        let askedKey = "upsell.liveActivityMomentShown"
        guard LiveActivityUpsellPolicy.mayAsk(
            alreadyAsked: defaults.bool(forKey: askedKey),
            lastExternalGameOpen: lastExternalGameOpen,
            now: now
        ) else { return false }
        let shown = request(trigger, now: now, present: present)
        if shown { defaults.set(true, forKey: askedKey) }
        return shown
    }
}

/// Pure gate for the Live Activity ask, before the shared throttle.
enum LiveActivityUpsellPolicy {
    /// How long after opening a game from outside the app the ask holds off.
    static let externalOpenGrace: TimeInterval = 60

    static func mayAsk(alreadyAsked: Bool, lastExternalGameOpen: Date?, now: Date) -> Bool {
        guard !alreadyAsked else { return false }
        if let last = lastExternalGameOpen, now.timeIntervalSince(last) < externalOpenGrace { return false }
        return true
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

extension LiveActivityUpsellPolicy {
    /// A team-sport Live Activity is on screen: the card the Pro styles restyle
    /// (races, golf and tennis keep their own cards in every style).
    @MainActor static var hasStylableActivityRunning: Bool {
        Activity<LiveSportActivityAttributes>.activities.contains { activity in
            let state = activity.content.state
            return activity.activityState == .active && state.race == nil && state.tennis == nil
        }
    }
}
#endif
