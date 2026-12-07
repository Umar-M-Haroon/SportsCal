//
//  LiveActivityMatcher.swift
//  Scoreline
//
//  Pure matching logic extracted from GameViewModel.updateLiveActivities so
//  the eventID-first / team-name-fallback resolution can be exercised by unit
//  tests without depending on ActivityKit. The actual call into
//  `Activity.update(using:)` stays in GameViewModel.
//

import Foundation
#if canImport(ActivityKit) && os(iOS)
import SportsCalModel

enum LiveActivityMatcher {
    struct StateLookup: Equatable {
        var byEventID: [String: LiveSportActivityAttributes.ContentState]
        /// Keyed by `"<home>|<away>"`, both lowercased — fuzzy fallback for when
        /// TheSportsDB and ESPN disagree on event IDs but the teams still line up.
        var byTeams: [String: LiveSportActivityAttributes.ContentState]
        /// Golf boards, by eventID: each activity's state depends on the player it follows.
        var golfByEventID: [String: Game] = [:]
    }

    /// Build the lookup from live event games. A game without `idEvent` still
    /// gets a team-key entry so the fallback path can match it.
    static func buildLookup(from liveEvents: [Game], f1Standings: F1Standings? = nil) -> StateLookup {
        var byEventID: [String: LiveSportActivityAttributes.ContentState] = [:]
        var byTeams: [String: LiveSportActivityAttributes.ContentState] = [:]
        var golfByEventID: [String: Game] = [:]
        for game in liveEvents {
            if game.golfTour != nil, let eventID = game.idEvent {
                golfByEventID[eventID] = game
            }
            let state = LiveSportActivityAttributes.ContentState.make(for: game, standings: f1Standings)
            if let eventID = game.idEvent {
                byEventID[eventID] = state
            }
            // A race's "away team" is the current leader, so a name key would match
            // the wrong activity once the lead changes: races match by eventID only.
            guard !game.usesLeaderboardActivity else { continue }
            let teamKey = teamKey(home: game.strHomeTeam, away: game.strAwayTeam)
            byTeams[teamKey] = state
        }
        return StateLookup(byEventID: byEventID, byTeams: byTeams, golfByEventID: golfByEventID)
    }

    /// Resolve a state for an activity: try eventID first, then team-name fallback.
    static func matchedState(
        eventID: String,
        homeTeam: String,
        awayTeam: String,
        in lookup: StateLookup
    ) -> LiveSportActivityAttributes.ContentState? {
        if let golf = lookup.golfByEventID[eventID] {
            return LiveSportActivityAttributes.ContentState.make(for: golf, standings: nil, following: awayTeam)
        }
        if let state = lookup.byEventID[eventID] { return state }
        return lookup.byTeams[teamKey(home: homeTeam, away: awayTeam)]
    }

    /// Returns the new state to write — or nil if no match exists, or the matched
    /// state is identical to what's already on the activity (avoids redundant
    /// `Activity.update` calls that show up as a "received update" telemetry blip
    /// on the device).
    static func resolveUpdate(
        eventID: String,
        homeTeam: String,
        awayTeam: String,
        currentState: LiveSportActivityAttributes.ContentState,
        in lookup: StateLookup
    ) -> LiveSportActivityAttributes.ContentState? {
        guard var newState = matchedState(eventID: eventID, homeTeam: homeTeam, awayTeam: awayTeam, in: lookup) else {
            return nil
        }
        // Compare without the history first: it only ever moves with the score or win
        // probability, and an activity started before it existed shouldn't take an
        // update just to seed it.
        var currentWithoutHistory = currentState
        currentWithoutHistory.momentum = nil
        guard newState != currentWithoutHistory else { return nil }
        newState.momentum = carriedMomentum(from: currentState, to: newState)
        return newState
    }

    /// The running activity's Momentum history advanced to `state`, as the server does
    /// it, so a foreground update doesn't wipe the sparkline the last push drew. Team
    /// sports only; unchanged scores leave it as it was, so it never forces an update.
    static func carriedMomentum(from current: LiveSportActivityAttributes.ContentState,
                                to state: LiveSportActivityAttributes.ContentState) -> LiveActivityMomentum? {
        guard state.race == nil, state.tennis == nil else { return nil }
        return .advancing(current.momentum, homeScore: state.homeScore, awayScore: state.awayScore,
                          homeWinPct: state.situation?.homeWinPct)
    }

    static func teamKey(home: String, away: String) -> String {
        "\(home.lowercased())|\(away.lowercased())"
    }
}
#endif
