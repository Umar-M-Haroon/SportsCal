//
//  PlayoffBracketBuilder.swift
//
//  Assembles `PlayoffBracket` from ESPN's postseason scoreboard plus the seeds.
//
//  NFL (`football/nfl`)
//  - Games: `scoreboard?seasontype=3&dates={season}&week={1…5}`, one request per week
//    (a bare `dates={year}` answers by calendar year and mixes in the regular season;
//    a `dates=` range 400s with `seasontype`). Weeks are Wild Card, Divisional,
//    Conference, then Pro Bowl (skipped) and Super Bowl — though the 2026 calendar
//    puts the Super Bowl in week 4, so rounds are read from the note headline
//    ("AFC Wild Card Playoffs", "NFC Championship", "Super Bowl LXI"), never the week.
//  - Before the field is set ESPN already lists every game as "TBD at TBD" (team ids
//    -1/-2, kickoff 05:00Z, `timeValid` false). Their headlines drop the conference
//    ("Wild Card Playoffs") except for the conference championships.
//  - Seeds: standings `playoffSeed` (1–7 per conference). Mid-season that's "if the
//    season ended today"; the scoreboard's `curatedRank` is 99 for every NFL team.
//  - The NFL reseeds: the #1 seed plays the lowest seed left, so Divisional matchups
//    (and which Wild Card game feeds which) are only known once Wild Card is over.
//
//  College Football Playoff (`football/college-football`)
//  - Games: `scoreboard?seasontype=3&groups=80&dates={season}` lists every bowl;
//    CFP games are the ones whose note says "College Football Playoff …".
//  - Seeds: the competitors' `curatedRank` on CFP games *is* the seed (it stays the
//    same through every round). The rankings feed also carries a "College Football
//    Playoff Seedings" poll (type `tournament`) once the field is set, and the
//    committee's top 25 before that — used for a projection.
//  - The quarterfinal hosts (seeds 1–4) are filled in at selection; their opponents
//    stay TBD (-2) until the first round is played. Semifinal pairings are fixed by
//    seed (1/4 and 2/3 halves) but ESPN doesn't say which bowl hosts which until the
//    teams are in, so semifinals are matched by team, then by date.
//

import Foundation
import SportsCalModel

// MARK: - ESPN shapes

/// Decodes `T` or nothing, so one odd event doesn't sink the scoreboard.
struct LossyBox<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

/// `site.api.espn.com/apis/site/v2/sports/football/{league}/scoreboard`, the parts a
/// bracket needs.
struct ESPNPostseasonScoreboard: Decodable {
    let events: [LossyBox<Event>]?

    var allEvents: [Event] {
        var out: [Event] = []
        for box in events ?? [] {
            if let event = box.value { out.append(event) }
        }
        return out
    }

    struct Event: Decodable {
        let id: String?
        let date: String?
        let season: Season?
        let competitions: [Competition]?
    }

    struct Season: Decodable {
        let year: Int?
        let type: Int?
    }

    struct Competition: Decodable {
        let date: String?
        let timeValid: Bool?
        let venue: Venue?
        let notes: [Note]?
        let status: Status?
        let competitors: [Competitor]?
    }

    struct Venue: Decodable { let fullName: String? }
    struct Note: Decodable { let headline: String? }
    struct Status: Decodable { let type: StatusType? }

    struct StatusType: Decodable {
        let state: String?
        let completed: Bool?
        let shortDetail: String?
    }

    struct Competitor: Decodable {
        let homeAway: String?
        let score: String?
        let winner: Bool?
        let curatedRank: Rank?
        let records: [Record]?
        let team: Team?
    }

    struct Rank: Decodable { let current: Int? }

    struct Record: Decodable {
        let type: String?
        let summary: String?
    }

    struct Team: Decodable {
        let id: String?
        let location: String?
        let name: String?
        let abbreviation: String?
        let displayName: String?
        let shortDisplayName: String?
        let color: String?
        let logo: String?
    }
}

/// `site.api.espn.com/apis/v2/sports/football/nfl/standings`: conferences → entries
/// with a `playoffSeed` stat.
struct ESPNSeedStandings: Decodable {
    let season: Season?
    let children: [Child]?

    struct Season: Decodable { let year: Int? }

    struct Child: Decodable {
        let name: String?
        let abbreviation: String?
        let standings: Standings?
    }

    struct Standings: Decodable { let entries: [LossyBox<Entry>]? }

    struct Entry: Decodable {
        let team: Team?
        let stats: [Stat]?
    }

    struct Team: Decodable {
        let id: String?
        let location: String?
        let name: String?
        let abbreviation: String?
        let displayName: String?
        let shortDisplayName: String?
        let logos: [ESPNLogo]?
    }

    struct Stat: Decodable {
        let name: String?
        let value: Double?
        let displayValue: String?
    }
}

// MARK: - Parsed games

/// One postseason game, reduced to what the builders match on.
struct BracketGame {
    var eventID: String
    var headline: String
    var date: String?
    var isTimeSet: Bool
    var venue: String?
    var state: PlayoffBracket.State
    var detail: String?
    var home: Side
    var away: Side

    struct Side {
        var team: PlayoffBracket.Team?
        var score: String?
        var isWinner: Bool
        /// ESPN's `curatedRank` (the CFP seed on playoff games); nil for 99.
        var rank: Int?
    }

    var sides: [Side] { [home, away] }

