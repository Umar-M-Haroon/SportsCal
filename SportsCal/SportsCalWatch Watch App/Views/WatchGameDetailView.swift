//
//  WatchGameDetailView.swift
//  SportsCalWatch
//
//  The team-sport game screen, built for the wrist. Vertical pages the Digital Crown
//  moves through:
//    1. Score: big score in team colours, clock/period, the situation (count, outs
//       and bases; down and distance; power play; runs) and the last play.
//    2. Plays: the latest plays or key events, newest first.
//    3. Box: line score and leaders, compact.
//  Double tap refreshes. Pro users pick the score page's layout (Scorebug, Minimal,
//  Team Colours) in Settings. Sets NSUserActivity for Handoff to iPhone.
//

import SwiftUI
import SportsCalModel
import WatchKit

struct WatchGameDetailView: View {
    /// The game as it was tapped; the screen follows the view model's fresher copy.
    let game: Game
    let teams: [Team]

    @Environment(WatchViewModel.self) private var viewModel
    @AppStorage(WatchLiveLayout.storageKey) private var storedLayout = WatchLiveLayout.scorebug.rawValue
    @AppStorage(WatchProStatus.isProKey, store: WatchProStatus.defaults) private var isPro = false

    @State private var plays: [Play] = []
    @State private var keyEventsOnly = false
    @State private var isRefreshing = false

    private var current: Game { viewModel.current(game) }

    var body: some View {
        WatchGameScreen(
            game: current,
            teams: teams.isEmpty ? viewModel.teams : teams,
            layout: WatchLiveLayout.effective(stored: storedLayout, isPro: isPro || WatchProStatus.isPro()),
            plays: plays,
            keyEventsOnly: $keyEventsOnly
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel(Text("Refresh"))
                // Double tap (Series 9 / Ultra 2 and later) refreshes the score and plays.
                .handGestureShortcut(.primaryAction)
                .disabled(isRefreshing)
            }
        }
        .userActivity("com.komodo.SportsCal.gameDetail") { activity in
            activity.title = "\(game.strAwayTeam) vs \(game.strHomeTeam)"
            activity.isEligibleForHandoff = true
            if let eventID = game.idEvent {
                activity.userInfo = ["eventID": eventID]
                activity.webpageURL = URL(string: "sportscal://game/\(eventID)")
            }
        }
        .task(id: game.idEvent) {
            await loadPlays()
        }
        .onChange(of: current.lastPlay) { _, _ in
            Task { await loadPlays() }
        }
    }

    private func refresh() async {
        isRefreshing = true
        WKInterfaceDevice.current().play(.click)
        if WatchLivePhase.isLive(current) {
            await viewModel.fetchLiveScores()
        } else {
            await viewModel.fetchSchedule()
        }
        await loadPlays()
        isRefreshing = false
    }

    // MARK: - Play-by-play

    private var supportsPlayByPlay: Bool {
        switch game.sportType {
        case .basketball, .nfl, .hockey, .mlb, .soccer: return true
        default: return false
        }
    }

    private func loadPlays() async {
        guard supportsPlayByPlay, let eventID = game.idEvent else { return }
        // Upcoming games have no plays; don't spend a request on them.
        guard WatchLivePhase.isLive(current) || current.isCompleted == true else { return }
        let sportPath: String?
        let leagueSlug: String?
        switch game.sportType {
        case .basketball: (sportPath, leagueSlug) = ("basketball", "nba")
        case .nfl:        (sportPath, leagueSlug) = ("football", "nfl")
        case .hockey:     (sportPath, leagueSlug) = ("hockey", "nhl")
        case .mlb:        (sportPath, leagueSlug) = ("baseball", "mlb")
        case .soccer:
            let soccerLeague = game.idLeague.flatMap { Int($0) }.flatMap { Leagues(rawValue: $0) }?.espnSlug
            (sportPath, leagueSlug) = ("soccer", soccerLeague)
        default:          (sportPath, leagueSlug) = (nil, nil)
        }
        do {
            let cached = try await NetworkHandler.fetchPlayByPlay(eventID: eventID, sport: sportPath, league: leagueSlug)
            plays = cached.plays
        } catch is NetworkHandler.PlayByPlayNotAvailable {
            plays = []
        } catch {
            // Keep whatever is on screen.
        }
    }
}

