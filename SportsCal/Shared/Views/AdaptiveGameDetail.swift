//
//  AdaptiveGameDetail.swift
//  SportsCal (iOS)
//
//  `AdaptiveGameDetail` is the single navigation destination used by every
//  list row for a team-sport game: cricket gets its innings view, everything
//  else the Classic `GameDetailView`. Individual-sport / race detail views
//  keep their dedicated pages (those call sites route to `RaceDetailView` /
//  `TournamentDetailView` / `TennisMatchDetailView` directly).
//

import SwiftUI
import SportsCalModel

/// One destination for every NavigationLink that pushes a team-sport detail view.
struct AdaptiveGameDetail: View {
    let game: Game
    let homeTeam: Team
    let awayTeam: Team

    init(game: Game, homeTeam: Team, awayTeam: Team) {
        self.game = game
        self.homeTeam = homeTeam
        self.awayTeam = awayTeam
    }

    init(gwt: GameWithTeams) {
        self.game = gwt.game
        self.homeTeam = gwt.homeTeam ?? Team(strTeam: gwt.game.strHomeTeam)
        self.awayTeam = gwt.awayTeam ?? Team(strTeam: gwt.game.strAwayTeam)
    }

    var body: some View {
        Group {
            // Cricket's innings don't fit a team detail's Int scores.
            if game.isCricket {
                CricketMatchDetailView(game: game)
            } else {
                GameDetailView(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
            }
        }
        // Game details read on a few separate days make a moment to ask for a review,
        // asked at once the user is done reading (this closes, or the Mac inspector
        // moves on to another game).
        .onAppear { RatingsManager.shared.noteGameDetailOpened(eventID: game.idEvent) }
        .onChange(of: game.idEvent) { _, newID in
            RatingsManager.shared.noteGameDetailClosed()
            RatingsManager.shared.noteGameDetailOpened(eventID: newID)
        }
        .onDisappear { RatingsManager.shared.noteGameDetailClosed() }
    }
}
