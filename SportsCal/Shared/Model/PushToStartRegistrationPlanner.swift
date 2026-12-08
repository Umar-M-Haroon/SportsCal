//
//  PushToStartRegistrationPlanner.swift
//  SportsCal
//
//  Created by Umar Haroon on 2026-06-09.
//

import Foundation
import SportsCalModel

/// What a push-to-start registration will send to the server.
struct PushToStartPayload: Equatable {
    var favorites: [String]
    var eventIDs: [String]
}

/// Pure decision logic for push-to-start registration, shared by every
/// registration call site in GameViewModel so the guard ("is there anything
/// to register?") and the favorites-toggle suppression can't drift apart.
enum PushToStartRegistrationPlanner {
    /// Returns nil when there is nothing to register: no auto-followed events
    /// and either no favorites or the auto-follow-favorites toggle is off.
    /// Favorites are included only while the toggle is on. Arrays are sorted
    /// so repeated registrations with the same state send identical payloads.
    static func payload(
        autoFollowFavorites: Bool,
        favoriteTeams: Set<String>,
        autoFollowEventIDs: Set<String>
    ) -> PushToStartPayload? {
        let hasFavorites = autoFollowFavorites && !favoriteTeams.isEmpty
        let hasAutoFollows = !autoFollowEventIDs.isEmpty
        guard hasFavorites || hasAutoFollows else { return nil }
        return PushToStartPayload(
            favorites: autoFollowFavorites ? favoriteTeams.sorted() : [],
            eventIDs: autoFollowEventIDs.sorted()
        )
    }
}

// MARK: - Prime-time football

/// The NFL's national night windows. A game belongs to one when it kicks off at
/// 7pm Eastern or later on that night (TNF and SNF are 8:15/8:20pm; Monday
/// doubleheaders start at 7:15pm). Thanksgiving's night game counts as Thursday.
enum PrimetimeSlot: String, CaseIterable, Hashable, Sendable {
    case thursday, sunday, monday

    var title: String {
        switch self {
        case .thursday: return "Thursday Night"
        case .sunday: return "Sunday Night"
        case .monday: return "Monday Night"
        }
    }

    /// `Calendar` weekday: 1 = Sunday … 7 = Saturday.
    private var weekday: Int {
        switch self {
        case .sunday: return 1
        case .monday: return 2
        case .thursday: return 5
        }
    }

    private static let eastern: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }()

    /// The night window an NFL game kicks off in, or nil (afternoon games, other
    /// leagues, unknown or not-yet-set kickoff times).
    static func slot(for game: Game) -> PrimetimeSlot? {
        guard game.idLeague == String(Leagues.nfl.rawValue),
              let date = game.standardDate,
              !game.isTimeTBD else { return nil }
        let parts = eastern.dateComponents([.weekday, .hour], from: date)
        guard let weekday = parts.weekday, let hour = parts.hour, hour >= 19 else { return nil }
        return allCases.first { $0.weekday == weekday }
    }
}

/// Keeps `autoFollowEventIDs` holding every upcoming NFL night game in the windows
/// the user picked, without touching games they followed by hand.
enum PrimetimeAutoFollow {
    /// Upcoming or in-progress games in `slots`. Finished games, and anything that
    /// kicked off more than 6 hours ago, are left out so the date-based auto-follow
    /// cleanup doesn't fight us.
    static func eventIDs(in games: [Game], slots: Set<PrimetimeSlot>, now: Date = Date()) -> Set<String> {
        guard !slots.isEmpty else { return [] }
        var ids: Set<String> = []
        for game in games {
            guard let id = game.idEvent, isUpcomingOrLive(game, now: now),
                  let slot = PrimetimeSlot.slot(for: game), slots.contains(slot) else { continue }
            ids.insert(id)
        }
        return ids
    }

    /// Not finished and not long past. `hasDoneStatus` also counts "NS"/"pre", so
    /// "finished" is a done status that isn't a not-started one.
    static func isUpcomingOrLive(_ game: Game, now: Date) -> Bool {
        if game.hasDoneStatus && !Game.isNotStarted(status: game.strStatus) { return false }
        guard let date = game.standardDate else { return false }
        return date > now.addingTimeInterval(-6 * 3600)
    }

    /// The new auto-follow set and the IDs this helper now owns.
    /// - Parameters:
    ///   - followed: Everything auto-followed now (hand-picked games included).
    ///   - added: What this helper added on earlier passes.
    ///   - wanted: The night games the current picks call for.
    ///   - known: Every event ID in the schedule. An owned game that's still in the
    ///     schedule but no longer wanted (its window was switched off) is unfollowed;
    ///     one that dropped out of the schedule is left for the date cleanup.
    static func reconcile(followed: Set<String>, added: Set<String>, wanted: Set<String>,
                          known: Set<String>) -> (followed: Set<String>, added: Set<String>) {
        let newlyAdded = wanted.subtracting(followed)
        let dropped = added.subtracting(wanted).intersection(known)
        let nextFollowed = followed.union(newlyAdded).subtracting(dropped)
        let nextAdded = added.subtracting(dropped).union(newlyAdded).intersection(nextFollowed)
        return (nextFollowed, nextAdded)
    }
}
