import XCTest
@testable import SportsCalModel

/// Links from widgets, Live Activities, App Store events and the web, and finding the
/// game they name under either of its ids.
final class AppLinkTests: XCTestCase {

    // MARK: Parsing

    func testParsesSchemeGameLink() {
        XCTAssertEqual(AppLink.parse(URL(string: "scoreline://game/2548865")!), .game(id: "2548865", fixture: nil))
    }

    func testParsesLegacySportsCalScheme() {
        // What widgets built before 3.6 still carry.
        XCTAssertEqual(AppLink.parse(URL(string: "sportscal://game/401898409")!), .game(id: "401898409", fixture: nil))
    }

    func testParsesFantasy() {
        XCTAssertEqual(AppLink.parse(URL(string: "scoreline://fantasy")!), .fantasy)
        XCTAssertEqual(AppLink.parse(URL(string: "scoreline://fantasy/")!), .fantasy)
        XCTAssertEqual(AppLink.parse(AppLink.fantasyURL), .fantasy)
        XCTAssertEqual(AppLink.parse(AppLink.bracketURL(league: 4391)), .playoffBracket(league: 4391))
        XCTAssertEqual(AppLink.parse(URL(string: "scoreline://bracket/102")!), .playoffBracket(league: 102))
        XCTAssertNil(AppLink.parse(URL(string: "scoreline://bracket")!))
        XCTAssertNil(AppLink.parse(URL(string: "scoreline://bracket/nfl")!))
        XCTAssertEqual(AppLink.parse(URL(string: "https://sportscal.app/fantasy")!), .fantasy)
    }

    func testParsesUniversalLinks() {
        XCTAssertEqual(AppLink.parse(URL(string: "https://sportscal.app/g/TSDB123")!), .game(id: "TSDB123", fixture: nil))
        XCTAssertEqual(AppLink.parse(URL(string: "https://sportscal.app/wc/bracket")!), .worldCupBracket)
    }

    func testRejectsOtherLinks() {
        XCTAssertNil(AppLink.parse(URL(string: "scoreline://game")!))
        XCTAssertNil(AppLink.parse(URL(string: "scoreline://game/")!))
        XCTAssertNil(AppLink.parse(URL(string: "scoreline://settings")!))
        XCTAssertNil(AppLink.parse(URL(string: "https://sportscal.app/")!))
        XCTAssertNil(AppLink.parse(URL(string: "https://sportscal.app/g/")!))
        XCTAssertNil(AppLink.parse(URL(string: "https://sportscal.app/wc/other")!))
        XCTAssertNil(AppLink.parse(URL(string: "otherapp://game/1")!))
    }

    func testGameURLRoundTripsFixture() throws {
        let fixture = GameLinkFixture(home: "Kansas City Chiefs", away: "Buffalo Bills & Co", league: "4391",
                                      kickoff: Date(timeIntervalSince1970: 1_800_000_000))
        let url = try XCTUnwrap(AppLink.gameURL(id: "401", fixture: fixture))
        XCTAssertEqual(url.scheme, "scoreline")
        XCTAssertEqual(AppLink.parse(url), .game(id: "401", fixture: fixture))
    }

    func testGameURLWithoutIDIsNil() {
        XCTAssertNil(AppLink.gameURL(id: ""))
        XCTAssertNil(AppLink.gameURL(for: Game(idEvent: nil, idLeague: "1", strHomeTeam: "A", strAwayTeam: "B", strTimestamp: nil, isoDate: nil)))
    }

    func testGameURLForGameCarriesItsFixture() throws {
        let game = Game(idEvent: "2548865", idLeague: "4387", strHomeTeam: "Golden State Warriors",
                        strAwayTeam: "Portland Trail Blazers", strTimestamp: "2026-10-17T02:00:00", isoDate: nil)
        let url = try XCTUnwrap(AppLink.gameURL(for: game))
        guard case .game(let id, let fixture)? = AppLink.parse(url) else { return XCTFail("not a game link") }
        XCTAssertEqual(id, "2548865")
        XCTAssertEqual(fixture?.home, "Golden State Warriors")
        XCTAssertEqual(fixture?.league, "4387")
        XCTAssertEqual(fixture?.kickoff, DateParsers.parse("2026-10-17T02:00:00"))
    }

    // MARK: Notification payloads

