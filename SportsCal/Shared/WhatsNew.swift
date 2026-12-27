//
//  WhatsNew.swift
//  SportsCal
//
//  The "What's New" sheet shown once to upgrading users after an update. Each
//  release lists its features, and a feature can carry a one-tap CTA (turn on a
//  league, enable a sport, open Manage Sports) so users can act without digging
//  through Settings.
//
//  To ship notes for a new version: add a `WhatsNewRelease` at the top of
//  `WhatsNewRelease.all`. Fresh installs never see it (onboarding covers them),
//  and a user who skips versions sees only the newest release.
//

import SwiftUI
import SportsCalModel
#if os(iOS)
import WatchConnectivity
#endif

// MARK: - Content

struct WhatsNewRelease: Identifiable {
    /// Marketing version these notes ship with, e.g. "3.3". Shown to anyone whose
    /// app version is at or above it and who hasn't seen it yet.
    let version: String
    let features: [WhatsNewFeature]

    var id: String { version }
}

struct WhatsNewFeature: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var action: WhatsNewAction? = nil
}

/// A one-tap call to action attached to a feature.
enum WhatsNewAction: Hashable {
    /// Unhide a competition and make sure its sport is on.
    case showCompetition(Leagues, sport: SportType)
    /// Turn a whole sport on.
    case enableSport(SportType)
    /// Turn college football on, leaving the NFL switch as it is.
    case enableCollegeFootball
    /// Open Manage Sports (sport toggles, per-sport leagues, tennis/golf coverage),
    /// with a button title that fits the feature.
    case manageSports(title: String)
    /// Go to a screen (the sheet closes first).
    case open(WhatsNewDestination, title: String)

    /// Button title before the action is taken.
    var title: String {
        switch self {
        case .showCompetition(let league, _): return String(localized: "Turn On \(league.leagueName)")
        case .enableSport(let sport): return String(localized: "Turn On \(sport.displayName)")
        case .enableCollegeFootball: return String(localized: "Turn On College Football")
        case .manageSports(let title): return title
        case .open(_, let title): return title
        }
    }

    /// Button title once the action's effect is already in place.
    var doneTitle: String {
        switch self {
        case .showCompetition(let league, _): return String(localized: "\(league.leagueName) On")
        case .enableSport(let sport): return String(localized: "\(sport.displayName) On")
        case .enableCollegeFootball: return String(localized: "College Football On")
        case .manageSports, .open: return title
        }
    }

    /// Short label for telemetry.
    var telemetryName: String {
        switch self {
        case .showCompetition(let league, _): return "competition:\(league.leagueName)"
        case .enableSport(let sport): return "sport:\(sport.rawValue)"
        case .enableCollegeFootball: return "league:ncaaf"
        case .manageSports: return "manage_sports"
        case .open(let destination, _): return "open:\(destination.rawValue)"
        }
    }
}

/// Screens a What's New button can open.
enum WhatsNewDestination: String, Hashable {
    case fantasy, injuries
}

