//
//  BracketShareCard.swift
//  SportsCal
//
//  The playoff bracket as a share card: a tall 1080px-wide image (at least 1080×1920,
//  story-sized) of the NFL or College Football Playoff bracket as filled in so far,
//  with the user's followed team picked out. Shared from the bracket's header.
//
//  Layout: the bracket folds in half so it reads top to bottom on a phone. The rounds
//  before the final split into an upper and a lower half (AFC / NFC; the CFP's 1–4
//  and 2–3 sides), each drawn left to right with the shared `BracketTreeView`, and
//  the final sits between them.
//

import SwiftUI
import SportsCalModel

// MARK: - Model

/// What the bracket card shows, resolved from a `PlayoffBracket` (pure, so the
/// previews and the share text read the same values).
struct BracketShareCardModel {
    struct Half {
        /// "AFC"; nil where the bracket has no named halves.
        var title: String?
        var rounds: [PlayoffBracket.Round]
    }

    var bracket: PlayoffBracket
    var league: Leagues
    /// The rounds before the final, split into halves (one half if they don't split).
    var halves: [Half]
    /// The last round's single matchup, drawn on its own.
    var final: PlayoffBracket.Matchup?
    var finalRoundName: String?
    /// ESPN IDs of the teams the user follows that are in the bracket.
    var favoriteIDs: Set<String>

    init(bracket: PlayoffBracket, league: Leagues, favoriteIDs: Set<String> = []) {
        let bracket = Self.cardBracket(bracket, favoriteIDs: favoriteIDs)
        self.bracket = bracket
        self.league = league
        self.favoriteIDs = favoriteIDs

        var rounds = bracket.rounds
        if let last = rounds.last, last.matchups.count == 1 {
            final = last.matchups.first
            finalRoundName = last.name
            rounds.removeLast()
        }
        // Split each round down the middle. Matchups come in display order with
        // feeders beside what they feed, so the top half of one round feeds only the
        // top half of the next.
        let splits = !rounds.isEmpty && rounds.allSatisfy { $0.matchups.count >= 2 && $0.matchups.count.isMultiple(of: 2) }
        if splits {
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
        } else {
            halves = rounds.isEmpty ? [] : [Half(title: nil, rounds: rounds)]
        }
    }

    var sport: SportType { SportType(league: league) }

    /// The part of a tournament bracket that fits the card. Through the second round:
    /// one region (the followed team's, else one with a game on, else the first), 64 → 1
    /// with the regional final in the middle; from the Sweet 16: the last 16 through the
    /// title game. Other brackets are drawn whole.
    static func cardBracket(_ bracket: PlayoffBracket, favoriteIDs: Set<String>) -> PlayoffBracket {
        typealias IDs = PlayoffBracket.TournamentRoundID
        guard bracket.isRegional, bracket.hasField, let regions = bracket.regions else { return bracket }
        let index = bracket.currentRoundIndex
        let current = bracket.rounds.indices.contains(index) ? bracket.rounds[index].id : IDs.sweet16
        guard [IDs.opening, IDs.firstRound, IDs.secondRound].contains(current) else {
            return bracket.from(round: IDs.sweet16)
        }
        let favorite = favoriteIDs.lazy.compactMap { bracket.region(of: $0) }.first
        let live = bracket.liveMatchups.lazy.compactMap(\.section).first
        guard let region = favorite ?? live ?? regions.first else { return bracket }
        var card = bracket.regionBracket(region)
        card.title = bracket.title
        return card
    }

    /// "NFL Playoffs" / "College Football Playoff".
    var title: String { bracket.title }

    /// "2025 season" — ESPN's season year, which the January games belong to.
    var seasonText: String { String(localized: "\(String(bracket.season)) season") }

    /// The round being played or up next ("Divisional"), or the champion.
    var statusText: String {
        if let champion = bracket.champion { return String(localized: "Champions: \(champion.displayName)") }
        switch bracket.phase {
        case .tbd: return String(localized: "The field isn't set yet")
        case .projected: return String(localized: "Projected field")
        case .set, .live, .complete:
            let index = bracket.currentRoundIndex
            guard bracket.rounds.indices.contains(index) else { return "" }
            let round = Self.roundPhrase(bracket.rounds[index].name)
            return bracket.phase == .live ? String(localized: "\(round) · Live") : round
        }
    }

