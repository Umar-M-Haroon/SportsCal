//
//  WatchDataLayerTests.swift
//  SportsCalWatch Watch AppTests
//
//  Background refresh scheduling, complication change detection, score-alert
//  dedupe against the iPhone, and the complication deep link.
//

import Foundation
import Testing
@testable import SportsCalWatch_Watch_App
import SportsCalModel

@MainActor
struct WatchDataLayerTests {
    private let now = Date(timeIntervalSince1970: 1_798_308_000)

    private func game(
        _ id: String,
        league: Leagues = .nba,
        home: String = "Lakers",
        away: String = "Celtics",
        homeScore: String? = nil,
        awayScore: String? = nil,
        status: String? = "NS",
        progress: String? = nil,
        start: Date,
        homeID: String? = nil
    ) -> Game {
        Game(
            idEvent: id,
            idLeague: String(league.rawValue),
            idHomeTeam: homeID,
            strHomeTeam: home,
            strAwayTeam: away,
            intHomeScore: homeScore,
            intAwayScore: awayScore,
            strStatus: status,
            strProgress: progress,
            strTimestamp: ISO8601DateFormatter().string(from: start),
            isoDate: start
        )
    }

    private func live(_ id: String, league: Leagues = .nba, home: String = "Lakers", away: String = "Celtics",
                      _ homeScore: String = "1", _ awayScore: String = "0") -> Game {
        game(id, league: league, home: home, away: away, homeScore: homeScore, awayScore: awayScore,
             status: "in", progress: "Q2", start: now.addingTimeInterval(-1800))
    }

    // MARK: - Refresh policy

    @Test func favoriteLiveRefreshesEveryFifteenMinutes() {
        let decision = WatchRefreshPolicy.next(now: now, games: [live("1")], isFavorite: { $0.strHomeTeam == "Lakers" })
        #expect(decision.reason == .favoriteLive)
        #expect(decision.date == now.addingTimeInterval(15 * 60))
    }

    @Test func otherLiveGamesRefreshHalfHourly() {
        let decision = WatchRefreshPolicy.next(now: now, games: [live("1")], isFavorite: { _ in false })
        #expect(decision.reason == .live)
        #expect(decision.date == now.addingTimeInterval(30 * 60))
    }

    @Test func favoriteKickoffSoonWakesJustAfterKickoffButNotBeforeTheFloor() {
        let soon = game("2", start: now.addingTimeInterval(40 * 60))
        let decision = WatchRefreshPolicy.next(now: now, games: [soon], isFavorite: { _ in true })
        #expect(decision.reason == .favoriteStartingSoon)
        #expect(decision.date == now.addingTimeInterval(42 * 60))

        let verySoon = game("3", start: now.addingTimeInterval(5 * 60))
        let floored = WatchRefreshPolicy.next(now: now, games: [verySoon], isFavorite: { _ in true })
        #expect(floored.date == now.addingTimeInterval(15 * 60), "never sooner than the watchOS budget allows")
    }

    @Test func quietDaysSleepUpToThreeHours() {
        let none = WatchRefreshPolicy.next(now: now, games: [], isFavorite: { _ in false })
        #expect(none.reason == .quiet)
        #expect(none.date == now.addingTimeInterval(3 * 3600))

        let tonight = game("4", start: now.addingTimeInterval(2 * 3600))
        let upcoming = WatchRefreshPolicy.next(now: now, games: [tonight], isFavorite: { _ in false })
        #expect(upcoming.date == now.addingTimeInterval(2 * 3600 - 15 * 60))
    }

    @Test func failuresBackOffButRetryWithinAnHour() {
        let first = WatchRefreshPolicy.next(now: now, games: [live("1")], isFavorite: { _ in true }, consecutiveFailures: 1)
        #expect(first.reason == .retry)
        #expect(first.date == now.addingTimeInterval(15 * 60))
        let many = WatchRefreshPolicy.next(now: now, games: [], isFavorite: { _ in true }, consecutiveFailures: 9)
        #expect(many.date == now.addingTimeInterval(3600))
    }

    // MARK: - Complication change detection

    @Test func displayChangeIgnoresOrderButSeesScoresAndStatus() {
        let a = live("1"), b = game("2", start: now)
        #expect(!WatchDataStore.displayChanged(old: [a, b], new: [b, a]))
        #expect(WatchDataStore.displayChanged(old: [a], new: [live("1", "2", "0")]))
        #expect(WatchDataStore.displayChanged(old: [b], new: [game("2", status: "in", start: now)]))
        #expect(WatchDataStore.displayChanged(old: [a], new: [a, b]))
    }

    // MARK: - Score alerts

    private let pro = PhoneAlertCoverage(known: true, scoreAlertsEntitled: true,
                                         liveActivitiesAlertFavorites: false, soccerGoalTeamIDs: ["133604"])

    @Test func scoreChangesComparePerEvent() {
        let before = [live("1", "1", "0"), live("2", "0", "0")]
        let after = [live("1", "2", "0"), live("2", "0", "0"), live("3", "5", "5")]
        #expect(WatchScoreAlertPolicy.scoreChanges(old: before, new: after).compactMap(\.idEvent) == ["1"])
    }