extension WhatsNewRelease {
    /// Newest first.
    /// A release with nothing for this device (3.8 on an English iPhone) is left out,
    /// so it can't show an empty sheet.
    static let all: [WhatsNewRelease] = [
        WhatsNewRelease(version: "3.9", features: release39),
        WhatsNewRelease(version: "3.8", features: release38),
        WhatsNewRelease(version: "3.6", features: release36),
        WhatsNewRelease(version: "3.5", features: release35),
        WhatsNewRelease(version: "3.3", features: [
            WhatsNewFeature(
                id: "college-football",
                title: String(localized: "College Football"),
                subtitle: String(localized: "Every FBS game with AP rankings, bowls and the Playoff. Pick the Top 25 and any conferences, each with its own section — teams you follow always show."),
                systemImage: "football.fill",
                tint: Color.app(.nfl),
                action: .enableCollegeFootball
            ),
            WhatsNewFeature(
                id: "soccer-match-centre",
                title: String(localized: "Soccer Match Centre"),
                subtitle: String(localized: "Lineups on the pitch, a shot map, momentum and live commentary for every league, plus goal alerts for a team you follow."),
                systemImage: "sportscourt.fill",
                tint: Color.app(.soccer)
            ),
            WhatsNewFeature(
                id: "racing-series",
                title: String(localized: "NASCAR, IndyCar, IMSA & WEC"),
                subtitle: String(localized: "Every race weekend with results for each session, live running orders, NASCAR's stages and the Chase, endurance classes and crews, and standings. Pick the series you follow."),
                systemImage: "flag.checkered.2.crossed",
                tint: Color.app(.racing),
                action: .manageSports(title: String(localized: "Choose Series"))
            ),
            WhatsNewFeature(
                id: "a-league",
                title: "A-League",
                subtitle: String(localized: "Fixtures, live scores, standings, and team widgets for Australia's top flight."),
                systemImage: "soccerball",
                tint: Color.app(.soccer),
                action: .showCompetition(.A_League, sport: .soccer)
            ),
            WhatsNewFeature(
                id: "tour-tiers",
                title: String(localized: "Tennis & Golf Coverage"),
                subtitle: String(localized: "Just the Grand Slams and majors, the big events, or every tournament. Players you follow always show."),
                systemImage: "trophy.fill",
                tint: .orange,
                action: .manageSports(title: String(localized: "Choose Coverage"))
            ),
            WhatsNewFeature(
                id: "more-golf-tours",
                title: String(localized: "More Golf Tours"),
                subtitle: String(localized: "DP World, LPGA, LIV, Champions, and Korn Ferry tours join the PGA TOUR."),
                systemImage: "figure.golf",
                tint: Color.app(.golf),
                action: .enableSport(.golf)
            ),
            WhatsNewFeature(
                id: "golf-tennis-live",
                title: String(localized: "Golf & Tennis, Live"),
                subtitle: String(localized: "Follow a tournament or match from your Lock Screen, open the full singles draw with real head-to-heads, and get alerts for golfers you follow."),
                systemImage: "bell.badge.fill",
                tint: Color.app(.tennis)
            ),
        ]),
    ].filter { !$0.features.isEmpty }
}

extension WhatsNewRelease {
    /// 3.9: the Apple Watch app, rebuilt (shown on iPhones with a paired watch); the
    /// Mac board refreshes on return and scrolls smoothly; injuries get a Today view.
    static var release39: [WhatsNewFeature] {
        var features: [WhatsNewFeature] = []
        #if os(iOS)
        if Self.hasPairedWatch {
            features.append(WhatsNewFeature(
                id: "watch-complications-39",
                title: String(localized: "Your Team on Your Watch Face"),
                subtitle: String(localized: "Add the Scoreline complication and pick a team: its next game, or the live score with Scoreline Pro. Your teams' games also appear in the Smart Stack before kickoff."),
                systemImage: "applewatch.watchface",
                tint: .green
            ))
            features.append(WhatsNewFeature(
                id: "watch-live-39",
                title: String(localized: "Live Games on Your Wrist"),
                subtitle: String(localized: "Turn the Digital Crown for the score, plays and box score, and double tap to open the top live game. Works even when your iPhone isn't nearby."),
                systemImage: "applewatch",
                tint: .red
            ))
        }
        #endif
        #if os(macOS)
        features.append(WhatsNewFeature(
            id: "mac-fresh-39",
            title: String(localized: "Always Up to Date"),
            subtitle: String(localized: "Scores refresh as soon as you come back to Scoreline or wake your Mac, and the board scrolls more smoothly. Click anywhere on a game to open it."),
            systemImage: "arrow.clockwise",
            tint: .blue
        ))
        #endif
        features.append(WhatsNewFeature(
            id: "injuries-today-39",
            title: String(localized: "Today's Injuries"),
            subtitle: String(localized: "A new Today view in Injuries shows who's out for every team playing today, in kickoff order."),
            systemImage: "cross.case.fill",
            tint: .orange,
            action: .open(.injuries, title: String(localized: "See Injuries"))
        ))
        return features
    }

