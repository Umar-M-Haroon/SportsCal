//
//  WorldCupHeroCard.swift
//  SportsCal
//
//  The Games-tab World Cup hero: a self-contained mint module that carries the
//  whole tournament — featured match marquee, also-live rows, a fixture ticker
//  for the rest of the matchday, and a horizontal rail of compact group tables.
//  State-aware: leads with the live marquee when matches are in play, the next
//  kickoff when nothing is, and a results recap once the matchday is done.
//  Tapping an "also live" row switches it into the marquee slot.
//

import SwiftUI
import SportsCalModel

// MARK: - World Cup palette

private extension Color {
    /// Soft mint accent — the World Cup's signature color.
    static let wcMint = Color.app(.soccer)
    /// Tinted green hero surface.
    static let wcSurface = Color(light: "#E9F2EB", dark: "#14201B")
    /// Hairline on mint surfaces.
    static let wcLine = Color.app(.soccer).opacity(0.25)
    /// Ink on a solid mint fill (the Following pill).
    static let wcMintInk = Color(light: "#FFFFFF", dark: "#06231A")
}

// MARK: - Diacritic folding (cached)

/// `String.folding(options: .diacriticInsensitive)` runs Unicode normalization +
/// a fresh allocation on every call. The tricode helpers below (`wcCode`,
/// `teamCode`) run per fixture/standings row on every hero render, so the same
/// nation names get folded dozens of times per frame on the main thread —
/// the one symbolicated frame in the WC hero hang reports. Memoize the stable
/// name→folded mapping. `NSCache` is thread-safe, so no actor isolation is
/// needed; the result depends only on the (rarely-changing) current locale.
private let wcFoldCache = NSCache<NSString, NSString>()
private func wcFolded(_ s: String) -> String {
    if let hit = wcFoldCache.object(forKey: s as NSString) { return hit as String }
    let folded = s.folding(options: .diacriticInsensitive, locale: .current)
    wcFoldCache.setObject(folded as NSString, forKey: s as NSString)
    return folded
}

// MARK: - Match state

private enum WCMatchState { case live, pre, final }

private func wcState(_ game: Game) -> WCMatchState {
    if game.strStatus == "in" { return .live }
    let s = (game.strStatus ?? "").lowercased()
    if s == "pre" || s == "ns" || s == "not started" { return .pre }
    if game.hasDoneStatus { return .final }
    if let d = game.standardDate, d > Date() { return .pre }
    return .final
}

/// Display tricode for a national team: the real short code when present,
/// otherwise initials ("South Korea" → "SKO" beats truncation ambiguity) or a
/// 3-letter prefix for single-word names ("Mexico" → "MEX").
private func wcCode(_ team: Team?, fallback: String) -> String {
    // Prefer the team's short code only when it's a clean 3-letter abbreviation
    // (e.g. "MEX"). Reject 2-letter ISO codes / empty values that some sources
    // supply for nations like Türkiye / Czechia — derive from the name instead.
    if let short = team?.strTeamShort.map(wcFolded),
       short.count == 3, short.allSatisfy(\.isLetter) {
        return short.uppercased()
    }
    // Strip diacritics so "Türkiye" → "TUR" rather than "TÜR".
    let name = wcFolded(team?.strTeam ?? fallback)
        .trimmingCharacters(in: .whitespaces)
    let words = name.split(separator: " ")
    if words.count >= 2 {
        let initials = words.compactMap(\.first)
        if initials.count >= 3 { return String(initials.prefix(3)).uppercased() }
        return (String(words[0].prefix(1)) + String(words[1].prefix(2))).uppercased()
    }
    return String(name.prefix(3)).uppercased()
}

/// "2h 5m" until kickoff; nil once it has passed.
private func wcCountdownDuration(to date: Date?) -> String? {
    guard let date else { return nil }
    let interval = date.timeIntervalSinceNow
    guard interval > 0 else { return nil }
    let hrs = Int(interval) / 3600
    let mins = (Int(interval) % 3600) / 60
    if hrs >= 24 { return String(localized: "\(hrs / 24)d \(hrs % 24)h", comment: "Countdown: days and hours, \"2d 5h\"") }
    if hrs > 0 { return String(localized: "\(hrs)h \(mins)m", comment: "Countdown: hours and minutes, \"2h 5m\"") }
    return String(localized: "\(mins)m", comment: "Countdown: minutes, \"45m\"")
}

/// "in 2h 5m".
private func wcCountdown(to date: Date?) -> String? {
    wcCountdownDuration(to: date).map { String(localized: "in \($0)", comment: "Countdown to kickoff, \"in 2h 5m\"") }
}

/// Cached once — a `DateFormatter` is expensive to allocate, and `wcKickoff` is
/// called per fixture row on every hero render. Building a fresh one each call
/// churned dozens of allocations + format-string parses per frame.
private let wcKickoffFormatter: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("jmm")
    return f
}()

private func wcKickoff(_ date: Date?) -> String {
    guard let date else { return "TBD" }
    return wcKickoffFormatter.string(from: date)
}

