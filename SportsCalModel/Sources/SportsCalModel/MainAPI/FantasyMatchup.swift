//
//  FantasyMatchup.swift
//  SportsCalModel
//
//  This week's head-to-head for the user's team in an imported league: both starting
//  lineups (ESPN athlete IDs), the provider's own points where it has them, and where
//  the league's playoffs stand for that team ("Semifinal · Week 16", "Eliminated").
//
//  Sleeper matchups are built on the server (its player IDs need the Sleeper player
//  index to map); ESPN matchups on the device, like ESPN imports, so a private
//  league's cookies stay on the phone. `FantasyMatchupBoard` then scores both sides
//  against the hub's slate: official points where the provider has them, our FPTS
//  otherwise, and a projection from each player's season average.
//

import Foundation

public struct FantasyMatchup: Codable, Equatable, Sendable {
    /// "sleeper.1180234" / "espn.336358".
    public var leagueID: String
    /// The NFL week (Sleeper week / ESPN scoring period) the lineups are for.
    public var week: Int
    public var me: Side
    /// Nil on a bye (or when the team has no game this week).
    public var opponent: Side?
    /// Nil when the league has no playoffs we can read (Guillotine / Chopped leagues).
    public var playoff: FantasyPlayoffStatus?

    public struct Side: Codable, Equatable, Sendable {
        /// The provider's team ID (Sleeper roster ID, ESPN team ID), as `FantasyLeague.Team.id`.
        public var teamID: String
        public var name: String?
        /// The provider's total for this week, where it keeps one.
        public var officialPoints: Double?
        /// Points from earlier weeks of a two-week round, already final.
        public var carriedPoints: Double?
        public var starters: [Player]
        public var bench: [Player]

        public init(teamID: String, name: String? = nil, officialPoints: Double? = nil, carriedPoints: Double? = nil,
                    starters: [Player], bench: [Player] = []) {
            self.teamID = teamID
            self.name = name
            self.officialPoints = officialPoints
            self.carriedPoints = carriedPoints
            self.starters = starters
            self.bench = bench
        }
    }

    public struct Player: Codable, Equatable, Hashable, Sendable, Identifiable {
        /// The athlete ID, or the provider's own ID when we couldn't match one.
        public var id: String
        /// ESPN athlete ID (`dst-{teamID}` for a defense); nil when unmatched.
        public var athleteID: String?
        public var name: String?
        public var position: String?
        /// The lineup slot: "QB", "FLEX", "SFLX".
        public var slot: String?
        /// ESPN team ID and abbreviation, for finding the player's game.
        public var teamID: String?
        public var teamAbbreviation: String?
        /// The provider's points for this week.
        public var officialPoints: Double?
        /// The provider's fantasy-points projection, where it publishes one (ESPN).
        public var projectedPoints: Double?

        public init(id: String, athleteID: String?, name: String? = nil, position: String? = nil, slot: String? = nil,
                    teamID: String? = nil, teamAbbreviation: String? = nil, officialPoints: Double? = nil,
                    projectedPoints: Double? = nil) {
            self.id = id
            self.athleteID = athleteID
            self.name = name
            self.position = position
            self.slot = slot
            self.teamID = teamID
            self.teamAbbreviation = teamAbbreviation
            self.officialPoints = officialPoints
            self.projectedPoints = projectedPoints
        }
    }

    public init(leagueID: String, week: Int, me: Side, opponent: Side?, playoff: FantasyPlayoffStatus?) {
        self.leagueID = leagueID
        self.week = week
        self.me = me
        self.opponent = opponent
        self.playoff = playoff
    }
}

// MARK: - Playoffs

