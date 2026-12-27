//
//  WatchDeepLink.swift
//  SportsCalWatch Watch App (also compiled into SportsCalWatchWidgetsExtension)
//
//  The link a complication opens: `scoreline://game/<id>?home=…&away=…&league=…&t=<unix>`,
//  the same format the iPhone's widgets and Live Activities use (`AppLink`). The fixture
//  query finds the game when the watch holds it under its other id (ESPN live id vs.
//  TheSportsDB schedule id).
//

import Foundation
import SportsCalModel

enum WatchDeepLink {
    struct Target: Equatable {
        let id: String
        let fixture: GameLinkFixture?
    }

    /// A game's link. Games without an `idEvent` use their synthetic `Game.id`; the
    /// fixture still finds them.
    static func url(for game: Game) -> URL? {
        AppLink.gameURL(id: game.id, fixture: GameLinkFixture(game))
    }

    /// The game a link names, or nil for any other link.
    static func target(from url: URL) -> Target? {
        guard case .game(let id, let fixture) = AppLink.parse(url) else { return nil }
        return Target(id: id, fixture: fixture)
    }

    /// The watch's copy of the linked game: an exact id first (live, then schedule), then
    /// the same teams nearest the expected start.
    static func game(for target: Target, live: [Game], schedule: [Game], now: Date = Date()) -> Game? {
        if let exact = live.first(where: { $0.id == target.id }) ?? schedule.first(where: { $0.id == target.id }) {
            return exact
        }
        return GameLinkResolver.game(id: target.id, fixture: target.fixture, live: live, schedule: schedule, now: now)
    }
}