    /// Neither team is known: ESPN's "TBD at TBD".
    var isPlaceholder: Bool { home.team == nil && away.team == nil }

    func involves(_ teamID: String?) -> Bool {
        guard let teamID else { return false }
        return home.team?.id == teamID || away.team?.id == teamID
    }

    func side(of teamID: String) -> Side? {
        if home.team?.id == teamID { return home }
        if away.team?.id == teamID { return away }
        return nil
    }

    var teamIDs: [String] {
        var out: [String] = []
        if let id = home.team?.id { out.append(id) }
        if let id = away.team?.id { out.append(id) }
        return out
    }
}

enum PlayoffBracketParsing {
    static func games(_ events: [ESPNPostseasonScoreboard.Event]) -> [BracketGame] {
        var out: [BracketGame] = []
        var seen = Set<String>()
        for event in events {
            guard let game = game(event), seen.insert(game.eventID).inserted else { continue }
            out.append(game)
        }
        out.sort { ($0.date ?? "") < ($1.date ?? "") }
        return out
    }

    static func game(_ event: ESPNPostseasonScoreboard.Event) -> BracketGame? {
        guard let id = event.id, let competition = event.competitions?.first else { return nil }
        var headline = ""
        for note in competition.notes ?? [] {
            if let text = note.headline, !text.isEmpty { headline = text; break }
        }
        let state: PlayoffBracket.State
        switch competition.status?.type?.state {
        case "in": state = .live
        case "post": state = .final
        default: state = .scheduled
        }
        var home = BracketGame.Side(team: nil, score: nil, isWinner: false, rank: nil)
        var away = home
        for competitor in competition.competitors ?? [] {
            var side = BracketGame.Side(
                team: team(competitor),
                score: state == .scheduled ? nil : competitor.score,
                isWinner: competitor.winner == true,
                rank: competitor.curatedRank?.current.flatMap { $0 > 0 && $0 < 99 ? $0 : nil }
            )
            if side.team == nil { side.score = nil }
            if competitor.homeAway == "away" { away = side } else { home = side }
        }
        // ESPN leaves `winner` off some finals; the score decides.
        if state == .final && !home.isWinner && !away.isWinner,
           let h = home.score.flatMap(Int.init), let a = away.score.flatMap(Int.init), h != a {
            home.isWinner = h > a
            away.isWinner = a > h
        }
        if state != .final {
            home.isWinner = false
            away.isWinner = false
        }
        return BracketGame(
            eventID: id,
            headline: headline,
            date: competition.date ?? event.date,
            isTimeSet: competition.timeValid ?? true,
            venue: competition.venue?.fullName,
            state: state,
            detail: competition.status?.type?.shortDetail,
            home: home,
            away: away
        )
    }

    /// Nil for ESPN's TBD stand-ins (ids -1/-2, name "TBD").
    static func team(_ competitor: ESPNPostseasonScoreboard.Competitor) -> PlayoffBracket.Team? {
        guard let raw = competitor.team, let id = raw.id, !id.hasPrefix("-"), id != "0" else { return nil }
        let display = raw.displayName ?? [raw.location, raw.name].compactMap { $0 }.joined(separator: " ")
        guard !display.isEmpty, display.uppercased() != "TBD" else { return nil }
        var record: String?
        for entry in competitor.records ?? [] where entry.type == "total" || record == nil {
            record = entry.summary
            if entry.type == "total" { break }
        }
        return PlayoffBracket.Team(
            id: id,
            displayName: display,
            shortName: raw.shortDisplayName ?? raw.name ?? display,
            abbreviation: raw.abbreviation,
            color: raw.color,
            logo: raw.logo,
            record: record
        )
    }

    /// Earliest and latest kickoff of `games`.
    static func dateRange(_ games: [BracketGame]) -> (start: String?, end: String?) {
        var dates: [String] = []
        for game in games { if let date = game.date { dates.append(date) } }
        dates.sort()
        return (dates.first, dates.last)
    }

    /// A slot for `team`, filled from `game` when the team plays in it.
    static func slot(team: PlayoffBracket.Team?, seed: Int?, game: BracketGame?, projected: Bool,
                     placeholder: String?) -> PlayoffBracket.Slot {
        guard let team else {
            return PlayoffBracket.Slot(placeholder: placeholder)
        }
        if let game, let side = game.side(of: team.id) {
            var merged = side.team ?? team
            if merged.record == nil { merged.record = team.record }
            if merged.logo == nil { merged.logo = team.logo }
            return PlayoffBracket.Slot(team: merged, seed: seed, score: side.score,
                                       isWinner: side.isWinner, isProjected: false)
        }
        return PlayoffBracket.Slot(team: team, seed: seed, isProjected: projected)
    }

    /// Kickoff, status and venue from `game` onto `matchup`.
    static func apply(_ game: BracketGame?, to matchup: inout PlayoffBracket.Matchup) {
        guard let game else { return }
        matchup.eventID = game.eventID
        matchup.date = game.date
        matchup.isTimeSet = game.isTimeSet
        matchup.venue = game.venue
        matchup.state = game.state
        matchup.statusDetail = game.state == .scheduled ? nil : game.detail
    }

