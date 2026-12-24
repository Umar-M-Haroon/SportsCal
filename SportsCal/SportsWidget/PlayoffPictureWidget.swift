//
//  PlayoffPictureWidget.swift
//  SportsWidgetExtension
//
//  "Playoff Picture": the NFL playoffs, the College Football Playoff or the college
//  basketball tournament on the Home
//  Screen, from the same `/bracket/:leagueID` payload the app's `PlayoffBracketView`
//  draws (`PlayoffBracket` in SportsCalModel).
//  - Medium: the round being played (or up next): teams, seeds, scores or kickoff,
//    followed teams picked out in gold.
//  - Large: a followed team's path through the bracket, round by round, with the rest
//    of the round under it; with no followed team in the field, both halves of the
//    bracket (AFC / NFC, the CFP's two sides) with the final between them.
//  Before the field exists it says when the playoffs start, never an empty box. A tap
//  opens the bracket in the app (`scoreline://bracket/<leagueID>`).
//

#if os(iOS) || os(macOS)
import SwiftUI
import WidgetKit
import AppIntents
import ImageIO
import UniformTypeIdentifiers
import SportsCalModel

// MARK: - Intent

enum PlayoffLeagueSelection: String, AppEnum {
    case automatic, nfl, cfp, cbb

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Playoffs" }

    static var caseDisplayRepresentations: [PlayoffLeagueSelection: DisplayRepresentation] {
        [
            .automatic: DisplayRepresentation(title: "Automatic",
                                              subtitle: "The College Football Playoff until early January, then the NFL, and the basketball tournament from mid-March"),
            .nfl: "NFL Playoffs",
            .cfp: "College Football Playoff",
            .cbb: "College Basketball Tournament",
        ]
    }

    /// The league to show on `date`. Automatic follows the calendar: the CFP from
    /// December through its semifinals, the NFL from Wild Card weekend (the second
    /// weekend of January) on, the basketball tournament from Selection Sunday week to
    /// its final (March 10 – April 10), and the NFL's projection the rest of the year.
    func league(on date: Date = Date(), calendar: Calendar = .current) -> Leagues {
        switch self {
        case .nfl: return .nfl
        case .cfp: return .ncaaf
        case .cbb: return .ncaaMBBTournament
        case .automatic:
            let parts = calendar.dateComponents([.month, .day], from: date)
            if parts.month == 12 || (parts.month == 1 && (parts.day ?? 1) < 10) { return .ncaaf }
            if (parts.month == 3 && (parts.day ?? 1) >= 10) || (parts.month == 4 && (parts.day ?? 1) <= 10) {
                return .ncaaMBBTournament
            }
            return .nfl
        }
    }
}

struct PlayoffPictureIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Playoff Picture"
    static var description: IntentDescription = "Follow the NFL playoffs, the College Football Playoff or the college basketball tournament"

    @Parameter(title: "Playoffs", default: .automatic)
    var playoffs: PlayoffLeagueSelection

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$playoffs)")
    }
}

// MARK: - Entry

struct PlayoffPictureEntry: TimelineEntry {
    let date: Date
    let league: Leagues
    var bracket: PlayoffBracket?
    /// ESPN IDs of the bracket's teams the user follows.
    var favoriteIDs: Set<String> = []
    /// Downsampled team logos, keyed by ESPN team ID.
    var logos: [String: Data] = [:]
    /// When `bracket` came from the server.
    var fetchedAt: Date?
    /// The last fetch failed (`bracket`, if any, is the cached copy).
    var loadFailed = false
    var relevance: TimelineEntryRelevance?

    var title: String {
        if let title = bracket?.title { return title }
        switch league {
        case .ncaaf: return String(localized: "College Football Playoff")
        case .ncaaMBBTournament: return String(localized: "College Basketball Tournament")
        default: return String(localized: "NFL Playoffs")
        }
    }

    var sport: SportType { SportType(league: league) }

    var url: URL { AppLink.bracketURL(league: league.rawValue) }

    /// Nothing to draw yet: no bracket, or one without a single team in it.
    var isWaiting: Bool {
        guard let bracket, bracket.phase != .tbd else { return true }
        return bracket.allMatchups.allSatisfy { $0.top.team == nil && $0.bottom.team == nil }
    }

    var currentRound: PlayoffBracket.Round? {
        guard let bracket else { return nil }
        let index = bracket.currentRoundIndex
        return bracket.rounds.indices.contains(index) ? bracket.rounds[index] : nil
    }

    /// The current round's games, without byes. A round too big to show whole (the
    /// basketball tournament's 32 first-round games) leads with followed teams, then
    /// games on now, then the next to tip off, then the latest results.
    var roundGames: [PlayoffBracket.Matchup] {
        let matchups = currentRound?.matchups ?? []
        let games = matchups.filter { !$0.isBye }
        let all = games.isEmpty ? matchups : games
        guard all.count > 8 else { return all }
        func rank(_ game: PlayoffBracket.Matchup) -> Int {
            if isFavorite(game.top) || isFavorite(game.bottom) { return 0 }
            switch game.state {
            case .live: return 1
            case .scheduled: return 2
            case .final: return 3
            }
        }
        return all.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            let da = a.kickoff ?? .distantFuture, db = b.kickoff ?? .distantFuture
            // Results: the latest first; everything else soonest first.
            return ra == 3 ? da > db : da < db
        }
    }

    /// The tournament before its Sweet 16: too many games for a tree.
    var isEarlyTournament: Bool {
        guard let bracket, bracket.isRegional, let round = currentRound else { return false }
        typealias IDs = PlayoffBracket.TournamentRoundID
        return [IDs.opening, IDs.firstRound, IDs.secondRound].contains(round.id)
    }

    var isLive: Bool {
        bracket.map { $0.phase == .live || !$0.liveMatchups.isEmpty } ?? false
    }

    func isFavorite(_ slot: PlayoffBracket.Slot) -> Bool {
        slot.team.map { favoriteIDs.contains($0.id) } ?? false
    }

    var favoriteRun: PlayoffRun? {
        bracket.flatMap { PlayoffRun(bracket: $0, favoriteIDs: favoriteIDs) }
    }
}

// MARK: - A followed team's run

/// One followed team's way through the bracket: a step per round, from its first round
/// (or bye) to where it went out, or on to the final while it's still alive.
struct PlayoffRun {
    struct Step: Identifiable {
        enum Kind {
            case bye
            case game(PlayoffBracket.Matchup)
            /// A round the team hasn't reached yet.
            case ahead
        }

        var round: PlayoffBracket.Round
        var kind: Kind
        var id: String { round.id }
    }

    let team: PlayoffBracket.Team
    let seed: Int?
    let steps: [Step]
    let isOut: Bool
    let isChampion: Bool
    let isProjected: Bool
    /// "Divisional Round", "Out in the Wild Card Round", "Champions".
    let status: String

