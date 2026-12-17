//
//  RatingsManager.swift
//  SportsCal
//
//  App Store rating-prompt gating. Replaces the old one-shot prompt that fired
//  unconditionally at launch #5 with an engagement-gated, throttled prompt. At
//  the app's small review count, moving from a handful of reviews to dozens
//  during a tentpole (the World Cup) compounds both ranking and conversion — but
//  only if we ask engaged users at a good moment and never nag.
//
//  The eligibility decision is a pure function (`RatingsPolicy`) so it's
//  unit-testable; the local XCTest host can't launch.
//

import Foundation
import SportsCalModel

/// Pure eligibility policy — no persistence, no UIKit.
enum RatingsPolicy {
    /// Don't ask brand-new users; let the habit form first.
    static let minLaunches = 5
    /// Apple hard-caps the system prompt at 3/365 days; mirror it so our own
    /// gate never wastes a precious prompt that iOS would silently swallow.
    static let maxPromptsPerYear = 3
    /// Space repeat asks far apart.
    static let minDaysBetweenPrompts: Double = 30

    static func eligible(
        launches: Int,
        hasPositiveSignal: Bool,
        promptCount: Int,
        lastPromptDate: Date?,
        now: Date
    ) -> Bool {
        guard hasPositiveSignal else { return false }
        guard launches >= minLaunches else { return false }
        guard promptCount < maxPromptsPerYear else { return false }
        if let last = lastPromptDate {
            let days = now.timeIntervalSince(last) / 86_400
            guard days >= minDaysBetweenPrompts else { return false }
        }
        return true
    }
}

// MARK: - Happy moments

/// A moment worth asking for a review at. Every ask still goes through the system
/// prompt (`requestReview`) — Apple forbids custom "enjoying the app?" pre-prompts —
/// and through ``RatingsPolicy/eligible(launches:hasPositiveSignal:promptCount:lastPromptDate:now:)``.
enum RatingMoment: String, Codable, Sendable {
    /// A team the user follows just won.
    case favoriteWin
    /// A Live Activity just ended the normal way: the game went final.
    case liveActivityFinal
    /// The user opened their 5th game detail since the last ask.
    case gameDetailMilestone
    /// The user's fantasy team won its week (or the league).
    case fantasyWin
}

/// A happy moment that happened somewhere the prompt can't go up right then (inside a
/// sheet, a pushed page), kept until the next chance to ask.
struct PendingRatingMoment: Codable, Equatable, Sendable {
    var kind: RatingMoment
    /// Unique per occurrence ("liveActivity.401…", "fantasy.espn.1.15"), so one game
    /// or one week never asks twice.
    var key: String
    var date: Date
}

extension RatingsPolicy {
    /// Distinct game details opened since the last ask that make a moment.
    static let detailOpensForMoment = 5
    /// How long a pending moment stays happy: a win the user comes back to the next
    /// morning still lands; one from last week doesn't.
    static let momentLifetime: TimeInterval = 36 * 3600

    /// The moment to ask at now, if any: a favorite's win first (the strongest), else a
    /// pending moment that's still fresh and hasn't been used.
    static func moment(favoriteWinEventID: String?, pending: PendingRatingMoment?,
                       usedKeys: Set<String>, now: Date) -> PendingRatingMoment? {
        if let favoriteWinEventID {
            return PendingRatingMoment(kind: .favoriteWin, key: "win.\(favoriteWinEventID)", date: now)
        }
        guard let pending, !usedKeys.contains(pending.key),
              now >= pending.date.addingTimeInterval(-60),
              now.timeIntervalSince(pending.date) <= momentLifetime else { return nil }
        return pending
    }

    /// A Live Activity that ended by itself (`ActivityState.ended`; one the user swiped
    /// away or stopped is `.dismissed` and gone), with a state that isn't pre-game.
    static func isNormalLiveActivityEnd(isEnded: Bool, status: String?) -> Bool {
        isEnded && !Game.isNotStarted(status: status)
    }

