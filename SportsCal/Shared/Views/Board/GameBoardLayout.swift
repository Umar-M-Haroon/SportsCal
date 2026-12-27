//
//  GameBoardLayout.swift
//  SportsCal (iOS)
//

import SwiftUI
import SportsCalModel

struct BoardColumn: Identifiable {
    var id: SportType { sport }
    let sport: SportType
    let liveGames: [GameWithTeams]
    let otherGames: [GameWithTeams]
    let nextGameDate: Date?
    /// The sport's games on `nextGameDate`, for an empty column's preview.
    var upcomingGames: [GameWithTeams] = []

    var isEmpty: Bool { liveGames.isEmpty && otherGames.isEmpty }

    /// The column with its live games moved out to the board's live strip.
    var withoutLiveGames: BoardColumn {
        BoardColumn(sport: sport, liveGames: [], otherGames: otherGames,
                    nextGameDate: nextGameDate, upcomingGames: upcomingGames)
    }

    /// Soccer and cricket split their column by competition, like the day list.
    var groupsByCompetition: Bool { sport == .soccer || sport == .cricket }

    /// The column's games in display order: one untitled section for most sports,
    /// one per competition for soccer and cricket. The board draws these and the
    /// Mac's ⌥↑/⌥↓ selection and print walk them, so all three agree on order.
    func sections(favorites: Favorites) -> [BoardColumnSection] {
        guard groupsByCompetition, !isEmpty else {
            return [BoardColumnSection(league: nil, liveGames: liveGames, otherGames: otherGames)]
        }
        let all = liveGames + otherGames
        let favoriteLeagues = Set(all.filter { favorites.contains($0.game) }.compactMap(\.game.knownLeague))
        let groups = CompetitionGrouping.group(all, favoriteLeagues: favoriteLeagues)
        let liveIDs = Set(liveGames.map(\.id))
        var sections = groups.map { group in
            BoardColumnSection(
                league: group.league,
                liveGames: group.matches.filter { liveIDs.contains($0.id) },
                otherGames: group.matches.filter { !liveIDs.contains($0.id) }
            )
        }
        // Games without a known league can't be grouped; keep them at the end.
        let unknown = all.filter { $0.game.knownLeague == nil }
        if !unknown.isEmpty {
            sections.append(BoardColumnSection(
                league: nil,
                liveGames: unknown.filter { liveIDs.contains($0.id) },
                otherGames: unknown.filter { !liveIDs.contains($0.id) }
            ))
        }
        return sections
    }
}

extension BoardColumn {
    /// Live-strip order: favorites first.
    static func liveStripOrder(_ live: [GameWithTeams], favorites: Favorites) -> [GameWithTeams] {
        live.sorted { favorites.contains($0.game) && !favorites.contains($1.game) }
    }

    /// Every board card in the order GameBoardLayout draws it: the live strip
    /// (when live games lead), then each column's sections top to bottom.
    static func displayOrder(_ columns: [BoardColumn], liveFirst: Bool, favorites: Favorites) -> [GameWithTeams] {
        let live = liveFirst ? columns.flatMap(\.liveGames) : []
        let columnGames = columns.flatMap { column in
            let shown = live.isEmpty ? column : column.withoutLiveGames
            return shown.sections(favorites: favorites).flatMap { $0.liveGames + $0.otherGames }
        }
        return liveStripOrder(live, favorites: favorites) + columnGames
    }
}

/// A run of games inside a board column, under an optional competition subheading.
struct BoardColumnSection: Identifiable {
    /// Nil for an ungrouped sport (no subheading).
    let league: Leagues?
    let liveGames: [GameWithTeams]
    let otherGames: [GameWithTeams]

    var id: String { league.map { String($0.rawValue) } ?? "ungrouped" }
    var count: Int { liveGames.count + otherGames.count }
}

