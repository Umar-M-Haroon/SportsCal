//
//  WatchGameDetailRouter.swift
//  SportsCalWatch
//
//  Routes to the correct detail view based on sport type.
//

import SwiftUI
import SportsCalModel
import WatchKit

struct WatchGameDetailRouter: View {
    let game: Game
    let teams: [Team]
    @Environment(WatchViewModel.self) private var viewModel

    var body: some View {
        content.onAppear { WatchTelemetry.gameOpened(game) }
    }

    @ViewBuilder
    private var content: some View {
        // Individual sports follow the view model's fresher copy, like the team screen.
        let current = viewModel.current(game)
        if game.isRace {
            WatchRaceDetailView(game: current).watchRefreshButton(for: current)
        } else if game.sportType == .tennis && game.homeLinescores != nil {
            WatchTennisDetailView(game: current).watchRefreshButton(for: current)
        } else if game.isIndividualSport {
            WatchTournamentDetailView(game: current).watchRefreshButton(for: current)
        } else {
            WatchGameDetailView(game: game, teams: teams)
        }
    }
}

extension View {
    /// The detail screens' refresh button, also on double tap (Series 9 / Ultra 2 and
    /// later): the live feed while the event is on, else the schedule.
    func watchRefreshButton(for game: Game) -> some View {
        modifier(WatchRefreshButton(game: game))
    }
}

private struct WatchRefreshButton: ViewModifier {
    let game: Game
    @Environment(WatchViewModel.self) private var viewModel
    @State private var isRefreshing = false

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        isRefreshing = true
                        WKInterfaceDevice.current().play(.click)
                        if WatchIndividualPhase.isLive(game) {
                            await viewModel.fetchLiveScores()
                        } else {
                            await viewModel.fetchSchedule()
                        }
                        isRefreshing = false
                    }
                } label: {
                    if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .accessibilityLabel(Text("Refresh"))
                .handGestureShortcut(.primaryAction)
                .disabled(isRefreshing)
            }
        }
    }
}
