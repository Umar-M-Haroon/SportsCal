//
//  GameAlertsTests.swift
//  SportsCalModelTests
//
//  "Follow this game" rules: wire format (old decoders drop the kind), validation and
//  the Pro cap, matching a followed game to its live-board copy, and what
//  `GameAlertDetector` says at each step of a game.
//

import XCTest
@testable import SportsCalModel

final class GameAlertsTests: XCTestCase {
    private let kickoff = Date(timeIntervalSince1970: 1_800_000_000)

    private func game(
        id: String = "401", league: Leagues = .nba, homeID: String = "h1", status: String = "pre", progress: String? = nil,
        home: String = "Celtics", away: String = "Lakers", homeScore: String? = nil, awayScore: String? = nil,
        period: Int? = nil, clock: Double? = nil, linescores: [Double]? = nil, start: Date? = nil
    ) -> Game {
        Game(
            idEvent: id, idLeague: "\(league.rawValue)", idHomeTeam: homeID, idAwayTeam: "a1",
            strHomeTeam: home, strAwayTeam: away, intHomeScore: homeScore, intAwayScore: awayScore,
            strStatus: status, strProgress: progress,
            strTimestamp: ISO8601DateFormatter().string(from: start ?? kickoff),
            homeLinescores: linescores, awayLinescores: linescores,
            isoDate: nil,
            situation: period.map { GameSituation(period: $0, clock: clock) }
        )
    }

    private func followRule(_ moments: [GameAlertMoment] = GameAlertMoment.allCases, id: String = "g1") -> AlertRule {
        AlertRule.following(game(), moments: moments, id: id)!
    }

    // MARK: - Wire format

