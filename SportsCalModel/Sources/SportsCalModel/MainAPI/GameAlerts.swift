//
//  GameAlerts.swift
//  SportsCalModel
//
//  "Follow this game" (Pro, 3.6): an `AlertRule` of kind `game` names one game and
//  the moments to hear about: starting soon, a close finish, overtime, the final.
//  The server's `CustomAlertJob` finds the game on the live board (by ID, or by
//  league, teams and start time, since the schedule and the live board can carry
//  different IDs) and asks `GameAlertDetector` what's new each minute.
//
//  Wording: score and milestone language only. Never betting terms.
//

import Foundation

// MARK: - Moments

/// What a followed game alerts on. Unknown raw values (a newer app) are dropped when
/// decoding, never fatal.
public enum GameAlertMoment: String, Codable, CaseIterable, Hashable, Sendable {
    /// About ten minutes before the scheduled start, or when it gets under way.
    case start
    /// Late and close: the `ClutchMoment`s in `closeSituations`; for soccer, a one-goal
    /// game from the 80th minute.
    case close
    /// Overtime, extra innings, extra time or a penalty shootout.
    case overtime
    /// The final score.
    case final

    /// The `ClutchMoment` kinds that count as "close late". Overtime ones belong to
    /// `overtime`; runs and win-probability swings aren't about the margin.
    public static let closeSituations: Set<ClutchMoment.Kind> = [
        .crunchTime, .redZone, .tyingRunAtPlate, .goAheadRunInScoringPosition,
        .finalMinutesOneGoal, .tiedLate, .goaliePulled,
    ]

    /// For the follow sheet's toggles.
    public func title(sport: SportType) -> String {
        switch self {
        case .start: return "Starting soon"
        case .close: return "Close late"
        case .overtime:
            switch sport {
            case .mlb: return "Extra innings"
            case .soccer: return "Extra time & penalties"
            default: return "Overtime"
            }
        case .final: return sport == .soccer ? "Full-time score" : "Final score"
        }
    }

    /// One line under the toggle.
    public func detail(sport: SportType) -> String {
        switch self {
        case .start: return "About 10 minutes before it begins"
        case .close:
            switch sport {
            case .basketball: return "One-possession game in the final 2 minutes"
            case .nfl: return "One-score game in the red zone, 4th quarter"
            case .mlb: return "Tying or go-ahead run up, 9th or later"
            case .hockey: return "One-goal or tied game late in the 3rd"
            case .soccer: return "Level or a goal in it from the 80th minute"
            case .golf, .tennis, .racing, .cricket: return "When it's tight late on"
            }
        case .overtime:
            switch sport {
            case .mlb: return "When it goes past the 9th"
            case .soccer: return "When it goes past 90 minutes"
            default: return "When regulation ends level"
            }
        case .final: return "When it's over"
        }
    }
}

// MARK: - The followed game

/// The game a `game` rule follows. Carries enough to find it under either ID.
public struct AlertGame: Codable, Equatable, Hashable, Sendable {
    /// `Game.idEvent` as the app has it (TheSportsDB's or ESPN's).
    public var eventID: String
    /// `Game.idLeague`.
    public var leagueID: String?
    public var homeTeam: String
    public var awayTeam: String
    public var homeTeamID: String?
    public var awayTeamID: String?
    /// Scheduled start, seconds since 1970.
    public var startTime: Double

    public init(eventID: String, leagueID: String?, homeTeam: String, awayTeam: String,
                homeTeamID: String? = nil, awayTeamID: String? = nil, startTime: Double) {
        self.eventID = eventID
        self.leagueID = leagueID
        self.homeTeam = homeTeam
        self.awayTeam = awayTeam
        self.homeTeamID = homeTeamID
        self.awayTeamID = awayTeamID
        self.startTime = startTime
    }

    /// The followed-game description of `game`; nil without an ID or a start time.
    public init?(game: Game) {
        guard let eventID = game.idEvent, !eventID.isEmpty, let start = Self.start(of: game) else { return nil }
        self.init(eventID: eventID, leagueID: game.idLeague,
                  homeTeam: game.strHomeTeam, awayTeam: game.strAwayTeam,
                  homeTeamID: game.idHomeTeam, awayTeamID: game.idAwayTeam,
                  startTime: start.timeIntervalSince1970)
    }

    public var startDate: Date { Date(timeIntervalSince1970: startTime) }

    /// Within limits the server stores.
    public var isValid: Bool {
        guard !eventID.isEmpty, eventID.count <= 64,
              !homeTeam.isEmpty, homeTeam.count <= 80, !awayTeam.isEmpty, awayTeam.count <= 80,
              startTime.isFinite, startTime > 0 else { return false }
        for id in [leagueID, homeTeamID, awayTeamID] {
            if let id, id.isEmpty || id.count > 32 { return false }
        }
        return true
    }

    /// How far the live copy's start may be from the followed one's: the window the
    /// server's schedule merge and `LiveFixtureIndex` use.
    static let matchWindow: TimeInterval = 3 * 60 * 60

