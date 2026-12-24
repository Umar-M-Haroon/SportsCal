//
//  ProFeature.swift
//  SportsCal
//
//  Central definition of the free/Pro line. Previously the boundary was a
//  scattering of `subscriptionManager.isPro` checks across call sites; this
//  file makes the policy one place so it can be tuned (and tested) without
//  hunting through views.
//
//  Design notes:
//  - Most Pro features are a flat gate (`canUse`).
//  - Notifications are a *ladder*, not a wall: free users get game-start
//    reminders for their favorite teams (up to a small cap) so the core
//    habit forms before they hit a paywall. Advance (pre-game) reminders and
//    live score/goal alerts are the Pro upsell. See `NotificationGate`.
//

import Foundation

/// A capability that may be gated behind SportsCal Pro. Raw value doubles as a
/// stable analytics key for `gate_hit` telemetry.
public enum ProFeature: String, CaseIterable, Sendable {
    /// Ad-free experience.
    case adFree
    /// The "Pro options" settings section (hide events, countdowns, etc.).
    case proSettings
    /// Live score-change alerts + goal haptics (lock-screen alerting push).
    case goalAlerts
    /// Advance reminders (30 min / 1 hr / 2 hr before kickoff).
    case preGameReminders
    /// Game-start reminders beyond the free favorite-team allowance.
    case unlimitedReminders
    /// Export / sync games to Apple Calendar (the in-app calendar stays free).
    case calendarExport
    /// Custom live alerts: per-player plays and milestones ("Notify me when
    /// Jokić reaches a triple-double") plus game situations. Not wired yet;
    /// the free taste (if any) is still an open product call.
    case customAlerts
    /// Accent color themes and alternate app icons. Not wired yet.
    case themes
    /// Fantasy: a custom scoring editor and Sleeper / ESPN league import (my team,
    /// league scoring). Studs & Stinkers, the presets and game-detail fantasy stay free.
    case fantasyLeagues

    /// Human-facing feature name for paywall copy.
    public var displayName: String {
        switch self {
        case .adFree:             return String(localized: "Ad-Free")
        case .proSettings:        return String(localized: "Pro Settings")
        case .goalAlerts:         return String(localized: "Goal & Score Alerts")
        case .preGameReminders:   return String(localized: "Advance Reminders")
        case .unlimitedReminders: return String(localized: "Unlimited Reminders")
        case .calendarExport:     return String(localized: "Calendar Export")
        case .customAlerts:       return String(localized: "Player & Game Alerts")
        case .themes:             return String(localized: "Themes")
        case .fantasyLeagues:     return String(localized: "Fantasy Leagues & Custom Scoring")
        }
    }

    /// One-line benefit blurb for `PaywallGate` / contextual upsells.
    public var blurb: String {
        switch self {
        case .adFree:
            return String(localized: "Remove ads across the app.")
        case .proSettings:
            return String(localized: "Fine-tune how games are shown and filtered.")
        case .goalAlerts:
            return String(localized: "Feel every goal — live score alerts on your lock screen.")
        case .preGameReminders:
            return String(localized: "Get reminded 30 minutes, an hour, or two hours before kickoff.")
        case .unlimitedReminders:
            return String(localized: "Set game-start reminders for every team you follow.")
        case .calendarExport:
            return String(localized: "Add games straight to your Apple Calendar.")
        case .customAlerts:
            return String(localized: "Know the moment your player scores, or reaches a milestone.")
        case .themes:
            return String(localized: "Make Scoreline yours with accent colors and app icons.")
        case .fantasyLeagues:
            return String(localized: "Import your Sleeper or ESPN league and score every player your league's way.")
        }
    }
}

public extension SubscriptionManager {
    /// Single source of truth for the flat Pro gates. Notification scheduling has
    /// a free allowance and uses `NotificationGate` instead of this.
    func canUse(_ feature: ProFeature) -> Bool {
        // Every listed feature is Pro-only today; the value of routing through
        // one method is that loosening/tightening (or A/B-ing) the line is a
        // one-line change here, not a sweep across views.
        return isPro
    }
}