/// Where a league's playoffs stand for one team in one week.
public struct FantasyPlayoffStatus: Codable, Equatable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Before the playoffs start.
        case regularSeason
        /// Playing in the championship bracket this week.
        case alive
        /// In the championship bracket with no game this round.
        case bye
        /// Out of the championship bracket, nothing left to play.
        case eliminated
        /// Playing a consolation or placement game.
        case consolation
        /// Never made the bracket and no consolation game this week.
        case missedPlayoffs
        case champion
        case runnerUp
    }

    public var state: State
    /// The playoff round this week falls in (1-based), nil in the regular season.
    public var round: Int?
    public var rounds: Int?
    /// NFL weeks of this round ([16, 17] for a two-week championship).
    public var weeks: [Int]
    public var playoffStartWeek: Int?
    public var playoffTeams: Int?
    /// A placement game's place: 3 for the third-place game.
    public var placeGame: Int?

    public init(state: State, round: Int? = nil, rounds: Int? = nil, weeks: [Int] = [], playoffStartWeek: Int? = nil,
                playoffTeams: Int? = nil, placeGame: Int? = nil) {
        self.state = state
        self.round = round
        self.rounds = rounds
        self.weeks = weeks
        self.playoffStartWeek = playoffStartWeek
        self.playoffTeams = playoffTeams
        self.placeGame = placeGame
    }

    public var isPlayoffs: Bool { state != .regularSeason }

    /// "Championship", "Semifinal", "Quarterfinal", "Round 1"; nil before the playoffs.
    public var roundName: String? {
        guard let round, let rounds else { return nil }
        if let placeGame { return Self.ordinal(placeGame) + " Place Game" }
        return Self.roundName(round: round, of: rounds)
    }

    public static func roundName(round: Int, of rounds: Int) -> String {
        switch rounds - round {
        case 0: return "Championship"
        case 1: return "Semifinal"
        case 2: return "Quarterfinal"
        default: return "Round \(round)"
        }
    }

    /// "Week 16", "Weeks 16–17".
    public var weeksLabel: String? {
        guard let first = weeks.first else { return nil }
        guard let last = weeks.last, last != first else { return "Week \(first)" }
        return "Weeks \(first)–\(last)"
    }

    /// "Semifinal · Week 16", "Championship · Weeks 16–17"; nil in the regular season.
    public var label: String? {
        guard isPlayoffs else { return nil }
        if state == .consolation, placeGame == nil {
            return ["Consolation", weeksLabel].compactMap { $0 }.joined(separator: " · ")
        }
        guard let roundName else { return weeksLabel }
        return [roundName, weeksLabel].compactMap { $0 }.joined(separator: " · ")
    }

    /// A short badge for the state: "Eliminated", "Bye", "Champion".
    public var badge: String? {
        switch state {
        case .regularSeason, .alive: return nil
        case .bye: return "Bye"
        case .eliminated: return "Eliminated"
        case .consolation: return "Consolation"
        case .missedPlayoffs: return "Missed Playoffs"
        case .champion: return "Champion"
        case .runnerUp: return "Runner-Up"
        }
    }

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    /// Winners-bracket rounds for `teams` playoff teams: 4 → 2, 6 → 3 (top seeds on byes).
    public static func rounds(playoffTeams teams: Int) -> Int {
        guard teams > 1 else { return 0 }
        var rounds = 0
        var size = 1
        while size < teams {
            size *= 2
            rounds += 1
        }
        return rounds
    }
}

// MARK: - Sleeper

public enum SleeperMatchups {
    /// `GET /league/{id}/matchups/{week}`: one entry per roster. Rosters sharing a
    /// `matchup_id` play each other; a nil `matchup_id` is a bye (or no game).
    public struct Entry: Codable, Equatable, Sendable {
        public var roster_id: Int
        public var matchup_id: Int?
        public var points: Double?
        /// A commissioner's override of `points`.
        public var custom_points: Double?
        public var starters: [String]?
        public var players: [String]?
        public var players_points: [String: Double]?

        public init(roster_id: Int, matchup_id: Int?, points: Double?, custom_points: Double? = nil,
                    starters: [String]?, players: [String]?, players_points: [String: Double]?) {
            self.roster_id = roster_id
            self.matchup_id = matchup_id
            self.points = points
            self.custom_points = custom_points
            self.starters = starters
            self.players = players
            self.players_points = players_points
        }

        public var total: Double? { custom_points ?? points }
    }

    /// One game of `/league/{id}/winners_bracket` or `/losers_bracket`. `r` is the
    /// round, `t1`/`t2` roster IDs (nil until decided), `w`/`l` the winner and loser
    /// once final, `p` the place a placement game decides (1 = the championship).
    public struct BracketMatch: Codable, Equatable, Sendable {
        public var r: Int
        public var m: Int?
        public var t1: Int?
        public var t2: Int?
        public var w: Int?
        public var l: Int?
        public var p: Int?

        public init(r: Int, m: Int? = nil, t1: Int?, t2: Int?, w: Int? = nil, l: Int? = nil, p: Int? = nil) {
            self.r = r
            self.m = m
            self.t1 = t1
            self.t2 = t2
            self.w = w
            self.l = l
            self.p = p
        }

        func involves(_ rosterID: Int) -> Bool { t1 == rosterID || t2 == rosterID }

