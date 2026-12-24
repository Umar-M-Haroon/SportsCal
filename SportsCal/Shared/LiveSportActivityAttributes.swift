//
//  LiveSportActivityAttributes.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 10/28/22.
//

import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import SportsCalModel

struct LiveSportActivityAttributes: ActivityAttributes {
    typealias Game = ContentState

    public struct ContentState: Codable, Hashable {
        var homeScore: Int
        var awayScore: Int
        var status: String?
        var progress: String?
        var lastPlay: String? // e.g., "Durant hits 3-pointer" or "Goal by Messi (45')"
        /// Outs and runners, down and distance, win probability. Optional: pushes from
        /// a server that predates it, and activities started before it, decode fine.
        var situation: LiveActivitySituation? = nil
        /// F1: session + top three; golf: round + top three (+ the followed player).
        /// Optional for the same reasons as `situation`.
        var race: LiveActivityRace? = nil
        /// Soccer: red cards and the latest goal. Optional for the same reasons.
        var soccer: LiveActivitySoccer? = nil
        /// Tennis: games per set, tiebreaks, serve; the scores carry sets won.
        var tennis: LiveActivityTennis? = nil
        /// Team sports: the game so far, for the Pro Momentum style's sparkline. The
        /// server advances it from each device's last push; a foreground update carries
        /// it over from the running activity (`LiveActivityMatcher.resolveUpdate`).
        /// Optional for the same reasons.
        var momentum: LiveActivityMomentum? = nil

        /// The state for `game` as the app sees it. Mirrors the server's APNS state so a
        /// foreground update and a push agree (and the state diff doesn't flap).
        /// `following` is the activity's `awayTeam`: a golf activity's followed player.
        static func make(for game: SportsCalModel.Game, standings: F1Standings?, following: String? = nil) -> ContentState {
            let sets = game.isTennisMatch ? game.tennisSetsWon : nil
            let race: LiveActivityRace?
            if game.isRace {
                race = LiveActivityRace(game: game, standings: standings)
            } else if game.golfTour != nil {
                race = LiveActivityRace(golf: game, following: following)
            } else {
                race = nil
            }
            return ContentState(
                homeScore: sets?.home ?? Int(game.intHomeScore ?? "") ?? 0,
                awayScore: sets?.away ?? Int(game.intAwayScore ?? "") ?? 0,
                status: game.strStatus,
                progress: game.strProgress,
                lastPlay: nil,
                situation: LiveActivitySituation(game.situation),
                race: race,
                soccer: LiveActivitySoccer(game: game),
                tennis: LiveActivityTennis(game: game)
            )
        }
    }

    /// `awayTeam` for race and golf activities. Attributes are fixed at start, and the
    /// strAwayTeam of either is whoever leads at that moment, so the series or tour name
    /// stands in. Matches the server's `ESPNFetchJob.raceActivitySubtitle(for:)`.
    static func raceSubtitle(for game: SportsCalModel.Game) -> String {
        if let tour = game.golfTour { return tour.leagueName }
        return game.racingSeries?.leagueName ?? String(localized: "Formula 1")
    }

    var homeTeam: String
    var awayTeam: String
    var eventID: String
    /// League-style short abbreviations (e.g. "PHI", "BOS", "NYY"). Optional for
    /// backward compat with activities started before the field existed. The
    /// Dynamic Island compact and minimal slots use these because raster team
    /// logos get tinted to silhouettes there. Nil → widget falls back to first
    /// 3 chars of the full name.
    var homeTeamShort: String? = nil
    var awayTeamShort: String? = nil
    /// Soccer reads home first (`Game.displaysHomeFirst`): the lock screen and the
    /// Dynamic Island put the home side on the left. Nil (away first) for US sports
    /// and for activities started before the field existed, so a running activity
    /// never swaps sides mid-game.
    var displaysHomeFirst: Bool? = nil
    /// Team colours as 6-digit hex ("1D428A"), for the Lock Screen wash, the win
    /// probability bar and the island keyline. Optional: activities started before
    /// the fields existed, and pushes from an older server, draw without them.
    var homeColorHex: String? = nil
    var awayColorHex: String? = nil
    /// Logo URLs, so the app — woken in the background when the server starts the
    /// activity, before any games have loaded — can fetch and cache the logos the
    /// widget reads. Optional for the same reasons as the colours.
    var homeBadgeURL: String? = nil
    var awayBadgeURL: String? = nil
    /// The game's `SportType` raw value ("hockey", "nfl"), so the widget applies the
    /// right sport's clutch rules instead of guessing from the score. Optional:
    /// activities started before the field existed, and pushes from an older server,
    /// fall back to the widget's inference.
    var sport: String? = nil

    /// `sport` as a `SportType`; nil when absent or unknown.
    var sportType: SportType? { sport.flatMap(SportType.init(rawValue:)) }
}

/// Pure decision helper for the dedup funnel — given the eventIDs of currently
/// active Live Activities, decides whether the caller should request a new one
/// or update an existing one. Extracted from `GameViewModel.requestActivity` so
/// the logic is unit-testable without ActivityKit.
///
/// The funnel matters: iOS ActivityKit happily spawns two activities for the
/// same attributes. The bug we're fixing is "same game shows twice" — every
/// caller must route through this planner before touching `Activity.request`.
enum LiveActivityRequestPlan: Equatable {
    case createNew
    case updateExisting
}

enum LiveActivityRequestPlanner {
    static func plan(existingEventIDs: [String], for eventID: String) -> LiveActivityRequestPlan {
        existingEventIDs.contains(eventID) ? .updateExisting : .createNew
    }
}
#endif
