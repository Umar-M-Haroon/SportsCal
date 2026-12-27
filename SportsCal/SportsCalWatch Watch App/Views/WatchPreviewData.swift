//
//  WatchPreviewData.swift
//  SportsCalWatch Watch App
//
//  Sample games for previews and snapshot tests of the live screens.
//

import Foundation
import SportsCalModel

enum WatchPreviewData {
    private static func leader(_ category: String, _ name: String, _ value: String) -> GameLeader {
        GameLeader(category: category, categoryDisplay: category, playerName: name, displayValue: value)
    }

    static var nbaLive: Game {
        var situation = GameSituation(period: 4, clock: 134, lastPlaySide: .away, homeWinProbability: 0.38)
        situation.runSide = .away
        situation.runPoints = 9
        situation.ballSide = .home
        return Game(
            idEvent: "p-nba", idLeague: String(Leagues.nba.rawValue),
            strHomeTeam: "Boston Celtics", strAwayTeam: "Los Angeles Lakers",
            intHomeScore: "108", intAwayScore: "112", strStatus: "in", strProgress: "Q4 2:14",
            lastPlay: "LeBron James makes 26-foot three point jumper (Austin Reaves assists)",
            homeLinescores: [28, 30, 25, 25], awayLinescores: [31, 24, 27, 30],
            homeLeaders: [leader("PTS", "J. Tatum", "34"), leader("REB", "A. Horford", "11"), leader("AST", "J. Holiday", "8")],
            awayLeaders: [leader("PTS", "L. James", "31"), leader("REB", "A. Davis", "14"), leader("AST", "A. Reaves", "9")],
            isCompleted: false, isoDate: .now.addingTimeInterval(-7000),
            homeTeamColor: "007A33", awayTeamColor: "552583",
            situation: situation, homeAbbreviation: "BOS", awayAbbreviation: "LAL"
        )
    }

    static var nbaPlays: [Play] {
        let texts: [(String, Bool, Int?, Int?)] = [
            ("Jayson Tatum makes driving layup", true, 106, 108),
            ("Anthony Davis defensive rebound", false, nil, nil),
            ("Jaylen Brown misses 24-foot three point jumper", false, nil, nil),
            ("Austin Reaves makes free throw 2 of 2", true, 109, 106),
            ("Shooting foul (Derrick White draws the foul)", false, nil, nil),
            ("Jayson Tatum makes 18-foot pullup jump shot", true, 109, 108),
            ("LeBron James makes 26-foot three point jumper (Austin Reaves assists)", true, 112, 108),
        ]
        return texts.enumerated().map { index, entry in
            Play(id: "p\(index)", text: entry.0, scoringPlay: entry.1, awayScore: entry.2, homeScore: entry.3,
                 clock: .init(displayValue: "\(4 - index / 3):\(String(format: "%02d", 50 - index * 6))"),
                 period: .init(number: 4))
        }
    }

    static var nbaFinal: Game {
        Game(
            idEvent: "p-nba-f", idLeague: String(Leagues.nba.rawValue),
            strHomeTeam: "Boston Celtics", strAwayTeam: "Los Angeles Lakers",
            intHomeScore: "121", intAwayScore: "117", strStatus: "post", strProgress: "Final/OT",
            lastPlay: "End of 1st Overtime",
            homeLinescores: [28, 30, 25, 25, 13], awayLinescores: [31, 24, 27, 26, 9],
            isCompleted: true, isoDate: .now.addingTimeInterval(-12000),
            homeTeamColor: "007A33", awayTeamColor: "552583",
            homeAbbreviation: "BOS", awayAbbreviation: "LAL"
        )
    }

    static var nflLive: Game {
        let situation = GameSituation(
            period: 4, clock: 151, down: 3, distance: 4, yardLine: 88,
            downDistanceText: "3rd & 4 at KC 12", shortDownDistanceText: "3rd & 4",
            possession: .away, isRedZone: true, homeTimeouts: 2, awayTimeouts: 1, homeWinProbability: 0.58
        )
        return Game(
            idEvent: "p-nfl", idLeague: String(Leagues.nfl.rawValue),
            strHomeTeam: "Kansas City Chiefs", strAwayTeam: "Buffalo Bills",
            intHomeScore: "20", intAwayScore: "17", strStatus: "in", strProgress: "Q4 2:31",
            lastPlay: "J.Allen pass short right to K.Shakir to KC 12 for 9 yards",
            isCompleted: false, isoDate: .now.addingTimeInterval(-9000),
            homeTeamColor: "E31837", awayTeamColor: "00338D",
            situation: situation, homeAbbreviation: "KC", awayAbbreviation: "BUF"
        )
    }

    static var mlbLive: Game {
        let situation = GameSituation(
            period: 9, inningHalf: .bottom, balls: 2, strikes: 1, outs: 1,
            onFirst: true, onSecond: true, onThird: false,
            batter: "S. Kwan", batterLine: "2-4", pitcher: "J. Jiménez", pitcherLine: "0.2 IP, 1 ER",
            homeWinProbability: 0.21
        )
        return Game(
            idEvent: "p-mlb", idLeague: String(Leagues.mlb.rawValue),
            strHomeTeam: "Cleveland Guardians", strAwayTeam: "Detroit Tigers",
            intHomeScore: "3", intAwayScore: "5", strStatus: "in", strProgress: "Bot 9th",
            lastPlay: "Kwan singled to left, Giménez to second.",
            homeLinescores: [0, 1, 0, 0, 2, 0, 0, 0], awayLinescores: [1, 0, 0, 3, 0, 0, 1, 0, 0],
            isCompleted: false, isoDate: .now.addingTimeInterval(-10000),
            homeTeamColor: "E31937", awayTeamColor: "0C2340",
            situation: situation, homeAbbreviation: "CLE", awayAbbreviation: "DET"
        )
    }