// MARK: - Standings loader

/// Fetches the World Cup group tables for the hero rail. Cached statically so
/// the paged day views don't refetch on every swipe.
@MainActor
@Observable
final class WorldCupHeroStandings {
    private(set) var groups: [Child] = []
    private(set) var loading = false

    private static var cache: (groups: [Child], at: Date)?
    private static let staleness: TimeInterval = 15 * 60

    init() {
        // Start from the shared cache so re-instantiated day pages (and
        // previews) show the rail on the first frame, before `loadIfNeeded`.
        if let cached = Self.cache, Date().timeIntervalSince(cached.at) < Self.staleness {
            groups = cached.groups
        }
    }

    #if DEBUG
    /// Seed the static cache so previews render the standings rail without network.
    static func seedForPreviews(groups: [Child]) { cache = (groups, Date()) }
    #endif

    func loadIfNeeded() async {
        if let cached = Self.cache, Date().timeIntervalSince(cached.at) < Self.staleness {
            groups = cached.groups
            return
        }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        guard let standing = try? await NetworkHandler.getStandings(for: String(Leagues.FIFA_World_Cup.rawValue)) else { return }
        let fetched = (standing.standings.children ?? []).filter { ($0.standings?.entries?.isEmpty == false) }
        groups = fetched
        Self.cache = (fetched, Date())
    }
}

// MARK: - Hero card

/// The single gate for every World Cup surface (hero, featured card, Browse
/// rows, sport-picker toggle, onboarding promo). Deliberately date-only: past
/// WC matches stay in the feed after the final, so a "WC games exist" probe
/// would keep the UI up forever. Starts at the server's eager-fetch date
/// (May 15) so the run-up is stable rather than riding on feed refreshes.
enum WorldCupSeason {
    private static let windowStart = DateComponents(calendar: .current, year: 2026, month: 5, day: 15).date ?? .distantFuture
    private static let windowEnd = DateComponents(calendar: .current, year: 2026, month: 7, day: 20).date ?? .distantPast

    static var isActive: Bool {
        let now = Date()
        return now >= windowStart && now <= windowEnd
    }
}

struct WorldCupHeroCard: View {
    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites
    @Environment(UserDefaultStorage.self) private var storage

    @AppStorage("followWorldCup") private var followWorldCup: Bool = false

    /// Programmatic navigation hooks. When set (classic `List` / board host),
    /// the hero drives navigation through the parent instead of inline
    /// `NavigationLink`s — nested NavigationLinks inside a single List row cause
    /// double-push and stray disclosure chevrons. When nil (Modern `ScrollView`),
    /// the hero falls back to its own NavigationLinks.
    var onSelectGame: ((GameWithTeams) -> Void)? = nil
    var onOpenHub: (() -> Void)? = nil
    /// Optional host-driven navigation to the full knockout bracket. Set by `List`
    /// hosts (classic `DayPage`) where a nested `NavigationLink` would double-push;
    /// when nil and `onOpenHub` is also nil (Modern), the chip links inline.
    var onOpenBracket: (() -> Void)? = nil

    /// The day the hero presents — today by default, or the page's selected date
    /// so the hero leads every matchday with that day's fixtures.
    var date: Date = Date()

    @State private var standings = WorldCupHeroStandings()
    /// The match pinned in the marquee slot — tapping an "also live" row
    /// switches it in.
    @State private var featuredID: String?

    private let calendar = Calendar.current

    /// Whether the hero should show. Day pages use this same check to keep
    /// hero-owned games out of the regular sections.
    static func isActive(viewModel: GameViewModel) -> Bool {
        WorldCupSeason.isActive
    }

    // MARK: Data

    private var allMatches: [GameWithTeams] { viewModel.worldCupGamesWithTeams }

    /// All day-derived state, computed in a single pass. The body reads this
    /// once per render (`let data = content`) instead of re-deriving each slice
    /// ~20× over the full fixture list through chained computed properties.
    private struct HeroContent {
        var marquee: GameWithTeams?
        var alsoLive: [GameWithTeams]
        var ticker: [GameWithTeams]
        var marqueeCaption: (text: String, live: Bool)?
        var tickerCaption: String
        /// True when the day has no fixtures at all (drives the standings spinner).
        var dayIsEmpty: Bool
    }