/// Orders a day's soccer or cricket matches into competitions. Shared by the
/// day list (DayPage) and the board's columns.
enum CompetitionGrouping {
    /// Competitions with a favourite team playing first, then the big leagues
    /// (`Leagues.competitionDisplayRank`), then the order they first kick off.
    /// Games without a known league are dropped.
    static func group(_ games: [GameWithTeams], favoriteLeagues: Set<Leagues>) -> [(league: Leagues, matches: [GameWithTeams])] {
        var result: [(league: Leagues, matches: [GameWithTeams])] = []
        var seen: [Leagues: Int] = [:]
        for gwt in games {
            guard let league = gwt.game.knownLeague else { continue }
            if let index = seen[league] {
                result[index].matches.append(gwt)
            } else {
                seen[league] = result.count
                result.append((league: league, matches: [gwt]))
            }
        }
        return result.enumerated().sorted { lhs, rhs in
            let lFav = favoriteLeagues.contains(lhs.element.league), rFav = favoriteLeagues.contains(rhs.element.league)
            if lFav != rFav { return lFav }
            let lRank = lhs.element.league.competitionDisplayRank ?? .max
            let rRank = rhs.element.league.competitionDisplayRank ?? .max
            return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

/// How the Mac board shows a sport with nothing on the selected day. Sports with
/// games always come first; this only decides what the rest look like.
enum BoardEmptyStyle: String, CaseIterable, Identifiable {
    /// A full-width column with the next game date (iOS never shows these).
    case column
    /// A narrow strip at the end: icon and next date.
    case rail
    /// One summary strip above the board, a chip per sport.
    case tray

    var id: String { rawValue }

    /// The choices offered in the Games menu.
    static let menuChoices: [BoardEmptyStyle] = [.rail, .tray]

    var title: String {
        switch self {
        case .column: String(localized: "Full Columns")
        case .rail: String(localized: "Narrow Rails")
        case .tray: String(localized: "Summary Strip")
        }
    }
}

/// A card shown inside a board column after one of its games, scrolling with it.
struct BoardInlineCard {
    /// Index of the game (across the column's sections) the card follows;
    /// past the end, the card goes last.
    let afterRow: Int
    let content: AnyView
}

struct GameBoardLayout<GameContent: View>: View {
    let columns: [BoardColumn]
    let favorites: Favorites
    let onJumpToDate: (Date) -> Void
    /// Drag a column header onto another column to reorder sports. Receives
    /// (movedSport, targetSport). Nil disables reordering (e.g. on iOS).
    var onMoveSport: ((SportType, SportType) -> Void)? = nil
    /// Turns a sport off from an empty rail/chip's context menu.
    var onHideSport: ((SportType) -> Void)? = nil
    /// Extra cards placed inside a sport's column (the iOS board's ads).
    var inlineCards: [SportType: BoardInlineCard] = [:]
    @ViewBuilder let gameContent: (GameWithTeams, Bool) -> GameContent

    #if os(macOS)
    @AppStorage("board.emptyStyle") private var emptyStyle: BoardEmptyStyle = .rail
    /// Live games in a strip across the top instead of inside their columns.
    @AppStorage("board.liveFirst") private var liveFirst = true
    /// The empty sport whose next game day is peeked in a popover.
    @State private var peekedSport: SportType?
    #else
    private let emptyStyle: BoardEmptyStyle = .column
    private let liveFirst = false
    @State private var peekedSport: SportType?
    #endif
    /// The board's horizontal position, for the Mac's edge arrows.
    @State private var boardScroll = ScrollPosition(idType: SportType.self)
    /// Whether columns are hidden past each edge (drives the arrows).
    @State private var hiddenEdges = HiddenEdges()
    #if os(macOS)
    /// The board width the columns are sized for. It trails the live width while the
    /// inspector slides in or out, so the columns hold still instead of re-measuring
    /// every card on every frame (that was ~60 full-board layouts per toggle).
    @State private var settledWidth: CGFloat = 0
    @State private var widthSettle: Task<Void, Never>?
    #endif
    /// Live scroll metrics, written every scroll frame. A plain box, not observed,
    /// so scrolling doesn't re-render the board.
    @State private var scrollMetrics = ScrollMetrics()

    struct HiddenEdges: Equatable {
        var leading = false
        var trailing = false
    }

    final class ScrollMetrics {
        /// On macOS 26 the board scrolls beneath the sidebar; this is how far its
        /// visible leading edge sits from the scroll view's own.
        var leadingInset: CGFloat = 0
        var containerWidth: CGFloat = 0
        /// Columns at least half on screen, as SwiftUI reports them.
        var visibleIDs: [SportType] = []
        /// The leading column when the board's width started changing (an inspector
        /// sliding, a resize), restored once the width settles.
        var leadingBeforeWidthChange: SportType?
    }

    struct ScrollSnapshot: Equatable {
        var leadingInset: CGFloat
        var containerWidth: CGFloat
        var edges: HiddenEdges
    }

    private static var railWidth: CGFloat { 76 }

    var body: some View {
        // Live-first: every live game moves to the strip, and the columns keep only
        // upcoming and finished games, so nothing shows twice.
        let liveStrip = liveFirst ? columns.flatMap(\.liveGames) : []
        let columns = liveStrip.isEmpty ? self.columns : self.columns.map(\.withoutLiveGames)
        let filled = columns.filter { !$0.isEmpty }
        // Rails and chips are for "not today": an off-season sport with nothing
        // scheduled stays out of the board and is still a click away in the sidebar.
        let empty = columns.filter { $0.isEmpty && ($0.nextGameDate != nil || emptyStyle == .column) }
        VStack(spacing: 0) {
            if !liveStrip.isEmpty {
                liveStripView(liveStrip)
            }
            if emptyStyle == .tray, !empty.isEmpty {
                emptyTray(empty)
            }
            GeometryReader { geometry in
                let fullColumns: [BoardColumn] = switch emptyStyle {
                case .column: filled + empty
                case .rail, .tray: filled
                }
                let rails = emptyStyle == .rail ? empty : []
                // Rails trail the columns in the same scroll, so only make room for
                // them when every column fits beside them; otherwise size for whole
                // columns and let the rails scroll in after the last one.
                let railsWidth = CGFloat(rails.count) * (Self.railWidth + 12)
                #if os(macOS)
                let boardWidth = settledWidth > 0 ? settledWidth : geometry.size.width
                #else
                let boardWidth = geometry.size.width
                #endif
                let columnWidth = allColumnsFit(availableWidth: boardWidth - railsWidth,
                                                columnCount: fullColumns.count)
                    ? computeColumnWidth(availableWidth: boardWidth - railsWidth,
                                         columnCount: fullColumns.count)
                    : computeColumnWidth(availableWidth: boardWidth,
                                         columnCount: fullColumns.count)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(fullColumns) { column in
                            SportColumnView(
                                sport: column.sport,
                                sections: column.sections(favorites: favorites),
                                favorites: favorites,
                                nextGameDate: column.nextGameDate,
                                onJumpToDate: onJumpToDate,
                                inlineCard: inlineCards[column.sport],
                                gameContent: gameContent
                            )
                            .frame(width: columnWidth)
                            .dropDestination(for: String.self) { items, _ in
                                guard let onMoveSport,
                                      let raw = items.first,
                                      let source = SportType(rawValue: raw),
                                      source != column.sport else { return false }
                                onMoveSport(source, column.sport)
                                return true
                            }
                        }
                        ForEach(rails) { column in
                            emptyRail(column)
                                .frame(width: Self.railWidth)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                }
                // Rest on whole columns, never half of one.
                .scrollTargetBehavior(.viewAligned)
                .tracksBoardScrolling()
                .scrollPosition($boardScroll)
                // A different set of columns (favorites only, a filter, another day)
                // starts fresh from the first one: carrying the old position over got
                // re-pinned half under the sidebar.
                .id(fullColumns.map(\.id) + rails.map(\.id))
                .onScrollGeometryChange(for: ScrollSnapshot.self) { geometry in
                    let leading = geometry.contentInsets.leading
                    let visibleEnd = geometry.contentOffset.x + geometry.containerSize.width - geometry.contentInsets.trailing
                    return ScrollSnapshot(
                        leadingInset: leading,
                        containerWidth: geometry.containerSize.width,
                        edges: HiddenEdges(
                            leading: geometry.contentOffset.x + leading > 4,
                            trailing: visibleEnd < geometry.contentSize.width - 4
                        )
                    )
                } action: { _, snapshot in
                    scrollMetrics.leadingInset = snapshot.leadingInset
                    scrollMetrics.containerWidth = snapshot.containerWidth
                    if snapshot.edges != hiddenEdges { hiddenEdges = snapshot.edges }
                }
                .onScrollTargetVisibilityChange(idType: SportType.self, threshold: 0.5) { ids in
                    scrollMetrics.visibleIDs = ids
                }
                #if os(macOS)
                // No swipe on a mouse and the scroller is hidden: without these a
                // narrow window gives no hint that more sports sit to the side.
                .overlay(alignment: .leading) {
                    if hiddenEdges.leading {
                        pageButton(systemImage: "chevron.left", help: "Previous sports") {
                            page(by: -1, ids: fullColumns.map(\.id) + rails.map(\.id), columnWidth: columnWidth, columnCount: fullColumns.count)
                        }
                    }
                }
                .overlay(alignment: .trailing) {
                    if hiddenEdges.trailing {
                        pageButton(systemImage: "chevron.right", help: "More sports") {
                            page(by: 1, ids: fullColumns.map(\.id) + rails.map(\.id), columnWidth: columnWidth, columnCount: fullColumns.count)
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: hiddenEdges)
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    settleWidth(width)
                }
                // Opening the inspector narrows the columns; settle back onto a whole one.
                .onChange(of: columnWidth) { _, newWidth in
                    // After the scroll view reports its new geometry: snapping against
                    // the old scroll limit got clamped and left a column half hidden.
                    let ids = fullColumns.map(\.id) + rails.map(\.id)
                    let anchor = scrollMetrics.leadingBeforeWidthChange
                    scrollMetrics.leadingBeforeWidthChange = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(60))
                        if let anchor, let index = ids.firstIndex(of: anchor), index > 0 {
                            boardScroll.scrollTo(id: anchor, anchor: .leading)
                        } else {
                            boardScroll.scrollTo(edge: .leading)
                        }
                    }
                }
                #endif
            }
        }
    }

    #if os(macOS)
    /// Follows the live board width after it stops changing. A window being resized
    /// by hand follows at once, so the columns track the drag.
    private func settleWidth(_ width: CGFloat) {
        widthSettle?.cancel()
        // Remember what led the board before this change, once per change.
        if scrollMetrics.leadingBeforeWidthChange == nil {
            scrollMetrics.leadingBeforeWidthChange = scrollMetrics.visibleIDs.first
        }
        if settledWidth == 0 || NSApp.windows.contains(where: \.inLiveResize) {
            settledWidth = width
            return
        }
        widthSettle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            settledWidth = width
        }
    }

    private func pageButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 30, height: 30)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .help(help)
        .padding(.horizontal, 6)
        .transition(.opacity)
    }

    /// Scrolls `delta` whole columns from the first one on screen, by column ID (the
    /// reported offset and inset don't track where the content sits across resizes
    /// and inspector changes, so offset maths parked columns half hidden).
    private func page(by delta: Int, ids: [SportType], columnWidth: CGFloat, columnCount: Int, animated: Bool = true) {
        guard !ids.isEmpty else { return }
        let current = ids.firstIndex(where: scrollMetrics.visibleIDs.contains) ?? 0
        let target = min(max(current + delta, 0), ids.count - 1)
        let move = {
            if delta > 0, target >= columnCount {
                boardScroll.scrollTo(edge: .trailing)
            } else if target == 0 {
                boardScroll.scrollTo(edge: .leading)
            } else {
                boardScroll.scrollTo(id: ids[target], anchor: .leading)
            }
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.25), move)
        } else {
            move()
        }
    }
    #endif

    /// Live games across every sport, favorites first.
    private func liveStripView(_ live: [GameWithTeams]) -> some View {
        let ordered = BoardColumn.liveStripOrder(live, favorites: favorites)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text("Live")
                    .fontWeight(.semibold)
                Text("\(live.count)")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(ordered) { gwt in
                        BoardGameCard(gameID: gwt.id, isFavorite: favorites.contains(gwt.game), isLive: true) {
                            gameContent(gwt, true)
                        }
                        // Whole cards only: share the strip's width between as
                        // many ~290pt cards as fit, so none is cut at the edge.
                        .containerRelativeFrame(.horizontal) { length, _ in
                            Self.liveCardWidth(stripWidth: length)
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollTargetBehavior(.viewAligned)
            .tracksBoardScrolling()
            // A horizontal ScrollView takes all the height it's offered; hug the cards.
            .fixedSize(horizontal: false, vertical: true)
        }
        // The same panel as a sport column, so the cards stand off the window.
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    /// A narrow strip for a sport with no games: icon, name, next date.
    private func emptyRail(_ column: BoardColumn) -> some View {
        Button {
            peekedSport = column.sport
        } label: {
            VStack(spacing: 10) {
                Image(systemName: column.sport.systemImage)
                    .font(.title3)
                    .foregroundStyle(column.sport.color)
                Text(column.sport.displayName)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Divider()
                if let date = column.nextGameDate {
                    VStack(spacing: 2) {
                        Text("Next")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.caption)
                            .fontWeight(.medium)
                        Text(date.formatted(.dateTime.day()))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(column.sport.color)
                    }
                } else {
                    Text("None scheduled")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(column.nextGameDate == nil)
        .help(column.nextGameDate.map { "No \(column.sport.displayName) today. Next game \($0.formatted(date: .complete, time: .omitted))" } ?? "")
        .modifier(EmptySportActions(
            column: column,
            peekedSport: $peekedSport,
            firstSport: columns.first?.sport,
            onJumpToDate: onJumpToDate,
            onMoveSport: onMoveSport,
            onHideSport: onHideSport,
            peek: { peekView(column) }
        ))
    }

    /// The next game day as real board cards. Clicking one shows it in the
    /// inspector beside today's board.
    private func peekView(_ column: BoardColumn) -> AnyView {
        AnyView(NextGameDayPeek(
            column: column,
            favorites: favorites,
            card: { gwt in
                AnyView(
                    BoardGameCard(gameID: gwt.id, isFavorite: favorites.contains(gwt.game), isLive: false) {
                        gameContent(gwt, false)
                    }
                    .simultaneousGesture(TapGesture().onEnded { peekedSport = nil })
                )
            },
            goToDay: { date in
                peekedSport = nil
                onJumpToDate(date)
            }
        ))
    }


    /// One line above the board listing the sports with nothing today.
    private func emptyTray(_ empty: [BoardColumn]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("No games today")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(empty) { column in
                    Button {
                        peekedSport = column.sport
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: column.sport.systemImage)
                                .foregroundStyle(column.sport.color)
                            Text(column.sport.displayName)
                                .fontWeight(.medium)
                            if let date = column.nextGameDate {
                                Text("next \(date.formatted(.dateTime.weekday(.abbreviated).day()))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(EmptySportActions(
                        column: column,
                        peekedSport: $peekedSport,
                        firstSport: columns.first?.sport,
                        onJumpToDate: onJumpToDate,
                        onMoveSport: onMoveSport,
                        onHideSport: onHideSport,
                        peek: { peekView(column) }
                    ))
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 10)
    }

    static func liveCardWidth(stripWidth: CGFloat) -> CGFloat {
        let inset: CGFloat = 16, spacing: CGFloat = 10, minimum: CGFloat = 290
        let content = stripWidth - inset
        let fittable = max(1, Int((content + spacing) / (minimum + spacing)))
        return (content - CGFloat(fittable - 1) * spacing) / CGFloat(fittable)
    }

    private static var columnPadding: CGFloat { 32 }
    private static var columnSpacing: CGFloat { 12 }
    #if os(macOS)
    private static var minimumColumnWidth: CGFloat { 300 }
    #else
    private static var minimumColumnWidth: CGFloat { 280 }
    #endif

    private func fittableColumns(availableWidth: CGFloat) -> Int {
        let content = availableWidth - Self.columnPadding
        return max(1, Int((content + Self.columnSpacing) / (Self.minimumColumnWidth + Self.columnSpacing)))
    }

    private func allColumnsFit(availableWidth: CGFloat, columnCount: Int) -> Bool {
        columnCount <= fittableColumns(availableWidth: availableWidth)
            && availableWidth - Self.columnPadding >= Self.minimumColumnWidth
    }

    private func computeColumnWidth(availableWidth: CGFloat, columnCount: Int) -> CGFloat {
        guard columnCount > 0 else { return 300 }
        let spacing = Self.columnSpacing
        // Fit as many whole columns as the width allows and share the width between
        // them, so the last visible column is never cut off at the window's (or the
        // Mac inspector's) edge; the rest scroll in whole columns.
        let content = availableWidth - Self.columnPadding
        let fittable = fittableColumns(availableWidth: availableWidth)
        let shown = min(columnCount, fittable)
        return (content - CGFloat(shown - 1) * spacing) / CGFloat(shown)
    }
}

/// Peek popover + context menu shared by an empty sport's rail and chip.
private struct EmptySportActions: ViewModifier {
    let column: BoardColumn
    @Binding var peekedSport: SportType?
    let firstSport: SportType?
    let onJumpToDate: (Date) -> Void
    let onMoveSport: ((SportType, SportType) -> Void)?
    let onHideSport: ((SportType) -> Void)?
    let peek: () -> AnyView

    private var isPeeking: Binding<Bool> {
        Binding(
            get: { peekedSport == column.sport },
            set: { if !$0, peekedSport == column.sport { peekedSport = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .popover(isPresented: isPeeking, arrowEdge: .bottom) { peek() }
            .contextMenu {
                if let date = column.nextGameDate {
                    Button("Go to \(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))") {
                        onJumpToDate(date)
                    }
                }
                if let onMoveSport, let firstSport, firstSport != column.sport {
                    Button("Move to Front") { onMoveSport(column.sport, firstSport) }
                }
                if let onHideSport {
                    Divider()
                    Button("Hide \(column.sport.displayName)") { onHideSport(column.sport) }
                }
            }
    }
}

/// The sport's next game day, without moving the board off today.
private struct NextGameDayPeek: View {
    let column: BoardColumn
    let favorites: Favorites
    let card: (GameWithTeams) -> AnyView
    let goToDay: (Date) -> Void

    private static let limit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

            if column.upcomingGames.isEmpty {
                Text("No games listed yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        // Favorites first: the game you care about leads the peek.
                        ForEach(ordered.prefix(Self.limit)) { gwt in card(gwt) }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let date = column.nextGameDate {
                Divider().padding(.top, 10)
                HStack {
                    if column.upcomingGames.count > Self.limit {
                        Text("+\(column.upcomingGames.count - Self.limit) more")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        goToDay(date)
                    } label: {
                        Label("Go to \(date.formatted(.dateTime.weekday(.wide)))", systemImage: "arrow.right")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .frame(width: 360)
        // The popover hands keyboard focus to its first card, which drew a focus
        // ring around it as if it were selected.
        .focusEffectDisabled()
    }

    private var ordered: [GameWithTeams] {
        column.upcomingGames.sorted { favorites.contains($0.game) && !favorites.contains($1.game) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: column.sport.systemImage)
                .foregroundStyle(column.sport.color)
            VStack(alignment: .leading, spacing: 1) {
                Text("Next \(column.sport.displayName)")
                    .font(.headline)
                if let date = column.nextGameDate {
                    Text(subtitle(for: date))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    /// "Thursday, Nov 19 · in 2 days · 1 game"
    private func subtitle(for date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: date)).day ?? 0
        let relative = switch days {
        case 1: "tomorrow"
        case 2...6: String(localized: "in \(days) days")
        default: date.formatted(.relative(presentation: .named))
        }
        let count = column.upcomingGames.count
        let games = count == 1 ? "1 game" : "\(count) games"
        return String(localized: "\(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) · \(relative) · \(games)")
    }
}