    /// The 5th, 6th, … distinct game detail since the last ask. Keeps counting past 5,
    /// so a user who wasn't eligible yet at the 5th gets another chance at the next one.
    static func isGameDetailMoment(distinctOpensSinceLastAsk count: Int) -> Bool {
        count >= detailOpensForMoment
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
}

extension Notification.Name {
    /// A happy moment just happened (a 5th game detail, a fantasy win); ContentView
    /// asks for a review if nothing's in the way.
    static let ratingMomentDidOccur = Notification.Name("ratingMomentDidOccur")
}

@Observable
final class RatingsManager {
    static let shared = RatingsManager()

    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {}

    private enum Keys {
        static let count = "reviewPromptCount"
        static let year = "reviewPromptYear"
        static let lastDate = "lastReviewPromptDate"
        static let lastWinEventID = "lastCelebratedWinEventID"
        static let pendingMoment = "pendingRatingMoment"
        static let usedMomentKeys = "usedRatingMomentKeys"
        static let detailOpenIDs = "ratingDetailOpenIDs"
        static let activeDays = "ratingActiveDays"
        static let lastActiveDay = "ratingLastActiveDay"
    }

    /// How recent a finished game must be to count as a "happy moment". A win
    /// the user opens the app to see the morning after still lands; a week-old
    /// result doesn't.
    private static let winRecencyWindow: TimeInterval = 36 * 3600

    /// The strongest "happy moment" signal: a team the user follows just won a
    /// game. Returns that game's `idEvent` so the caller can mark it used after
    /// actually prompting (`markWinCelebrated`) — never reusing the same win.
    /// Read-only. Team sports only (individual sports carry no home/away W/L).
    func recentFavoriteWinEventID(in games: [Game], favorites: Favorites, now: Date = Date()) -> String? {
        let alreadyUsed = defaults.string(forKey: Keys.lastWinEventID)
        for game in games {
            guard let eventID = game.idEvent, eventID != alreadyUsed else { continue }
            guard game.isCompleted == true, !game.isIndividualSport else { continue }
            guard let date = game.standardDate,
                  now >= date, now.timeIntervalSince(date) <= Self.winRecencyWindow else { continue }
            guard let home = Int(game.intHomeScore ?? ""),
                  let away = Int(game.intAwayScore ?? "") else { continue }
            if favorites.containsHome(game.strHomeTeam), home > away { return eventID }
            if favorites.containsAway(game.strAwayTeam), away > home { return eventID }
        }
        return nil
    }

    /// Record that we've used this win to ask for a review, so the same game
    /// can't trigger another prompt. Call only after the prompt is actually shown.
    func markWinCelebrated(_ eventID: String) {
        defaults.set(eventID, forKey: Keys.lastWinEventID)
    }

    // MARK: Happy moments