    /// The followed team's run: "Bills · Divisional Round", "Bills · Out in the Wild Card Round".
    var favoriteLine: String? {
        // The followed team that went furthest.
        var best: (team: PlayoffBracket.Team, round: Int, matchup: PlayoffBracket.Matchup)?
        for (index, round) in bracket.rounds.enumerated() {
            for matchup in round.matchups {
                for slot in [matchup.top, matchup.bottom] {
                    guard let team = slot.team, favoriteIDs.contains(team.id), !slot.isProjected else { continue }
                    if best == nil || index >= best!.round { best = (team, index, matchup) }
                }
            }
        }
        guard let best else { return nil }
        let name = best.team.shortName
        let roundName = bracket.rounds[best.round].name
        if bracket.champion?.id == best.team.id { return String(localized: "\(name) · Champions") }
        if best.matchup.isBye { return String(localized: "\(name) · First-round bye") }
        let lost = best.matchup.state == .final && best.matchup.advancing.map { $0.id != best.team.id } == true
        if lost {
            let isTitleGame = best.round == bracket.rounds.count - 1
            return isTitleGame ? String(localized: "\(name) · Runners-up") : String(localized: "\(name) · Out in the \(Self.roundPhrase(roundName))")
        }
        return "\(name) · \(Self.roundPhrase(roundName))"
    }

    /// "Wild Card" → "Wild Card Round"; names that read whole stay as they are.
    static func roundPhrase(_ name: String) -> String {
        let lower = name.lowercased()
        if ["sweet 16", "elite eight", "final four", "first four"].contains(lower) { return name }
        if lower.hasSuffix("round") || lower.hasSuffix("s") || lower.contains("bowl")
            || lower.contains("championship") || lower == "conference" {
            return lower == "conference" ? String(localized: "Conference Championship") : name
        }
        return String(localized: "\(name) Round")
    }

    /// The share message lead: "NFL Playoffs bracket · Divisional Round · Live".
    var summary: String {
        [title + " bracket", statusText].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Recipients without the app land on the home page, with its App Store banner.
    static let link = URL(string: "https://\(DeepLink.host)")

    var message: String {
        [summary, Self.link?.absoluteString].compactMap { $0 }.joined(separator: "\n")
    }

    var logoURLs: [URL] {
        var seen: Set<String> = []
        return bracket.allMatchups.flatMap { [$0.top.team?.logo, $0.bottom.team?.logo] }
            .compactMap { $0 }
            .filter { seen.insert($0).inserted }
            .compactMap(URL.init(string:))
    }

    /// Telemetry `state`, in the game cards' vocabulary.
    var telemetryState: String {
        switch bracket.phase {
        case .tbd, .projected, .set: return "upcoming"
        case .live: return "live"
        case .complete: return "final"
        }
    }

    /// ESPN IDs of the bracket's teams that `favorites` follows. A college team is
    /// followed by its college ID; an NFL team by name.
    @MainActor
    static func favoriteIDs(in bracket: PlayoffBracket, league: Leagues, favorites: Favorites) -> Set<String> {
        var ids: Set<String> = []
        for matchup in bracket.allMatchups {
            for team in [matchup.top.team, matchup.bottom.team].compactMap({ $0 }) {
                // College teams are followed by ID (basketball's are bare ESPN IDs).
                let followed = league == .ncaaf || league == .ncaaMBBTournament
                    ? favorites.teamIDs.contains(league.teamID(espnID: team.id))
                    : favorites.contains(team.displayName)
                if followed { ids.insert(team.id) }
            }
        }
        return ids
    }
}

// MARK: - Card view

/// The bracket card, drawn 360pt wide (1080px at 3×) and at least 640pt tall.
struct BracketShareCardView: View {
    static let width: CGFloat = 360
    static let minHeight: CGFloat = 640

    let model: BracketShareCardModel
    var logos: [URL: Image] = [:]

    private let background = Color(red: 0.055, green: 0.063, blue: 0.086)
    private let ink = Color.white
    private let inkSoft = Color.white.opacity(0.62)
    private let inkFaint = Color.white.opacity(0.38)
    /// The followed team's marker: a warm gold that no team colour or the sport
    /// accent is mistaken for.
    private let favorite = Color(red: 1, green: 0.78, blue: 0.2)

