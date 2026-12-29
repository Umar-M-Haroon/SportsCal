//
//  ActivityModel.swift
//  SportsCalServer
//
//  Created by Umar Haroon on 11/1/22.
//

import Foundation
import SportsCalModel
import Vapor
import APNSCore
import Crypto

public struct ContentState: Codable, Hashable {
    var homeScore: Int
    var awayScore: Int
    var status: String?
    var progress: String?
    var lastPlay: String? = nil
    /// Outs and runners, down and distance, win probability. Optional so builds that
    /// predate it decode the payload fine; they just don't show the strip.
    var situation: LiveActivitySituation? = nil
    /// F1: session + top three; golf: round + top three (+ the followed player).
    /// Optional for the same reason as `situation`.
    var race: LiveActivityRace? = nil
    /// Soccer: red cards and the latest goal. Optional for the same reason.
    var soccer: LiveActivitySoccer? = nil
    /// Tennis: games per set, tiebreaks, serve. `homeScore`/`awayScore` carry sets won.
    var tennis: LiveActivityTennis? = nil
    /// Team sports: the game so far (margin, win probability) for the Pro Momentum
    /// style's sparkline, advanced from this device's last pushed state. Optional for
    /// the same reason; older builds ignore the key. About 200 bytes at its largest.
    var momentum: LiveActivityMomentum? = nil

    /// Deterministic content hash, safe to share across processes. Swift's
    /// `Hashable.hashValue` uses a per-process random seed and cannot be used
    /// as a Redis claim key.
    func stableHash() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct LiveSportAttributes: Codable, Sendable {
    var homeTeam: String
    var awayTeam: String
    var eventID: String
    /// Optional league-style short abbreviations (e.g. "PHI", "BOS") — when
    /// available, the iOS widget uses these in the Dynamic Island compact and
    /// minimal slots where raster team logos get tinted to silhouettes. Defaults
    /// to nil so existing code paths and the iOS Codable decoder both stay happy.
    var homeTeamShort: String? = nil
    var awayTeamShort: String? = nil
    /// Soccer: the widget puts the home side first. Nil (away first) elsewhere; older
    /// app builds ignore the key.
    var displaysHomeFirst: Bool? = nil
    /// Team colours, 6-digit hex. Older app builds ignore the keys.
    var homeColorHex: String? = nil
    var awayColorHex: String? = nil
    /// Logo URLs: the app fetches them when iOS wakes it for a push-started activity.
    var homeBadgeURL: String? = nil
    var awayBadgeURL: String? = nil
    /// The game's `SportType` raw value, so the widget picks the right clutch rules
    /// instead of inferring the sport. Older app builds ignore the key.
    var sport: String? = nil
}

/// Which APNS gateway a given device token belongs to. Sandbox tokens come
/// from Xcode-built dev devices (development entitlement); production tokens
/// come from TestFlight / App Store builds. The two are not interchangeable —
/// a token sent to the wrong gateway returns `BadDeviceToken`.
enum APNSEnvironment: String, Codable, Sendable {
    case sandbox
    case production
}

struct PushToStartRegistration: Codable, Content {
    var token: String
    var favorites: [String]
    var eventIDs: [String]? = nil
    /// Sent (true) by app builds with college football switched on. Absent from every
    /// older build, which must never be started on a college game: favorites match by
    /// name, college shares names with other sports (Duke, UConn), and those builds
    /// can't handle the league.
    var college: Bool? = nil
    /// Sent (true) by builds that list a followed college football team by its team ID
    /// ("ncaaf-333") instead of the school's name, which its basketball team shares.
    var collegeByID: Bool? = nil
}

/// A client-emitted funnel event ingested by `POST /v2025/telemetry`. Mirrors the
/// iOS `MonetizationTelemetry` helper. Fed into the same `Telemetry` composite as
/// server events so it lands in the Redis per-day counters + structured logs.
struct ClientTelemetryEvent: Codable, Content {
    var event: String
    var fields: [String: String]? = nil

