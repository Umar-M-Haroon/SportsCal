//
//  ComplicationGameModel.swift
//  SportsCalWatchWidgets
//
//  One game, digested for a complication: which layout it needs (team sport, golf,
//  tennis, racing, cricket), each side's code, score and colour, a status line and the
//  deep link. Every complication view renders from this, so the schedule, team and
//  Smart Stack complications agree on how a game reads.
//

import SwiftUI
import WidgetKit
import SportsCalModel

enum ComplicationLayout: Equatable {
    case teams
    case cricket
    /// A tennis match between two named players.
    case tennisMatch
    /// A golf tournament, or a tennis tournament digest.
    case leaderboard
    case race
}

struct ComplicationSide {
    var code: String
    var name: String
    var score: String?
    var color: Color
    var isAhead: Bool
    /// The configured team (team complication) or a followed team.
    var isFocus: Bool
}

struct ComplicationGameModel {
    let game: Game
    let sport: SportType
    let layout: ComplicationLayout
    let phase: ComplicationPhase
    let away: ComplicationSide
    let home: ComplicationSide
    let kickoff: Date?
    let end: Date?
    /// "Q3 4:12", "62'", "Final", "Day 2 · Stumps". Nil before the start.
    let status: String?
    /// Tournament, race or league name.
    let eventName: String
    /// Golf: "1 Scheffler −12"; race: "P1 Verstappen". Nil when there's no board yet.
    let leaderLine: String?
    let runnerUpLine: String?
    /// Golf: "−12"; race: "VER". For the tiny families.
    let leaderShort: String?
    /// Race weekends: the next session ("Qualifying") and its start.
    let nextSession: (name: String, start: Date)?
    let url: URL?

    init(game: Game, teams: [Team], phase: ComplicationPhase, now: Date = Date(),
         isFocus: (String) -> Bool = { _ in false }) {
        self.game = game
        let sport = game.sportType ?? .basketball
        self.sport = sport
        self.phase = phase
        self.kickoff = WatchComplicationLogic.kickoff(game)
        self.end = WatchComplicationLogic.end(of: game)
        self.url = WatchDeepLink.url(for: game)

        let isTennisMatch = sport == .tennis && game.strAwayTeam != "TBD" && !game.strAwayTeam.isEmpty
            && game.strAwayTeam != game.strHomeTeam && (game.homeLinescores != nil || game.idHomeTeam == nil)
        if game.isRace {
            layout = .race
        } else if isTennisMatch {
            layout = .tennisMatch
        } else if game.isIndividualSport {
            layout = .leaderboard
        } else if game.isCricket {
            layout = .cricket
        } else {
            layout = .teams
        }

        let showsScore = phase == .live || phase == .final
        func side(home: Bool) -> ComplicationSide {
            let name = home ? game.strHomeTeam : game.strAwayTeam
            let id = home ? game.idHomeTeam : game.idAwayTeam
            let team = Team.getTeamInfoFrom(teams: teams, teamID: id, teamName: name)
            let code: String = {
                // Players: the first letters of the surname ("Sinner" → "SIN").
                if isTennisMatch { return String(Self.surname(name).prefix(3)) }
                if let explicit = (home ? game.homeAbbreviation : game.awayAbbreviation), !explicit.isEmpty { return explicit }
                if let short = team?.strTeamShort, !short.isEmpty {
                    return Team.shortCode(strTeamShort: short, name: name, idTeam: team?.idTeam)
                }
                return game.teamCode(home: home)
            }()
            var score = showsScore ? game.compactScore(home: home) : nil
            if score?.isEmpty == true { score = nil }
            let hex = home ? game.homeTeamColor : game.awayTeamColor
            return ComplicationSide(
                code: code.uppercased(),
                name: name,
                score: score,
                color: ComplicationStyle.teamColor(hex) ?? ComplicationStyle.sportColor(sport),
                isAhead: showsScore && game.isAhead(home: home),
                isFocus: isFocus(name)
            )
        }
        away = side(home: false)
        home = side(home: true)

        eventName = {
            if game.isIndividualSport { return game.tournamentName ?? game.strHomeTeam }
            if let league = game.strLeague, !league.isEmpty { return league }
            return game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))?.leagueName ?? sport.rawValue.capitalized
        }()

        status = Self.statusText(game: game, sport: sport, phase: phase)

        let board = game.resolvedLeaderboard
        if game.isRace {
            leaderLine = board.first.map { "P1 \(Self.surname($0.name))" }
            runnerUpLine = board.dropFirst().first.map { entry in
                "P2 \(Self.surname(entry.name))" + (entry.gap.map { " \($0)" } ?? "")
            }
            leaderShort = board.first.map { Self.driverCode($0.name) }
            nextSession = game.sessions?
                .compactMap { session in session.startDate.map { (name: session.displayName, start: $0) } }
                .filter { $0.start > now }
                .min { $0.start < $1.start }
        } else if game.isIndividualSport {
            func line(_ entry: LeaderboardEntry) -> String {
                var text = "\(entry.position) \(Self.surname(entry.name)) \(entry.score)"
                if let thru = entry.thruHole, !thru.isEmpty, phase == .live { text += " (\(thru))" }
                return text
            }
            leaderLine = board.first.map(line)
            runnerUpLine = board.dropFirst().first.map(line)
            leaderShort = board.first?.score
            nextSession = nil
        } else {
            leaderLine = nil
            runnerUpLine = nil
            leaderShort = nil
            nextSession = nil
        }
    }

    /// The status a complication shows once the game is under way or over.
    static func statusText(game: Game, sport: SportType, phase: ComplicationPhase) -> String? {
        switch phase {
        case .upcoming:
            return nil
        case .likelyLive:
            return String(localized: "Live")
        case .live:
            if game.isCricket {
                return game.cricketStatusText ?? game.displayStatus ?? String(localized: "Live")
            }
            return game.displayStatus ?? String(localized: "Live")
        case .final:
            if game.isCricket, let text = game.cricketStatusText { return text }
            return game.displayStatus.flatMap { $0.lowercased().hasPrefix("final") || $0 == "AET" ? $0 : nil }
                .map(WatchSpokenStatus.finalLabel) ?? WatchSpokenStatus.finalStatus
        }
    }

    /// The side that isn't the focus team (the team complication's opponent).
    var opponent: ComplicationSide { home.isFocus && !away.isFocus ? away : home }
    var focus: ComplicationSide? { away.isFocus ? away : (home.isFocus ? home : nil) }
    /// "@" when the focus team is away, "vs" at home or without a focus.
    var matchupJoiner: String { away.isFocus && !home.isFocus ? "@" : String(localized: "vs", comment: "Complication: playing against (home game)") }

    var hasScores: Bool { away.score != nil || home.score != nil }

    /// Tennis set scores, "6-4 3-2", from each player's linescores.
    var tennisSets: String? {
        guard let homeSets = game.homeLinescores, let awaySets = game.awayLinescores, !homeSets.isEmpty else { return nil }
        return zip(homeSets, awaySets).map { "\(Int($0))-\(Int($1))" }.joined(separator: " ")
    }

    /// Cricket overs for whoever is batting ("40.3 ov").
    var cricketOvers: String? {
        game.cricketOvers(for: .home) ?? game.cricketOvers(for: .away)
    }

    static func surname(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count > 1, let last = parts.last else { return name }
        return String(last)
    }

    static func driverCode(_ name: String) -> String {
        String(surname(name).prefix(3)).uppercased()
    }
}

