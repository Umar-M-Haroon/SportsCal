//
//  FantasyMatchupTests.swift
//  SportsCalModelTests
//
//  Fixtures: a real 12-team Sleeper league's 2025 playoffs (weeks 15–17, six playoff
//  teams, one week a round), its winners and losers brackets, and a 2026 bracket
//  before the playoffs (pre-filled with projected seeds). The ESPN fixture is built by
//  hand to ESPN's documented `mMatchupScore` shape (no public league to record): four
//  playoff teams, a two-week championship over weeks 16–17.
//

import XCTest
@testable import SportsCalModel

final class FantasyMatchupTests: XCTestCase {
    typealias K = FantasyStatKey.NFL

    private struct SleeperLeague: Decodable {
        var settings: SleeperMatchups.PlayoffSettings
        var roster_positions: [String]
    }

    private func load<T: Decodable>(_ file: String, as type: T.Type) throws -> T {
        try XCTUnwrap(JSONLoader.load(file: file, type: T.self) as? T)
    }

    private func sleeperStatus(roster: Int, week: Int) throws -> FantasyPlayoffStatus? {
        let league = try load("SleeperLeague2025", as: SleeperLeague.self)
        let winners = try load("SleeperWinnersBracket2025", as: [SleeperMatchups.BracketMatch].self)
        let losers = try load("SleeperLosersBracket2025", as: [SleeperMatchups.BracketMatch].self)
        return SleeperMatchups.playoffStatus(settings: league.settings, winners: winners, losers: losers,
                                             rosterID: roster, week: week)
    }

    // MARK: Sleeper playoffs

    func testSleeperRoundsAndWeeks() throws {
        // Rosters 2 and 7 are the top seeds: a bye in round 1 (week 15).
        let bye = try XCTUnwrap(sleeperStatus(roster: 2, week: 15))
        XCTAssertEqual(bye.state, .bye)
        XCTAssertEqual(bye.round, 1)
        XCTAssertEqual(bye.rounds, 3)
        XCTAssertEqual(bye.label, "Quarterfinal · Week 15")
        XCTAssertEqual(bye.badge, "Bye")

        let semifinal = try XCTUnwrap(sleeperStatus(roster: 1, week: 16))
        XCTAssertEqual(semifinal.label, "Semifinal · Week 16")
        // Roster 1 lost the semifinal to roster 2 once week 16 was final.
        XCTAssertEqual(semifinal.state, .eliminated)

        let alive = try XCTUnwrap(sleeperStatus(roster: 2, week: 16))
        XCTAssertEqual(alive.state, .alive)
    }

    func testSleeperChampionshipAndPlacementGames() throws {
        let champion = try XCTUnwrap(sleeperStatus(roster: 7, week: 17))
        XCTAssertEqual(champion.state, .champion)
        XCTAssertEqual(champion.label, "Championship · Week 17")

        XCTAssertEqual(try sleeperStatus(roster: 2, week: 17)?.state, .runnerUp)

        // Roster 1 lost the semifinal and plays for third.
        let third = try XCTUnwrap(sleeperStatus(roster: 1, week: 17))
        XCTAssertEqual(third.state, .consolation)
        XCTAssertEqual(third.placeGame, 3)
        XCTAssertEqual(third.label, "3rd Place Game · Week 17")

        // Roster 6 lost in round 1 and its fifth-place game in week 16: done.
        XCTAssertEqual(try sleeperStatus(roster: 6, week: 16)?.state, .consolation)
        XCTAssertEqual(try sleeperStatus(roster: 6, week: 17)?.state, .eliminated)
    }

    func testSleeperNonPlayoffTeams() throws {
        // Roster 3 missed the playoffs and plays in the losers bracket.
        let consolation = try XCTUnwrap(sleeperStatus(roster: 3, week: 15))
        XCTAssertEqual(consolation.state, .consolation)
        XCTAssertEqual(consolation.label, "Consolation · Week 15")
        XCTAssertEqual(try sleeperStatus(roster: 3, week: 17)?.state, .missedPlayoffs)
    }

    func testSleeperSeededBracketIsIgnoredBeforeThePlayoffs() throws {
        let league = try load("SleeperLeague2025", as: SleeperLeague.self)
        let seeded = try load("SleeperWinnersBracketSeeded2026", as: [SleeperMatchups.BracketMatch].self)
        XCTAssertNil(seeded[0].w)
        let status = try XCTUnwrap(SleeperMatchups.playoffStatus(settings: league.settings, winners: seeded, losers: nil,
                                                                 rosterID: 2, week: 13))
        XCTAssertEqual(status.state, .regularSeason)
        XCTAssertEqual(status.playoffStartWeek, 15)
        XCTAssertNil(status.label)
        // In the playoffs the seeded bracket reads as live games.
        XCTAssertEqual(SleeperMatchups.playoffStatus(settings: league.settings, winners: seeded, losers: nil,
                                                     rosterID: 5, week: 15)?.state, .bye)
        XCTAssertEqual(SleeperMatchups.playoffStatus(settings: league.settings, winners: seeded, losers: nil,
                                                     rosterID: 2, week: 15)?.state, .alive)
    }