        enum CodingKeys: String, CodingKey { case r, m, t1, t2, w, l, p }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            r = try c.decode(Int.self, forKey: .r)
            m = try? c.decodeIfPresent(Int.self, forKey: .m)
            // Undecided slots are null, or (in older brackets) an object saying where
            // the team comes from; either way there's no roster yet.
            t1 = (try? c.decodeIfPresent(Int.self, forKey: .t1)) ?? nil
            t2 = (try? c.decodeIfPresent(Int.self, forKey: .t2)) ?? nil
            w = (try? c.decodeIfPresent(Int.self, forKey: .w)) ?? nil
            l = (try? c.decodeIfPresent(Int.self, forKey: .l)) ?? nil
            p = (try? c.decodeIfPresent(Int.self, forKey: .p)) ?? nil
        }
    }

    /// The `settings` of `/league/{id}` that playoffs need.
    public struct PlayoffSettings: Codable, Equatable, Sendable {
        public var playoff_week_start: Int?
        public var playoff_teams: Int?
        /// 0: a week a round; 1: a two-week championship; 2: two weeks every round.
        public var playoff_round_type: Int?
        /// 0 redraft, 1 keeper, 2 dynasty, 3 Guillotine (no matchups, no bracket).
        public var type: Int?

        public init(playoff_week_start: Int?, playoff_teams: Int?, playoff_round_type: Int? = 0, type: Int? = 0) {
            self.playoff_week_start = playoff_week_start
            self.playoff_teams = playoff_teams
            self.playoff_round_type = playoff_round_type
            self.type = type
        }
    }

    /// NFL weeks of each playoff round.
    public static func roundWeeks(start: Int, rounds: Int, roundType: Int) -> [[Int]] {
        var out: [[Int]] = []
        var week = start
        for round in 1...max(rounds, 1) {
            let isLast = round == rounds
            let length = roundType == 2 || (roundType == 1 && isLast) ? 2 : 1
            var weeks: [Int] = []
            for offset in 0..<length { weeks.append(week + offset) }
            out.append(weeks)
            week += length
        }
        return out
    }

    /// Where the playoffs stand for `rosterID` in `week`. Nil for leagues without
    /// playoffs. Before `playoff_week_start` the bracket is already filled in with
    /// projected seeds, so it's ignored until then.
    public static func playoffStatus(
        settings: PlayoffSettings, winners: [BracketMatch]?, losers: [BracketMatch]?, rosterID: Int, week: Int
    ) -> FantasyPlayoffStatus? {
        guard settings.type != 3, let start = settings.playoff_week_start, start > 0 else { return nil }
        let teams = settings.playoff_teams
        var rounds = 0
        for match in winners ?? [] { rounds = max(rounds, match.r) }
        if rounds == 0 { rounds = FantasyPlayoffStatus.rounds(playoffTeams: teams ?? 0) }
        guard rounds > 0 else { return nil }
        if week < start {
            return FantasyPlayoffStatus(state: .regularSeason, rounds: rounds, playoffStartWeek: start, playoffTeams: teams)
        }
        let schedule = roundWeeks(start: start, rounds: rounds, roundType: settings.playoff_round_type ?? 0)
        var round = rounds
        for (index, weeks) in schedule.enumerated() where weeks.contains(week) {
            round = index + 1
        }
        let weeks = schedule[round - 1]
        func status(_ state: FantasyPlayoffStatus.State, place: Int? = nil) -> FantasyPlayoffStatus {
            FantasyPlayoffStatus(state: state, round: round, rounds: rounds, weeks: weeks, playoffStartWeek: start,
                                 playoffTeams: teams, placeGame: place)
        }

        let bracket = winners ?? []
        var inBracket = false
        var lostEarlier = false
        var current: BracketMatch?
        for match in bracket where match.involves(rosterID) {
            inBracket = true
            if match.r == round {
                current = match
            } else if match.r < round, match.l == rosterID, match.p == nil {
                lostEarlier = true
            }
        }
        if inBracket {
            if let match = current {
                let place = match.p
                if place == nil || place == 1 {
                    if match.w == rosterID { return status(place == 1 ? .champion : .alive) }
                    if match.l == rosterID { return status(place == 1 ? .runnerUp : .eliminated) }
                    return status(.alive)
                }
                return status(.consolation, place: place)
            }
            return status(lostEarlier ? .eliminated : .bye)
        }
        for match in losers ?? [] where match.r == round && match.involves(rosterID) {
            return status(.consolation)
        }
        return status(.missedPlayoffs)
    }

    /// What the server knows about a Sleeper player, after mapping to ESPN.
    public struct PlayerInfo: Equatable, Sendable {
        public var athleteID: String?
        public var name: String?
        public var position: String?
        public var teamID: String?
        public var teamAbbreviation: String?

        public init(athleteID: String?, name: String? = nil, position: String? = nil, teamID: String? = nil,
                    teamAbbreviation: String? = nil) {
            self.athleteID = athleteID
            self.name = name
            self.position = position
            self.teamID = teamID
            self.teamAbbreviation = teamAbbreviation
        }
    }

    /// Sleeper's `roster_positions` names as a lineup shows them.
    static func slotName(_ position: String) -> String {
        switch position {
        case "SUPER_FLEX": return "SFLX"
        case "REC_FLEX", "WRRB_FLEX", "WRT_FLEX", "FLEX": return "FLEX"
        case "IDP_FLEX": return "IDP"
        default: return position
        }
    }

    /// `rosterID`'s matchup in `week`. `earlierWeeks` are the same round's earlier
    /// weeks' matchups (a two-week round), whose points carry over. `rosterPositions`
    /// is the league's `roster_positions`; its starting slots line up with `starters`.
    public static func matchup(
        leagueID: String, week: Int, rosterID: Int, entries: [Entry], earlierWeeks: [[Entry]] = [],
        rosterPositions: [String]? = nil, names: [Int: String] = [:], playoff: FantasyPlayoffStatus? = nil,
        player: (String) -> PlayerInfo
    ) -> FantasyMatchup? {
        guard let mine = entries.first(where: { $0.roster_id == rosterID }) else { return nil }
        var opponentEntry: Entry?
        if let matchupID = mine.matchup_id {
            opponentEntry = entries.first { $0.matchup_id == matchupID && $0.roster_id != rosterID }
        }
        var slots: [String] = []
        for position in rosterPositions ?? [] where !["BN", "IR", "TAXI"].contains(position) {
            slots.append(slotName(position))
        }

        func carried(_ rosterID: Int) -> Double? {
            var total = 0.0
            var found = false
            for weekEntries in earlierWeeks {
                for entry in weekEntries where entry.roster_id == rosterID {
                    total += entry.total ?? 0
                    found = true
                }
            }
            return found ? FantasyScoring.rounded(total) : nil
        }

        func makePlayer(_ sleeperID: String, slot: String?, points: [String: Double]) -> FantasyMatchup.Player {
            let info = player(sleeperID)
            return FantasyMatchup.Player(
                id: info.athleteID ?? "sleeper:\(sleeperID)", athleteID: info.athleteID, name: info.name,
                position: info.position, slot: slot, teamID: info.teamID, teamAbbreviation: info.teamAbbreviation,
                officialPoints: points[sleeperID]
            )
        }

        func side(_ entry: Entry) -> FantasyMatchup.Side {
            let points = entry.players_points ?? [:]
            var starters: [FantasyMatchup.Player] = []
            let starterIDs = entry.starters ?? []
            for (index, sleeperID) in starterIDs.enumerated() where sleeperID != "0" && !sleeperID.isEmpty {
                starters.append(makePlayer(sleeperID, slot: index < slots.count ? slots[index] : nil, points: points))
            }
            let starterSet = Set(starterIDs)
            var bench: [FantasyMatchup.Player] = []
            for sleeperID in entry.players ?? [] where !starterSet.contains(sleeperID) {
                bench.append(makePlayer(sleeperID, slot: "BN", points: points))
            }
            bench.sort { ($0.officialPoints ?? 0) > ($1.officialPoints ?? 0) }
            return FantasyMatchup.Side(
                teamID: String(entry.roster_id), name: names[entry.roster_id], officialPoints: entry.total,
                carriedPoints: carried(entry.roster_id), starters: starters, bench: bench
            )
        }

        return FantasyMatchup(leagueID: leagueID, week: week, me: side(mine), opponent: opponentEntry.map(side),
                              playoff: playoff)
    }
}