// MARK: - The screen (data in, no fetching: previewable)

struct WatchGameScreen: View {
    let game: Game
    let teams: [Team]
    let layout: WatchLiveLayout
    let plays: [Play]
    @Binding var keyEventsOnly: Bool

    private var sides: (first: WatchSide, second: WatchSide) { game.watchSides(teams: teams) }
    private var isLive: Bool { WatchLivePhase.isLive(game) }
    private var isFinal: Bool { !isLive && game.isCompleted == true }

    /// The feed: soccer's goals and cards come with the scoreboard; other sports'
    /// rows come from the play-by-play.
    private var feed: [WatchFeedItem] {
        if game.sportType == .soccer {
            let events = WatchPlayFeed.soccerEvents(game.soccerDetails ?? [])
            if keyEventsOnly || plays.isEmpty { return events }
        }
        return keyEventsOnly
            ? WatchPlayFeed.keyEvents(plays, game: game)
            : WatchPlayFeed.recent(plays, game: game)
    }

    private var hasBox: Bool {
        (game.homeLinescores?.isEmpty == false) || (game.homeLeaders?.isEmpty == false)
    }

    var body: some View {
        let feed = self.feed
        TabView {
            WatchScorePage(game: game, sides: sides, layout: layout,
                           lastPlay: (isLive || isFinal) ? WatchPlayFeed.lastPlay(game: game, feed: feed) : nil)
                .navigationTitle(title)
            if !feed.isEmpty || (isLive && !plays.isEmpty) {
                WatchPlayFeedPage(sides: sides, feed: feed, keyEventsOnly: $keyEventsOnly)
                    .navigationTitle(keyEventsOnly ? "Key Events" : "Plays")
            }
            if hasBox {
                WatchBoxPage(game: game, sides: sides)
                    .navigationTitle("Box")
            }
        }
        .tabViewStyle(.verticalPage)
        .containerBackground(WatchGameBackground.gradient(sides: sides, isFinal: isFinal), for: .tabView)
    }

    private var title: String {
        if isLive { return String(localized: "Live") }
        if isFinal { return String(localized: "Final") }
        return String(localized: "Upcoming")
    }
}

enum WatchGameBackground {
    /// A wash of both teams' colours behind every page. Final games go neutral so
    /// they never read as live.
    static func gradient(sides: (first: WatchSide, second: WatchSide), isFinal: Bool) -> LinearGradient {
        guard !isFinal else {
            return LinearGradient(colors: [Color(white: 0.16), .black], startPoint: .top, endPoint: .bottom)
        }
        let first = sides.first.color ?? WatchTokens.surface
        let second = sides.second.color ?? WatchTokens.surface
        return LinearGradient(colors: [first.opacity(0.45), second.opacity(0.3), .black],
                              startPoint: .topLeading, endPoint: .bottom)
    }
}

// MARK: - Page 1: score

struct WatchScorePage: View {
    let game: Game
    let sides: (first: WatchSide, second: WatchSide)
    let layout: WatchLiveLayout
    let lastPlay: String?
    /// False for snapshots (ImageRenderer can't draw a ScrollView).
    var scrolls = true

    private var isLive: Bool { WatchLivePhase.isLive(game) }
    private var isFinal: Bool { !isLive && game.isCompleted == true }
    private var showsScores: Bool { isLive || game.isCompleted == true }
    private var possession: GameSituation.Side? { isLive ? WatchSituationText.possession(for: game) : nil }

    private var phase: WatchStatusChip.Phase {
        if isLive {
            if game.sportType == .cricket { return .live(game.cricketStatusText) }
            return .live(game.displayStatus)
        }
        if isFinal { return .final(game.displayStatus ?? String(localized: "Final")) }
        return .upcoming(game.standardDate)
    }

