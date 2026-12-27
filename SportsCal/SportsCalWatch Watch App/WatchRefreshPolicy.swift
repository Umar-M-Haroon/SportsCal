//
//  WatchRefreshPolicy.swift
//  SportsCalWatch Watch App
//
//  When to ask watchOS for the next background refresh. Pure, so the watch tests
//  can pin it. watchOS grants an app with a complication on the active face about
//  four refreshes an hour, so the tightest cadence (a followed team playing) is 15
//  minutes and everything else asks for less.
//

import Foundation
import SportsCalModel

enum WatchRefreshPolicy {
    /// The floor: four an hour, the watchOS budget for an app on the active face.
    static let minimumInterval: TimeInterval = 15 * 60
    /// A followed team is playing (or a non-followed game is live).
    static let favoriteLiveInterval: TimeInterval = 15 * 60
    static let otherLiveInterval: TimeInterval = 30 * 60
    /// Nothing live: refresh hourly, or sooner for a followed team's kickoff.
    static let idleInterval: TimeInterval = 60 * 60
    /// Nothing at all for hours: no need to wake more than this.
    static let quietInterval: TimeInterval = 3 * 60 * 60
    /// Refresh this long after a followed team's start, so the first poll sees it live.
    static let afterKickoff: TimeInterval = 2 * 60

    enum Reason: String, Equatable {
        case favoriteLive, favoriteStartingSoon, live, upcoming, quiet, retry
    }

    struct Decision: Equatable {
        let date: Date
        let reason: Reason
    }

    /// The next refresh after a fetch at `now`.
    /// - Parameters:
    ///   - games: what the watch shows (already filtered for display).
    ///   - isFavorite: whether a game involves a followed team.
    ///   - consecutiveFailures: fetches failed in a row (backs off, but never past an hour).
    static func next(
        now: Date,
        games: [Game],
        isFavorite: (Game) -> Bool,
        consecutiveFailures: Int = 0
    ) -> Decision {
        if consecutiveFailures > 0 {
            let backoff = minimumInterval * pow(2.0, Double(min(consecutiveFailures - 1, 2)))
            return Decision(date: now.addingTimeInterval(min(backoff, idleInterval)), reason: .retry)
        }

        let live = games.filter(WatchGameLogic.isLive)
        if live.contains(where: isFavorite) {
            return Decision(date: now.addingTimeInterval(favoriteLiveInterval), reason: .favoriteLive)
        }

        let upcoming = games.compactMap { game -> (Date, Game)? in
            guard let start = game.standardDate, start > now, game.isCompleted != true else { return nil }
            return (start, game)
        }
        let nextFavoriteStart = upcoming.filter { isFavorite($0.1) }.map(\.0).min()

        // A followed team starts before the next regular refresh: wake just after kickoff
        // (but not sooner than the floor), so the complication flips to live promptly.
        let regular = live.isEmpty ? idleInterval : otherLiveInterval
        if let kickoff = nextFavoriteStart, kickoff.timeIntervalSince(now) < regular {
            let target = max(kickoff.addingTimeInterval(afterKickoff), now.addingTimeInterval(minimumInterval))
            return Decision(date: target, reason: .favoriteStartingSoon)
        }

        if !live.isEmpty {
            return Decision(date: now.addingTimeInterval(otherLiveInterval), reason: .live)
        }

        // Nothing live. Sleep until shortly before the next game, between an hour and three.
        guard let nextStart = upcoming.map(\.0).min() else {
            return Decision(date: now.addingTimeInterval(quietInterval), reason: .quiet)
        }
        let untilNext = nextStart.timeIntervalSince(now) - minimumInterval
        let wait = min(max(untilNext, idleInterval), quietInterval)
        return Decision(date: now.addingTimeInterval(wait), reason: wait > idleInterval ? .quiet : .upcoming)
    }
}