    /// Allow-list that bounds Redis counter cardinality — the app API key ships in
    /// every binary and is extractable, so a leaked key must not be able to mint
    /// arbitrary counter keys. Keep in sync with `MonetizationTelemetry.Event`.
    static let allowedEvents: Set<String> = Set<String>([
        "paywall_shown",
        "paywall_dismissed",
        "purchase_completed",
        "trial_started",
        // Pro turned on without a paywall purchase: a restore, or an existing
        // subscriber / Lifetime owner on a new device or reinstall, or a renewal.
        // Kept out of purchase_completed / trial_started so those count real sales.
        "pro_activated",
        // Paywall funnel (inside the paywall view).
        "paywall_plan_selected",
        "paywall_purchase_started",
        "paywall_purchase_cancelled",
        "paywall_purchase_failed",
        "paywall_restore",
        "gate_hit",
        // Pre-3.9 apps: sent whenever the app asked for the rating prompt.
        "rating_prompt_shown",
        // 3.9+: the app asked for the system rating prompt (`trigger` = the happy
        // moment), and a happy moment was noted for a later ask.
        "rating_prompt_requested",
        "rating_moment_noted",
        // The "Rate Scoreline" row in Settings (sent by the app since 3.x, dropped
        // here until it was allow-listed).
        "rate_row_tapped",
        "ad_upsell_tapped",
        "activation_first_favorite",
        "activation_notifications_enabled",
        "whats_new_shown",
        "whats_new_action",
        "app_active",
        // Custom live alerts.
        "custom_alert_rule_created",
        "custom_alert_cap_hit",
        "custom_alert_action",
        // Growth: share cards.
        "share_card_shared",
        // Feature reach (see `reachFeatures`).
        "feature_opened",
        // Apple Watch (platform `watchos`). DAU comes from the watch's own `app_active`.
        "watch_opened",
        "watch_game_opened",
        "complication_tapped",
        "watch_score_alert",
    ]).union(activationEvents)

    /// `feature_opened` values, in the order the admin "Feature reach" table lists
    /// them. Clients send each at most once per UTC day per install (reach, not
    /// taps), from every install, legacy included. Each gets its own unique-install
    /// HLL (`telemetry:uniq:client.feature_opened.<feature>:…`) so 7/30-day reach is
    /// a PFCOUNT union. Keep in sync with iOS `MonetizationTelemetry.Feature`.
    static let reachFeatures: [String] = [
        "game_detail",
        "browse",
        "calendar",
        "team_page",
        "league_hub",
        "match_centre",
        "playoff_bracket",
        "fantasy",
        "themes",
        "share_card",
        "menu_bar",
    ]

    /// `trigger` values of `rating_prompt_requested` / `rating_moment_noted`, in the
    /// order the admin lists them. Keep in sync with iOS `RatingMoment.telemetryValue`.
    static let ratingPromptTriggers: [String] = [
        "favorite_win",
        "live_activity_final",
        "game_detail_days",
        "fantasy_win",
    ]

    /// The install-once activation funnel, in funnel order. Clients send each at
    /// most once per install and only from installs in a retention cohort (never
    /// upgraded legacy installs). Keep in sync with `MonetizationTelemetry.Event`.
    static let activationFunnel: [String] = [
        "activation_onboarding_started",
        "activation_onboarding_completed",
        "activation_first_favorite",
        "activation_notifications_granted",
        "activation_notifications_denied",
        "activation_first_reminder_set",
        "activation_first_live_activity",
        "activation_widget_installed",
        "activation_first_game_detail_opened",
    ]
    static let activationEvents: Set<String> = Set(activationFunnel)

    /// Distribution channel tag (`fields.channel`). Anything else → `unknown`
    /// (also what pre-channel app builds land in). `debug` is kept, segregated.
    static let allowedChannels: Set<String> = ["debug", "testflight", "appstore"]

    /// `fields.platform`. Anything else → `unknown`.
    static let allowedPlatforms: Set<String> = ["ios", "macos", watchPlatform]

    /// The Apple Watch app. It has its own install ID, so a phone + watch user is two
    /// installs: the admin keeps watch DAU apart from the app totals (`appPlatforms`).
    static let watchPlatform = "watchos"

    /// Platforms whose installs are app users (the headline DAU/WAU/MAU): everything
    /// but the watch, plus `unknown` (pre-platform phone builds).
    static let appPlatforms: [String] = allowedPlatforms.subtracting([watchPlatform]).sorted() + ["unknown"]

    /// Events whose install IDs go into a per-day HLL so the funnel can be read
    /// per user, not per event. `app_active` has its own DAU key (by platform).
    static let uniqueEvents: Set<String> = Set<String>([
        "gate_hit",
        "paywall_shown",
        "paywall_dismissed",
        "purchase_completed",
        "trial_started",
        "pro_activated",
        "paywall_purchase_started",
        "activation_first_favorite",
        "activation_notifications_enabled",
        // Any tracked feature (each feature also has its own HLL, see `reachFeatures`).
        "feature_opened",
        // Installs asked for a rating (Apple caps the prompt per install, so per-user
        // counts are the meaningful ones).
        "rating_prompt_requested",
        "watch_opened",
        "watch_game_opened",
        "complication_tapped",
    ]).union(activationEvents)

