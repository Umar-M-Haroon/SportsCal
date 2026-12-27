//
//  LiveNowView.swift
//  SportsCalWatch
//
//  Shows all currently live games, favorites pinned to top.
//

import SwiftUI
import SportsCalModel

struct LiveNowView: View {
    @Environment(WatchViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            List {
                let favLive = viewModel.liveGames.filter { viewModel.isFavorite($0) }
                let otherLive = viewModel.liveGames.filter { !viewModel.isFavorite($0) }

                if favLive.isEmpty && otherLive.isEmpty {
                    WatchEmptyState(
                        symbol: "dot.radiowaves.left.and.right",
                        title: String(localized: "Nothing live"),
                        detail: String(localized: "Your teams haven't tipped off yet.")
                    )
                    .listRowBackground(Color.clear)
                }

                // Double tap opens the top live game (favourites first).
                let topID = viewModel.topLiveGame?.id

                if !favLive.isEmpty {
                    Section("Favorites") {
                        ForEach(favLive, id: \.id) { game in
                            WatchGameRowRouter(game: game, teams: viewModel.teams, isFavorite: true)
                                .handGestureShortcut(.primaryAction, isEnabled: game.id == topID)
                        }
                    }
                }

                if !otherLive.isEmpty {
                    Section("Live") {
                        ForEach(otherLive, id: \.id) { game in
                            WatchGameRowRouter(game: game, teams: viewModel.teams, isFavorite: false)
                                .handGestureShortcut(.primaryAction, isEnabled: game.id == topID)
                        }
                    }
                }
            }
            .navigationTitle("Live Now")
            .navigationDestination(for: Game.self) { game in
                WatchGameDetailRouter(game: game, teams: viewModel.teams)
            }
        }
    }
}