    static func phase(_ rounds: [PlayoffBracket.Round]) -> PlayoffBracket.Phase {
        var all: [PlayoffBracket.Matchup] = []
        for round in rounds { all.append(contentsOf: round.matchups) }
        if let final = rounds.last?.matchups.first, final.state == .final, final.advancing != nil {
            return .complete
        }
        for matchup in all where matchup.state == .live { return .live }
        let firstRound = (rounds.first?.matchups ?? []).filter { !$0.isBye }
        if !firstRound.isEmpty && firstRound.allSatisfy({ $0.isSet }) { return .set }
        for matchup in all where matchup.top.isProjected || matchup.bottom.isProjected { return .projected }
        for matchup in all where matchup.top.team != nil || matchup.bottom.team != nil { return .set }
        return .tbd
    }

    /// Orders two slots better seed first (lower number); unknown seeds keep order.
    static func ordered(_ a: PlayoffBracket.Slot, _ b: PlayoffBracket.Slot) -> (PlayoffBracket.Slot, PlayoffBracket.Slot) {
        if a.team == nil && b.team != nil { return (b, a) }
        guard let sa = a.seed, let sb = b.seed else { return (a, b) }
        return sb < sa ? (b, a) : (a, b)
    }
}

// MARK: - NFL

enum NFLPlayoffBracketBuilder {
    static let conferences = ["AFC", "NFC"]
    /// Wild Card pairings by seed, top to bottom in the default layout.
    static let wildCardPairs: [(Int, Int)] = [(2, 7), (3, 6), (4, 5)]

    struct Seeds {
        /// Conference → seed → team.
        var byConference: [String: [Int: PlayoffBracket.Team]] = [:]
        var seedOf: [String: Int] = [:]
        var conferenceOf: [String: String] = [:]
        var season: Int?

        func team(_ conference: String, _ seed: Int) -> PlayoffBracket.Team? {
            byConference[conference]?[seed]
        }
    }

    static func seeds(_ standings: ESPNSeedStandings?) -> Seeds {
        var out = Seeds()
        out.season = standings?.season?.year
        for child in standings?.children ?? [] {
            let name = (child.abbreviation ?? child.name ?? "").uppercased()
            let conference: String
            if name.hasPrefix("AFC") || name.contains("AMERICAN") { conference = "AFC" }
            else if name.hasPrefix("NFC") || name.contains("NATIONAL") { conference = "NFC" }
            else { continue }
            var table: [Int: PlayoffBracket.Team] = [:]
            for box in child.standings?.entries ?? [] {
                guard let entry = box.value, let raw = entry.team, let id = raw.id else { continue }
                var seed: Int?
                var record: String?
                for stat in entry.stats ?? [] {
                    if stat.name == "playoffSeed", let value = stat.value { seed = Int(value) }
                    if stat.name == "overall" { record = stat.displayValue }
                }
                out.conferenceOf[id] = conference
                guard let seed, (1...7).contains(seed) else { continue }
                var logo: String?
                for candidate in raw.logos ?? [] where logo == nil { logo = candidate.href }
                let display = raw.displayName ?? [raw.location, raw.name].compactMap { $0 }.joined(separator: " ")
                table[seed] = PlayoffBracket.Team(
                    id: id, displayName: display, shortName: raw.shortDisplayName ?? raw.name ?? display,
                    abbreviation: raw.abbreviation, color: nil, logo: logo, record: record
                )
                out.seedOf[id] = seed
            }
            out.byConference[conference] = table
        }
        return out
    }

    enum RoundKind { case wildCard, divisional, conference, superBowl }

    static func roundKind(_ headline: String) -> RoundKind? {
        let lower = headline.lowercased()
        if lower.contains("pro bowl") { return nil }
        if lower.contains("super bowl") { return .superBowl }
        if lower.contains("wild card") || lower.contains("wild-card") { return .wildCard }
        if lower.contains("divisional") { return .divisional }
        if lower.contains("championship") { return .conference }
        return nil
    }

    /// "AFC" from the headline, else from either team's conference.
    static func section(of game: BracketGame, seeds: Seeds) -> String? {
        let upper = game.headline.uppercased()
        if upper.hasPrefix("AFC") { return "AFC" }
        if upper.hasPrefix("NFC") { return "NFC" }
        for id in game.teamIDs {
            if let conference = seeds.conferenceOf[id] { return conference }
        }
        return nil
    }

    static func build(season: Int, events: [ESPNPostseasonScoreboard.Event], standings: ESPNSeedStandings?) -> PlayoffBracket {
        var seeds = seeds(standings)
        var games: [RoundKind: [BracketGame]] = [.wildCard: [], .divisional: [], .conference: [], .superBowl: []]
        for game in PlayoffBracketParsing.games(events) {
            guard let kind = roundKind(game.headline) else { continue }
            games[kind, default: []].append(game)
        }
        // Teams in real games fill gaps the standings left (a season without them).
        for kind in [RoundKind.wildCard, .divisional, .conference] {
            for game in games[kind] ?? [] {
                guard let conference = section(of: game, seeds: seeds) else { continue }
                for id in game.teamIDs where seeds.conferenceOf[id] == nil {
                    seeds.conferenceOf[id] = conference
                }
            }
        }

        var wildCard: [PlayoffBracket.Matchup] = []
        var divisional: [PlayoffBracket.Matchup] = []
        var championships: [PlayoffBracket.Matchup] = []
        for conference in conferences {
            let half = conferenceHalf(conference, seeds: seeds, games: games)
            wildCard.append(contentsOf: half.wildCard)
            divisional.append(contentsOf: half.divisional)
            championships.append(half.championship)
        }
        let superBowl = superBowlMatchup(championships: championships, seeds: seeds, games: games[.superBowl] ?? [])

        func round(_ id: String, _ name: String, _ kind: RoundKind, _ matchups: [PlayoffBracket.Matchup]) -> PlayoffBracket.Round {
            let range = PlayoffBracketParsing.dateRange(games[kind] ?? [])
            return PlayoffBracket.Round(id: id, name: name, startDate: range.start, endDate: range.end, matchups: matchups)
        }
        let rounds = [
            round("wildcard", "Wild Card", .wildCard, wildCard),
            round("divisional", "Divisional", .divisional, divisional),
            round("conference", "Conference", .conference, championships),
            round("superbowl", "Super Bowl", .superBowl, [superBowl]),
        ]
        return PlayoffBracket(league: Leagues.nfl.rawValue, season: season, title: "NFL Playoffs",
                              phase: PlayoffBracketParsing.phase(rounds), rounds: rounds)
    }

