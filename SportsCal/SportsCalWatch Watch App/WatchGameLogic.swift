//
//  WatchGameLogic.swift
//  SportsCalWatch Watch App
//
//  Pure game filtering / merging used by `WatchViewModel`, kept free of state so the
//  watch unit tests can exercise it directly.
//

import Foundation
import SportsCalModel

enum WatchGameLogic {

    /// How long a cached / last-fetched snapshot stays "fresh". Older data is still shown,
    /// but marked stale and no longer trusted for live state.
    static let staleAfter: TimeInterval = 2 * 60 * 60

    /// Whether `game` is in progress: it has a status that isn't pre-game or final, and scores.
    static func isLive(_ game: Game) -> Bool {
        guard let status = game.strStatus?.lowercased() else { return false }
        // ESPN finals are "post" (and `isCompleted`); TheSportsDB's are FT/AET/AOT/Final.
        let notLive: Set<String> = ["ft", "aet", "aot", "pen", "final", "final/ot", "post", "pre",
                                    "not started", "ns", "canc", "pst", "postponed", "cancelled"]
        return !status.isEmpty &&
               !notLive.contains(status) &&
               game.isCompleted != true &&
               game.intHomeScore != nil &&
               game.intAwayScore != nil
    }

    /// Drops games whose sport the user turned off, and games in a competition the user
    /// hid on the phone (same rule as the iOS app: `Game.isInHiddenCompetition`).
    /// Games with no recognisable sport are kept.
    static func visibleGames(
        _ games: [Game],
        enabledSports: Set<SportType>,
        hiddenCompetitions: Set<String>
    ) -> [Game] {
        games.filter { game in
            if let sport = game.sportType, !enabledSports.contains(sport) { return false }
            if !hiddenCompetitions.isEmpty, game.isInHiddenCompetition(hiddenCompetitions) { return false }
            return true
        }
    }

    /// Overlays live score/status fields onto the matching scheduled games, preserving the
    /// schedule-only fields (start time, season, tournament grouping). Mirrors the iOS
    /// `GameViewModel.mergeLiveIntoSchedule`: match by `idEvent` (never falling back to
    /// team names for a game that has one), team-name + same-day fallback otherwise, and
    /// pre-game live entries are ignored. Live games with no scheduled counterpart are
    /// not appended. O(n + m).
    static func mergeLive(_ live: [Game], into schedule: [Game]) -> [Game] {
        guard !live.isEmpty, !schedule.isEmpty else { return schedule }

        var liveByEventID: [String: Game] = [:]
        var liveByTeams: [String: Game] = [:]
        for game in live {
            if let eventID = game.idEvent, liveByEventID[eventID] == nil {
                liveByEventID[eventID] = game
            }
            liveByTeams[teamKey(game)] = game
        }

        var merged = schedule
        for i in merged.indices {
            let scheduled = merged[i]
            let match: Game
            if let eventID = scheduled.idEvent {
                guard let byID = liveByEventID[eventID] else { continue }
                match = byID
            } else {
                guard let byTeams = liveByTeams[teamKey(scheduled)] else { continue }
                if let scheduledDate = scheduled.standardDate,
                   let liveDate = byTeams.standardDate,
                   !Calendar.current.isDate(scheduledDate, inSameDayAs: liveDate) {
                    continue
                }
                match = byTeams
            }
            guard match.strStatus != "pre" && match.strStatus != "NS" else { continue }
            if scheduled.intHomeScore == match.intHomeScore &&
               scheduled.intAwayScore == match.intAwayScore &&
               scheduled.strStatus == match.strStatus &&
               scheduled.strProgress == match.strProgress &&
               scheduled.isCompleted == match.isCompleted { continue }
            merged[i] = overlay(live: match, onto: scheduled)
        }
        return merged
    }

    private static func teamKey(_ game: Game) -> String {
        "\(game.strHomeTeam.lowercased())|\(game.strAwayTeam.lowercased())|\(game.idLeague ?? "")"
    }

