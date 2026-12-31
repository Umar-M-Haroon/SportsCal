//
//  DayPage.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 2/15/26.
//

import SwiftUI
import SportsCalModel
import TipKit
#if os(iOS)
import EventKit
#endif

/// Cross-platform scope the day board can be narrowed to (driven by the macOS
/// sidebar selection; defaults to `.all` everywhere else).
enum DayScope: Hashable {
    case all
    case sport(SportType)
    case liveNow
    case favorites
    case team(String)   // team id

    var isTeam: Bool {
        if case .team = self { return true }
        return false
    }
}

extension View {
    /// Adds Mac-native affordances to a board game cell — hover lift + link
    /// cursor, drag-to-export, and an "Open in New Window" context menu. No-op
    /// on iOS.
    @ViewBuilder
    func macBoardAffordances(game: Game) -> some View {
        #if os(macOS)
        modifier(MacBoardAffordances(game: game))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct MacBoardAffordances: ViewModifier {
    let game: Game
    @Environment(\.openWindow) private var openWindow
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .pointerStyle(.link)
            // Content scrolling under a resting cursor hovers every card it passes:
            // a lift animation and a detail prefetch per card, mid-scroll. Ignore
            // hover-ins while a board scroll view moves (hover-outs still land).
            .onHover { hovering in
                if hovering, BoardScrollActivity.isScrolling { return }
                isHovered = hovering
            }
            // McMaster-style: a short dwell starts loading the game's detail, so
            // the click that usually follows opens it instantly.
            .task(id: isHovered) {
                guard isHovered else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                DetailPrefetch.warm(game)
            }
            .draggable(dragPayload)
            .contextMenu {
                Button("Open in New Window") {
                    openWindow(id: "game-detail", value: game.id)
                }
            }
    }

    private var dragPayload: String {
        var line = "\(game.strAwayTeam) @ \(game.strHomeTeam)"
        if let date = game.standardDate {
            line += " — " + date.formatted(date: .abbreviated, time: .shortened)
        }
        if let idEvent = game.idEvent,
           let url = DeepLink.url(for: .game(idEvent: idEvent)) {
            line += "\n" + url.absoluteString
        }
        return line
    }
}
#endif

struct DayPage: View {
    @Environment(GameViewModel.self) private var viewModel
    @Environment(UserDefaultStorage.self) private var storage
    @Environment(Favorites.self) private var favorites
    @Environment(EngagementTracker.self) private var engagementTracker
    @Environment(SubscriptionManager.self) private var subscriptionManager
    #if os(iOS)
    @Environment(NativeAdManager.self) private var adManager
    #if os(iOS)
    private let playoffWidgetTip = PlayoffWidgetTip()
    @State private var showsPlayoffWidgetTip = false
    #endif
    #endif
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var shouldShowSportsCalProAlert: Bool
    @Binding var spotlightGameID: String?
    /// Sidebar-driven scope (macOS). `.all` = the full multi-sport board.
    var dayScope: DayScope = .all
    @State private var selectedDate: Date = Calendar.current.startOfDay(for: Date())
    /// The holiday slate for the selected day (Christmas basketball…), when there is one.
    @State private var tentpoleSlate: TentpoleSlate?
    /// Tentpoles hidden with the banner's ×, per year ("christmas-2026").
    @AppStorage("tentpole.dismissed") private var dismissedTentpoles = ""
    @State private var sheetType: SheetType?
    @State private var collapsedSportSections: Set<SportType> = []
    /// Tennis tournament groups the user expanded or collapsed by hand, keyed by name.
    /// Unset groups fall back to expanded-for-Grand-Slams.
    @State private var tournamentExpansion: [String: Bool] = [:]
    /// Soccer competition groups the user expanded or collapsed by hand, keyed by league.
    /// Unset groups fall back to `soccerGroupStartsExpanded`.
    @State private var competitionExpansion: [Leagues: Bool] = [:]
    @State private var sportFilter: SportChipFilter = .all
    @State private var showSportPicker: Bool = false
    @State private var browseSport: SportType?
    @State private var searchString: String = ""
    @State private var searchTokens: [SearchToken] = []
    @State private var showHiddenGames: Bool = false
    /// Search matches the filters hide, shown inline for this search only (the
    /// filters themselves don't change). Reset when the search ends or the day changes.
    @State private var revealHiddenSearchMatches: Bool = false
    @State private var boardNavigationTarget: GameWithTeams?
    @State private var worldCupHubPresented = false
    @State private var worldCupBracketPresented = false
    /// Keyboard-selected board cell (macOS): ⌥↑/⌥↓ move it, Return pops it out.
    @State private var boardSelectedGameID: String?
    /// macOS board search-field presentation (⌘F / Games → Find Game…).
    @State private var boardSearchPresented: Bool = false
    #if os(macOS)
    /// Mirrors GameBoardLayout's setting so selection follows the live strip.
    @AppStorage("board.liveFirst") private var boardLiveFirst = true
    #endif
    /// The date we were on before a team's date-jump, so leaving the team scope
    /// returns there instead of stranding on the team's game day.
    @State private var dateBeforeTeamScope: Date?
    /// macOS: trailing inspector showing the selected game's rich detail.
    /// Starts hidden so the board gets the full window; clicking a game (or the
    /// toolbar button) opens it. Deliberately not persisted across launches.
    @State private var boardInspectorVisible: Bool = false
    @Environment(\.openWindow) private var openWindow
    /// Width the page is laid out in. Decides list or board on iOS, where a
    /// regular-width window can still be too narrow for two sport columns.
    @State private var layoutWidth: CGFloat = 0
    /// The game a list row pushed, so unfolding onto the board keeps it open.
    @State private var listPushedGame: GameWithTeams?
    /// The row with the selection ring, resolved once per update rather than by
    /// every row.
    @State private var highlightedRowID: String?

    // Memoization for `dayData`. A plain reference-type box held by @State keeps a
    // stable identity across renders without SwiftUI observing its mutations — so
    // writing the cache during a body read doesn't kick off another render cycle.
    @State private var dayDataCacheBox = DayDataCacheBox()

    private final class DayDataCacheBox {
        var entry: (key: DayDataKey, value: DayData)?
    }

    private struct DayDataKey: Hashable {
        let dayStart: Date
        let gameCount: Int
        let firstGameID: String?
        let lastGameID: String?
        let sportFilter: SportChipFilter
        let dayScope: DayScope
        let favoritesHash: Int
        let suggestedHash: Int
        let orderedSportsHash: Int
        let worldCupHeroActive: Bool
        /// Live merges patch scores in place without changing count or IDs.
        let contentRevision: Int
    }

    private var calendar: Calendar { Calendar.current }

    private var isToday: Bool {
        calendar.isDateInToday(selectedDate)
    }

    private var isSearchActive: Bool {
        !searchString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !searchTokens.isEmpty
    }

    private var liveGameIDs: Set<String> {
        Set(viewModel.liveEventsWithTeams.map { $0.id })
    }

    // MARK: - World Cup hero

    private static let worldCupLeagueID = String(Leagues.FIFA_World_Cup.rawValue)

    /// The World Cup hero owns today's WC matches (marquee + ticker), so the
    /// regular Live / soccer sections skip them.
    private var showWorldCupHero: Bool {
        guard WorldCupSeason.isActive, storage.shouldShowWorldCup || storage.shouldShowSoccer else { return false }
        // Lead every matchday with the hero. On today, also show it during the
        // tournament era for the next-kickoff countdown even on rest days.
        if dayGames.contains(where: { $0.game.idLeague == Self.worldCupLeagueID }) { return true }
        return isToday && WorldCupHeroCard.isActive(viewModel: viewModel)
    }

    /// IDs of today's World Cup games claimed by the hero — excluded from the
    /// regular sections to avoid showing each match twice. Empty when the hero
    /// isn't shown (so WC games surface normally on other days / when disabled).
    private var heroClaimedWorldCupIDs: Set<String> {
        guard showWorldCupHero else { return [] }
        return Set(dayGames.filter { $0.game.idLeague == Self.worldCupLeagueID }.map(\.id))
    }

    private var suggestedSearchTokens: [SearchToken] {
        SearchToken.suggestions(
            for: searchString,
            currentTokens: searchTokens,
            enabledSports: storage.enabledSports,
            favoriteTeams: favorites.teams,
            hasLiveEvents: !viewModel.liveEventsWithTeams.isEmpty
        )
    }

    // MARK: - Consolidated day data (computed once, derived multiple times)

    /// All data derived from `dayGames` in a single pass to avoid recomputing per access.
    private struct DayData {
        let allGames: [GameWithTeams]
        let filteredFavorites: [GameWithTeams]
        let suggestedGames: [GameWithTeams]
        let filteredOtherBySport: [(sport: SportType, games: [GameWithTeams])]
        let isEmpty: Bool
    }

    private var dayGames: [GameWithTeams] {
        viewModel.gamesWithTeams(for: selectedDate).filter { passesDayScope($0.game) }
    }

    /// Sidebar-scope predicate (macOS). On iOS `dayScope` stays `.all` → no-op.
    private func passesDayScope(_ game: Game) -> Bool {
        switch dayScope {
        case .all:          return true
        case .sport(let s): return game.sportType == s
        case .liveNow:      return liveGameIDs.contains(game.id)
        case .favorites:    return favorites.matches(game)
        case .team(let id): return game.idHomeTeam == id || game.idAwayTeam == id
        }
    }

    private var dayDataKey: DayDataKey {
        let games = dayGames
        let suggested = engagementTracker.suggestedTeamNames(excluding: favorites.teams)
        return DayDataKey(
            dayStart: calendar.startOfDay(for: selectedDate),
            gameCount: games.count,
            firstGameID: games.first?.id,
            lastGameID: games.last?.id,
            sportFilter: sportFilter,
            dayScope: dayScope,
            favoritesHash: favorites.teams.hashValue,
            suggestedHash: suggested.hashValue,
            orderedSportsHash: storage.orderedSports.hashValue,
            worldCupHeroActive: showWorldCupHero,
            contentRevision: viewModel.dayContentRevision
        )
    }

    private var dayData: DayData {
        let key = dayDataKey
        if let entry = dayDataCacheBox.entry, entry.key == key {
            return entry.value
        }
        let value = computeDayData()
        dayDataCacheBox.entry = (key, value)
        return value
    }

