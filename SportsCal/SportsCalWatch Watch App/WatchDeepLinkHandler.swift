//
//  WatchDeepLinkHandler.swift
//  SportsCalWatch Watch App
//
//  Opens the game a complication tap names (`WatchDeepLink`) over whatever tab is up.
//  A link that arrives before the schedule has loaded waits for it. Kept as one
//  modifier so the app root only gains `.watchDeepLinks()`.
//

import SwiftUI
import SportsCalModel

private struct WatchDeepLinkHandler: ViewModifier {
    @Environment(WatchViewModel.self) private var viewModel
    @State private var pending: WatchDeepLink.Target?
    @State private var linkedGame: Game?

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                guard let target = WatchDeepLink.target(from: url) else { return }
                WatchTelemetry.complicationFamily(from: url).map(WatchTelemetry.complicationTapped)
                pending = target
                resolve()
            }
            .task {
                // Screenshot runs: `-watch.screenshotGame <id>` opens like a complication tap.
                guard let id = WatchScreenshotMode.gameID else { return }
                pending = WatchDeepLink.Target(id: id, fixture: nil)
                resolve()
            }
            .onChange(of: viewModel.games) { resolve() }
            .onChange(of: viewModel.liveGames) { resolve() }
            .sheet(item: $linkedGame) { game in
                NavigationStack {
                    WatchGameDetailRouter(game: game, teams: viewModel.teams)
                }
            }
    }

    private func resolve() {
        guard let target = pending,
              let game = WatchDeepLink.game(for: target, live: viewModel.liveGames, schedule: viewModel.games) else { return }
        pending = nil
        linkedGame = game
    }
}

extension View {
    /// Opens complication deep links (`scoreline://game/<id>?…`) as a game detail sheet.
    func watchDeepLinks() -> some View {
        modifier(WatchDeepLinkHandler())
    }
}
