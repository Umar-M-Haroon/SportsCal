//
//  RatingsManager.swift
//  SportsCal
//
//  App Store rating-prompt gating. The app asks only at a happy moment (a followed
//  team's win, a Live Activity that went final, a fantasy week won, game details read
//  on several days), only once the user has been in the app for a while this session,
//  and never over a sheet, during onboarding, after one of our own interruptions
//  (What's New, the paywall, a primer) or while the feed is offline. Every ask is the
//  system prompt (`requestReview`); Apple forbids custom "enjoying the app?" pre-prompts
//  and shows the system one at most 3 times in 365 days.
//
//  3.9: before this, an "engaged follower" fallback (a favorite + 8 launches) made the
//  first eligible check the trigger, and that check ran at launch and on foreground,
//  while What's New suppressed every check for the rest of the process. So the one
//  ask a month landed during launch (or was swallowed before the scene was active) and
//  the happy moments almost never got a turn.
//
//  The decision is a pure function (`RatingsPolicy.decide`) so it's unit-testable;
//  the local XCTest host can't launch.
//

import Foundation
import SportsCalModel

// MARK: - Happy moments

/// A moment worth asking for a review at. Raw values are persisted (``PendingRatingMoment``),
/// so keep them stable; ``telemetryValue`` is what the server breaks the ask out by.
enum RatingMoment: String, Codable, Sendable, CaseIterable {
    /// A team the user follows just won.
    case favoriteWin
    /// A Live Activity just ended the normal way: the game went final.
    case liveActivityFinal
    /// The user read game details on several separate days since the last ask.
    case gameDetailMilestone
    /// The user's fantasy team won its week (or the league).
    case fantasyWin

    /// The `trigger` value of `rating_prompt_requested` (server allow-list:
    /// `ClientTelemetryEvent.ratingPromptTriggers`).
    var telemetryValue: String {
        switch self {
        case .favoriteWin: return "favorite_win"
        case .liveActivityFinal: return "live_activity_final"
        case .gameDetailMilestone: return "game_detail_days"
        case .fantasyWin: return "fantasy_win"
        }
    }

    /// Which moment wins when two are pending: a win of the user's own team is the
    /// happiest, reading details on a few days the mildest.
    var strength: Int {
        switch self {
        case .favoriteWin: return 3
        case .liveActivityFinal: return 2
        case .fantasyWin: return 2
        case .gameDetailMilestone: return 1
        }
    }
}

/// A happy moment kept until the next good chance to ask.
struct PendingRatingMoment: Codable, Equatable, Sendable {
    var kind: RatingMoment
    /// Unique per occurrence ("liveActivity.401…", "fantasy.espn.1.15"), so one game
    /// or one week never asks twice.
    var key: String
    var date: Date
}

/// Everything the decision needs, as plain values.
struct RatingPromptContext: Equatable, Sendable {
    var now: Date
    /// Launches or days the app was opened, whichever is more.
    var engagement: Int
    /// When the system prompt was asked for (any order; old ones are ignored).
    var promptDates: [Date]
    /// The scene (iOS) or app (Mac) is frontmost and active.
    var isActive: Bool
    /// When the app last became active; nil if unknown.
    var activeSince: Date?
    /// The last time one of our own interruptions opened or closed (What's New, the
    /// paywall, the notification primer, the trial summary, onboarding).
    var lastInterruption: Date?
    /// Something covers the main screen (a sheet) or onboarding hasn't finished.
    var isCovered: Bool
    /// The feed is offline or stale: never ask right after something went wrong.
    var hasProblem: Bool
    /// The moment to ask at, if any (``RatingsPolicy/moment(favoriteWinEventID:pending:usedKeys:now:)``).
    var moment: PendingRatingMoment?
}

enum RatingSkipReason: String, Equatable, Sendable {
    case noMoment, tooNew, yearlyCap, tooSoon, inactive, covered, problem, interrupted
}

enum RatingPromptDecision: Equatable, Sendable {
    /// Ask now for this moment.
    case ask(PendingRatingMoment)
    /// Everything's right except that the user only just arrived: check again after this long.
    case wait(TimeInterval)
    /// Don't ask now. The moment stays pending (until it goes stale) for the next check.
    case skip(RatingSkipReason)
}

