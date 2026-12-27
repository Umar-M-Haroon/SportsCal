//
//  SportsCalWatchWidgets.swift
//  SportsCalWatchWidgets
//
//  Watch-specific widget definition and entry view router.
//  Reuses Provider, SimpleEntry, and SportsWidgetIntent from the shared
//  SportsWidget/ files (included via Xcode target membership).
//

import WidgetKit
import SwiftUI
import SportsCalModel

// MARK: - Watch Entry View Router

/// Renders the schedule complication through the shared complication layouts. The
/// entry holds up to six of the day's games; the face has room for one, so it shows
/// the most interesting: a followed team's live game, any live game, a followed team's
/// next game, then the next game.
struct WatchWidgetEntryView: View {
    var entry: Provider.Entry

    var body: some View {
        ComplicationGameView(
            model: Self.featured(in: entry),
            empty: ComplicationEmptyState(symbol: "sportscourt", title: String(localized: "No games today"),
                                          detail: String(localized: "Upcoming games show here"))
        )
    }

    static func featured(in entry: Provider.Entry) -> ComplicationGameModel? {
        guard let games = entry.game, !games.isEmpty else { return nil }
        let favorites = WatchComplicationData.favorites()
        let phased = games.map { (game: $0, phase: WatchComplicationLogic.phase(of: $0, at: entry.date)) }
        let isFavorite: (Game) -> Bool = { WatchComplicationData.isFavorite($0, in: favorites) }
        let pick = phased.first { $0.phase.isInProgress && isFavorite($0.game) }
            ?? phased.first { $0.phase.isInProgress }
            ?? phased.first { $0.phase == .upcoming && isFavorite($0.game) }
            ?? phased.first { $0.phase == .upcoming }
            ?? phased.last
        guard let pick else { return nil }
        return ComplicationGameModel(game: pick.game, teams: entry.teams, phase: pick.phase, now: entry.date) { name in
            WatchComplicationData.isFavorite(name, in: favorites)
        }
    }
}

// MARK: - Watch Widget

struct SportsCalWatchWidget: Widget {
    let kind: String = "SportsCalWatchWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SportsWidgetIntent.self,
            provider: Provider()
        ) { entry in
            WatchWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Games")
        .description("Today's games for a sport, live scores included")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
            // No `.accessoryExtraLarge` family exists in the watchOS SDK, so
            // `SportsWidgetExtraLargeView` stays unused until one does.
        ])
        .contentMarginsDisabled()
    }
}