    @Test func alertsOnlyForFollowedScoringSportsThePhoneDoesNotCover() {
        let hockey = live("h", league: .nhl, home: "Kings", away: "Ducks")
        #expect(WatchScoreAlertPolicy.shouldNotify(hockey, isFavorite: true, coverage: pro))
        #expect(!WatchScoreAlertPolicy.shouldNotify(hockey, isFavorite: false, coverage: pro), "favorites only")
        #expect(!WatchScoreAlertPolicy.shouldNotify(live("b"), isFavorite: true, coverage: pro),
                "basketball never alerts per basket, like the phone's Live Activities")
    }

    @Test func phoneCoverageSuppressesDuplicates() {
        let hockey = live("h", league: .nhl, home: "Kings", away: "Ducks")
        var laCovered = pro
        laCovered.liveActivitiesAlertFavorites = true
        #expect(!WatchScoreAlertPolicy.shouldNotify(hockey, isFavorite: true, coverage: laCovered))

        let arsenal = game("s", league: .English_Premier_League, home: "Arsenal", away: "Chelsea", homeScore: "1", awayScore: "0",
                           status: "in", start: now, homeID: "133604")
        #expect(!WatchScoreAlertPolicy.shouldNotify(arsenal, isFavorite: true, coverage: pro),
                "the server already pushes this team's goals to the phone")

        #expect(!WatchScoreAlertPolicy.shouldNotify(hockey, isFavorite: true, coverage: .unknown),
                "no word from the phone: stay quiet")
        var free = pro
        free.scoreAlertsEntitled = false
        #expect(!WatchScoreAlertPolicy.shouldNotify(hockey, isFavorite: true, coverage: free), "Pro perk")
    }

    @Test func coverageLoadsFromSyncedDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "WatchDataLayerTests.\(UUID().uuidString)"))
        #expect(PhoneAlertCoverage.load(from: defaults) == .unknown)
        defaults.set(true, forKey: PhoneAlertCoverage.entitledKey)
        defaults.set(false, forKey: PhoneAlertCoverage.liveActivitiesKey)
        defaults.set(["1"], forKey: PhoneAlertCoverage.soccerTeamsKey)
        let loaded = PhoneAlertCoverage.load(from: defaults)
        #expect(loaded.known && loaded.scoreAlertsEntitled && !loaded.liveActivitiesAlertFavorites)
        #expect(loaded.soccerGoalTeamIDs == ["1"])
        #expect(loaded.watchMayAlert)
    }

    // MARK: - Telemetry deep link

    @Test func complicationGameLinksCountAsTaps() throws {
        let link = try #require(WatchDeepLink.url(for: game("42", start: now)))
        #expect(WatchTelemetry.complicationFamily(from: link) == "unknown")
        var components = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "family", value: "corner")]
        #expect(WatchTelemetry.complicationFamily(from: try #require(components.url)) == "corner")
        #expect(WatchTelemetry.complicationFamily(from: URL(string: "https://example.com")!) == nil)
    }
}

/// The team picker's request: the sport being picked, whatever the saved preferences say.
struct WatchTeamPickerQueryTests {
    private func items(_ sports: [SportType], everyCompetition: Bool) -> [String: String] {
        let list = NetworkHandler.widgetScheduleQueryItems(sports: sports, limit: 200, favorites: [],
                                                           everyCompetition: everyCompetition)
        return Dictionary(list.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    @Test func footballAsksForNFLAndCollegeBeforeSetUpSavesAnything() {
        let query = items([.nfl], everyCompetition: true)
        #expect(query["nfl"] == nil)       // `nfl=0` empties the list
        #expect(query["cfb"] == "1")
        #expect(query["cfbSel"] == CollegeFootballSelection.allFBS.rawValue)
        #expect(query["sports"] == "nfl")
    }

    @Test func cricketAndRacingOptInsGoWithTheirSport() {
        #expect(items([.cricket], everyCompetition: true)["cricket"] == "1")
        #expect(items([.racing], everyCompetition: true)["motorsport"] == "1")
        let basketball = items([.basketball], everyCompetition: true)
        #expect(basketball["cfb"] == nil && basketball["cricket"] == nil && basketball["motorsport"] == nil)
    }
}

@MainActor
struct WatchIsLiveTests {
    private func game(status: String?, completed: Bool? = false) -> Game {
        Game(idEvent: "1", idLeague: "4387", strHomeTeam: "Lakers", strAwayTeam: "Celtics",
             intHomeScore: "100", intAwayScore: "98", strStatus: status, isCompleted: completed, isoDate: Date())
    }

    @Test func espnFinalsAreNotLive() {
        #expect(!WatchGameLogic.isLive(game(status: "post")))
        #expect(!WatchGameLogic.isLive(game(status: "pre")))
        #expect(!WatchGameLogic.isLive(game(status: "in", completed: true)))
        #expect(!WatchGameLogic.isLive(game(status: "Final")))
        #expect(WatchGameLogic.isLive(game(status: "in")))
        #expect(WatchGameLogic.isLive(game(status: "2H")))
    }

    @Test func finishedGamesDoNotKeepTheLiveRefreshCadence() {
        let decision = WatchRefreshPolicy.next(now: Date(), games: [game(status: "post")], isFavorite: { _ in true })
        #expect(decision.reason != .favoriteLive)
    }
}