    var body: some View {
        WatchPageScroll(enabled: scrolls) {
            VStack(spacing: 8) {
                switch layout {
                case .scorebug: scorebug
                case .minimal: minimal
                case .teamColours: teamColours
                }
                if isLive { situation }
                if let lastPlay {
                    lastPlayCard(lastPlay)
                }
                if !showsScores, let venue = game.venueName {
                    Label(venue, systemImage: "mappin.and.ellipse")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(WatchTokens.inkSoft)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: Scorebug (free)

    private var scorebug: some View {
        VStack(spacing: 6) {
            WatchStatusChip(phase: phase)
            VStack(spacing: 3) {
                scorebugRow(sides.first)
                scorebugRow(sides.second)
            }
        }
    }

    private var isLevel: Bool { sides.first.score == sides.second.score }

    private func scorebugRow(_ side: WatchSide) -> some View {
        let slab = WatchTeamColor.slab(side.colorHex)
        let trails = showsScores && !side.isAhead && !isLevel
        return HStack(spacing: 6) {
            Text(side.code)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(slab.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 50, height: 30)
                .background(slab.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if possession == side.side { WatchPossessionMark(sport: game.sportType) }
                    if side.redCards > 0 {
                        RoundedRectangle(cornerRadius: 1).fill(.red).frame(width: 5, height: 8)
                    }
                }
                if let timeouts = side.timeouts, isLive {
                    WatchTimeoutPips(count: timeouts, tint: WatchTokens.ink)
                } else if !showsScores, let record = side.record {
                    Text(record)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(WatchTokens.inkSoft)
                }
            }
            Spacer(minLength: 2)
            if showsScores {
                if isFinal, side.isAhead {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(side.color ?? WatchTokens.ink)
                }
                Text(side.score)
                    .font(.system(size: game.isCricket ? 20 : 30, weight: side.isAhead ? .heavy : .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(trails ? WatchTokens.inkSoft : WatchTokens.ink)
                    .contentTransition(.numericText())
            }
        }
        .opacity(isFinal && trails ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(side.name) \(showsScores ? side.score : "")"))
    }

    // MARK: Minimal (Pro)

    private var minimal: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                minimalColumn(sides.first)
                Text("–")
                    .font(.system(size: 22, weight: .light, design: .rounded))
                    .foregroundStyle(WatchTokens.inkFaint)
                minimalColumn(sides.second)
            }
            // The leader's colour as a hairline; neutral when level.
            Capsule()
                .fill(leader?.color ?? WatchTokens.inkFaint)
                .frame(height: 2)
                .padding(.horizontal, 20)
            WatchStatusChip(phase: phase)
        }
    }

    private func minimalColumn(_ side: WatchSide) -> some View {
        VStack(spacing: 0) {
            Text(showsScores ? side.score : "–")
                .font(.system(size: game.isCricket ? 24 : 40, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(showsScores && leader != nil && leader != side ? WatchTokens.inkSoft : WatchTokens.ink)
                .contentTransition(.numericText())
            HStack(spacing: 2) {
                if possession == side.side { WatchPossessionMark(sport: game.sportType) }
                Text(side.code)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(WatchTokens.inkSoft)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Team Colours (Pro)

    private var teamColours: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                colourHalf(sides.first)
                colourHalf(sides.second)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            WatchStatusChip(phase: phase)
        }
    }

    private func colourHalf(_ side: WatchSide) -> some View {
        let slab = WatchTeamColor.slab(side.colorHex)
        return VStack(spacing: 2) {
            HStack(spacing: 2) {
                if possession == side.side { WatchPossessionMark(sport: game.sportType) }
                Text(side.code)
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
            }
            if showsScores {
                Text(side.score)
                    .font(.system(size: game.isCricket ? 20 : 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
            }
        }
        .foregroundStyle(slab.ink)
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(slab.fill.opacity(isFinal && !side.isAhead ? 0.5 : 1))
    }

    private var leader: WatchSide? {
        sides.first.isAhead ? sides.first : (sides.second.isAhead ? sides.second : nil)
    }

    // MARK: Situation

    @ViewBuilder
    private var situation: some View {
        let names = (home: sides.first.side == .home ? sides.first.code : sides.second.code,
                     away: sides.first.side == .away ? sides.first.code : sides.second.code)
        let line = WatchSituationText.line(for: game, sides: names)
        let s = game.situation
        let winProbability = WatchSituationText.winProbability(for: game, sides: names)
        if game.sportType == .mlb, let s, s.hasBaseballState {
            HStack(spacing: 10) {
                WatchBasesView(onFirst: s.onFirst == true, onSecond: s.onSecond == true,
                               onThird: s.onThird == true, outs: s.outs)
                VStack(alignment: .leading, spacing: 1) {
                    if let line { Text(line).font(.system(size: 12, weight: .semibold, design: .rounded)) }
                    if let batter = s.batter {
                        Text("AB \(batter)")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(WatchTokens.inkSoft)
                            .lineLimit(1)
                    }
                    if let pitcher = s.pitcher {
                        Text("P \(pitcher)")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(WatchTokens.inkSoft)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .situationCard()
        } else if game.sportType == .nfl, let s, s.hasFootballState {
            VStack(alignment: .leading, spacing: 4) {
                if let line {
                    Text(line)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(s.isRedZone == true ? WatchTokens.live : WatchTokens.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                if let yard = s.yardLine {
                    let possessor = s.possession == sides.first.side ? sides.first : sides.second
                    WatchFieldStrip(yardLine: yard, possession: s.possession, isRedZone: s.isRedZone == true,
                                    tint: possessor.color ?? WatchTokens.ink)
                }
            }
            .situationCard()
        } else if line != nil || winProbability != nil {
            HStack {
                if let line {
                    Text(line)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                if let winProbability {
                    Text(winProbability)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(WatchTokens.inkSoft)
                }
            }
            .situationCard()
        }
    }

    private func lastPlayCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(isFinal ? "LAST PLAY" : "NOW")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(WatchTokens.inkFaint)
            Text(text)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(WatchTokens.ink)
                .lineLimit(3)
        }
        .situationCard()
    }
}

/// A page's vertical scroll, switchable off for snapshots.
struct WatchPageScroll<Content: View>: View {
    let enabled: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if enabled {
            ScrollView { content }
        } else {
            content
        }
    }
}

extension View {
    /// The glass card the situation and last play sit on.
    func situationCard() -> some View {
        padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Page 2: plays

struct WatchPlayFeedPage: View {
    let sides: (first: WatchSide, second: WatchSide)
    let feed: [WatchFeedItem]
    @Binding var keyEventsOnly: Bool
    /// False for snapshots (ImageRenderer can't draw a ScrollView).
    var scrolls = true

    var body: some View {
        WatchPageScroll(enabled: scrolls) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Show", selection: $keyEventsOnly) {
                    Text("All plays").tag(false)
                    Text("Key events").tag(true)
                }
                if feed.isEmpty {
                    Text(keyEventsOnly ? "No scoring yet" : "No plays yet")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(WatchTokens.inkSoft)
                }
                ForEach(feed) { item in
                    WatchFeedRow(item: item, sideColor: color(for: item))
                    if item.id != feed.last?.id { Divider().opacity(0.4) }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func color(for item: WatchFeedItem) -> Color? {
        guard let side = item.side else { return nil }
        return side == sides.first.side ? sides.first.color : sides.second.color
    }
}

// MARK: - Page 3: box

struct WatchBoxPage: View {
    let game: Game
    let sides: (first: WatchSide, second: WatchSide)
    /// False for snapshots (ImageRenderer can't draw a ScrollView).
    var scrolls = true

    var body: some View {
        WatchPageScroll(enabled: scrolls) {
            VStack(alignment: .leading, spacing: 10) {
                if let home = game.homeLinescores, let away = game.awayLinescores, !home.isEmpty {
                    lineScore(home: home, away: away)
                }
                if let home = game.homeLeaders, let away = game.awayLeaders, !home.isEmpty {
                    leaders(home: home, away: away)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func lineScore(home: [Double], away: [Double]) -> some View {
        let count = max(home.count, away.count)
        let rows = [sides.first, sides.second]
        // Regulation fits; extra innings / overtimes scroll sideways.
        let grid = Group {
            Grid(horizontalSpacing: 6, verticalSpacing: 3) {
                GridRow {
                    Text("")
                    ForEach(0..<count, id: \.self) { index in
                        Text(game.periodLabel(index + 1))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WatchTokens.inkFaint)
                    }
                    Text("T").font(.system(size: 9, weight: .bold))
                }
                ForEach(rows, id: \.code) { side in
                    let values = side.side == .home ? home : away
                    GridRow {
                        Text(side.code)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(side.color ?? WatchTokens.ink)
                            .gridColumnAlignment(.leading)
                        ForEach(0..<count, id: \.self) { index in
                            Text(index < values.count ? "\(Int(values[index]))" : "-")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(WatchTokens.inkSoft)
                        }
                        Text(side.score)
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                }
            }
        }
        return Group {
            if scrolls {
                ScrollView(.horizontal, showsIndicators: false) { grid }
            } else {
                grid
            }
        }
    }

    private func leaders(home: [GameLeader], away: [GameLeader]) -> some View {
        let ordered = sides.first.side == .home ? (first: home, second: away) : (first: away, second: home)
        return VStack(alignment: .leading, spacing: 6) {
            Text("LEADERS")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(WatchTokens.inkFaint)
            ForEach(Array(ordered.first.prefix(3).enumerated()), id: \.offset) { index, leader in
                VStack(alignment: .leading, spacing: 2) {
                    Text(leader.categoryDisplay.uppercased())
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WatchTokens.inkFaint)
                    leaderLine(leader, color: sides.first.color)
                    if index < ordered.second.count {
                        leaderLine(ordered.second[index], color: sides.second.color)
                    }
                }
            }
        }
    }

    private func leaderLine(_ leader: GameLeader, color: Color?) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color ?? WatchTokens.inkFaint).frame(width: 3, height: 12)
            Text(leader.playerName)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(leader.displayValue)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(WatchTokens.inkSoft)
                .lineLimit(1)
        }
    }
}

// MARK: - Previews

#Preview("NBA live · Scorebug") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nbaLive, teams: [], layout: .scorebug,
                        plays: WatchPreviewData.nbaPlays, keyEventsOnly: .constant(false))
    }
}

#Preview("NBA live · Minimal (Pro)") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nbaLive, teams: [], layout: .minimal,
                        plays: WatchPreviewData.nbaPlays, keyEventsOnly: .constant(false))
    }
}

#Preview("NBA live · Team Colours (Pro)") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nbaLive, teams: [], layout: .teamColours,
                        plays: WatchPreviewData.nbaPlays, keyEventsOnly: .constant(false))
    }
}

#Preview("NFL live · red zone") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nflLive, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("MLB live · bases") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.mlbLive, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("NHL live · power play") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nhlLive, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("Soccer live · events") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.soccerLive, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("NBA final") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.nbaFinal, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("Upcoming") {
    NavigationStack {
        WatchGameScreen(game: WatchPreviewData.upcoming, teams: [], layout: .scorebug, plays: [], keyEventsOnly: .constant(false))
    }
}

#Preview("Play feed page") {
    NavigationStack {
        WatchPlayFeedPage(sides: WatchPreviewData.nbaLive.watchSides(teams: []),
                          feed: WatchPlayFeed.recent(WatchPreviewData.nbaPlays, game: WatchPreviewData.nbaLive),
                          keyEventsOnly: .constant(false))
    }
}