    /// The followed team that went furthest; nil when none is in the bracket.
    init?(bracket: PlayoffBracket, favoriteIDs: Set<String>) {
        guard !favoriteIDs.isEmpty else { return nil }
        var best: (team: PlayoffBracket.Team, seed: Int?, round: Int, projected: Bool)?
        for (index, round) in bracket.rounds.enumerated() {
            for matchup in round.matchups {
                for slot in [matchup.top, matchup.bottom] {
                    guard let team = slot.team, favoriteIDs.contains(team.id) else { continue }
                    if best == nil || index > best!.round || (index == best!.round && !slot.isProjected) {
                        best = (team, slot.seed ?? best?.seed, index, slot.isProjected)
                    }
                }
            }
        }
        guard let best else { return nil }
        team = best.team
        seed = best.seed
        isProjected = best.projected

        let firstRound = bracket.rounds.firstIndex { round in round.matchups.contains { $0.involves(best.team.id) } } ?? best.round
        var steps: [Step] = []
        var out = false
        var outRound: String?
        for (index, round) in bracket.rounds.enumerated() {
            if let matchup = round.matchups.first(where: { $0.involves(best.team.id) }) {
                if matchup.isBye {
                    steps.append(Step(round: round, kind: .bye))
                    continue
                }
                steps.append(Step(round: round, kind: .game(matchup)))
                if matchup.state == .final, let advancing = matchup.advancing, advancing.id != best.team.id {
                    out = true
                    outRound = round.name
                    break
                }
            } else if index < firstRound {
                // The tournament's play-in games are only for the teams in them.
                if bracket.isRegional { continue }
                // The CFP's top four seeds sit out the first round without a bye matchup.
                steps.append(Step(round: round, kind: .bye))
            } else {
                steps.append(Step(round: round, kind: .ahead))
            }
        }
        let champion = bracket.champion?.id == best.team.id
        self.steps = steps
        isOut = out
        isChampion = champion

        let lastRound = bracket.rounds.count - 1
        if champion {
            status = String(localized: "Champions")
        } else if out, let outRound {
            status = best.round == lastRound ? String(localized: "Runners-up") : String(localized: "Out in the \(PlayoffPictureText.roundPhrase(outRound))")
        } else if best.projected {
            status = best.seed.map { String(localized: "Projected \($0) seed") } ?? String(localized: "Projected")
        } else {
            let current = steps.last { step in
                if case .game = step.kind { return true }
                return false
            }
            let roundName = PlayoffPictureText.roundPhrase(current?.round.name ?? bracket.rounds[best.round].name)
            if case .game(let matchup)? = current?.kind, matchup.state == .live {
                status = String(localized: "Live · \(roundName)")
            } else {
                status = roundName
            }
        }
    }
}

// MARK: - Text

enum PlayoffPictureText {
    /// "Wild Card" → "Wild Card Round"; names that read whole stay as they are (the
    /// share card's rule).
    static func roundPhrase(_ name: String) -> String {
        let lower = name.lowercased()
        if lower == "conference" { return String(localized: "Conference Championship") }
        if ["sweet 16", "elite eight", "final four", "first four"].contains(lower) { return name }
        if lower.hasSuffix("round") || lower.hasSuffix("s") || lower.contains("bowl") || lower.contains("championship") {
            return name
        }
        return String(localized: "\(name) Round")
    }

    /// ESPN's placeholder games (time not set) sit at 05:00Z on their day: read those in
    /// UTC so the day doesn't slip back one in the Americas.
    private static func isDayOnly(_ date: Date) -> Bool {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = utc.dateComponents([.hour, .minute], from: date)
        return parts.hour == 5 && parts.minute == 0
    }

    /// "Sat, Jan 10".
    static func day(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        if isDayOnly(date) { style.timeZone = TimeZone(identifier: "UTC") ?? .gmt }
        return date.formatted(style)
    }

    /// "Jan 10".
    static func shortDay(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if isDayOnly(date) { style.timeZone = TimeZone(identifier: "UTC") ?? .gmt }
        return date.formatted(style)
    }

    /// Kickoff as (day, time): ("Today", "4:30 PM"), ("Sat", "8:15 PM"), ("Jan 25", "TBD").
    static func kickoff(_ matchup: PlayoffBracket.Matchup, from now: Date) -> (day: String, time: String) {
        guard let date = matchup.kickoff else { return ("TBD", "") }
        guard matchup.isTimeSet else { return (shortDay(date), "TBD") }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        let day: String
        switch days {
        case 0: day = String(localized: "Today")
        case 1: day = String(localized: "Tomorrow")
        case 2..<7: day = date.formatted(.dateTime.weekday(.abbreviated))
        default: day = date.formatted(.dateTime.month(.abbreviated).day())
        }
        return (day, date.formatted(date: .omitted, time: .shortened))
    }

    static func kickoffLine(_ matchup: PlayoffBracket.Matchup, from now: Date) -> String {
        let when = kickoff(matchup, from: now)
        return when.time.isEmpty ? when.day : "\(when.day) \(when.time)"
    }
}

// MARK: - Cache

/// The last bracket per league, so a failed fetch still draws something.
private enum PlayoffBracketCache {
    private static let suiteName = "group.Komodo.SportsCal"

    struct Cached: Codable {
        let bracket: PlayoffBracket
        let fetchedAt: Date
    }

    private static func key(_ league: Leagues) -> String { "playoff-bracket-cache-\(league.rawValue)" }

    static func read(_ league: Leagues) -> Cached? {
        guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key(league)) else { return nil }
        return try? JSONDecoder().decode(Cached.self, from: data)
    }

    static func write(_ bracket: PlayoffBracket, league: Leagues, at date: Date) {
        guard let data = try? JSONEncoder().encode(Cached(bracket: bracket, fetchedAt: date)) else { return }
        UserDefaults(suiteName: suiteName)?.set(data, forKey: key(league))
    }
}

// MARK: - Provider

