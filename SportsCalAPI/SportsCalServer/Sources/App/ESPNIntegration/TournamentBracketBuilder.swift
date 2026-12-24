//
//  TournamentBracketBuilder.swift
//
//  The men's college basketball tournament (`basketball/mens-college-basketball`) as a
//  `PlayoffBracket` with regions.
//
//  - Games: `scoreboard?dates={season}&seasontype=3&groups=100&limit=300` lists every
//    tournament game (a `dates=` range 400s). 2026: 67 games (4 First Four + 63). The
//    2027 placeholders are 75 games: 12 "Opening Round" games, a 76-team field — so the
//    play-in count is read from the data, never assumed.
//  - Each note reads "NCAA Men's Basketball Championship - East Region - 1st Round";
//    the Final Four and title game have no region. Before Selection Sunday every game
//    is "TBD vs TBD" (ids -1/-2) and the regional headlines drop the region.
//  - Seeds: the competitors' `curatedRank` *is* the seed on tournament games.
//  - Inside a region the bracket is fixed by seed (1v16, 8v9, 5v12, 4v13, 6v11, 3v14,
//    7v10, 2v15, no reseeding), so every slot is derived from seeds. A play-in game's
//    two teams share a seed line in one region; its winner takes that line's spot.
//  - Which regions meet in the Final Four isn't in the scoreboard: ESPN's core API
//    `tournamentMatchup.bracketLocation` on a first-round game says (1–8 is the first
//    region, 9–16 the second… the first two regions meet in one semifinal). The
//    service fetches that once per season and passes the order in.
//

import Foundation
import SportsCalModel

enum TournamentBracketBuilder {
    typealias IDs = PlayoffBracket.TournamentRoundID

    /// First-round pairings by seed, in bracket order top to bottom.
    static let firstRoundPairs: [(Int, Int)] = [(1, 16), (8, 9), (5, 12), (4, 13), (6, 11), (3, 14), (7, 10), (2, 15)]
    /// Used only when neither ESPN's bracket locations nor the Final Four say.
    static let fallbackRegionOrder = ["East", "South", "West", "Midwest"]

    enum RoundKind: Int, CaseIterable {
        case opening, firstRound, secondRound, sweet16, elite8, finalFour, final
    }

    struct Note {
        var region: String?
        var kind: RoundKind
    }

    /// "NCAA Men's Basketball Championship - West Region - Sweet 16" → (West, sweet 16).
    static func parse(_ headline: String) -> Note? {
        let parts = headline.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, parts[0].lowercased().contains("basketball championship"),
              let last = parts.last?.lowercased() else { return nil }
        var region: String?
        for part in parts.dropFirst() where part.hasSuffix(" Region") {
            region = String(part.dropLast(" Region".count))
        }
        let kind: RoundKind
        switch last {
        case "first four", "opening round", "play-in", "first four round": kind = .opening
        case "1st round", "first round": kind = .firstRound
        case "2nd round", "second round": kind = .secondRound
        case "sweet 16", "sweet sixteen", "regional semifinal", "regional semifinals": kind = .sweet16
        case "elite 8", "elite eight", "regional final", "regional finals": kind = .elite8
        case "final four", "national semifinal", "national semifinals": kind = .finalFour
        case "national championship", "championship", "final": kind = .final
        default: return nil
        }
        return Note(region: region, kind: kind)
    }