    func testSleeperGuillotineHasNoPlayoffs() {
        let settings = SleeperMatchups.PlayoffSettings(playoff_week_start: 0, playoff_teams: nil, type: 3)
        XCTAssertNil(SleeperMatchups.playoffStatus(settings: settings, winners: [], losers: nil, rosterID: 1, week: 16))
    }

    func testSleeperRoundWeeks() {
        XCTAssertEqual(SleeperMatchups.roundWeeks(start: 15, rounds: 3, roundType: 0), [[15], [16], [17]])
        XCTAssertEqual(SleeperMatchups.roundWeeks(start: 15, rounds: 2, roundType: 1), [[15], [16, 17]])
        XCTAssertEqual(SleeperMatchups.roundWeeks(start: 14, rounds: 2, roundType: 2), [[14, 15], [16, 17]])
        let twoWeekFinal = SleeperMatchups.PlayoffSettings(playoff_week_start: 15, playoff_teams: 4, playoff_round_type: 1)
        let final = SleeperMatchups.playoffStatus(settings: twoWeekFinal, winners: nil, losers: nil, rosterID: 1, week: 17)
        XCTAssertEqual(final?.label, "Championship · Weeks 16–17")
        XCTAssertEqual(FantasyPlayoffStatus.rounds(playoffTeams: 6), 3)
        XCTAssertEqual(FantasyPlayoffStatus.rounds(playoffTeams: 4), 2)
        XCTAssertEqual(FantasyPlayoffStatus.rounds(playoffTeams: 8), 3)
    }

    // MARK: Sleeper matchups

    private func sleeperPlayer(_ id: String) -> SleeperMatchups.PlayerInfo {
        if id.allSatisfy(\.isLetter) {
            return .init(athleteID: "dst-\(id)", name: "\(id) D/ST", position: "DEF", teamAbbreviation: id)
        }
        // Pretend one player has no ESPN match.
        if id == "12529" { return .init(athleteID: nil, name: "Unmatched Rookie", position: "WR") }
        return .init(athleteID: "espn\(id)", name: "Player \(id)", position: "RB", teamAbbreviation: "DET")
    }

    func testSleeperMatchupPairsByMatchupID() throws {
        let league = try load("SleeperLeague2025", as: SleeperLeague.self)
        let entries = try load("SleeperMatchups2025-w16", as: [SleeperMatchups.Entry].self)
        let matchup = try XCTUnwrap(SleeperMatchups.matchup(
            leagueID: "sleeper.1", week: 16, rosterID: 1, entries: entries, rosterPositions: league.roster_positions,
            names: [1: "Mine", 2: "Theirs"], player: sleeperPlayer))
        XCTAssertEqual(matchup.me.teamID, "1")
        XCTAssertEqual(matchup.opponent?.teamID, "2")
        XCTAssertEqual(matchup.me.officialPoints, 101.76)
        XCTAssertEqual(matchup.opponent?.officialPoints, 152.26)
        XCTAssertEqual(matchup.me.name, "Mine")
        XCTAssertEqual(matchup.me.starters.count, 10)
        XCTAssertEqual(matchup.me.starters.map(\.slot), ["QB", "RB", "RB", "WR", "WR", "TE", "FLEX", "FLEX", "K", "DEF"])
        XCTAssertEqual(matchup.me.starters[0].athleteID, "espn3294")
        XCTAssertEqual(matchup.me.starters[0].officialPoints, 21.66)
        XCTAssertEqual(matchup.me.starters.last?.athleteID, "dst-MIN")
        let unmatched = try XCTUnwrap(matchup.me.starters.first { $0.athleteID == nil })
        XCTAssertEqual(unmatched.id, "sleeper:12529")
        XCTAssertEqual(unmatched.officialPoints, 1.7)
        XCTAssertEqual(matchup.me.bench.count, 5)
        XCTAssertEqual(matchup.me.bench.first?.officialPoints, 21.8, "bench sorted by points")
    }