    private var accent: Color { .app(model.sport) }
    private let contentWidth: CGFloat = 360 - 40
    private let connectorWidth: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Spacer(minLength: 0)
            if let first = model.halves.first {
                half(first, showsHeaders: true)
            }
            if let final = model.final {
                finalCard(final)
            }
            if model.halves.count > 1 {
                half(model.halves[1], showsHeaders: false)
            }
            Spacer(minLength: 0)
            ShareCardBrandFooter(link: DeepLink.host, accent: .appAccent, showsStoreLine: true)
                .padding(.top, 4)
        }
        .padding(20)
        .frame(width: Self.width)
        .frame(minHeight: Self.minHeight)
        .background {
            ZStack {
                background
                RadialGradient(colors: [accent.opacity(0.3), .clear], center: .top, startRadius: 0, endRadius: 340)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "trophy.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                Text(model.seasonText.uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(inkSoft)
                Spacer(minLength: 8)
                phasePill
            }
            Text(model.title)
                .font(.system(size: 26, weight: .heavy))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(model.statusText)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(model.bracket.phase == .live ? Color.red : inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let line = model.favoriteLine {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").font(.system(size: 11, weight: .bold))
                    Text(line).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(favorite)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(favorite.opacity(0.14), in: Capsule())
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private var phasePill: some View {
        switch model.bracket.phase {
        case .live:
            HStack(spacing: 5) {
                Circle().fill(.white).frame(width: 6, height: 6)
                Text("LIVE")
            }
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.red, in: Capsule())
        case .complete:
            pill("FINAL")
        case .projected:
            pill("PROJECTED")
        case .set, .tbd:
            EmptyView()
        }
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .heavy))
            .tracking(0.8)
            .foregroundStyle(ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.14), in: Capsule())
    }

    // MARK: Halves

    private func half(_ half: BracketShareCardModel.Half, showsHeaders: Bool) -> some View {
        let rounds = half.rounds
        let count = CGFloat(max(rounds.count, 1))
        let cardWidth = (contentWidth - connectorWidth * (count - 1)) / count
        let columns = rounds.map { BracketColumn(title: PlayoffBracketContent.shortName($0), count: $0.matchups.count) }
        // Each half about 200pt tall: a short CFP half spreads out rather than leaving
        // the card's middle empty.
        let tallest = CGFloat(max(columns.map(\.count).max() ?? 1, 1))
        let unitSlot = max(50, 200 / tallest)
        return VStack(alignment: .leading, spacing: 6) {
            if let title = half.title {
                Text(title)
                    .font(.system(size: 12, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(accent)
            }
            BracketTreeView(columns: columns, links: PlayoffBracketContent.links(rounds), cardWidth: cardWidth,
                            unitSlot: unitSlot, connectorWidth: connectorWidth, accent: accent,
                            showsHeaders: showsHeaders) { column, row in
                cell(rounds[column].matchups[row])
            }
        }
    }

    private func cell(_ matchup: PlayoffBracket.Matchup) -> some View {
        VStack(spacing: 3) {
            row(matchup.top, in: matchup, compact: true)
            if matchup.isBye {
                Text("BYE")
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.8)
                    .foregroundStyle(inkFaint)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                    .padding(.leading, 4)
            } else {
                row(matchup.bottom, in: matchup, compact: true)
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if matchup.state == .live {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.9), lineWidth: 1.5)
            }
        }
    }

    // MARK: Final

    private func finalCard(_ matchup: PlayoffBracket.Matchup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "trophy.fill").font(.system(size: 11, weight: .bold))
                Text((matchup.title ?? model.finalRoundName ?? String(localized: "Final")).uppercased())
                    .font(.system(size: 12, weight: .heavy))
                    .tracking(1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 6)
                Text(finalStatus(matchup))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(matchup.state == .live ? Color.red : inkSoft)
                    .lineLimit(1)
            }
            .foregroundStyle(accent)
            row(matchup.top, in: matchup, compact: false)
            row(matchup.bottom, in: matchup, compact: false)
        }
        .padding(10)
        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(0.45), lineWidth: 1))
    }

    private func finalStatus(_ matchup: PlayoffBracket.Matchup) -> String {
        switch matchup.state {
        case .live: return matchup.statusDetail ?? "Live"
        case .final: return "Final"
        case .scheduled:
            guard let kickoff = matchup.kickoff else { return "" }
            return kickoff.formatted(BracketMatchCell.dayOnly)
        }
    }

    // MARK: Team line

    private func row(_ slot: PlayoffBracket.Slot, in matchup: PlayoffBracket.Matchup, compact: Bool) -> some View {
        let team = slot.team
        let isFavorite = team.map { model.favoriteIDs.contains($0.id) && !slot.isProjected } ?? false
        let decided = matchup.state == .final && !matchup.isBye
        let lost = decided && !slot.isWinner
        let score = matchup.state == .scheduled ? nil : slot.score
        let name: String = {
            guard let team else { return compact ? "TBD" : (slot.placeholder ?? "TBD") }
            return compact ? (team.abbreviation ?? team.shortName) : team.displayName
        }()
        let logoSize: CGFloat = compact ? 14 : 22
        let fontSize: CGFloat = compact ? 12 : 16

        return HStack(spacing: compact ? 3 : 7) {
            if let seed = slot.seed {
                Text("\(seed)")
                    .font(.system(size: compact ? 9 : 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(inkFaint)
                    .frame(minWidth: compact ? 9 : 14, alignment: .trailing)
            }
            teamLogo(team, size: logoSize)
            Text(name)
                .font(.system(size: fontSize, weight: slot.isWinner || isFavorite ? .heavy : .semibold))
                .italic(slot.isProjected)
                .foregroundStyle(team == nil ? inkFaint : (lost ? inkFaint : ink))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .layoutPriority(1)
            if isFavorite, !compact {
                Image(systemName: "star.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(favorite)
            }
            Spacer(minLength: 2)
            if let score, !score.isEmpty {
                Text(score)
                    .font(.system(size: fontSize, weight: slot.isWinner ? .heavy : .medium).monospacedDigit())
                    .foregroundStyle(lost ? inkFaint : ink)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, compact ? 3 : 6)
        .frame(height: compact ? 18 : 28)
        .background {
            if isFavorite {
                RoundedRectangle(cornerRadius: compact ? 5 : 7).fill(favorite.opacity(0.22))
                RoundedRectangle(cornerRadius: compact ? 5 : 7).strokeBorder(favorite.opacity(0.85), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func teamLogo(_ team: PlayoffBracket.Team?, size: CGFloat) -> some View {
        if let url = team?.logo.flatMap(URL.init(string:)), let image = logos[url] {
            image.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Circle()
                .fill(Color.white.opacity(team == nil ? 0.08 : 0.18))
                .frame(width: size * 0.8, height: size * 0.8)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Share button

/// The bracket header's share button: the rendered bracket plus a one-line summary
/// and a link back, or just the link while the card renders.
struct BracketShareButton: View {
    let bracket: PlayoffBracket
    let league: Leagues

    @Environment(Favorites.self) private var favorites
    @State private var card: ShareCardImage?
    @State private var preview: Image?
    @State private var logos: [URL: Image] = [:]

    private var model: BracketShareCardModel {
        BracketShareCardModel(bracket: bracket, league: league,
                              favoriteIDs: BracketShareCardModel.favoriteIDs(in: bracket, league: league, favorites: favorites))
    }

    var body: some View {
        let model = model
        Group {
            if let card, let preview {
                ShareLink(item: card, subject: Text(model.summary), message: Text(model.message),
                          preview: SharePreview(model.summary, image: preview)) {
                    label
                }
            } else if let link = BracketShareCardModel.link {
                ShareLink(item: link, subject: Text(model.summary), message: Text(model.summary)) {
                    label
                }
            }
        }
        .accessibilityLabel("Share Bracket")
        .task(id: renderKey(model)) {
            let missing = model.logoURLs.filter { logos[$0] == nil }
            if !missing.isEmpty {
                logos.merge(await ShareCardRenderer.loadLogos(for: missing)) { $1 }
            }
            guard !Task.isCancelled,
                  let rendered = ShareCardRenderer.render(BracketShareCardView(model: model, logos: logos)) else { return }
            card = ShareCardImage(png: rendered.png,
                                  fileName: "Scoreline-\(league == .ncaaf ? "CFP" : league == .ncaaMBBTournament ? "Tournament" : "NFL")-Bracket.png",
                                  sport: model.sport.rawValue, phase: model.telemetryState, kind: "bracket")
            preview = rendered.preview
        }
    }

    private var label: some View {
        Image(systemName: "square.and.arrow.up")
            .font(.body.weight(.semibold))
    }

    /// Re-render when the bracket or the followed teams change.
    private func renderKey(_ model: BracketShareCardModel) -> Int {
        var hasher = Hasher()
        hasher.combine(bracket)
        hasher.combine(model.favoriteIDs)
        return hasher.finalize()
    }
}

// MARK: - Previews

#if DEBUG
private enum BracketShareCardPreviewData {
    static var nflLive: BracketShareCardModel {
        // Buffalo (ESPN 2) followed.
        BracketShareCardModel(bracket: PlayoffBracketMock.nflLive, league: .nfl, favoriteIDs: ["2"])
    }

    static var cfpSet: BracketShareCardModel {
        // Notre Dame (ESPN 87) followed.
        BracketShareCardModel(bracket: PlayoffBracketMock.cfpSet, league: .ncaaf, favoriteIDs: ["87"])
    }

    /// The NFL bracket played out: the Seahawks beat the Bills in the final.
    static var nflComplete: BracketShareCardModel {
        var bracket = PlayoffBracketMock.nflLive
        bracket.phase = .complete
        func finish(_ matchup: inout PlayoffBracket.Matchup, top: String, bottom: String) {
            matchup.top.score = top
            matchup.bottom.score = bottom
            matchup.top.isWinner = Int(top)! > Int(bottom)!
            matchup.bottom.isWinner = !matchup.top.isWinner
            matchup.state = .final
            matchup.statusDetail = "Final"
        }
        let teams = Dictionary(bracket.rounds.flatMap(\.matchups).flatMap { [$0.top.team, $0.bottom.team] }
            .compactMap { $0 }.map { ($0.abbreviation ?? "", $0) }, uniquingKeysWith: { a, _ in a })
        // Divisional.
        finish(&bracket.rounds[1].matchups[0], top: "20", bottom: "27")
        finish(&bracket.rounds[1].matchups[1], top: "24", bottom: "17")
        finish(&bracket.rounds[1].matchups[3], top: "21", bottom: "28")
        // Conference.
        bracket.rounds[2].matchups[0].top = .init(team: teams["NE"], seed: 2)
        bracket.rounds[2].matchups[0].bottom = .init(team: teams["BUF"], seed: 6)
        finish(&bracket.rounds[2].matchups[0], top: "13", bottom: "23")
        bracket.rounds[2].matchups[1].bottom = .init(team: teams["LAR"], seed: 5)
        finish(&bracket.rounds[2].matchups[1], top: "31", bottom: "24")
        // Final.
        bracket.rounds[3].matchups[0].top = .init(team: teams["BUF"], seed: 6)
        bracket.rounds[3].matchups[0].bottom = .init(team: teams["SEA"], seed: 1)
        finish(&bracket.rounds[3].matchups[0], top: "23", bottom: "27")
        return BracketShareCardModel(bracket: bracket, league: .nfl, favoriteIDs: ["2"])
    }
}

#Preview("Bracket card · NFL live", traits: .sizeThatFitsLayout) {
    BracketShareCardView(model: BracketShareCardPreviewData.nflLive)
}

#Preview("Bracket card · NFL complete", traits: .sizeThatFitsLayout) {
    BracketShareCardView(model: BracketShareCardPreviewData.nflComplete)
}

#Preview("Bracket card · tournament region", traits: .sizeThatFitsLayout) {
    BracketShareCardView(model: BracketShareCardModel(bracket: TournamentBracketMock.secondRound,
                                                      league: .ncaaMBBTournament, favoriteIDs: ["West-11"]))
}

#Preview("Bracket card · tournament Sweet 16 on", traits: .sizeThatFitsLayout) {
    BracketShareCardView(model: BracketShareCardModel(bracket: TournamentBracketMock.secondRound.from(round: "sweet-16"),
                                                      league: .ncaaMBBTournament))
}

#Preview("Bracket card · CFP set", traits: .sizeThatFitsLayout) {
    BracketShareCardView(model: BracketShareCardPreviewData.cfpSet)
}
#endif