    static func slug(_ region: String) -> String {
        region.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    struct Classified {
        var game: BracketGame
        var note: Note
    }

    /// Round names. A field with more than four play-in games calls them the opening round.
    static func name(_ kind: RoundKind, openingCount: Int) -> String {
        switch kind {
        case .opening: return openingCount > 4 ? "Opening Round" : "First Four"
        case .firstRound: return "First Round"
        case .secondRound: return "Second Round"
        case .sweet16: return "Sweet 16"
        case .elite8: return "Elite Eight"
        case .finalFour: return "Final Four"
        case .final: return "Championship"
        }
    }

    static func id(_ kind: RoundKind) -> String {
        switch kind {
        case .opening: return IDs.opening
        case .firstRound: return IDs.firstRound
        case .secondRound: return IDs.secondRound
        case .sweet16: return IDs.sweet16
        case .elite8: return IDs.elite8
        case .finalFour: return IDs.finalFour
        case .final: return IDs.final
        }
    }

    /// - Parameter regionOrder: bracket order from ESPN's bracket locations, when known.
    static func build(season: Int, events: [ESPNPostseasonScoreboard.Event], regionOrder: [String]?) -> PlayoffBracket {
        var classified: [Classified] = []
        for game in PlayoffBracketParsing.games(events) {
            guard let note = parse(game.headline) else { continue }
            classified.append(Classified(game: game, note: note))
        }
        var byKind: [RoundKind: [Classified]] = [:]
        for entry in classified { byKind[entry.note.kind, default: []].append(entry) }

        // Seeds and regions of every team ESPN has placed.
        var seedOf: [String: Int] = [:]
        var regionOf: [String: String] = [:]
        var found: [String] = []
        for entry in classified {
            if let region = entry.note.region, !found.contains(region) { found.append(region) }
            for side in entry.game.sides {
                guard let team = side.team else { continue }
                if let rank = side.rank, (1...16).contains(rank) { seedOf[team.id] = rank }
                if let region = entry.note.region { regionOf[team.id] = region }
            }
        }
        let regions = orderRegions(found: found, given: regionOrder, finalFour: byKind[.finalFour] ?? [], regionOf: regionOf)

        var used = Set<String>()
        let openingCount = (byKind[.opening] ?? []).count
        var opening: [PlayoffBracket.Matchup] = []
        var regional: [RoundKind: [PlayoffBracket.Matchup]] = [:]
        // Teams that can reach each matchup, for matching ESPN's games to slots.
        var pool: [String: Set<String>] = [:]

        func slot(_ side: BracketGame.Side?, game: BracketGame?, placeholder: String?) -> PlayoffBracket.Slot {
            let team = side?.team
            return PlayoffBracketParsing.slot(team: team, seed: team.flatMap { seedOf[$0.id] } ?? side?.rank,
                                              game: game, projected: false, placeholder: placeholder)
        }

        for region in regions {
            let prefix = slug(region)
            // Play-in games: keyed by the seed line they fill.
            var openingBySeed: [Int: PlayoffBracket.Matchup] = [:]
            let regionOpening = (byKind[.opening] ?? []).filter { $0.note.region == region && !$0.game.isPlaceholder }
            for entry in regionOpening {
                let game = entry.game
                let seeds = game.sides.compactMap(\.rank)
                guard let seed = seeds.max() else { continue }
                var matchup = PlayoffBracket.Matchup(id: "\(prefix)-ff-\(seed)", section: region,
                                                     top: slot(game.home, game: game, placeholder: "#\(seed) seed"),
                                                     bottom: slot(game.away, game: game, placeholder: "#\(seed) seed"))
                PlayoffBracketParsing.apply(game, to: &matchup)
                used.insert(game.eventID)
                pool[matchup.id] = Set(game.teamIDs)
                openingBySeed[seed] = matchup
            }
            opening.append(contentsOf: openingBySeed.keys.sorted().compactMap { openingBySeed[$0] })

            // First round: by seed line.
            let firstGames = (byKind[.firstRound] ?? []).filter { $0.note.region == region && !$0.game.isPlaceholder }
            var firstRound: [PlayoffBracket.Matchup] = []
            for (high, low) in firstRoundPairs {
                var matchup = PlayoffBracket.Matchup(id: "\(prefix)-r64-\(high)v\(low)", section: region, top: .empty, bottom: .empty)
                let game = firstGames.first { entry in
                    !used.contains(entry.game.eventID) && entry.game.sides.contains { side in
                        side.team != nil && (side.rank == high || side.rank == low)
                    }
                }?.game
                func side(for seed: Int) -> PlayoffBracket.Slot {
                    let feeder = openingBySeed[seed]
                    if let game, let raw = game.sides.first(where: { $0.team != nil && $0.rank == seed }) {
                        return slot(raw, game: game, placeholder: nil)
                    }
                    if let feeder {
                        if feeder.state == .final, let winner = feeder.advancing {
                            return PlayoffBracketParsing.slot(team: winner, seed: seed, game: game, projected: false, placeholder: nil)
                        }
                        let names = [feeder.top.team, feeder.bottom.team].compactMap { $0?.abbreviation ?? $0?.shortName }
                        return PlayoffBracket.Slot(seed: seed, placeholder: names.count == 2 ? "\(names[0]) / \(names[1])" : "Play-in winner")
                    }
                    return PlayoffBracket.Slot(seed: seed, placeholder: "#\(seed) seed")
                }
                matchup.top = side(for: high)
                matchup.bottom = side(for: low)
                if openingBySeed[high] != nil { matchup.topFeeder = openingBySeed[high]?.id }
                if openingBySeed[low] != nil { matchup.bottomFeeder = openingBySeed[low]?.id }
                if let game {
                    used.insert(game.eventID)
                    PlayoffBracketParsing.apply(game, to: &matchup)
                }
                var teams = Set(game?.teamIDs ?? [])
                for feeder in [matchup.topFeeder, matchup.bottomFeeder].compactMap({ $0 }) { teams.formUnion(pool[feeder] ?? []) }
                pool[matchup.id] = teams
                firstRound.append(matchup)
            }
            fillDates(&firstRound, from: (byKind[.firstRound] ?? []).filter { $0.note.region == region }, used: &used)
            regional[.firstRound, default: []].append(contentsOf: firstRound)

            // Later rounds: each matchup's feeders are the pair beside it in the round before.
            var previous = firstRound
            for kind in [RoundKind.secondRound, .sweet16, .elite8] {
                let games = (byKind[kind] ?? []).filter { $0.note.region == region }
                var round: [PlayoffBracket.Matchup] = []
                for index in 0..<(previous.count / 2) {
                    let upper = previous[index * 2]
                    let lower = previous[index * 2 + 1]
                    let id = kind == .elite8 ? "\(prefix)-e8" : "\(prefix)-\(kind == .secondRound ? "r32" : "s16")-\(index + 1)"
                    var matchup = PlayoffBracket.Matchup(id: id, section: region, top: .empty, bottom: .empty,
                                                         topFeeder: upper.id, bottomFeeder: lower.id)
                    fill(&matchup, upper: upper, lower: lower, games: games, pool: pool, used: &used,
                         seedOf: seedOf, placeholders: placeholders(kind, upper: upper, lower: lower))
                    pool[id] = (pool[upper.id] ?? []).union(pool[lower.id] ?? [])
                    round.append(matchup)
                }
                fillDates(&round, from: games, used: &used)
                regional[kind, default: []].append(contentsOf: round)
                previous = round
            }
        }

        // Regional placeholders ESPN hasn't labelled with a region: dates only, in order.
        for kind in [RoundKind.firstRound, .secondRound, .sweet16, .elite8] where !regions.isEmpty {
            var matchups = regional[kind] ?? []
            fillDates(&matchups, from: (byKind[kind] ?? []).filter { $0.note.region == nil }, used: &used)
            regional[kind] = matchups
        }

        // Final Four: regions 1 and 2, then 3 and 4.
        let regionFinals = regional[.elite8] ?? []
        var finalFour: [PlayoffBracket.Matchup] = []
        for index in 0..<2 {
            let upper = regionFinals.indices.contains(index * 2) ? regionFinals[index * 2] : nil
            let lower = regionFinals.indices.contains(index * 2 + 1) ? regionFinals[index * 2 + 1] : nil
            var matchup = PlayoffBracket.Matchup(id: "final-four-\(index + 1)", top: .empty, bottom: .empty,
                                                 topFeeder: upper?.id, bottomFeeder: lower?.id)
            let upperName = upper?.section.map { "\($0) champion" } ?? "Regional champion"
            let lowerName = lower?.section.map { "\($0) champion" } ?? "Regional champion"
            if let upper, let lower {
                fill(&matchup, upper: upper, lower: lower, games: byKind[.finalFour] ?? [], pool: pool, used: &used,
                     seedOf: seedOf, placeholders: (upperName, lowerName))
                pool[matchup.id] = (pool[upper.id] ?? []).union(pool[lower.id] ?? [])
            } else {
                matchup.top = PlayoffBracket.Slot(placeholder: upperName)
                matchup.bottom = PlayoffBracket.Slot(placeholder: lowerName)
            }
            finalFour.append(matchup)
        }
        fillDates(&finalFour, from: byKind[.finalFour] ?? [], used: &used)

        var title = PlayoffBracket.Matchup(id: "championship", title: "National Championship", top: .empty, bottom: .empty,
                                           topFeeder: finalFour[0].id, bottomFeeder: finalFour[1].id)
        fill(&title, upper: finalFour[0], lower: finalFour[1], games: byKind[.final] ?? [], pool: pool, used: &used,
             seedOf: seedOf, placeholders: ("Semifinal winner", "Semifinal winner"))
        var titleRound = [title]
        fillDates(&titleRound, from: byKind[.final] ?? [], used: &used)

        func round(_ kind: RoundKind, _ matchups: [PlayoffBracket.Matchup]) -> PlayoffBracket.Round {
            let range = PlayoffBracketParsing.dateRange((byKind[kind] ?? []).map(\.game))
            return PlayoffBracket.Round(id: id(kind), name: name(kind, openingCount: openingCount),
                                        startDate: range.start, endDate: range.end, matchups: matchups)
        }
        var rounds: [PlayoffBracket.Round] = []
        if openingCount > 0 { rounds.append(round(.opening, opening)) }
        for kind in [RoundKind.firstRound, .secondRound, .sweet16, .elite8] {
            rounds.append(round(kind, regional[kind] ?? []))
        }
        rounds.append(round(.finalFour, finalFour))
        rounds.append(round(.final, titleRound))

        return PlayoffBracket(league: Leagues.ncaaMBBTournament.rawValue, season: season,
                              title: "College Basketball Tournament",
                              phase: phase(rounds, hasField: !regions.isEmpty), rounds: rounds, regions: regions)
    }

    private static func placeholders(_ kind: RoundKind, upper: PlayoffBracket.Matchup,
                                     lower: PlayoffBracket.Matchup) -> (String, String) {
        func label(_ matchup: PlayoffBracket.Matchup) -> String {
            if kind == .secondRound, let a = matchup.top.seed, let b = matchup.bottom.seed { return "\(a)/\(b) winner" }
            return "TBD"
        }
        return (label(upper), label(lower))
    }

    /// Fills `matchup` from ESPN's game for it (found by the teams that can reach it),
    /// else from its feeders' winners.
    private static func fill(_ matchup: inout PlayoffBracket.Matchup, upper: PlayoffBracket.Matchup,
                             lower: PlayoffBracket.Matchup, games: [Classified], pool: [String: Set<String>],
                             used: inout Set<String>, seedOf: [String: Int], placeholders: (String, String)) {
        let upperPool = pool[upper.id] ?? []
        let lowerPool = pool[lower.id] ?? []
        let game = games.first { entry in
            !used.contains(entry.game.eventID) && !entry.game.isPlaceholder
                && entry.game.teamIDs.contains { upperPool.contains($0) || lowerPool.contains($0) }
        }?.game
        func fromFeeder(_ feeder: PlayoffBracket.Matchup, placeholder: String) -> PlayoffBracket.Slot {
            guard feeder.state == .final, let winner = feeder.advancing else { return PlayoffBracket.Slot(placeholder: placeholder) }
            return PlayoffBracketParsing.slot(team: winner, seed: seedOf[winner.id], game: game, projected: false, placeholder: placeholder)
        }
        func side(_ teams: Set<String>, feeder: PlayoffBracket.Matchup, placeholder: String) -> PlayoffBracket.Slot {
            if let game, let raw = game.sides.first(where: { $0.team.map { teams.contains($0.id) } ?? false }) {
                return PlayoffBracketParsing.slot(team: raw.team, seed: raw.team.flatMap { seedOf[$0.id] } ?? raw.rank,
                                                  game: game, projected: false, placeholder: placeholder)
            }
            return fromFeeder(feeder, placeholder: placeholder)
        }
        matchup.top = side(upperPool, feeder: upper, placeholder: placeholders.0)
        matchup.bottom = side(lowerPool, feeder: lower, placeholder: placeholders.1)
        if let game {
            used.insert(game.eventID)
            PlayoffBracketParsing.apply(game, to: &matchup)
        }
    }

    /// Unclaimed games of the round, by date, onto matchups ESPN hasn't scheduled with
    /// teams yet — so a TBD slot still shows its day.
    private static func fillDates(_ matchups: inout [PlayoffBracket.Matchup], from games: [Classified], used: inout Set<String>) {
        var index = 0
        for entry in games where !used.contains(entry.game.eventID) && entry.game.isPlaceholder {
            while index < matchups.count && matchups[index].eventID != nil { index += 1 }
            guard index < matchups.count else { return }
            used.insert(entry.game.eventID)
            PlayoffBracketParsing.apply(entry.game, to: &matchups[index])
            index += 1
        }
    }

    /// The regions in bracket order: ESPN's bracket locations, else the Final Four's
    /// pairings, else a fixed order. Empty before the field is announced.
    static func orderRegions(found: [String], given: [String]?, finalFour: [Classified],
                             regionOf: [String: String]) -> [String] {
        guard !found.isEmpty else { return [] }
        if let given, Set(given) == Set(found) { return given }
        var order: [String] = []
        for entry in finalFour where !entry.game.isPlaceholder {
            let pair = entry.game.teamIDs.compactMap { regionOf[$0] }
            for region in pair where !order.contains(region) { order.append(region) }
        }
        if Set(order) == Set(found) { return order }
        var rest = found.filter { !order.contains($0) }
        rest.sort { a, b in
            let ia = fallbackRegionOrder.firstIndex(of: a) ?? Int.max
            let ib = fallbackRegionOrder.firstIndex(of: b) ?? Int.max
            return ia == ib ? a < b : ia < ib
        }
        return order + rest
    }

    /// The region of each first-round game's bracket location (1–8 the first region…).
    static func regionOrder(locations: [String: Int]) -> [String] {
        locations.sorted { $0.value < $1.value }.map(\.key)
    }

    private static func phase(_ rounds: [PlayoffBracket.Round], hasField: Bool) -> PlayoffBracket.Phase {
        guard hasField else { return .tbd }
        if let final = rounds.last?.matchups.first, final.state == .final, final.advancing != nil { return .complete }
        for round in rounds { for matchup in round.matchups where matchup.state == .live { return .live } }
        return .set
    }
}

/// ESPN core `…/events/{id}/competitions/{id}`: the bracket location of one game.
struct ESPNTournamentCompetition: Decodable {
    let tournamentMatchup: Matchup?

    struct Matchup: Decodable {
        let id: String?
        let roundNumber: Int?
        let bracketLocation: Int?
        let winnerAdvancesTo: String?
    }
}