    func testSleeperByeHasNoOpponentAndTwoWeekRoundsCarryPoints() throws {
        let week15 = try load("SleeperMatchups2025-w15", as: [SleeperMatchups.Entry].self)
        let bye = try XCTUnwrap(SleeperMatchups.matchup(leagueID: "sleeper.1", week: 15, rosterID: 2, entries: week15,
                                                         player: sleeperPlayer))
        XCTAssertNil(bye.opponent)

        let week16 = try load("SleeperMatchups2025-w16", as: [SleeperMatchups.Entry].self)
        let carried = try XCTUnwrap(SleeperMatchups.matchup(leagueID: "sleeper.1", week: 16, rosterID: 1, entries: week16,
                                                             earlierWeeks: [week15], player: sleeperPlayer))
        XCTAssertEqual(carried.me.carriedPoints, 159.76)
        XCTAssertEqual(carried.opponent?.carriedPoints, 160.52)
    }

    // MARK: ESPN

    private func espn() throws -> ESPNFantasy.MatchupResponse {
        try load("ESPNFantasyMatchupScore", as: ESPNFantasy.MatchupResponse.self)
    }

    func testESPNPlayoffStatus() throws {
        let response = try espn()
        let final = try XCTUnwrap(ESPNFantasy.playoffStatus(response, teamID: 1, week: 17))
        XCTAssertEqual(final.state, .alive)
        XCTAssertEqual(final.label, "Championship · Weeks 16–17")
        XCTAssertEqual(final.playoffStartWeek, 15)

        let semifinal = try XCTUnwrap(ESPNFantasy.playoffStatus(response, teamID: 2, week: 15))
        XCTAssertEqual(semifinal.state, .eliminated)
        XCTAssertEqual(semifinal.label, "Semifinal · Week 15")

        XCTAssertEqual(ESPNFantasy.playoffStatus(response, teamID: 2, week: 17)?.state, .consolation)
        XCTAssertEqual(ESPNFantasy.playoffStatus(response, teamID: 5, week: 15)?.state, .consolation)
        XCTAssertEqual(ESPNFantasy.playoffStatus(response, teamID: 5, week: 17)?.state, .missedPlayoffs)
        XCTAssertEqual(ESPNFantasy.playoffStatus(response, teamID: 1, week: 14)?.state, .regularSeason)
    }

    func testESPNMatchupLineupsAndTotals() throws {
        let matchup = try XCTUnwrap(ESPNFantasy.matchup(from: try espn(), leagueID: "336358", teamID: "1", week: 17))
        XCTAssertEqual(matchup.leagueID, "espn.336358")
        XCTAssertEqual(matchup.me.name, "Gibbs Me A Break")
        XCTAssertEqual(matchup.opponent?.name, "Chase the Bag")
        XCTAssertEqual(matchup.me.carriedPoints, 120.5)
        XCTAssertEqual(matchup.me.officialPoints, 23.4)
        XCTAssertEqual(matchup.me.starters.map(\.slot), ["QB", "RB", "D/ST"])
        XCTAssertEqual(matchup.me.starters.map(\.athleteID), ["3918298", "4430737", "dst-8"])
        XCTAssertEqual(matchup.me.starters[0].projectedPoints, 21.0)
        XCTAssertEqual(matchup.me.starters[0].teamID, "2")
        XCTAssertEqual(matchup.me.starters[2].teamID, "8")
        XCTAssertEqual(matchup.me.bench.map(\.athleteID), ["4241479"])
        XCTAssertEqual(matchup.playoff?.state, .alive)
    }

    // MARK: Board

    private func slateLine(_ id: String, team: String, _ stats: [String: Double], state: String, progress: Double,
                           average: [String: Double]? = nil) -> FantasyPlayerLine {
        FantasyPlayerLine(athleteID: id, name: "P\(id)", position: "RB", teamID: team, eventID: "e\(team)", stats: stats,
                          gameState: state, gameProgress: progress, seasonAverage: average, seasonGames: average == nil ? nil : 10)
    }

