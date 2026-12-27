//
//  WatchLiveLogicTests.swift
//  SportsCalWatch Watch AppTests
//
//  Play-feed trimming, situation text and Pro gating behind the live screen.
//

import Foundation
import Testing
@testable import SportsCalWatch_Watch_App
import SportsCalModel

struct WatchLiveLogicTests {

    private func game(league: Leagues = .nba, situation: GameSituation? = nil) -> Game {
        Game(idEvent: "1", idLeague: String(league.rawValue), strHomeTeam: "Celtics", strAwayTeam: "Lakers",
             intHomeScore: "10", intAwayScore: "12", strStatus: "in", strProgress: "Q2 4:00",
             isoDate: Date(), situation: situation)
    }

    private func play(_ id: String, _ text: String?, scoring: Bool = false, away: Int? = nil, home: Int? = nil,
                      period: Int = 2, half: String? = nil, summary: String? = nil, clock: String? = "4:00") -> Play {
        Play(id: id, text: text, scoringPlay: scoring, awayScore: away, homeScore: home,
             clock: .init(displayValue: clock), period: .init(number: period, type: half), summaryType: summary)
    }

    // MARK: - Feed

    @Test func recentIsNewestFirstAndCapped() {
        let plays = (0..<30).map { play("p\($0)", "Play \($0)") }
        let feed = WatchPlayFeed.recent(plays, game: game(), limit: 5)
        #expect(feed.map(\.text) == ["Play 29", "Play 28", "Play 27", "Play 26", "Play 25"])
    }

    @Test func recentDropsBlankRowsAndRepeatedIDs() {
        let plays = [play("a", "First"), play("b", "  "), play("c", nil), play("a", "First again"), play("d", "Last")]
        let feed = WatchPlayFeed.recent(plays, game: game())
        #expect(feed.map(\.id) == ["d", "a"])
    }

    @Test func zeroLimitIsEmpty() {
        #expect(WatchPlayFeed.recent([play("a", "A")], game: game(), limit: 0).isEmpty)
    }

    @Test func scoringPlayCarriesScoreInDisplayOrder() {
        let nba = WatchPlayFeed.recent([play("a", "Three", scoring: true, away: 15, home: 10)], game: game())
        #expect(nba.first?.kind == .score)
        #expect(nba.first?.score == "15-10") // away first

        let soccer = WatchPlayFeed.recent([play("a", "Goal", scoring: true, away: 0, home: 1)],
                                          game: game(league: .English_Premier_League))
        #expect(soccer.first?.score == "1-0") // home first
    }

    @Test func baseballKeepsResultsOnly() {
        let plays = [
            play("1", "Ball 1", summary: "P"),
            play("2", "Judge homered to left", scoring: true, away: 1, home: 0, period: 3, half: "Top", summary: "S"),
            play("3", "Strike 1", summary: "P"),
            play("4", "Soto grounded out", period: 3, half: "Bottom", summary: "N"),
        ]
        let feed = WatchPlayFeed.recent(plays, game: game(league: .mlb))
        #expect(feed.map(\.id) == ["4", "2"])
        #expect(feed.first?.time == "▼3")
        #expect(feed.last?.time == "▲3")
    }

    @Test func keyEventsAreScoringOnly() {
        let plays = [play("a", "Miss"), play("b", "Dunk", scoring: true, away: 2, home: 0), play("c", "Rebound")]
        #expect(WatchPlayFeed.keyEvents(plays, game: game()).map(\.id) == ["b"])
    }

    @Test func timeLabelCombinesPeriodAndClock() {
        let item = WatchPlayFeed.recent([play("a", "Shot", period: 4, clock: "2:14")], game: game()).first
        #expect(item?.time?.hasSuffix("2:14") == true)
        #expect(item?.time != "2:14") // the period is there too
    }

    @Test func soccerEventsNewestFirstWithCards() {
        let incidents = [
            MatchIncident(kind: .goal, clock: "12'", athlete: "Saka", side: .home),
            MatchIncident(kind: .redCard, clock: "40'", athlete: "Walker", side: .away),
            MatchIncident(kind: .penaltyGoal, clock: "67'", athlete: "Ødegaard", side: .home),
        ]
        let feed = WatchPlayFeed.soccerEvents(incidents)
        #expect(feed.map(\.text) == ["Ødegaard (P)", "Walker", "Saka"])
        #expect(feed[1].kind == .card)
        #expect(feed[1].isRed == true)
        #expect(feed[0].side == .home)
    }

    @Test func lastPlayPrefersFeedThenScoreboard() {
        var g = game()
        let feed = [WatchFeedItem(id: "x", kind: .play, text: "Fresh play")]
        #expect(WatchPlayFeed.lastPlay(game: g, feed: feed) == "Fresh play")
        g = Game(idEvent: "1", strHomeTeam: "A", strAwayTeam: "B", lastPlay: " Board play ", isoDate: nil)
        #expect(WatchPlayFeed.lastPlay(game: g, feed: []) == "Board play")
        #expect(WatchPlayFeed.lastPlay(game: game(), feed: []) == nil)
    }

