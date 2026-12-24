//
//  PlayoffBracket.swift
//  SportsCalModel
//
//  A single-elimination playoff bracket — the NFL playoffs (Wild Card → Super Bowl),
//  the College Football Playoff (First Round → National Championship) and the men's
//  college basketball tournament (First Four → four regions → Final Four). Built by the
//  server (`/bracket/:leagueID`) from ESPN's postseason scoreboard plus the seeds (NFL
//  standings, CFP seedings poll), so the app only draws it.
//
//  Matchups inside each round are already in display order, top to bottom: a matchup's
//  feeders sit beside it in the round before, so connector lines never cross.
//

import Foundation

public struct PlayoffBracket: Codable, Equatable, Hashable, Sendable {
    /// `Leagues` raw value.
    public var league: Int
    /// ESPN's season year: 2026 for the playoffs played in January 2027.
    public var season: Int
    /// "NFL Playoffs", "College Football Playoff".
    public var title: String
    public var phase: Phase
    /// Rounds in the order they're played.
    public var rounds: [Round]
    /// The basketball tournament's regions in bracket order ("East", "South", "West",
    /// "Midwest"): the first two meet in one national semifinal, the last two in the
    /// other. Each regional matchup carries its region as `section`. Nil for brackets
    /// without regions; empty until the field is announced (Selection Sunday).
    public var regions: [String]?

    public init(league: Int, season: Int, title: String, phase: Phase, rounds: [Round], regions: [String]? = nil) {
        self.league = league
        self.season = season
        self.title = title
        self.phase = phase
        self.rounds = rounds
        self.regions = regions
    }

    public enum Phase: String, Codable, Equatable, Hashable, Sendable {
        /// Nothing known yet: an empty bracket with round dates.
        case tbd
        /// The field isn't set; teams come from the current seeds ("if the season
        /// ended today", or the CFP committee's latest top 12).
        case projected
        /// The field is set and nothing is being played right now.
        case set
        /// At least one game is in progress.
        case live
        /// The final has been played.
        case complete
    }

    public struct Round: Codable, Equatable, Hashable, Sendable, Identifiable {
        /// "wildcard", "divisional", "first-round"…
        public var id: String
        /// "Wild Card", "Quarterfinals".
        public var name: String
        /// First and last kickoff in the round, ISO 8601 ("2027-01-16T05:00Z"). ESPN's
        /// placeholder games carry the day before the times are set.
        public var startDate: String?
        public var endDate: String?
        public var matchups: [Matchup]

        public init(id: String, name: String, startDate: String?, endDate: String?, matchups: [Matchup]) {
            self.id = id
            self.name = name
            self.startDate = startDate
            self.endDate = endDate
            self.matchups = matchups
        }

        public var start: Date? { startDate.flatMap(DateParsers.parse) }
        public var end: Date? { endDate.flatMap(DateParsers.parse) }
    }

    public struct Matchup: Codable, Equatable, Hashable, Sendable, Identifiable {
        /// Stable slot ID ("afc-wc-2v7", "cfp-qf-1"), the same before and after ESPN
        /// schedules the game.
        public var id: String
        /// "AFC" / "NFC"; nil where the bracket has no halves (the CFP, the Super Bowl).
        public var section: String?
        /// "Rose Bowl", "Super Bowl LXI"; nil for ordinary games.
        public var title: String?
        /// ESPN event ID once ESPN has the game.
        public var eventID: String?
        /// Kickoff, ISO 8601.
        public var date: String?
        /// False while ESPN only has the day (its placeholders kick off at 05:00Z).
        public var isTimeSet: Bool
        public var venue: String?
        /// Upper line: the better seed.
        public var top: Slot
        /// Lower line. Empty on a bye.
        public var bottom: Slot
        public var state: State
        /// ESPN's short status: "Q3 4:21", "Final/OT", "Halftime".
        public var statusDetail: String?
        /// A first-round bye: `top` is the team that skips the round.
        public var isBye: Bool
        /// The matchups in the previous round whose winners play here, when known.
        public var topFeeder: String?
        public var bottomFeeder: String?

        public init(id: String, section: String? = nil, title: String? = nil, eventID: String? = nil,
                    date: String? = nil, isTimeSet: Bool = false, venue: String? = nil,
                    top: Slot, bottom: Slot, state: State = .scheduled, statusDetail: String? = nil,
                    isBye: Bool = false, topFeeder: String? = nil, bottomFeeder: String? = nil) {
            self.id = id
            self.section = section
            self.title = title
            self.eventID = eventID
            self.date = date
            self.isTimeSet = isTimeSet
            self.venue = venue
            self.top = top
            self.bottom = bottom
            self.state = state
            self.statusDetail = statusDetail
            self.isBye = isBye
            self.topFeeder = topFeeder
            self.bottomFeeder = bottomFeeder
        }

        public var kickoff: Date? { date.flatMap(DateParsers.parse) }

        /// The team that went through: the winner, or the team on a bye.
        public var advancing: Team? {
            if isBye { return top.team }
            if top.isWinner { return top.team }
            if bottom.isWinner { return bottom.team }
            return nil
        }

        /// Both teams are known and real (not projected).
        public var isSet: Bool {
            top.team != nil && bottom.team != nil && !top.isProjected && !bottom.isProjected
        }

        /// Whether `teamID` plays (or played) here.
        public func involves(_ teamID: String) -> Bool {
            top.team?.id == teamID || bottom.team?.id == teamID
        }
    }