    struct Half {
        var wildCard: [PlayoffBracket.Matchup]
        var divisional: [PlayoffBracket.Matchup]
        var championship: PlayoffBracket.Matchup
    }

    static func conferenceHalf(_ conference: String, seeds: Seeds, games: [RoundKind: [BracketGame]]) -> Half {
        let prefix = conference.lowercased()
        func inConference(_ kind: RoundKind) -> [BracketGame] {
            var out: [BracketGame] = []
            for game in games[kind] ?? [] where section(of: game, seeds: seeds) == conference { out.append(game) }
            return out
        }
        let wcGames = inConference(.wildCard)
        let divGames = inConference(.divisional)
        let confGames = inConference(.conference)
        // Once ESPN has any real Wild Card game here, the seeds are final.
        let isProjected = !wcGames.contains { !$0.isPlaceholder }
        func seedOf(_ id: String?) -> Int? { id.flatMap { seeds.seedOf[$0] } }

        // Wild Card: the #1 seed's bye, then 2v7, 3v6, 4v5.
        let topSeed = seeds.team(conference, 1)
        var bye = PlayoffBracket.Matchup(
            id: "\(prefix)-wc-bye",
            section: conference,
            top: PlayoffBracket.Slot(team: topSeed, seed: topSeed == nil ? nil : 1,
                                     isProjected: isProjected && topSeed != nil,
                                     placeholder: "#1 seed"),
            bottom: .empty,
            isBye: true
        )
        // A bye has nothing to play.
        bye.state = .final
        var used = Set<String>()
        var pairs: [PlayoffBracket.Matchup] = []
        for (high, low) in wildCardPairs {
            let highTeam = seeds.team(conference, high)
            let lowTeam = seeds.team(conference, low)
            var game: BracketGame?
            for candidate in wcGames where !candidate.isPlaceholder && !used.contains(candidate.eventID) {
                if candidate.involves(highTeam?.id) || candidate.involves(lowTeam?.id) { game = candidate; break }
            }
            var matchup = PlayoffBracket.Matchup(id: "\(prefix)-wc-\(high)v\(low)", section: conference,
                                                 top: .empty, bottom: .empty)
            if let game {
                used.insert(game.eventID)
                var a = PlayoffBracketParsing.slot(team: game.home.team, seed: seedOf(game.home.team?.id), game: game, projected: false, placeholder: nil)
                var b = PlayoffBracketParsing.slot(team: game.away.team, seed: seedOf(game.away.team?.id), game: game, projected: false, placeholder: nil)
                if a.team == nil { a.placeholder = "#\(high) seed" }
                if b.team == nil { b.placeholder = "#\(low) seed" }
                (matchup.top, matchup.bottom) = PlayoffBracketParsing.ordered(a, b)
                PlayoffBracketParsing.apply(game, to: &matchup)
            } else {
                matchup.top = PlayoffBracketParsing.slot(team: highTeam, seed: highTeam == nil ? nil : high, game: nil,
                                                         projected: isProjected, placeholder: "#\(high) seed")
                matchup.bottom = PlayoffBracketParsing.slot(team: lowTeam, seed: lowTeam == nil ? nil : low, game: nil,
                                                            projected: isProjected, placeholder: "#\(low) seed")
            }
            pairs.append(matchup)
        }
        // Real games the seeds didn't predict (stale standings) still get a slot.
        for game in wcGames where !game.isPlaceholder && !used.contains(game.eventID) {
            guard let index = pairs.firstIndex(where: { $0.eventID == nil && !$0.isSet }) else { break }
            used.insert(game.eventID)
            let a = PlayoffBracketParsing.slot(team: game.home.team, seed: seedOf(game.home.team?.id), game: game, projected: false, placeholder: nil)
            let b = PlayoffBracketParsing.slot(team: game.away.team, seed: seedOf(game.away.team?.id), game: game, projected: false, placeholder: nil)
            (pairs[index].top, pairs[index].bottom) = PlayoffBracketParsing.ordered(a, b)
            PlayoffBracketParsing.apply(game, to: &pairs[index])
        }

        // Divisional: #1 hosts the lowest seed left; the other two winners meet.
        var winners: [(team: PlayoffBracket.Team, seed: Int, from: String)] = []
        for pair in pairs {
            guard pair.state == .final, let team = pair.advancing else { continue }
            let seed = pair.top.team?.id == team.id ? pair.top.seed : pair.bottom.seed
            winners.append((team, seed ?? 99, pair.id))
        }
        winners.sort { $0.seed < $1.seed }
        let allWinnersIn = winners.count == pairs.count

        var d1 = PlayoffBracket.Matchup(id: "\(prefix)-div-1", section: conference, top: .empty, bottom: .empty, topFeeder: bye.id)
        var d2 = PlayoffBracket.Matchup(id: "\(prefix)-div-2", section: conference, top: .empty, bottom: .empty)
        let realDiv = divGames.filter { !$0.isPlaceholder }
        var d1Game: BracketGame?
        var d2Game: BracketGame?
        for game in realDiv {
            if let topID = topSeed?.id, game.involves(topID) { d1Game = game } else if d2Game == nil { d2Game = game }
        }
        if d1Game == nil, topSeed == nil, let first = realDiv.first, first.eventID != d2Game?.eventID {
            d1Game = first
        }

        func winnerSlot(_ entry: (team: PlayoffBracket.Team, seed: Int, from: String)?, game: BracketGame?, placeholder: String) -> PlayoffBracket.Slot {
            guard let entry else { return PlayoffBracket.Slot(placeholder: placeholder) }
            return PlayoffBracketParsing.slot(team: entry.team, seed: entry.seed == 99 ? nil : entry.seed,
                                              game: game, projected: false, placeholder: placeholder)
        }
        func feeder(for teamID: String?) -> String? {
            guard let teamID else { return nil }
            if bye.top.team?.id == teamID { return bye.id }
            for pair in pairs where pair.involves(teamID) { return pair.id }
            return nil
        }

        if let game = d1Game {
            let a = PlayoffBracketParsing.slot(team: game.home.team, seed: seedOf(game.home.team?.id), game: game, projected: false, placeholder: "Lowest seed left")
            let b = PlayoffBracketParsing.slot(team: game.away.team, seed: seedOf(game.away.team?.id), game: game, projected: false, placeholder: "Lowest seed left")
            (d1.top, d1.bottom) = PlayoffBracketParsing.ordered(a, b)
            PlayoffBracketParsing.apply(game, to: &d1)
        } else {
            d1.top = bye.top
            d1.top.isProjected = bye.top.isProjected
            d1.bottom = allWinnersIn ? winnerSlot(winners.last, game: nil, placeholder: "Lowest seed left")
                                     : PlayoffBracket.Slot(placeholder: "Lowest seed left")
        }
        if let game = d2Game {
            let a = PlayoffBracketParsing.slot(team: game.home.team, seed: seedOf(game.home.team?.id), game: game, projected: false, placeholder: "Wild Card winner")
            let b = PlayoffBracketParsing.slot(team: game.away.team, seed: seedOf(game.away.team?.id), game: game, projected: false, placeholder: "Wild Card winner")
            (d2.top, d2.bottom) = PlayoffBracketParsing.ordered(a, b)
            PlayoffBracketParsing.apply(game, to: &d2)
        } else if allWinnersIn && winners.count >= 3 {
            d2.top = winnerSlot(winners[0], game: nil, placeholder: "Wild Card winner")
            d2.bottom = winnerSlot(winners[1], game: nil, placeholder: "Wild Card winner")
        } else {
            d2.top = PlayoffBracket.Slot(placeholder: "Wild Card winner")
            d2.bottom = PlayoffBracket.Slot(placeholder: "Wild Card winner")
        }
        d1.topFeeder = feeder(for: d1.top.team?.id) ?? bye.id
        d1.bottomFeeder = feeder(for: d1.bottom.team?.id)
        d2.topFeeder = feeder(for: d2.top.team?.id)
        d2.bottomFeeder = feeder(for: d2.bottom.team?.id)

        // Lay Wild Card out beside the games it feeds: bye and #1's opponent's game
        // next to Divisional 1, the other two next to Divisional 2.
        var order: [String] = [bye.id]
        for id in [d1.bottomFeeder, d2.topFeeder, d2.bottomFeeder] {
            if let id, !order.contains(id) { order.append(id) }
        }
        for pair in pairs where !order.contains(pair.id) { order.append(pair.id) }
        var wildCard: [PlayoffBracket.Matchup] = []
        for id in order {
            if id == bye.id { wildCard.append(bye) }
            else if let pair = pairs.first(where: { $0.id == id }) { wildCard.append(pair) }
        }

        // Conference championship.
        var championship = PlayoffBracket.Matchup(id: "\(prefix)-conf", section: conference,
                                                  title: "\(conference) Championship",
                                                  top: .empty, bottom: .empty,
                                                  topFeeder: d1.id, bottomFeeder: d2.id)
        let confGame = confGames.first { !$0.isPlaceholder } ?? confGames.first
        let d1Winner = d1.state == .final ? d1.advancing : nil
        let d2Winner = d2.state == .final ? d2.advancing : nil
        if let game = confGame, !game.isPlaceholder {
            let a = PlayoffBracketParsing.slot(team: game.home.team, seed: seedOf(game.home.team?.id), game: game, projected: false, placeholder: "Divisional winner")
            let b = PlayoffBracketParsing.slot(team: game.away.team, seed: seedOf(game.away.team?.id), game: game, projected: false, placeholder: "Divisional winner")
            (championship.top, championship.bottom) = PlayoffBracketParsing.ordered(a, b)
            // Feeders follow the teams.
            if let top = championship.top.team?.id, d2.involves(top) {
                championship.topFeeder = d2.id
                championship.bottomFeeder = d1.id
            }
        } else {
            championship.top = PlayoffBracketParsing.slot(team: d1Winner, seed: d1Winner.flatMap { seedOf($0.id) },
                                                          game: nil, projected: false, placeholder: "Divisional winner")
            championship.bottom = PlayoffBracketParsing.slot(team: d2Winner, seed: d2Winner.flatMap { seedOf($0.id) },
                                                             game: nil, projected: false, placeholder: "Divisional winner")
        }
        PlayoffBracketParsing.apply(confGame, to: &championship)

        return Half(wildCard: wildCard, divisional: [d1, d2], championship: championship)
    }