    /// Which fields get their own `field=value` counter per event. Values are
    /// allow-listed too (unknown → `other`) so key cardinality stays bounded.
    /// (trial vs paid needs no breakout — they're separate events.) `platform` is
    /// already normalized to ios/macos/unknown by the route; `unknown` → `other`.
    static let breakoutFields: [String: [String]] = [
        "paywall_shown": ["trigger", "featured", "platform"],
        "paywall_dismissed": ["trigger", "outcome"],
        "purchase_completed": ["plan", "trigger", "platform"],
        // The app attaches the same paywall context to a trial start.
        "trial_started": ["plan", "trigger", "platform"],
        "pro_activated": ["via", "period", "platform"],
        "paywall_plan_selected": ["plan"],
        "paywall_purchase_started": ["plan", "trigger", "platform"],
        "paywall_purchase_cancelled": ["plan"],
        "paywall_purchase_failed": ["plan"],
        "paywall_restore": ["result"],
        "gate_hit": ["feature"],
        "activation_onboarding_completed": ["sports"],
        // From the app's Follow, or found running (push-to-start) at a foreground.
        "activation_first_live_activity": ["source"],
        "custom_alert_rule_created": ["kind", "sport"],
        "custom_alert_cap_hit": ["kind"],
        "custom_alert_action": ["action"],
        "share_card_shared": ["sport", "state", "kind"],
        "feature_opened": ["feature", "platform"],
        "rating_prompt_requested": ["trigger", "platform"],
        "rating_moment_noted": ["trigger"],
        "watch_game_opened": ["sport"],
        "complication_tapped": ["family"],
        "watch_score_alert": ["sport"],
    ]

    /// Per-event value sets that override `breakoutValues` for a field name another
    /// event already uses with different values (`feature` on `gate_hit` is a
    /// `ProFeature`; on `feature_opened` it is a `reachFeatures` surface).
    static let eventBreakoutValues: [String: [String: Set<String>]] = [
        "feature_opened": ["feature": Set(reachFeatures)],
        // `trigger` on the paywall events is an `UpsellTrigger`; here it's a happy moment.
        "rating_prompt_requested": ["trigger": Set(ratingPromptTriggers)],
        "rating_moment_noted": ["trigger": Set(ratingPromptTriggers)],
    ]

    /// The allowed values of `field` on `event` (anything else is broken out as `other`).
    static func allowedValues(event: String, field: String) -> Set<String> {
        eventBreakoutValues[event]?[field] ?? breakoutValues[field] ?? []
    }

    /// The per-feature reach HLL event name, e.g. `client.feature_opened.fantasy`.
    static func reachEvent(_ feature: String) -> String {
        "client.feature_opened.\(feature)"
    }

    /// Keep in sync with iOS `UpsellTrigger` raw values, `ProFeature` cases and the
    /// paywall's plan / outcome / restore-result values.
    static let breakoutValues: [String: Set<String>] = [
        "trigger": [
            "post_onboarding", "free_reminder_cap", "favorite_live_opened", "nth_session", "theme", "custom_alert_cap",
            "fantasy", "live_activity_started", "live_activity_running", "big_games_enabled", "live_activity_style",
            // Paywall opens that aren't an upsell nudge (sent by the paywall view itself).
            "settings", "about", "menu_bar", "ad_card", "feature_gate", "direct",
        ],
        // The `ProFeature` the paywall led with; `none` = generic paywall.
        "featured": [
            "adFree", "proSettings", "goalAlerts", "preGameReminders", "unlimitedReminders",
            "calendarExport", "customAlerts", "themes", "menuBar", "fantasyLeagues", "liveActivityStyles", "none",
        ],
        "source": ["follow", "running"],
        // `pro_activated`: how Pro came on, and whether the entitlement is in a trial.
        "via": ["restore", "sync"],
        "period": ["trial", "paid"],
        "plan": ["monthly", "annual", "lifetime"],
        "outcome": ["purchased", "closed"],
        "result": ["restored", "none"],
        "platform": allowedPlatforms,
        // iOS `AlertRule.Kind` raw values and share-card kinds, `SportType` raw values (custom alerts send the
        // team sports; share cards any sport), and notification actions.
        "kind": [
            "playerPlay", "playerMilestone", "gameSituation",
            // Share cards: an ordinary game, a playoff game (round label), the bracket.
            "game", "playoff_game", "bracket",
        ],
        "sport": ["basketball", "mlb", "hockey", "soccer", "nfl", "golf", "tennis", "racing", "cricket"],
        // iOS `ShareCardModel.Phase`.
        "state": ["upcoming", "live", "final"],
        "action": ["mute", "turn_off"],
        "feature": ["adFree", "proSettings", "goalAlerts", "preGameReminders", "unlimitedReminders", "calendarExport", "customAlerts", "themes"],
        // iOS `ActivationSignals.sportCountBucket`.
        "sports": ["0", "1", "2", "3-4", "5+"],
        // watchOS `WidgetFamily` names (`WatchTelemetry.complicationFamily`).
        "family": ["circular", "rectangular", "inline", "corner", "unknown"],
    ]
}

/// One blob per install. Persisting token+favorites+events together means a
/// token rotation just overwrites the install's record; no orphan keys, and
/// the ESPNFetchJob scan iterates over installs instead of having to merge
/// two per-token keyspaces (favorites vs eventIDs) into one logical entry.
struct PushToStartInstall: Codable {
    var installID: String
    var token: String
    var favorites: [String]
    var eventIDs: [String]
    var environment: APNSEnvironment
    /// See `PushToStartRegistration.college`. Optional so records stored before it
    /// existed still decode.
    var college: Bool? = nil
    /// See `PushToStartRegistration.collegeByID`.
    var collegeByID: Bool? = nil