    #if os(iOS)
    /// A watch is paired. Before the session has activated, assume one is, rather than
    /// hide the release's headline from someone who has a watch.
    private static var hasPairedWatch: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState != .activated || session.isPaired
    }
    #endif
}

extension WhatsNewRelease {
    /// 3.8: the Mac gets the menu bar, desktop widgets and alerts; the app speaks five more languages.
    static var release38: [WhatsNewFeature] {
        var features: [WhatsNewFeature] = []
        #if os(macOS)
        features.append(WhatsNewFeature(
            id: "mac-menu-bar-38",
            title: String(localized: "Scores in Your Menu Bar"),
            subtitle: String(localized: "Click the Scoreline icon at the top of the screen for your teams' games. With Scoreline Pro it shows live scores. Turn it on or off in Settings › General."),
            systemImage: "menubar.rectangle",
            tint: .orange
        ))
        features.append(WhatsNewFeature(
            id: "mac-widgets-38",
            title: String(localized: "Widgets on Your Desktop"),
            subtitle: String(localized: "Team Fixture and Playoff Picture join Upcoming Games and Standings. Right-click the desktop and choose Edit Widgets."),
            systemImage: "rectangle.3.group.fill",
            tint: .blue
        ))
        features.append(WhatsNewFeature(
            id: "mac-alerts-38",
            title: String(localized: "Alerts on Your Mac"),
            subtitle: String(localized: "Close games, big moments for your teams, and soccer and golf alerts now come to your Mac too. Set them up in Settings › Notifications."),
            systemImage: "bell.badge.fill",
            tint: .purple
        ))
        #endif
        if Self.speaksNewLanguage {
            features.append(WhatsNewFeature(
                id: "languages-38",
                title: String(localized: "Now in Your Language"),
                subtitle: String(localized: "Scoreline now speaks Spanish, French, German, Italian and Portuguese, with dates and times in your region's format."),
                systemImage: "globe",
                tint: .teal
            ))
        }
        return features
    }

    /// The device's preferred language is one 3.8 added.
    private static var speaksNewLanguage: Bool {
        let code = Bundle.main.preferredLocalizations.first?.prefix(2) ?? "en"
        return ["es", "fr", "de", "it", "pt"].contains(String(code))
    }
}

extension WhatsNewRelease {
    /// 3.5. 3.4 shipped without notes, so its themes and custom alerts get a line too.
    static var release36: [WhatsNewFeature] {
        var features = [
            WhatsNewFeature(
                id: "playoff-brackets",
                title: String(localized: "Playoff Brackets"),
                subtitle: String(localized: "The NFL playoffs and the College Football Playoff, seeded and filled in live. Find them in each league's hub, or under Playoff Picture in Browse."),
                systemImage: "trophy.fill",
                tint: Color.app(.nfl)
            ),
            WhatsNewFeature(
                id: "fantasy-playoffs",
                title: String(localized: "Fantasy Playoffs"),
                subtitle: String(localized: "This week's matchup sits at the top of Fantasy: live totals, projections, who's still to play, and whether you're through."),
                systemImage: "football.fill",
                tint: .brown,
                action: .open(.fantasy, title: String(localized: "Open Fantasy"))
            ),
            WhatsNewFeature(
                id: "follow-game",
                title: String(localized: "Follow Any Game"),
                subtitle: String(localized: "With Scoreline Pro, tap the bell on any game for alerts when it starts, gets close, goes to overtime and ends."),
                systemImage: "bell.badge.fill",
                tint: .purple
            ),
        ]
        #if os(iOS)
        features.append(WhatsNewFeature(
            id: "big-games-auto",
            title: String(localized: "Big Games, Automatically"),
            subtitle: String(localized: "In Settings › Notifications › Big Games, turn on the NFL playoffs, the College Football Playoff, or Thursday, Sunday and Monday night football, and each game starts its own Live Activity. No team to follow needed."),
            systemImage: "moon.stars.fill",
            tint: .indigo
        ))
        features.append(WhatsNewFeature(
            id: "live-activity-styles-36",
            title: String(localized: "Momentum & Team Colours"),
            subtitle: String(localized: "Two new Scoreline Pro Live Activity styles: a live momentum line of the game so far, and a card in both teams' colours. Tap any Live Activity or alert to jump straight to the game."),
            systemImage: "chart.line.uptrend.xyaxis",
            tint: .orange
        ))
        #endif
        features.append(WhatsNewFeature(
            id: "settings-36",
            title: String(localized: "A Simpler Settings"),
            subtitle: String(localized: "Settings is now a short list of pages — Sports & Leagues, Notifications, Appearance and more — so everything is easier to find."),
            systemImage: "gearshape.fill",
            tint: .gray
        ))
        return features
    }