    static func superBowlMatchup(championships: [PlayoffBracket.Matchup], seeds: Seeds, games: [BracketGame]) -> PlayoffBracket.Matchup {
        let afc = championships.first { $0.section == "AFC" }
        let nfc = championships.first { $0.section == "NFC" }
        let game = games.first { !$0.isPlaceholder } ?? games.first
        var matchup = PlayoffBracket.Matchup(id: "superbowl", title: game?.headline.isEmpty == false ? game?.headline : "Super Bowl",
                                             top: .empty, bottom: .empty, topFeeder: afc?.id, bottomFeeder: nfc?.id)
        func side(_ champ: PlayoffBracket.Matchup?, conference: String) -> PlayoffBracket.Slot {
            // The real game's side for this conference, else its champion, else TBD.
            if let game, !game.isPlaceholder {
                for raw in game.sides {
                    guard let team = raw.team, seeds.conferenceOf[team.id] == conference else { continue }
                    return PlayoffBracketParsing.slot(team: team, seed: seeds.seedOf[team.id], game: game, projected: false, placeholder: nil)
                }
            }
            let winner = champ?.state == .final ? champ?.advancing : nil
            return PlayoffBracketParsing.slot(team: winner, seed: winner.flatMap { seeds.seedOf[$0.id] }, game: nil,
                                              projected: false, placeholder: "\(conference) champion")
        }
        matchup.top = side(afc, conference: "AFC")
        matchup.bottom = side(nfc, conference: "NFC")
        PlayoffBracketParsing.apply(game, to: &matchup)
        return matchup
    }
}

