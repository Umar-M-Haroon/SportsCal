//
//  PlayoffBracketView.swift
//  SportsCal
//
//  The NFL playoffs and the College Football Playoff as a bracket, in the League Hub's
//  Bracket tab. The server (`/bracket/:leagueID`) sends the whole bracket — seeds,
//  matchups in display order, feeders — so this only draws it, two ways:
//  - Bracket: the shared `BracketTreeView`, scrolled sideways (wide screens, Mac);
//  - Rounds: a round picker over full-width cards (the iPhone default).
//
//  Live scores come from the app's own live feed when the game is in it (fresher than
//  the bracket's minute-old copy); tapping a matchup opens that game.
//

import SwiftUI
import SportsCalModel

/// Loads and shows one league's bracket. Refreshes every minute while a game is live.
struct PlayoffBracketSection: View {
    let league: Leagues

    @State private var bracket: PlayoffBracket?
    @State private var didLoad = false

    var body: some View {
        Group {
            if let bracket, bracket.isRegional {
                TournamentBracketContent(bracket: bracket, league: league)
            } else if let bracket {
                PlayoffBracketContent(bracket: bracket, league: league)
            } else if !didLoad {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, .appSpace5)
            } else {
                ContentUnavailableView("No Bracket", systemImage: "trophy",
                                       description: Text("The \(league.leagueName) bracket isn't available right now."))
            }
        }
        .task(id: league) {
            while !Task.isCancelled {
                await load()
                let wait: Double = bracket?.phase == .live ? 60 : 600
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        .onAppear { MonetizationTelemetry.featureOpened(.playoffBracket) }
    }

    private func load() async {
        let loaded = try? await NetworkHandler.getPlayoffBracket(league: league)
        guard !Task.isCancelled else { return }
        bracket = loaded ?? bracket
        didLoad = true
    }
}

struct PlayoffBracketContent: View {
    let bracket: PlayoffBracket
    let league: Leagues

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    private enum Mode: String, CaseIterable, Identifiable {
        case rounds = "Rounds"
        case bracket = "Bracket"
        var id: String { rawValue }
    }

    @State private var mode: Mode?
    @State private var roundIndex: Int?
    @State private var width: CGFloat = 0

    private var sport: SportType { SportType(league: league) }
    private var accent: Color { .app(sport) }

    /// Wide enough to see most of the tree without scrolling.
    private var prefersTree: Bool { width >= 700 }
    private var effectiveMode: Mode { mode ?? (prefersTree ? .bracket : .rounds) }