    // Computes the heavy partition over `dayGames`. Called on cache miss only.
    // `isEmpty` here intentionally excludes the live-events check so this result
    // stays valid through WebSocket pushes (which only invalidate `filteredLiveEvents`).
    private func computeDayData() -> DayData {
        let games = dayGames
        let suggestedTeamNames = engagementTracker.suggestedTeamNames(excluding: favorites.teams)
        // Today's World Cup matches render inside the hero, not the sections.
        let claimedWorldCupIDs = heroClaimedWorldCupIDs

        var favs: [GameWithTeams] = []
        var suggested: [GameWithTeams] = []
        var grouped: [SportType: [GameWithTeams]] = [:]

        for gwt in games {
            if claimedWorldCupIDs.contains(gwt.id) { continue }
            if favorites.contains(gwt.game) {
                if sportFilter.matches(gwt.game) {
                    favs.append(gwt)
                }
            } else if !suggestedTeamNames.isEmpty &&
                      (suggestedTeamNames.contains(gwt.game.strHomeTeam) || suggestedTeamNames.contains(gwt.game.strAwayTeam)) {
                if sportFilter.matches(gwt.game) {
                    suggested.append(gwt)
                }
            } else {
                guard let leagueString = gwt.game.idLeague,
                      let intLeague = Int(leagueString),
                      let league = Leagues(rawValue: intLeague) else { continue }
                let sport = SportType(league: league)
                if case .sport(let filterSport) = sportFilter, filterSport != sport { continue }
                grouped[sport, default: []].append(gwt)
            }
        }

        let otherBySport = storage.orderedSports.compactMap { sport -> (sport: SportType, games: [GameWithTeams])? in
            guard let sportGames = grouped[sport], !sportGames.isEmpty else { return nil }
            // Sort completed games to the bottom within each sport section
            let sorted = sportGames.sorted { a, b in
                let aDone = a.game.hasDoneStatus
                let bDone = b.game.hasDoneStatus
                if aDone != bDone { return !aDone }
                return false // preserve existing order otherwise
            }
            return (sport: sport, games: sorted)
        }

        let empty = favs.isEmpty && suggested.isEmpty && otherBySport.isEmpty

        return DayData(allGames: games, filteredFavorites: favs, suggestedGames: suggested, filteredOtherBySport: otherBySport, isEmpty: empty)
    }

    private var filteredLiveEvents: [GameWithTeams] {
        guard isToday else { return [] }
        let claimedWorldCupIDs = heroClaimedWorldCupIDs
        return viewModel.liveEventsWithTeams.filter {
            sportFilter.matches($0.game) && passesDayScope($0.game) && !claimedWorldCupIDs.contains($0.id)
        }
    }

    /// `filteredLiveEvents` including the World Cup hero's matches (board search).
    private var unclaimedLiveEvents: [GameWithTeams] {
        guard isToday else { return [] }
        return viewModel.liveEventsWithTeams.filter {
            sportFilter.matches($0.game) && passesDayScope($0.game)
        }
    }

    /// The games shown in the Live section. The sections below skip them so a live game
    /// appears once, and always as the live copy. Matched by fixture, since live games
    /// carry ESPN ids and schedule rows TheSportsDB ones. Applied outside the `dayData`
    /// cache because the live set changes on every WebSocket push.
    private var liveSection: LiveFixtureIndex {
        LiveFixtureIndex(live: filteredLiveEvents.map(\.game), schedule: dayData.allGames.map(\.game))
    }

    private var filteredFavorites: [GameWithTeams] {
        let live = liveSection
        guard !live.isEmpty else { return dayData.filteredFavorites }
        return dayData.filteredFavorites.filter { !live.contains($0.game) }
    }

    private var filteredSuggested: [GameWithTeams] {
        let live = liveSection
        guard !live.isEmpty else { return dayData.suggestedGames }
        return dayData.suggestedGames.filter { !live.contains($0.game) }
    }

    private var filteredOtherBySport: [(sport: SportType, games: [GameWithTeams])] {
        let live = liveSection
        guard !live.isEmpty else { return dayData.filteredOtherBySport }
        return dayData.filteredOtherBySport.compactMap { section in
            let games = section.games.filter { !live.contains($0.game) }
            return games.isEmpty ? nil : (sport: section.sport, games: games)
        }
    }

    private var allDayGamesWithTeams: [GameWithTeams] {
        var combined: [GameWithTeams] = []
        var seenIDs: Set<String> = []

        if isToday {
            for gwt in viewModel.liveEventsWithTeams {
                if seenIDs.insert(gwt.id).inserted {
                    combined.append(gwt)
                }
            }
        }
        for gwt in dayData.allGames {
            if seenIDs.insert(gwt.id).inserted {
                combined.append(gwt)
            }
        }
        return combined
    }

    private var searchFilteredGames: [GameWithTeams] {
        let chipFiltered = allDayGamesWithTeams.filter { sportFilter.matches($0.game) }
        return SearchToken.filter(
            games: chipFiltered,
            tokens: searchTokens,
            searchText: searchString,
            favorites: favorites,
            liveGameIDs: liveGameIDs
        )
    }

    /// Search matches the user's filters keep out of `shown`: favorites-only, sports
    /// switched off, the sport chip, hidden competitions, the Mac sidebar scope.
    private func hiddenSearchMatches(shown: [GameWithTeams]) -> HiddenSearchMatches {
        guard isSearchActive else { return .none }
        return SearchToken.hiddenMatches(
            candidates: viewModel.allGamesWithTeams(for: selectedDate),
            shown: shown,
            tokens: searchTokens,
            searchText: searchString,
            favorites: favorites,
            liveGameIDs: liveGameIDs,
            reason: hiddenMatchClassifier()
        )
    }

    /// Names the filter that hides a game. The preference reads happen once here,
    /// not per game (`favoritesOnlyCompetitions` decodes JSON on every read).
    private func hiddenMatchClassifier() -> (Game) -> HiddenMatchReason {
        let scope = dayScope
        let chip = sportFilter
        let enabled = Set(storage.enabledSports)
        let favoritesOnlySports = Set(SportType.allCases.filter { storage.favoritesOnly(for: $0) })
        let favoritesOnlyLeagues = Set(storage.favoritesOnlyCompetitions)
        let favorites = favorites
        let liveIDs = scope == .liveNow ? liveGameIDs : []
        func passesScope(_ game: Game) -> Bool {
            switch scope {
            case .all:          return true
            case .sport(let s): return game.sportType == s
            case .liveNow:      return liveIDs.contains(game.id)
            case .favorites:    return favorites.matches(game)
            case .team(let id): return game.idHomeTeam == id || game.idAwayTeam == id
            }
        }
        return { game in
            if !passesScope(game) {
                switch scope {
                case .favorites: return .favoritesOnly
                case .sport:     return .otherSports
                default:         return .outsideView
                }
            }
            guard let sport = game.sportType else { return .filters }
            if !chip.matches(game) || !enabled.contains(sport) { return .otherSports }
            if !favorites.matches(game) {
                if favoritesOnlySports.contains(sport) { return .favoritesOnly }
                if let league = game.knownLeague, favoritesOnlyLeagues.contains(league.leagueName) {
                    return .favoritesOnly
                }
            }
            return .filters
        }
    }

    /// "3 more matches outside your favorites" — beside results that did show.
    private func hiddenMatchesHint(_ hidden: HiddenSearchMatches) -> String {
        let count = hidden.count
        switch hidden.reason {
        case .favoritesOnly: return String(localized: "\(count) more matches outside your favorites")
        case .otherSports:   return String(localized: "\(count) more matches in other sports")
        case .outsideView:   return String(localized: "\(count) more matches outside this view")
        case .filters:       return String(localized: "\(count) more matches hidden by your filters")
        }
    }

    /// The empty state's line when every match is hidden.
    private func hiddenMatchesFound(_ hidden: HiddenSearchMatches) -> String {
        let count = hidden.count
        switch hidden.reason {
        case .favoritesOnly: return String(localized: "We found \(count) games outside your favorites.")
        case .otherSports:   return String(localized: "We found \(count) games in other sports.")
        case .outsideView:   return String(localized: "We found \(count) games outside this view.")
        case .filters:       return String(localized: "We found \(count) games hidden by your filters.")
        }
    }

    private func toggleHiddenSearchMatches() {
        withAnimation(.easeInOut(duration: 0.2)) {
            revealHiddenSearchMatches.toggle()
        }
    }