// MARK: - College Football Playoff

enum CFPBracketBuilder {
    /// Quarterfinal hosts in display order: the 1/4 half, then the 2/3 half.
    static let quarterfinalOrder = [1, 4, 2, 3]

    enum RoundKind { case firstRound, quarterfinal, semifinal, final }

    static func roundKind(_ headline: String) -> RoundKind? {
        let lower = headline.lowercased()
        guard lower.contains("college football playoff") else { return nil }
        if lower.contains("first round") { return .firstRound }
        if lower.contains("quarterfinal") { return .quarterfinal }
        if lower.contains("semifinal") { return .semifinal }
        if lower.contains("championship") { return .final }
        return nil
    }

    /// "College Football Playoff Quarterfinal at the Rose Bowl Presented by Prudential"
    /// → "Rose Bowl"; "…at the Goodyear Cotton Bowl Classic" → "Cotton Bowl".
    static func bowlName(_ headline: String) -> String? {
        guard let range = headline.range(of: " at the ") else { return nil }
        let words = headline[range.upperBound...].split(separator: " ").map(String.init)
        guard let index = words.firstIndex(of: "Bowl") else { return words.isEmpty ? nil : words.joined(separator: " ") }
        return index > 0 ? "\(words[index - 1]) Bowl" : "Bowl"
    }

    struct Seeds {
        var team: [Int: PlayoffBracket.Team] = [:]
        var seedOf: [String: Int] = [:]
        var isProjected = false
    }

    /// Seeds from the games (`curatedRank`), then the seedings poll; with neither, the
    /// committee's top 12 as a projection.
    static func seeds(games: [BracketGame], seeding: PollRankings.Poll?, committee: PollRankings.Poll?) -> Seeds {
        var out = Seeds()
        for game in games {
            for side in game.sides {
                guard let team = side.team, let rank = side.rank, (1...12).contains(rank) else { continue }
                if out.team[rank] == nil { out.team[rank] = team }
                out.seedOf[team.id] = rank
            }
        }
        if let seeding {
            add(seeding, to: &out)
        }
        if out.team.isEmpty, let committee {
            add(committee, to: &out)
            out.isProjected = !out.team.isEmpty
        }
        return out
    }

    private static func add(_ poll: PollRankings.Poll, to seeds: inout Seeds) {
        for entry in poll.ranks {
            guard let rank = entry.rank, (1...12).contains(rank), seeds.team[rank] == nil else { continue }
            if seeds.seedOf[entry.team.id] != nil { continue }
            let team = PlayoffBracket.Team(
                id: entry.team.id, displayName: entry.team.displayName, shortName: entry.team.location,
                abbreviation: entry.team.abbreviation, color: entry.team.color, logo: entry.team.logo,
                record: entry.record
            )
            seeds.team[rank] = team
            seeds.seedOf[team.id] = rank
        }
    }

    /// The seeding poll (once the field is set) and the committee's rankings.
    static func polls(_ rankings: PollRankings?) -> (seeding: PollRankings.Poll?, committee: PollRankings.Poll?) {
        var seeding: PollRankings.Poll?
        var committee: PollRankings.Poll?
        for poll in rankings?.polls ?? [] {
            let name = poll.name.lowercased()
            if poll.id == "22" || name.contains("seeding") { seeding = poll }
            else if poll.id == "21" || name.contains("playoff committee") { committee = poll }
        }
        return (seeding, committee)
    }