struct PlayoffPictureProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PlayoffPictureEntry {
        PlayoffPictureSamples.nflEntry
    }

    func snapshot(for configuration: PlayoffPictureIntent, in context: Context) async -> PlayoffPictureEntry {
        let league = configuration.playoffs.league()
        if context.isPreview {
            // The gallery: a filled-in bracket shows what the widget does.
            switch league {
            case .ncaaf: return PlayoffPictureSamples.cfpEntry
            case .ncaaMBBTournament: return PlayoffPictureSamples.tournamentEntry
            default: return PlayoffPictureSamples.nflEntry
            }
        }
        return await Self.load(league: league, family: context.family)
    }

    func timeline(for configuration: PlayoffPictureIntent, in context: Context) async -> Timeline<PlayoffPictureEntry> {
        let now = Date()
        let entry = await Self.load(league: configuration.playoffs.league(on: now), family: context.family, now: now)
        let next = Self.refreshDate(for: entry.bracket, failed: entry.loadFailed, now: now)
        return Timeline(entries: [entry], policy: .after(next))
    }

    // MARK: Data

    static func load(league: Leagues, family: WidgetFamily, now: Date = Date()) async -> PlayoffPictureEntry {
        var bracket: PlayoffBracket?
        var fetchedAt: Date?
        var failed = false
        do {
            let fetched = try await NetworkHandler.getPlayoffBracket(league: league)
            PlayoffBracketCache.write(fetched, league: league, at: now)
            bracket = fetched
            fetchedAt = now
        } catch {
            AppLogger.widget.error("[playoffPicture] fetch failed: \(error.localizedDescription)")
            failed = true
            if let cached = PlayoffBracketCache.read(league) {
                bracket = cached.bracket
                fetchedAt = cached.fetchedAt
            }
        }

        let favoriteIDs = bracket.map { favoriteIDs(in: $0, league: league) } ?? []
        let logos = await logos(for: bracket, family: family, favoriteIDs: favoriteIDs)
        return PlayoffPictureEntry(date: now, league: league, bracket: bracket, favoriteIDs: favoriteIDs,
                                   logos: logos, fetchedAt: fetchedAt, loadFailed: failed,
                                   relevance: relevance(for: bracket, favoriteIDs: favoriteIDs, now: now))
    }

    /// ESPN IDs of the bracket's followed teams: a college team by its college ID, an
    /// NFL team by name (the app's `BracketShareCardModel.favoriteIDs` rule).
    static func favoriteIDs(in bracket: PlayoffBracket, league: Leagues) -> Set<String> {
        let favorites = Favorites()
        var ids: Set<String> = []
        for matchup in bracket.allMatchups {
            for team in [matchup.top.team, matchup.bottom.team].compactMap({ $0 }) where !ids.contains(team.id) {
                let followed = league == .ncaaf || league == .ncaaMBBTournament
                    ? favorites.teamIDs.contains(league.teamID(espnID: team.id))
                    : favorites.contains(team.displayName)
                if followed { ids.insert(team.id) }
            }
        }
        return ids
    }

    /// Every 15 minutes while a game is on, just after the next kickoff, every couple of
    /// hours while the playoffs are on, twice a day before and after them.
    static func refreshDate(for bracket: PlayoffBracket?, failed: Bool, now: Date) -> Date {
        let minute: TimeInterval = 60
        let soonest = now.addingTimeInterval(15 * minute)
        if failed { return now.addingTimeInterval((bracket == nil ? 30 : 15) * minute) }
        guard let bracket else { return now.addingTimeInterval(60 * minute) }
        if bracket.phase == .live || !bracket.liveMatchups.isEmpty { return soonest }

        let scheduled = bracket.allMatchups.filter { $0.state == .scheduled && !$0.isBye && $0.isTimeSet }
        // Kicked off by the clock but not yet live in the payload.
        if scheduled.contains(where: { match in
            guard let kickoff = match.kickoff else { return false }
            return kickoff <= now && now.timeIntervalSince(kickoff) < 5 * 60 * minute
        }) { return soonest }

        let base: TimeInterval
        switch bracket.phase {
        case .tbd, .complete: base = 12 * 60 * minute
        case .projected: base = 6 * 60 * minute
        case .set, .live: base = 2 * 60 * minute
        }
        var next = now.addingTimeInterval(base)
        if let kickoff = scheduled.compactMap(\.kickoff).filter({ $0 > now }).min() {
            next = min(next, kickoff.addingTimeInterval(5 * minute))
        }
        return max(next, soonest)
    }

    private static func relevance(for bracket: PlayoffBracket?, favoriteIDs: Set<String>, now: Date) -> TimelineEntryRelevance {
        guard let bracket else { return TimelineEntryRelevance(score: 1) }
        let live = bracket.liveMatchups
        if live.contains(where: { $0.top.team.map { favoriteIDs.contains($0.id) } == true
            || $0.bottom.team.map { favoriteIDs.contains($0.id) } == true }) {
            return TimelineEntryRelevance(score: 100, duration: 15 * 60)
        }
        if !live.isEmpty { return TimelineEntryRelevance(score: 60, duration: 15 * 60) }
        let soon = bracket.allMatchups.contains { match in
            guard match.state == .scheduled, let kickoff = match.kickoff else { return false }
            return kickoff > now && kickoff.timeIntervalSince(now) < 60 * 60
        }
        return TimelineEntryRelevance(score: soon ? 40 : 5)
    }

    /// Logos for the teams the size shows (medium: this round; large: the bracket),
    /// shrunk to 64px: a full ESPN logo is 500px and a dozen of them decoded would
    /// crowd the widget's memory. Failures fall back to a coloured initial.
    private static func logos(for bracket: PlayoffBracket?, family: WidgetFamily,
                              favoriteIDs: Set<String> = []) async -> [String: Data] {
        guard let bracket else { return [:] }
        let matchups: [PlayoffBracket.Matchup]
        if bracket.isRegional {
            // 68 logos is too many for a widget: the games it can show.
            let entry = PlayoffPictureEntry(date: Date(), league: Leagues(rawValue: bracket.league) ?? .ncaaMBBTournament,
                                            bracket: bracket, favoriteIDs: favoriteIDs)
            var shown = Array(entry.roundGames.prefix(family == .systemLarge ? 10 : 6))
            if family == .systemLarge {
                shown += bracket.allMatchups.filter { game in favoriteIDs.contains { game.involves($0) } }
                if !entry.isEarlyTournament { shown += bracket.from(round: PlayoffBracket.TournamentRoundID.sweet16).allMatchups }
            }
            matchups = shown
        } else if family == .systemLarge {
            matchups = bracket.allMatchups
        } else {
            let index = bracket.currentRoundIndex
            matchups = bracket.rounds.indices.contains(index) ? bracket.rounds[index].matchups : []
        }
        var seen: Set<String> = []
        let wanted = matchups.flatMap { [$0.top.team, $0.bottom.team] }
            .compactMap { team -> (id: String, url: String)? in
                guard let team, let logo = team.logo, !logo.isEmpty, seen.insert(team.id).inserted else { return nil }
                return (team.id, logo)
            }
        let league = bracket.league
        return await withTaskGroup(of: (String, Data?).self) { group in
            for (id, url) in wanted {
                group.addTask {
                    let key = "playoff-\(league)-\(id)"
                    if let cached = WidgetImageCache.shared.getCachedImage(for: key) { return (id, cached) }
                    guard let data = try? await NetworkHandler.getImageFor(url: url, size: .tiny),
                          let small = thumbnail(data) else { return (id, nil) }
                    WidgetImageCache.shared.cacheImage(small, for: key)
                    return (id, small)
                }
            }
            var result: [String: Data] = [:]
            for await (id, data) in group {
                if let data { result[id] = data }
            }
            return result
        }
    }

    private static func thumbnail(_ data: Data, maxPixels: Int = 64) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

// MARK: - Views