    static var release35: [WhatsNewFeature] {
        var features = [
            WhatsNewFeature(
                id: "fantasy",
                title: String(localized: "Fantasy Football"),
                subtitle: String(localized: "See who's going off and who's letting you down, live, in your league's scoring. With Scoreline Pro, import your Sleeper or ESPN league to follow your own roster."),
                systemImage: "football.fill",
                tint: .brown,
                action: .open(.fantasy, title: String(localized: "Open Fantasy"))
            ),
            WhatsNewFeature(
                id: "injuries",
                title: String(localized: "Injury Report"),
                subtitle: String(localized: "Who's out across the NBA, NFL, NHL and MLB, what the injury is, and when they're expected back. Also on every team page."),
                systemImage: "cross.case.fill",
                tint: .red,
                action: .open(.injuries, title: String(localized: "See Injuries"))
            ),
        ]
        #if os(iOS)
        features.append(WhatsNewFeature(
            id: "injury-search",
            title: String(localized: "Ask About a Player"),
            subtitle: String(localized: "Search a player's name in Spotlight, or ask Siri \u{201C}When is [player] back in Scoreline?\u{201D}, to see their status and expected return."),
            systemImage: "magnifyingglass",
            tint: .blue
        ))
        features.append(WhatsNewFeature(
            id: "live-activity-styles",
            title: String(localized: "Live Activity Styles"),
            subtitle: String(localized: "Scoreline Pro adds Scorebug and Minimal styles for the Lock Screen, plus a StandBy layout and a clutch-time glow for close games."),
            systemImage: "platter.filled.bottom.iphone",
            tint: .orange
        ))
        #endif
        features.append(WhatsNewFeature(
            id: "themes-alerts",
            title: String(localized: "Themes & Custom Alerts"),
            subtitle: String(localized: "With Scoreline Pro, pick an app theme and get alerts for exactly what you care about: a close finish, a player's milestone, or a fantasy points total."),
            systemImage: "bell.and.waves.left.and.right.fill",
            tint: .purple
        ))
        return features
    }
}

// MARK: - Presentation policy

/// Pure decision logic, split out for unit tests.
enum WhatsNewPolicy {
    /// The release to show at launch, or nil.
    ///
    /// - `lastSeen == nil` means the user updated from a build that predates this
    ///   sheet, so they still get the current notes.
    /// - Fresh installs get onboarding instead and are marked as seen by the caller.
    static func releaseToShow(
        appVersion: String,
        lastSeen: String?,
        isFreshInstall: Bool,
        releases: [WhatsNewRelease] = WhatsNewRelease.all
    ) -> WhatsNewRelease? {
        guard !isFreshInstall, let release = latestRelease(for: appVersion, in: releases) else { return nil }
        if let lastSeen, compare(release.version, lastSeen) != .orderedDescending { return nil }
        return release
    }