    @Test func finishedGamesAreNotLive() {
        let post = Game(idEvent: "1", strHomeTeam: "A", strAwayTeam: "B", intHomeScore: "1", intAwayScore: "0",
                        strStatus: "post", strProgress: "Final/OT", isCompleted: true, isoDate: nil)
        #expect(!WatchLivePhase.isLive(post))
        #expect(WatchLivePhase.isLive(game()))
    }

    // MARK: - Situation

    @Test func baseballCountAndOuts() {
        let s = GameSituation(balls: 2, strikes: 1, outs: 1)
        #expect(WatchSituationText.baseball(s) == "2-1 · 1 out")
        #expect(WatchSituationText.baseball(GameSituation(outs: 2)) == "2 outs")
        #expect(WatchSituationText.baseball(GameSituation(period: 3)) == nil)
    }

    @Test func footballDownAndDistance() {
        let s = GameSituation(down: 3, distance: 4, downDistanceText: "3rd & 4 at KC 12", possession: .away)
        #expect(WatchSituationText.football(s) == "3rd & 4 at KC 12")
        #expect(WatchSituationText.football(nil) == nil)
    }

    @Test func hockeyPowerPlay() {
        var s = GameSituation()
        s.homeSkaters = 5
        s.awaySkaters = 4
        let text = WatchSituationText.hockey(s, sides: (home: "VGK", away: "EDM"))
        #expect(text?.hasPrefix("VGK power play") == true)
        #expect(text?.contains("5-on-4") == true)
        s.awaySkaters = 5
        #expect(WatchSituationText.hockey(s, sides: (home: "VGK", away: "EDM")) == nil)
    }

    @Test func basketballRunNeedsSixPoints() {
        var s = GameSituation()
        s.runSide = .away
        s.runPoints = 9
        #expect(WatchSituationText.basketball(s, sides: (home: "BOS", away: "LAL"), league: .nba) == "LAL on a 9-0 run")
        s.runPoints = 4
        #expect(WatchSituationText.basketball(s, sides: (home: "BOS", away: "LAL"), league: .nba) == nil)
    }

    @Test func possessionBySport() {
        #expect(WatchSituationText.possession(for: game(league: .nfl, situation: GameSituation(possession: .home))) == .home)
        #expect(WatchSituationText.possession(for: game(league: .mlb, situation: GameSituation(inningHalf: .top))) == .away)
        #expect(WatchSituationText.possession(for: game(league: .nhl, situation: GameSituation(possession: .home))) == nil)
    }

    @Test func winProbabilityNamesTheFavourite() {
        let g = game(situation: GameSituation(homeWinProbability: 0.38))
        #expect(WatchSituationText.winProbability(for: g, sides: (home: "BOS", away: "LAL")) == "LAL 62%")
        let even = game(situation: GameSituation(homeWinProbability: 0.5))
        #expect(WatchSituationText.winProbability(for: even, sides: (home: "BOS", away: "LAL")) == nil)
    }

    // MARK: - Pro gating

    @Test func freeUsersAlwaysGetScorebug() {
        for layout in WatchLiveLayout.allCases {
            #expect(WatchLiveLayout.effective(stored: layout.rawValue, isPro: false) == .scorebug)
        }
    }

    @Test func proUsersGetTheirChoice() {
        for layout in WatchLiveLayout.allCases {
            #expect(WatchLiveLayout.effective(stored: layout.rawValue, isPro: true) == layout)
        }
    }

    @Test func unknownOrMissingLayoutFallsBack() {
        #expect(WatchLiveLayout.effective(stored: nil, isPro: true) == .scorebug)
        #expect(WatchLiveLayout.effective(stored: "hologram", isPro: true) == .scorebug)
    }

    @Test func gateRules() {
        #expect(WatchProGate.canUse(.scorebug, isPro: false))
        #expect(!WatchProGate.canUse(.minimal, isPro: false))
        #expect(WatchProGate.showsUpsell(isPro: false))
        #expect(!WatchProGate.showsUpsell(isPro: true))
        #expect(WatchProGate.appliesAccent(isPro: true, accentHex: 0xD0263E))
        #expect(!WatchProGate.appliesAccent(isPro: false, accentHex: 0xD0263E))
        #expect(!WatchProGate.appliesAccent(isPro: true, accentHex: nil))
    }

    // MARK: - WatchProStatus storage

    @Test func proStatusRoundTrips() throws {
        let suite = "watch-pro-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(defaults.bool(forKey: WatchProStatus.isProKey) == false)
        WatchProStatus.store(isPro: true, accentHex: 0x1F9D55, in: defaults)
        #expect(defaults.bool(forKey: "watch.isPro"))
        #expect(WatchProStatus.accentHex(in: defaults) == 0x1F9D55)
        #expect(WatchProStatus.effectiveAccent(in: defaults) != nil)

        WatchProStatus.store(isPro: false, accentHex: nil, in: defaults)
        #expect(defaults.bool(forKey: "watch.isPro") == false)
        #expect(WatchProStatus.accentHex(in: defaults) == nil)
        #expect(WatchProStatus.effectiveAccent(in: defaults) == nil)
    }
}
