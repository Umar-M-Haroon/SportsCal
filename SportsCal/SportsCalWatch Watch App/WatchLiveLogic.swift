//
//  WatchLiveLogic.swift
//  SportsCalWatch Watch App
//
//  Pure rules behind the live game screen: which layout a user gets, which plays
//  make the wrist feed, and the one-line situation text per sport. Kept free of
//  views and state so the watch tests can exercise them directly.
//

import Foundation
import SportsCalModel

// MARK: - Layout (Pro)

/// How the live screen's score page is drawn. Scorebug is everyone's; the others are
/// Pro, mirroring the iPhone's Pro Live Activity styles.
enum WatchLiveLayout: String, CaseIterable, Identifiable, Sendable {
    /// Team-colour slabs, big scores, clock chip: the free default.
    case scorebug
    /// Codes and scores only, a hairline in the leader's colour.
    case minimal
    /// The page split between the two teams' colours.
    case teamColours

    var id: String { rawValue }

    /// Standard-defaults key for the chosen layout.
    static let storageKey = "watch.liveLayout"

    var requiresPro: Bool { self != .scorebug }

    var displayName: String {
        switch self {
        case .scorebug: return String(localized: "Scorebug")
        case .minimal: return String(localized: "Minimal")
        case .teamColours: return String(localized: "Team Colours")
        }
    }

    var systemImage: String {
        switch self {
        case .scorebug: return "rectangle.split.2x1.fill"
        case .minimal: return "textformat.123"
        case .teamColours: return "circle.lefthalf.filled"
        }
    }

    /// The layout to draw: the stored choice when the user may use it, Scorebug
    /// otherwise (free, unset, unknown, or Pro lapsed on the phone).
    static func effective(stored: String?, isPro: Bool) -> WatchLiveLayout {
        guard let layout = stored.flatMap(WatchLiveLayout.init(rawValue:)) else { return .scorebug }
        return WatchProGate.canUse(layout, isPro: isPro) ? layout : .scorebug
    }
}

/// Pro decisions on the watch. There's no purchase here: free users get a pointer to
/// the iPhone, Pro users the extras.
enum WatchProGate {
    static func canUse(_ layout: WatchLiveLayout, isPro: Bool) -> Bool {
        !layout.requiresPro || isPro
    }

    /// The Themes accent applies only while Pro (the phone gates it too; this covers
    /// a lapse the phone hasn't synced yet).
    static func appliesAccent(isPro: Bool, accentHex: Int?) -> Bool {
        isPro && accentHex != nil
    }

    /// The "Get Pro on iPhone" row: free users only, and never once Pro.
    static func showsUpsell(isPro: Bool) -> Bool { !isPro }
}

// MARK: - Phase

enum WatchLivePhase {
    /// Live for the game screen: `WatchGameLogic.isLive`, minus finished games that
    /// still carry a non-final status code (ESPN's "post", "Final/OT").
    static func isLive(_ game: Game) -> Bool {
        guard WatchGameLogic.isLive(game), game.isCompleted != true else { return false }
        let status = (game.strStatus ?? "").lowercased()
        let progress = (game.strProgress ?? "").lowercased()
        if ["post", "final", "match finished", "aot", "ap", "pen"].contains(status) { return false }
        return !(progress.hasPrefix("final") && !progress.hasPrefix("final lap"))
    }
}

// MARK: - Play feed

/// One row in the wrist play feed.
struct WatchFeedItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case play, score, card
    }

    let id: String
    let kind: Kind
    /// "Q4 2:14", "67'", "Top 9".
    let time: String?
    let text: String
    /// "21-17" after a scoring play, away/home in display order.
    let score: String?
    let side: GameSituation.Side?
    /// Red card (true) vs yellow (false); nil when not a card.
    let isRed: Bool?

    init(id: String, kind: Kind, time: String? = nil, text: String, score: String? = nil,
         side: GameSituation.Side? = nil, isRed: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.time = time
        self.text = text
        self.score = score
        self.side = side
        self.isRed = isRed
    }
}