// MARK: - ESPN

public extension ESPNFantasy {
    /// One scoring period's matchups with live lineups and points, plus the schedule
    /// settings playoffs need: `view=mMatchupScore&view=mScoreboard&view=mSettings&view=mStatus&scoringPeriodId={week}`.
    static func matchupURL(leagueID: String, season: Int, week: Int) -> URL? {
        guard leagueID.allSatisfy(\.isNumber), !leagueID.isEmpty, (1...25).contains(week) else { return nil }
        return URL(string: "https://lm-api-reads.fantasy.espn.com/apis/v3/games/ffl/seasons/\(season)/segments/0/leagues/\(leagueID)?view=mMatchupScore&view=mScoreboard&view=mSettings&view=mStatus&view=mTeam&scoringPeriodId=\(week)")
    }

    struct MatchupResponse: Decodable {
        public var seasonId: Int?
        public var scoringPeriodId: Int?
        public var status: Status?
        public var settings: Settings?
        public var schedule: [ScheduleItem]?
        public var teams: [LeagueResponse.TeamEntry]?

        public struct Status: Decodable {
            public var currentMatchupPeriod: Int?
            public var latestScoringPeriod: Int?
            public var finalScoringPeriod: Int?
        }
        public struct Settings: Decodable {
            public var name: String?
            public var scheduleSettings: ScheduleSettings?
        }
        public struct ScheduleSettings: Decodable {
            /// Regular-season matchup periods; the playoffs start at the next one.
            public var matchupPeriodCount: Int?
            public var playoffTeamCount: Int?
            /// NFL weeks per playoff matchup (2 = two-week rounds). Informational: each
            /// round is one matchup period, whose weeks `matchupPeriods` lists.
            public var playoffMatchupPeriodLength: Int?
            /// Matchup period → its scoring periods (NFL weeks): `{"15": [15], "16": [16, 17]}`.
            /// Every playoff round is one matchup period.
            public var matchupPeriods: [String: [Int]]?
        }
        public struct ScheduleItem: Decodable {
            public var id: Int?
            public var matchupPeriodId: Int?
            public var home: Side?
            public var away: Side?
            /// "HOME", "AWAY", "TIE", "UNDECIDED".
            public var winner: String?
            /// "NONE", "WINNERS_BRACKET", "WINNERS_CONSOLATION_LADDER", "LOSERS_CONSOLATION_LADDER".
            public var playoffTierType: String?
        }
        public struct Side: Decodable {
            public var teamId: Int
            public var totalPoints: Double?
            public var totalPointsLive: Double?
            public var pointsByScoringPeriod: [String: Double]?
            public var rosterForCurrentScoringPeriod: Roster?
        }
        public struct Roster: Decodable {
            public var appliedStatTotal: Double?
            public var entries: [Entry]?
        }
        public struct Entry: Decodable {
            public var playerId: Int
            public var lineupSlotId: Int?
            public var playerPoolEntry: PoolEntry?
        }
        public struct PoolEntry: Decodable {
            public var appliedStatTotal: Double?
            public var player: Player?
        }
        public struct Player: Decodable {
            public var fullName: String?
            public var proTeamId: Int?
            public var defaultPositionId: Int?
            public var stats: [PlayerStat]?
        }
        public struct PlayerStat: Decodable {
            public var scoringPeriodId: Int?
            /// 0 actual, 1 projected.
            public var statSourceId: Int?
            /// 1 = a single scoring period.
            public var statSplitTypeId: Int?
            public var appliedTotal: Double?
        }
    }

