//
//  WatchTeamComplication.swift
//  SportsCalWatchWidgets
//
//  "Team" complication: one team's next game (opponent, time) and, while it's on, the
//  score and clock. Leaving the team unset follows every favorite team (the next game
//  any of them plays). The score and clock are Pro (`WatchProStatus`); the next-game
//  info, and the fact that a game is live, are free.
//
//  watchOS face editing offers configurations from `recommendations()` — one per
//  favorite team (synced from the iPhone), then teams the extension has seen.
//

import AppIntents
import SwiftUI
import WidgetKit
import SportsCalModel

// MARK: - Team entity

/// Identified by TheSportsDB team ID, so a configured complication survives renames.
struct WatchTeamEntity: AppEntity, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Team"
    static var defaultQuery = WatchTeamQuery()

    var id: String
    var name: String
    var shortName: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(id: String, name: String, shortName: String? = nil) {
        self.id = id
        self.name = name
        self.shortName = shortName
    }

    init(_ known: KnownTeam) {
        self.init(id: known.id, name: known.name, shortName: known.shortName)
    }

    init?(team: Team) {
        guard let id = team.idTeam, !id.isEmpty, let name = team.strTeam, !name.isEmpty else { return nil }
        self.init(id: id, name: name, shortName: team.strTeamShort)
    }

    var known: KnownTeam { KnownTeam(id: id, name: name, shortName: shortName) }
}

struct WatchTeamQuery: EntityStringQuery {
    private static let searchLimit = 40

    func entities(for identifiers: [String]) async throws -> [WatchTeamEntity] {
        let known = WatchComplicationData.knownTeams()
        return identifiers.compactMap { id in
            known.first { $0.id == id }.map(WatchTeamEntity.init)
                ?? TeamsManager.shared.team(byID: id).flatMap(WatchTeamEntity.init(team:))
        }
    }

    func entities(matching string: String) async throws -> [WatchTeamEntity] {
        let query = string.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return try await suggestedEntities() }
        if TeamsManager.shared.teams.isEmpty { await TeamsManager.shared.refresh() }
        let fromCache = TeamsManager.shared.teams.filter { team in
            team.strTeam?.localizedCaseInsensitiveContains(query) == true
                || team.strTeamShort?.localizedCaseInsensitiveContains(query) == true
                || team.strAlternate?.localizedCaseInsensitiveContains(query) == true
        }.compactMap(WatchTeamEntity.init(team:))
        let fromKnown = WatchComplicationData.knownTeams()
            .filter { $0.name.localizedCaseInsensitiveContains(query) || ($0.shortName?.localizedCaseInsensitiveContains(query) ?? false) }
            .map(WatchTeamEntity.init)
        return Self.unique(fromKnown + fromCache.sorted { $0.name < $1.name }).prefix(Self.searchLimit).map { $0 }
    }

    /// Favorites first, then teams the extension has seen in the schedule.
    func suggestedEntities() async throws -> [WatchTeamEntity] {
        WatchTeamProvider.candidateTeams().map(WatchTeamEntity.init)
    }

    static func unique(_ entities: [WatchTeamEntity]) -> [WatchTeamEntity] {
        var seen = Set<String>()
        return entities.filter { seen.insert($0.id).inserted }
    }
}

// MARK: - Intent

struct WatchTeamIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Team"
    static var description: IntentDescription = "Follow a team's next game and live score"

    /// Unset follows every favorite team.
    @Parameter(title: "Team")
    var team: WatchTeamEntity?

    init() {}

    init(team: WatchTeamEntity?) {
        self.team = team
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Follow \(\.$team)")
    }
}

// MARK: - Entry

struct WatchTeamEntry: TimelineEntry {
    let date: Date
    var team: WatchTeamEntity?
    var game: Game?
    var phase: ComplicationPhase?
    var teams: [Team] = []
    var isPro: Bool = false
    var loadFailed = false
    var relevance: TimelineEntryRelevance?
    /// Lowercased names that count as the focus team (name + aliases), or every
    /// favorite in "all favorites" mode.
    var focusNames: Set<String> = []

    var model: ComplicationGameModel? {
        guard let game, let phase else { return nil }
        return ComplicationGameModel(game: game, teams: teams, phase: phase, now: date) { [focusNames] name in
            focusNames.contains(name.lowercased())
        }
    }
}

// MARK: - Provider

struct WatchTeamProvider: AppIntentTimelineProvider {
    static let kind = "SportsCalWatchTeamWidget"
    private static let refreshInterval: TimeInterval = 60 * 60
    private static let liveRefreshInterval: TimeInterval = 10 * 60
    private static let retryInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> WatchTeamEntry {
        WatchTeamSamples.upcoming
    }

    func snapshot(for configuration: WatchTeamIntent, in context: Context) async -> WatchTeamEntry {
        if context.isPreview && configuration.team == nil && WatchComplicationData.favorites().isEmpty {
            return WatchTeamSamples.upcoming
        }
        let load = await Self.load(configuration.team)
        return Self.entry(at: Date(), team: configuration.team, load: load)
    }