enum WatchPlayFeed {
    /// Rows the wrist feed keeps. More is a chore to crown through and costs memory.
    static let defaultLimit = 15

    /// The latest plays, newest first: repeats and blank rows dropped, baseball
    /// trimmed to results (no pitches or "now batting"), capped at `limit`.
    static func recent(_ plays: [Play], game: Game, limit: Int = defaultLimit) -> [WatchFeedItem] {
        guard limit > 0 else { return [] }
        let isBaseball = game.sportType == .mlb
        let tagged = isBaseball && plays.contains { $0.hasBaseballSummaryType }
        var items: [WatchFeedItem] = []
        for play in plays.uniquedByID.reversed() {
            if tagged, !play.isBaseballResult { continue }
            guard let item = item(for: play, game: game) else { continue }
            items.append(item)
            if items.count == limit { break }
        }
        return items
    }

    /// Scoring plays only, newest first: the "key events" view.
    static func keyEvents(_ plays: [Play], game: Game, limit: Int = defaultLimit) -> [WatchFeedItem] {
        recent(plays.filter { $0.scoringPlay == true }, game: game, limit: limit)
    }

    /// Soccer goals and cards from the scoreboard, newest first. Works without the
    /// play-by-play fetch, so the feed has something the moment the screen opens.
    static func soccerEvents(_ incidents: [MatchIncident], limit: Int = defaultLimit) -> [WatchFeedItem] {
        var items: [WatchFeedItem] = []
        for (index, incident) in incidents.enumerated().reversed() {
            let kind: WatchFeedItem.Kind
            var isRed: Bool?
            let label: String
            switch incident.kind {
            case .goal, .penaltyGoal, .ownGoal, .shootoutGoal:
                kind = .score
                let suffix = incident.kind == .penaltyGoal ? " (P)" : (incident.kind == .ownGoal ? " (OG)" : "")
                label = (incident.athlete ?? String(localized: "Goal")) + suffix
            case .yellowCard, .redCard:
                kind = .card
                isRed = incident.kind == .redCard
                label = incident.athlete ?? (isRed == true ? String(localized: "Red card") : String(localized: "Yellow card"))
            case .shootoutMiss:
                kind = .play
                label = (incident.athlete ?? String(localized: "Penalty")) + " ✕"
            case .other:
                guard let text = incident.text ?? incident.athlete else { continue }
                kind = .play
                label = text
            }
            items.append(WatchFeedItem(id: "inc-\(index)", kind: kind, time: incident.clock, text: label,
                                       side: incident.side, isRed: isRed))
            if items.count == limit { break }
        }
        return items
    }