    /// Newest release at or below `appVersion`, so a 3.3.1 hotfix still carries the
    /// 3.3 notes for anyone who skipped 3.3.
    static func latestRelease(for appVersion: String, in releases: [WhatsNewRelease] = WhatsNewRelease.all) -> WhatsNewRelease? {
        releases
            .filter { compare($0.version, appVersion) != .orderedDescending }
            .max { compare($0.version, $1.version) == .orderedAscending }
    }

    /// Numeric dotted-version compare where missing components count as 0 ("3.3" == "3.3.0").
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let l = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let r = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(l.count, r.count) {
            let a = i < l.count ? l[i] : 0
            let b = i < r.count ? r[i] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

// MARK: - Persistence

enum WhatsNewStore {
    private static let lastSeenKey = "whatsNewLastSeenVersion"
    /// Launch argument `-WhatsNewForce YES` shows the newest notes every launch, even
    /// before the version is bumped.
    private static let forceKey = "WhatsNewForce"

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Decides whether to show the sheet this launch. Fresh installs are marked seen
    /// here so they don't get it on their second launch.
    static func releaseForLaunch(isFreshInstall: Bool, defaults: UserDefaults = .standard) -> WhatsNewRelease? {
        if defaults.bool(forKey: forceKey) {
            return WhatsNewRelease.all.first
        }
        if isFreshInstall {
            markSeen(defaults: defaults)
            return nil
        }
        return WhatsNewPolicy.releaseToShow(
            appVersion: appVersion,
            lastSeen: defaults.string(forKey: lastSeenKey),
            isFreshInstall: false
        )
    }

    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(appVersion, forKey: lastSeenKey)
    }

    /// Developer tooling: forget the seen marker so the sheet comes back on the
    /// next launch, exactly as an upgrading user would see it.
    static func clearSeen(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: lastSeenKey)
    }

    /// Developer tooling: the newest notes regardless of version or seen state.
    static var newestRelease: WhatsNewRelease? { WhatsNewRelease.all.first }
}

// MARK: - Actions

extension WhatsNewAction {
    /// True when the action's effect is already in place, so the button shows its
    /// done state instead. Navigation actions are never "done".
    func isSatisfied(in storage: UserDefaultStorage) -> Bool {
        _ = storage.preferenceVersion
        switch self {
        case .showCompetition(let league, let sport):
            return storage.userShouldShow(sport) && !storage.hiddenCompetitions.contains(league.leagueName)
        case .enableSport(let sport):
            return storage.userShouldShow(sport)
        case .enableCollegeFootball:
            return storage.shouldShowCFB && !storage.hiddenCompetitions.contains(Leagues.ncaaf.leagueName)
        case .manageSports, .open:
            return false
        }
    }

    /// Writes the preference change. Returns false for navigation actions, which
    /// change nothing and are handled by the sheet.
    @discardableResult
    func applyPreferences(storage: UserDefaultStorage) -> Bool {
        switch self {
        case .showCompetition(let league, let sport):
            storage.hiddenCompetitions.removeAll { $0 == league.leagueName }
            storage.syncHiddenCompetitions()
            if !storage.userShouldShow(sport) {
                storage.toggleSport(sport, enabled: true)
            }
            return true
        case .enableSport(let sport):
            storage.toggleSport(sport, enabled: true)
            return true
        case .enableCollegeFootball:
            storage.hiddenCompetitions.removeAll { $0 == Leagues.ncaaf.leagueName }
            storage.syncHiddenCompetitions()
            storage.shouldShowCFB = true
            storage.recomputeEnabledSports()
            return true
        case .manageSports, .open:
            return false
        }
    }

    /// Applies a preference action and refetches so the newly visible games appear.
    @MainActor
    func apply(storage: UserDefaultStorage, viewModel: GameViewModel) {
        guard applyPreferences(storage: storage) else { return }
        viewModel.filterSports(force: true)
        viewModel.getInfo()
    }
}