    func timeline(for configuration: WatchTeamIntent, in context: Context) async -> Timeline<WatchTeamEntry> {
        let now = Date()
        let load = await Self.load(configuration.team)
        // One entry per phase change so the face flips to live at kickoff (and the
        // Smart Stack sees the relevance bump) without spending a reload.
        let dates = [now] + WatchComplicationLogic.transitionDates(for: load.lookup.games, after: now)
        let entries = dates.map { Self.entry(at: $0, team: configuration.team, load: load) }

        let inProgress = entries.first?.phase?.isInProgress == true
        let wait = load.lookup.failed ? Self.retryInterval : (inProgress ? Self.liveRefreshInterval : Self.refreshInterval)
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(wait)))
    }

    func recommendations() -> [AppIntentRecommendation<WatchTeamIntent>] {
        let teams = Self.candidateTeams().prefix(12)
        WatchComplicationData.remember(Array(teams))
        return [AppIntentRecommendation(intent: WatchTeamIntent(team: nil), description: "Favorite Teams")]
            + teams.map { AppIntentRecommendation(intent: WatchTeamIntent(team: WatchTeamEntity($0)), description: "\($0.name)") }
    }

    /// Smart Stack hints for the team complications the user has placed: from shortly
    /// before each configured team's next game until it ends.
    func relevance() async -> WidgetRelevance<WatchTeamIntent> {
        let configurations = (try? await WidgetCenter.shared.currentConfigurations()) ?? []
        let intents = configurations
            .filter { $0.kind == Self.kind }
            .compactMap { $0.widgetConfigurationIntent(of: WatchTeamIntent.self) }
        var attributes: [WidgetRelevanceAttribute<WatchTeamIntent>] = []
        var seen = Set<String>()
        for intent in intents where seen.insert(intent.team?.id ?? "*").inserted {
            let load = await Self.load(intent.team)
            let now = Date()
            for game in load.lookup.games {
                guard let interval = WatchComplicationLogic.smartStackInterval(for: game, now: now),
                      interval.start < now.addingTimeInterval(WatchComplicationLogic.lookahead) else { continue }
                attributes.append(WidgetRelevanceAttribute(configuration: intent, context: .date(interval: interval, kind: .scheduled)))
            }
        }
        return WidgetRelevance(attributes)
    }

    // MARK: Data

    struct Load {
        var lookup: WatchComplicationData.Lookup
        var focusNames: Set<String>
    }

    /// Favorites first (as the phone synced them), then teams seen in fetched schedules.
    static func candidateTeams() -> [KnownTeam] {
        let favorites = WatchComplicationData.favorites()
        let known = WatchComplicationData.knownTeams()
        let manager = TeamsManager.shared
        let favoriteTeams: [KnownTeam] = WatchComplicationData.favoriteNames(favorites).compactMap { name in
            if let hit = known.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return hit }
            if let team = manager.team(byNameOrAlias: name), let entity = WatchTeamEntity(team: team) { return entity.known }
            return nil
        }
        var seen = Set<String>()
        return (favoriteTeams + known).filter { seen.insert($0.id).inserted }
    }

    static func load(_ team: WatchTeamEntity?) async -> Load {
        guard let team else {
            let (lookup, favorites) = await WatchComplicationData.favoriteGames()
            let names = Set(lookup.games.flatMap { [$0.strHomeTeam, $0.strAwayTeam] }
                .filter { WatchComplicationData.isFavorite($0, in: favorites) }
                .map { $0.lowercased() })
            return Load(lookup: lookup, focusNames: names)
        }
        let names = Self.names(for: team)
        var lookup = await WatchComplicationData.games(involving: names)
        let focus = Set(names.map { $0.lowercased() })
        lookup.games = lookup.games.filter { game in
            WatchComplicationLogic.involves(game) { refers($0, to: team, names: focus) }
        }
        let focusNames = focus.union(lookup.games.flatMap { [$0.strHomeTeam, $0.strAwayTeam] }
            .filter { refers($0, to: team, names: focus) }
            .map { $0.lowercased() })
        return Load(lookup: lookup, focusNames: focusNames)
    }

    /// The team's name plus its aliases from the teams cache.
    static func names(for team: WatchTeamEntity) -> [String] {
        let aliases = TeamsManager.shared.team(byID: team.id)?.strAlternate?
            .components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        var seen = Set<String>()
        return ([team.name] + aliases).filter { seen.insert($0.lowercased()).inserted }
    }

    static func refers(_ name: String, to team: WatchTeamEntity, names: Set<String>) -> Bool {
        names.contains(name.lowercased()) || TeamsManager.shared.teamID(forName: name) == team.id
    }

    static func entry(at date: Date, team: WatchTeamEntity?, load: Load) -> WatchTeamEntry {
        let picked = WatchComplicationLogic.pick(load.lookup.games, at: date)
        let relevance = WatchComplicationLogic.relevance(for: picked?.game, phase: picked?.phase, at: date)
        return WatchTeamEntry(
            date: date,
            team: team,
            game: picked?.game,
            phase: picked?.phase,
            teams: load.lookup.teams,
            isPro: WatchProStatus.isPro(),
            loadFailed: load.lookup.failed && picked == nil,
            relevance: TimelineEntryRelevance(score: relevance.score, duration: relevance.duration),
            focusNames: load.focusNames
        )
    }
}