    func testFixturePayloadRoundTrips() {
        let fixture = GameLinkFixture(home: "Arsenal", away: "Chelsea", league: "4328",
                                      kickoff: Date(timeIntervalSince1970: 1_800_000_000))
        let payload: [AnyHashable: Any] = fixture.payload.reduce(into: [:]) { $0[$1.key] = $1.value }
        XCTAssertEqual(GameLinkFixture(payload: payload), fixture)
    }

    func testFixtureFromAPNSPayload() {
        // APNS JSON arrives as NSNumber / NSString.
        let payload: [AnyHashable: Any] = ["eventID": "401", "home": "Arsenal", "away": "Chelsea",
                                           "kickoff": NSNumber(value: 1_800_000_000)]
        XCTAssertEqual(GameLinkFixture(payload: payload),
                       GameLinkFixture(home: "Arsenal", away: "Chelsea", kickoff: Date(timeIntervalSince1970: 1_800_000_000)))
    }

    func testOldPushHasNoFixture() {
        XCTAssertNil(GameLinkFixture(payload: ["eventID": "401", "type": "custom_play"]))
        XCTAssertNil(GameLinkFixture(payload: ["home": "Arsenal", "away": ""]))
    }

    // MARK: Resolving

    private func game(id: String, league: String = "4387", home: String = "Golden State Warriors",
                      away: String = "Portland Trail Blazers", at timestamp: String) -> Game {
        Game(idEvent: id, idLeague: league, strHomeTeam: home, strAwayTeam: away,
             strTimestamp: timestamp, isoDate: nil)
    }

    private let tipoff = DateParsers.parse("2026-10-17T02:00:00")!

    func testResolvesByIDInEitherFeed() {
        let live = game(id: "401898409", at: "2026-10-17T02:00Z")
        let row = game(id: "2548865", at: "2026-10-17T02:00:00")
        XCTAssertEqual(GameLinkResolver.game(id: "401898409", fixture: nil, live: [live], schedule: [row])?.id, "401898409")
        XCTAssertEqual(GameLinkResolver.game(id: "2548865", fixture: nil, live: [live], schedule: [row])?.id, "2548865")
    }

    func testFinishedLiveGameFallsBackToItsScheduleRow() {
        // An ESPN-id alert tapped after the game left the live feed.
        let row = game(id: "2548865", at: "2026-10-17T02:00:00")
        let nextMeeting = game(id: "2548999", at: "2026-10-19T02:00:00")
        let fixture = GameLinkFixture(home: "golden state warriors", away: "Portland Trail Blazers")
        let found = GameLinkResolver.game(id: "401898409", fixture: fixture, live: [], schedule: [nextMeeting, row],
                                          now: tipoff.addingTimeInterval(3 * 3600))
        XCTAssertEqual(found?.id, "2548865")
    }

    func testScheduleIDFindsTheLiveCopy() {
        // An activity started from the schedule row, tapped while the game is live.
        let live = game(id: "401898409", at: "2026-10-17T02:00Z")
        let fixture = GameLinkFixture(home: "Golden State Warriors", away: "Portland Trail Blazers")
        XCTAssertEqual(GameLinkResolver.game(id: "2548865", fixture: fixture, live: [live], schedule: [])?.id, "401898409")
    }

    func testKickoffPicksTheRightMeeting() {
        let first = game(id: "1", at: "2026-10-17T02:00:00")
        let second = game(id: "2", at: "2026-10-19T02:00:00")
        let fixture = GameLinkFixture(home: "Golden State Warriors", away: "Portland Trail Blazers",
                                      kickoff: DateParsers.parse("2026-10-19T02:00:00"))
        XCTAssertEqual(GameLinkResolver.game(id: "x", fixture: fixture, live: [], schedule: [first, second])?.id, "2")
    }

    func testNoMatchOutsideTheWindowOrInAnotherLeague() {
        let row = game(id: "1", at: "2026-10-17T02:00:00")
        let far = GameLinkFixture(home: "Golden State Warriors", away: "Portland Trail Blazers")
        XCTAssertNil(GameLinkResolver.game(id: "x", fixture: far, live: [], schedule: [row],
                                           now: tipoff.addingTimeInterval(3 * 86400)))
        let otherLeague = GameLinkFixture(home: "Golden State Warriors", away: "Portland Trail Blazers", league: "4380")
        XCTAssertNil(GameLinkResolver.game(id: "x", fixture: otherLeague, live: [], schedule: [row], now: tipoff))
        XCTAssertNil(GameLinkResolver.game(id: "x", fixture: nil, live: [], schedule: [row], now: tipoff))
    }
}