    static func build(season: Int, events: [ESPNPostseasonScoreboard.Event], rankings: PollRankings?) -> PlayoffBracket {
        var byRound: [RoundKind: [BracketGame]] = [.firstRound: [], .quarterfinal: [], .semifinal: [], .final: []]
        var all: [BracketGame] = []
        for game in PlayoffBracketParsing.games(events) {
            guard let kind = roundKind(game.headline) else { continue }
            byRound[kind, default: []].append(game)
            all.append(game)
        }
        let usableRankings = rankings?.season == season ? rankings : nil
        let polls = polls(usableRankings)
        let seeds = seeds(games: all, seeding: polls.seeding, committee: polls.committee)
        func seedOf(_ id: String?) -> Int? { id.flatMap { seeds.seedOf[$0] } }
        func slot(_ team: PlayoffBracket.Team?, game: BracketGame?, placeholder: String) -> PlayoffBracket.Slot {
            PlayoffBracketParsing.slot(team: team, seed: seedOf(team?.id), game: game,
                                       projected: seeds.isProjected, placeholder: placeholder)
        }

        // First round: (9-s) hosts (8+s); quarterfinal: s hosts that winner.
        var usedEvents = Set<String>()
        var firstRound: [PlayoffBracket.Matchup] = []
        var quarterfinals: [PlayoffBracket.Matchup] = []
        for host in quarterfinalOrder {
            let high = 9 - host
            let low = 8 + host
            var fr = PlayoffBracket.Matchup(id: "cfp-r1-\(high)v\(low)", top: .empty, bottom: .empty)
            var frGame: BracketGame?
            for game in byRound[.firstRound] ?? [] where !usedEvents.contains(game.eventID) {
                if game.involves(seeds.team[high]?.id) || game.involves(seeds.team[low]?.id) { frGame = game; break }
            }
            if let frGame {
                usedEvents.insert(frGame.eventID)
                let a = slot(frGame.home.team, game: frGame, placeholder: "#\(high) seed")
                let b = slot(frGame.away.team, game: frGame, placeholder: "#\(low) seed")
                (fr.top, fr.bottom) = PlayoffBracketParsing.ordered(a, b)
                PlayoffBracketParsing.apply(frGame, to: &fr)
                fr.venue = frGame.venue
            } else {
                fr.top = slot(seeds.team[high], game: nil, placeholder: "#\(high) seed")
                fr.bottom = slot(seeds.team[low], game: nil, placeholder: "#\(low) seed")
            }
            firstRound.append(fr)

            var qf = PlayoffBracket.Matchup(id: "cfp-qf-\(host)", top: .empty, bottom: .empty, bottomFeeder: fr.id)
            var qfGame: BracketGame?
            for game in byRound[.quarterfinal] ?? [] where !usedEvents.contains(game.eventID) {
                if game.involves(seeds.team[host]?.id) || game.involves(fr.advancing?.id) { qfGame = game; break }
            }
            let frWinner = fr.state == .final ? fr.advancing : nil
            let opponentPlaceholder = "#\(high)/#\(low) winner"
            if let qfGame {
                usedEvents.insert(qfGame.eventID)
                let hostTeam = qfGame.home.team ?? seeds.team[host]
                let awayTeam = qfGame.away.team ?? frWinner
                let a = slot(hostTeam, game: qfGame, placeholder: "#\(host) seed")
                let b = slot(awayTeam, game: qfGame, placeholder: opponentPlaceholder)
                (qf.top, qf.bottom) = PlayoffBracketParsing.ordered(a, b)
                PlayoffBracketParsing.apply(qfGame, to: &qf)
                qf.title = bowlName(qfGame.headline)
            } else {
                qf.top = slot(seeds.team[host], game: nil, placeholder: "#\(host) seed")
                qf.bottom = slot(frWinner, game: nil, placeholder: opponentPlaceholder)
            }
            quarterfinals.append(qf)
        }
        // Before selection, quarterfinal bowls with no teams fill empty slots by date.
        fillPlaceholders(&quarterfinals, from: byRound[.quarterfinal] ?? [], used: &usedEvents)

        // Semifinals: the 1/4 half and the 2/3 half.
        var semifinals: [PlayoffBracket.Matchup] = []
        let halves: [(PlayoffBracket.Matchup, PlayoffBracket.Matchup)] = [
            (quarterfinals[0], quarterfinals[1]), (quarterfinals[2], quarterfinals[3]),
        ]
        for (index, half) in halves.enumerated() {
            let (upper, lower) = half
            var sf = PlayoffBracket.Matchup(id: "cfp-sf-\(index + 1)", top: .empty, bottom: .empty,
                                            topFeeder: upper.id, bottomFeeder: lower.id)
            var possible: [String] = []
            for qf in [upper, lower] {
                for id in [qf.top.team?.id, qf.bottom.team?.id] { if let id { possible.append(id) } }
            }
            for fr in firstRound where fr.id == upper.bottomFeeder || fr.id == lower.bottomFeeder {
                for id in [fr.top.team?.id, fr.bottom.team?.id] { if let id { possible.append(id) } }
            }
            var sfGame: BracketGame?
            for game in byRound[.semifinal] ?? [] where !usedEvents.contains(game.eventID) && !game.isPlaceholder {
                if game.teamIDs.contains(where: { possible.contains($0) }) { sfGame = game; break }
            }
            let upperWinner = upper.state == .final ? upper.advancing : nil
            let lowerWinner = lower.state == .final ? lower.advancing : nil
            let upperLabel = "\(upper.title ?? "QF") winner"
            let lowerLabel = "\(lower.title ?? "QF") winner"
            if let sfGame {
                usedEvents.insert(sfGame.eventID)
                var a = slot(sfGame.home.team, game: sfGame, placeholder: upperLabel)
                var b = slot(sfGame.away.team, game: sfGame, placeholder: lowerLabel)
                // A half-known semifinal: fill the other side from the quarterfinal.
                if a.team == nil, let fill = upperWinner ?? lowerWinner, !sfGame.involves(fill.id) {
                    a = slot(fill, game: nil, placeholder: upperLabel)
                }
                if b.team == nil, let fill = lowerWinner ?? upperWinner, !sfGame.involves(fill.id), fill.id != a.team?.id {
                    b = slot(fill, game: nil, placeholder: lowerLabel)
                }
                (sf.top, sf.bottom) = PlayoffBracketParsing.ordered(a, b)
                PlayoffBracketParsing.apply(sfGame, to: &sf)
                sf.title = bowlName(sfGame.headline)
                // Feeders follow the teams.
                if let top = sf.top.team?.id, lower.involves(top) || firstRoundFeeds(lower, team: top, firstRound) {
                    sf.topFeeder = lower.id
                    sf.bottomFeeder = upper.id
                }
            } else {
                sf.top = slot(upperWinner, game: nil, placeholder: upperLabel)
                sf.bottom = slot(lowerWinner, game: nil, placeholder: lowerLabel)
            }
            semifinals.append(sf)
        }
        fillPlaceholders(&semifinals, from: byRound[.semifinal] ?? [], used: &usedEvents)

        // National championship.
        var final = PlayoffBracket.Matchup(id: "cfp-final", title: "National Championship", top: .empty, bottom: .empty,
                                           topFeeder: semifinals[0].id, bottomFeeder: semifinals[1].id)
        let finalGame = (byRound[.final] ?? []).first { !$0.isPlaceholder } ?? byRound[.final]?.first
        let upperChamp = semifinals[0].state == .final ? semifinals[0].advancing : nil
        let lowerChamp = semifinals[1].state == .final ? semifinals[1].advancing : nil
        let upperLabel = "\(semifinals[0].title ?? "Semifinal") winner"
        let lowerLabel = "\(semifinals[1].title ?? "Semifinal") winner"
        if let finalGame, !finalGame.isPlaceholder {
            let a = slot(finalGame.home.team ?? upperChamp, game: finalGame, placeholder: upperLabel)
            let b = slot(finalGame.away.team ?? lowerChamp, game: finalGame, placeholder: lowerLabel)
            (final.top, final.bottom) = PlayoffBracketParsing.ordered(a, b)
            if let top = final.top.team?.id, semifinals[1].involves(top) {
                final.topFeeder = semifinals[1].id
                final.bottomFeeder = semifinals[0].id
            }
        } else {
            final.top = slot(upperChamp, game: nil, placeholder: upperLabel)
            final.bottom = slot(lowerChamp, game: nil, placeholder: lowerLabel)
        }
        PlayoffBracketParsing.apply(finalGame, to: &final)

        func round(_ id: String, _ name: String, _ kind: RoundKind, _ matchups: [PlayoffBracket.Matchup]) -> PlayoffBracket.Round {
            let range = PlayoffBracketParsing.dateRange(byRound[kind] ?? [])
            return PlayoffBracket.Round(id: id, name: name, startDate: range.start, endDate: range.end, matchups: matchups)
        }
        let rounds = [
            round("first-round", "First Round", .firstRound, firstRound),
            round("quarterfinals", "Quarterfinals", .quarterfinal, quarterfinals),
            round("semifinals", "Semifinals", .semifinal, semifinals),
            round("final", "Championship", .final, [final]),
        ]
        return PlayoffBracket(league: Leagues.ncaaf.rawValue, season: season, title: "College Football Playoff",
                              phase: PlayoffBracketParsing.phase(rounds), rounds: rounds)
    }

    private static func firstRoundFeeds(_ qf: PlayoffBracket.Matchup, team: String, _ firstRound: [PlayoffBracket.Matchup]) -> Bool {
        for fr in firstRound where fr.id == qf.bottomFeeder && fr.involves(team) { return true }
        return false
    }

    /// Unclaimed games, by date, onto slots with no team at all — so a TBD bracket still
    /// shows each game's date and bowl.
    private static func fillPlaceholders(_ matchups: inout [PlayoffBracket.Matchup], from games: [BracketGame], used: inout Set<String>) {
        var index = 0
        for game in games where !used.contains(game.eventID) {
            while index < matchups.count && (matchups[index].eventID != nil
                                              || matchups[index].top.team != nil
                                              || matchups[index].bottom.team != nil) {
                index += 1
            }
            guard index < matchups.count else { return }
            used.insert(game.eventID)
            PlayoffBracketParsing.apply(game, to: &matchups[index])
            matchups[index].title = bowlName(game.headline) ?? matchups[index].title
            index += 1
        }
    }
}