    func testBoardMixesOfficialAndOurPointsAndProjects() throws {
        let matchup = try XCTUnwrap(ESPNFantasy.matchup(from: try espn(), leagueID: "336358", teamID: "1", week: 17))
        let kickoff = Date(timeIntervalSince1970: 1_800_000_000)
        let slate = FantasySlate(
            sport: .nfl, season: 2026, week: 17, seasonType: 2, label: "Week 17", generatedAt: Date(),
            players: [
                slateLine("3918298", team: "2", [K.passingYards: 250, K.passingTouchdowns: 2], state: "post", progress: 1),
                // ESPN still has Gibbs at 0; our line has 60 rush yards half way through.
                slateLine("4430737", team: "8", [K.rushingYards: 60], state: "in", progress: 0.5,
                          average: [K.rushingYards: 100]),
            ],
            games: [
                .init(id: "e2", state: "post", homeTeamID: "2", awayTeamID: "20"),
                .init(id: "e8", state: "in", homeTeamID: "8", awayTeamID: "9"),
                .init(id: "e15", date: kickoff, state: "pre", homeTeamID: "15", awayTeamID: "17"),
                .init(id: "e4", state: "post", homeTeamID: "4", awayTeamID: "23"),
            ]
        )
        let board = FantasyMatchupBoard(matchup: matchup, slate: slate, scoring: .nflHalfPPR,
                                        averages: ["4361741": FantasySeasonAverage(stats: [K.passingYards: 225], games: 12)])
        let allen = try XCTUnwrap(board.me.players.first { $0.player.athleteID == "3918298" })
        XCTAssertEqual(allen.points, 18.4, "ESPN's number wins when it has one")
        XCTAssertTrue(allen.isOfficial)
        XCTAssertEqual(allen.status, .done)
        XCTAssertEqual(allen.projected, 18.4)

        let gibbs = try XCTUnwrap(board.me.players.first { $0.player.athleteID == "4430737" })
        XCTAssertEqual(gibbs.points, 6, "ESPN's 0 is behind our line")
        XCTAssertFalse(gibbs.isOfficial)
        XCTAssertEqual(gibbs.status, .playing)
        XCTAssertEqual(gibbs.projected, 11, "6 so far + half of a 10-point average")

        let defense = try XCTUnwrap(board.me.players.first { $0.player.athleteID == "dst-8" })
        XCTAssertEqual(defense.status, .playing, "found by its team's game without a line")
        XCTAssertEqual(defense.points, 5)

        XCTAssertEqual(board.me.total, 149.9, "120.5 carried + 18.4 + 6 + 5")
        XCTAssertEqual(board.me.playingNow.count, 2)
        XCTAssertEqual(board.me.done.count, 1)

        let opponent = try XCTUnwrap(board.opponent)
        let tua = try XCTUnwrap(opponent.players.first { $0.player.athleteID == "4361741" })
        XCTAssertEqual(tua.status, .yetToPlay(kickoff))
        XCTAssertEqual(tua.projected, 18.8, "points so far plus a full game at his average")
        XCTAssertEqual(opponent.yetToPlay.count, 1)
    }

    func testBoardIgnoresAnotherWeeksSlate() throws {
        let matchup = try XCTUnwrap(ESPNFantasy.matchup(from: try espn(), leagueID: "336358", teamID: "1", week: 17))
        let slate = FantasySlate(sport: .nfl, season: 2026, week: 16, label: "Week 16", generatedAt: Date(),
                                 players: [slateLine("4430737", team: "8", [K.rushingYards: 200], state: "post", progress: 1)])
        let board = FantasyMatchupBoard(matchup: matchup, slate: slate, scoring: .nflHalfPPR)
        XCTAssertEqual(board.me.players.first { $0.player.athleteID == "4430737" }?.points, 0)
    }

    func testDemoMatchup() throws {
        let league = FantasyLeague(
            id: "sleeper.demo", provider: .sleeper, providerLeagueID: "demo", name: "Demo", season: 2026, sport: .nfl,
            scoring: .nflHalfPPR,
            teams: [.init(id: "1", name: "Your Team", athleteIDs: ["a", "b", "c"], starterIDs: ["a", "b"]),
                    .init(id: "2", name: "Gridiron Gang", athleteIDs: ["d", "e"], starterIDs: ["d", "e"])],
            myTeamID: "1", importedAt: Date())
        let matchup = try XCTUnwrap(FantasyMatchup.demo(league: league, week: 14))
        XCTAssertEqual(matchup.me.starters.map(\.athleteID), ["a", "b"])
        XCTAssertEqual(matchup.me.bench.map(\.athleteID), ["c"])
        XCTAssertEqual(matchup.opponent?.name, "Gridiron Gang")
        XCTAssertNil(matchup.playoff)
    }

    func testSlatePostseasonLabels() throws {
        XCTAssertEqual(FantasySlate.weekLabel(week: 14, seasonType: 2), "Week 14")
        XCTAssertEqual(FantasySlate.weekLabel(week: 2, seasonType: 3), "Divisional")
        XCTAssertEqual(FantasySlate.weekLabel(week: 5, seasonType: 3), "Super Bowl")
        let slate = FantasySlate(sport: .nfl, season: 2026, week: 1, seasonType: 3, label: "Wild Card",
                                 generatedAt: Date(timeIntervalSince1970: 0), players: [])
        let decoded = try JSONDecoder().decode(FantasySlate.self, from: JSONEncoder().encode(slate))
        XCTAssertEqual(decoded.seasonType, 3)
        XCTAssertTrue(decoded.isPostseason)
    }
}