    /// Whether `game` (a live board row) is this game: the same ID, or the same league
    /// and teams (by name or ID) starting within three hours.
    public func matches(_ game: Game) -> Bool {
        if game.idEvent == eventID { return true }
        if let leagueID, let other = game.idLeague, leagueID != other { return false }
        guard let start = Self.start(of: game), abs(start.timeIntervalSince1970 - startTime) <= Self.matchWindow else {
            return false
        }
        let sameNames = game.strHomeTeam.lowercased() == homeTeam.lowercased()
            && game.strAwayTeam.lowercased() == awayTeam.lowercased()
        if sameNames { return true }
        if let homeTeamID, let awayTeamID {
            return game.idHomeTeam == homeTeamID && game.idAwayTeam == awayTeamID
        }
        return false
    }

    static func start(of game: Game) -> Date? {
        game.isoDate ?? game.strTimestamp.flatMap(DateParsers.parse)
    }
}

public extension AlertRule {
    /// Sports a game can be followed in: every team sport on the live board.
    static let gameSports: Set<SportType> = [.basketball, .mlb, .hockey, .soccer, .nfl]

    /// Most games one install can follow at once.
    static let maxFollowedGames = 30

    /// A followed game is done with this long after its scheduled start (rain delays
    /// and extra innings included).
    static let followedGameLifetime: TimeInterval = 16 * 60 * 60

    /// Whether this is a followed game that's long over. Other kinds never expire.
    func isExpired(now: Date) -> Bool {
        guard kind == .game, let game else { return false }
        return now.timeIntervalSince(game.startDate) > Self.followedGameLifetime
    }

    /// The `game` rule following `game` with `moments`. Nil if the game can't be followed.
    static func following(_ game: Game, moments: [GameAlertMoment], id: String) -> AlertRule? {
        guard let sport = game.sportType, gameSports.contains(sport), let target = AlertGame(game: game) else { return nil }
        let ordered = GameAlertMoment.allCases.filter(moments.contains)
        let rule = AlertRule(id: id, kind: .game, sport: sport, game: target, moments: ordered)
        return rule.isValid ? rule : nil
    }
}

// MARK: - Detection

/// Where a game is, as followed-game alerts see it.
public enum GameAlertPhase: String, Codable, Sendable {
    case scheduled
    case live
    case final

    /// Nil for a game that's been called off (postponed, cancelled, abandoned).
    public init?(game: Game) {
        if game.isCalledOff { return nil }
        if game.strStatus == "in" { self = .live; return }
        if game.isFinalStatus { self = .final; return }
        self = .scheduled
    }
}

/// Pure: what's new in a followed game since the last look.
public enum GameAlertDetector {
    /// How long before the start "starting soon" goes out.
    public static let startLead: TimeInterval = 10 * 60
    /// Past the scheduled start, a game still not under way stops counting as "soon".
    static let startGrace: TimeInterval = 30 * 60

    public struct Alert: Equatable, Sendable {
        public var moment: GameAlertMoment
        /// Unique per game and occurrence: `start`, `overtime`, `final`, `close-…`.
        public var key: String
        public var title: String
        public var body: String
    }

    /// What the detector remembers about a game between looks.
    public struct Memory: Codable, Equatable, Sendable {
        public var phase: GameAlertPhase?
        public var pastRegulation: Bool

        public init(phase: GameAlertPhase?, pastRegulation: Bool) {
            self.phase = phase
            self.pastRegulation = pastRegulation
        }
    }

    public static func memory(of game: Game) -> Memory {
        let phase = GameAlertPhase(game: game)
        return Memory(phase: phase, pastRegulation: phase == .live && isPastRegulation(game))
    }

    /// The alerts `game` has for its followers right now.
    ///
    /// - Parameters:
    ///   - game: The followed game as the live board has it now.
    ///   - previous: What the last look saw; nil on the first look, when only "starting
    ///     soon" (which is about the clock, not a change) can fire.
    ///   - clutch: The `ClutchMoment` the caller detected this tick, if any.
    ///   - now: The current time, for "starting soon".
    public static func alerts(game: Game, previous: Memory?, clutch: ClutchMoment?, now: Date) -> [Alert] {
        guard let sport = game.sportType, let phase = GameAlertPhase(game: game) else { return [] }
        let home = Int(game.intHomeScore ?? "") ?? 0
        let away = Int(game.intAwayScore ?? "") ?? 0
        var out: [Alert] = []

        switch phase {
        case .scheduled:
            if let start = AlertGame.start(of: game),
               now >= start.addingTimeInterval(-startLead), now <= start.addingTimeInterval(startGrace) {
                let minutes = Int((start.timeIntervalSince(now) / 60).rounded())
                let body = minutes >= 1
                    ? "\(startWord(sport)) in \(minutes) minute\(minutes == 1 ? "" : "s")"
                    : "\(startWord(sport)) any moment now"
                out.append(Alert(moment: .start, key: "start", title: "Starting soon: \(matchup(game))", body: body))
            }
        case .live:
            guard let previous else { break }
            // Missed the run-up (followed late, or the board skipped "pre"): say it's on.
            if previous.phase == .scheduled {
                out.append(Alert(moment: .start, key: "start", title: "Under way: \(matchup(game))",
                                 body: scoreLine(game, home: home, away: away)))
            }
            if isPastRegulation(game), !previous.pastRegulation {
                out.append(Alert(moment: .overtime, key: "overtime", title: overtimeTitle(game, sport: sport),
                                 body: scoreLine(game, home: home, away: away)))
            }
            if let clutch, GameAlertMoment.closeSituations.contains(clutch.kind) {
                out.append(Alert(moment: .close, key: "close-\(clutch.key)",
                                 title: "\(matchup(game)): \(clutch.title)", body: clutch.body))
            } else if sport == .soccer, let alert = soccerClose(game, home: home, away: away) {
                out.append(alert)
            }
        case .final:
            guard previous?.phase == .live else { break }
            var body = scoreLine(game, home: home, away: away, withProgress: false)
            if let note = finalNote(game, sport: sport) { body += " · \(note)" }
            out.append(Alert(moment: .final, key: "final", title: sport == .soccer ? "Full-time" : "Final", body: body))
        }
        return out
    }