    /// ESPN lineup slot IDs → what a lineup shows.
    static func slotName(_ id: Int?) -> String? {
        switch id {
        case 0: return "QB"
        case 2: return "RB"
        case 3: return "RB/WR"
        case 4: return "WR"
        case 6: return "TE"
        case 7: return "SFLX"
        case 16: return "D/ST"
        case 17: return "K"
        case 20: return "BN"
        case 21: return "IR"
        case 23: return "FLEX"
        default: return nil
        }
    }

    /// ESPN `defaultPositionId` → position.
    static func positionName(_ id: Int?) -> String? {
        switch id {
        case 1: return "QB"
        case 2: return "RB"
        case 3: return "WR"
        case 4: return "TE"
        case 5: return "K"
        case 16: return "DST"
        default: return nil
        }
    }

    /// The matchup period an NFL week belongs to.
    static func matchupPeriod(forWeek week: Int, settings: MatchupResponse.ScheduleSettings?) -> Int {
        for (key, weeks) in settings?.matchupPeriods ?? [:] where weeks.contains(week) {
            if let period = Int(key) { return period }
        }
        return week
    }

    /// Where the playoffs stand for `teamID` in `week`, from the schedule's playoff tiers.
    static func playoffStatus(_ response: MatchupResponse, teamID: Int, week: Int) -> FantasyPlayoffStatus? {
        let schedule = response.settings?.scheduleSettings
        guard let regular = schedule?.matchupPeriodCount, regular > 0 else { return nil }
        let teams = schedule?.playoffTeamCount
        let rounds = FantasyPlayoffStatus.rounds(playoffTeams: teams ?? 0)
        guard rounds > 0 else { return nil }
        let period = matchupPeriod(forWeek: week, settings: schedule)
        let firstPlayoffPeriod = regular + 1
        let startWeek = schedule?.matchupPeriods?[String(firstPlayoffPeriod)]?.first
        if period < firstPlayoffPeriod {
            return FantasyPlayoffStatus(state: .regularSeason, rounds: rounds, playoffStartWeek: startWeek, playoffTeams: teams)
        }
        let round = min(period - firstPlayoffPeriod + 1, rounds)
        var weeks = (schedule?.matchupPeriods?[String(period)] ?? [week]).sorted()
        if weeks.isEmpty { weeks = [week] }
        func status(_ state: FantasyPlayoffStatus.State) -> FantasyPlayoffStatus {
            FantasyPlayoffStatus(state: state, round: round, rounds: rounds, weeks: weeks, playoffStartWeek: startWeek,
                                 playoffTeams: teams)
        }

        var inBracket = false
        var lostEarlier = false
        var current: MatchupResponse.ScheduleItem?
        for item in response.schedule ?? [] {
            guard let itemPeriod = item.matchupPeriodId, itemPeriod >= firstPlayoffPeriod,
                  item.home?.teamId == teamID || item.away?.teamId == teamID else { continue }
            let itemRound = itemPeriod - firstPlayoffPeriod + 1
            let tier = item.playoffTierType ?? "NONE"
            if itemRound == round {
                current = item
            }
            if tier == "WINNERS_BRACKET" {
                inBracket = true
                if itemRound < round, didLose(item, teamID: teamID) { lostEarlier = true }
            }
        }
        if let current {
            let tier = current.playoffTierType ?? "NONE"
            if tier == "WINNERS_BRACKET" {
                if current.away == nil { return status(.bye) }
                if didLose(current, teamID: teamID) { return status(round == rounds ? .runnerUp : .eliminated) }
                if didWin(current, teamID: teamID) { return status(round == rounds ? .champion : .alive) }
                return status(.alive)
            }
            if tier.contains("CONSOLATION") { return status(.consolation) }
        }
        if inBracket { return status(lostEarlier ? .eliminated : .bye) }
        return status(.missedPlayoffs)
    }