struct PlayoffPictureEntryView: View {
    var entry: PlayoffPictureEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .systemLarge { large } else { medium }
        }
        .containerBackground(for: .widget) { WidgetBackground() }
        .widgetURL(entry.url)
    }

    private var accent: Color { WidgetTokens.sport(entry.sport) }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "trophy.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
            Text(entry.title.uppercased())
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(WidgetTokens.inkSoft)
                .lineLimit(1)
            Spacer(minLength: 4)
            if entry.isLive {
                HStack(spacing: 3) {
                    Circle().fill(WidgetTokens.live).frame(width: 5, height: 5)
                    Text("LIVE")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .foregroundStyle(WidgetTokens.live)
                }
            }
            if let label = roundLabel {
                Text(label)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetTokens.ink)
                    .lineLimit(1)
            }
        }
    }

    private var roundLabel: String? {
        guard !entry.isWaiting, let bracket = entry.bracket else { return nil }
        if bracket.champion != nil { return String(localized: "Final") }
        if bracket.phase == .projected { return String(localized: "Projected") }
        return entry.currentRound?.name
    }

    // MARK: Medium

    private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if entry.isWaiting {
                waiting(compact: true)
            } else {
                roundGrid
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var roundGrid: some View {
        let games = entry.roundGames
        if games.count == 1, let game = games.first {
            heroCell(game)
        } else {
            let shown = Array(games.prefix(6))
            let rows = stride(from: 0, to: shown.count, by: 2).map { Array(shown[$0..<min($0 + 2, shown.count)]) }
            let detailed = rows.count <= 2
            VStack(spacing: 5) {
                ForEach(rows.indices, id: \.self) { index in
                    HStack(spacing: 5) {
                        ForEach(rows[index]) { game in
                            gameCell(game, detailed: detailed)
                        }
                        if rows[index].count == 1 {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func gameCell(_ game: PlayoffBracket.Matchup, detailed: Bool) -> some View {
        let when = PlayoffPictureText.kickoff(game, from: entry.date)
        let showsWhenInline = game.state == .scheduled && !detailed
        return VStack(alignment: .leading, spacing: detailed ? 3 : 2) {
            teamLine(game.top, in: game, trailing: showsWhenInline ? when.day : nil)
            teamLine(game.bottom, in: game, trailing: showsWhenInline ? when.time : nil)
            if detailed {
                statusLine(game)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, detailed ? 6 : 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(WidgetTokens.surface, in: RoundedRectangle(cornerRadius: WidgetTokens.radiusSM))
        .overlay(cellBorder(game))
    }

    @ViewBuilder
    private func cellBorder(_ game: PlayoffBracket.Matchup) -> some View {
        let shape = RoundedRectangle(cornerRadius: WidgetTokens.radiusSM)
        if entry.isFavorite(game.top) || entry.isFavorite(game.bottom) {
            shape.strokeBorder(WidgetTokens.star, lineWidth: 1.2)
        } else if game.state == .live {
            shape.strokeBorder(WidgetTokens.live.opacity(0.55), lineWidth: 1)
        }
    }

    /// One side of a game: logo, seed, abbreviation, then the score (or `trailing`).
    private func teamLine(_ slot: PlayoffBracket.Slot, in game: PlayoffBracket.Matchup,
                          trailing: String? = nil, fontSize: CGFloat = 12, logoSize: CGFloat = 14) -> some View {
        let lost = game.state == .final && !slot.isWinner && slot.team != nil && !game.isBye
        let favorite = entry.isFavorite(slot)
        let ink: Color = favorite ? WidgetTokens.star : lost ? WidgetTokens.inkFaint
            : slot.isProjected ? WidgetTokens.inkSoft : WidgetTokens.ink
        return HStack(spacing: 4) {
            logo(slot.team, size: logoSize)
                .opacity(lost ? 0.5 : 1)
            if let seed = slot.seed {
                Text(verbatim: "\(seed)")
                    .font(.system(size: fontSize * 0.72, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(WidgetTokens.inkFaint)
            }
            Text(teamLabel(slot))
                .font(.system(size: fontSize, weight: slot.isWinner || favorite ? .heavy : .semibold, design: .rounded))
                .italic(slot.isProjected)
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 2)
            if let trailing {
                Text(trailing)
                    .font(.system(size: fontSize * 0.8, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkSoft)
                    .lineLimit(1)
            } else if game.state != .scheduled, let score = slot.score {
                Text(score)
                    .font(.system(size: fontSize, weight: slot.isWinner ? .heavy : .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(game.state == .live ? WidgetTokens.ink : lost ? WidgetTokens.inkFaint : WidgetTokens.ink)
            }
        }
    }

    private func teamLabel(_ slot: PlayoffBracket.Slot) -> String {
        guard let team = slot.team else { return "TBD" }
        return team.abbreviation ?? team.shortName
    }

    @ViewBuilder
    private func statusLine(_ game: PlayoffBracket.Matchup) -> some View {
        switch game.state {
        case .live:
            HStack(spacing: 3) {
                Circle().fill(WidgetTokens.live).frame(width: 5, height: 5)
                Text(game.statusDetail ?? String(localized: "Live"))
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(WidgetTokens.live)
                    .lineLimit(1)
            }
        case .final:
            Text(game.statusDetail ?? String(localized: "Final"))
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(WidgetTokens.inkSoft)
                .lineLimit(1)
        case .scheduled:
            Text([game.title, PlayoffPictureText.kickoffLine(game, from: entry.date)].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(WidgetTokens.inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// The final (or any round of one game): both teams large, the score or kickoff
    /// between them.
    private func heroCell(_ game: PlayoffBracket.Matchup) -> some View {
        HStack(spacing: WidgetTokens.space2) {
            heroSide(game.top, in: game)
            VStack(spacing: 3) {
                if let title = game.title {
                    Text(title)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(WidgetTokens.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                if game.state == .scheduled {
                    let when = PlayoffPictureText.kickoff(game, from: entry.date)
                    Text(when.day)
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(WidgetTokens.ink)
                    if !when.time.isEmpty {
                        Text(when.time)
                            .font(.system(.caption, design: .rounded).weight(.semibold))
                            .foregroundStyle(WidgetTokens.inkSoft)
                    }
                } else {
                    Text("\(game.top.score ?? "–")  \(game.bottom.score ?? "–")")
                        .font(.system(size: 24, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(WidgetTokens.ink)
                        .minimumScaleFactor(0.7)
                    if let champion = entry.bracket?.champion, game.state == .final {
                        Label(champion.shortName, systemImage: "trophy.fill")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(entry.favoriteIDs.contains(champion.id) ? WidgetTokens.star : accent)
                            .lineLimit(1)
                    } else {
                        statusLine(game)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            heroSide(game.bottom, in: game)
        }
        .padding(WidgetTokens.space3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WidgetTokens.surface, in: RoundedRectangle(cornerRadius: WidgetTokens.radiusMD))
        .overlay(cellBorder(game))
    }

    private func heroSide(_ slot: PlayoffBracket.Slot, in game: PlayoffBracket.Matchup) -> some View {
        let lost = game.state == .final && !slot.isWinner && slot.team != nil
        return VStack(spacing: 3) {
            logo(slot.team, size: 36)
                .opacity(lost ? 0.5 : 1)
            Text(slot.team.map { $0.abbreviation ?? $0.shortName } ?? (slot.placeholder ?? "TBD"))
                .font(.system(.caption, design: .rounded).weight(.bold))
                .foregroundStyle(entry.isFavorite(slot) ? WidgetTokens.star : lost ? WidgetTokens.inkFaint : WidgetTokens.ink)
                .lineLimit(slot.team == nil ? 2 : 1)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
            if let seed = slot.seed {
                Text(String(localized: "#\(seed) seed"))
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
            }
        }
        .frame(width: 70)
    }

    // MARK: Waiting

    /// Before the field is known: when the playoffs start, and the rounds' dates.
    private func waiting(compact: Bool) -> some View {
        let rounds = (entry.bracket?.rounds ?? []).filter { $0.start != nil }
        let start = rounds.first?.start
        let headline: String
        if entry.league == .ncaaMBBTournament {
            headline = entry.bracket?.selectionSunday().map { String(localized: "Selection Sunday · \(PlayoffPictureText.day($0))") }
                ?? String(localized: "The field is set in March")
        } else if let start, start > entry.date {
            headline = String(localized: "Playoffs start \(PlayoffPictureText.day(start))")
        } else if entry.league == .ncaaf {
            headline = String(localized: "The Playoff starts in December")
        } else {
            headline = String(localized: "Playoffs start in January")
        }
        let detail: String
        if entry.loadFailed && entry.bracket == nil {
            detail = String(localized: "Couldn't load the bracket. Tap to open it in Scoreline.")
        } else if let start, start > entry.date,
                  let days = Calendar.current.dateComponents([.day], from: entry.date, to: start).day, days > 0 {
            detail = entry.league == .ncaaMBBTournament
                ? String(localized: "\(days) days to the first game · the bracket fills in on Selection Sunday")
                : String(localized: "\(days) days to go · the bracket fills in as the field is set")
        } else {
            detail = String(localized: "The bracket fills in as the field is set")
        }
        return VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            Spacer(minLength: 0)
            Image(systemName: "trophy")
                .font(.system(size: compact ? 18 : 28, weight: .semibold))
                .foregroundStyle(accent)
            Text(headline)
                .font(.system(compact ? .headline : .title3, design: .rounded).weight(.bold))
                .foregroundStyle(WidgetTokens.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(detail)
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(WidgetTokens.inkSoft)
                .lineLimit(2)
            if !rounds.isEmpty {
                if compact {
                    Text(rounds.prefix(4).compactMap { round in
                        round.start.map { "\(round.name) \(PlayoffPictureText.shortDay($0))" }
                    }.joined(separator: " · "))
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                } else {
                    VStack(spacing: 6) {
                        ForEach(rounds) { round in
                            HStack {
                                Text(PlayoffPictureText.roundPhrase(round.name))
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .foregroundStyle(WidgetTokens.ink)
                                Spacer()
                                if let start = round.start {
                                    Text(PlayoffPictureText.day(start))
                                        .font(.system(.subheadline, design: .rounded))
                                        .foregroundStyle(WidgetTokens.inkSoft)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(WidgetTokens.surface, in: RoundedRectangle(cornerRadius: WidgetTokens.radiusSM))
                        }
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Large

    private var large: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if entry.isWaiting {
                waiting(compact: false)
            } else if let run = entry.favoriteRun {
                path(run)
                Spacer(minLength: 0)
            } else if entry.isEarlyTournament {
                roundList
                Spacer(minLength: 0)
            } else {
                tree
            }
            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            if entry.loadFailed {
                Label("Offline", systemImage: "wifi.slash")
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
            }
            Spacer()
            if let fetchedAt = entry.fetchedAt {
                WidgetUpdatedLabel(date: fetchedAt)
            }
        }
    }

    // MARK: Large · a followed team's path

    private func path(_ run: PlayoffRun) -> some View {
        let others = entry.roundGames.filter { !$0.involves(run.team.id) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                logo(run.team, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.team.displayName)
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(WidgetTokens.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(run.status)
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(run.isOut ? WidgetTokens.inkSoft : WidgetTokens.star)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let seed = run.seed {
                    VStack(spacing: 0) {
                        Text(verbatim: "\(seed)")
                            .font(.system(size: 18, weight: .heavy, design: .rounded))
                            .foregroundStyle(WidgetTokens.ink)
                        Text("SEED")
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(WidgetTokens.inkFaint)
                    }
                }
            }
            VStack(spacing: 4) {
                ForEach(run.steps) { step in
                    pathRow(step, team: run.team)
                }
            }
            if !others.isEmpty {
                Text((entry.currentRound.map { PlayoffPictureText.roundPhrase($0.name) } ?? String(localized: "This round")).uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(WidgetTokens.inkSoft)
                    .padding(.top, 2)
                VStack(spacing: 3) {
                    ForEach(others.prefix(max(0, 5 - run.steps.count + 1))) { game in
                        otherRow(game)
                    }
                }
            }
        }
    }

    private func pathRow(_ step: PlayoffRun.Step, team: PlayoffBracket.Team) -> some View {
        let isAhead: Bool = { if case .ahead = step.kind { return true }; return false }()
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(step.round.name.uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WidgetTokens.inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let start = step.round.start {
                    Text(PlayoffPictureText.shortDay(start))
                        .font(.system(size: 9, design: .rounded))
                        .foregroundStyle(WidgetTokens.inkFaint)
                }
            }
            .frame(width: 74, alignment: .leading)

            switch step.kind {
            case .bye:
                Text("First-round bye")
                    .font(.system(.caption, design: .rounded).weight(.medium))
                    .foregroundStyle(WidgetTokens.inkSoft)
                Spacer(minLength: 0)
            case .ahead:
                Text("Opponent TBD")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
                Spacer(minLength: 0)
            case .game(let game):
                let ours = game.top.team?.id == team.id ? game.top : game.bottom
                let theirs = game.top.team?.id == team.id ? game.bottom : game.top
                Text("vs")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
                logo(theirs.team, size: 18)
                Text(theirs.team?.shortName ?? theirs.placeholder ?? "TBD")
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .foregroundStyle(theirs.team == nil ? WidgetTokens.inkSoft : WidgetTokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let seed = theirs.seed {
                    Text(verbatim: "(\(seed))")
                        .font(.system(size: 9, design: .rounded))
                        .foregroundStyle(WidgetTokens.inkFaint)
                }
                Spacer(minLength: 4)
                pathResult(game, ours: ours, theirs: theirs)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(isAhead ? WidgetTokens.alt.opacity(0.6) : WidgetTokens.surface,
                    in: RoundedRectangle(cornerRadius: WidgetTokens.radiusSM))
        .overlay {
            if case .game(let game) = step.kind, game.state == .live {
                RoundedRectangle(cornerRadius: WidgetTokens.radiusSM)
                    .strokeBorder(WidgetTokens.live.opacity(0.55), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func pathResult(_ game: PlayoffBracket.Matchup, ours: PlayoffBracket.Slot, theirs: PlayoffBracket.Slot) -> some View {
        let score = "\(ours.score ?? "–")–\(theirs.score ?? "–")"
        switch game.state {
        case .final:
            Text(verbatim: "\(ours.isWinner ? String(localized: "W") : String(localized: "L")) \(score)")
                .font(.system(.caption, design: .rounded).weight(.heavy))
                .monospacedDigit()
                .foregroundStyle(ours.isWinner ? WidgetTokens.ink : WidgetTokens.inkSoft)
        case .live:
            VStack(alignment: .trailing, spacing: 0) {
                Text(score)
                    .font(.system(.caption, design: .rounded).weight(.heavy))
                    .monospacedDigit()
                    .foregroundStyle(WidgetTokens.ink)
                Text(game.statusDetail ?? String(localized: "Live"))
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(WidgetTokens.live)
                    .lineLimit(1)
            }
        case .scheduled:
            let when = PlayoffPictureText.kickoff(game, from: entry.date)
            VStack(alignment: .trailing, spacing: 0) {
                Text(when.day)
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .foregroundStyle(WidgetTokens.ink)
                if !when.time.isEmpty {
                    Text(when.time)
                        .font(.system(size: 9, design: .rounded))
                        .foregroundStyle(WidgetTokens.inkSoft)
                }
            }
        }
    }

    /// The round's other games, one line each.
    private func otherRow(_ game: PlayoffBracket.Matchup) -> some View {
        HStack(spacing: 6) {
            teamLine(game.top, in: game, trailing: game.state == .scheduled ? "" : nil, fontSize: 11, logoSize: 13)
                .frame(maxWidth: .infinity)
            Text(game.state == .scheduled ? "vs" : "–")
                .font(.system(size: 9, design: .rounded))
                .foregroundStyle(WidgetTokens.inkFaint)
            teamLine(game.bottom, in: game, trailing: game.state == .scheduled ? "" : nil, fontSize: 11, logoSize: 13)
                .frame(maxWidth: .infinity)
            Group {
                switch game.state {
                case .live:
                    Text(game.statusDetail ?? String(localized: "Live")).foregroundStyle(WidgetTokens.live)
                case .final:
                    Text(game.statusDetail ?? String(localized: "Final")).foregroundStyle(WidgetTokens.inkSoft)
                case .scheduled:
                    Text(PlayoffPictureText.kickoffLine(game, from: entry.date)).foregroundStyle(WidgetTokens.inkSoft)
                }
            }
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 78, alignment: .trailing)
        }
    }

    // MARK: Large · a round too big for a tree

    /// The tournament's early rounds: the games that matter most right now, one line each.
    private var roundList: some View {
        let games = Array(entry.roundGames.prefix(10))
        let remaining = max(entry.roundGames.count - games.count, 0)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(games) { game in
                otherRow(game)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(WidgetTokens.surface, in: RoundedRectangle(cornerRadius: WidgetTokens.radiusSM))
            }
            if remaining > 0 {
                Text("+\(remaining) more games")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
            }
        }
    }

    // MARK: Large · both halves

    private var tree: some View {
        let shown = entry.bracket.map { $0.isRegional ? $0.from(round: PlayoffBracket.TournamentRoundID.sweet16) : $0 }
        let layout = PlayoffTreeLayout(bracket: shown)
        return VStack(spacing: 5) {
            HStack(spacing: 4) {
                Color.clear.frame(width: 12, height: 1)
                ForEach(layout.roundNames, id: \.self) { name in
                    Text(name.uppercased())
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(WidgetTokens.inkFaint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
            }
            if let first = layout.halves.first {
                half(first)
            }
            if let final = layout.final {
                finalRow(final, name: layout.finalRoundName)
            }
            if layout.halves.count > 1 {
                half(layout.halves[1])
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func half(_ half: PlayoffTreeLayout.Half) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Text(half.title ?? "")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(WidgetTokens.inkSoft)
                .fixedSize()
                .rotationEffect(.degrees(-90))
                .frame(width: 12)
            ForEach(half.rounds) { round in
                VStack(spacing: 3) {
                    ForEach(round.matchups) { game in
                        miniCell(game)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func miniCell(_ game: PlayoffBracket.Matchup) -> some View {
        VStack(spacing: 1) {
            miniLine(game.top, in: game)
            if game.isBye {
                Text("BYE")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WidgetTokens.inkFaint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                miniLine(game.bottom, in: game)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WidgetTokens.surface, in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            let shape = RoundedRectangle(cornerRadius: 5)
            if entry.isFavorite(game.top) || entry.isFavorite(game.bottom) {
                shape.strokeBorder(WidgetTokens.star, lineWidth: 1)
            } else if game.state == .live {
                shape.strokeBorder(WidgetTokens.live.opacity(0.6), lineWidth: 1)
            }
        }
    }

    private func miniLine(_ slot: PlayoffBracket.Slot, in game: PlayoffBracket.Matchup) -> some View {
        let lost = game.state == .final && !slot.isWinner && slot.team != nil && !game.isBye
        let favorite = entry.isFavorite(slot)
        return HStack(spacing: 2) {
            if let seed = slot.seed {
                Text(verbatim: "\(seed)")
                    .font(.system(size: 7, weight: .medium, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkFaint)
                    .frame(width: 9, alignment: .trailing)
            }
            Text(slot.team.map { $0.abbreviation ?? $0.shortName } ?? "TBD")
                .font(.system(size: 10, weight: slot.isWinner || favorite ? .heavy : .semibold, design: .rounded))
                .foregroundStyle(favorite ? WidgetTokens.star : lost || slot.team == nil ? WidgetTokens.inkFaint : WidgetTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 1)
            if game.state != .scheduled, let score = slot.score {
                Text(score)
                    .font(.system(size: 10, weight: slot.isWinner ? .heavy : .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(lost ? WidgetTokens.inkFaint : game.state == .live ? WidgetTokens.live : WidgetTokens.ink)
            }
        }
    }

    private func finalRow(_ game: PlayoffBracket.Matchup, name: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "trophy.fill")
                .font(.system(size: 12))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(game.title ?? name ?? String(localized: "Final"))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(WidgetTokens.ink)
                    .lineLimit(1)
                Text(game.state == .scheduled ? PlayoffPictureText.kickoffLine(game, from: entry.date)
                     : entry.bracket?.champion.map { String(localized: "Champions: \($0.shortName)") } ?? (game.statusDetail ?? ""))
                    .font(.system(size: 9, design: .rounded))
                    .foregroundStyle(WidgetTokens.inkSoft)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            miniCell(game)
                .frame(width: 92, height: 32)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(WidgetTokens.sportTint(entry.sport), in: RoundedRectangle(cornerRadius: WidgetTokens.radiusSM))
    }

    // MARK: Logos

    @ViewBuilder
    private func logo(_ team: PlayoffBracket.Team?, size: CGFloat) -> some View {
        if let team, let data = entry.logos[team.id], let image = widgetImage(from: data) {
            image
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else if let team {
            Circle()
                .fill(Color(playoffHex: team.color) ?? WidgetTokens.alt)
                .overlay(
                    Text(String((team.abbreviation ?? team.shortName).prefix(size >= 24 ? 3 : 1)))
                        .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                        .foregroundStyle(team.color == nil ? WidgetTokens.inkSoft : .white)
                        .minimumScaleFactor(0.5)
                )
                .frame(width: size, height: size)
        } else {
            Circle()
                .strokeBorder(WidgetTokens.inkFaint, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .frame(width: size, height: size)
        }
    }
}

/// The bracket's rounds before the final, cut into halves (AFC / NFC; the CFP's two
/// sides). Matchups come in display order with feeders beside what they feed, so the
/// top half of one round only feeds the top half of the next — the share card's split.
struct PlayoffTreeLayout {
    struct Half {
        var title: String?
        var rounds: [PlayoffBracket.Round]
    }

    var halves: [Half] = []
    var final: PlayoffBracket.Matchup?
    var finalRoundName: String?

    var roundNames: [String] { halves.first?.rounds.map(\.name) ?? [] }

    init(bracket: PlayoffBracket?) {
        guard var rounds = bracket?.rounds else { return }
        if let last = rounds.last, last.matchups.count == 1 {
            final = last.matchups.first
            finalRoundName = last.name
            rounds.removeLast()
        }
        let splits = !rounds.isEmpty && rounds.allSatisfy { $0.matchups.count >= 2 && $0.matchups.count.isMultiple(of: 2) }
        guard splits else {
            halves = rounds.isEmpty ? [] : [Half(title: nil, rounds: rounds)]
            return
        }
        func half(_ upper: Bool) -> Half {
            let halfRounds = rounds.map { round in
                let cut = round.matchups.count / 2
                var copy = round
                copy.matchups = Array(upper ? round.matchups[..<cut] : round.matchups[cut...])
                return copy
            }
            let sections = Set(halfRounds.flatMap(\.matchups).compactMap(\.section))
            return Half(title: sections.count == 1 ? sections.first : nil, rounds: halfRounds)
        }
        halves = [half(true), half(false)]
    }
}

private extension Color {
    /// ESPN's team colour ("00338d", no "#").
    init?(playoffHex hex: String?) {
        guard let hex, hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255,
                  opacity: 1)
    }
}

// MARK: - Widget

struct PlayoffPictureWidget: Widget {
    let kind = "PlayoffPictureWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: PlayoffPictureIntent.self, provider: PlayoffPictureProvider()) { entry in
            PlayoffPictureEntryView(entry: entry)
        }
        .configurationDisplayName("Playoff Picture")
        .description("The NFL playoffs, the College Football Playoff or the college basketball tournament: this round's games and your team's road to the title.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

// MARK: - Samples

/// Brackets for the placeholder, the widget gallery and previews.
enum PlayoffPictureSamples {
    private static func team(_ id: String, _ name: String, _ short: String, _ abbr: String,
                             _ color: String) -> PlayoffBracket.Team {
        .init(id: id, displayName: name, shortName: short, abbreviation: abbr, color: color,
              logo: nil, record: nil)
    }

    private static func slot(_ team: PlayoffBracket.Team?, _ seed: Int?, _ score: String? = nil,
                             won: Bool = false, placeholder: String? = nil) -> PlayoffBracket.Slot {
        .init(team: team, seed: seed, score: score, isWinner: won, placeholder: placeholder)
    }

    /// The NFL playoffs in the middle of the Divisional round.
    static var nfl: PlayoffBracket {
        let den = team("7", "Denver Broncos", "Broncos", "DEN", "fb4f14")
        let ne = team("17", "New England Patriots", "Patriots", "NE", "002244")
        let jax = team("30", "Jacksonville Jaguars", "Jaguars", "JAX", "006778")
        let pit = team("23", "Pittsburgh Steelers", "Steelers", "PIT", "000000")
        let hou = team("34", "Houston Texans", "Texans", "HOU", "03202f")
        let buf = team("2", "Buffalo Bills", "Bills", "BUF", "00338d")
        let lac = team("24", "Los Angeles Chargers", "Chargers", "LAC", "0080c6")
        let sea = team("26", "Seattle Seahawks", "Seahawks", "SEA", "002244")
        let chi = team("3", "Chicago Bears", "Bears", "CHI", "0b1c3a")
        let phi = team("21", "Philadelphia Eagles", "Eagles", "PHI", "004c54")
        let car = team("29", "Carolina Panthers", "Panthers", "CAR", "0085ca")
        let lar = team("14", "Los Angeles Rams", "Rams", "LAR", "003594")
        let sf = team("25", "San Francisco 49ers", "49ers", "SF", "aa0000")
        let gb = team("9", "Green Bay Packers", "Packers", "GB", "204e32")

        func done(_ id: String, _ section: String, _ a: PlayoffBracket.Slot, _ b: PlayoffBracket.Slot) -> PlayoffBracket.Matchup {
            .init(id: id, section: section, date: "2026-01-11T18:00Z", isTimeSet: true, top: a, bottom: b,
                  state: .final, statusDetail: "Final")
        }
        func bye(_ id: String, _ section: String, _ team: PlayoffBracket.Team) -> PlayoffBracket.Matchup {
            .init(id: id, section: section, top: slot(team, 1), bottom: .empty, state: .final, isBye: true)
        }
        let soon = Date().addingTimeInterval(26 * 3600).ISO8601Format()
        let later = Date().addingTimeInterval(30 * 3600).ISO8601Format()
        let wildCard = PlayoffBracket.Round(id: "wildcard", name: "Wild Card", startDate: "2026-01-10T21:30Z", endDate: "2026-01-13T01:15Z", matchups: [
            bye("afc-wc-bye", "AFC", den),
            done("afc-wc-3v6", "AFC", slot(jax, 3, "24"), slot(buf, 6, "27", won: true)),
            done("afc-wc-2v7", "AFC", slot(ne, 2, "16", won: true), slot(lac, 7, "3")),
            done("afc-wc-4v5", "AFC", slot(pit, 4, "6"), slot(hou, 5, "30", won: true)),
            bye("nfc-wc-bye", "NFC", sea),
            done("nfc-wc-3v6", "NFC", slot(phi, 3, "19"), slot(sf, 6, "23", won: true)),
            done("nfc-wc-2v7", "NFC", slot(chi, 2, "31", won: true), slot(gb, 7, "27")),
            done("nfc-wc-4v5", "NFC", slot(car, 4, "31"), slot(lar, 5, "34", won: true)),
        ])
        let divisional = PlayoffBracket.Round(id: "divisional", name: "Divisional", startDate: "2026-01-17T21:30Z", endDate: "2026-01-18T23:30Z", matchups: [
            .init(id: "afc-div-1", section: "AFC", date: "2026-01-17T21:30Z", isTimeSet: true,
                  top: slot(den, 1, "17"), bottom: slot(buf, 6, "20"), state: .live, statusDetail: "Q3 4:21",
                  topFeeder: "afc-wc-bye", bottomFeeder: "afc-wc-3v6"),
            .init(id: "afc-div-2", section: "AFC", date: soon, isTimeSet: true,
                  top: slot(ne, 2), bottom: slot(hou, 5), topFeeder: "afc-wc-2v7", bottomFeeder: "afc-wc-4v5"),
            .init(id: "nfc-div-1", section: "NFC", date: "2026-01-18T01:00Z", isTimeSet: true,
                  top: slot(sea, 1, "41", won: true), bottom: slot(sf, 6, "6"), state: .final, statusDetail: "Final",
                  topFeeder: "nfc-wc-bye", bottomFeeder: "nfc-wc-3v6"),
            .init(id: "nfc-div-2", section: "NFC", date: later, isTimeSet: true,
                  top: slot(chi, 2), bottom: slot(lar, 5), topFeeder: "nfc-wc-2v7", bottomFeeder: "nfc-wc-4v5"),
        ])
        let conference = PlayoffBracket.Round(id: "conference", name: "Conference", startDate: "2026-01-25T20:00Z", endDate: "2026-01-25T23:30Z", matchups: [
            .init(id: "afc-conf", section: "AFC", title: String(localized: "AFC Championship"), date: "2026-01-25T05:00Z",
                  top: slot(nil, nil, placeholder: "Divisional winner"), bottom: slot(nil, nil, placeholder: "Divisional winner"),
                  topFeeder: "afc-div-1", bottomFeeder: "afc-div-2"),
            .init(id: "nfc-conf", section: "NFC", title: String(localized: "NFC Championship"), date: "2026-01-25T05:00Z",
                  top: slot(sea, 1), bottom: slot(nil, nil, placeholder: "Divisional winner"),
                  topFeeder: "nfc-div-1", bottomFeeder: "nfc-div-2"),
        ])
        let superBowl = PlayoffBracket.Round(id: "superbowl", name: "Super Bowl", startDate: "2026-02-08T23:30Z", endDate: "2026-02-08T23:30Z", matchups: [
            .init(id: "superbowl", title: String(localized: "Super Bowl LX"), date: "2026-02-08T23:30Z", isTimeSet: true,
                  top: slot(nil, nil, placeholder: "AFC champion"), bottom: slot(nil, nil, placeholder: "NFC champion"),
                  topFeeder: "afc-conf", bottomFeeder: "nfc-conf"),
        ])
        return PlayoffBracket(league: Leagues.nfl.rawValue, season: 2025, title: "NFL Playoffs", phase: .live,
                              rounds: [wildCard, divisional, conference, superBowl])
    }

    /// The CFP with the field set and the first round to come.
    static var cfp: PlayoffBracket {
        let seeds: [Int: PlayoffBracket.Team] = [
            1: team("61", "Georgia Bulldogs", "Georgia", "UGA", "ba0c2f"),
            2: team("254", "Utah Utes", "Utah", "UTAH", "cc0000"),
            3: team("87", "Notre Dame Fighting Irish", "Notre Dame", "ND", "0c2340"),
            4: team("154", "Wake Forest Demon Deacons", "Wake Forest", "WAKE", "9e7e38"),
            5: team("251", "Texas Longhorns", "Texas", "TEX", "bf5700"),
            6: team("2633", "Tennessee Volunteers", "Tennessee", "TENN", "ff8200"),
            7: team("2390", "Miami Hurricanes", "Miami", "MIA", "005030"),
            8: team("252", "BYU Cougars", "BYU", "BYU", "002e5d"),
            9: team("84", "Indiana Hoosiers", "Indiana", "IU", "990000"),
            10: team("2641", "Texas Tech Red Raiders", "Texas Tech", "TTU", "cc0000"),
            11: team("2294", "Iowa Hawkeyes", "Iowa", "IOWA", "000000"),
            12: team("68", "Boise State Broncos", "Boise State", "BOIS", "0033a0"),
        ]
        let bowls: [Int: (String, String)] = [1: ("Peach Bowl", "2027-01-01T21:00Z"), 4: ("Rose Bowl", "2027-01-02T01:00Z"),
                                              2: ("Fiesta Bowl", "2026-12-31T00:30Z"), 3: ("Cotton Bowl", "2027-01-01T17:00Z")]
        let firstRoundDate = Date().addingTimeInterval(20 * 3600).ISO8601Format()
        var firstRound: [PlayoffBracket.Matchup] = []
        var quarterfinals: [PlayoffBracket.Matchup] = []
        for host in [1, 4, 2, 3] {
            let high = 9 - host, low = 8 + host
            firstRound.append(.init(id: "cfp-r1-\(high)v\(low)", date: firstRoundDate, isTimeSet: true,
                                    top: slot(seeds[high], high), bottom: slot(seeds[low], low)))
            quarterfinals.append(.init(id: "cfp-qf-\(host)", title: bowls[host]?.0, date: bowls[host]?.1, isTimeSet: true,
                                       top: slot(seeds[host], host), bottom: slot(nil, nil, placeholder: "#\(high)/#\(low) winner"),
                                       bottomFeeder: "cfp-r1-\(high)v\(low)"))
        }
        let semis: [PlayoffBracket.Matchup] = [
            .init(id: "cfp-sf-1", title: String(localized: "Orange Bowl"), date: "2027-01-15T00:30Z", isTimeSet: true,
                  top: slot(nil, nil, placeholder: "Peach Bowl winner"), bottom: slot(nil, nil, placeholder: "Rose Bowl winner"),
                  topFeeder: "cfp-qf-1", bottomFeeder: "cfp-qf-4"),
            .init(id: "cfp-sf-2", title: String(localized: "Sugar Bowl"), date: "2027-01-16T00:30Z", isTimeSet: true,
                  top: slot(nil, nil, placeholder: "Fiesta Bowl winner"), bottom: slot(nil, nil, placeholder: "Cotton Bowl winner"),
                  topFeeder: "cfp-qf-2", bottomFeeder: "cfp-qf-3"),
        ]
        let championship = PlayoffBracket.Matchup(id: "cfp-final", title: String(localized: "National Championship"), date: "2027-01-26T00:30Z", isTimeSet: true,
                                                  top: slot(nil, nil, placeholder: "Orange Bowl winner"),
                                                  bottom: slot(nil, nil, placeholder: "Sugar Bowl winner"),
                                                  topFeeder: "cfp-sf-1", bottomFeeder: "cfp-sf-2")
        return PlayoffBracket(league: Leagues.ncaaf.rawValue, season: 2026, title: "College Football Playoff", phase: .set, rounds: [
            .init(id: "first-round", name: "First Round", startDate: firstRoundDate, endDate: firstRoundDate, matchups: firstRound),
            .init(id: "quarterfinals", name: "Quarterfinals", startDate: "2026-12-31T00:30Z", endDate: "2027-01-02T01:00Z", matchups: quarterfinals),
            .init(id: "semifinals", name: "Semifinals", startDate: "2027-01-15T00:30Z", endDate: "2027-01-16T00:30Z", matchups: semis),
            .init(id: "final", name: "Championship", startDate: "2027-01-26T00:30Z", endDate: "2027-01-26T00:30Z", matchups: [championship]),
        ])
    }

    /// Before the field exists: empty rounds with dates.
    static var nflWaiting: PlayoffBracket {
        let rounds: [(String, String, String, Int)] = [
            ("wildcard", "Wild Card", "2027-01-16T05:00Z", 6),
            ("divisional", "Divisional", "2027-01-23T05:00Z", 4),
            ("conference", "Conference", "2027-01-31T05:00Z", 2),
            ("superbowl", "Super Bowl", "2027-02-14T23:30Z", 1),
        ]
        return PlayoffBracket(league: Leagues.nfl.rawValue, season: 2026, title: "NFL Playoffs", phase: .tbd, rounds: rounds.map { id, name, date, count in
            PlayoffBracket.Round(id: id, name: name, startDate: date, endDate: date, matchups: (0..<count).map {
                .init(id: "\(id)-\($0)", date: date, top: .empty, bottom: .empty)
            })
        })
    }

    static var nflEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .nfl, bracket: nfl, fetchedAt: Date())
    }

    /// Following the Bills.
    static var nflFavoriteEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .nfl, bracket: nfl, favoriteIDs: ["2"], fetchedAt: Date())
    }

    static var cfpEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .ncaaf, bracket: cfp, fetchedAt: Date())
    }

    /// Following Notre Dame (a first-round bye as the 3 seed).
    static var cfpFavoriteEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .ncaaf, bracket: cfp, favoriteIDs: ["87"], fetchedAt: Date())
    }

    /// The basketball tournament at the Sweet 16, seeds from 2026.
    static var tournament: PlayoffBracket {
        typealias IDs = PlayoffBracket.TournamentRoundID
        let field: [(String, [(String, String, Int)])] = [
            ("East", [("150", "DUKE", 1), ("2599", "SJU", 5), ("127", "MSU", 3), ("41", "CONN", 2)]),
            ("South", [("2294", "IOWA", 9), ("158", "NEB", 4), ("356", "ILL", 3), ("248", "HOU", 2)]),
            ("West", [("12", "ARIZ", 1), ("8", "ARK", 4), ("251", "TEX", 11), ("2509", "PUR", 2)]),
            ("Midwest", [("130", "MICH", 1), ("333", "ALA", 4), ("2633", "TENN", 6), ("66", "ISU", 2)]),
        ]
        var sweet16: [PlayoffBracket.Matchup] = []
        var elite8: [PlayoffBracket.Matchup] = []
        for (region, teams) in field {
            let slug = region.lowercased()
            for i in 0..<2 {
                let (aID, a, sa) = teams[i * 2], (bID, b, sb) = teams[i * 2 + 1]
                let live = region == "East" && i == 0
                sweet16.append(.init(id: "\(slug)-s16-\(i + 1)", section: region, date: "2026-03-27T23:10Z", isTimeSet: true,
                                     top: slot(team(aID, a, a, a, "1f4e8c"), sa, live ? "41" : nil),
                                     bottom: slot(team(bID, b, b, b, "8c1f1f"), sb, live ? "38" : nil),
                                     state: live ? .live : .scheduled, statusDetail: live ? "2nd 9:12" : nil))
            }
            elite8.append(.init(id: "\(slug)-e8", section: region, date: "2026-03-29T05:00Z", top: .empty, bottom: .empty,
                                topFeeder: "\(slug)-s16-1", bottomFeeder: "\(slug)-s16-2"))
        }
        let semis: [PlayoffBracket.Matchup] = [
            .init(id: "final-four-1", date: "2026-04-04T05:00Z", top: .empty, bottom: .empty, topFeeder: "east-e8", bottomFeeder: "south-e8"),
            .init(id: "final-four-2", date: "2026-04-04T05:00Z", top: .empty, bottom: .empty, topFeeder: "west-e8", bottomFeeder: "midwest-e8"),
        ]
        let final = PlayoffBracket.Matchup(id: "championship", title: "National Championship", date: "2026-04-06T05:00Z",
                                           top: .empty, bottom: .empty, topFeeder: "final-four-1", bottomFeeder: "final-four-2")
        return PlayoffBracket(league: Leagues.ncaaMBBTournament.rawValue, season: 2026, title: "College Basketball Tournament",
                              phase: .live, rounds: [
                                .init(id: IDs.sweet16, name: "Sweet 16", startDate: "2026-03-26T23:10Z", endDate: "2026-03-28T02:00Z", matchups: sweet16),
                                .init(id: IDs.elite8, name: "Elite Eight", startDate: "2026-03-28T22:00Z", endDate: nil, matchups: elite8),
                                .init(id: IDs.finalFour, name: "Final Four", startDate: "2026-04-04T22:09Z", endDate: nil, matchups: semis),
                                .init(id: IDs.final, name: "Championship", startDate: "2026-04-07T00:50Z", endDate: nil, matchups: [final]),
                              ], regions: field.map(\.0))
    }

    static var tournamentEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .ncaaMBBTournament, bracket: tournament, fetchedAt: Date())
    }

    /// Following Texas, an 11 seed in the Sweet 16.
    static var tournamentFavoriteEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .ncaaMBBTournament, bracket: tournament, favoriteIDs: ["251"], fetchedAt: Date())
    }

    static var waitingEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .nfl, bracket: nflWaiting, fetchedAt: Date())
    }

    static var offlineEntry: PlayoffPictureEntry {
        PlayoffPictureEntry(date: Date(), league: .ncaaf, bracket: nil, loadFailed: true)
    }
}

// MARK: - Previews

#Preview("Medium · NFL", as: .systemMedium) {
    PlayoffPictureWidget()
} timeline: {
    PlayoffPictureSamples.nflFavoriteEntry
    PlayoffPictureSamples.cfpEntry
    PlayoffPictureSamples.tournamentEntry
    PlayoffPictureSamples.waitingEntry
    PlayoffPictureSamples.offlineEntry
}

#Preview("Large · path", as: .systemLarge) {
    PlayoffPictureWidget()
} timeline: {
    PlayoffPictureSamples.nflFavoriteEntry
    PlayoffPictureSamples.cfpFavoriteEntry
    PlayoffPictureSamples.tournamentFavoriteEntry
}

#Preview("Large · bracket", as: .systemLarge) {
    PlayoffPictureWidget()
} timeline: {
    PlayoffPictureSamples.nflEntry
    PlayoffPictureSamples.cfpEntry
    PlayoffPictureSamples.tournamentEntry
    PlayoffPictureSamples.waitingEntry
}
#endif