    private var content: HeroContent {
        let all = allMatches
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start

        // One filter + sort for the day; bucket by state in one walk.
        var live: [GameWithTeams] = []
        var upcoming: [GameWithTeams] = []
        var finals: [GameWithTeams] = []
        let dayMatches = all
            .filter { gwt in
                guard let d = gwt.game.standardDate else { return false }
                return d >= start && d < end
            }
            .sorted { ($0.game.standardDate ?? .distantPast) < ($1.game.standardDate ?? .distantPast) }
        for gwt in dayMatches {
            switch wcState(gwt.game) {
            case .live: live.append(gwt)
            case .pre:  upcoming.append(gwt)
            case .final: finals.append(gwt)
            }
        }

        let marquee: GameWithTeams?
        if !live.isEmpty {
            marquee = live.first { $0.id == featuredID } ?? live.first
        } else if let up = upcoming.first {
            marquee = up
        } else if let fin = finals.first {
            marquee = fin
        } else {
            // Day is empty (e.g. today, pre-tournament) → next kickoff anywhere.
            let now = Date()
            marquee = all
                .filter { wcState($0.game) == .pre && ($0.game.standardDate ?? .distantPast) > now }
                .min { ($0.game.standardDate ?? .distantFuture) < ($1.game.standardDate ?? .distantFuture) }
        }

        let alsoLive = (marquee != nil && live.count > 1) ? live.filter { $0.id != marquee!.id } : []
        let shownIDs = Set([marquee?.id].compactMap { $0 } + alsoLive.map(\.id))
        let ticker = dayMatches.filter { !shownIDs.contains($0.id) }

        let marqueeCaption: (text: String, live: Bool)?
        if live.count > 1 {
            marqueeCaption = (String(localized: "Live now · \(live.count) matches"), true)
        } else if live.count == 1 {
            marqueeCaption = (String(localized: "Featured · live now"), true)
        } else if let m = marquee, wcState(m.game) == .pre {
            marqueeCaption = wcCountdown(to: m.game.standardDate)
                .map { (String(localized: "Next match · \($0)"), false) } ?? (String(localized: "Next match"), false)
        } else if !finals.isEmpty {
            marqueeCaption = (String(localized: "Matchday complete"), false)
        } else {
            marqueeCaption = nil
        }

        let tickerCaption: String
        if !calendar.isDateInToday(date) {
            tickerCaption = String(localized: "Fixtures · group stage")
        } else if ticker.contains(where: { wcState($0.game) == .pre }) {
            tickerCaption = String(localized: "Later today · group stage")
        } else {
            tickerCaption = String(localized: "Today · results")
        }

        return HeroContent(
            marquee: marquee, alsoLive: alsoLive, ticker: ticker,
            marqueeCaption: marqueeCaption, tickerCaption: tickerCaption,
            dayIsEmpty: dayMatches.isEmpty
        )
    }