    // MARK: Pieces

    /// Past regulation right now: a period beyond the league's count (overtime, extra
    /// innings), or soccer's extra time or shootout.
    public static func isPastRegulation(_ game: Game) -> Bool {
        if game.sportType == .soccer {
            let progress = (game.strProgress ?? "").uppercased()
            if progress.contains("ET") || progress.contains("PEN") || progress.contains("SHOOTOUT") { return true }
            if let minute = soccerMinute(game), minute > 90 { return true }
            return max(game.homeLinescores?.count ?? 0, game.awayLinescores?.count ?? 0) > 2
        }
        guard let regulation = game.leagueValue?.regulationPeriods else { return false }
        let period = game.situation?.period
            ?? max(game.homeLinescores?.count ?? 0, game.awayLinescores?.count ?? 0)
        return period > regulation
    }

    /// "83'" → 83, "90'+3'" → 90. Nil for "HT" and the like.
    static func soccerMinute(_ game: Game) -> Int? {
        guard let progress = game.strProgress else { return nil }
        return Int(progress.prefix { $0.isNumber })
    }

    /// Soccer has no `ClutchMoment`s: a level or one-goal game from the 80th minute,
    /// once a game.
    static func soccerClose(_ game: Game, home: Int, away: Int) -> Alert? {
        guard !isPastRegulation(game), let minute = soccerMinute(game), minute >= 80, abs(home - away) <= 1 else {
            return nil
        }
        return Alert(moment: .close, key: "close-late",
                     title: home == away ? "Level late on: \(matchup(game))" : "One-goal game late on: \(matchup(game))",
                     body: scoreLine(game, home: home, away: away))
    }

    static func overtimeTitle(_ game: Game, sport: SportType) -> String {
        switch sport {
        case .mlb: return "Extra innings: \(matchup(game))"
        case .soccer:
            let progress = (game.strProgress ?? "").uppercased()
            let shootout = progress.contains("PEN") || progress.contains("SHOOTOUT")
            return "\(shootout ? "Penalty shootout" : "Extra time"): \(matchup(game))"
        default: return "Overtime: \(matchup(game))"
        }
    }

    /// "OT", "AET", "pens" for a final past regulation.
    static func finalNote(_ game: Game, sport: SportType) -> String? {
        guard game.endedPastRegulation else { return nil }
        if sport == .soccer {
            let status = [game.strStatus, game.strProgress].compactMap { $0?.uppercased() }
            let pens = game.scoreboardExtras?.homeShootoutScore != nil || status.contains { $0.contains("PEN") || $0 == "AP" }
            return pens ? "after penalties" : "after extra time"
        }
        if sport == .mlb { return "extra innings" }
        return "OT"
    }

    static func startWord(_ sport: SportType) -> String {
        switch sport {
        case .basketball: return "Tip-off"
        case .hockey: return "Puck drop"
        case .mlb: return "First pitch"
        default: return "Kickoff"
        }
    }

    /// "Lakers at Celtics"; soccer lists the home side first: "Arsenal v Chelsea".
    static func matchup(_ game: Game) -> String {
        game.sportType == .soccer
            ? "\(game.strHomeTeam) v \(game.strAwayTeam)"
            : "\(game.strAwayTeam) at \(game.strHomeTeam)"
    }

    /// "Lakers 102, Celtics 104 · 2:01 - 4th"; soccer "Arsenal 2–1 Chelsea · 83'".
    static func scoreLine(_ game: Game, home: Int, away: Int, withProgress: Bool = true) -> String {
        var line = game.sportType == .soccer
            ? "\(game.strHomeTeam) \(home)–\(away) \(game.strAwayTeam)"
            : "\(game.strAwayTeam) \(away), \(game.strHomeTeam) \(home)"
        if withProgress, let progress = game.strProgress, !progress.isEmpty { line += " · \(progress)" }
        return line
    }
}
