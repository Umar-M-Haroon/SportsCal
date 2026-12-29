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

    /// What one registration says: the token plus everything the server stores with it.
    /// Two registrations with the same key are the same request. `server` is the base URL,
    /// so switching servers (debug builds) re-registers with the new one.
    static func key(token: String, payload: PushToStartPayload?, collegeFootball: Bool, server: String = "") -> String {
        let favorites = payload?.favorites.joined(separator: ",") ?? ""
        let events = payload?.eventIDs.joined(separator: ",") ?? ""
        return "\(server)|\(token)|\(favorites)|\(events)|cfb=\(collegeFootball ? 1 : 0)"
    }

    /// How long an identical registration is skipped. Long enough that a burst of
    /// fetches, token callbacks and favorite notifications sends one request; short
    /// enough that the server's copy is refreshed at least daily.
    static let repeatInterval: TimeInterval = 6 * 3600

    /// Whether to send a registration with `key`, given the last one that went out.
    /// A changed key always goes; an identical one only once `repeatInterval` has passed.
    static func shouldSend(key: String, last: (key: String, at: Date)?, now: Date) -> Bool {
        guard let last, last.key == key else { return true }
        return now.timeIntervalSince(last.at) >= repeatInterval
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
        case .thursday: return String(localized: "Thursday Night Football")
        case .sunday: return String(localized: "Sunday Night Football")
        case .monday: return String(localized: "Monday Night Football")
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

/// Picks the NFL night games in the windows the user chose. Shares its timing rule
/// and reconcile with the other helpers through ``AutoFollowHelpers``.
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

    static func isUpcomingOrLive(_ game: Game, now: Date) -> Bool {
        AutoFollowHelpers.isUpcomingOrLive(game, now: now)
    }

    static func reconcile(followed: Set<String>, added: Set<String>, wanted: Set<String>,
                          known: Set<String>) -> (followed: Set<String>, added: Set<String>) {
        AutoFollowHelpers.reconcile(followed: followed, added: added, wanted: wanted, known: known)
    }
}

// MARK: - Playoff football

/// Postseason football to follow game by game: every NFL playoff game (Wild Card
/// through the Super Bowl) or every College Football Playoff game (not the other bowls).
enum PlayoffFollow: String, CaseIterable, Hashable, Sendable {
    case nfl, cfp

    var title: String {
        switch self {
        case .nfl: return String(localized: "NFL Playoffs")
        case .cfp: return String(localized: "College Football Playoff")
        }
    }

    /// What the toggle covers, shown when no game is on the schedule yet.
    var span: String {
        switch self {
        case .nfl: return "Wild Card weekend through the Super Bowl"
        case .cfp: return "First Round through the National Championship"
        }
    }

    /// Which playoff a game belongs to, or nil.
    ///
    /// - NFL: the postseason phase (ESPN's `season.type` 3, or TheSportsDB's playoff
    ///   rounds and date fix-up in ``SeasonPhase/assignPhases(_:league:)``), minus the
    ///   Pro Bowl, which ESPN files under the postseason too.
    /// - CFP: ESPN's note headline on the game, carried as `playoff.seriesTitle`
    ///   ("College Football Playoff Quarterfinal at the Rose Bowl …"). It's the same
    ///   signal the server's `/bracket/102` builder keys on; the other bowls are
    ///   postseason games too but their headline is just the bowl's name.
    static func kind(for game: Game) -> PlayoffFollow? {
        switch game.idLeague {
        case String(Leagues.nfl.rawValue):
            guard game.resolvedSeasonPhase == .postseason, !isProBowl(game) else { return nil }
            return .nfl
        case String(Leagues.ncaaf.rawValue):
            return game.isCollegeFootballPlayoff ? .cfp : nil
        default:
            return nil
        }
    }

    /// The Pro Bowl (AFC vs NFC, or its headline says so).
    static func isProBowl(_ game: Game) -> Bool {
        if game.playoff?.seriesTitle?.lowercased().contains("pro bowl") == true { return true }
        let sides: Set<String> = ["AFC", "NFC"]
        let home = game.strHomeTeam.trimmingCharacters(in: .whitespaces).uppercased()
        let away = game.strAwayTeam.trimmingCharacters(in: .whitespaces).uppercased()
        return sides.contains(home) && sides.contains(away)
    }
}

/// Picks the playoff games for the playoffs the user chose.
enum PlayoffAutoFollow {
    /// Upcoming or in-progress games in the picked playoffs. Unlike prime-time, a game
    /// whose kickoff time isn't set yet still counts: its event ID is what follows it.
    static func eventIDs(in games: [Game], playoffs: Set<PlayoffFollow>, now: Date = Date()) -> Set<String> {
        guard !playoffs.isEmpty else { return [] }
        var ids: Set<String> = []
        for game in games {
            guard let id = game.idEvent, AutoFollowHelpers.isUpcomingOrLive(game, now: now),
                  let kind = PlayoffFollow.kind(for: game), playoffs.contains(kind) else { continue }
            ids.insert(id)
        }
        return ids
    }
}

// MARK: - Shared auto-follow helper logic

/// The helpers that put games in `autoFollowEventIDs` on the user's behalf (prime-time
/// nights, NFL playoffs, the CFP). They share one reconcile pass and one "added by a
/// helper" set, so a game two helpers want stays followed until neither does, and a
/// game the user followed by hand is never touched.
enum AutoFollowHelpers {
    /// Every game any active helper wants right now.
    static func wantedEventIDs(in games: [Game], slots: Set<PrimetimeSlot>, playoffs: Set<PlayoffFollow>,
                               now: Date = Date()) -> Set<String> {
        PrimetimeAutoFollow.eventIDs(in: games, slots: slots, now: now)
            .union(PlayoffAutoFollow.eventIDs(in: games, playoffs: playoffs, now: now))
    }

    /// Not finished and not long past. `hasDoneStatus` also counts "NS"/"pre", so
    /// "finished" is a done status that isn't a not-started one.
    static func isUpcomingOrLive(_ game: Game, now: Date) -> Bool {
        if game.hasDoneStatus && !Game.isNotStarted(status: game.strStatus) { return false }
        guard let date = game.standardDate else { return false }
        return date > now.addingTimeInterval(-6 * 3600)
    }

    /// The new auto-follow set and the IDs the helpers now own.
    /// - Parameters:
    ///   - followed: Everything auto-followed now (hand-picked games included).
    ///   - added: What the helpers added on earlier passes.
    ///   - wanted: The union of what every active helper calls for now.
    ///   - known: Every event ID in the schedule. An owned game that's still in the
    ///     schedule but no longer wanted by any helper (its toggle was switched off) is
    ///     unfollowed; one that dropped out of the schedule is left for the date cleanup.
    static func reconcile(followed: Set<String>, added: Set<String>, wanted: Set<String>,
                          known: Set<String>) -> (followed: Set<String>, added: Set<String>) {
        let newlyAdded = wanted.subtracting(followed)
        let dropped = added.subtracting(wanted).intersection(known)
        let nextFollowed = followed.union(newlyAdded).subtracting(dropped)
        let nextAdded = added.subtracting(dropped).union(newlyAdded).intersection(nextFollowed)
        return (nextFollowed, nextAdded)
    }
}