/// The result of evaluating a gate: either allowed, or blocked with the specific
/// feature to upsell (so the paywall can show contextual copy + telemetry can
/// attribute the `gate_hit`).
public enum GateDecision: Equatable, Sendable {
    case allowed
    case requiresPro(ProFeature)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    public var blockedFeature: ProFeature? {
        if case .requiresPro(let f) = self { return f }
        return nil
    }
}

/// The kind of reminder being scheduled, for gating purposes.
public enum ReminderKind: Sendable {
    /// "When the game starts."
    case gameStart
    /// An advance reminder (30 min / 1 hr / 2 hr before).
    case preGame
}

/// Pure, synchronous policy for notification scheduling — the heart of the
/// free→Pro *ladder*. Kept free of UIKit / view state so it is trivially
/// testable in `ProFeatureGatingTests`.
public enum NotificationGate {
    /// How many distinct favorite teams a free user may set game-start reminders
    /// for. Tunable in one place — raise (or set very high) during big tentpole
    /// moments like the World Cup, lower for steady-state monetization.
    public static var freeFavoriteTeamLimit = 3

    /// Decide whether a reminder may be scheduled.
    ///
    /// - Parameters:
    ///   - isPro: current entitlement.
    ///   - kind: game-start vs advance reminder.
    ///   - gameInvolvesFavorite: whether the game features a favorited team.
    ///   - distinctFreeReminderTeams: how many distinct favorite teams the free
    ///     user has already used their game-start allowance on.
    ///   - teamAlreadyCounted: true when this game's favorite team is already in
    ///     the free allowance set (so scheduling another of its games is free).
    public static func decision(
        isPro: Bool,
        kind: ReminderKind,
        gameInvolvesFavorite: Bool,
        distinctFreeReminderTeams: Int,
        teamAlreadyCounted: Bool
    ) -> GateDecision {
        if isPro { return .allowed }

        switch kind {
        case .preGame:
            // Advance reminders are a Pro power-feature.
            return .requiresPro(.preGameReminders)

        case .gameStart:
            // Game-start reminders are the retention hook — free, but only for
            // teams you actually follow, and only up to the allowance.
            guard gameInvolvesFavorite else {
                return .requiresPro(.unlimitedReminders)
            }
            if teamAlreadyCounted { return .allowed }
            if distinctFreeReminderTeams < freeFavoriteTeamLimit { return .allowed }
            return .requiresPro(.unlimitedReminders)
        }
    }

    /// How many teams a free user may turn on "alert me for every game" for.
    public static var freeTeamAlertLimit = 1

    /// Decide whether a team-wide game-start alert may be turned on.
    ///
    /// - Parameters:
    ///   - enabledTeamCount: teams that already have team alerts on.
    ///   - teamAlreadyEnabled: this team is already on (re-enabling is free).
    public static func teamAlertDecision(
        isPro: Bool,
        enabledTeamCount: Int,
        teamAlreadyEnabled: Bool
    ) -> GateDecision {
        if isPro || teamAlreadyEnabled { return .allowed }
        if enabledTeamCount < freeTeamAlertLimit { return .allowed }
        return .requiresPro(.unlimitedReminders)
    }

    /// The team alerts that actually fire. A lapsed subscription keeps the free
    /// allowance, chosen stably. Shared by the local game-start alerts and the
    /// server's soccer match alerts so both cover the same teams.
    public static func activeTeamAlertIDs(_ teamIDs: Set<String>, isPro: Bool) -> Set<String> {
        isPro ? teamIDs : Set(teamIDs.sorted().prefix(freeTeamAlertLimit))
    }

    /// How many followed golfers a free user gets server-pushed alerts for.
    public static var freeGolfPlayerAlertLimit = 1

    /// The followed golfers whose alerts actually fire, chosen stably like team alerts.
    public static func activeGolfAlertPlayers(_ players: Set<String>, isPro: Bool) -> Set<String> {
        isPro ? players : Set(players.sorted().prefix(freeGolfPlayerAlertLimit))
    }
}