    /// Keys of moments already asked at (newest last, capped), so none repeats.
    private var usedMomentKeys: [String] {
        get { defaults.stringArray(forKey: Keys.usedMomentKeys) ?? [] }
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

    /// Records a moment for the next chance to ask; a used key is ignored. With `notify`,
    /// ContentView is told so it can ask right away when nothing's in the way.
    private func note(_ kind: RatingMoment, key: String, now: Date, notify: Bool) {
        guard !usedMomentKeys.contains(key), pendingMoment?.key != key else { return }
        pendingMoment = PendingRatingMoment(kind: kind, key: key, date: now)
        if notify {
            NotificationCenter.default.post(name: .ratingMomentDidOccur, object: nil)
        }
    }

    /// A game detail opened. The 5th distinct game since the last ask is a moment.
    func noteGameDetailOpened(eventID: String?, now: Date = Date()) {
        guard let eventID else { return }
        var ids = defaults.stringArray(forKey: Keys.detailOpenIDs) ?? []
        guard !ids.contains(eventID) else { return }
        ids.append(eventID)
        defaults.set(Array(ids.suffix(20)), forKey: Keys.detailOpenIDs)
        if RatingsPolicy.isGameDetailMoment(distinctOpensSinceLastAsk: ids.count) {
            note(.gameDetailMilestone, key: "detail.\(eventID)", now: now, notify: true)
        }
    }

    /// A Live Activity for `eventID` ended the normal way (the game went final).
    func noteLiveActivityFinished(eventID: String, now: Date = Date()) {
        note(.liveActivityFinal, key: "liveActivity.\(eventID)", now: now, notify: false)
    }

    /// The user's fantasy team won `week` in `leagueID` (see ``RatingsPolicy/isFantasyWin``).
    func noteFantasyWin(leagueID: String, week: Int, now: Date = Date()) {
        note(.fantasyWin, key: "fantasy.\(leagueID).\(week)", now: now, notify: true)
    }

    /// Counts the distinct days the app was opened. A Mac app stays running for days, so
    /// its launch count barely moves; the launch floor reads the larger of the two.
    func noteActiveDay(now: Date = Date()) {
        let day = Self.dayKey(now)
        guard defaults.string(forKey: Keys.lastActiveDay) != day else { return }
        defaults.set(day, forKey: Keys.lastActiveDay)
        defaults.set(defaults.integer(forKey: Keys.activeDays) + 1, forKey: Keys.activeDays)
    }

    /// Launches, or days the app was opened, whichever is more.
    func engagementCount(launches: Int) -> Int {
        max(launches, defaults.integer(forKey: Keys.activeDays))
    }

    private static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// The moment to ask at now, if any (read-only).
    func currentMoment(favoriteWinEventID: String?, now: Date = Date()) -> PendingRatingMoment? {
        RatingsPolicy.moment(favoriteWinEventID: favoriteWinEventID, pending: pendingMoment,
                             usedKeys: Set(usedMomentKeys), now: now)
    }

    /// After the prompt actually went up for `moment`: never reuse it, clear what's
    /// pending and start the game-detail count again.
    func markMomentUsed(_ moment: PendingRatingMoment) {
        usedMomentKeys = usedMomentKeys + [moment.key]
        pendingMoment = nil
        defaults.removeObject(forKey: Keys.detailOpenIDs)
        if moment.kind == .favoriteWin, moment.key.hasPrefix("win.") {
            markWinCelebrated(String(moment.key.dropFirst(4)))
        }
    }

    /// Decide whether to invoke the SwiftUI `requestReview` action now. The
    /// `hasPositiveSignal` flag is the "engaged user / happy moment" gate: a
    /// ``RatingMoment`` or an engaged follower. On a `true` return this records
    /// the prompt (count + timestamp) and emits `rating_prompt_shown` telemetry,
    /// so the caller must actually show the prompt.
    func shouldRequestReview(launches: Int, hasPositiveSignal: Bool, now: Date = Date()) -> Bool {
        // Reset the per-year counter when the calendar year rolls over (an
        // approximation of Apple's rolling 365-day window — simpler, and erring
        // toward asking slightly less).
        let year = Calendar.current.component(.year, from: now)
        if defaults.integer(forKey: Keys.year) != year {
            defaults.set(year, forKey: Keys.year)
            defaults.set(0, forKey: Keys.count)
        }

        let count = defaults.integer(forKey: Keys.count)
        let last = defaults.object(forKey: Keys.lastDate) as? Date
        guard RatingsPolicy.eligible(
            launches: launches,
            hasPositiveSignal: hasPositiveSignal,
            promptCount: count,
            lastPromptDate: last,
            now: now
        ) else {
            return false
        }

        defaults.set(count + 1, forKey: Keys.count)
        defaults.set(now, forKey: Keys.lastDate)
        MonetizationTelemetry.ratingPromptShown()
        return true
    }
}
