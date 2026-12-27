//
//  WatchComplicationLogic.swift
//  SportsCalWatch Watch App (also compiled into SportsCalWatchWidgetsExtension)
//
//  Pure rules behind the complications: what state a game is in at a given moment,
//  which of a team's games to show, when the timeline should flip, how relevant each
//  entry is, and when a game belongs in the Smart Stack. Compiled into the watch app
//  too so the watch unit tests can exercise it.
//

import Foundation
import SportsCalModel

/// Where a game sits for a complication at one moment.
enum ComplicationPhase: String, Equatable, Sendable {
    /// Kickoff still ahead.
    case upcoming
    /// The data says it's in progress (status + scores).
    case live
    /// Kickoff has passed and it isn't known to be over, but there is no live data yet
    /// (the timeline was built before kickoff).
    case likelyLive
    /// Known to be complete, or past when it would normally have finished.
    case final

    var isInProgress: Bool { self == .live || self == .likelyLive }
}

/// A relevance score plus how long it holds, mirroring `TimelineEntryRelevance` without
/// pulling WidgetKit into the app target.
struct ComplicationRelevance: Equatable, Sendable {
    var score: Float
    var duration: TimeInterval = 0
}

enum WatchComplicationLogic {

    /// How early before kickoff a game starts to matter (Smart Stack, relevance bump).
    static let preGameLead: TimeInterval = 45 * 60
    /// How long a finished game stays worth showing in the Smart Stack.
    static let postGameTail: TimeInterval = 20 * 60
    /// How far ahead a timeline pre-renders phase changes.
    static let lookahead: TimeInterval = 24 * 60 * 60

    // MARK: Status

    /// Known to be over: flagged complete, or a final status code.
    static func isFinal(_ game: Game) -> Bool {
        if game.isCompleted == true { return true }
        guard let status = game.strStatus?.trimmingCharacters(in: .whitespaces).lowercased(),
              !status.isEmpty else { return false }
        let finals: Set<String> = ["ft", "aet", "post", "ap", "aot", "pen", "pens", "match finished",
                                   "status_final", "status_full_time"]
        return finals.contains(status) || status.hasPrefix("final")
    }

    /// The data says the game is in progress.
    static func hasLiveData(_ game: Game) -> Bool {
        guard !isFinal(game),
              let status = game.strStatus?.trimmingCharacters(in: .whitespaces).lowercased(),
              !status.isEmpty else { return false }
        if status == "in" { return true }
        let notLive: Set<String> = ["ns", "not started", "pre", "pst", "postponed", "canc", "cancelled",
                                    "canceled", "tbd", "delayed", "susp", "suspended"]
        guard !notLive.contains(status) else { return false }
        return game.intHomeScore != nil && game.intAwayScore != nil
    }

    static func kickoff(_ game: Game) -> Date? { game.standardDate }