    var body: some View {
        if Self.isActive(viewModel: viewModel) {
            let data = content
            VStack(alignment: .leading, spacing: 0) {
                header
                HStack(spacing: .appSpace2) {
                    bracketChip
                    followChip
                }
                .padding(.horizontal, .appSpace4)
                .padding(.top, .appSpace2)

                if let caption = data.marqueeCaption {
                    WCRailCaption(text: caption.text, live: caption.live)
                        .padding(.horizontal, .appSpace4)
                        .padding(.top, .appSpace3)
                }
                if let marquee = data.marquee {
                    withLiveFollow(marquee) { marqueeLink(marquee) }
                        .padding(.horizontal, .appSpace3)
                        .padding(.top, .appSpace2)
                }

                if !data.alsoLive.isEmpty {
                    WCRailCaption(text: String(localized: "Also live · tap to feature"), live: true)
                        .padding(.horizontal, .appSpace4)
                        .padding(.top, .appSpace3)
                    VStack(spacing: 0) {
                        ForEach(Array(data.alsoLive.enumerated()), id: \.element.id) { index, gwt in
                            withLiveFollow(gwt) {
                                Button {
                                    withAnimation(.snappy(duration: 0.3)) { featuredID = gwt.id }
                                } label: {
                                    WCFixtureRow(gameWithTeams: gwt, showDivider: index < data.alsoLive.count - 1)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, .appSpace3)
                }

                if !data.ticker.isEmpty {
                    WCRailCaption(text: data.tickerCaption)
                        .padding(.horizontal, .appSpace4)
                        .padding(.top, .appSpace3)
                    VStack(spacing: 0) {
                        ForEach(Array(data.ticker.enumerated()), id: \.element.id) { index, gwt in
                            withLiveFollow(gwt) {
                                Group {
                                    if let onSelectGame {
                                        Button { onSelectGame(gwt) } label: {
                                            WCFixtureRow(gameWithTeams: gwt, showDivider: index < data.ticker.count - 1)
                                        }
                                    } else {
                                        NavigationLink {
                                            detailDestination(for: gwt)
                                        } label: {
                                            WCFixtureRow(gameWithTeams: gwt, showDivider: index < data.ticker.count - 1)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, .appSpace3)
                }

                standingsRail(dayIsEmpty: data.dayIsEmpty)
            }
            .padding(.bottom, .appSpace4)
            .background(RoundedRectangle.appShape(.appRadiusXL).fill(Color.wcSurface))
            .overlay(RoundedRectangle.appShape(.appRadiusXL).stroke(Color.wcLine, lineWidth: 1))
            .task { await standings.loadIfNeeded() }
        }
    }

    // MARK: Header

    private var header: some View {
        Group {
            if let onOpenHub {
                Button(action: onOpenHub) { headerLabel }
            } else {
                NavigationLink {
                    WorldCupHubView()
                        .environment(viewModel)
                        .environment(favorites)
                        .environment(storage)
                } label: { headerLabel }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, .appSpace4)
        .padding(.top, .appSpace4)
    }

    private var headerLabel: some View {
        HStack(spacing: .appSpace3) {
            ZStack {
                Circle().fill(Color.wcMint.opacity(0.16)).frame(width: 42, height: 42)
                Image(systemName: "soccerball")
                    .font(.title3)
                    .foregroundStyle(Color.wcMint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("FIFA World Cup 2026")
                    .font(.appHeadline)
                    .foregroundStyle(Color.appInk)
                Text("Jun 11 – Jul 19 · USA · CAN · MEX")
                    .font(.appCaption)
                    .foregroundStyle(Color.appInkSoft)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .foregroundStyle(Color.appInkFaint)
        }
        .contentShape(Rectangle())
    }

    /// Compact mint follow pill — a confirmation chip when following, an
    /// outlined CTA when not.
    private var followChip: some View {
        Button {
            followWorldCup.toggle()
            if followWorldCup {
                #if os(iOS)
                viewModel.reconcileWorldCupFollows()
                #endif
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: followWorldCup ? "bell.fill" : "bell")
                    .font(.caption2)
                Text(followWorldCup ? String(localized: "Following") : String(localized: "Follow World Cup"))
                    .font(.appFootnote)
                    .tracking(0.5)
            }
            .padding(.horizontal, .appSpace3)
            .padding(.vertical, .appSpace2)
            .background(Capsule().fill(followWorldCup ? Color.wcMint : .clear))
            .overlay(Capsule().stroke(Color.wcMint, lineWidth: followWorldCup ? 0 : 1.5))
            .foregroundStyle(followWorldCup ? Color.wcMintInk : Color.wcMint)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Prominent filled mint pill that jumps straight to the knockout bracket.
    /// Only shown once the bracket has rounds (the knockout stage has begun).
    @ViewBuilder
    private var bracketChip: some View {
        if let bracket = viewModel.worldCup?.bracket, !bracket.isEmpty {
            if let onOpenBracket {
                Button(action: onOpenBracket) { bracketChipLabel }
                    .buttonStyle(.plain)
            } else if onOpenHub == nil {
                NavigationLink {
                    WorldCupBracketScreen(bracket: bracket)
                        .environment(viewModel)
                        .environment(favorites)
                } label: { bracketChipLabel }
                    .buttonStyle(.plain)
            } else if let onOpenHub {
                // List host without a bracket route wired — fall back to the hub.
                Button(action: onOpenHub) { bracketChipLabel }
                    .buttonStyle(.plain)
            }
        }
    }

    private var bracketChipLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "trophy.fill")
                .font(.caption2)
            Text("Bracket")
                .font(.appFootnote)
                .tracking(0.5)
        }
        .padding(.horizontal, .appSpace3)
        .padding(.vertical, .appSpace2)
        .background(Capsule().fill(Color.wcMint))
        .foregroundStyle(Color.wcMintInk)
        .contentShape(Capsule())
    }

    // MARK: Marquee

    private func marqueeLink(_ gwt: GameWithTeams) -> some View {
        Group {
            if let onSelectGame {
                Button { onSelectGame(gwt) } label: { WCMarqueeCard(gameWithTeams: gwt) }
            } else {
                NavigationLink {
                    detailDestination(for: gwt)
                } label: {
                    WCMarqueeCard(gameWithTeams: gwt)
                }
            }
        }
        .buttonStyle(.plain)
        .id(gwt.id)
    }

    @ViewBuilder
    private func detailDestination(for gwt: GameWithTeams) -> some View {
        AdaptiveGameDetail(
            game: gwt.game,
            homeTeam: gwt.homeTeam ?? Team(strTeam: gwt.game.strHomeTeam),
            awayTeam: gwt.awayTeam ?? Team(strTeam: gwt.game.strAwayTeam)
        )
    }

    /// Attaches a long-press "Follow" Live Activity menu to a live World Cup row.
    /// The hero *claims* today's WC matches and removes them from the regular
    /// sections (where `GameScoreView` provides this menu), so without this a live
    /// WC match has no manual follow affordance anywhere. Only live matches get
    /// the menu — upcoming matches are covered by the "Follow World Cup" toggle.
    ///
    /// The `contextMenuPreview` content shape pins the long-press highlight to the
    /// individual match card's bounds — otherwise the lifted preview balloons out
    /// to the surrounding hero surface instead of just the game.
    @ViewBuilder
    private func withLiveFollow(_ gwt: GameWithTeams, @ViewBuilder _ content: () -> some View) -> some View {
        #if canImport(ActivityKit) && os(iOS)
        if wcState(gwt.game) == .live {
            content()
                .contextMenu {
                    LiveActivityFollowMenu(
                        game: gwt.game,
                        homeTeam: gwt.homeTeam ?? Team(strTeam: gwt.game.strHomeTeam),
                        awayTeam: gwt.awayTeam ?? Team(strTeam: gwt.game.strAwayTeam)
                    )
                    .environment(viewModel)
                } preview: {
                    wcFollowPreview(gwt)
                }
        } else {
            content()
        }
        #else
        content()
        #endif
    }

    /// Self-contained, opaque match card iOS lifts as the long-press preview.
    /// Without an explicit preview the system lifts the row in place — but the
    /// hero rows are transparent, so the lifted card came up empty while the rest
    /// of the screen dimmed, reading as "the hero and everything behind vanished".
    /// An opaque preview makes the long-press lift a clean card like any other.
    private func wcFollowPreview(_ gwt: GameWithTeams) -> some View {
        let g = gwt.game
        return HStack(spacing: .appSpace3) {
            WCBadge(url: g.strAwayTeamBadge, size: 30)
            Text(wcCode(gwt.awayTeam, fallback: g.strAwayTeam))
                .font(.appHeadline)
            Text("\(Int(g.intAwayScore ?? "") ?? 0)–\(Int(g.intHomeScore ?? "") ?? 0)")
                .font(.appHeadline)
                .monospacedDigit()
                .foregroundStyle(Color.appInk)
            Text(wcCode(gwt.homeTeam, fallback: g.strHomeTeam))
                .font(.appHeadline)
            WCBadge(url: g.strHomeTeamBadge, size: 30)
        }
        .padding(.appSpace4)
        .background(Color.wcSurface)
    }

    // MARK: Standings rail

    @ViewBuilder
    private func standingsRail(dayIsEmpty: Bool) -> some View {
        if !standings.groups.isEmpty {
            WCRailCaption(text: String(localized: "Group stage · standings"))
                .padding(.horizontal, .appSpace4)
                .padding(.top, .appSpace3)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: .appSpace3) {
                    ForEach(Array(standings.groups.enumerated()), id: \.offset) { _, group in
                        WCGroupCard(group: group)
                    }
                }
                .padding(.horizontal, .appSpace4)
            }
            .padding(.top, .appSpace2)
        } else if standings.loading && dayIsEmpty {
            HStack { Spacer(); ProgressView(); Spacer() }
                .padding(.top, .appSpace3)
        }
    }
}

// MARK: - Rail caption

/// Thin mono eyebrow inside the hero surface. Live captions go red with a
/// pulsing dot.
private struct WCRailCaption: View {
    let text: String
    var live: Bool = false

    var body: some View {
        HStack(spacing: 7) {
            if live { WCLiveDot(size: 6) }
            Text(text)
                .font(.appFootnote)
                .tracking(1.8)
                .textCase(.uppercase)
        }
        .foregroundStyle(live ? Color.appLive : Color.appInkFaint)
    }
}

private struct WCLiveDot: View {
    var size: CGFloat = 7
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.appLive.opacity(0.5))
                .scaleEffect(pulsing ? 2.2 : 0.9)
                .opacity(pulsing ? 0 : 0.6)
            Circle().fill(Color.appLive)
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulsing = true
            }
        }
    }
}

// MARK: - Marquee card

/// The featured-match card: flags and tricodes on the wings, asymmetric score
/// weights toward the leader, the live clock (or kickoff + countdown) in the
/// center, and the last play underneath.
private struct WCMarqueeCard: View {
    let gameWithTeams: GameWithTeams

    private var game: Game { gameWithTeams.game }
    private var state: WCMatchState { wcState(game) }
    private var hasScore: Bool { state != .pre }
    private var awayScore: Int { Int(game.intAwayScore ?? "") ?? 0 }
    private var homeScore: Int { Int(game.intHomeScore ?? "") ?? 0 }

    var body: some View {
        VStack(spacing: .appSpace3) {
            // Home on the left, soccer's order; ESPN's winner bolds a shootout winner.
            HStack(alignment: .top, spacing: .appSpace2) {
                side(
                    code: wcCode(gameWithTeams.homeTeam, fallback: game.strHomeTeam),
                    badge: game.strHomeTeamBadge,
                    score: hasScore ? homeScore : nil,
                    winning: hasScore && game.winningSide == .home,
                    leading: true
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                center
                    .padding(.top, .appSpace2)
                side(
                    code: wcCode(gameWithTeams.awayTeam, fallback: game.strAwayTeam),
                    badge: game.strAwayTeamBadge,
                    score: hasScore ? awayScore : nil,
                    winning: hasScore && game.winningSide == .away,
                    leading: false
                )
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if state != .pre, let play = game.lastPlay, !play.isEmpty {
                HStack(spacing: .appSpace2) {
                    Image(systemName: "text.bubble")
                        .imageScale(.small)
                        .foregroundStyle(Color.appInkFaint)
                    Text(play)
                        .font(.appCallout)
                        .foregroundStyle(Color.appInkSoft)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
        }
        .padding(.appSpace4)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle.appShape(.appRadiusLG).fill(Color.appSurface.opacity(0.55)))
        .overlay(RoundedRectangle.appShape(.appRadiusLG).stroke(Color.wcLine, lineWidth: 1))
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .foregroundStyle(Color.appInkFaint)
                .padding(.trailing, .appSpace2)
        }
    }

    /// `leading`: the left-hand side, badge then score; the right-hand one mirrors it.
    private func side(code: String, badge: String?, score: Int?, winning: Bool, leading: Bool) -> some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: .appSpace2) {
            HStack(spacing: .appSpace3) {
                if !leading, let score {
                    scoreText(score, winning: winning)
                }
                WCBadge(url: badge, size: 44)
                if leading, let score {
                    scoreText(score, winning: winning)
                }
            }
            Text(code)
                .font(.appHeadline)
                .foregroundStyle(winning || score == nil ? Color.appInk : Color.appInkSoft)
        }
    }

    private func scoreText(_ value: Int, winning: Bool) -> some View {
        Text("\(value)")
            .font(.appScore)
            .fontWeight(winning ? .heavy : .regular)
            .foregroundStyle(winning ? Color.appInk : Color.appInkSoft)
    }

    @ViewBuilder
    private var center: some View {
        switch state {
        case .live:
            HStack(spacing: 6) {
                WCLiveDot(size: 7)
                Text(game.strProgress ?? "LIVE")
                    .font(.appCaption)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(Color.appLive)
            }
        case .final:
            VStack(spacing: 2) {
                Text("FULL TIME")
                    .font(.appFootnote)
                    .tracking(1.2)
                    .foregroundStyle(Color.appInkFaint)
                // Pens first (a WC knockout), then a two-leg aggregate, home first.
                if let aggregate = game.shootoutLine ?? game.aggregateLine, !aggregate.isEmpty {
                    Text(aggregate)
                        .font(.appCaption)
                        .foregroundStyle(Color.appInkFaint)
                }
            }
        case .pre:
            VStack(spacing: 2) {
                Text(wcKickoff(game.standardDate))
                    .font(.appCaption)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.appInk)
                if let countdown = wcCountdown(to: game.standardDate) {
                    Text(countdown)
                        .font(.appCaption)
                        .foregroundStyle(Color.appInkSoft)
                }
            }
        }
    }
}

// MARK: - Fixture ticker row

/// One tabular line per match — `MEX ⚑ 1–0 ⚑ CZE  63'` — so the matchday reads
/// as the same data system as the group tables below it.
private struct WCFixtureRow: View {
    let gameWithTeams: GameWithTeams
    var showDivider: Bool = true

    private var game: Game { gameWithTeams.game }
    private var state: WCMatchState { wcState(game) }
    private var hasScore: Bool { state != .pre }
    private var awayScore: Int { Int(game.intAwayScore ?? "") ?? 0 }
    private var homeScore: Int { Int(game.intHomeScore ?? "") ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: .appSpace2) {
                // Home first, as in the marquee.
                HStack(spacing: .appSpace2) {
                    codeText(wcCode(gameWithTeams.homeTeam, fallback: game.strHomeTeam),
                             winning: hasScore && game.winningSide == .home)
                    WCBadge(url: game.strHomeTeamBadge, size: 19)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)

                centerColumn
                    .frame(width: 64)

                HStack(spacing: .appSpace2) {
                    WCBadge(url: game.strAwayTeamBadge, size: 19)
                    codeText(wcCode(gameWithTeams.awayTeam, fallback: game.strAwayTeam),
                             winning: hasScore && game.winningSide == .away)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                statusColumn
                    .frame(width: 56, alignment: .trailing)
            }
            .padding(.vertical, .appSpace3)
            .padding(.horizontal, .appSpace2)
            .contentShape(Rectangle())

            if showDivider {
                Divider().overlay(Color.appDivider)
            }
        }
    }

    private func codeText(_ code: String, winning: Bool) -> some View {
        Text(code)
            .font(.appCaption)
            .fontWeight(winning ? .bold : .medium)
            .foregroundStyle(winning || !hasScore ? Color.appInk : Color.appInkSoft)
    }

    @ViewBuilder
    private var centerColumn: some View {
        if hasScore {
            HStack(spacing: 4) {
                Text("\(homeScore)")
                    .fontWeight(game.winningSide == .home ? .bold : .regular)
                    .foregroundStyle(game.winningSide == .home ? Color.appInk : Color.appInkSoft)
                Text("–").foregroundStyle(Color.appInkFaint)
                Text("\(awayScore)")
                    .fontWeight(game.winningSide == .away ? .bold : .regular)
                    .foregroundStyle(game.winningSide == .away ? Color.appInk : Color.appInkSoft)
            }
            .font(.appCallout)
            .monospacedDigit()
        } else {
            Text(wcKickoff(game.standardDate))
                .font(.appCaption)
                .foregroundStyle(Color.appInkSoft)
        }
    }

    @ViewBuilder
    private var statusColumn: some View {
        switch state {
        case .live:
            HStack(spacing: 4) {
                WCLiveDot(size: 5)
                Text(game.strProgress ?? "LIVE")
                    .font(.appFootnote)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(Color.appLive)
        case .final:
            Text("FT")
                .font(.appFootnote)
                .tracking(1)
                .foregroundStyle(Color.appInkFaint)
        case .pre:
            Text(wcCountdownDuration(to: game.standardDate) ?? "")
                .font(.appFootnote)
                .foregroundStyle(Color.appInkFaint)
                .lineLimit(1)
        }
    }
}

// MARK: - Compact group card

/// One narrow standings card for the horizontal rail: rank · flag · code ·
/// W-L-D · Pts, with qualifying ranks in mint. Shared with `WorldCupHubView`'s
/// group rail so both surfaces read as the same data system.
struct WCGroupCard: View {
    let group: Child

    private var entries: [Entry] { group.standings?.entries ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: .appSpace2) {
            HStack(alignment: .firstTextBaseline) {
                Text((group.name ?? String(localized: "Group")).uppercased())
                    .font(.appFootnote)
                    .tracking(1.2)
                    .foregroundStyle(Color.appInkFaint)
                Spacer()
                Text("W-L-D · PTS")
                    .font(.system(size: 8, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(Color.appInkFaint.opacity(0.7))
            }
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                row(rank: index + 1, entry: entry)
            }
        }
        .padding(.appSpace3)
        .frame(width: 196, alignment: .leading)
        .background(RoundedRectangle.appShape(.appRadiusLG).fill(Color.appSurface))
        .overlay(RoundedRectangle.appShape(.appRadiusLG).stroke(Color.wcLine, lineWidth: 1))
    }

    private func row(rank: Int, entry: Entry) -> some View {
        // Top two qualify for the knockout stage — rank in mint.
        let qualifies = rank <= 2
        return HStack(spacing: 7) {
            Text("\(rank)")
                .font(.appCaption)
                .monospacedDigit()
                .foregroundStyle(qualifies ? Color.wcMint : Color.appInkFaint)
                .frame(width: 12, alignment: .leading)
            WCBadge(url: entry.team?.logos?.first?.href, size: 16)
            Text(teamCode(entry))
                .font(.appCaption)
                .fontWeight(.semibold)
                .foregroundStyle(Color.appInk)
            Spacer(minLength: 4)
            Text(record(entry))
                .font(.appCaption)
                .monospacedDigit()
                .foregroundStyle(Color.appInkSoft)
            Text(stat(entry, "points"))
                .font(.appCaption)
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundStyle(Color.appInk)
                .frame(width: 20, alignment: .trailing)
        }
    }

    private func teamCode(_ entry: Entry) -> String {
        if let abbr = entry.team?.abbreviation.map(wcFolded),
           abbr.count == 3, abbr.allSatisfy(\.isLetter) {
            return abbr.uppercased()
        }
        let name = wcFolded(entry.team?.shortDisplayName ?? entry.team?.displayName ?? "—")
        return String(name.prefix(3)).uppercased()
    }

    private func record(_ entry: Entry) -> String {
        "\(stat(entry, "wins"))-\(stat(entry, "losses"))-\(stat(entry, "ties"))"
    }

    private func stat(_ entry: Entry, _ name: String) -> String {
        guard let stat = entry.stats?.first(where: { $0.name == name }) else { return "-" }
        return stat.displayValue ?? (stat.value.map { "\(Int($0))" } ?? "-")
    }
}

// MARK: - Previews

#if DEBUG

/// Mock matchday builder shared by the hero previews. `Game.id` falls back to
/// a fresh UUID when `idEvent` is nil, so every mock needs a stable event ID.
private enum WCHeroMock {
    static let wcID = String(Leagues.FIFA_World_Cup.rawValue)

    static func match(_ away: String, _ home: String, awayScore: String? = nil, homeScore: String? = nil,
                      status: String, progress: String? = nil, lastPlay: String? = nil,
                      offsetMinutes: Int) -> Game {
        Game(
            idEvent: "\(away)-\(home)-\(offsetMinutes)",
            idLeague: wcID,
            strHomeTeam: home,
            strAwayTeam: away,
            intHomeScore: homeScore,
            intAwayScore: awayScore,
            strStatus: status,
            strProgress: progress,
            lastPlay: lastPlay,
            isoDate: Date().addingTimeInterval(TimeInterval(offsetMinutes * 60))
        )
    }

    // Group standings after matchday 2 — mirrors the design prototype's data.
    static func standings() -> [Child] {
        func stat(_ name: String, _ value: Int) -> Stat {
            Stat(name: name, displayName: nil, shortDisplayName: nil, description: nil,
                 abbreviation: nil, type: nil, value: Double(value), displayValue: "\(value)",
                 id: nil, summary: nil)
        }
        func entry(_ abbr: String, _ name: String, w: Int, l: Int, d: Int, pts: Int) -> Entry {
            let team = ESPNTeam(id: abbr, uid: nil, slug: nil, abbreviation: abbr,
                                displayName: name, shortDisplayName: name, name: name, nickname: nil,
                                location: nil, color: nil, alternateColor: nil,
                                isActive: true, isAllStar: false, logos: nil, links: nil)
            return Entry(team: team, note: nil,
                         stats: [stat("wins", w), stat("losses", l), stat("ties", d), stat("points", pts)])
        }
        func group(_ name: String, _ entries: [Entry]) -> Child {
            Child(uid: nil, id: name, name: "Group \(name)", abbreviation: name,
                  standings: Standings(id: nil, name: nil, displayName: nil, links: nil,
                                       season: nil, seasonType: nil, entries: entries))
        }
        return [
            group("A", [entry("MEX", "Mexico", w: 2, l: 0, d: 0, pts: 6),
                        entry("CZE", "Czechia", w: 1, l: 1, d: 0, pts: 3),
                        entry("KOR", "South Korea", w: 0, l: 1, d: 1, pts: 1),
                        entry("RSA", "South Africa", w: 0, l: 1, d: 1, pts: 1)]),
            group("B", [entry("SUI", "Switzerland", w: 1, l: 0, d: 1, pts: 4),
                        entry("CAN", "Canada", w: 1, l: 0, d: 1, pts: 4),
                        entry("BIH", "Bosnia", w: 0, l: 1, d: 1, pts: 1),
                        entry("QAT", "Qatar", w: 0, l: 1, d: 1, pts: 1)]),
            group("C", [entry("BRA", "Brazil", w: 2, l: 0, d: 0, pts: 6),
                        entry("MAR", "Morocco", w: 1, l: 1, d: 0, pts: 3),
                        entry("SCO", "Scotland", w: 0, l: 1, d: 1, pts: 1),
                        entry("HAI", "Haiti", w: 0, l: 1, d: 1, pts: 1)]),
        ]
    }

    @MainActor
    static func harness(games: [Game]) -> some View {
        GameViewModel.isSnapshotTesting = true
        WorldCupHeroStandings.seedForPreviews(groups: standings())
        let storage = UserDefaultStorage()
        let favorites = Favorites()
        let viewModel = GameViewModel(appStorage: storage, favorites: favorites, totalGames: games)
        // Seed a non-empty bracket so the "Bracket" CTA chip renders in previews.
        viewModel.worldCup = WorldCupEnrichment(bracket: WorldCupBracket(rounds: [
            WorldCupBracketRound(roundName: "Round of 32", slug: "round-of-32", matches: [WorldCupBracketMatch()])
        ]))
        return NavigationStack {
            ScrollView {
                WorldCupHeroCard()
                    .padding(.appSpace4)
            }
            .background(Color.appBackground)
        }
        .environment(viewModel)
        .environment(storage)
        .environment(favorites)
        .preferredColorScheme(.dark)
    }
}

#Preview("Multi-live · switch") {
    WCHeroMock.harness(games: [
        WCHeroMock.match("Mexico", "Czechia", awayScore: "1", homeScore: "0", status: "in", progress: "63'",
                         lastPlay: "Raúl Jiménez Goal (1) — assisted by H. Lozano", offsetMinutes: -63),
        WCHeroMock.match("South Korea", "South Africa", awayScore: "1", homeScore: "1", status: "in", progress: "38'", offsetMinutes: -38),
        WCHeroMock.match("Switzerland", "Canada", awayScore: "2", homeScore: "1", status: "in", progress: "71'", offsetMinutes: -71),
        WCHeroMock.match("Canada", "Switzerland", status: "pre", offsetMinutes: 130),
        WCHeroMock.match("Brazil", "Scotland", awayScore: "3", homeScore: "1", status: "post", progress: "FT", offsetMinutes: -240),
    ])
}

#Preview("One live") {
    WCHeroMock.harness(games: [
        WCHeroMock.match("Mexico", "Czechia", awayScore: "1", homeScore: "0", status: "in", progress: "63'",
                         lastPlay: "Raúl Jiménez Goal (1) — assisted by H. Lozano", offsetMinutes: -63),
        WCHeroMock.match("Canada", "Switzerland", status: "pre", offsetMinutes: 130),
        WCHeroMock.match("South Korea", "South Africa", status: "pre", offsetMinutes: 280),
        WCHeroMock.match("Brazil", "Scotland", awayScore: "3", homeScore: "1", status: "post", progress: "FT", offsetMinutes: -240),
    ])
}

#Preview("No live · next kickoff") {
    WCHeroMock.harness(games: [
        WCHeroMock.match("Brazil", "Morocco", status: "pre", offsetMinutes: 45),
        WCHeroMock.match("Canada", "Switzerland", status: "pre", offsetMinutes: 130),
        WCHeroMock.match("South Korea", "South Africa", status: "pre", offsetMinutes: 280),
    ])
}

#Preview("Matchday complete") {
    WCHeroMock.harness(games: [
        WCHeroMock.match("Mexico", "Czechia", awayScore: "1", homeScore: "0", status: "post", progress: "FT", offsetMinutes: -300),
        WCHeroMock.match("Switzerland", "Canada", awayScore: "0", homeScore: "1", status: "post", progress: "FT", offsetMinutes: -240),
        WCHeroMock.match("Brazil", "Scotland", awayScore: "3", homeScore: "1", status: "post", progress: "FT", offsetMinutes: -180),
        WCHeroMock.match("Haiti", "Morocco", status: "pre", offsetMinutes: 1100),
    ])
}

#endif
