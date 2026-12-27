//
//  WatchComplicationLogicTests.swift
//  SportsCalWatch Watch AppTests
//
//  Phase, game picking, timeline transitions, relevance scores, Smart Stack windows
//  and deep links behind the complications.
//

import Foundation
import Testing
@testable import SportsCalWatch_Watch_App
import SportsCalModel

struct WatchComplicationLogicTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func game(
        id: String = "1",
        home: String = "Los Angeles Lakers",
        away: String = "Boston Celtics",
        league: Leagues = .nba,
        kickoffIn hours: Double,
        homeScore: String? = nil,
        awayScore: String? = nil,
        status: String? = nil,
        completed: Bool? = false
    ) -> Game {
        let kickoff = now.addingTimeInterval(hours * 3600)
        return Game(idEvent: id, idLeague: String(league.rawValue), strHomeTeam: home, strAwayTeam: away,
                    intHomeScore: homeScore, intAwayScore: awayScore, strStatus: status,
                    strTimestamp: kickoff.ISO8601Format(), isCompleted: completed, isoDate: kickoff)
    }

    // MARK: Phase

    @Test func upcomingBeforeKickoff() {
        #expect(WatchComplicationLogic.phase(of: game(kickoffIn: 1), at: now) == .upcoming)
    }

    @Test func likelyLiveAfterKickoffWithoutData() {
        #expect(WatchComplicationLogic.phase(of: game(kickoffIn: -0.5), at: now) == .likelyLive)
    }

    @Test func liveWithStatusAndScores() {
        let live = game(kickoffIn: -1, homeScore: "50", awayScore: "48", status: "in")
        #expect(WatchComplicationLogic.phase(of: live, at: now) == .live)
    }

    @Test func finalWhenCompletedOrFinalStatus() {
        #expect(WatchComplicationLogic.phase(of: game(kickoffIn: -3, homeScore: "1", awayScore: "0", completed: true), at: now) == .final)
        #expect(WatchComplicationLogic.phase(of: game(kickoffIn: -3, homeScore: "1", awayScore: "0", status: "FT"), at: now) == .final)
        #expect(WatchComplicationLogic.phase(of: game(kickoffIn: -3, homeScore: "1", awayScore: "0", status: "Final/OT"), at: now) == .final)
    }

    @Test func staleLiveScorePastNormalEndIsFinal() {
        // NBA typical length is 2.5h; a "live" score 4h after tip is stale.
        let stale = game(kickoffIn: -4, homeScore: "100", awayScore: "99", status: "Q4")
        #expect(WatchComplicationLogic.phase(of: stale, at: now) == .final)
    }

    @Test func postponedIsNotLive() {
        let postponed = game(kickoffIn: -0.5, homeScore: "0", awayScore: "0", status: "PST")
        #expect(!WatchComplicationLogic.hasLiveData(postponed))
    }

    // MARK: Picking

    @Test func picksInProgressOverUpcoming() {
        let games = [game(id: "next", kickoffIn: 20), game(id: "now", kickoffIn: -0.5)]
        #expect(WatchComplicationLogic.pick(games, at: now)?.game.idEvent == "now")
    }

    @Test func picksSoonestUpcoming() {
        let games = [game(id: "later", kickoffIn: 48), game(id: "soon", kickoffIn: 20)]
        let pick = WatchComplicationLogic.pick(games, at: now)
        #expect(pick?.game.idEvent == "soon")
        #expect(pick?.phase == .upcoming)
    }

    @Test func fallsBackToTodaysResult() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // now is 08:00 UTC; a game that started at 03:00 UTC is today's result.
        let result = game(id: "done", kickoffIn: -5, homeScore: "1", awayScore: "2", completed: true)
        let pick = WatchComplicationLogic.pick([result], at: now, calendar: calendar)
        #expect(pick?.game.idEvent == "done")
        #expect(pick?.phase == .final)
    }

    @Test func nothingWithoutGames() {
        #expect(WatchComplicationLogic.pick([], at: now) == nil)
    }

    @Test func involvesMatchesEitherSideButNotIndividualSports() {
        let refers: (String) -> Bool = { $0 == "Boston Celtics" }
        #expect(WatchComplicationLogic.involves(game(kickoffIn: 1), refersTo: refers))
        let golf = game(home: "The Masters", away: "Boston Celtics", league: .pga, kickoffIn: 1)
        #expect(!WatchComplicationLogic.involves(golf, refersTo: refers))
    }

    // MARK: Timeline & relevance

    @Test func transitionsCoverPreGameKickoffAndEnd() {
        let upcoming = game(kickoffIn: 2)
        let kickoff = now.addingTimeInterval(2 * 3600)
        let dates = WatchComplicationLogic.transitionDates(for: [upcoming], after: now)
        #expect(dates.contains(kickoff.addingTimeInterval(-WatchComplicationLogic.preGameLead)))
        #expect(dates.contains(kickoff))
        #expect(dates.contains(kickoff.addingTimeInterval(SportType.basketball.typicalGameLength)))
        #expect(dates == dates.sorted())
        #expect(dates.allSatisfy { $0 > now })
    }

    @Test func transitionsStayInsideLookahead() {
        let farAway = game(kickoffIn: 72)
        #expect(WatchComplicationLogic.transitionDates(for: [farAway], after: now).isEmpty)
    }

    @Test func relevanceRanksLiveAboveSoonAboveLater() {
        let live = game(kickoffIn: -1, homeScore: "1", awayScore: "1", status: "in")
        let soon = game(kickoffIn: 0.5)
        let tonight = game(kickoffIn: 2)
        let nextWeek = game(kickoffIn: 24 * 6)
        let liveScore = WatchComplicationLogic.relevance(for: live, phase: .live, at: now)
        let soonScore = WatchComplicationLogic.relevance(for: soon, phase: .upcoming, at: now)
        let tonightScore = WatchComplicationLogic.relevance(for: tonight, phase: .upcoming, at: now)
        let laterScore = WatchComplicationLogic.relevance(for: nextWeek, phase: .upcoming, at: now)
        #expect(liveScore.score > soonScore.score)
        #expect(soonScore.score > tonightScore.score)
        #expect(tonightScore.score > laterScore.score)
        // Live relevance lasts until the game's normal end.
        #expect(abs(liveScore.duration - (SportType.basketball.typicalGameLength - 3600)) < 1)
        #expect(WatchComplicationLogic.relevance(for: nil, phase: nil, at: now).score == 0)
    }

    // MARK: Smart Stack

    @Test func smartStackWindowRunsFromPreGameToJustAfterEnd() throws {
        let upcoming = game(kickoffIn: 3)
        let interval = try #require(WatchComplicationLogic.smartStackInterval(for: upcoming, now: now))
        let kickoff = now.addingTimeInterval(3 * 3600)
        #expect(interval.start == kickoff.addingTimeInterval(-WatchComplicationLogic.preGameLead))
        #expect(interval.end == kickoff.addingTimeInterval(SportType.basketball.typicalGameLength + WatchComplicationLogic.postGameTail))
    }

    @Test func smartStackSkipsFinishedGames() {
        let done = game(kickoffIn: -1, homeScore: "1", awayScore: "0", completed: true)
        #expect(WatchComplicationLogic.smartStackInterval(for: done, now: now) == nil)
    }

    @Test func smartStackGamesAreFavoritesSoonestFirstAndCapped() {
        let games = (0..<10).map { game(id: "g\($0)", away: $0 % 2 == 0 ? "Boston Celtics" : "Miami Heat", kickoffIn: Double(10 - $0)) }
        let picked = WatchComplicationLogic.smartStackGames(games, isFavorite: { $0.strAwayTeam == "Boston Celtics" }, now: now, limit: 3)
        #expect(picked.count == 3)
        #expect(picked.allSatisfy { $0.strAwayTeam == "Boston Celtics" })
        #expect(picked.map(\.idEvent) == ["g8", "g6", "g4"])
    }

    @Test func smartStackIgnoresGamesBeyondWindow() {
        let far = game(kickoffIn: 60)
        #expect(WatchComplicationLogic.smartStackGames([far], isFavorite: { _ in true }, now: now).isEmpty)
    }

    // MARK: Deep links

    @Test func deepLinkRoundTripsToTheSameGame() throws {
        let target = game(id: "401", kickoffIn: 1)
        let url = try #require(WatchDeepLink.url(for: target))
        #expect(url.scheme == "scoreline")
        #expect(url.host == "game")
        let parsed = try #require(WatchDeepLink.target(from: url))
        #expect(parsed.id == "401")
        #expect(WatchDeepLink.game(for: parsed, live: [], schedule: [game(id: "other", kickoffIn: 5), target])?.idEvent == "401")
    }

    @Test func deepLinkFindsGameUnderItsOtherIDByFixture() throws {
        let scheduled = game(id: "tsdb-1", kickoffIn: 1)
        let url = try #require(WatchDeepLink.url(for: game(id: "espn-9", kickoffIn: 1)))
        let parsed = try #require(WatchDeepLink.target(from: url))
        #expect(WatchDeepLink.game(for: parsed, live: [], schedule: [scheduled], now: now)?.idEvent == "tsdb-1")
    }

    @Test func deepLinkWorksForGamesWithoutAnEventID() throws {
        let kickoff = now.addingTimeInterval(3600)
        let noID = Game(idLeague: "4387", strHomeTeam: "Los Angeles Lakers", strAwayTeam: "Boston Celtics",
                        strTimestamp: kickoff.ISO8601Format(), isoDate: kickoff)
        let url = try #require(WatchDeepLink.url(for: noID))
        let parsed = try #require(WatchDeepLink.target(from: url))
        #expect(WatchDeepLink.game(for: parsed, live: [], schedule: [noID], now: now) != nil)
    }

    @Test func otherLinksAreIgnored() throws {
        #expect(WatchDeepLink.target(from: try #require(URL(string: "scoreline://fantasy"))) == nil)
    }

    // MARK: Pro

    @Test func proStatusReadsTheSyncedKey() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: WatchProStatus.isProKey)
        defer { defaults.set(previous, forKey: WatchProStatus.isProKey) }
        defaults.set(true, forKey: WatchProStatus.isProKey)
        #expect(WatchProStatus.isPro(in: defaults))
    }
}