/// Pure policy — no persistence, no UIKit.
enum RatingsPolicy {
    /// Don't ask brand-new users; let the habit form first.
    static let minEngagement = 5
    /// Apple shows the system prompt at most 3 times in 365 days; mirror it so our own
    /// gate never wastes an ask the system would silently swallow.
    static let maxPromptsPerYear = 3
    static let promptWindow: TimeInterval = 365 * 86_400
    /// Space repeat asks far apart.
    static let minDaysBetweenPrompts: Double = 30
    /// Never at launch: the user gets this long in the app first (they came to see a
    /// score; let them see it).
    static let minSecondsActive: TimeInterval = 20
    /// After What's New, the paywall or a primer, leave the user alone this long.
    static let interruptionCooldown: TimeInterval = 30 * 60
    /// Separate days with a game detail read since the last ask that make a moment.
    static let detailDaysForMoment = 3
    /// How long a pending moment stays happy: a win the user comes back to the next
    /// morning still lands; one from last week doesn't.
    static let momentLifetime: TimeInterval = 36 * 3600

    static func decide(_ context: RatingPromptContext) -> RatingPromptDecision {
        guard let moment = context.moment else { return .skip(.noMoment) }
        guard context.engagement >= minEngagement else { return .skip(.tooNew) }
        let now = context.now
        let recent = context.promptDates.filter { now.timeIntervalSince($0) < promptWindow }
        guard recent.count < maxPromptsPerYear else { return .skip(.yearlyCap) }
        if let last = recent.max(), now.timeIntervalSince(last) < minDaysBetweenPrompts * 86_400 {
            return .skip(.tooSoon)
        }
        guard context.isActive else { return .skip(.inactive) }
        guard !context.isCovered else { return .skip(.covered) }
        guard !context.hasProblem else { return .skip(.problem) }
        if let interruption = context.lastInterruption,
           now.timeIntervalSince(interruption) < interruptionCooldown {
            return .skip(.interrupted)
        }
        let activeFor: TimeInterval = context.activeSince.map { now.timeIntervalSince($0) } ?? 0
        if activeFor < minSecondsActive {
            return .wait(minSecondsActive - activeFor)
        }
        return .ask(moment)
    }

    /// The moment to ask at now, if any: a favorite's win first (the strongest), else a
    /// pending moment that's still fresh and hasn't been used.
    static func moment(favoriteWinEventID: String?, pending: PendingRatingMoment?,
                       usedKeys: Set<String>, now: Date) -> PendingRatingMoment? {
        if let favoriteWinEventID, !usedKeys.contains("win.\(favoriteWinEventID)") {
            return PendingRatingMoment(kind: .favoriteWin, key: "win.\(favoriteWinEventID)", date: now)
        }
        guard let pending, isFresh(pending, usedKeys: usedKeys, now: now) else { return nil }
        return pending
    }

    static func isFresh(_ moment: PendingRatingMoment, usedKeys: Set<String>, now: Date) -> Bool {
        guard !usedKeys.contains(moment.key) else { return false }
        return now >= moment.date.addingTimeInterval(-60) && now.timeIntervalSince(moment.date) <= momentLifetime
    }

    /// Whether `new` should replace what's pending: a fresh, stronger pending moment stays.
    static func shouldReplace(_ pending: PendingRatingMoment?, with new: PendingRatingMoment,
                              usedKeys: Set<String>) -> Bool {
        guard !usedKeys.contains(new.key) else { return false }
        guard let pending else { return true }
        guard pending.key != new.key else { return false }
        guard isFresh(pending, usedKeys: usedKeys, now: new.date) else { return true }
        return new.kind.strength >= pending.kind.strength
    }

    /// The most recent win of a followed team: a final in the last 36 hours with that
    /// side ahead. `follows(game, isHome)` says whether the user follows that side.
    /// Team sports only (individual sports carry no home/away W/L).
    static func favoriteWinEventID(in games: [Game], follows: (Game, Bool) -> Bool,
                                   used: Set<String>, now: Date) -> String? {
        var bestID: String?
        var bestDate = Date.distantPast
        for game in games {
            guard let eventID = game.idEvent, !used.contains("win.\(eventID)") else { continue }
            guard !game.isIndividualSport, game.isFinalStatus else { continue }
            guard let date = game.standardDate, date > bestDate,
                  now >= date, now.timeIntervalSince(date) <= momentLifetime else { continue }
            guard let home = Int(game.intHomeScore ?? ""), let away = Int(game.intAwayScore ?? ""),
                  home != away else { continue }
            guard follows(game, home > away) else { continue }
            bestID = eventID
            bestDate = date
        }
        return bestID
    }

    /// A Live Activity that ended by itself (`ActivityState.ended`; one the user swiped
    /// away or stopped is `.dismissed` and gone), with a state that isn't pre-game.
    static func isNormalLiveActivityEnd(isEnded: Bool, status: String?) -> Bool {
        isEnded && !Game.isNotStarted(status: status)
    }

    /// Game details read on this many separate days since the last ask. Keeps counting
    /// past the threshold, so a user who wasn't eligible yet gets another chance.
    static func isGameDetailMoment(distinctDaysSinceLastAsk count: Int) -> Bool {
        count >= detailDaysForMoment
    }