    var body: some View {
        let index = PlayoffGameIndex(viewModel: viewModel, league: league)
        VStack(alignment: .leading, spacing: .appSpace3) {
            header
            Picker("View", selection: Binding(get: { effectiveMode }, set: { mode = $0 })) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch effectiveMode {
            case .bracket:
                ScrollView(.horizontal) {
                    tree(index: index)
                        // Cards draw their padding outside the column width.
                        .padding(.horizontal, .appSpace3)
                        .padding(.vertical, .appSpace2)
                }
                .scrollIndicators(.visible)
            case .rounds:
                rounds(index: index)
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
                // The bracket as an image, with the followed team picked out.
                BracketShareButton(bracket: bracket, league: league)
                    .buttonStyle(.borderless)
                    .foregroundStyle(accent)
            }
            if let champion = bracket.champion {
                HStack(spacing: .appSpace2) {
                    Image(systemName: "trophy.fill").foregroundStyle(accent)
                    WCBadge(url: champion.logo, size: 22, fallbackSymbol: "football")
                    Text("Champions: \(champion.displayName)")
                        .font(.subheadline.weight(.semibold))
                }
            } else if let note {
                Text(note)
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
            LiveTag(period: bracket.liveMatchups.count == 1 ? "1 game" : "\(bracket.liveMatchups.count) games")
        case .projected:
            Text("PROJECTED").appEyebrow().foregroundStyle(Color.appInkFaint)
        case .complete:
            Text("FINAL").appEyebrow().foregroundStyle(Color.appInkFaint)
        case .set, .tbd:
            Text("\(String(bracket.season)) SEASON").appEyebrow().foregroundStyle(Color.appInkFaint)
        }
    }

    private var note: String? {
        switch bracket.phase {
        case .tbd:
            return String(localized: "The field isn't set yet. Teams fill in as they qualify.")
        case .projected:
            return league == .nfl
                ? String(localized: "Seeds if the season ended today. Projected teams are in italics.")
                : String(localized: "Projected from the latest CFP rankings. Projected teams are in italics.")
        case .set:
            return league == .ncaaf ? String(localized: "Seeded by the CFP selection committee.") : String(localized: "The field is set.")
        case .live, .complete:
            return nil
        }
    }

    // MARK: Tree

    private func tree(index: PlayoffGameIndex) -> some View {
        let rounds = bracket.rounds
        let columns = rounds.map { BracketColumn(title: $0.name, subtitle: Self.dateRange($0), count: $0.matchups.count) }
        return BracketTreeView(columns: columns, links: Self.links(rounds), cardWidth: 204,
                               unitSlot: 112, connectorWidth: 56, accent: accent) { column, row in
            let matchup = rounds[column].matchups[row]
            link(matchup, index: index, width: 204, compact: true)
        }
    }

    /// Connectors from each matchup's feeders in the round before.
    static func links(_ rounds: [PlayoffBracket.Round]) -> [[BracketLink]] {
        guard rounds.count > 1 else { return [] }
        var out: [[BracketLink]] = []
        for c in 0..<(rounds.count - 1) {
            var rowOf: [String: Int] = [:]
            for (row, matchup) in rounds[c].matchups.enumerated() { rowOf[matchup.id] = row }
            var links: [BracketLink] = []
            for (row, matchup) in rounds[c + 1].matchups.enumerated() {
                for feeder in [matchup.topFeeder, matchup.bottomFeeder] {
                    if let feeder, let from = rowOf[feeder] { links.append(BracketLink(from: from, to: row)) }
                }
            }
            out.append(links)
        }
        return out
    }

    /// "Jan 16–18", "Feb 14".
    static func dateRange(_ round: PlayoffBracket.Round) -> String? {
        guard let start = round.start else { return nil }
        // Eastern, like the placeholder kickoffs ("…T05:00Z" is midnight ET).
        var day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        day.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        var dayNumber = Date.FormatStyle.dateTime.day()
        dayNumber.timeZone = day.timeZone
        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = day.timeZone
        guard let end = round.end, !eastern.isDate(start, inSameDayAs: end) else {
            return start.formatted(day)
        }
        if eastern.isDate(start, equalTo: end, toGranularity: .month) {
            return "\(start.formatted(day))–\(end.formatted(dayNumber))"
        }
        return "\(start.formatted(day)) – \(end.formatted(day))"
    }

    // MARK: Rounds

    private func rounds(index: PlayoffGameIndex) -> some View {
        let selected = min(roundIndex ?? bracket.currentRoundIndex, max(bracket.rounds.count - 1, 0))
        let round = bracket.rounds.indices.contains(selected) ? bracket.rounds[selected] : nil
        return VStack(alignment: .leading, spacing: .appSpace3) {
            Picker("Round", selection: Binding(get: { selected }, set: { roundIndex = $0 })) {
                ForEach(Array(bracket.rounds.enumerated()), id: \.offset) { offset, round in
                    Text(Self.shortName(round)).tag(offset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let round {
                if let dates = Self.dateRange(round) {
                    Text("\(round.name) · \(dates)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(sections(round), id: \.title) { section in
                    VStack(alignment: .leading, spacing: .appSpace2) {
                        if let title = section.title {
                            Text(title).appEyebrow().foregroundStyle(accent)
                        }
                        ForEach(section.matchups) { matchup in
                            link(matchup, index: index, width: nil, compact: false)
                        }
                    }
                }
            }
        }
    }

    private struct Section {
        var title: String?
        var matchups: [PlayoffBracket.Matchup]
    }

    /// AFC then NFC; one untitled section where the round has no halves.
    private func sections(_ round: PlayoffBracket.Round) -> [Section] {
        var out: [Section] = []
        for matchup in round.matchups {
            if let last = out.indices.last, out[last].title == matchup.section {
                out[last].matchups.append(matchup)
            } else {
                out.append(Section(title: matchup.section, matchups: [matchup]))
            }
        }
        return out
    }

    static func shortName(_ round: PlayoffBracket.Round) -> String {
        switch round.id {
        case "conference": return String(localized: "Conf.", comment: "Bracket round tab: conference championship round")
        case "first-round": return String(localized: "1st Rd", comment: "Bracket round tab: first round")
        case "second-round": return String(localized: "2nd Rd", comment: "Bracket round tab: second round")
        case "first-four": return String(localized: "First 4", comment: "NCAA tournament round tab")
        case "elite-8": return String(localized: "Elite 8", comment: "NCAA tournament round tab")
        case "final-four": return String(localized: "Final 4", comment: "NCAA tournament round tab")
        case "quarterfinals": return String(localized: "QF", comment: "Bracket round tab: quarterfinals")
        case "semifinals": return String(localized: "Semis", comment: "Bracket round tab: semifinals")
        case "final": return String(localized: "bracket.round.final", defaultValue: "Final", comment: "Bracket round tab: the final (not the game status)")
        default: return round.name
        }
    }

    // MARK: Cells

    private func link(_ matchup: PlayoffBracket.Matchup, index: PlayoffGameIndex, width: CGFloat?, compact: Bool) -> some View {
        PlayoffMatchupLink(matchup: matchup, index: index, league: league, width: width, compact: compact)
    }
}

/// One bracket matchup as a card; opens the game when the app has it.
struct PlayoffMatchupLink: View {
    let matchup: PlayoffBracket.Matchup
    let index: PlayoffGameIndex
    let league: Leagues
    var width: CGFloat?
    var compact: Bool
    /// The tree's caption when the matchup has no title (the tournament hides regions
    /// already named above).
    var showsSection = true

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    private var sport: SportType { SportType(league: league) }

    var body: some View {
        let resolved = index.game(for: matchup)
        let cell = BracketMatchCell(model: cellModel(matchup, game: resolved?.game, compact: compact),
                                    width: width, accent: .app(sport), finalLabel: "FINAL",
                                    fallbackSymbol: sport == .basketball ? "basketball" : "football")
        if let resolved, let home = resolved.homeTeam, let away = resolved.awayTeam {
            NavigationLink {
                AdaptiveGameDetail(game: resolved.game, homeTeam: home, awayTeam: away)
                    .environment(viewModel)
                    .environment(favorites)
            } label: {
                cell
            }
            .buttonStyle(.plain)
        } else {
            cell
        }
    }

    private func cellModel(_ matchup: PlayoffBracket.Matchup, game: Game?, compact: Bool) -> BracketMatchCell.Model {
        let isLive = game?.strStatus == "in" || matchup.state == .live
        let isFinal = matchup.state == .final || (game.map(isGameCompleted) ?? false)

        func side(_ slot: PlayoffBracket.Slot) -> BracketMatchCell.Side {
            var score = slot.score
            // The live feed is fresher than the bracket.
            if let game, let team = slot.team, game.strStatus == "in" || isFinal && score == nil {
                score = PlayoffGameIndex.score(of: team, in: game) ?? score
            }
            let name = slot.team.map { compact ? $0.shortName : $0.displayName } ?? slot.placeholder ?? "TBD"
            return BracketMatchCell.Side(
                name: name,
                badge: slot.team?.logo,
                score: (isLive || isFinal) ? score : nil,
                isWinner: slot.isWinner,
                isResolved: slot.team != nil,
                isProjected: slot.isProjected,
                seed: slot.seed,
                detail: (isLive || isFinal) ? nil : slot.team?.record
            )
        }

        let status: BracketMatchCell.Status
        if matchup.isBye {
            status = .bye
        } else if isLive {
            status = .live(game?.strProgress ?? matchup.statusDetail ?? "Live")
        } else if isFinal {
            let detail = matchup.statusDetail
            status = .final(detail != nil && detail != "Final" ? detail?.replacingOccurrences(of: "Final/", with: "") : nil)
        } else if let kickoff = matchup.kickoff {
            status = matchup.isTimeSet ? .upcoming(kickoff) : .upcomingDay(kickoff)
        } else {
            status = .tbd
        }

        return BracketMatchCell.Model(
            home: side(matchup.top),
            away: side(matchup.bottom),
            status: status,
            venue: compact ? nil : matchup.venue,
            number: nil,
            // The rounds list already heads each half; the tree needs the label.
            caption: matchup.title ?? (compact && showsSection ? matchup.section : nil)
        )
    }
}

extension Leagues {
    /// The playoffs are close or on, so hubs open on the bracket and Browse links it:
    /// December–January for the CFP, January to mid-February for the NFL, mid-March to
    /// early April for the basketball tournament.
    func isPlayoffSeason(now: Date = Date()) -> Bool {
        guard hasPlayoffBracket else { return false }
        let parts = Calendar.current.dateComponents([.month, .day], from: now)
        guard let month = parts.month, let day = parts.day else { return false }
        switch self {
        case .ncaaf: return month == 12 || month == 1
        case .nfl: return month == 1 || (month == 2 && day <= 15)
        // Selection Sunday (mid-March) through the title game (early April).
        case .ncaaMBBTournament: return (month == 3 && day >= 10) || (month == 4 && day <= 10)
        default: return false
        }
    }
}

extension Leagues {
    /// The bracket screen's title.
    var playoffBracketTitle: String {
        switch self {
        case .ncaaf: return String(localized: "College Football Playoff")
        case .ncaaMBBTournament: return String(localized: "Tournament Bracket")
        default: return String(localized: "NFL Playoffs")
        }
    }

    var playoffBracketSubtitle: String {
        switch self {
        case .ncaaf: return String(localized: "College Football Playoff bracket")
        case .ncaaMBBTournament: return String(localized: "College basketball tournament bracket")
        default: return String(localized: "NFL playoff bracket")
        }
    }
}

/// Browse's "Playoff Picture" row during the postseason.
struct PlayoffPictureLink: View {
    let league: Leagues
    let sport: SportType

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    var body: some View {
        NavigationLink {
            PlayoffBracketScreen(league: league)
                .environment(viewModel)
                .environment(favorites)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "trophy")
                    .foregroundStyle(Color.app(sport))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Playoff Picture").font(.headline)
                    Text(league.playoffBracketSubtitle)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The bracket on its own screen.
struct PlayoffBracketScreen: View {
    let league: Leagues

    var body: some View {
        ScrollView {
            PlayoffBracketSection(league: league)
                .padding(.horizontal, .appSpace4)
                .padding(.vertical, .appSpace3)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle(league.playoffBracketTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// The app's copies of the league's games, to open a matchup and overlay live scores.
/// Live games carry ESPN ids, schedule rows TheSportsDB ones, so a matchup is found by
/// ESPN id first, then by its two teams and kickoff.
struct PlayoffGameIndex {
    private var byID: [String: Game] = [:]
    private var byTeams: [String: [Game]] = [:]
    private let resolve: (Game) -> GameWithTeams?

    @MainActor
    init(viewModel: GameViewModel, league: Leagues) {
        let leagueID = String(league.rawValue)
        // Live copies first so they win over the schedule rows.
        let live = viewModel.liveEventsForSport(SportType(league: league))
        let schedule = viewModel.totalGames ?? []
        for game in live + schedule where game.idLeague == leagueID {
            if let id = game.idEvent, byID[id] == nil { byID[id] = game }
            byTeams[Self.key(game.strHomeTeam, game.strAwayTeam), default: []].append(game)
        }
        resolve = { viewModel.resolveGameWithTeams($0) }
    }

    func game(for matchup: PlayoffBracket.Matchup) -> GameWithTeams? {
        guard !matchup.isBye, let top = matchup.top.team, let bottom = matchup.bottom.team,
              !matchup.top.isProjected, !matchup.bottom.isProjected else { return nil }
        if let id = matchup.eventID, let game = byID[id] { return resolve(game) }
        let candidates = byTeams[Self.key(top.displayName, bottom.displayName)] ?? []
        let kickoff = matchup.kickoff
        let match = candidates.first { game in
            guard let kickoff, let date = game.standardDate else { return true }
            return abs(date.timeIntervalSince(kickoff)) < 36 * 3600
        }
        return match.flatMap(resolve)
    }

    /// Order-independent: the bracket lists the better seed first, not the home team.
    private static func key(_ a: String, _ b: String) -> String {
        [a.lowercased(), b.lowercased()].sorted().joined(separator: "|")
    }

    static func score(of team: PlayoffBracket.Team, in game: Game) -> String? {
        let name = team.displayName.lowercased()
        if game.strHomeTeam.lowercased() == name { return game.intHomeScore }
        if game.strAwayTeam.lowercased() == name { return game.intAwayScore }
        return nil
    }
}

#if DEBUG
enum PlayoffBracketMock {
    private static func team(_ id: String, _ name: String, _ short: String, _ abbr: String, _ record: String) -> PlayoffBracket.Team {
        .init(id: id, displayName: name, shortName: short, abbreviation: abbr, color: nil,
              logo: "https://a.espncdn.com/i/teamlogos/nfl/500/\(abbr.lowercased()).png", record: record)
    }

    private static func slot(_ team: PlayoffBracket.Team?, _ seed: Int?, _ score: String? = nil,
                             won: Bool = false, projected: Bool = false, placeholder: String? = nil) -> PlayoffBracket.Slot {
        .init(team: team, seed: seed, score: score, isWinner: won, isProjected: projected, placeholder: placeholder)
    }

    /// The 2025 NFL playoffs in the middle of the Divisional round.
    static var nflLive: PlayoffBracket {
        let den = team("7", "Denver Broncos", "Broncos", "DEN", "14-3")
        let ne = team("17", "New England Patriots", "Patriots", "NE", "14-3")
        let jax = team("30", "Jacksonville Jaguars", "Jaguars", "JAX", "13-4")
        let pit = team("23", "Pittsburgh Steelers", "Steelers", "PIT", "10-7")
        let hou = team("34", "Houston Texans", "Texans", "HOU", "12-5")
        let buf = team("2", "Buffalo Bills", "Bills", "BUF", "12-5")
        let lac = team("24", "Los Angeles Chargers", "Chargers", "LAC", "11-6")
        let sea = team("26", "Seattle Seahawks", "Seahawks", "SEA", "14-3")
        let chi = team("3", "Chicago Bears", "Bears", "CHI", "11-6")
        let phi = team("21", "Philadelphia Eagles", "Eagles", "PHI", "11-6")
        let car = team("29", "Carolina Panthers", "Panthers", "CAR", "8-9")
        let lar = team("14", "Los Angeles Rams", "Rams", "LAR", "12-5")
        let sf = team("25", "San Francisco 49ers", "49ers", "SF", "12-5")
        let gb = team("9", "Green Bay Packers", "Packers", "GB", "9-7-1")

        func done(_ id: String, _ section: String, _ a: PlayoffBracket.Slot, _ b: PlayoffBracket.Slot) -> PlayoffBracket.Matchup {
            .init(id: id, section: section, date: "2026-01-11T18:00Z", isTimeSet: true, top: a, bottom: b,
                  state: .final, statusDetail: "Final")
        }
        func bye(_ id: String, _ section: String, _ team: PlayoffBracket.Team) -> PlayoffBracket.Matchup {
            .init(id: id, section: section, top: slot(team, 1), bottom: .empty, state: .final, isBye: true)
        }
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
            .init(id: "afc-div-1", section: "AFC", date: "2026-01-17T21:30Z", isTimeSet: true, venue: "Empower Field at Mile High",
                  top: slot(den, 1, "17"), bottom: slot(buf, 6, "20"), state: .live, statusDetail: "3rd 4:21",
                  topFeeder: "afc-wc-bye", bottomFeeder: "afc-wc-3v6"),
            .init(id: "afc-div-2", section: "AFC", date: "2026-01-18T20:00Z", isTimeSet: true,
                  top: slot(ne, 2), bottom: slot(hou, 5), topFeeder: "afc-wc-2v7", bottomFeeder: "afc-wc-4v5"),
            .init(id: "nfc-div-1", section: "NFC", date: "2026-01-18T01:00Z", isTimeSet: true,
                  top: slot(sea, 1, "41", won: true), bottom: slot(sf, 6, "6"), state: .final, statusDetail: "Final",
                  topFeeder: "nfc-wc-bye", bottomFeeder: "nfc-wc-3v6"),
            .init(id: "nfc-div-2", section: "NFC", date: "2026-01-18T23:30Z", isTimeSet: true,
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

    /// The 2026 CFP with the field set: first round to come, hosts waiting.
    static var cfpSet: PlayoffBracket {
        func t(_ id: String, _ name: String, _ short: String, _ abbr: String, _ record: String) -> PlayoffBracket.Team {
            .init(id: id, displayName: name, shortName: short, abbreviation: abbr, color: nil,
                  logo: "https://a.espncdn.com/i/teamlogos/ncaa/500/\(id).png", record: record)
        }
        let seeds: [Int: PlayoffBracket.Team] = [
            1: t("61", "Georgia Bulldogs", "Georgia", "UGA", "12-1"),
            2: t("254", "Utah Utes", "Utah", "UTAH", "13-0"),
            3: t("87", "Notre Dame Fighting Irish", "Notre Dame", "ND", "11-1"),
            4: t("154", "Wake Forest Demon Deacons", "Wake Forest", "WAKE", "12-1"),
            5: t("251", "Texas Longhorns", "Texas", "TEX", "10-3"),
            6: t("2633", "Tennessee Volunteers", "Tennessee", "TENN", "10-2"),
            7: t("2390", "Miami Hurricanes", "Miami", "MIA", "11-2"),
            8: t("252", "BYU Cougars", "BYU", "BYU", "10-2"),
            9: t("84", "Indiana Hoosiers", "Indiana", "IU", "11-2"),
            10: t("2641", "Texas Tech Red Raiders", "Texas Tech", "TTU", "11-2"),
            11: t("2294", "Iowa Hawkeyes", "Iowa", "IOWA", "10-2"),
            12: t("68", "Boise State Broncos", "Boise State", "BOIS", "11-2"),
        ]
        let bowls: [Int: (String, String)] = [1: ("Peach Bowl", "2027-01-01T21:00Z"), 4: ("Rose Bowl", "2027-01-02T01:00Z"),
                                              2: ("Fiesta Bowl", "2026-12-31T00:30Z"), 3: ("Cotton Bowl", "2027-01-01T17:00Z")]
        var firstRound: [PlayoffBracket.Matchup] = []
        var quarterfinals: [PlayoffBracket.Matchup] = []
        for host in [1, 4, 2, 3] {
            let high = 9 - host, low = 8 + host
            firstRound.append(.init(id: "cfp-r1-\(high)v\(low)", date: "2026-12-19T17:00Z", isTimeSet: true,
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
            .init(id: "first-round", name: "First Round", startDate: "2026-12-19T01:00Z", endDate: "2026-12-20T00:30Z", matchups: firstRound),
            .init(id: "quarterfinals", name: "Quarterfinals", startDate: "2026-12-31T00:30Z", endDate: "2027-01-02T01:00Z", matchups: quarterfinals),
            .init(id: "semifinals", name: "Semifinals", startDate: "2027-01-15T00:30Z", endDate: "2027-01-16T00:30Z", matchups: semis),
            .init(id: "final", name: "Championship", startDate: "2027-01-26T00:30Z", endDate: "2027-01-26T00:30Z", matchups: [championship]),
        ])
    }

    @MainActor
    static func harness(_ bracket: PlayoffBracket, league: Leagues, width: CGFloat? = nil) -> some View {
        GameViewModel.isSnapshotTesting = true
        let storage = UserDefaultStorage()
        let favorites = Favorites()
        let viewModel = GameViewModel(appStorage: storage, favorites: favorites, totalGames: [])
        return NavigationStack {
            ScrollView {
                PlayoffBracketContent(bracket: bracket, league: league)
                    .padding(.horizontal, .appSpace4)
                    .padding(.vertical, .appSpace3)
            }
            .frame(width: width)
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle(league.leagueName)
        }
        .environment(viewModel)
        .environment(storage)
        .environment(favorites)
        .preferredColorScheme(.dark)
    }
}

#Preview("NFL · rounds (live)") {
    PlayoffBracketMock.harness(PlayoffBracketMock.nflLive, league: .nfl)
}

#Preview("NFL · bracket (live)", traits: .fixedLayout(width: 1100, height: 1300)) {
    PlayoffBracketMock.harness(PlayoffBracketMock.nflLive, league: .nfl, width: 1100)
}

#Preview("CFP · bracket (set)", traits: .fixedLayout(width: 1000, height: 900)) {
    PlayoffBracketMock.harness(PlayoffBracketMock.cfpSet, league: .ncaaf, width: 1000)
}

#Preview("CFP · rounds (set)") {
    PlayoffBracketMock.harness(PlayoffBracketMock.cfpSet, league: .ncaaf)
}
#endif
