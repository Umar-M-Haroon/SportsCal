//
//  WatchComplicationPreviews.swift
//  SportsCalWatchWidgets
//
//  Sample games for every sport layout and state, and previews of the "Games"
//  (schedule) complication in each family. Team and Smart Stack previews live beside
//  those widgets.
//

import SwiftUI
import WidgetKit
import SportsCalModel

enum ComplicationSamples {
    static func at(_ hours: Double) -> Date { Date().addingTimeInterval(hours * 3600) }

    static let soccerLive = Game(idEvent: "s1", idLeague: "4328", strLeague: "Premier League",
                                 strHomeTeam: "Arsenal", strAwayTeam: "Chelsea",
                                 intHomeScore: "2", intAwayScore: "1", strStatus: "in", strProgress: "67'",
                                 strTimestamp: at(-1.1).ISO8601Format(), isoDate: at(-1.1),
                                 homeTeamColor: "EF0107", awayTeamColor: "034694",
                                 homeAbbreviation: "ARS", awayAbbreviation: "CHE")
    static let nbaUpcoming = WatchTeamSamples.game(hoursFromNow: 2)
    static let nbaFinal = WatchTeamSamples.game(hoursFromNow: -3, homeScore: "110", awayScore: "114",
                                                status: "post", progress: "Final", completed: true)
    static let golfLive = Game(idEvent: "g1", idLeague: "4425", strHomeTeam: "The Masters", strAwayTeam: "Scottie Scheffler",
                               strStatus: "in", strProgress: "Round 3",
                               strTimestamp: at(-2).ISO8601Format(), isoDate: at(-2),
                               leaderboardEntries: [
                                   LeaderboardEntry(name: "Scottie Scheffler", score: "-12", position: 1, thruHole: "14"),
                                   LeaderboardEntry(name: "Rory McIlroy", score: "-10", position: 2, thruHole: "15"),
                               ])
    static let tennisLive = Game(idEvent: "t1", idLeague: "4464", strHomeTeam: "Carlos Alcaraz", strAwayTeam: "Jannik Sinner",
                                 intHomeScore: "1", intAwayScore: "1", strStatus: "in", strProgress: "3rd Set",
                                 strTimestamp: at(-1.5).ISO8601Format(), homeLinescores: [6, 4, 3], awayLinescores: [4, 6, 2],
                                 isoDate: at(-1.5), tournamentName: "Australian Open")
    static let raceUpcoming = Game(idEvent: "r1", idLeague: "4370", strHomeTeam: "Australian Grand Prix", strAwayTeam: "",
                                   strTimestamp: at(26).ISO8601Format(), isoDate: at(26),
                                   sessions: [EventSession(sessionType: "qual", sessionName: "Qualifying", date: at(5).ISO8601Format()),
                                              EventSession(sessionType: "race", sessionName: "Race", date: at(26).ISO8601Format())])
    static let raceLive = Game(idEvent: "r2", idLeague: "4370", strHomeTeam: "Australian Grand Prix", strAwayTeam: "",
                               strStatus: "in", strProgress: "Lap 34/58",
                               strTimestamp: at(-0.8).ISO8601Format(), isoDate: at(-0.8),
                               leaderboardEntries: [
                                   LeaderboardEntry(name: "Max Verstappen", score: "1", position: 1),
                                   LeaderboardEntry(name: "Lando Norris", score: "2", position: 2, gap: "+2.4"),
                               ])
    static let cricketLive = Game(idEvent: "c1", idLeague: "4460", strLeague: "IPL",
                                  strHomeTeam: "Mumbai Indians", strAwayTeam: "Chennai Super Kings",
                                  intHomeScore: "144/2", intAwayScore: "187/6", strStatus: "in", strProgress: "2nd innings",
                                  strTimestamp: at(-2.5).ISO8601Format(), isoDate: at(-2.5),
                                  homeTeamColor: "004BA0", awayTeamColor: "F9CD05",
                                  homeAbbreviation: "MI", awayAbbreviation: "CSK")

    static func schedule(_ games: [Game]) -> SimpleEntry {
        SimpleEntry(date: Date(), configuration: SportsWidgetIntent(), game: games, images: nil, teams: WatchTeamSamples.teams)
    }

    /// One entry per layout/state, for stepping through in the canvas.
    static var allSchedules: [SimpleEntry] {
        [nbaUpcoming, soccerLive, nbaFinal, golfLive, tennisLive, raceUpcoming, raceLive, cricketLive]
            .map { schedule([$0]) } + [schedule([])]
    }
}

#Preview("Games · Rectangular", as: .accessoryRectangular) {
    SportsCalWatchWidget()
} timeline: {
    for entry in ComplicationSamples.allSchedules { entry }
}

#Preview("Games · Circular", as: .accessoryCircular) {
    SportsCalWatchWidget()
} timeline: {
    for entry in ComplicationSamples.allSchedules { entry }
}

#Preview("Games · Inline", as: .accessoryInline) {
    SportsCalWatchWidget()
} timeline: {
    for entry in ComplicationSamples.allSchedules { entry }
}

#Preview("Games · Corner", as: .accessoryCorner) {
    SportsCalWatchWidget()
} timeline: {
    for entry in ComplicationSamples.allSchedules { entry }
}