    /// The user's fantasy team won a week that just finished: every game of the week is
    /// final (and the last kicked off within two days, so browsing back to an old win
    /// doesn't count), and they beat their opponent or won the league.
    static func isFantasyWin(myTotal: Double, opponentTotal: Double?, playoffState: FantasyPlayoffStatus.State?,
                             weekGames: [FantasySlate.Game], now: Date) -> Bool {
        guard !weekGames.isEmpty, weekGames.allSatisfy({ $0.state == "post" }) else { return false }
        guard let lastKickoff = weekGames.compactMap(\.date).max(),
              now >= lastKickoff, now.timeIntervalSince(lastKickoff) <= 48 * 3600 else { return false }
        if playoffState == .champion { return true }
        guard let opponentTotal else { return false }
        return myTotal > opponentTotal
    }

    /// Calendar-day key ("2026-12-28") in the user's time zone.
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}

extension Notification.Name {
    /// A good beat to check for a happy moment (a game detail closed, a fantasy win);
    /// ContentView asks for a review if nothing's in the way.
    static let ratingMomentDidOccur = Notification.Name("ratingMomentDidOccur")
}

@Observable
final class RatingsManager {
    static let shared = RatingsManager()

    @ObservationIgnored private let defaults = UserDefaults.standard
    /// When the app last became active (this process).
    @ObservationIgnored private(set) var activeSince: Date?
    /// The last of our own interruptions (this process).
    @ObservationIgnored private(set) var lastInterruption: Date?

    private init() {}

    private enum Keys {
        static let promptDates = "reviewPromptDates"
        // Before 3.9: a per-calendar-year count and the last ask.
        static let legacyCount = "reviewPromptCount"
        static let legacyLastDate = "lastReviewPromptDate"
        static let pendingMoment = "pendingRatingMoment"
        static let usedMomentKeys = "usedRatingMomentKeys"
        static let detailOpenDays = "ratingDetailOpenDays"
        static let activeDays = "ratingActiveDays"
        static let lastActiveDay = "ratingLastActiveDay"
        // Before 3.9: the last win asked at (now in `usedMomentKeys`) and the
        // distinct-games detail count (now days).
        static let legacyWinEventID = "lastCelebratedWinEventID"
        static let legacyDetailOpenIDs = "ratingDetailOpenIDs"
    }

    // MARK: Session

    /// The app became active (launch, foreground, Mac activation).
    func noteBecameActive(now: Date = Date()) {
        activeSince = now
        noteActiveDay(now: now)
    }

    func noteResignedActive() {
        activeSince = nil
    }

    /// One of our own sheets opened or closed (What's New, the paywall, a primer).
    func noteInterruption(now: Date = Date()) {
        lastInterruption = now
    }

    // MARK: Moments

    /// Keys of moments already asked at (newest last, capped), so none repeats.
    private var usedMomentKeys: [String] {
        get {
            var keys = defaults.stringArray(forKey: Keys.usedMomentKeys) ?? []
            if let legacy = defaults.string(forKey: Keys.legacyWinEventID) { keys.append("win.\(legacy)") }
            return keys
        }
        set { defaults.set(Array(newValue.suffix(40)), forKey: Keys.usedMomentKeys) }
    }

    private var pendingMoment: PendingRatingMoment? {
        get { defaults.data(forKey: Keys.pendingMoment).flatMap { try? JSONDecoder().decode(PendingRatingMoment.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.pendingMoment)
            } else {
                defaults.removeObject(forKey: Keys.pendingMoment)
            }
        }
    }

    /// Records a moment for the next good chance to ask (a used key, or a weaker moment
    /// than a fresh pending one, is ignored). Sends `rating_moment_noted` once per moment.
    private func note(_ kind: RatingMoment, key: String, now: Date) {
        let new = PendingRatingMoment(kind: kind, key: key, date: now)
        guard RatingsPolicy.shouldReplace(pendingMoment, with: new, usedKeys: Set(usedMomentKeys)) else { return }
        pendingMoment = new
        MonetizationTelemetry.ratingMomentNoted(trigger: kind.telemetryValue)
    }

    /// A game detail opened: counts the day. Reading details on a few separate days is a
    /// moment, asked at when the detail closes (``noteGameDetailClosed()``).
    func noteGameDetailOpened(eventID: String?, now: Date = Date()) {
        guard eventID != nil else { return }
        let day = RatingsPolicy.dayKey(now)
        var days = defaults.stringArray(forKey: Keys.detailOpenDays) ?? []
        guard !days.contains(day) else { return }
        days.append(day)
        defaults.set(Array(days.suffix(14)), forKey: Keys.detailOpenDays)
        if RatingsPolicy.isGameDetailMoment(distinctDaysSinceLastAsk: days.count) {
            note(.gameDetailMilestone, key: "detail.\(day)", now: now)
        }
    }