    func testRoundTripsAndDropsUnknownMoments() throws {
        let rule = followRule([.final, .start])
        XCTAssertEqual(rule.moments, [.start, .final], "kept in display order")
        let data = try JSONEncoder().encode(rule)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["kind"] as? String, "game")
        object["moments"] = ["start", "final", "someFutureMoment"]
        let decoded = try JSONDecoder().decode(AlertRule.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.moments, [.start, .final])
        XCTAssertEqual(decoded.game, rule.game)
        XCTAssertTrue(decoded.isValid)
    }

    /// An old decoder (no `game` kind) must skip the rule, not fail the registration.
    func testRegistrationWithAnUnknownKindKeepsTheOtherRules() throws {
        let json = """
        {"token":"t","rules":[
          {"id":"a","kind":"gameSituation","sport":"basketball"},
          {"id":"b","kind":"someFutureKind","sport":"basketball"}
        ]}
        """
        let registration = try JSONDecoder().decode(CustomAlertRegistration.self, from: Data(json.utf8))
        XCTAssertEqual(registration.rules.map(\.id), ["a"])
    }

    // MARK: - Validation and caps

    func testValidation() {
        XCTAssertTrue(followRule().isValid)
        var noMoments = followRule()
        noMoments.moments = []
        XCTAssertFalse(noMoments.isValid)
        var noGame = followRule()
        noGame.game = nil
        XCTAssertFalse(noGame.isValid)
        XCTAssertNil(AlertRule.following(game(league: .pga), moments: [.final], id: "x"), "golf isn't a team sport")
        XCTAssertNotNil(AlertRule.following(game(league: .ncaaf), moments: [.final], id: "x"))
        XCTAssertNotNil(AlertRule.following(game(league: .English_Premier_League), moments: [.final], id: "x"))
        XCTAssertFalse(followRule().isPlayerRule)
    }

    func testFollowedGamesArePro() {
        let rules = [followRule(id: "g1"), followRule(id: "g2")]
        XCTAssertEqual(CustomAlertLimits.free.apply(to: rules).droppedIDs, ["g1", "g2"])
        XCTAssertEqual(CustomAlertLimits.pro.apply(to: rules).accepted.map(\.id), ["g1", "g2"])
        let many = (0...AlertRule.maxFollowedGames).map { followRule(id: "g\($0)") }
        XCTAssertEqual(CustomAlertLimits.pro.apply(to: many).droppedIDs, ["g\(AlertRule.maxFollowedGames)"])
    }

    func testExpiresAfterTheGame() {
        let rule = followRule()
        XCTAssertFalse(rule.isExpired(now: kickoff.addingTimeInterval(3 * 3600)))
        XCTAssertTrue(rule.isExpired(now: kickoff.addingTimeInterval(AlertRule.followedGameLifetime + 60)))
        XCTAssertFalse(AlertRule(id: "s", kind: .gameSituation, sport: .basketball).isExpired(now: .distantFuture))
    }

    // MARK: - Matching

    func testMatchesByIDOrByLeagueTeamsAndStart() throws {
        let followed = try XCTUnwrap(AlertGame(game: game(id: "tsdb-1")))
        XCTAssertTrue(followed.matches(game(id: "tsdb-1", status: "in")))
        // The live board's ESPN copy of the same game.
        XCTAssertTrue(followed.matches(game(id: "espn-9", status: "in", start: kickoff.addingTimeInterval(600))))
        XCTAssertFalse(followed.matches(game(id: "espn-9", status: "in", start: kickoff.addingTimeInterval(86_400))),
                       "the next meeting, a day later")
        XCTAssertFalse(followed.matches(game(id: "espn-9", league: .wnba)))
        XCTAssertFalse(followed.matches(game(id: "espn-9", homeID: "h2", home: "Knicks")))
        // Names spelled differently by the two feeds: the team IDs still say it's the game.
        XCTAssertTrue(followed.matches(game(id: "espn-9", home: "Boston Celtics")))
    }

    // MARK: - Detection

    private func step(_ game: Game, after previous: Game?, clutch: ClutchMoment? = nil, now: Date? = nil) -> [GameAlertDetector.Alert] {
        GameAlertDetector.alerts(game: game, previous: previous.map(GameAlertDetector.memory(of:)),
                                 clutch: clutch, now: now ?? kickoff)
    }

    func testStartingSoonIsAboutTheClock() {
        let pre = game()
        XCTAssertTrue(step(pre, after: nil, now: kickoff.addingTimeInterval(-20 * 60)).isEmpty)
        let soon = step(pre, after: nil, now: kickoff.addingTimeInterval(-9 * 60))
        XCTAssertEqual(soon.map(\.key), ["start"])
        XCTAssertEqual(soon.first?.title, "Starting soon: Lakers at Celtics")
        XCTAssertEqual(soon.first?.body, "Tip-off in 9 minutes")
        // Under way without a "soon" first: same key, so it's one alert either way.
        let live = game(status: "in", progress: "11:40 - 1st", homeScore: "2", awayScore: "0", period: 1)
        XCTAssertEqual(step(live, after: pre).map(\.key), ["start"])
        XCTAssertTrue(step(live, after: nil).isEmpty, "nothing on a first look at a live game")
    }

    func testOvertimeFiresOnTheWayPastRegulation() {
        let fourth = game(status: "in", homeScore: "100", awayScore: "100", period: 4, clock: 0)
        let ot = game(status: "in", progress: "5:00 - OT", homeScore: "100", awayScore: "100", period: 5)
        XCTAssertEqual(step(ot, after: fourth).map(\.moment), [.overtime])
        XCTAssertEqual(step(ot, after: fourth).first?.title, "Overtime: Lakers at Celtics")
        XCTAssertTrue(step(ot, after: ot).isEmpty, "already past regulation")

        let ninth = game(league: .mlb, status: "in", homeScore: "3", awayScore: "3", period: 9)
        let tenth = game(league: .mlb, status: "in", homeScore: "3", awayScore: "3", period: 10)
        XCTAssertEqual(step(tenth, after: ninth).first?.title, "Extra innings: Lakers at Celtics")

        let soccer90 = game(league: .UEFA_Champions_League, status: "in", progress: "90'+4'", home: "Arsenal", away: "Inter",
                            homeScore: "1", awayScore: "1")
        let soccerET = game(league: .UEFA_Champions_League, status: "in", progress: "94'", home: "Arsenal", away: "Inter",
                            homeScore: "1", awayScore: "1")
        XCTAssertFalse(GameAlertDetector.isPastRegulation(soccer90))
        XCTAssertEqual(step(soccerET, after: soccer90).first { $0.moment == .overtime }?.title, "Extra time: Arsenal v Inter")
    }

    func testCloseUsesClutchMomentsAndSoccerMinutes() {
        let late = game(status: "in", homeScore: "100", awayScore: "98", period: 4, clock: 90)
        let crunch = ClutchMoment(kind: .crunchTime, title: "One-possession game, under 2 minutes",
                                  body: "Q4 · Lakers 98, Celtics 100", key: "crunch-4")
        XCTAssertEqual(step(late, after: late, clutch: crunch).map(\.key), ["close-crunch-4"])
        let flip = ClutchMoment(kind: .favoriteFlipped, title: "Lakers now favored", body: "", key: "flip-4-away")
        XCTAssertTrue(step(late, after: late, clutch: flip).isEmpty, "a win-probability swing isn't about the margin")

        let soccer = game(league: .English_Premier_League, status: "in", progress: "83'", home: "Arsenal", away: "Chelsea",
                          homeScore: "2", awayScore: "1")
        let alerts = step(soccer, after: soccer)
        XCTAssertEqual(alerts.map(\.key), ["close-late"])
        XCTAssertEqual(alerts.first?.body, "Arsenal 2–1 Chelsea · 83'")
        let comfortable = game(league: .English_Premier_League, status: "in", progress: "83'", homeScore: "3", awayScore: "0")
        XCTAssertTrue(step(comfortable, after: comfortable).isEmpty)
    }

    func testFinalOnlyAfterSeeingItLive() {
        let live = game(status: "in", homeScore: "104", awayScore: "102", period: 4)
        let final = game(status: "post", progress: "Final", homeScore: "104", awayScore: "102", linescores: [25, 25, 25, 29])
        let alerts = step(final, after: live)
        XCTAssertEqual(alerts.map(\.moment), [.final])
        XCTAssertEqual(alerts.first?.body, "Lakers 102, Celtics 104")
        XCTAssertTrue(step(final, after: nil).isEmpty)
        XCTAssertTrue(step(final, after: final).isEmpty)

        let ot = game(status: "post", progress: "Final/OT", homeScore: "110", awayScore: "108")
        XCTAssertEqual(step(ot, after: live).first?.body, "Lakers 108, Celtics 110 · OT")

        let postponed = game(status: "post", progress: "Postponed")
        XCTAssertNil(GameAlertPhase(game: postponed))
        XCTAssertTrue(step(postponed, after: live).isEmpty)
    }

    /// Wording guard: score and milestone language only.
    func testCopyHasNoBettingTerms() {
        let banned = ["bet", "odds", "spread", "over/under", "parlay", "line", "prop", "wager"]
        var copy: [String] = []
        for sport in AlertRule.gameSports {
            for moment in GameAlertMoment.allCases {
                copy.append(moment.title(sport: sport))
                copy.append(moment.detail(sport: sport))
            }
        }
        for text in copy {
            let words = Set(text.lowercased().split { !$0.isLetter && $0 != "/" }.map(String.init))
            XCTAssertTrue(words.isDisjoint(with: banned), text)
        }
    }
}