// MARK: - View

struct WatchTeamEntryView: View {
    var entry: WatchTeamEntry

    var body: some View {
        ComplicationGameView(model: entry.model, liveDetail: entry.isPro, empty: empty)
    }

    private var empty: ComplicationEmptyState {
        if entry.loadFailed {
            return ComplicationEmptyState(symbol: "exclamationmark.icloud", title: String(localized: "Can't update"),
                                          detail: String(localized: "Open Scoreline to refresh"))
        }
        guard let team = entry.team else {
            return ComplicationEmptyState(symbol: "star", title: String(localized: "No games"),
                                          detail: String(localized: "Favorite teams have no games soon"))
        }
        return ComplicationEmptyState(symbol: "calendar", title: team.shortName ?? team.name,
                                      detail: String(localized: "No upcoming games"))
    }
}

// MARK: - Widget

struct WatchTeamWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WatchTeamProvider.kind, intent: WatchTeamIntent.self, provider: WatchTeamProvider()) { entry in
            WatchTeamEntryView(entry: entry)
        }
        .configurationDisplayName("Team")
        .description("A team's next game, and its live score with Pro.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

// MARK: - Samples & previews

enum WatchTeamSamples {
    static let team = WatchTeamEntity(id: "134860", name: "Boston Celtics", shortName: "BOS")
    static let teams = [
        Team(idTeam: "134860", strTeam: "Boston Celtics", strTeamShort: "BOS"),
        Team(idTeam: "134867", strTeam: "Los Angeles Lakers", strTeamShort: "LAL"),
    ]

    static func game(hoursFromNow: Double, homeScore: String? = nil, awayScore: String? = nil,
                     status: String? = nil, progress: String? = nil, completed: Bool = false) -> Game {
        let kickoff = Date().addingTimeInterval(hoursFromNow * 3600)
        return Game(idEvent: "sample-1", idLeague: "4387", strLeague: "NBA", idHomeTeam: "134867", idAwayTeam: "134860",
                    strHomeTeam: "Los Angeles Lakers", strAwayTeam: "Boston Celtics",
                    intHomeScore: homeScore, intAwayScore: awayScore, strStatus: status, strProgress: progress,
                    strTimestamp: kickoff.ISO8601Format(), isCompleted: completed, isoDate: kickoff,
                    homeTeamColor: "552583", awayTeamColor: "007A33")
    }

    static func entry(_ game: Game?, phase: ComplicationPhase?, pro: Bool = true, team: WatchTeamEntity? = team) -> WatchTeamEntry {
        WatchTeamEntry(date: Date(), team: team, game: game, phase: phase, teams: teams, isPro: pro,
                       focusNames: ["boston celtics"])
    }

    static var upcoming: WatchTeamEntry { entry(game(hoursFromNow: 3), phase: .upcoming) }
    static var live: WatchTeamEntry {
        entry(game(hoursFromNow: -1.2, homeScore: "98", awayScore: "102", status: "in", progress: "Q4 2:10"), phase: .live)
    }
    static var liveFree: WatchTeamEntry {
        entry(game(hoursFromNow: -1.2, homeScore: "98", awayScore: "102", status: "in", progress: "Q4 2:10"), phase: .live, pro: false)
    }
    static var final: WatchTeamEntry {
        entry(game(hoursFromNow: -3, homeScore: "110", awayScore: "114", status: "post", progress: "Final", completed: true), phase: .final)
    }
    static var none: WatchTeamEntry { entry(nil, phase: nil) }
}

#Preview("Team · Rectangular", as: .accessoryRectangular) {
    WatchTeamWidget()
} timeline: {
    WatchTeamSamples.upcoming
    WatchTeamSamples.live
    WatchTeamSamples.liveFree
    WatchTeamSamples.final
    WatchTeamSamples.none
}

#Preview("Team · Circular", as: .accessoryCircular) {
    WatchTeamWidget()
} timeline: {
    WatchTeamSamples.upcoming
    WatchTeamSamples.live
    WatchTeamSamples.liveFree
    WatchTeamSamples.final
    WatchTeamSamples.none
}

#Preview("Team · Inline", as: .accessoryInline) {
    WatchTeamWidget()
} timeline: {
    WatchTeamSamples.upcoming
    WatchTeamSamples.live
    WatchTeamSamples.liveFree
    WatchTeamSamples.final
    WatchTeamSamples.none
}

#Preview("Team · Corner", as: .accessoryCorner) {
    WatchTeamWidget()
} timeline: {
    WatchTeamSamples.upcoming
    WatchTeamSamples.live
    WatchTeamSamples.liveFree
    WatchTeamSamples.final
    WatchTeamSamples.none
}
