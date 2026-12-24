//
//  TournamentBracketView.swift
//  SportsCal
//
//  The men's college basketball tournament bracket (`/bracket/100`): 63 games plus the
//  play-in games, in four regions. Too big for one phone screen, so:
//  - iPhone (and narrow windows): one region at a time — its play-in games, then its
//    64 → 1 tree, scrolled sideways to the round being played — or the Final Four
//    (the four regional finals → semifinals → title game);
//  - iPad, Mac, unfolded foldables: the whole bracket, the first two regions running
//    left to right, the other two right to left, the title game between them.
//  Before Selection Sunday there's no field: the screen says when it's announced and
//  lists the rounds' dates.
//

import SwiftUI
import SportsCalModel

struct TournamentBracketContent: View {
    let bracket: PlayoffBracket
    let league: Leagues

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    enum Pane: Hashable {
        case region(String)
        case finalFour
        case full
    }

    @State private var pane: Pane?
    @State private var width: CGFloat = 0

    private typealias IDs = PlayoffBracket.TournamentRoundID

    private var sport: SportType { SportType(league: league) }
    private var accent: Color { .app(sport) }
    private var regions: [String] { bracket.regions ?? [] }
    /// Room for the whole bracket without making it unreadable.
    private var isWide: Bool { width >= 900 }

    private var favoriteIDs: Set<String> {
        BracketShareCardModel.favoriteIDs(in: bracket, league: league, favorites: favorites)
    }

    private var panes: [Pane] {
        var out: [Pane] = isWide ? [.full] : []
        out += regions.map { Pane.region($0) }
        out.append(.finalFour)
        return out
    }

    /// Wide: the whole bracket. Otherwise the Final Four once it's reached, else the
    /// followed team's region, else the first.
    private var defaultPane: Pane {
        if isWide { return .full }
        let current = bracket.currentRoundIndex
        if bracket.rounds.indices.contains(current),
           [IDs.finalFour, IDs.final].contains(bracket.rounds[current].id) {
            return .finalFour
        }
        for id in favoriteIDs {
            if let region = bracket.region(of: id) { return .region(region) }
        }
        return regions.first.map { .region($0) } ?? .finalFour
    }

    private var effectivePane: Pane {
        guard let pane, panes.contains(pane) else { return defaultPane }
        return pane
    }