    /// The user left a game detail: a good beat to ask, if a moment is waiting.
    func noteGameDetailClosed() {
        guard pendingMoment != nil else { return }
        NotificationCenter.default.post(name: .ratingMomentDidOccur, object: nil)
    }

    /// A followed team won `eventID` (see ``recentFavoriteWinEventID(in:favorites:now:)``).
    func noteFavoriteWin(eventID: String, now: Date = Date()) {
        note(.favoriteWin, key: "win.\(eventID)", now: now)
    }

    /// A Live Activity for `eventID` ended the normal way (the game went final).
    func noteLiveActivityFinished(eventID: String, now: Date = Date()) {
        note(.liveActivityFinal, key: "liveActivity.\(eventID)", now: now)
    }

    /// The user's fantasy team won `week` in `leagueID` (see ``RatingsPolicy/isFantasyWin``).
    func noteFantasyWin(leagueID: String, week: Int, now: Date = Date()) {
        note(.fantasyWin, key: "fantasy.\(leagueID).\(week)", now: now)
        NotificationCenter.default.post(name: .ratingMomentDidOccur, object: nil)
    }

    /// Counts the distinct days the app was opened. A Mac app stays running for days, so
    /// its launch count barely moves; the engagement floor reads the larger of the two.
    func noteActiveDay(now: Date = Date()) {
        let day = RatingsPolicy.dayKey(now)
        guard defaults.string(forKey: Keys.lastActiveDay) != day else { return }
        defaults.set(day, forKey: Keys.lastActiveDay)
        defaults.set(defaults.integer(forKey: Keys.activeDays) + 1, forKey: Keys.activeDays)
    }

    /// Launches, or days the app was opened, whichever is more.
    func engagementCount(launches: Int) -> Int {
        max(launches, defaults.integer(forKey: Keys.activeDays))
    }

    /// The most recent unused win of a followed team in `games`.
    func recentFavoriteWinEventID(in games: [Game], favorites: Favorites, now: Date = Date()) -> String? {
        RatingsPolicy.favoriteWinEventID(in: games, follows: { favorites.contains($0, home: $1) },
                                         used: Set(usedMomentKeys), now: now)
    }

    /// The moment to ask at now, if any (read-only).
    func currentMoment(favoriteWinEventID: String?, now: Date = Date()) -> PendingRatingMoment? {
        RatingsPolicy.moment(favoriteWinEventID: favoriteWinEventID, pending: pendingMoment,
                             usedKeys: Set(usedMomentKeys), now: now)
    }

    // MARK: Asking

    /// When the system prompt was asked for. Seeds from the pre-3.9 last-ask date.
    var promptDates: [Date] {
        if let dates = defaults.array(forKey: Keys.promptDates) as? [Date] { return dates }
        if defaults.integer(forKey: Keys.legacyCount) > 0,
           let last = defaults.object(forKey: Keys.legacyLastDate) as? Date {
            return [last]
        }
        return []
    }

    /// The context for ``RatingsPolicy/decide(_:)``: what's stored plus the caller's
    /// view of the screen.
    func context(moment: PendingRatingMoment?, launches: Int, isActive: Bool, isCovered: Bool,
                 hasProblem: Bool, now: Date = Date()) -> RatingPromptContext {
        RatingPromptContext(now: now, engagement: engagementCount(launches: launches), promptDates: promptDates,
                            isActive: isActive, activeSince: activeSince, lastInterruption: lastInterruption,
                            isCovered: isCovered, hasProblem: hasProblem, moment: moment)
    }

    /// Call right before invoking `requestReview` for `moment`: never reuse the moment,
    /// clear what's pending, start the detail-days count again, record the ask and send
    /// `rating_prompt_requested`. (Apple decides whether the prompt really shows; in
    /// TestFlight it never does.)
    func recordPrompt(for moment: PendingRatingMoment, now: Date = Date()) {
        usedMomentKeys = usedMomentKeys + [moment.key]
        pendingMoment = nil
        defaults.removeObject(forKey: Keys.detailOpenDays)
        defaults.removeObject(forKey: Keys.legacyDetailOpenIDs)
        let dates = promptDates.filter { now.timeIntervalSince($0) < RatingsPolicy.promptWindow } + [now]
        defaults.set(Array(dates.suffix(10)), forKey: Keys.promptDates)
        MonetizationTelemetry.ratingPromptRequested(trigger: moment.kind.telemetryValue)
    }
}