// MARK: - Style

enum ComplicationStyle {
    /// A team's hex colour ("1D428A" / "#1D428A"), lifted when too dark for the black
    /// watch face. Nil when unknown or malformed.
    static func teamColor(_ hex: String?) -> Color? {
        guard var hex = hex?.trimmingCharacters(in: .whitespaces), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let color = Color(red: red, green: green, blue: blue)
        return luminance < 0.25 ? color.mix(with: .white, by: 0.45) : color
    }

    /// Sport accents (the design system's dark-mode values; the watch face is always dark).
    static func sportColor(_ sport: SportType) -> Color {
        let hex: Int
        switch sport {
        case .basketball: hex = 0xE8B070
        case .soccer:     hex = 0x7DC79E
        case .hockey:     hex = 0x9CBEEB
        case .mlb:        hex = 0xE89F84
        case .nfl:        hex = 0xC8A2DA
        case .racing:     hex = 0xEA9787
        case .cricket:    hex = 0xE0B074
        case .tennis:     hex = 0xB3CC78
        case .golf:       hex = 0x85CDB7
        }
        return Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let live = Color(red: 1, green: 0.365, blue: 0.322)

    /// "7:30 PM" today, "Tmrw 7:30 PM", "Sat 7:30 PM" this week, else "Jan 4".
    static func kickoffText(_ date: Date, now: Date = Date(), compact: Bool = false) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return compact ? String(localized: "Tmrw") : String(localized: "Tmrw \(time)")
        }
        if date.timeIntervalSince(now) < 6 * 24 * 60 * 60 {
            let day = date.formatted(.dateTime.weekday(.abbreviated))
            return compact ? day : "\(day) \(time)"
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// The time on its own for today, else the short day: what fits a circular face.
    static func tinyKickoffText(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        }
        return kickoffText(date, now: now, compact: true)
    }
}
