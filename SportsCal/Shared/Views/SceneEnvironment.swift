//
//  SceneEnvironment.swift
//  SportsCal
//
//  Per-window plumbing. The app supports multiple scenes (iPad, Mac, and iPhone
//  Duo Split View), so anything that used to assume "the one window" lives here:
//  scene-local actions, and guards for work that should run once per launch.
//

import SwiftUI
import SportsCalModel

// MARK: - Scene-local paywall

/// Presents the paywall in the window the request came from. Deeply nested views
/// (the native ad card) call this instead of posting a notification, which every
/// open window would answer with its own paywall.
struct RequestPaywallAction {
    var action: () -> Void = {}
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var requestPaywall = RequestPaywallAction()
}

// MARK: - Once per launch

/// Work that belongs to the app launch rather than to each window: the launch
/// counter, What's New, onboarding and the rating prompt. A second window (Split
/// View, a popped-out game) must not repeat it.
@MainActor
enum LaunchOnce {
    private static var done: Set<String> = []

    /// Runs `body` the first time `key` is seen this process; later calls no-op.
    static func run(_ key: String, _ body: () -> Void) {
        guard done.insert(key).inserted else { return }
        body()
    }
}

// MARK: - App-wide events

/// App-wide notifications (a tapped push, a Spotlight hand-off) reach every open
/// window. The first window to claim an event handles it; the rest ignore it.
@MainActor
enum SceneEventClaim {
    private static var claimed: Set<String> = []

    /// True for exactly one caller per `token`.
    static func claim(_ token: String) -> Bool {
        claimed.insert(token).inserted
    }
}

/// A tapped game notification, kept until a window takes it. On a cold launch the
/// tap arrives before any window subscribes to `.openGameFromNotification`, and a
/// posted notification nobody hears is gone; the first window to appear picks
/// this up instead.
@MainActor
enum PendingGameOpen {
    struct Request {
        let eventID: String
        let fixture: GameLinkFixture?
        let token: String
        let at: Date
    }

    private(set) static var request: Request?

    static func set(_ request: Request) { self.request = request }

    /// The waiting request, if it's recent (a stale one would yank a later launch
    /// to an old game). Taking it clears it.
    static func take(now: Date = Date()) -> Request? {
        defer { request = nil }
        guard let request, now.timeIntervalSince(request.at) < 60 else { return nil }
        return request
    }
}

extension GameViewModel {
    /// The game a link, notification or Live Activity names: by id in the live feed
    /// or the schedule, else by its fixture (the same game under its other id).
    func game(forEventID id: String, fixture: GameLinkFixture?) -> Game? {
        GameLinkResolver.game(id: id, fixture: fixture, live: allLiveEvents, schedule: totalGames ?? [])
    }

    /// The game a notification, Spotlight result or link names. Alerts sent from
    /// live data carry the ESPN id, which only the live copy shares; schedule rows
    /// for TheSportsDB leagues carry TheSportsDB ids.
    func game(forEventID id: String) -> Game? {
        allLiveEvents.first { $0.id == id }
            ?? totalGames?.first { $0.idEvent == id }
    }

    /// Fetches a game older than the schedule's two weeks of results (a link or an old
    /// notification) into `totalGames`, when nothing loaded has it.
    @MainActor
    func loadHistoricalGame(eventID id: String) async {
        guard totalGames != nil, game(forEventID: id) == nil else { return }
        await loadHistory(ScheduleHistoryRequest(keys: LiveScore.WireKey.allCases, event: id))
    }
}
