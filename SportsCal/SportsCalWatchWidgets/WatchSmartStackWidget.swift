//
//  WatchSmartStackWidget.swift
//  SportsCalWatchWidgets
//
//  Surfaces the next favorite game in the Smart Stack on its own (watchOS 26
//  `RelevanceConfiguration`): from 45 minutes before kickoff until shortly after it
//  should be over. Nobody adds this widget; the system shows one card per relevant
//  game, configured by `WatchRelevantGameIntent`, while its date context holds.
//  The live score follows the same Pro rule as the team complication.
//

import AppIntents
import SwiftUI
import WidgetKit
import RelevanceKit
import SportsCalModel

// MARK: - Configuration

/// Names one game. Carries the fixture too, so the card still finds the game when the
/// schedule holds it under another id, and can draw a matchup before any fetch.
struct WatchRelevantGameIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Favorite Game"
    static var description: IntentDescription = "A favorite team's game"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Game") var gameID: String?
    @Parameter(title: "Home") var home: String?
    @Parameter(title: "Away") var away: String?
    @Parameter(title: "League") var league: String?
    @Parameter(title: "Kickoff") var kickoff: Date?

    init() {}

    init(game: Game) {
        gameID = game.id
        home = game.strHomeTeam
        away = game.strAwayTeam
        league = game.idLeague
        kickoff = game.standardDate
    }

    var target: WatchDeepLink.Target? {
        guard let gameID else { return nil }
        let fixture = home.flatMap { home in away.map { GameLinkFixture(home: home, away: $0, league: league, kickoff: kickoff) } }
        return WatchDeepLink.Target(id: gameID, fixture: fixture)
    }

    /// A schedule-less stand-in built from the configuration alone.
    var shellGame: Game? {
        guard let home, let away else { return nil }
        return Game(idEvent: gameID, idLeague: league, strHomeTeam: home, strAwayTeam: away,
                    strTimestamp: kickoff?.ISO8601Format(), isoDate: kickoff)
    }
}

// MARK: - Entry & provider

struct WatchSmartStackEntry: RelevanceEntry, @unchecked Sendable {
    var date = Date()
    var game: Game?
    var teams: [Team] = []
    var isPro = false
    var focusNames: Set<String> = []

    var model: ComplicationGameModel? {
        guard let game else { return nil }
        let phase = WatchComplicationLogic.phase(of: game, at: date)
        return ComplicationGameModel(game: game, teams: teams, phase: phase, now: date) { [focusNames] in
            focusNames.contains($0.lowercased())
        }
    }
}

struct WatchSmartStackProvider: RelevanceEntriesProvider {
    static let kind = "SportsCalWatchSmartStack"

    func relevance() async -> WidgetRelevance<WatchRelevantGameIntent> {
        let (lookup, favorites) = await WatchComplicationData.favoriteGames()
        let now = Date()
        let games = WatchComplicationLogic.smartStackGames(lookup.games, isFavorite: { WatchComplicationData.isFavorite($0, in: favorites) }, now: now)
        let attributes = games.compactMap { game -> WidgetRelevanceAttribute<WatchRelevantGameIntent>? in
            guard let interval = WatchComplicationLogic.smartStackInterval(for: game, now: now) else { return nil }
            return WidgetRelevanceAttribute(configuration: WatchRelevantGameIntent(game: game),
                                            context: .date(interval: interval, kind: .scheduled))
        }
        return WidgetRelevance(attributes)
    }

    func entry(configuration: WatchRelevantGameIntent, context: Context) async throws -> WatchSmartStackEntry {
        if context.isPreview { return WatchSmartStackSamples.upcoming }
        let (lookup, favorites) = await WatchComplicationData.favoriteGames()
        let game = configuration.target.flatMap { WatchDeepLink.game(for: $0, live: [], schedule: lookup.games) }
            ?? configuration.shellGame
        let focus = Set([game?.strHomeTeam, game?.strAwayTeam].compactMap { $0 }
            .filter { WatchComplicationData.isFavorite($0, in: favorites) }
            .map { $0.lowercased() })
        return WatchSmartStackEntry(game: game, teams: lookup.teams, isPro: WatchProStatus.isPro(), focusNames: focus)
    }

    func placeholder(context: Context) -> WatchSmartStackEntry {
        WatchSmartStackSamples.upcoming
    }
}

// MARK: - Widget

struct WatchSmartStackWidget: Widget {
    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: WatchSmartStackProvider.kind, provider: WatchSmartStackProvider()) { entry in
            ComplicationGameView(model: entry.model, liveDetail: entry.isPro)
        }
        .configurationDisplayName("Favorite Games")
        .description("Your teams' games, in the Smart Stack around kickoff.")
    }
}

// MARK: - Samples & previews

enum WatchSmartStackSamples {
    static func entry(_ game: Game, pro: Bool = true) -> WatchSmartStackEntry {
        WatchSmartStackEntry(game: game, teams: WatchTeamSamples.teams, isPro: pro, focusNames: ["boston celtics"])
    }

    static var upcoming: WatchSmartStackEntry { entry(WatchTeamSamples.game(hoursFromNow: 0.5)) }
    static var live: WatchSmartStackEntry {
        entry(WatchTeamSamples.game(hoursFromNow: -1, homeScore: "88", awayScore: "91", status: "in", progress: "Q3 0:42"))
    }
    static var liveFree: WatchSmartStackEntry {
        entry(WatchTeamSamples.game(hoursFromNow: -1, homeScore: "88", awayScore: "91", status: "in", progress: "Q3 0:42"), pro: false)
    }
}

#Preview("Smart Stack", widget: { WatchSmartStackWidget() }, relevanceEntries: {
    WatchSmartStackSamples.upcoming
    WatchSmartStackSamples.live
    WatchSmartStackSamples.liveFree
})