    static var nhlLive: Game {
        var situation = GameSituation(period: 3, clock: 340)
        situation.homeSkaters = 5
        situation.awaySkaters = 4
        situation.powerPlayClock = 102
        return Game(
            idEvent: "p-nhl", idLeague: String(Leagues.nhl.rawValue),
            strHomeTeam: "Vegas Golden Knights", strAwayTeam: "Edmonton Oilers",
            intHomeScore: "2", intAwayScore: "2", strStatus: "in", strProgress: "5:40 - 3rd",
            lastPlay: "Goal by Eichel (PP), assisted by Marchessault",
            homeLinescores: [1, 1, 0], awayLinescores: [0, 2, 0],
            isCompleted: false, isoDate: .now.addingTimeInterval(-6000),
            homeTeamColor: "B4975A", awayTeamColor: "041E42",
            situation: situation, homeAbbreviation: "VGK", awayAbbreviation: "EDM"
        )
    }

    static var soccerLive: Game {
        let extras = ScoreboardExtras(soccerDetails: [
            MatchIncident(kind: .goal, clock: "12'", athlete: "B. Saka", side: .home),
            MatchIncident(kind: .yellowCard, clock: "34'", athlete: "Rodri", side: .away),
            MatchIncident(kind: .goal, clock: "45'+2'", athlete: "E. Haaland", side: .away),
            MatchIncident(kind: .penaltyGoal, clock: "67'", athlete: "M. Ødegaard", side: .home),
            MatchIncident(kind: .redCard, clock: "78'", athlete: "K. Walker", side: .away),
        ])
        return Game(
            idEvent: "p-soc", idLeague: String(Leagues.English_Premier_League.rawValue),
            strHomeTeam: "Arsenal", strAwayTeam: "Manchester City",
            intHomeScore: "2", intAwayScore: "1", strStatus: "in", strProgress: "81'",
            isCompleted: false, isoDate: .now.addingTimeInterval(-5000),
            homeTeamColor: "EF0107", awayTeamColor: "6CABDD",
            scoreboardExtras: extras, homeAbbreviation: "ARS", awayAbbreviation: "MCI"
        )
    }

    static var upcoming: Game {
        Game(
            idEvent: "p-up", idLeague: String(Leagues.nba.rawValue),
            strHomeTeam: "Denver Nuggets", strAwayTeam: "Golden State Warriors",
            strStatus: "NS", isCompleted: false, isoDate: .now.addingTimeInterval(3 * 3600),
            venueName: "Ball Arena", homeTeamColor: "0E2240", awayTeamColor: "1D428A",
            homeRecord: "22-9", awayRecord: "18-13", homeAbbreviation: "DEN", awayAbbreviation: "GS"
        )
    }

    static var golfLive: Game {
        Game(
            idEvent: "p-golf", idLeague: "4425", strHomeTeam: "The Masters", strAwayTeam: "Scottie Scheffler",
            strStatus: "in", strProgress: "Round 3", isCompleted: false, isoDate: .now.addingTimeInterval(-7200),
            leaderboardEntries: [
                LeaderboardEntry(name: "Scottie Scheffler", score: "-12", position: 1, thruHole: "14"),
                LeaderboardEntry(name: "Rory McIlroy", score: "-10", position: 2, thruHole: "15"),
                LeaderboardEntry(name: "Ludvig Åberg", score: "-9", position: 3, thruHole: "F"),
                LeaderboardEntry(name: "Xander Schauffele", score: "-8", position: 4, thruHole: "16"),
                LeaderboardEntry(name: "Hideki Matsuyama", score: "-7", position: 5, thruHole: "12"),
            ]
        )
    }

    static var tennisLive: Game {
        Game(
            idEvent: "p-tennis", idLeague: "4464", strHomeTeam: "Carlos Alcaraz", strAwayTeam: "Jannik Sinner",
            intHomeScore: "1", intAwayScore: "1", strStatus: "in", strProgress: "3rd Set",
            homeLinescores: [6, 4, 3], awayLinescores: [4, 6, 2], isCompleted: false,
            isoDate: .now.addingTimeInterval(-5400), tournamentName: "Australian Open"
        )
    }

    static var raceLive: Game {
        Game(
            idEvent: "p-race", idLeague: "4370", strHomeTeam: "Australian Grand Prix", strAwayTeam: "",
            strStatus: "in", strProgress: "Lap 34/58", isCompleted: false, isoDate: .now.addingTimeInterval(-2900),
            leaderboardEntries: [
                LeaderboardEntry(name: "Max Verstappen", score: "1", position: 1, constructor: "Red Bull"),
                LeaderboardEntry(name: "Lando Norris", score: "2", position: 2, constructor: "McLaren", gap: "+2.4"),
                LeaderboardEntry(name: "Charles Leclerc", score: "3", position: 3, constructor: "Ferrari", gap: "+7.9"),
                LeaderboardEntry(name: "Oscar Piastri", score: "4", position: 4, constructor: "McLaren", gap: "+11.2"),
                LeaderboardEntry(name: "Lewis Hamilton", score: "5", position: 5, constructor: "Ferrari", gap: "+15.0"),
            ]
        )
    }
}
