//
//  SleeperMatchupService.swift
//  SportsCalServer
//
//  GET /fantasy/sleeper/:leagueID/matchup?roster=R&week=W → FantasyMatchup
//
//  One roster's head-to-head in a Sleeper league week: both lineups mapped to ESPN
//  athlete IDs (like imports), Sleeper's own points per player, and where the league's
//  playoffs stand for that roster (winners/losers brackets). Sleeper's public API needs
//  no auth; the app polls this about once a minute while games are live, so the whole
//  answer is cached for 30 seconds and the league's settings for an hour.
//
//  Sleeper quirks: future weeks come back with every point 0.0 (not null); a bye in
//  the playoffs is a null `matchup_id`; the winners bracket is filled in with projected
//  seeds weeks before the playoffs start; Guillotine leagues (`settings.type` 3) have
//  matchups but no bracket.
//

import Foundation
import SportsCalModel
import Redis
import Vapor

enum SleeperMatchupService {
    static let cacheSeconds = 30
    static let leagueCacheSeconds = 60 * 60

    /// The parts of `/league/{id}` a matchup needs.
    struct LeagueSettings: Codable, Sendable {
        var settings: SleeperMatchups.PlayoffSettings?
        var roster_positions: [String]?
    }

    static func matchup(leagueID: String, rosterID: Int, week: Int, app: Application, isDebug: Bool) async throws -> FantasyMatchup {
        guard SleeperImport.isValidID(leagueID), rosterID > 0, rosterID < 100, (1...18).contains(week) else {
            throw Abort(.badRequest)
        }
        let cacheKey = FantasyService.redisKey("SleeperMatchup-\(leagueID)-\(week)-\(rosterID)", isDebug: isDebug)
        if let cached = try? await app.redis.get(cacheKey, asJSON: FantasyMatchup.self) {
            return cached
        }

        let league = try await leagueSettings(leagueID: leagueID, app: app, isDebug: isDebug)
        let settings = league.settings ?? SleeperMatchups.PlayoffSettings(playoff_week_start: nil, playoff_teams: nil)
        let entries = try await SleeperImport.get("/league/\(leagueID)/matchups/\(week)", as: [SleeperMatchups.Entry].self,
                                                  client: app.client)
        guard entries.contains(where: { $0.roster_id == rosterID }) else {
            throw Abort(.notFound, reason: "No roster \(rosterID) in week \(week)")
        }

        // Brackets only matter once the playoffs start; before then they're projections.
        var winners: [SleeperMatchups.BracketMatch]?
        var losers: [SleeperMatchups.BracketMatch]?
        var earlierWeeks: [[SleeperMatchups.Entry]] = []
        if let start = settings.playoff_week_start, start > 0, week >= start, settings.type != 3 {
            winners = try? await SleeperImport.get("/league/\(leagueID)/winners_bracket",
                                                   as: [SleeperMatchups.BracketMatch].self, client: app.client)
            losers = try? await SleeperImport.get("/league/\(leagueID)/losers_bracket",
                                                  as: [SleeperMatchups.BracketMatch].self, client: app.client)
            var rounds = 0
            for match in winners ?? [] { rounds = max(rounds, match.r) }
            if rounds == 0 { rounds = FantasyPlayoffStatus.rounds(playoffTeams: settings.playoff_teams ?? 0) }
            if rounds > 0 {
                let schedule = SleeperMatchups.roundWeeks(start: start, rounds: rounds, roundType: settings.playoff_round_type ?? 0)
                for weeks in schedule where weeks.contains(week) {
                    for earlier in weeks where earlier < week {
                        let previous = try await SleeperImport.get("/league/\(leagueID)/matchups/\(earlier)",
                                                                   as: [SleeperMatchups.Entry].self, client: app.client)
                        earlierWeeks.append(previous)
                    }
                }
            }
        }
        let playoff = SleeperMatchups.playoffStatus(settings: settings, winners: winners, losers: losers,
                                                    rosterID: rosterID, week: week)

        let players = try await SleeperImport.playerIndex(app: app, isDebug: isDebug)
        let rosters = await FantasyRosters.shared.current(app: app, sport: .nfl, isDebug: isDebug)
        let matcher = SleeperImport.Matcher(players: players, rosters: rosters)
        let info: (String) -> SleeperMatchups.PlayerInfo = { sleeperID in
            playerInfo(sleeperID: sleeperID, matcher: matcher)
        }
        guard let matchup = SleeperMatchups.matchup(
            leagueID: "sleeper.\(leagueID)", week: week, rosterID: rosterID, entries: entries, earlierWeeks: earlierWeeks,
            rosterPositions: league.roster_positions, playoff: playoff, player: info
        ) else {
            throw Abort(.notFound)
        }
        try? await app.redis.setex(cacheKey, toJSON: matchup, expirationInSeconds: cacheSeconds)
        return matchup
    }

    static func leagueSettings(leagueID: String, app: Application, isDebug: Bool) async throws -> LeagueSettings {
        let key = FantasyService.redisKey("SleeperLeague-\(leagueID)", isDebug: isDebug)
        if let cached = try? await app.redis.get(key, asJSON: LeagueSettings.self) {
            return cached
        }
        guard let league = try await SleeperImport.get("/league/\(leagueID)", as: LeagueSettings?.self, client: app.client) else {
            throw Abort(.notFound, reason: "No Sleeper league \(leagueID)")
        }
        try? await app.redis.setex(key, toJSON: league, expirationInSeconds: leagueCacheSeconds)
        return league
    }

    /// A Sleeper player as a lineup shows them, with their ESPN athlete and team IDs.
    static func playerInfo(sleeperID: String, matcher: SleeperImport.Matcher) -> SleeperMatchups.PlayerInfo {
        let athleteID = matcher.espnID(sleeperID: sleeperID)
        // Defenses are keyed by team abbreviation ("DET").
        if sleeperID.allSatisfy(\.isLetter) {
            let abbreviation = SleeperImport.Matcher.espnAbbreviation(sleeperID.uppercased())
            return SleeperMatchups.PlayerInfo(
                athleteID: athleteID, name: "\(abbreviation) D/ST", position: "DST",
                teamID: matcher.rosters.teams[abbreviation], teamAbbreviation: abbreviation
            )
        }
        guard let player = matcher.players[sleeperID] else {
            return SleeperMatchups.PlayerInfo(athleteID: athleteID)
        }
        let abbreviation = player.team.map(SleeperImport.Matcher.espnAbbreviation)
        var teamID: String?
        if let abbreviation { teamID = matcher.rosters.teams[abbreviation] }
        return SleeperMatchups.PlayerInfo(
            athleteID: athleteID, name: player.name, position: player.position == "DEF" ? "DST" : player.position,
            teamID: teamID, teamAbbreviation: abbreviation
        )
    }
}