    /// Whether college games may start a Live Activity on this install.
    var wantsCollege: Bool { college == true }

    /// Whether `game` may start a Live Activity on this install at all.
    func accepts(_ game: Game) -> Bool {
        !game.isCollegeFootball || wantsCollege
    }

    /// Whether `game` involves a team on `favorites` (this install's, as a set). A build
    /// that sends college football follows by ID gets a college football game matched by
    /// ID alone: the school's name could be a basketball follow.
    func followsTeam(in game: Game, favorites: Set<String>) -> Bool {
        if collegeByID == true, game.isCollegeFootball {
            return [game.idHomeTeam, game.idAwayTeam].contains { $0.map(favorites.contains) ?? false }
        }
        return favorites.contains(game.strHomeTeam) || favorites.contains(game.strAwayTeam)
    }

    /// How long a push-to-start registration survives without a refresh. Set long
    /// (30 days) so a Live Activity can auto-start at kickoff without the user
    /// opening the app for weeks. Safe because a token that has since rotated or
    /// died is removed on the next send via the `badDeviceToken` cleanup path —
    /// stale registrations self-purge rather than lingering as failed sends. The
    /// client's background refresh slides this forward, so an installed app's
    /// effective lifetime is indefinite; the TTL only reaps truly abandoned
    /// installs (app deleted, never reopened).
    static let registrationTTL: TimeInterval = 60 * 60 * 24 * 30
}

/// Wire format for `POST /liveActivity` registration. The token lived in the URL
/// path on a prior `GET /liveActivity/:token/:eventID` route; moving it into a
/// POST body keeps the device token out of access logs (it's a capability —
/// useless without the APNS auth key, but still user-identifying).
struct LiveActivityRegistration: Codable, Content {
    var token: String
    var eventID: String
    var homeTeam: String? = nil
    var awayTeam: String? = nil
    /// Whether score and clutch updates may alert (buzz / banner). A Pro perk, so free
    /// installs send false. Older apps send nothing, and keep the alerts they had.
    var alerts: Bool? = nil
}

/// Wire format for the DELETE counterparts of the two POST routes above. Token
/// in the body keeps it out of access logs, same as the POSTs.
struct DeregisterRequest: Codable, Content {
    var token: String
}

/// Stored in Redis for each APNS-{token} registration.
/// Includes team names so the APNSJob can match by team even when event IDs differ.
/// `environment` records which APNS gateway issued the token so jobs can route
/// the push correctly even on a server that handles both sandbox and production.
struct APNSRegistration: Codable {
    var eventID: String
    var homeTeam: String? = nil
    var awayTeam: String? = nil
    var environment: APNSEnvironment? = nil
    /// See `LiveActivityRegistration.alerts`; nil (an older app) alerts.
    var alerts: Bool? = nil

    var allowsAlerts: Bool { alerts != false }
}

// MARK: - APNSClientProtocol extension for push-to-start
extension APNSClientProtocol {
    @discardableResult
    @inlinable
    public func sendStartLiveActivityNotification<Attributes: Encodable & Sendable, ContentState: Encodable & Sendable>(
        _ notification: APNSStartLiveActivityNotification<Attributes, ContentState>,
        deviceToken: String,
        collapseID: String? = nil
    ) async throws -> APNSResponse {
        let request = APNSRequest(
            message: notification,
            deviceToken: deviceToken,
            pushType: .liveactivity,
            expiration: notification.expiration,
            priority: notification.priority,
            apnsID: notification.apnsID,
            topic: notification.topic,
            collapseID: collapseID
        )
        return try await send(request)
    }
}