    /// When the game would normally be over: kickoff plus the sport's typical length, or
    /// the end of a multi-day event's last day (golf, tennis, Test cricket) if later.
    static func end(of game: Game) -> Date? {
        guard let kickoff = kickoff(game) else { return nil }
        let typical = kickoff.addingTimeInterval((game.sportType ?? .soccer).typicalGameLength)
        if let last = game.endDateParsed, last > kickoff,
           let endOfLastDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: last)) {
            return max(typical, endOfLastDay)
        }
        return typical
    }

    /// The game's phase at `date`. Live data counts until the game's normal end; past
    /// that, a score that never went final is assumed stale.
    static func phase(of game: Game, at date: Date) -> ComplicationPhase {
        if isFinal(game) { return .final }
        guard let kickoff = kickoff(game) else { return hasLiveData(game) ? .live : .upcoming }
        if kickoff > date { return .upcoming }
        guard let end = end(of: game), date < end else { return .final }
        return hasLiveData(game) ? .live : .likelyLive
    }

    // MARK: Picking a game

    /// The game worth showing for one team: in progress first, then the next upcoming one,
    /// then one that finished earlier the same day.
    static func pick(_ games: [Game], at date: Date, calendar: Calendar = .current) -> (game: Game, phase: ComplicationPhase)? {
        let dated = games
            .compactMap { game in kickoff(game).map { (game: game, kickoff: $0) } }
            .sorted { $0.kickoff < $1.kickoff }
            .map { (game: $0.game, kickoff: $0.kickoff, phase: phase(of: $0.game, at: date)) }

        if let current = dated.first(where: { $0.phase.isInProgress }) { return (current.game, current.phase) }
        if let next = dated.first(where: { $0.phase == .upcoming }) { return (next.game, .upcoming) }
        if let today = dated.last(where: { $0.phase == .final && calendar.isDate($0.kickoff, inSameDayAs: date) }) {
            return (today.game, .final)
        }
        return nil
    }

    /// The next game after `game`, for a "Next:" line once it's over.
    static func next(after game: Game, in games: [Game], at date: Date) -> Game? {
        games
            .filter { $0.id != game.id && (kickoff($0).map { $0 > date } ?? false) }
            .min { (kickoff($0) ?? .distantFuture) < (kickoff($1) ?? .distantFuture) }
    }

    /// Whether `game` involves the team, by name (or alias, through `refersTo`). Raw team
    /// IDs aren't trusted: ESPN and TheSportsDB IDs share a namespace and collide.
    static func involves(_ game: Game, refersTo: (String) -> Bool) -> Bool {
        guard !game.isIndividualSport else { return false }
        return refersTo(game.strHomeTeam) || refersTo(game.strAwayTeam)
    }

    // MARK: Timeline

    /// Moments after `now` (within the lookahead) when an entry should flip: the pre-game
    /// relevance bump, kickoff, the normal end, and when a finished game stops mattering.
    static func transitionDates(for games: [Game], after now: Date) -> [Date] {
        let horizon = now.addingTimeInterval(lookahead)
        let dates = games.flatMap { game -> [Date] in
            guard let kickoff = kickoff(game) else { return [] }
            var dates = [kickoff.addingTimeInterval(-preGameLead), kickoff]
            if let end = end(of: game) {
                dates.append(end)
                dates.append(end.addingTimeInterval(postGameTail))
            }
            return dates
        }
        return Array(Set(dates.filter { $0 > now && $0 <= horizon })).sorted()
    }

    /// How much an entry showing `game` in `phase` matters at `date`.
    static func relevance(for game: Game?, phase: ComplicationPhase?, at date: Date) -> ComplicationRelevance {
        guard let game, let phase else { return ComplicationRelevance(score: 0) }
        switch phase {
        case .live, .likelyLive:
            let remaining = end(of: game).map { max($0.timeIntervalSince(date), 0) } ?? 60 * 60
            return ComplicationRelevance(score: phase == .live ? 100 : 90, duration: remaining)
        case .upcoming:
            guard let kickoff = kickoff(game) else { return ComplicationRelevance(score: 5) }
            let until = kickoff.timeIntervalSince(date)
            if until <= preGameLead { return ComplicationRelevance(score: 70, duration: max(until, 0)) }
            if until <= 3 * 60 * 60 { return ComplicationRelevance(score: 40) }
            if Calendar.current.isDate(kickoff, inSameDayAs: date) { return ComplicationRelevance(score: 20) }
            return ComplicationRelevance(score: 5)
        case .final:
            if let end = end(of: game), date < end.addingTimeInterval(postGameTail) {
                return ComplicationRelevance(score: 30, duration: end.addingTimeInterval(postGameTail).timeIntervalSince(date))
            }
            return ComplicationRelevance(score: 2)
        }
    }

    // MARK: Smart Stack

    /// When `game` should surface on its own in the Smart Stack: from shortly before
    /// kickoff until a little after its normal end. Nil without a kickoff, or once over.
    static func smartStackInterval(for game: Game, now: Date = Date()) -> DateInterval? {
        guard !isFinal(game), let kickoff = kickoff(game), let end = end(of: game) else { return nil }
        let interval = DateInterval(start: kickoff.addingTimeInterval(-preGameLead),
                                    end: end.addingTimeInterval(postGameTail))
        return interval.end > now ? interval : nil
    }

    /// Favorite games worth a Smart Stack slot: not over, starting within `window`, soonest
    /// first, one per game, capped at `limit`.
    static func smartStackGames(_ games: [Game], isFavorite: (Game) -> Bool, now: Date = Date(),
                                window: TimeInterval = 36 * 60 * 60, limit: Int = 6) -> [Game] {
        var seen = Set<String>()
        return games
            .filter { isFavorite($0) }
            .filter { game in
                guard let interval = smartStackInterval(for: game, now: now) else { return false }
                return interval.start <= now.addingTimeInterval(window)
            }
            .sorted { (kickoff($0) ?? .distantFuture) < (kickoff($1) ?? .distantFuture) }
            .filter { seen.insert($0.id).inserted }
            .prefix(limit)
            .map { $0 }
    }
}