    private static func didLose(_ item: MatchupResponse.ScheduleItem, teamID: Int) -> Bool {
        (item.winner == "HOME" && item.away?.teamId == teamID) || (item.winner == "AWAY" && item.home?.teamId == teamID)
    }

    private static func didWin(_ item: MatchupResponse.ScheduleItem, teamID: Int) -> Bool {
        (item.winner == "HOME" && item.home?.teamId == teamID) || (item.winner == "AWAY" && item.away?.teamId == teamID)
    }

    /// `teamID`'s matchup in `week`: lineups from `rosterForCurrentScoringPeriod`, each
    /// player's points (`appliedStatTotal`) and projection, and the team totals.
    static func matchup(from response: MatchupResponse, leagueID: String, teamID: String, week: Int) -> FantasyMatchup? {
        guard let team = Int(teamID) else { return nil }
        let period = matchupPeriod(forWeek: week, settings: response.settings?.scheduleSettings)
        var item: MatchupResponse.ScheduleItem?
        for candidate in response.schedule ?? [] where candidate.matchupPeriodId == period {
            if candidate.home?.teamId == team || candidate.away?.teamId == team { item = candidate }
        }
        var names: [Int: String] = [:]
        for entry in response.teams ?? [] {
            let joined = [entry.location, entry.nickname].compactMap { $0 }.joined(separator: " ")
            names[entry.id] = entry.name ?? (joined.isEmpty ? entry.abbrev : joined)
        }
        let playoff = playoffStatus(response, teamID: team, week: week)

        func side(_ raw: MatchupResponse.Side) -> FantasyMatchup.Side {
            var starters: [FantasyMatchup.Player] = []
            var bench: [FantasyMatchup.Player] = []
            for entry in raw.rosterForCurrentScoringPeriod?.entries ?? [] {
                let athleteID = athleteID(playerID: entry.playerId)
                let player = entry.playerPoolEntry?.player
                var projected: Double?
                for stat in player?.stats ?? [] where stat.statSourceId == 1 && stat.scoringPeriodId == week {
                    projected = stat.appliedTotal
                }
                let teamID = player?.proTeamId.flatMap { $0 > 0 ? String($0) : nil }
                    ?? (entry.playerId < 0 ? String(-16000 - entry.playerId) : nil)
                let built = FantasyMatchup.Player(
                    id: athleteID, athleteID: athleteID, name: player?.fullName,
                    position: positionName(player?.defaultPositionId), slot: slotName(entry.lineupSlotId),
                    teamID: teamID, officialPoints: entry.playerPoolEntry?.appliedStatTotal, projectedPoints: projected
                )
                if benchSlots.contains(entry.lineupSlotId ?? 20) {
                    bench.append(built)
                } else {
                    starters.append(built)
                }
            }
            starters.sort { slotOrder($0.slot) < slotOrder($1.slot) }
            bench.sort { ($0.officialPoints ?? 0) > ($1.officialPoints ?? 0) }
            // The matchup total spans every week of a multi-week period; this week's is
            // `pointsByScoringPeriod[week]`, earlier weeks carry.
            var carried = 0.0
            var hasCarried = false
            for (key, points) in raw.pointsByScoringPeriod ?? [:] {
                if let scoringPeriod = Int(key), scoringPeriod < week,
                   let periodWeeks = response.settings?.scheduleSettings?.matchupPeriods?[String(period)],
                   periodWeeks.contains(scoringPeriod) {
                    carried += points
                    hasCarried = true
                }
            }
            let thisWeek = raw.pointsByScoringPeriod?[String(week)]
                ?? raw.rosterForCurrentScoringPeriod?.appliedStatTotal
            return FantasyMatchup.Side(
                teamID: String(raw.teamId), name: names[raw.teamId], officialPoints: thisWeek,
                carriedPoints: hasCarried ? FantasyScoring.rounded(carried) : nil, starters: starters, bench: bench
            )
        }

        guard let item else {
            // No game this period (a bye, or out of the playoffs): an empty side.
            let me = FantasyMatchup.Side(teamID: teamID, name: names[team], starters: [])
            return FantasyMatchup(leagueID: "espn.\(leagueID)", week: week, me: me, opponent: nil, playoff: playoff)
        }
        let mineIsHome = item.home?.teamId == team
        guard let mine = mineIsHome ? item.home : item.away else { return nil }
        let theirs = mineIsHome ? item.away : item.home
        return FantasyMatchup(leagueID: "espn.\(leagueID)", week: week, me: side(mine), opponent: theirs.map(side),
                             playoff: playoff)
    }

