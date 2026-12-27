//
//  TodayView.swift
//  SportsCalWatch
//
//  Today's schedule: favorites first, then grouped by sport.
//

import SwiftUI
import SportsCalModel

struct TodayView: View {
    @Environment(WatchViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            List {
                let today = viewModel.todayGames
                let favGames = today.filter { viewModel.isFavorite($0) }
                let otherGames = today.filter { !viewModel.isFavorite($0) }

                if today.isEmpty {
                    WatchListEmptyState(state: viewModel.emptyState(whenLoaded: .quietDay))
                        .listRowBackground(Color.clear)
                }

                // Double tap opens the top row: a live game first, else the first one listed.
                let topID = (today.first { viewModel.isLiveGame($0) && viewModel.isFavorite($0) }
                    ?? today.first { viewModel.isLiveGame($0) } ?? favGames.first ?? otherGames.first)?.id

                if !favGames.isEmpty {
                    Section("Favorites") {
                        ForEach(favGames, id: \.id) { game in
                            WatchGameRowRouter(game: game, teams: viewModel.teams, isFavorite: true)
                                .handGestureShortcut(.primaryAction, isEnabled: game.id == topID)
                        }
                    }
                }

                // Group remaining by sport
                let grouped = Dictionary(grouping: otherGames, by: { $0.sportType ?? .basketball })
                let sortedSports = grouped.keys.sorted { $0.rawValue < $1.rawValue }

                ForEach(sortedSports, id: \.self) { sport in
                    if let games = grouped[sport] {
                        Section(sport.watchName) {
                            ForEach(games, id: \.id) { game in
                                WatchGameRowRouter(game: game, teams: viewModel.teams, isFavorite: false)
                                    .handGestureShortcut(.primaryAction, isEnabled: game.id == topID)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Today")
            .navigationDestination(for: Game.self) { game in
                WatchGameDetailRouter(game: game, teams: viewModel.teams)
            }
        }
    }
}
