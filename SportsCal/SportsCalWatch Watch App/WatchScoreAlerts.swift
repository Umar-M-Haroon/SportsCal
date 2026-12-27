//
//  WatchScoreAlerts.swift
//  SportsCalWatch Watch App
//
//  A local notification (with its haptic) when a background refresh sees a followed
//  team's score change while the watch app isn't on screen.
//
//  Only when the iPhone won't already alert for it, because iPhone notifications and
//  Live Activity alerts already reach the wrist:
//  - a Live Activity alert update on the phone also alerts the paired watch, and the
//    phone starts one for every followed team's game when "Auto-follow favorites" is
//    on (alerting on score changes for Pro, soccer/hockey/football only);
//  - the server's soccer alert pushes (goals) for teams with alerts on are mirrored.
//  The phone sends what it covers in the WatchConnectivity context
//  (`PhoneAlertCoverage`). With no word from the phone (an older phone build, or never
//  synced) the watch stays quiet: a duplicate buzz, possibly many minutes late, is worse
//  than none. Score alerts are a Pro perk on the phone (`ProFeature.goalAlerts`), so
//  they are here too.
//

import Foundation
import SportsCalModel
import UserNotifications

/// What the paired iPhone already alerts for, from the WatchConnectivity context.
struct PhoneAlertCoverage: Equatable {
    /// The phone sent coverage at all (a build that knows about watch alerts).
    var known: Bool
    /// The phone's user has score alerts (`ProFeature.goalAlerts`).
    var scoreAlertsEntitled: Bool
    /// The phone starts alerting Live Activities for every followed team's game.
    var liveActivitiesAlertFavorites: Bool
    /// Soccer teams (TheSportsDB IDs) whose goals the server pushes to the phone.
    var soccerGoalTeamIDs: Set<String>

    static let unknown = PhoneAlertCoverage(known: false, scoreAlertsEntitled: false,
                                            liveActivitiesAlertFavorites: false, soccerGoalTeamIDs: [])

    // Context / UserDefaults keys (the phone's `PhoneWatchSyncService` writes the same).
    static let entitledKey = "watchAlerts.scoreAlertsEntitled"
    static let liveActivitiesKey = "watchAlerts.liveActivitiesAlertFavorites"
    static let soccerTeamsKey = "watchAlerts.soccerGoalTeamIDs"

    static func load(from defaults: UserDefaults = .standard) -> PhoneAlertCoverage {
        guard defaults.object(forKey: entitledKey) != nil else { return .unknown }
        return PhoneAlertCoverage(
            known: true,
            scoreAlertsEntitled: defaults.bool(forKey: entitledKey),
            liveActivitiesAlertFavorites: defaults.bool(forKey: liveActivitiesKey),
            soccerGoalTeamIDs: Set(defaults.stringArray(forKey: soccerTeamsKey) ?? [])
        )
    }

    /// Whether the watch could ever post a score alert: worth asking for permission.
    var watchMayAlert: Bool {
        known && scoreAlertsEntitled && !liveActivitiesAlertFavorites
    }
}

enum WatchScoreAlertPolicy {
    /// Whether the watch should alert for `game`'s score change.
    static func shouldNotify(_ game: Game, isFavorite: Bool, coverage: PhoneAlertCoverage) -> Bool {
        guard isFavorite, coverage.known, coverage.scoreAlertsEntitled else { return false }
        // Same sports the phone's Live Activities alert for; a basket a minute isn't news.
        guard let sport = game.sportType, sport.alertsOnScoreChange else { return false }
        if coverage.liveActivitiesAlertFavorites { return false }
        if sport == .soccer {
            let ids = [game.idHomeTeam, game.idAwayTeam].compactMap { $0 }
            if ids.contains(where: coverage.soccerGoalTeamIDs.contains) { return false }
        }
        return true
    }

    /// Games in `new` whose score differs from the same game in `old` (by event ID),
    /// with a score on both sides. Games new to the list aren't changes.
    static func scoreChanges(old: [Game], new: [Game]) -> [Game] {
        var previous: [String: (String, String)] = [:]
        for game in old {
            guard let id = game.idEvent, let home = game.intHomeScore, let away = game.intAwayScore else { continue }
            previous[id] = (home, away)
        }
        return new.filter { game in
            guard let id = game.idEvent, let before = previous[id],
                  let home = game.intHomeScore, let away = game.intAwayScore else { return false }
            return before.0 != home || before.1 != away
        }
    }

    /// "Arsenal 2–1 Chelsea" style title and a status line.
    static func content(for game: Game) -> (title: String, body: String) {
        let home = game.homeAbbreviation ?? game.strHomeTeam
        let away = game.awayAbbreviation ?? game.strAwayTeam
        let title = "\(away) \(game.intAwayScore ?? "0")–\(game.intHomeScore ?? "0") \(home)"
        let status = game.strProgress ?? game.strStatus ?? ""
        let body = game.hasDoneStatus ? WatchSpokenStatus.finalStatus : status
        return (title, body)
    }
}

/// Posts the notifications. Main-actor (the watch target's default) and fire-and-forget.
enum WatchScoreAlertNotifier {
    /// Asks for notification permission once the phone says the watch may alert.
    static func requestAuthorizationIfUseful(coverage: PhoneAlertCoverage = .load()) {
        guard coverage.watchMayAlert else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Alerts for each changed followed game the phone doesn't cover. Returns how many.
    @discardableResult
    static func notify(changes: [Game], isFavorite: (Game) -> Bool,
                       coverage: PhoneAlertCoverage = .load()) -> Int {
        let alerting = changes.filter { WatchScoreAlertPolicy.shouldNotify($0, isFavorite: isFavorite($0), coverage: coverage) }
        for game in alerting {
            let (title, body) = WatchScoreAlertPolicy.content(for: game)
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = game.idEvent ?? title
            // One per score: a repeat refresh that sees the same score replaces, not adds.
            let id = "score-\(game.idEvent ?? title)-\(game.intAwayScore ?? "")-\(game.intHomeScore ?? "")"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            WatchTelemetry.scoreAlert(sport: game.sportType)
        }
        return alerting.count
    }
}