    public enum State: String, Codable, Equatable, Hashable, Sendable {
        case scheduled
        case live
        case final
    }

    public struct Slot: Codable, Equatable, Hashable, Sendable {
        public var team: Team?
        public var seed: Int?
        public var score: String?
        public var isWinner: Bool
        /// The team is a projection (current seeds), not ESPN's fixture.
        public var isProjected: Bool
        /// What to show while the team is unknown: "Lowest remaining seed",
        /// "Winner of 8 vs 9".
        public var placeholder: String?

        public init(team: Team? = nil, seed: Int? = nil, score: String? = nil, isWinner: Bool = false,
                    isProjected: Bool = false, placeholder: String? = nil) {
            self.team = team
            self.seed = seed
            self.score = score
            self.isWinner = isWinner
            self.isProjected = isProjected
            self.placeholder = placeholder
        }

        public static let empty = Slot()
    }

    public struct Team: Codable, Equatable, Hashable, Sendable, Identifiable {
        /// ESPN team ID.
        public var id: String
        /// "Buffalo Bills", "Ohio State Buckeyes".
        public var displayName: String
        /// "Bills", "Ohio State".
        public var shortName: String
        public var abbreviation: String?
        /// Hex without "#".
        public var color: String?
        public var logo: String?
        /// "13-4".
        public var record: String?

        public init(id: String, displayName: String, shortName: String, abbreviation: String?,
                    color: String?, logo: String?, record: String?) {
            self.id = id
            self.displayName = displayName
            self.shortName = shortName
            self.abbreviation = abbreviation
            self.color = color
            self.logo = logo
            self.record = record
        }
    }
}

public extension PlayoffBracket {
    var allMatchups: [Matchup] { rounds.flatMap(\.matchups) }

    /// The last round's winner, once it's been played.
    var champion: Team? {
        guard let final = rounds.last?.matchups.first, final.state == .final else { return nil }
        return final.advancing
    }

    var liveMatchups: [Matchup] { allMatchups.filter { $0.state == .live } }

    func matchup(id: String) -> Matchup? { allMatchups.first { $0.id == id } }

    /// The round to open on: the one being played, else the next one with a game to
    /// come, else the last.
    var currentRoundIndex: Int {
        if let live = rounds.firstIndex(where: { $0.matchups.contains { $0.state == .live } }) { return live }
        if let next = rounds.firstIndex(where: { round in
            round.matchups.contains { !$0.isBye && $0.state != .final }
        }) { return next }
        return max(rounds.count - 1, 0)
    }
}

public extension Leagues {
    /// Leagues with a `/bracket` route.
    var hasPlayoffBracket: Bool { self == .nfl || self == .ncaaf || self == .ncaaMBBTournament }
}

// MARK: - Tournament (regions)

public extension PlayoffBracket {
    /// Round IDs of the basketball tournament.
    enum TournamentRoundID {
        public static let opening = "first-four"
        public static let firstRound = "first-round"
        public static let secondRound = "second-round"
        public static let sweet16 = "sweet-16"
        public static let elite8 = "elite-8"
        public static let finalFour = "final-four"
        public static let final = "final"
        /// The rounds played inside a region, in order.
        public static let regional = [firstRound, secondRound, sweet16, elite8]
    }

    /// A bracket in regions (the basketball tournament), announced or not.
    var isRegional: Bool { regions != nil }

    /// The field has been announced: the regions are known.
    var hasField: Bool { !(regions ?? []).isEmpty }

    /// The play-in games (First Four), if the tournament has them.
    var openingRound: Round? {
        rounds.first { $0.id == TournamentRoundID.opening }
    }

    func openingGames(in region: String) -> [Matchup] {
        (openingRound?.matchups ?? []).filter { $0.section == region }
    }

    /// The four rounds played inside `region` (64 → 1), each cut to that region's games.
    func regionRounds(_ region: String) -> [Round] {
        var out: [Round] = []
        for round in rounds where TournamentRoundID.regional.contains(round.id) {
            var copy = round
            copy.matchups = round.matchups.filter { $0.section == region }
            out.append(copy)
        }
        return out
    }

    /// The bracket from `roundID` on — the Sweet 16 onward fits a share card or a widget
    /// where 63 games don't.
    func from(round roundID: String) -> PlayoffBracket {
        guard let start = rounds.firstIndex(where: { $0.id == roundID }) else { return self }
        var copy = self
        copy.rounds = Array(rounds[start...])
        return copy
    }

    /// Only `region`'s rounds, the region's final last.
    func regionBracket(_ region: String) -> PlayoffBracket {
        var copy = self
        copy.rounds = regionRounds(region)
        copy.title = "\(region) Region"
        return copy
    }

    /// The region `teamID` plays in.
    func region(of teamID: String) -> String? {
        for matchup in allMatchups where matchup.section != nil && matchup.involves(teamID) {
            return matchup.section
        }
        return nil
    }

    /// The Sunday before the first game: when the field is announced.
    func selectionSunday(calendar: Calendar = .usEastern) -> Date? {
        guard let first = rounds.compactMap(\.start).min() else { return nil }
        var day = calendar.startOfDay(for: first)
        for _ in 0..<7 {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return nil }
            day = previous
            if calendar.component(.weekday, from: day) == 1 { return day }
        }
        return nil
    }
}

public extension Calendar {
    /// Gregorian in US Eastern time — the clock ESPN's placeholder dates are set on.
    static var usEastern: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }
}