    private static func slotOrder(_ slot: String?) -> Int {
        let order = ["QB", "RB", "RB/WR", "WR", "TE", "FLEX", "SFLX", "D/ST", "K"]
        return slot.flatMap { order.firstIndex(of: $0) } ?? order.count
    }
}

// MARK: - Demo

public extension FantasyMatchup {
    /// The demo league's first team against its second, starters only, no official
    /// points (everything is our FPTS) and no playoffs.
    static func demo(league: FantasyLeague, week: Int) -> FantasyMatchup? {
        guard league.teams.count >= 2, let me = league.myTeam ?? league.teams.first else { return nil }
        guard let opponent = league.teams.first(where: { $0.id != me.id }) else { return nil }
        func side(_ team: FantasyLeague.Team) -> Side {
            let starterIDs = team.starterIDs ?? team.athleteIDs
            var starters: [Player] = []
            for id in starterIDs { starters.append(Player(id: id, athleteID: id)) }
            var bench: [Player] = []
            for id in team.athleteIDs where !starterIDs.contains(id) { bench.append(Player(id: id, athleteID: id, slot: "BN")) }
            return Side(teamID: team.id, name: team.name, starters: starters, bench: bench)
        }
        return FantasyMatchup(leagueID: league.id, week: week, me: side(me), opponent: side(opponent), playoff: nil)
    }
}

// MARK: - Scoring a matchup

/// A player's per-game averages, for projecting players whose game hasn't started.
public struct FantasySeasonAverage: Codable, Equatable, Hashable, Sendable {
    public var stats: [String: Double]
    public var games: Int

    public init(stats: [String: Double], games: Int) {
        self.stats = stats
        self.games = games
    }
}