    var body: some View {
        let index = PlayoffGameIndex(viewModel: viewModel, league: league)
        VStack(alignment: .leading, spacing: .appSpace3) {
            header
            if !bracket.hasField {
                beforeSelection
            } else {
                paneChips
                switch effectivePane {
                case .region(let region):
                    regionView(region, index: index)
                case .finalFour:
                    finalFourView(index: index)
                case .full:
                    fullBracket(index: index)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: .appSpace1) {
            HStack(spacing: .appSpace2) {
                Text(bracket.title).font(.headline)
                Spacer(minLength: 0)
                phaseTag
                if bracket.hasField {
                    BracketShareButton(bracket: bracket, league: league)
                        .buttonStyle(.borderless)
                        .foregroundStyle(accent)
                }
            }
            if let champion = bracket.champion {
                HStack(spacing: .appSpace2) {
                    Image(systemName: "trophy.fill").foregroundStyle(accent)
                    WCBadge(url: champion.logo, size: 22, fallbackSymbol: "basketball")
                    Text("Champions: \(champion.displayName)")
                        .font(.subheadline.weight(.semibold))
                }
            } else if bracket.phase == .set {
                Text("The field is set. Pick a region to follow its road to the Final Four.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .appCard()
    }

    @ViewBuilder
    private var phaseTag: some View {
        switch bracket.phase {
        case .live:
            let count = bracket.liveMatchups.count
            LiveTag(period: count == 1 ? String(localized: "1 game") : String(localized: "\(count) games"))
        case .complete:
            Text("FINAL").appEyebrow().foregroundStyle(Color.appInkFaint)
        case .set, .tbd, .projected:
            Text(verbatim: "\(bracket.season)").appEyebrow().foregroundStyle(Color.appInkFaint)
        }
    }

    // MARK: Before Selection Sunday

    private var beforeSelection: some View {
        VStack(alignment: .leading, spacing: .appSpace3) {
            VStack(alignment: .leading, spacing: .appSpace2) {
                Image(systemName: "basketball.fill")
                    .font(.title)
                    .foregroundStyle(accent)
                Text("The bracket isn't out yet")
                    .font(.title3.weight(.bold))
                if let sunday = bracket.selectionSunday() {
                    Text("The field is announced on Selection Sunday, \(sunday.formatted(Self.longDay)). Every game fills in here as soon as it is.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("The field is announced on Selection Sunday in March. Every game fills in here as soon as it is.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCard()

            let dated = bracket.rounds.filter { $0.start != nil }
            if !dated.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Schedule").appEyebrow().foregroundStyle(accent)
                        .padding(.bottom, .appSpace2)
                    ForEach(dated) { round in
                        HStack {
                            Text(round.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(PlayoffBracketContent.dateRange(round) ?? "")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                        if round.id != dated.last?.id { Divider() }
                    }
                }
                .appCard()
            }
        }
    }

    /// "Sunday, March 14", read in Eastern time like ESPN's placeholder dates.
    static let longDay: Date.FormatStyle = {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return style
    }()

    // MARK: Pane picker

    private var paneChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: .appSpace2) {
                ForEach(panes, id: \.self) { item in
                    let selected = item == effectivePane
                    Button {
                        pane = item
                    } label: {
                        HStack(spacing: 4) {
                            if case .region(let region) = item, favoriteIDs.contains(where: { bracket.region(of: $0) == region }) {
                                Image(systemName: "star.fill").font(.caption2)
                            }
                            Text(title(of: item))
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.white : Color.appInk)
                        .background(selected ? accent : Color.appAlt, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func title(of pane: Pane) -> String {
        switch pane {
        case .region(let region): return region
        case .finalFour: return String(localized: "Final Four")
        case .full: return String(localized: "Full Bracket")
        }
    }

    // MARK: One region

    private static let regionCardWidth: CGFloat = 184
    private static let regionConnector: CGFloat = 36

    private func regionView(_ region: String, index: PlayoffGameIndex) -> some View {
        let opening = bracket.openingGames(in: region)
        let rounds = bracket.regionRounds(region)
        let columns = rounds.map { BracketColumn(title: $0.name, subtitle: PlayoffBracketContent.dateRange($0), count: $0.matchups.count) }
        let current = rounds.firstIndex { round in round.matchups.contains { $0.state != .final } } ?? max(rounds.count - 1, 0)
        return VStack(alignment: .leading, spacing: .appSpace3) {
            if !opening.isEmpty {
                VStack(alignment: .leading, spacing: .appSpace2) {
                    Text(bracket.openingRound?.name ?? String(localized: "First Four"))
                        .appEyebrow()
                        .foregroundStyle(accent)
                    ScrollView(.horizontal) {
                        HStack(spacing: .appSpace2) {
                            ForEach(opening) { matchup in
                                PlayoffMatchupLink(matchup: matchup, index: index, league: league,
                                                   width: 220, compact: false, showsSection: false)
                            }
                        }
                        .padding(.horizontal, .appSpace1)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    BracketTreeView(columns: columns, links: PlayoffBracketContent.links(rounds),
                                    cardWidth: Self.regionCardWidth, unitSlot: 112,
                                    connectorWidth: Self.regionConnector, accent: accent) { column, row in
                        PlayoffMatchupLink(matchup: rounds[column].matchups[row], index: index, league: league,
                                           width: Self.regionCardWidth, compact: true, showsSection: false)
                    }
                    .background(alignment: .topLeading) {
                        // Scroll targets, one per column.
                        HStack(spacing: 0) {
                            ForEach(columns.indices, id: \.self) { column in
                                Color.clear
                                    .frame(width: Self.regionCardWidth + Self.regionConnector, height: 1)
                                    .id("\(region)-col-\(column)")
                            }
                        }
                    }
                    .padding(.horizontal, .appSpace3)
                    .padding(.vertical, .appSpace2)
                }
                .scrollIndicators(.visible)
                .onAppear {
                    guard current > 0 else { return }
                    proxy.scrollTo("\(region)-col-\(current)", anchor: .leading)
                }
            }
        }
    }

    // MARK: Final Four

    private func finalFourView(index: PlayoffGameIndex) -> some View {
        let rounds = bracket.from(round: IDs.elite8).rounds
        let columns = rounds.map { BracketColumn(title: $0.name, subtitle: PlayoffBracketContent.dateRange($0), count: $0.matchups.count) }
        return ScrollView(.horizontal) {
            BracketTreeView(columns: columns, links: PlayoffBracketContent.links(rounds), cardWidth: 196,
                            unitSlot: 112, connectorWidth: 44, accent: accent) { column, row in
                PlayoffMatchupLink(matchup: rounds[column].matchups[row], index: index, league: league,
                                   width: 196, compact: true)
            }
            .padding(.horizontal, .appSpace3)
            .padding(.vertical, .appSpace2)
        }
        .scrollIndicators(.visible)
    }

    // MARK: Full bracket

    private static let miniWidth: CGFloat = 150
    private static let miniSlot: CGFloat = 70
    private static let miniConnector: CGFloat = 22

    /// The regional rounds for two regions, then their national semifinal.
    private func half(_ pair: [String], semifinal: Int) -> [PlayoffBracket.Round] {
        var out: [PlayoffBracket.Round] = []
        for round in bracket.rounds where IDs.regional.contains(round.id) {
            var copy = round
            copy.matchups = round.matchups.filter { $0.section.map(pair.contains) ?? false }
            out.append(copy)
        }
        if var semis = bracket.rounds.first(where: { $0.id == IDs.finalFour }), semis.matchups.indices.contains(semifinal) {
            semis.matchups = [semis.matchups[semifinal]]
            out.append(semis)
        }
        return out
    }

    private func fullBracket(index: PlayoffGameIndex) -> some View {
        let left = half(Array(regions.prefix(2)), semifinal: 0)
        let right = half(Array(regions.dropFirst(2).prefix(2)), semifinal: 1)
        let leftColumns = left.map { BracketColumn(title: PlayoffBracketContent.shortName($0), count: $0.matchups.count) }
        let rightColumns = right.map { BracketColumn(title: PlayoffBracketContent.shortName($0), count: $0.matchups.count) }
        let slotsTop = BracketTreeView<EmptyView>.slotsTop(columns: leftColumns)
        let height = CGFloat(max(leftColumns.map(\.count).max() ?? 1, 1)) * Self.miniSlot
        let favorites = favoriteIDs
        let final = bracket.rounds.last?.matchups.first
        let opening = bracket.openingRound?.matchups ?? []

        return VStack(alignment: .leading, spacing: .appSpace3) {
            if !opening.isEmpty {
                VStack(alignment: .leading, spacing: .appSpace2) {
                    Text(bracket.openingRound?.name ?? String(localized: "First Four"))
                        .appEyebrow()
                        .foregroundStyle(accent)
                    ScrollView(.horizontal) {
                        HStack(spacing: .appSpace2) {
                            ForEach(opening) { matchup in
                                PlayoffMatchupLink(matchup: matchup, index: index, league: league,
                                                   width: 210, compact: false)
                            }
                        }
                        .padding(.horizontal, .appSpace1)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    BracketTreeView(columns: leftColumns, links: PlayoffBracketContent.links(left),
                                    cardWidth: Self.miniWidth, unitSlot: Self.miniSlot,
                                    connectorWidth: Self.miniConnector, accent: accent) { column, row in
                        TournamentMiniCell(matchup: left[column].matchups[row], index: index, league: league,
                                           favoriteIDs: favorites)
                    }
                    championship(final, index: index)
                        .frame(height: height)
                        .padding(.top, slotsTop)
                    BracketTreeView(columns: rightColumns, links: PlayoffBracketContent.links(right),
                                    cardWidth: Self.miniWidth, unitSlot: Self.miniSlot,
                                    connectorWidth: Self.miniConnector, accent: accent, mirrored: true) { column, row in
                        TournamentMiniCell(matchup: right[column].matchups[row], index: index, league: league,
                                           favoriteIDs: favorites)
                    }
                }
                .padding(.horizontal, .appSpace3)
                .padding(.vertical, .appSpace2)
            }
            .scrollIndicators(.visible)
        }
    }

    private func championship(_ matchup: PlayoffBracket.Matchup?, index: PlayoffGameIndex) -> some View {
        HStack(spacing: 0) {
            Rectangle().fill(accent.opacity(0.4)).frame(width: Self.miniConnector, height: 1.5)
            VStack(spacing: .appSpace2) {
                Image(systemName: "trophy.fill")
                    .font(.title2)
                    .foregroundStyle(accent)
                Text("Championship").appEyebrow().foregroundStyle(accent)
                if let matchup {
                    PlayoffMatchupLink(matchup: matchup, index: index, league: league, width: 204, compact: false)
                }
                if let champion = bracket.champion {
                    Text(champion.displayName)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(width: 220)
            Rectangle().fill(accent.opacity(0.4)).frame(width: Self.miniConnector, height: 1.5)
        }
        .frame(maxHeight: .infinity)
    }
}

/// A dense bracket cell for the full tournament bracket: two team lines and a status
/// line, the followed team picked out. Opens the game when the app has it.
struct TournamentMiniCell: View {
    let matchup: PlayoffBracket.Matchup
    let index: PlayoffGameIndex
    let league: Leagues
    var favoriteIDs: Set<String> = []

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    private var accent: Color { .app(SportType(league: league)) }

    var body: some View {
        let resolved = index.game(for: matchup)
        if let resolved, let home = resolved.homeTeam, let away = resolved.awayTeam {
            NavigationLink {
                AdaptiveGameDetail(game: resolved.game, homeTeam: home, awayTeam: away)
                    .environment(viewModel)
                    .environment(favorites)
            } label: {
                card(game: resolved.game)
            }
            .buttonStyle(.plain)
        } else {
            card(game: nil)
        }
    }

    private var hasFavorite: Bool {
        [matchup.top.team, matchup.bottom.team].contains { $0.map { favoriteIDs.contains($0.id) } ?? false }
    }

    private func card(game: Game?) -> some View {
        let isLive = matchup.state == .live || game?.strStatus == "in"
        return VStack(alignment: .leading, spacing: 2) {
            status(isLive: isLive, game: game)
            line(matchup.top, game: game, isLive: isLive)
            line(matchup.bottom, game: game, isLive: isLive)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(width: 150, alignment: .leading)
        .background(Color.appAlt, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            let shape = RoundedRectangle(cornerRadius: 8)
            if hasFavorite {
                shape.strokeBorder(Color.yellow.opacity(0.85), lineWidth: 1.2)
            } else if isLive {
                shape.strokeBorder(Color.red.opacity(0.7), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func status(isLive: Bool, game: Game?) -> some View {
        HStack(spacing: 4) {
            // A regional final names its region: the full bracket has no other label.
            if matchup.id.hasSuffix("-e8"), let region = matchup.section {
                Text(region.uppercased()).foregroundStyle(accent)
            }
            statusText(isLive: isLive, game: game)
        }
        .font(.system(size: 9, weight: .semibold))
        .lineLimit(1)
    }

    @ViewBuilder
    private func statusText(isLive: Bool, game: Game?) -> some View {
        Group {
            if isLive {
                Text(game?.strProgress ?? matchup.statusDetail ?? String(localized: "Live"))
                    .foregroundStyle(.red)
            } else if matchup.state == .final {
                Text(matchup.statusDetail ?? String(localized: "Final"))
                    .foregroundStyle(Color.appInkFaint)
            } else if let kickoff = matchup.kickoff {
                Text(matchup.isTimeSet ? kickoff.formatted(.dateTime.month(.abbreviated).day().hour().minute())
                                       : kickoff.formatted(BracketMatchCell.dayOnly))
                    .foregroundStyle(Color.appInkFaint)
            } else {
                Text("TBD").foregroundStyle(Color.appInkFaint)
            }
        }
        .font(.system(size: 9, weight: .semibold))
        .lineLimit(1)
    }

    private func line(_ slot: PlayoffBracket.Slot, game: Game?, isLive: Bool) -> some View {
        let lost = matchup.state == .final && !slot.isWinner && slot.team != nil
        var score = slot.score
        if let game, let team = slot.team, isLive {
            score = PlayoffGameIndex.score(of: team, in: game) ?? score
        }
        let isFavorite = slot.team.map { favoriteIDs.contains($0.id) } ?? false
        return HStack(spacing: 4) {
            Text(slot.seed.map { "\($0)" } ?? "")
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.appInkFaint)
                .frame(width: 13, alignment: .trailing)
            WCBadge(url: slot.team?.logo, size: 14, fallbackSymbol: slot.team == nil ? "questionmark.circle" : "basketball")
            Text(slot.team.map { $0.shortName } ?? slot.placeholder ?? String(localized: "TBD"))
                .font(.system(size: 11, weight: slot.isWinner || isFavorite ? .bold : .medium))
                .foregroundStyle(slot.team == nil || lost ? Color.appInkFaint : Color.appInk)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 2)
            if matchup.state != .scheduled || isLive, let score {
                Text(score)
                    .font(.system(size: 11, weight: slot.isWinner ? .bold : .regular).monospacedDigit())
                    .foregroundStyle(slot.isWinner ? accent : (lost ? Color.appInkFaint : Color.appInk))
            }
        }
        .frame(height: 16)
    }
}

#if DEBUG
/// A 64-team tournament for previews, built from seeds: the first round done, the
/// second round under way.
enum TournamentBracketMock {
    private static let names: [String: [String]] = [
        "East": ["Duke", "UConn", "Michigan St", "Kansas", "St. John's", "Louisville", "UCLA", "Ohio State",
                 "TCU", "UCF", "South Florida", "N. Iowa", "Cal Baptist", "N. Dakota St", "Furman", "Siena"],
        "South": ["Florida", "Houston", "Illinois", "Nebraska", "Vanderbilt", "N. Carolina", "Saint Mary's", "Clemson",
                  "Iowa", "Texas A&M", "VCU", "McNeese", "Troy", "Penn", "Idaho", "Prairie View"],
        "West": ["Arizona", "Purdue", "Gonzaga", "Arkansas", "Wisconsin", "BYU", "Miami", "Villanova",
                 "Utah State", "Missouri", "Texas", "High Point", "Hawaii", "Kennesaw St", "Queens", "LIU"],
        "Midwest": ["Michigan", "Iowa State", "Virginia", "Alabama", "Texas Tech", "Tennessee", "Kentucky", "Georgia",
                    "Saint Louis", "Santa Clara", "Miami (OH)", "Akron", "Hofstra", "Wright State", "Tennessee St", "Howard"],
    ]
    static let regions = ["East", "South", "West", "Midwest"]

    private static func team(_ region: String, _ seed: Int) -> PlayoffBracket.Team {
        let name = names[region]?[seed - 1] ?? "Team \(seed)"
        return .init(id: "\(region)-\(seed)", displayName: name, shortName: name,
                     abbreviation: String(name.prefix(4)).uppercased(), color: nil, logo: nil, record: "25-8")
    }

    static var secondRound: PlayoffBracket {
        typealias IDs = PlayoffBracket.TournamentRoundID
        let pairs = [(1, 16), (8, 9), (5, 12), (4, 13), (6, 11), (3, 14), (7, 10), (2, 15)]
        var opening: [PlayoffBracket.Matchup] = []
        var r64: [PlayoffBracket.Matchup] = []
        var r32: [PlayoffBracket.Matchup] = []
        var s16: [PlayoffBracket.Matchup] = []
        var e8: [PlayoffBracket.Matchup] = []
        for (r, region) in regions.enumerated() {
            let slug = region.lowercased()
            if r < 2 {
                let seed = r == 0 ? 16 : 11
                opening.append(.init(id: "\(slug)-ff-\(seed)", section: region, date: "2026-03-17T23:40Z", isTimeSet: true,
                                     top: .init(team: team(region, seed), seed: seed, score: "71", isWinner: true),
                                     bottom: .init(team: .init(id: "\(region)-ff", displayName: "Play-in", shortName: "Play-in",
                                                               abbreviation: "PLAY", color: nil, logo: nil, record: nil),
                                                   seed: seed, score: "64"),
                                     state: .final, statusDetail: "Final"))
            }
            var winners: [(PlayoffBracket.Team, Int)] = []
            for (high, low) in pairs {
                let upset = high == 5 || high == 6
                winners.append(upset ? (team(region, low), low) : (team(region, high), high))
                r64.append(.init(id: "\(slug)-r64-\(high)v\(low)", section: region, date: "2026-03-19T16:15Z", isTimeSet: true,
                                 top: .init(team: team(region, high), seed: high, score: upset ? "66" : "82", isWinner: !upset),
                                 bottom: .init(team: team(region, low), seed: low, score: upset ? "70" : "61", isWinner: upset),
                                 state: .final, statusDetail: "Final"))
            }
            for i in 0..<4 {
                let (a, sa) = winners[i * 2], (b, sb) = winners[i * 2 + 1]
                let live = i == 0 && r == 0
                r32.append(.init(id: "\(slug)-r32-\(i + 1)", section: region, date: "2026-03-21T19:10Z", isTimeSet: true,
                                 top: .init(team: a, seed: sa, score: live ? "38" : nil),
                                 bottom: .init(team: b, seed: sb, score: live ? "33" : nil),
                                 state: live ? .live : .scheduled, statusDetail: live ? "2nd 14:22" : nil,
                                 topFeeder: "\(slug)-r64-\(pairs[i * 2].0)v\(pairs[i * 2].1)",
                                 bottomFeeder: "\(slug)-r64-\(pairs[i * 2 + 1].0)v\(pairs[i * 2 + 1].1)"))
            }
            for i in 0..<2 {
                s16.append(.init(id: "\(slug)-s16-\(i + 1)", section: region, date: "2026-03-26T05:00Z",
                                 top: .init(placeholder: "TBD"), bottom: .init(placeholder: "TBD"),
                                 topFeeder: "\(slug)-r32-\(i * 2 + 1)", bottomFeeder: "\(slug)-r32-\(i * 2 + 2)"))
            }
            e8.append(.init(id: "\(slug)-e8", section: region, date: "2026-03-28T05:00Z",
                            top: .init(placeholder: "TBD"), bottom: .init(placeholder: "TBD"),
                            topFeeder: "\(slug)-s16-1", bottomFeeder: "\(slug)-s16-2"))
        }
        let semis: [PlayoffBracket.Matchup] = [
            .init(id: "final-four-1", date: "2026-04-04T22:09Z", isTimeSet: true,
                  top: .init(placeholder: "East champion"), bottom: .init(placeholder: "South champion"),
                  topFeeder: "east-e8", bottomFeeder: "south-e8"),
            .init(id: "final-four-2", date: "2026-04-05T00:49Z", isTimeSet: true,
                  top: .init(placeholder: "West champion"), bottom: .init(placeholder: "Midwest champion"),
                  topFeeder: "west-e8", bottomFeeder: "midwest-e8"),
        ]
        let title = PlayoffBracket.Matchup(id: "championship", title: "National Championship", date: "2026-04-07T00:50Z", isTimeSet: true,
                                           top: .init(placeholder: "Semifinal winner"), bottom: .init(placeholder: "Semifinal winner"),
                                           topFeeder: "final-four-1", bottomFeeder: "final-four-2")
        return PlayoffBracket(league: Leagues.ncaaMBBTournament.rawValue, season: 2026, title: "College Basketball Tournament",
                              phase: .live, rounds: [
                                .init(id: IDs.opening, name: "First Four", startDate: "2026-03-17T23:40Z", endDate: "2026-03-19T01:10Z", matchups: opening),
                                .init(id: IDs.firstRound, name: "First Round", startDate: "2026-03-19T16:15Z", endDate: "2026-03-21T02:45Z", matchups: r64),
                                .init(id: IDs.secondRound, name: "Second Round", startDate: "2026-03-21T16:10Z", endDate: "2026-03-23T01:45Z", matchups: r32),
                                .init(id: IDs.sweet16, name: "Sweet 16", startDate: "2026-03-26T23:10Z", endDate: "2026-03-28T02:00Z", matchups: s16),
                                .init(id: IDs.elite8, name: "Elite Eight", startDate: "2026-03-28T22:00Z", endDate: "2026-03-29T23:00Z", matchups: e8),
                                .init(id: IDs.finalFour, name: "Final Four", startDate: "2026-04-04T22:09Z", endDate: "2026-04-05T00:49Z", matchups: semis),
                                .init(id: IDs.final, name: "Championship", startDate: "2026-04-07T00:50Z", endDate: "2026-04-07T00:50Z", matchups: [title]),
                              ], regions: regions)
    }

    /// December: ESPN's placeholders only.
    static var beforeSelection: PlayoffBracket {
        var bracket = secondRound
        bracket.season = 2027
        bracket.phase = .tbd
        bracket.regions = []
        bracket.rounds = [
            .init(id: "first-four", name: "Opening Round", startDate: "2027-03-16T04:00Z", endDate: "2027-03-17T04:00Z", matchups: []),
            .init(id: "first-round", name: "First Round", startDate: "2027-03-18T04:00Z", endDate: "2027-03-19T04:00Z", matchups: []),
            .init(id: "second-round", name: "Second Round", startDate: "2027-03-20T04:00Z", endDate: "2027-03-21T04:00Z", matchups: []),
            .init(id: "sweet-16", name: "Sweet 16", startDate: "2027-03-25T04:00Z", endDate: "2027-03-26T04:00Z", matchups: []),
            .init(id: "elite-8", name: "Elite Eight", startDate: "2027-03-27T04:00Z", endDate: "2027-03-28T04:00Z", matchups: []),
            .init(id: "final-four", name: "Final Four", startDate: "2027-04-03T04:00Z", endDate: "2027-04-03T04:00Z", matchups: []),
            .init(id: "final", name: "Championship", startDate: "2027-04-05T04:00Z", endDate: "2027-04-05T04:00Z", matchups: []),
        ]
        return bracket
    }

    @MainActor
    static func harness(_ bracket: PlayoffBracket, width: CGFloat? = nil) -> some View {
        GameViewModel.isSnapshotTesting = true
        let storage = UserDefaultStorage()
        let favorites = Favorites()
        let viewModel = GameViewModel(appStorage: storage, favorites: favorites, totalGames: [])
        return NavigationStack {
            ScrollView {
                TournamentBracketContent(bracket: bracket, league: .ncaaMBBTournament)
                    .padding(.horizontal, .appSpace4)
                    .padding(.vertical, .appSpace3)
            }
            .frame(width: width)
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("Tournament Bracket")
        }
        .environment(viewModel)
        .environment(storage)
        .environment(favorites)
        .preferredColorScheme(.dark)
    }
}

#Preview("Tournament · region (iPhone)") {
    TournamentBracketMock.harness(TournamentBracketMock.secondRound)
}

#Preview("Tournament · full bracket", traits: .fixedLayout(width: 1400, height: 1500)) {
    TournamentBracketMock.harness(TournamentBracketMock.secondRound, width: 1400)
}

#Preview("Tournament · before Selection Sunday") {
    TournamentBracketMock.harness(TournamentBracketMock.beforeSelection)
}
#endif