    /// A compact row: what's hidden, and Show / Hide.
    private func hiddenMatchesHintRow(_ hidden: HiddenSearchMatches) -> some View {
        Button(action: toggleHiddenSearchMatches) {
            HStack(spacing: 8) {
                Image(systemName: revealHiddenSearchMatches ? "eye" : "eye.slash")
                    .foregroundStyle(.secondary)
                Text(hiddenMatchesHint(hidden))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(revealHiddenSearchMatches ? String(localized: "Hide") : String(localized: "Show"))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.appAccent)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Search found nothing in the user's games, but the filters hide some matches.
    private func hiddenMatchesEmptyState(_ hidden: HiddenSearchMatches) -> some View {
        ContentUnavailableView {
            Label(String(localized: "No matching games"), systemImage: "magnifyingglass")
        } description: {
            Text(hiddenMatchesFound(hidden))
        } actions: {
            Button(String(localized: "Show matches"), action: toggleHiddenSearchMatches)
                .buttonStyle(.borderedProminent)
                .tint(.appAccent)
        }
    }

    /// List or board. On iOS a regular/regular window gets sport columns across
    /// its whole width once two fit: the unfolded iPhone Duo in either
    /// orientation, and every iPad.
    private var gamesLayout: GamesLayout {
        #if os(macOS)
        return sizeClass == .regular ? .board : .list
        #else
        return GamesLayout(width: layoutWidth, horizontalSizeClass: sizeClass, verticalSizeClass: verticalSizeClass)
        #endif
    }

    private var isBoardLayout: Bool {
        gamesLayout == .board
    }

    /// The row drawn with a selection ring: the inspector's game on macOS.
    private var highlightedGameID: String? {
        #if os(macOS)
        // No ring while the inspector is hidden: nothing shows the selection then.
        return boardInspectorVisible ? boardSelectedGameID : nil
        #else
        return nil
        #endif
    }

    private var boardColumns: [BoardColumn] {
        boardColumns(revealing: [])
    }

    /// - Parameter revealed: search matches the filters hide, shown for this search
    ///   anyway. Their sports get columns even when switched off or chip-filtered.
    private func boardColumns(revealing revealed: [GameWithTeams]) -> [BoardColumn] {
        // A search hides the World Cup hero, so its matches come back to the columns.
        let claimedWorldCupIDs = isSearchActive ? [] : heroClaimedWorldCupIDs
        var games = dayGames.filter { !claimedWorldCupIDs.contains($0.id) }
        var live = isSearchActive ? unclaimedLiveEvents : filteredLiveEvents
        let liveIDs = liveGameIDs
        let revealedSports = Set(revealed.compactMap(\.game.sportType))

        // macOS board search (⌘F): narrow both sections with the same matcher
        // the list layout uses.
        if isSearchActive {
            games = SearchToken.filter(
                games: games, tokens: searchTokens, searchText: searchString,
                favorites: favorites, liveGameIDs: liveIDs
            )
            live = SearchToken.filter(
                games: live, tokens: searchTokens, searchText: searchString,
                favorites: favorites, liveGameIDs: liveIDs
            )
            // A chip-filtered sport's matches are in `games` already; its column was
            // just cut. Don't list them twice when the reveal brings it back.
            if !revealed.isEmpty {
                let present = Set(games.map(\.id))
                games += revealed.filter { !present.contains($0.id) }
            }
        }

        var grouped: [SportType: [GameWithTeams]] = [:]
        for gwt in games {
            guard let leagueString = gwt.game.idLeague,
                  let intLeague = Int(leagueString),
                  let league = Leagues(rawValue: intLeague) else { continue }
            let sport = SportType(league: league)
            grouped[sport, default: []].append(gwt)
        }

        let enabledSports = storage.enabledSports
        let sports = enabledSports + storage.orderedSports.filter {
            revealedSports.contains($0) && !enabledSports.contains($0)
        }
        return sports.compactMap { sport -> BoardColumn? in
            // The toolbar's sport filter narrows the board too, not just the list.
            if case .sport(let filtered) = sportFilter, filtered != sport, !revealedSports.contains(sport) { return nil }
            let sportGames = grouped[sport] ?? []
            let liveForSport = live.filter { $0.game.sportType == sport }
            let liveForSportIndex = LiveFixtureIndex(live: liveForSport.map(\.game), schedule: sportGames.map(\.game))

            let other = sportGames
                .filter { !liveForSportIndex.contains($0.game) }
                .sorted { a, b in
                    let aDone = a.game.hasDoneStatus
                    let bDone = b.game.hasDoneStatus
                    if aDone != bDone { return !aDone }
                    return false
                }

            let isEmpty = sportGames.isEmpty && liveForSport.isEmpty
            // In a focused scope (a single sport/team/live/favorites) or an
            // active search, don't show a wall of empty sport columns — only the
            // ones with content. On iOS there's no room to spare for empty
            // columns at all.
            #if os(iOS)
            if isEmpty { return nil }
            #else
            if isEmpty, dayScope != .all || isSearchActive { return nil }
            #endif

            let nextDate: Date? = isEmpty
                ? viewModel.nextGame(for: sport, after: selectedDate)?.standardDate
                : nil

            // Only the Mac board's next-day preview uses these; one cached day lookup.
            let upcoming = nextDate.map { date in
                viewModel.gamesWithTeams(for: date).filter { $0.game.sportType == sport }
            } ?? []

            return BoardColumn(sport: sport, liveGames: liveForSport, otherGames: other, nextGameDate: nextDate, upcomingGames: upcoming)
        }
    }

    /// Whether any schedule has loaded at all, filters aside. Search reaches past the
    /// filters, so it has something to say even when they leave nothing.
    private var hasAnySchedule: Bool {
        !viewModel.sortedGamesWithTeams.isEmpty || !viewModel.liveEventsWithTeams.isEmpty
            || !(viewModel.totalGames?.isEmpty ?? true)
    }

    private var isEmpty: Bool {
        // `dayData.isEmpty` excludes the live-events check by design (see computeDayData)
        // so the cache stays valid through WebSocket pushes. Combine the live check here.
        dayData.isEmpty && filteredLiveEvents.isEmpty
    }

    private var totalCountForDay: Int {
        viewModel.totalGameCount(for: selectedDate)
    }

    private var visibleCountForDay: Int {
        dayData.allGames.count
    }

    /// `boardVisible` is the end of the launch budget; mark only the first one.
    @MainActor private static var reportedBoardVisible = false

    var body: some View {
        Group {
            if isBoardLayout {
                boardBody
            } else {
                listBody
            }
        }
        .onChange(of: visibleCountForDay > 0, initial: true) { _, hasGames in
            guard hasGames, !Self.reportedBoardVisible else { return }
            Self.reportedBoardVisible = true
            Perf.event("boardVisible")
        }
        #if os(iOS)
        .onChange(of: gamesLayout) { oldLayout, newLayout in
            handOffSelection(from: oldLayout, to: newLayout)
        }
        #endif
        .onChange(of: highlightedGameID, initial: true) { _, id in
            highlightedRowID = id
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layoutWidth = $0 }
        #if os(iOS)
        .onAppear {
            if !subscriptionManager.isPro && AdConfiguration.isEnabled {
                adManager.refreshOnAppear()
            }
        }
        #endif
        .navigationDestination(item: $spotlightGameID) { eventID in
            spotlightDestination(for: eventID)
        }
        .navigationDestination(item: $boardNavigationTarget) { gwt in
            boardDetailView(for: gwt)
        }
        .navigationDestination(isPresented: $worldCupHubPresented) {
            WorldCupHubView()
                .environment(viewModel)
                .environment(favorites)
                .environment(storage)
        }
        .navigationDestination(isPresented: $worldCupBracketPresented) {
            WorldCupBracketScreen(bracket: viewModel.worldCup?.bracket ?? WorldCupBracket())
                .environment(viewModel)
                .environment(favorites)
        }
        .sheet(item: $sheetType) { sheetType in
            switch sheetType {
            case .settings:
                SettingsView(sheetType: $sheetType)
                    .environment(storage)
                    .environment(viewModel)
            case .calendar(let eventGame):
                #if os(iOS)
                if let game = eventGame {
                    makeCalendarEvent(game: game)
                }
                #else
                EmptyView()
                #endif
            case .listDetail(let listGames, let liveGames):
                ListDetailView(listGames: listGames, liveGames: liveGames, sheetType: $sheetType)
                    .environment(storage)
                    .environment(viewModel)
                    .environment(favorites)
                    .presentationDetents([.medium, .large])
            default:
                EmptyView()
            }
        }
        .sheet(isPresented: $showSportPicker) {
            SportPickerSheet()
                .environment(storage)
                .environment(viewModel)
        }
        .sheet(item: $browseSport) { sport in
            SportBrowseSheet(sport: sport)
                .environment(viewModel)
                .environment(storage)
                .environment(favorites)
        }
        .apply { withDayToolbar($0) }
        .onChange(of: storage.enabledSports) { oldValue, newValue in
            if case .sport(let sport) = sportFilter, !newValue.contains(sport) {
                sportFilter = .all
            }
        }
        .onChange(of: isSearchActive) { _, active in
            if active { Task { await InjuryStore.shared.refreshIfStale() } }
            else { revealHiddenSearchMatches = false }
        }
        .onChange(of: favorites.teams) { _, _ in
            withAnimation {
                viewModel.filterSports()
            }
        }
        .onChange(of: selectedDate) { _, newValue in
            showHiddenGames = false
            revealHiddenSearchMatches = false
            boardSelectedGameID = nil
            viewModel.ensureGamesLoaded(for: newValue)
        }
        .onChange(of: dayScope) { oldScope, newScope in
            // A sidebar tap should land somewhere useful: a team jumps to its
            // next/most-recent game; Live Now jumps to today. Leaving a team
            // restores the date we had before the jump (so team → All Sports
            // doesn't strand you on the team's game day).
            boardSelectedGameID = nil
            switch newScope {
            case .team(let id):
                if !oldScope.isTeam { dateBeforeTeamScope = selectedDate }
                if let date = nextGame(forTeamID: id)?.standardDate {
                    selectedDate = calendar.startOfDay(for: date)
                }
            case .liveNow:
                selectedDate = calendar.startOfDay(for: Date())
                dateBeforeTeamScope = nil
            case .all, .sport, .favorites:
                if oldScope.isTeam {
                    selectedDate = dateBeforeTeamScope ?? calendar.startOfDay(for: Date())
                    dateBeforeTeamScope = nil
                }
            }
        }
        .task {
            viewModel.ensureGamesLoaded(for: selectedDate)
        }
    }

    /// Soonest live-or-upcoming (or most-recent) game involving a team — used to
    /// land on a useful day when a team is picked in the sidebar.
    private func nextGame(forTeamID id: String) -> Game? {
        // The view model memoizes the same "soonest game that kicked off no more than
        // 4h ago" lookup for every team in one pass.
        if let upcoming = viewModel.nextGame(forTeamID: id) { return upcoming }
        // Fall back to the most recent past game if the team has nothing upcoming.
        return (viewModel.totalGames ?? [])
            .lazy
            .filter { $0.idHomeTeam == id || $0.idAwayTeam == id }
            .max { ($0.standardDate ?? .distantPast) < ($1.standardDate ?? .distantPast) }
    }

    #if os(macOS)
    /// Trailing inspector: the keyboard/click-selected game's full detail
    /// (standings, leaders, plays, injuries, H2H) shown inline beside the board.
    @ViewBuilder
    private var boardInspector: some View {
        if let id = boardSelectedGameID, let gwt = boardGameWithTeams(byID: id) {
            boardDetailView(for: gwt)
                .onAppear { Perf.event("detailShown") }
                .environment(\.hostSetsDetailTitle, true)
                .id(id)   // rebuild section loaders when the selection changes
                // Keep a comfortable reading measure on very wide inspector panes
                // (the detail was originally tuned for phone widths).
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity, alignment: .top)
        } else {
            inspectorOverview
        }
    }

    /// With nothing selected, the inspector shows what's worth opening (live now,
    /// then today's next games) rather than a paragraph of instructions.
    @ViewBuilder
    private var inspectorOverview: some View {
        let live = boardColumns.flatMap(\.liveGames)
        let upcoming = boardColumns.flatMap(\.otherGames)
            .filter { !$0.game.hasDoneStatus && $0.game.strStatus != "in" }
            .sorted { ($0.game.standardDate ?? .distantFuture) < ($1.game.standardDate ?? .distantFuture) }
        if live.isEmpty && upcoming.isEmpty {
            ContentUnavailableView(
                "No Game Selected",
                systemImage: "sportscourt",
                description: Text("Pick a game to see standings, leaders and plays.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !live.isEmpty {
                        inspectorOverviewSection("Live Now", games: Array(live.prefix(6)), isLive: true)
                    }
                    if !upcoming.isEmpty {
                        inspectorOverviewSection(isToday ? "Up Next Today" : "Up Next", games: Array(upcoming.prefix(8)), isLive: false)
                    }
                    Text("Select a game for standings, leaders and plays. ⌥↑ / ⌥↓ moves through the board; Return opens a game in its own window.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(maxWidth: 540, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func inspectorOverviewSection(_ title: String, games: [GameWithTeams], isLive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if isLive { Circle().fill(Color.appLive).frame(width: 7, height: 7) }
                Text(title).font(.headline)
            }
            VStack(spacing: 0) {
                ForEach(games) { gwt in
                    Button { selectBoardGame(gwt) } label: {
                        inspectorOverviewRow(gwt, isLive: isLive)
                    }
                    .buttonStyle(.plain)
                    if gwt.id != games.last?.id { Divider().padding(.leading, 34) }
                }
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func inspectorOverviewRow(_ gwt: GameWithTeams, isLive: Bool) -> some View {
        let game = gwt.game
        let home = Team.shortCode(strTeamShort: gwt.homeTeam?.strTeamShort, name: game.strHomeTeam, idTeam: gwt.homeTeam?.idTeam)
        let away = Team.shortCode(strTeamShort: gwt.awayTeam?.strTeamShort, name: game.strAwayTeam, idTeam: gwt.awayTeam?.idTeam)
        let matchup: String = {
            guard !game.isIndividualSport else { return game.tournamentName ?? game.strHomeTeam }
            if isLive, let h = game.intHomeScore, let a = game.intAwayScore {
                return game.displaysHomeFirst ? "\(home) \(h) – \(a) \(away)" : "\(away) \(a) – \(h) \(home)"
            }
            return game.matchupTitle(home: home, away: away)
        }()
        let status: String = {
            if isLive { return game.strProgress ?? "Live" }
            return game.standardDate?.formatted(date: .omitted, time: .shortened) ?? ""
        }()
        return HStack(spacing: 10) {
            Image(systemName: game.sportType?.systemImage ?? "sportscourt")
                .foregroundStyle(game.sportType.map { Color.app($0) } ?? .secondary)
                .frame(width: 20)
            Text(matchup)
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(status)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isLive ? Color.appLive : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
    #endif

    #if os(macOS)
    /// Board cells in the order they're drawn (live strip, then each column's
    /// competition groups) — the traversal order for ⌥↑/⌥↓ and for printing.
    private var boardSelectionOrder: [GameWithTeams] {
        BoardColumn.displayOrder(boardColumns, liveFirst: boardLiveFirst, favorites: favorites)
    }

    private func boardGameWithTeams(byID id: String) -> GameWithTeams? {
        // Cheap sources first: this runs on every redraw while the inspector is open,
        // and rebuilding `boardColumns` here doubled the board's cost.
        if let live = filteredLiveEvents.first(where: { $0.id == id }) { return live }
        if let game = dayGames.first(where: { $0.id == id }) { return game }
        // A game picked from an empty sport's peek lives on a later day.
        if let upcoming = boardColumns.lazy.flatMap(\.upcomingGames).first(where: { $0.id == id }) {
            return upcoming
        }
        // A search match revealed past the filters (memoized day, cheap to scan).
        return viewModel.allGamesWithTeams(for: selectedDate).first { $0.id == id }
    }

    private func moveBoardSelection(by delta: Int) {
        let order = boardSelectionOrder.map(\.id)
        guard !order.isEmpty else { return }
        guard let current = boardSelectedGameID,
              let idx = order.firstIndex(of: current) else {
            boardSelectedGameID = order.first
            return
        }
        boardSelectedGameID = order[min(max(idx + delta, 0), order.count - 1)]
    }
    #endif

    /// Tapping a board cell shows its detail: inline in the inspector on macOS,
    /// pushed full-screen on iOS.
    private func selectBoardGame(_ gwt: GameWithTeams) {
        Perf.event("detailRequested")
        #if os(macOS)
        boardSelectedGameID = gwt.id
        boardInspectorVisible = true
        #else
        boardNavigationTarget = gwt
        #endif
    }

    #if os(iOS)
    /// Keeps the user on their game across a fold or rotation. A list row's push
    /// goes away with the list, so moving to the board re-pushes that game; the
    /// board's own push survives the move back to the list.
    private func handOffSelection(from oldLayout: GamesLayout, to newLayout: GamesLayout) {
        if oldLayout == .list, newLayout == .board, let pushed = listPushedGame {
            boardNavigationTarget = pushed
        }
        listPushedGame = nil
    }
    #endif

    // MARK: - Board Layout (iPad/Mac)

    private var boardBody: some View {
        // Built once per update: the hint compares against the plain columns, and a
        // reveal adds the hidden matches into them.
        let baseColumns = boardColumns
        let hidden = isSearchActive
            ? hiddenSearchMatches(shown: baseColumns.flatMap { $0.liveGames + $0.otherGames })
            : .none
        let columns = revealHiddenSearchMatches && !hidden.isEmpty
            ? boardColumns(revealing: hidden.games)
            : baseColumns
        let searchFoundNothing = isSearchActive && columns.allSatisfy(\.isEmpty)
        let board = VStack(spacing: 0) {
            DayChipStrip(
                selectedDate: $selectedDate,
                datesWithGames: viewModel.datesWithGames()
            )
            .padding(.horizontal)
            .padding(.bottom, 8)

            // World Cup hero — pinned on matchday above the board. Width-capped
            // so it reads as a card rather than stretching across a wide iPad.
            // Hidden while searching: the columns show the matches then.
            if showWorldCupHero && !isSearchActive {
                WorldCupHeroCard(
                    onSelectGame: { selectBoardGame($0) },
                    onOpenHub: { worldCupHubPresented = true },
                    onOpenBracket: { worldCupBracketPresented = true },
                    date: selectedDate
                )
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            // Matches the filters hide, above columns that do have results (or the
            // revealed ones). With no results at all, the empty state says it instead.
            if isSearchActive, !hidden.isEmpty, !searchFoundNothing {
                hiddenMatchesHintRow(hidden)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.secondaryGroupedBackground, in: Capsule())
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if searchFoundNothing && hasAnySchedule {
                // Search narrows the columns themselves (see `boardColumns`); this
                // is only the nothing-matched state. It comes before the empty-day
                // state: a day the filters empty can still hold matches.
                Spacer()
                if hidden.isEmpty {
                    ContentUnavailableView.search(text: searchString)
                } else {
                    hiddenMatchesEmptyState(hidden)
                }
                Spacer()
            } else if !isSearchActive && isEmpty && (!viewModel.sortedGamesWithTeams.isEmpty || !viewModel.liveEventsWithTeams.isEmpty) {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(isToday ? String(localized: "No games scheduled for today") : String(localized: "No games scheduled for \(formattedSelectedDate)"))
                        .foregroundStyle(.secondary)
                    if let nextDate = viewModel.nextDateWithGames(after: selectedDate) {
                        nextGamesHint(
                            date: nextDate,
                            sportCounts: viewModel.gameCountsBySport(for: nextDate)
                        ) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedDate = nextDate
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else if !viewModel.sortedGamesWithTeams.isEmpty || !viewModel.liveEventsWithTeams.isEmpty
                        || (isSearchActive && !searchFoundNothing) {
                GameBoardLayout(
                    columns: columns,
                    favorites: favorites,
                    onJumpToDate: { date in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedDate = calendar.startOfDay(for: date)
                        }
                    },
                    onMoveSport: { source, target in
                        withAnimation { storage.moveSport(source, before: target) }
                    },
                    onHideSport: { sport in
                        withAnimation { storage.toggleSport(sport, enabled: false) }
                    },
                    inlineCards: boardAdCards
                ) { gwt, isLive in
                    boardGameRow(for: gwt, isLive: isLive)
                }
                .environment(\.boardSelectedGameID, highlightedRowID)
            } else {
                Spacer()
                if viewModel.networkState == .loading || viewModel.isFetching {
                    VStack(spacing: .appSpace2) {
                        SkeletonRow()
                        SkeletonRow()
                        SkeletonRow()
                    }
                    .padding(.horizontal, .appSpace4)
                } else {
                    VStack {
                        Text("No games fetched")
                            .foregroundColor(.secondary)
                        Button("Retry") { viewModel.retry() }
                            .foregroundColor(.appAccent)
                    }
                }
                Spacer()
            }
        }
        #if os(macOS)
        return macBoardChrome(board)
        #else
        return board
            .searchable(text: $searchString, tokens: $searchTokens, suggestedTokens: .constant(suggestedSearchTokens), placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "Search games...")) { token in
                token.label
            }
        #endif
    }

    #if os(macOS)
    /// Bundles the Mac board's keyboard navigation, detail inspector, and the
    /// inspector-toggle toolbar item. Isolated in its own generic function so the
    /// (heavy) inspector closure type-checks independently of `body`.
    @ViewBuilder
    private func macBoardChrome(_ content: some View) -> some View {
        content
            .onKeyPress(.leftArrow) {
                navigateDay(by: -1); return .handled
            }
            .onKeyPress(.rightArrow) {
                navigateDay(by: 1); return .handled
            }
            // ⌥↑ / ⌥↓ move the keyboard selection (plain ←/→ are day nav);
            // Return pops the selected game out into its own window.
            .onKeyPress(keys: [.upArrow]) { press in
                guard press.modifiers.contains(.option) else { return .ignored }
                moveBoardSelection(by: -1); return .handled
            }
            .onKeyPress(keys: [.downArrow]) { press in
                guard press.modifiers.contains(.option) else { return .ignored }
                moveBoardSelection(by: 1); return .handled
            }
            .onKeyPress(.return) {
                guard let id = boardSelectedGameID else { return .ignored }
                openWindow(id: "game-detail", value: id); return .handled
            }
            // Esc puts the inspector away again (it opens on a click).
            .onKeyPress(.escape) {
                guard boardInspectorVisible else { return .ignored }
                withAnimation(.easeInOut(duration: 0.2)) { boardInspectorVisible = false }
                return .handled
            }
            .inspector(isPresented: $boardInspectorVisible) {
                boardInspector
                    // Lay the detail out once at a settled width; the sliding column
                    // reveals it instead of reflowing it on every animation frame.
                    .modifier(SettledWidthFrame(provisionalWidth: 420))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // The glass inspector let the board's logos blur through
                    // behind the detail; give it the app's solid surface.
                    .background(Color.appBackground.ignoresSafeArea())
                    .inspectorColumnWidth(min: 340, ideal: 420, max: 600)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { boardInspectorVisible.toggle() }
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help(boardInspectorVisible ? String(localized: "Hide game details") : String(localized: "Show game details"))
                }
            }
            .modifier(MacCommandRelay(
                onJumpToToday: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedDate = calendar.startOfDay(for: Date())
                    }
                },
                onPreviousDay: { navigateDay(by: -1) },
                onNextDay: { navigateDay(by: 1) },
                onToggleInspector: {
                    withAnimation(.easeInOut(duration: 0.2)) { boardInspectorVisible.toggle() }
                },
                onToggleFavoritesOnly: { toggleFavoritesOnly() },
                onPrint: { printCurrentDay() },
                onFocusSearch: { boardSearchPresented = true }
            ))
            .searchable(
                text: $searchString,
                tokens: $searchTokens,
                suggestedTokens: .constant(suggestedSearchTokens),
                isPresented: $boardSearchPresented,
                placement: .toolbar,
                prompt: String(localized: "Search games...")
            ) { token in
                token.label
            }
    }

    /// Prints the visible day's board games (shared pipeline in MacPrinting.swift).
    private func printCurrentDay() {
        runSchedulePrint(
            title: selectedDate.formatted(date: .complete, time: .omitted),
            games: boardSelectionOrder.map(\.game)
        )
    }

    /// Prints the list layout's day: the search matches while searching, otherwise
    /// the sections top to bottom (live, favorites, suggested, then each sport).
    private func printListDay() {
        let games: [GameWithTeams] = isSearchActive
            ? searchFilteredGames
            : filteredLiveEvents + filteredFavorites + filteredSuggested + filteredOtherBySport.flatMap(\.games)
        runSchedulePrint(
            title: selectedDate.formatted(date: .complete, time: .omitted),
            games: games.map(\.game)
        )
    }

    /// Toggles the favorites-only filter: for the scoped sport when the sidebar
    /// has one selected, otherwise for every ordered sport together.
    private func toggleFavoritesOnly() {
        if case .sport(let sport) = dayScope {
            storage.setFavoritesOnly(sport, value: !storage.favoritesOnly(for: sport))
        } else {
            let sports = storage.orderedSports
            let allOn = !sports.isEmpty && sports.allSatisfy { storage.favoritesOnly(for: $0) }
            for sport in sports {
                storage.setFavoritesOnly(sport, value: !allOn)
            }
        }
        storage.bumpPreferenceVersion()
        // The favorites-only flags feed the preference filter; nothing else re-runs
        // it, so the menu command used to change nothing on screen.
        viewModel.filterSports()
    }
    #endif

    // MARK: - List Layout (iPhone)

    private var listBody: some View {
        List {
            // Day chip strip
            Section {
                DayChipStrip(
                    selectedDate: $selectedDate,
                    datesWithGames: viewModel.datesWithGames()
                )
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            #if os(iOS)
            if showsPlayoffWidgetTip && !isSearchActive {
                Section {
                    TipView(playoffWidgetTip)
                        .tipBackground(Color.secondaryGroupedBackground)
                }
            }
            #endif

            if isSearchActive && hasAnySchedule {
                // Search reaches past the filters (its hidden-matches hint), so it
                // runs even on a day they leave empty.
                searchResultsContent
            } else if !viewModel.sortedGamesWithTeams.isEmpty || !viewModel.liveEventsWithTeams.isEmpty {
                dayContent
            } else {
                loadingOrEmptyContent
            }
        }
        #if os(iOS)
        .listSectionSpacing(.compact)
        .task {
            PlayoffWidgetTip.refreshEligibility(footballOn: storage.shouldShowNFL || storage.shouldShowCFB,
                                                 basketballOn: storage.shouldShowCBB)
            // Only a live tip gets a row: an ineligible TipView still leaves an empty one.
            for await status in playoffWidgetTip.statusUpdates {
                showsPlayoffWidgetTip = status == .available
            }
        }
        #endif
        #if os(iOS)
        .searchable(text: $searchString, tokens: $searchTokens, suggestedTokens: .constant(suggestedSearchTokens), placement: .navigationBarDrawer(displayMode: .automatic), prompt: String(localized: "Search games...")) { token in
            token.label
        }
        #else
        // ⌘F / ⌘P work here too, not just on the board.
        .modifier(MacCommandRelay(
            onJumpToToday: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedDate = calendar.startOfDay(for: Date())
                }
            },
            onPreviousDay: { navigateDay(by: -1) },
            onNextDay: { navigateDay(by: 1) },
            onToggleInspector: {},   // the list pushes details; no inspector
            onToggleFavoritesOnly: { toggleFavoritesOnly() },
            onPrint: { printListDay() },
            onFocusSearch: { boardSearchPresented = true }
        ))
        .searchable(
            text: $searchString,
            tokens: $searchTokens,
            suggestedTokens: .constant(suggestedSearchTokens),
            isPresented: $boardSearchPresented,
            prompt: String(localized: "Search games...")
        ) { token in
            token.label
        }
        #endif
        #if os(iOS)
        .gesture(daySwipeGesture)
        #endif
        .onAppear { listPushedGame = nil }
        .task(id: TentpoleKey(day: selectedDate, games: viewModel.totalGames?.count ?? 0,
                              sports: storage.enabledSports, hidden: storage.hiddenCompetitions.count)) {
            refreshTentpole()
        }
    }

    private struct TentpoleKey: Hashable {
        let day: Date
        let games: Int
        let sports: [SportType]
        let hidden: Int
    }

    /// Cheap on ordinary days: `build` returns before touching the schedule unless the
    /// date is a tentpole.
    private func refreshTentpole() {
        tentpoleSlate = TentpoleSlate.build(for: selectedDate, games: viewModel.totalGames ?? [],
                                            shows: storage.showsCompetition)
    }

    // MARK: - Day Content

    @ViewBuilder
    private var dayContent: some View {
        let adPlan = classicAdPlan
        // World Cup hero — pinned on matchday, carries the tournament (marquee,
        // ticker, group rail). Owns today's WC matches; the sections skip them.
        if showWorldCupHero {
            Section {
                WorldCupHeroCard(
                    onSelectGame: { selectBoardGame($0) },
                    onOpenHub: { worldCupHubPresented = true },
                    onOpenBracket: { worldCupBracketPresented = true },
                    date: selectedDate
                )
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }

        if let slate = tentpoleSlate,
           !dismissedTentpoles.split(separator: ",").contains(Substring(slate.tentpole.dismissalKey(for: selectedDate))) {
            Section {
                TentpoleBanner(slate: slate) {
                    if storage.followCompetitions(slate.hiddenLeagues) {
                        viewModel.filterSports(force: true)
                    }
                    refreshTentpole()
                } dismiss: {
                    let key = slate.tentpole.dismissalKey(for: selectedDate)
                    withAnimation { dismissedTentpoles = (dismissedTentpoles.isEmpty ? "" : dismissedTentpoles + ",") + key }
                }
            }
        }

        // Live games (only on today)
        LiveGamesSection(games: filteredLiveEvents, isFollowed: isFollowedTennisMatch) { gameRow(for: $0, isLive: true, showsCompetition: true) }

        // Favorites for this day
        YourTeamsSection(games: filteredFavorites) { gameRow(for: $0, isLive: false, showsCompetition: true) }

        // Suggested for you
        if storage.showSuggestedForYou, !filteredSuggested.isEmpty {
            Section {
                TipView(FavoriteTeamSuggestionTip())
                    .tipBackground(Color.secondaryGroupedBackground)
                    .onAppear {
                        if let top = engagementTracker.topSuggestedTeam(excluding: favorites.teams) {
                            FavoriteTeamSuggestionTip.suggestedTeamName = top.teamName
                        }
                    }
                    .onTapGesture {
                        if let top = engagementTracker.topSuggestedTeam(excluding: favorites.teams) {
                            favorites.add(top.teamName)
                            FavoriteTeamSuggestionTip.suggestedTeamName = ""
                            FavoriteTeamSuggestionTip().invalidate(reason: .actionPerformed)
                        }
                    }
                ForEach(filteredSuggested) { gameWithTeams in
                    gameRow(for: gameWithTeams, isLive: false)
                }
            } header: {
                HStack {
                    Image(systemName: "star.badge.plus")
                        .foregroundColor(.purple)
                    Text("Suggested For You")
                        .font(.headline)
                }
            }
        }

        #if os(iOS)
        if let slot = adPlan.slot(region: "lead", row: 0), let ad = adManager.adForSlot(slot) {
            Section {
                NativeAdCardView(nativeAd: ad)
            }
        }
        #endif

        // Other games grouped by sport (collapsed by default)
        ForEach(Array(filteredOtherBySport.enumerated()), id: \.element.sport) { index, section in
            let isCollapsed = collapsedSportSections.contains(section.sport)
            Section {
                if !isCollapsed {
                    sportSectionContent(games: section.games, region: "sport-\(index)", adPlan: adPlan)
                }
            } header: {
                CollapsibleSectionHeader(title: section.sport.displayName,
                                         systemImage: section.sport.systemImage,
                                         tint: section.sport.color,
                                         count: section.games.count,
                                         isExpanded: !isCollapsed) {
                    if collapsedSportSections.contains(section.sport) {
                        collapsedSportSections.remove(section.sport)
                    } else {
                        collapsedSportSections.insert(section.sport)
                    }
                }
            }
        }

        // Empty state
        if isEmpty {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    if storage.showFilteredOutGames, totalCountForDay > 0 {
                        Text("\(totalCountForDay) games scheduled but hidden by your sport filters")
                            .foregroundColor(.secondary)
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showHiddenGames.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showHiddenGames ? "eye.slash" : "eye")
                                Text(showHiddenGames ? String(localized: "Hide filtered games") : String(localized: "Peek at hidden games"))
                            }
                            .font(.subheadline)
                        }
                    } else {
                        Text(isToday ? String(localized: "No games scheduled for today") : String(localized: "No games scheduled for \(formattedSelectedDate)"))
                            .foregroundColor(.secondary)
                        // Next game hint when a specific sport is filtered
                        if case .sport(let activeSport) = sportFilter,
                           let nextGame = viewModel.nextGame(for: activeSport, after: selectedDate),
                           let nextDate = nextGame.standardDate {
                            nextGameHint(sport: activeSport, date: nextDate)
                        }
                        // Next games hint when no specific sport is filtered
                        if case .all = sportFilter,
                           let nextDate = viewModel.nextDateWithGames(after: selectedDate) {
                            nextGamesHint(
                                date: nextDate,
                                sportCounts: viewModel.gameCountsBySport(for: nextDate)
                            ) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    selectedDate = nextDate
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
            .listRowBackground(Color.clear)
        }

        // Game count footer + peek at hidden
        if storage.showFilteredOutGames, !isEmpty || totalCountForDay > 0 {
            let hiddenCount = totalCountForDay - visibleCountForDay
            Section {
                HStack {
                    Spacer()
                    if storage.showFilteredOutGames, hiddenCount > 0 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showHiddenGames.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(visibleCountForDay) of \(totalCountForDay) games")
                                Image(systemName: showHiddenGames ? "eye.slash" : "eye")
                                    .font(.caption)
                                Text(showHiddenGames ? String(localized: "Hide filtered") : String(localized: "Peek at \(hiddenCount) hidden"))
                            }
                            .font(.caption)
                            .foregroundColor(.appAccent)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("\(visibleCountForDay) \(visibleCountForDay == 1 ? "game" : "games")")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }
            .listRowBackground(Color.clear)
        }

        // Hidden games peek
        if storage.showFilteredOutGames, showHiddenGames {
            let hiddenBySport = viewModel.hiddenGamesBySport(for: selectedDate)
            let hiddenSections = storage.orderedSports.compactMap { sport -> (sport: SportType, games: [GameWithTeams])? in
                guard let games = hiddenBySport[sport], !games.isEmpty else { return nil }
                return (sport: sport, games: games)
            }
            ForEach(hiddenSections, id: \.sport) { section in
                Section {
                    ForEach(section.games) { gameWithTeams in
                        gameRow(for: gameWithTeams, isLive: false)
                            .opacity(0.5)
                    }
                } header: {
                    HStack(spacing: 4) {
                        Image(systemName: "eye.slash")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Image(systemName: section.sport.systemImage)
                            .foregroundColor(section.sport.color)
                        Text(section.sport.displayName)
                            .font(.headline)
                        Text("(\(section.games.count))")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Text("- filtered out")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Search Results

    @ViewBuilder
    private var searchResultsContent: some View {
        // A player's name finds their injury too ("when is X back?").
        let injuries = searchTokens.isEmpty ? Array(InjuryStore.shared.search(searchString).prefix(3)) : []
        if !injuries.isEmpty {
            Section("Injuries") {
                ForEach(injuries) { injury in
                    NavigationLink {
                        InjuryDetailView(injury: injury)
                    } label: {
                        InjuryRow(injury: injury, showsTeam: true)
                    }
                }
            }
        }
        let results = searchFilteredGames
        let hidden = hiddenSearchMatches(shown: results)
        let revealed = revealHiddenSearchMatches && !hidden.isEmpty
        if results.isEmpty, !hidden.isEmpty, !revealed {
            // Nothing in the user's games, but the filters hide some matches.
            Section {
                hiddenMatchesEmptyState(hidden)
            }
            .listRowBackground(Color.clear)
        } else if results.isEmpty, !injuries.isEmpty || revealed {
            EmptyView()
        } else if results.isEmpty {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("No matching games")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
            .listRowBackground(Color.clear)
        } else {
            ForEach(results) { gameWithTeams in
                gameRow(for: gameWithTeams, isLive: liveGameIDs.contains(gameWithTeams.id))
            }
        }

        if !hidden.isEmpty, !results.isEmpty || revealed {
            Section {
                hiddenMatchesHintRow(hidden)
            }
        }
        if revealed {
            Section {
                ForEach(hidden.games) { gameWithTeams in
                    gameRow(for: gameWithTeams, isLive: liveGameIDs.contains(gameWithTeams.id))
                }
            } header: {
                Label(String(localized: "Hidden by your filters"), systemImage: "eye.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Loading / Empty

    @ViewBuilder
    private var loadingOrEmptyContent: some View {
        if viewModel.networkState == .loading || viewModel.isFetching {
            ForEach(0..<3, id: \.self) { _ in
                SkeletonRow()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            VStack {
                Text("No games fetched")
                    .foregroundColor(.secondary)
                Button("Retry") {
                    viewModel.retry()
                }
                .foregroundColor(.appAccent)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Game Row

    @ViewBuilder
    /// `showsCompetition`: name a soccer row's competition, in sections that mix them
    /// (Live, Your Teams). The Soccer section's own groups already say it.
    private func gameRow(for gameWithTeams: GameWithTeams, isLive: Bool, showsCompetition: Bool = false) -> some View {
        gameRowContent(for: gameWithTeams, isLive: isLive, showsCompetition: showsCompetition)
            .gameCard(game: gameWithTeams.game, isLive: isLive)
    }

    @ViewBuilder
    private func gameRowContent(for gameWithTeams: GameWithTeams, isLive: Bool, showsCompetition: Bool = false) -> some View {
        @Bindable var bindableStorage = storage
        let game = gameWithTeams.game
        // Each row links to `listDestination`, which records the pushed game so
        // unfolding onto the board can keep it open.
        let competitionLabel = showsCompetition && game.sportType == .soccer ? game.knownLeague?.soccerShortName : nil
        if game.isRace {
            NavigationLink {
                listDestination(for: gameWithTeams)
            } label: {
                RaceScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                    .environment(viewModel)
                    .environment(favorites)
            }
            .buttonStyle(.plain)
        } else if game.isCricket {
            NavigationLink {
                listDestination(for: gameWithTeams)
            } label: {
                CricketMatchScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                    .environment(viewModel)
                    .environment(favorites)
            }
            .buttonStyle(.plain)
        } else if game.isTennisMatch {
            NavigationLink {
                listDestination(for: gameWithTeams)
            } label: {
                TennisMatchScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                    .environment(viewModel)
                    .environment(favorites)
            }
            .buttonStyle(.plain)
        } else if game.isIndividualSport {
            NavigationLink {
                listDestination(for: gameWithTeams)
            } label: {
                TournamentScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                    .environment(viewModel)
                    .environment(favorites)
            }
            .buttonStyle(.plain)
        } else if let homeTeam = gameWithTeams.homeTeam,
                  let awayTeam = gameWithTeams.awayTeam {
            let isPreGame = game.strStatus == "pre" || game.strStatus == "NS"
            NavigationLink {
                listDestination(for: gameWithTeams)
            } label: {
                if let homeScore = Int(game.intHomeScore ?? ""),
                   let awayScore = Int(game.intAwayScore ?? ""),
                   !isPreGame {
                    GameScoreView(
                        homeTeam: homeTeam,
                        awayTeam: awayTeam,
                        homeScore: homeScore,
                        awayScore: awayScore,
                        game: game,
                        shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
                        sheetType: $sheetType,
                        isLive: isLive,
                        navigationDisabled: true,
                        competitionLabel: competitionLabel
                    )
                    .environment(favorites)
                    .environment(viewModel)
                } else {
                    UpcomingGameView(
                        homeTeam: homeTeam,
                        awayTeam: awayTeam,
                        game: game,
                        showCountdown: $bindableStorage.showStartTime,
                        shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
                        sheetType: $sheetType,
                        dateFormat: storage.dateFormat,
                        isFavorite: favorites.contains(game),
                        navigationDisabled: true,
                        competitionLabel: competitionLabel
                    )
                    .environment(favorites)
                    .environment(viewModel)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func listDestination(for gameWithTeams: GameWithTeams) -> some View {
        boardDetailView(for: gameWithTeams)
            .onAppear { listPushedGame = gameWithTeams }
    }

    // MARK: - Board Game Row (programmatic navigation)

    private func boardGameRow(for gameWithTeams: GameWithTeams, isLive: Bool) -> some View {
        @Bindable var bindableStorage = storage
        return BoardGameRow(
            gameWithTeams: gameWithTeams,
            isLive: isLive,
            isFavorite: favorites.contains(gameWithTeams.game),
            dateFormat: storage.dateFormat,
            showStartTime: storage.showStartTime,
            showCountdown: $bindableStorage.showStartTime,
            shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
            sheetType: $sheetType,
            viewModel: viewModel,
            favorites: favorites,
            onSelect: { selectBoardGame($0) }
        )
        .equatable()
    }

    @ViewBuilder
    private func boardDetailView(for gwt: GameWithTeams) -> some View {
        let game = gwt.game
        if game.isRace {
            RaceDetailView(game: game)
                .environment(viewModel)
                .environment(favorites)
        } else if game.isCricket {
            CricketMatchDetailView(game: game)
                .environment(viewModel)
                .environment(favorites)
        } else if game.isTennisMatch {
            TennisMatchDetailView(game: game)
                .environment(viewModel)
                .environment(favorites)
        } else if game.isIndividualSport {
            TournamentDetailView(game: game)
                .environment(viewModel)
                .environment(favorites)
        } else if let homeTeam = gwt.homeTeam, let awayTeam = gwt.awayTeam {
            AdaptiveGameDetail(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
                .environment(viewModel)
                .environment(favorites)
        }
    }

    // MARK: - Toolbar

    /// Every item is a plain symbol `Label`. On the iPhone Duo (and any iOS 27.1
    /// device that moves toolbars to a vertical rail) a custom label view can't
    /// be laid out vertically, and its glass container spread across the games.
    /// When the rail runs out of room, the filter outlasts Manage Sports.
    @ViewBuilder
    private func withDayToolbar(_ content: some View) -> some View {
        if #available(iOS 27.0, macOS 26.1, *) {
            content.toolbar {
                ToolbarItem(placement: .primaryAction) { sportFilterMenu }
                    .visibilityPriority(.high)
                ToolbarItem(placement: .primaryAction) { todayButton }
                ToolbarItem(placement: .primaryAction) { manageSportsButton }
                    .visibilityPriority(.low)
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .primaryAction) { sportFilterMenu }
                ToolbarItem(placement: .primaryAction) { todayButton }
                ToolbarItem(placement: .primaryAction) { manageSportsButton }
            }
        }
    }

    @ViewBuilder
    private var todayButton: some View {
        if !calendar.isDateInToday(selectedDate) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedDate = calendar.startOfDay(for: Date())
                }
            } label: {
                Label("Today", systemImage: "calendar.badge.clock")
            }
        }
    }

    private var manageSportsButton: some View {
        Button {
            showSportPicker = true
        } label: {
            Label("Manage Sports", systemImage: "slider.horizontal.3")
        }
    }

    // MARK: - Sport Filter Menu

    private var totalLiveCount: Int {
        viewModel.liveGameCountsBySport.values.reduce(0, +)
    }

    private var sportFilterMenu: some View {
        Menu {
            Picker(selection: $sportFilter) {
                Label("All Sports", systemImage: "sportscourt")
                    .tag(SportChipFilter.all)
                ForEach(storage.enabledSports, id: \.self) { sport in
                    let liveCount = viewModel.liveGameCountsBySport[sport] ?? 0
                    let title = liveCount > 0
                        ? String(localized: "\(sport.displayName) · \(liveCount) live")
                        : sport.displayName
                    Label(title, systemImage: sport.systemImage)
                        .tag(SportChipFilter.sport(sport))
                }
            } label: {
                Text("Filter")
            }
            .pickerStyle(.inline)

            let disabledSports = SportType.allCases.filter { !storage.enabledSports.contains($0) }
            if !disabledSports.isEmpty {
                Menu {
                    ForEach(disabledSports, id: \.self) { sport in
                        Button {
                            browseSport = sport
                        } label: {
                            Label(sport.displayName, systemImage: sport.systemImage)
                        }
                    }
                } label: {
                    Label("Browse other sports", systemImage: "magnifyingglass")
                }
            }
        } label: {
            // A plain Label: the vertical toolbar rail can't lay out a custom
            // HStack (the old icon + red count capsule). Live counts are in the menu.
            Label("Filter", systemImage: sportFilterIcon)
                .accessibilityValue(sportFilterAccessibilityValue)
        }
    }

    /// The active filter, then the live count when there is one.
    private var sportFilterAccessibilityValue: String {
        let filter = sportFilter.accessibilityName
        return totalLiveCount > 0 ? String(localized: "\(filter), \(totalLiveCount) live") : filter
    }

    private var sportFilterIcon: String {
        switch sportFilter {
        case .all:
            return "line.3.horizontal.decrease.circle"
        case .sport(let sport):
            return sport.systemImage
        }
    }

    // MARK: - Spotlight Deep Link

    @ViewBuilder
    private func spotlightDestination(for eventID: String) -> some View {
        if let game = viewModel.game(forEventID: eventID) {
            if game.isRace {
                RaceDetailView(game: game)
                    .environment(viewModel)
                    .environment(favorites)
            } else if game.isCricket {
                CricketMatchDetailView(game: game)
                    .environment(viewModel)
                    .environment(favorites)
            } else if game.isTennisMatch {
                TennisMatchDetailView(game: game)
                    .environment(viewModel)
                    .environment(favorites)
            } else if game.isIndividualSport {
                TournamentDetailView(game: game)
                    .environment(viewModel)
                    .environment(favorites)
            } else if let (homeTeam, awayTeam) = viewModel.getTeams(for: game) {
                AdaptiveGameDetail(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
                    .environment(viewModel)
                    .environment(favorites)
            } else {
                Text("Game not found")
                    .foregroundColor(.secondary)
            }
        } else {
            Text("Game not found")
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Navigation

    private var daySwipeGesture: some Gesture {
        DragGesture(minimumDistance: 50)
            .onEnded { value in
                let horizontal = value.translation.width
                let vertical = value.translation.height
                guard abs(horizontal) > abs(vertical) else { return }
                if horizontal < 0 {
                    navigateDay(by: 1)
                } else {
                    navigateDay(by: -1)
                }
            }
    }

    private func navigateDay(by offset: Int) {
        guard let newDate = calendar.date(byAdding: .day, value: offset, to: selectedDate) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedDate = newDate
        }
    }

    private func daysForDuration(_ duration: Durations) -> Int {
        let today = calendar.startOfDay(for: Date())
        let target: Date?
        switch duration {
        case .oneDay:     target = calendar.date(byAdding: .day, value: 1, to: today)
        case .oneWeek:    target = calendar.date(byAdding: .weekOfYear, value: 1, to: today)
        case .twoWeeks:   target = calendar.date(byAdding: .weekOfYear, value: 2, to: today)
        case .threeWeeks: target = calendar.date(byAdding: .weekOfYear, value: 3, to: today)
        case .oneMonth:   target = calendar.date(byAdding: .month, value: 1, to: today)
        case .twoMonths:  target = calendar.date(byAdding: .month, value: 2, to: today)
        case .sixMonths:  target = calendar.date(byAdding: .month, value: 6, to: today)
        case .oneYear:    target = calendar.date(byAdding: .year, value: 1, to: today)
        }
        guard let target else { return 14 }
        return max(1, calendar.dateComponents([.day], from: today, to: target).day ?? 14)
    }

    private var formattedSelectedDate: String {
        DateFormatters.localized(template: "EEEEMMMd").string(from: selectedDate)
    }

    private func nextGameHint(sport: SportType, date: Date) -> some View {
        HStack(spacing: 6) {
            Image(systemName: sport.systemImage)
                .foregroundStyle(sport.color)
            Text("Next \(sport.displayName) game: \(date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated)))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func nextGamesHint(date: Date, sportCounts: [SportType: Int], onTap: @escaping () -> Void) -> some View {
        let ordered = sportCounts.sorted { $0.value > $1.value }
        let visible = ordered.prefix(3).map(\.key)
        let overflow = max(0, ordered.count - visible.count)

        return Button(action: onTap) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundStyle(.secondary)
                    Text("Next games: \(date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if !visible.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(visible, id: \.self) { sport in
                            Image(systemName: sport.systemImage)
                                .foregroundStyle(sport.color)
                                .font(.subheadline)
                        }
                        if overflow > 0 {
                            Text("+\(overflow)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
    }

    #if os(iOS)
    private func makeCalendarEvent(game: Game) -> CalendarRepresentable {
        let eventStore = EKEventStore()
        let event = EKEvent(eventStore: eventStore)
        // Race weekends: "Dutch Grand Prix — Race" at the Race's start, not FP1's.
        event.title = game.eventTitle()
        if let gameDate = game.eventStartDate() ?? game.standardDate {
            event.startDate = gameDate
            event.endDate = gameDate.afterHoursFromNow(hours: game.eventDurationHours())
        }
        return CalendarRepresentable(eventStore: eventStore, event: event)
    }
    #endif

    // MARK: - Ad Helpers

    @ViewBuilder
    private func sportSectionContent(games: [GameWithTeams], region: String?, adPlan: FeedAdPlan) -> some View {
        let hasTennisMatches = games.contains { $0.game.isTennisMatch }
        if hasTennisMatches {
            // Tennis groups games into per-tournament disclosure groups; we
            // don't inline ads inside those nested lists.
            tennisTournamentContent(games: games)
        } else if let sport = games.first?.game.sportType, sport == .soccer || sport == .cricket {
            competitionGroupsContent(games: games, region: region, adPlan: adPlan)
        } else {
            flatGameList(games: games, region: region, adPlan: adPlan)
        }
    }

    /// Soccer and cricket, one disclosure group per competition, like tennis's
    /// tournaments. Ads keep their planned slots: each group's rows count on from the
    /// group before.
    @ViewBuilder
    private func competitionGroupsContent(games: [GameWithTeams], region: String?, adPlan: FeedAdPlan) -> some View {
        let groups = groupedByCompetition(games)
        ForEach(Array(groups.enumerated()), id: \.element.league) { index, group in
            let startsExpanded = competitionGroupStartsExpanded(group.league, groupCount: groups.count)
            DisclosureGroup(isExpanded: Binding(
                get: { competitionExpansion[group.league] ?? startsExpanded },
                set: { competitionExpansion[group.league] = $0 }
            )) {
                flatGameList(games: group.matches, region: region, adPlan: adPlan,
                             rowOffset: groups.prefix(index).reduce(0) { $0 + $1.matches.count })
            } label: {
                HStack {
                    Text(group.league.competitionShortName)
                        .font(.subheadline.weight(.medium))
                    Text("(\(group.matches.count))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    /// Competitions with a favourite team playing today first, then the big leagues
    /// (`Leagues.competitionDisplayRank`), then the order they first kick off.
    private func groupedByCompetition(_ games: [GameWithTeams]) -> [(league: Leagues, matches: [GameWithTeams])] {
        CompetitionGrouping.group(games, favoriteLeagues: Set(filteredFavorites.compactMap(\.game.knownLeague)))
    }

    /// A busy matchday opens on the leagues people follow most; a quiet one opens fully.
    private func competitionGroupStartsExpanded(_ league: Leagues, groupCount: Int) -> Bool {
        if groupCount <= 3 { return true }
        if filteredFavorites.contains(where: { $0.game.knownLeague == league }) { return true }
        return (league.competitionDisplayRank ?? .max) < 8
    }

    @ViewBuilder
    private func tennisTournamentContent(games: [GameWithTeams]) -> some View {
        let grouped = groupedByTournament(games)
        let liveByTournament = liveTennisCounts
        ForEach(grouped, id: \.key) { tournamentName, matches in
            let isMajor = Self.tier(of: matches) == .major
            // Open by default for a Slam, or when a followed player is on the day's card.
            let hasFollowed = matches.contains { isFollowedTennisMatch($0.game) }
            let liveCount = liveByTournament[tournamentName] ?? 0
            DisclosureGroup(isExpanded: Binding(
                get: { tournamentExpansion[tournamentName] ?? (isMajor || hasFollowed) },
                set: { tournamentExpansion[tournamentName] = $0 }
            )) {
                flatGameList(games: matches, region: nil, adPlan: FeedAdPlan())
            } label: {
                HStack {
                    Text(tournamentName)
                        .font(.subheadline.weight(.medium))
                    Text("(\(matches.count))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if liveCount > 0 {
                        Text("· \(liveCount) live")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    if hasFollowed {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Following")
                    }
                }
            }
        }
    }

    /// A followed player (or pair) is in this tennis match.
    private func isFollowedTennisMatch(_ game: Game) -> Bool {
        guard game.isTennisMatch else { return false }
        return favorites.contains(game) || favorites.containsPlayer(game.strHomeTeam) || favorites.containsPlayer(game.strAwayTeam)
    }

    /// Live tennis matches per tournament. They sit in the Live section, not the
    /// tournament groups below, so the groups' "· 3 live" comes from here.
    private var liveTennisCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for gwt in filteredLiveEvents where gwt.game.isTennisMatch {
            counts[gwt.game.tournamentName ?? gwt.game.strLeague ?? "Tennis", default: 0] += 1
        }
        return counts
    }

    private func groupedByTournament(_ games: [GameWithTeams]) -> [(key: String, matches: [GameWithTeams])] {
        var result: [(key: String, matches: [GameWithTeams])] = []
        var seen: [String: Int] = [:]

        for gwt in games {
            let key = gwt.game.tournamentName ?? gwt.game.strLeague ?? "Tennis"
            if let idx = seen[key] {
                result[idx].matches.append(gwt)
            } else {
                seen[key] = result.count
                result.append((key: key, matches: [gwt]))
            }
        }
        // Grand Slams first, then 1000s; stable within a tier so first-seen order holds.
        return result.enumerated().sorted { lhs, rhs in
            let l = Self.tier(of: lhs.element.matches), r = Self.tier(of: rhs.element.matches)
            return l != r ? l > r : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Highest tier among a tournament's matches. A combined event can differ by tour
    /// (China Open: WTA 1000, ATP 500), so the bigger one names the group.
    private static func tier(of matches: [GameWithTeams]) -> EventTier {
        matches.lazy.compactMap(\.game.eventTier).max() ?? .tour
    }

    @ViewBuilder
    private func flatGameList(games: [GameWithTeams], region: String?, adPlan: FeedAdPlan, rowOffset: Int = 0) -> some View {
        ForEach(Array(games.enumerated()), id: \.element.id) { index, gameWithTeams in
            gameRow(for: gameWithTeams, isLive: false)
            #if os(iOS)
            if let region,
               let slot = adPlan.slot(region: region, row: rowOffset + index),
               let ad = adManager.adForSlot(slot) {
                NativeAdCardView(nativeAd: ad)
            }
            #endif
        }
    }

    #if os(iOS)
    /// One globally-capped ad layout for the whole day feed: a single lead ad
    /// above the per-sport sections, then ads spread across those sections in
    /// order. The total honors `AdConfiguration.maxAdsPerScreen` and no creative
    /// repeats. Empty for Pro users / kill switch.
    private var classicAdPlan: FeedAdPlan {
        guard !subscriptionManager.isPro, AdConfiguration.isEnabled else { return FeedAdPlan() }
        var planner = FeedAdPlanner(cap: AdConfiguration.maxAdsPerScreen)
        planner.offerSingle(region: "lead")
        for (i, section) in filteredOtherBySport.enumerated() {
            planner.offerFlatList(region: "sport-\(i)", count: section.games.count)
        }
        return planner.plan
    }

    /// The board's ads (unfolded iPhone Duo, iPad), as cards inside the columns so
    /// they scroll with the games instead of sitting pinned above every column.
    /// The first goes after the third game of the longest column; a second, if the
    /// per-screen cap allows, deep in the next-longest column when it runs to the
    /// list's minimum length. Same budget and no repeated creative, as the list.
    private var boardAdCards: [SportType: BoardInlineCard] {
        guard !subscriptionManager.isPro, AdConfiguration.isEnabled else { return [:] }
        let columns = boardColumns
            .map { (sport: $0.sport, count: $0.liveGames.count + $0.otherGames.count) }
            .filter { $0.count > 0 }
            .sorted { $0.count > $1.count }
        var cards: [SportType: BoardInlineCard] = [:]
        var slot = 0
        for (rank, column) in columns.enumerated() where slot < AdConfiguration.maxAdsPerScreen {
            let afterRow: Int
            if rank == 0 {
                afterRow = 2
            } else {
                guard column.count >= 8 else { break }
                afterRow = AdConfiguration.adaptiveInterval(forGameCount: column.count) - 1
            }
            guard let ad = adManager.adForSlot(slot) else { break }
            cards[column.sport] = BoardInlineCard(afterRow: afterRow, content: AnyView(BoardAdCard(nativeAd: ad)))
            slot += 1
        }
        return cards
    }
    #else
    /// macOS has no AdMob SDK — the day feed never shows ads, so the plan is empty.
    private var classicAdPlan: FeedAdPlan { FeedAdPlan() }
    private var boardAdCards: [SportType: BoardInlineCard] { [:] }
    #endif
}

#Preview {
    DayPage(shouldShowSportsCalProAlert: .constant(false), spotlightGameID: .constant(nil))
        .environment(GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites()))
        .environment(UserDefaultStorage())
        .environment(Favorites())
        .environment(EngagementTracker())
        .environment(SubscriptionManager.shared)
        #if os(iOS)
        .environment(NativeAdManager())
        #endif
}

#if os(macOS)
/// Holds its content at the width it last settled on, while the container's width is
/// animating (an inspector sliding open or shut). SwiftUI otherwise re-measures the
/// whole subtree on every frame of the slide, which dropped frames on the Mac.
/// The content follows the new width once it stops changing; a window being resized
/// by hand follows at once.
struct SettledWidthFrame: ViewModifier {
    /// Used while opening from nothing, until the real width settles.
    var provisionalWidth: CGFloat

    @State private var settledWidth: CGFloat = 0
    @State private var settle: Task<Void, Never>?

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(width: settledWidth > 0 ? settledWidth : max(geometry.size.width, provisionalWidth))
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .clipped()
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    update(to: width)
                }
        }
    }

    private func update(to width: CGFloat) {
        settle?.cancel()
        // Closing: keep the last real width for the next open, don't settle on ~0.
        guard width >= 50 else { return }
        if NSApp.windows.contains(where: \.inLiveResize) {
            settledWidth = width
            return
        }
        if settledWidth == 0, width < provisionalWidth {
            // Opening: lay out at the provisional width now and settle on the real one.
            settledWidth = provisionalWidth
        }
        settle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            settledWidth = width
        }
    }
}
#endif

// MARK: - Board game row

/// One board card's content, a button that selects the game.
///
/// Equatable on what it draws, so a live tick that rebuilds `DayPage.body` doesn't
/// re-run every card on the board: only the cards whose game (or favorite state,
/// date format) changed. What the rows observe themselves (favorites, the view
/// model) still updates them on its own.
private struct BoardGameRow: View, Equatable {
    let gameWithTeams: GameWithTeams
    let isLive: Bool
    let isFavorite: Bool
    let dateFormat: Int
    let showStartTime: Bool
    @Binding var showCountdown: Bool
    @Binding var shouldShowSportsCalProAlert: Bool
    @Binding var sheetType: SheetType?
    let viewModel: GameViewModel
    let favorites: Favorites
    let onSelect: (GameWithTeams) -> Void

    static func == (lhs: BoardGameRow, rhs: BoardGameRow) -> Bool {
        lhs.isLive == rhs.isLive
            && lhs.isFavorite == rhs.isFavorite
            && lhs.dateFormat == rhs.dateFormat
            && lhs.showStartTime == rhs.showStartTime
            && lhs.viewModel === rhs.viewModel
            && lhs.favorites === rhs.favorites
            && lhs.gameWithTeams == rhs.gameWithTeams
    }

    var body: some View {
        let game = gameWithTeams.game

        Button {
            onSelect(gameWithTeams)
        } label: {
            Group {
                if game.isRace {
                    RaceScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                        .environment(viewModel)
                        .environment(favorites)
                } else if game.isCricket {
                    CricketMatchScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                        .environment(viewModel)
                        .environment(favorites)
                } else if game.isTennisMatch {
                    TennisMatchScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                        .environment(viewModel)
                        .environment(favorites)
                } else if game.isIndividualSport {
                    TournamentScoreView(game: game, shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, isLive: isLive)
                        .environment(viewModel)
                        .environment(favorites)
                } else if let homeTeam = gameWithTeams.homeTeam,
                          let awayTeam = gameWithTeams.awayTeam {
                    let isPreGame = game.strStatus == "pre" || game.strStatus == "NS"
                    if let homeScore = Int(game.intHomeScore ?? ""),
                       let awayScore = Int(game.intAwayScore ?? ""),
                       !isPreGame {
                        GameScoreView(
                            homeTeam: homeTeam,
                            awayTeam: awayTeam,
                            homeScore: homeScore,
                            awayScore: awayScore,
                            game: game,
                            shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
                            sheetType: $sheetType,
                            isLive: isLive,
                            navigationDisabled: true
                        )
                        .environment(favorites)
                        .environment(viewModel)
                    } else {
                        UpcomingGameView(
                            homeTeam: homeTeam,
                            awayTeam: awayTeam,
                            game: game,
                            showCountdown: $showCountdown,
                            shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
                            sheetType: $sheetType,
                            dateFormat: dateFormat,
                            isFavorite: isFavorite,
                            navigationDisabled: true
                        )
                        .environment(favorites)
                        .environment(viewModel)
                    }
                }
            }
            // The card's padding lives here, inside the button, and the shape goes on
            // the label: a plain-style button only hit-tests what its label draws, so
            // a click on a card's open space (or its outer margin) did nothing.
            .padding(.horizontal, BoardCardMetrics.contentPadding.width)
            .padding(.vertical, BoardCardMetrics.contentPadding.height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macBoardAffordances(game: game)
    }
}