/// A matchup scored against the week's slate.
public struct FantasyMatchupBoard: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case yetToPlay(Date?)
        case playing
        case done
        /// The player's team has no game this week (bye), or we can't find it.
        case noGame
    }

    public struct PlayerScore: Equatable, Sendable, Identifiable {
        public var player: FantasyMatchup.Player
        public var line: FantasyPlayerLine?
        public var points: Double
        public var projected: Double
        public var status: Status
        /// Whether `points` is the provider's own number.
        public var isOfficial: Bool

        public var id: String { player.id }
        /// "Josh Allen", else the line's name, else the ID.
        public var name: String { player.name ?? line?.name ?? player.id }
        public var position: String? { player.position ?? line?.position ?? (line?.isDST == true ? "DST" : nil) }
    }

    public struct SideScore: Equatable, Sendable {
        public var teamID: String
        public var name: String?
        public var players: [PlayerScore]
        public var bench: [PlayerScore]
        public var total: Double
        public var projected: Double

        public var playingNow: [PlayerScore] { players.filter { $0.status == .playing } }
        public var yetToPlay: [PlayerScore] {
            players.filter { if case .yetToPlay = $0.status { return true } else { return false } }
        }
        public var done: [PlayerScore] { players.filter { $0.status == .done } }
    }

    public var me: SideScore
    public var opponent: SideScore?

    /// Scores `matchup` with `scoring` against `slate` (the same week, else ignored).
    /// Each starter counts the provider's points when it has them, unless they're still
    /// 0 while our line has points (the provider hasn't caught up); otherwise our FPTS.
    /// Projections add the season average for the part of the game still to play.
    public init(matchup: FantasyMatchup, slate: FantasySlate?, scoring: FantasyScoring,
                averages: [String: FantasySeasonAverage] = [:]) {
        let usable = slate.flatMap { $0.week == matchup.week ? $0 : nil }
        var lines: [String: FantasyPlayerLine] = [:]
        for line in usable?.players ?? [] { lines[line.athleteID] = line }
        let games = usable?.games ?? []

        func game(for player: FantasyMatchup.Player, line: FantasyPlayerLine?) -> FantasySlate.Game? {
            let teamID = line?.teamID ?? player.teamID
            let abbreviation = (line?.teamAbbreviation ?? player.teamAbbreviation)?.uppercased()
            for game in games {
                if let teamID, game.homeTeamID == teamID || game.awayTeamID == teamID { return game }
                if let abbreviation, game.homeAbbreviation?.uppercased() == abbreviation
                    || game.awayAbbreviation?.uppercased() == abbreviation { return game }
            }
            return nil
        }

        func score(_ player: FantasyMatchup.Player) -> PlayerScore {
            let line = player.athleteID.flatMap { lines[$0] }
            let ours = line.map { scoring.points($0.stats) }
            var points = 0.0
            var isOfficial = false
            if let official = player.officialPoints, !(official == 0 && (ours ?? 0) != 0) {
                points = official
                isOfficial = true
            } else if let ours {
                points = ours
            }
            let status: Status
            var progress = 0.0
            if let line, line.isFinal {
                status = .done
                progress = 1
            } else if let line, line.isLive {
                status = .playing
                progress = min(max(line.gameProgress ?? 0, 0), 1)
            } else if let game = game(for: player, line: line) {
                switch game.state {
                case "in": status = .playing
                case "post": status = .done; progress = 1
                default: status = .yetToPlay(game.date)
                }
            } else {
                // A bye, or no slate for this week to say otherwise.
                status = .noGame
                progress = 1
            }
            var average: Double?
            if let line, let stats = line.seasonAverage, (line.seasonGames ?? 0) > 0 {
                average = scoring.points(stats)
            } else if let id = player.athleteID, let stats = averages[id], stats.games > 0 {
                average = scoring.points(stats.stats)
            }
            var projected = points
            if progress < 1 {
                if case .yetToPlay = status, let providerProjection = player.projectedPoints {
                    projected = providerProjection
                } else if let average {
                    projected = points + average * (1 - progress)
                } else if let providerProjection = player.projectedPoints {
                    projected = max(points, providerProjection)
                }
            }
            return PlayerScore(player: player, line: line, points: FantasyScoring.rounded(points),
                               projected: FantasyScoring.rounded(projected), status: status, isOfficial: isOfficial)
        }

        func side(_ side: FantasyMatchup.Side) -> SideScore {
            var players: [PlayerScore] = []
            var total = side.carriedPoints ?? 0
            var projected = side.carriedPoints ?? 0
            for player in side.starters {
                let scored = score(player)
                players.append(scored)
                total += scored.points
                projected += scored.projected
            }
            var bench: [PlayerScore] = []
            for player in side.bench { bench.append(score(player)) }
            return SideScore(teamID: side.teamID, name: side.name, players: players, bench: bench,
                             total: FantasyScoring.rounded(total), projected: FantasyScoring.rounded(projected))
        }

        me = side(matchup.me)
        opponent = matchup.opponent.map(side)
    }
}