    /// The headline last play: the feed's newest row when it has one (it's fresher
    /// and fuller), else the scoreboard's `lastPlay`.
    static func lastPlay(game: Game, feed: [WatchFeedItem]) -> String? {
        if let first = feed.first, first.kind != .card, !first.text.isEmpty { return first.text }
        let text = game.lastPlay?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func item(for play: Play, game: Game) -> WatchFeedItem? {
        guard let text = play.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let isScoring = play.scoringPlay == true
        var score: String?
        if isScoring, let away = play.awayScore, let home = play.homeScore {
            let ordered = game.displayOrdered(home: home, away: away)
            score = "\(ordered.first)-\(ordered.second)"
        }
        return WatchFeedItem(id: play.id, kind: isScoring ? .score : .play,
                             time: time(for: play, game: game), text: text, score: score)
    }

    /// "Q4 2:14" / "P2 5:40" / "Top 9" / "67'".
    static func time(for play: Play, game: Game) -> String? {
        let clock = play.clock?.displayValue.flatMap { $0.isEmpty ? nil : $0 }
        if game.sportType == .mlb {
            guard let inning = play.period?.number else { return nil }
            switch play.isTopHalf {
            case true?: return "▲\(inning)"
            case false?: return "▼\(inning)"
            case nil: return "\(inning)"
            }
        }
        if game.sportType == .soccer { return clock }
        let period = play.period?.number.map { game.periodLabel($0) }
        return [period, clock].compactMap { $0 }.joined(separator: " ").nilIfEmpty
    }
}

// MARK: - Situation text

/// Short, per-sport lines about the state of play, for the score page.
enum WatchSituationText {
    /// "2-1 · 1 out" (balls-strikes, outs). Nil without baseball state.
    static func baseball(_ s: GameSituation?) -> String? {
        guard let s, s.hasBaseballState else { return nil }
        var parts: [String] = []
        if let balls = s.balls, let strikes = s.strikes { parts.append("\(balls)-\(strikes)") }
        if let outs = s.outs { parts.append(outs == 1 ? String(localized: "1 out") : String(localized: "\(outs) outs")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "3rd & 4 at KC 32", falling back to the short form. Nil between plays.
    static func football(_ s: GameSituation?) -> String? {
        guard let s, s.hasFootballState else { return nil }
        return s.downDistanceText ?? s.shortDownDistanceText
    }

    /// "Power play · 5-on-4 · 1:42", "Empty net". Nil at even strength.
    static func hockey(_ s: GameSituation?, sides: (home: String, away: String)) -> String? {
        guard let s else { return nil }
        if let side = s.powerPlaySide {
            let team = side == .home ? sides.home : sides.away
            let parts = [String(localized: "\(team) power play"), s.strengthText, s.powerPlayClockText].compactMap { $0 }
            return parts.joined(separator: " · ")
        }
        if let side = s.emptyNetSide {
            let team = side == .home ? sides.home : sides.away
            return String(localized: "\(team) empty net")
        }
        return nil
    }

    /// "BOS on a 12-0 run", else the bonus. Nil when there's nothing to say.
    static func basketball(_ s: GameSituation?, sides: (home: String, away: String), league: Leagues?) -> String? {
        guard let s else { return nil }
        if let side = s.runSide, let points = s.runPoints, points >= 6 {
            let team = side == .home ? sides.home : sides.away
            return String(localized: "\(team) on a \(points)-0 run")
        }
        let homeBonus = s.isInBonus(.home, league: league) == true
        let awayBonus = s.isInBonus(.away, league: league) == true
        switch (homeBonus, awayBonus) {
        case (true, true): return String(localized: "Both teams in the bonus")
        case (true, false): return String(localized: "\(sides.home) in the bonus")
        case (false, true): return String(localized: "\(sides.away) in the bonus")
        default: return nil
        }
    }

    /// The line for `game`'s sport, nil when there's nothing beyond the clock.
    static func line(for game: Game, sides: (home: String, away: String)) -> String? {
        let s = game.situation
        switch game.sportType {
        case .mlb: return baseball(s)
        case .nfl: return football(s)
        case .hockey: return hockey(s, sides: sides)
        case .basketball:
            let league = game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))
            return basketball(s, sides: sides, league: league)
        case .cricket: return game.cricketSummary
        default: return nil
        }
    }

    /// The side with the ball (football possession, basketball's inferred ball),
    /// or the batting side in baseball. Nil when unknown.
    static func possession(for game: Game) -> GameSituation.Side? {
        guard let s = game.situation else { return nil }
        switch game.sportType {
        case .nfl: return s.possession
        case .basketball: return s.ballSide
        case .mlb: return s.inningHalf?.battingSide
        default: return nil
        }
    }

    /// The leader's win probability, as "BOS 62%". Nil when unknown or a coin flip.
    static func winProbability(for game: Game, sides: (home: String, away: String)) -> String? {
        guard let home = game.situation?.homeWinProbability else { return nil }
        let away = game.situation?.awayWinProbability ?? (1 - home)
        let (team, value) = home >= away ? (sides.home, home) : (sides.away, away)
        let percent = Int((value * 100).rounded())
        guard percent > 50 else { return nil }
        return "\(team) \(percent)%"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