    /// The scheduled game with the live feed's score, status and progress laid over it.
    static func overlay(live: Game, onto scheduled: Game) -> Game {
        Game(
            idLiveScore: scheduled.idLiveScore, idEvent: scheduled.idEvent,
            idLeague: scheduled.idLeague,
            idHomeTeam: scheduled.idHomeTeam, idAwayTeam: scheduled.idAwayTeam,
            strHomeTeam: scheduled.strHomeTeam, strAwayTeam: live.strAwayTeam,
            strHomeTeamBadge: live.strHomeTeamBadge ?? scheduled.strHomeTeamBadge,
            strAwayTeamBadge: live.strAwayTeamBadge ?? scheduled.strAwayTeamBadge,
            intHomeScore: live.intHomeScore ?? scheduled.intHomeScore,
            intAwayScore: live.intAwayScore ?? scheduled.intAwayScore,
            strStatus: live.strStatus ?? scheduled.strStatus,
            strProgress: live.strProgress ?? scheduled.strProgress,
            strTimestamp: scheduled.strTimestamp,
            lastPlay: live.lastPlay ?? scheduled.lastPlay,
            homeLinescores: live.homeLinescores ?? scheduled.homeLinescores,
            awayLinescores: live.awayLinescores ?? scheduled.awayLinescores,
            homeLeaders: live.homeLeaders ?? scheduled.homeLeaders,
            awayLeaders: live.awayLeaders ?? scheduled.awayLeaders,
            isCompleted: live.isCompleted ?? scheduled.isCompleted,
            isoDate: scheduled.isoDate,
            leaderboardEntries: live.leaderboardEntries ?? scheduled.leaderboardEntries,
            sessions: live.sessions ?? scheduled.sessions,
            venueName: live.venueName ?? scheduled.venueName,
            circuitInfo: live.circuitInfo ?? scheduled.circuitInfo,
            homeSeed: Game.mergedSeed(fresh: live.homeSeed, stale: scheduled.homeSeed, idLeague: scheduled.idLeague),
            awaySeed: Game.mergedSeed(fresh: live.awaySeed, stale: scheduled.awaySeed, idLeague: scheduled.idLeague),
            tournamentName: scheduled.tournamentName ?? live.tournamentName,
            round: scheduled.round ?? live.round,
            drawSlug: scheduled.drawSlug ?? live.drawSlug,
            playoff: live.playoff ?? scheduled.playoff,
            endDate: scheduled.endDate ?? live.endDate,
            season: scheduled.season ?? live.season,
            seasonPhase: live.seasonPhase ?? scheduled.seasonPhase,
            sportsDBRound: scheduled.sportsDBRound ?? live.sportsDBRound,
            situation: live.situation,
            excitement: live.excitement ?? scheduled.excitement,
            scoreboardExtras: live.scoreboardExtras ?? scheduled.scoreboardExtras
        )
    }

    /// Poll interval: 30s with a live game, 60s otherwise, doubling per consecutive
    /// failure up to 5 minutes so a dead network doesn't burn battery.
    static func pollInterval(hasLiveGames: Bool, consecutiveFailures: Int) -> TimeInterval {
        let base: TimeInterval = hasLiveGames ? 30 : 60
        let factor = pow(2.0, Double(min(max(consecutiveFailures, 0), 4)))
        return min(base * factor, 300)
    }
}

// MARK: - The freshest copy (game screen)

extension WatchGameLogic {
    /// Of two copies of one game — the live feed's and the schedule's, which come from
    /// different requests — the one further along: finished beats under way, then more
    /// points, then a later period, then further through it. Ties keep `first`.
    static func fresher(_ first: Game, _ second: Game) -> Game {
        progress(second) > progress(first) ? second : first
    }

    /// The game with its newest play's score and clock laid over it when the
    /// play-by-play (fetched on its own, often seconds ahead of the scoreboard) is
    /// further along: so the score page doesn't say 16 while the plays say 17, or 11:50
    /// above a play at 11:06. Scores only move forward; the clock only within the
    /// scoreboard's period, on the "11:50 - 3rd" status ESPN sends.
    static func overlayingPlays(_ game: Game, plays: [Play]) -> Game {
        guard isLive(game), !plays.isEmpty else { return game }
        var result = game

        if let scored = plays.last(where: { $0.homeScore != nil && $0.awayScore != nil }),
           let playHome = scored.homeScore, let playAway = scored.awayScore,
           let home = game.intHomeScore.flatMap({ Int($0) }), let away = game.intAwayScore.flatMap({ Int($0) }),
           playHome >= home, playAway >= away, playHome + playAway > home + away {
            result = result.withLiveState(homeScore: String(playHome), awayScore: String(playAway))
        }

        if countsDown(game.sportType),
           let timed = plays.last(where: { $0.clock?.displayValue?.isEmpty == false && $0.period?.number != nil }),
           let playClock = timed.clock?.displayValue, let playSeconds = RaceGap.clockSeconds(playClock),
           let situation = game.situation, timed.period?.number == situation.period,
           let shownSeconds = situation.clock, playSeconds < shownSeconds,
           let progress = game.strProgress, let dash = progress.range(of: " - "),
           RaceGap.clockSeconds(String(progress[..<dash.lowerBound])) != nil {
            result = result.withLiveState(progress: playClock + progress[dash.lowerBound...])
            result.situation?.clock = playSeconds
        }
        return result
    }

    /// Basketball, football and hockey clocks run down; soccer's runs up.
    private static func countsDown(_ sport: SportType?) -> Bool {
        sport == .basketball || sport == .nfl || sport == .hockey
    }

    private static func progress(_ game: Game) -> (Int, Int, Int, Double) {
        let finished = game.isCompleted == true ? 1 : 0
        let points = (game.intHomeScore.flatMap { Int($0) } ?? 0) + (game.intAwayScore.flatMap { Int($0) } ?? 0)
        let period = game.situation?.period ?? 0
        var through = 0.0
        if let clock = game.situation?.clock {
            through = countsDown(game.sportType) ? -clock : clock
        }
        return (finished, points, period, through)
    }
}
