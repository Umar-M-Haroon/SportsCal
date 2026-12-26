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
        // The app's copy of a game can be older than the activity's: the server pushes
        // straight to the Lock Screen while the app is in the background, so the first
        // foreground pass may hold a snapshot from minutes ago. Writing it would rewind
        // the activity (4th quarter → 3rd) until the next push puts it back.
        guard !isRegression(from: currentState, to: newState) else { return nil }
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

    // MARK: - Never go backwards

    /// Whether writing `candidate` over `current` would move a team-sport activity
    /// backwards in game time. Mirrors the server's `LiveMerge.shouldAccept`, read from
    /// the state's status and progress text since that's all a ContentState carries:
    ///
    /// - A later status wins and an earlier one loses (pre < in < post).
    /// - When both progress texts parse to the same kind of clock, game time decides.
    ///   Later wins even with a lower score — that's a scoring correction.
    /// - At the same moment (or when progress can't be compared), a candidate whose
    ///   scores are both no higher and at least one lower is a stale snapshot.
    ///
    /// Races, golf and tennis are left alone: their states have different shapes.
    static func isRegression(from current: LiveSportActivityAttributes.ContentState,
                             to candidate: LiveSportActivityAttributes.ContentState) -> Bool {
        guard current.race == nil, candidate.race == nil,
              current.tennis == nil, candidate.tennis == nil else { return false }
        let (rc, rn) = (statusRank(current.status), statusRank(candidate.status))
        if let rc, let rn, rc != rn { return rn < rc }
        // Two finals: a changed score is a stat correction, let it through.
        if rc == 2 && rn == 2 { return false }
        if rc == 1 || rn == 1 || rc == nil || rn == nil,
           let pc = GameClock(current.progress), let pn = GameClock(candidate.progress) {
            let order = GameClock.order(pn, pc)
            if order != 0 { return order < 0 }
        }
        let homeDown = candidate.homeScore < current.homeScore
        let awayDown = candidate.awayScore < current.awayScore
        return (homeDown || awayDown)
            && candidate.homeScore <= current.homeScore
            && candidate.awayScore <= current.awayScore
    }

    /// The game is over (ESPN status `post`).
    static func isFinished(_ state: LiveSportActivityAttributes.ContentState) -> Bool {
        statusRank(state.status) == 2
    }

    private static func statusRank(_ status: String?) -> Int? {
        switch status {
        case "pre": return 0
        case "in": return 1
        case "post": return 2
        default: return nil
        }
    }

    /// How far along a game is, parsed from its progress text (ESPN's short detail, or
    /// the formats the server's faster sources write to match it): "5:32 - 4th",
    /// "End of 3rd", "Q4", "1Q", "1:02 - OT", "Top 7th", "67'", "45'+2'", "HT".
    /// Only two clocks of the same kind compare.
    struct GameClock: Equatable {
        enum Kind { case periods, innings, minutes }
        var kind: Kind
        /// Period (overtimes are 100 + n, a shootout 200), inning, or soccer minute.
        var major: Double
        /// Within the major: half-inning phase, or time elapsed (negated time remaining).
        /// nil when the text didn't say, so it never reads as the start or end.
        var minor: Double?

        init(kind: Kind, major: Double, minor: Double? = nil) {
            self.kind = kind
            self.major = major
            self.minor = minor
        }

        init?(_ text: String?) {
            guard let raw = text?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
            let s = raw.lowercased()

            // Soccer.
            if s == "ht" || s == "half time" { self.init(kind: .minutes, major: 45, minor: 99); return }
            if let m = Self.firstMatch(#"^(\d{1,3})'(?:\s*\+\s*(\d{1,2})'?)?$"#, in: s) {
                let minute = Double(m[1]) ?? 0
                self.init(kind: .minutes, major: minute, minor: m[2].isEmpty ? 0 : Double(m[2]))
                return
            }

            // Baseball half innings: "Top 7th", "Bot 7th", "Mid 7th", "End 7th".
            if let m = Self.firstMatch(#"^(top|bot|bottom|mid|middle|end)\s+(\d{1,2})(?:st|nd|rd|th)?$"#, in: s) {
                let phase: Double
                switch m[1] {
                case "top": phase = 0
                case "mid", "middle": phase = 1
                case "bot", "bottom": phase = 2
                default: phase = 3
                }
                self.init(kind: .innings, major: Double(m[2]) ?? 0, minor: phase)
                return
            }

            // Periods with a countdown clock.
            if s == "halftime" { self.init(kind: .periods, major: 2); return }
            if s == "so" || s.hasSuffix("- so") || s == "shootout" { self.init(kind: .periods, major: 200); return }
            var period: Double?
            if let m = Self.firstMatch(#"(?:^|[\s-])(\d?)ot\b"#, in: s) {
                period = 100 + (Double(m[1]) ?? 1)
            } else if let m = Self.firstMatch(#"\b(\d{1,2})(?:st|nd|rd|th)\b"#, in: s) {
                period = Double(m[1])
            } else if let m = Self.firstMatch(#"\bq(\d)\b|\b(\d)q\b"#, in: s) {
                period = Double(m[1].isEmpty ? m[2] : m[1])
            }
            guard let period else { return nil }
            var elapsed: Double?
            if s.hasPrefix("end of") || s.hasPrefix("end ") {
                elapsed = 0
            } else if let m = Self.firstMatch(#"(\d{1,2}):(\d{2})(?:\.(\d))?"#, in: s),
                      let minutes = Double(m[1]), let seconds = Double(m[2]) {
                elapsed = -(minutes * 60 + seconds + (Double(m[3]) ?? 0) / 10)
            } else if let m = Self.firstMatch(#"(?:^|\s)(\d{1,2}(?:\.\d)?)\s*-"#, in: s),
                      let seconds = Double(m[1]) {
                // Under a minute ESPN drops the minutes: "38.2 - 4th".
                elapsed = -seconds
            }
            self.init(kind: .periods, major: period, minor: elapsed)
        }

        /// -1, 0 or 1; 0 also when the two can't be compared.
        static func order(_ a: GameClock, _ b: GameClock) -> Int {
            guard a.kind == b.kind else { return 0 }
            if a.major != b.major { return a.major < b.major ? -1 : 1 }
            guard let ma = a.minor, let mb = b.minor, ma != mb else { return 0 }
            return ma < mb ? -1 : 1
        }

        /// The capture groups of the first match (index 0 is the whole match); an
        /// unmatched group is "".
        private static func firstMatch(_ pattern: String, in s: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<match.numberOfRanges).map { i in
                Range(match.range(at: i), in: s).map { String(s[$0]) } ?? ""
            }
        }
    }

    static func teamKey(home: String, away: String) -> String {
        "\(home.lowercased())|\(away.lowercased())"
    }
}
#endif
