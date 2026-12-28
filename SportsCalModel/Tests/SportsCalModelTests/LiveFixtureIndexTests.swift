import XCTest
@testable import SportsCalModel

/// The live feed (ESPN ids) and the schedule (TheSportsDB ids) carry the same game under
/// different ids; lists must still recognise the schedule copy as live.
final class LiveFixtureIndexTests: XCTestCase {

    private func game(id: String, league: String = "4387", home: String = "Golden State Warriors",
                      away: String = "Portland Trail Blazers", at timestamp: String) -> Game {
        Game(idEvent: id, idLeague: league, strHomeTeam: home, strAwayTeam: away,
             strTimestamp: timestamp, isoDate: nil)
    }

    func testMatchesScheduleCopyUnderAnotherID() {
        let row = game(id: "2548865", at: "2026-10-17T02:00:00")
        let index = LiveFixtureIndex(live: [game(id: "401898409", at: "2026-10-17T02:00Z")], schedule: [row])
        XCTAssertTrue(index.contains(row))
    }

    func testMatchesByID() {
        let row = game(id: "1", home: "Other", at: "2026-10-20T02:00:00")
        let index = LiveFixtureIndex(live: [game(id: "1", at: "2026-10-17T02:00Z")], schedule: [row])
        XCTAssertTrue(index.contains(row))
    }

    func testIgnoresTheSameTeamsOnAnotherDay() {
        let row = game(id: "2548999", at: "2026-10-19T02:00:00")
        let index = LiveFixtureIndex(live: [game(id: "401898409", at: "2026-10-17T02:00Z")], schedule: [row])
        XCTAssertFalse(index.contains(row))
    }

    func testIgnoresOtherLeaguesAndTeams() {
        let otherLeague = game(id: "2", league: "4380", at: "2026-10-17T02:00:00")
        let otherTeam = game(id: "3", home: "Los Angeles Lakers", at: "2026-10-17T02:00:00")
        let index = LiveFixtureIndex(live: [game(id: "401898409", at: "2026-10-17T02:00Z")],
                                     schedule: [otherLeague, otherTeam])
        XCTAssertFalse(index.contains(otherLeague))
        XCTAssertFalse(index.contains(otherTeam))
    }

    /// Game 1 of a doubleheader is live; game 2, three hours later, must stay listed.
    func testDoubleheaderClaimsOnlyTheNearestRow() {
        let first = game(id: "10", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                         at: "2026-10-16T17:00:00")
        let second = game(id: "11", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                          at: "2026-10-16T20:00:00")
        let live = game(id: "401", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                        at: "2026-10-16T17:05Z")
        let index = LiveFixtureIndex(live: [live], schedule: [first, second])
        XCTAssertTrue(index.contains(first))
        XCTAssertFalse(index.contains(second))
    }

    // MARK: - fixtureMatches (the live merge's fallback)

    /// The Dec 27 2026 report: ESPN's live Avalanche @ Ducks (401893011) is TheSportsDB's
    /// 2592101 in the schedule. The merge has to find that row to land the final on it.
    func testFixtureMatchFindsTheScheduleRowUnderAnotherID() {
        let rows = [
            game(id: "2592100", league: "4380", home: "Seattle Kraken", away: "Colorado Avalanche",
                 at: "2026-12-30T03:00:00"),
            game(id: "2592101", league: "4380", home: "Anaheim Ducks", away: "Colorado Avalanche",
                 at: "2026-12-28T01:00:00"),
        ]
        let live = game(id: "401893011", league: "4380", home: "Anaheim Ducks", away: "Colorado Avalanche",
                        at: "2026-12-28T01:00Z")
        let matches = LiveFixtureIndex.fixtureMatches(live: [live], schedule: rows)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[1]?.idEvent, "401893011")
    }

    func testFixtureMatchSkipsExcludedRowsAndOtherDays() {
        let rows = [
            game(id: "a", at: "2026-10-17T02:00:00"),
            game(id: "b", at: "2026-10-19T02:00:00"),
        ]
        let live = game(id: "401", at: "2026-10-17T02:10Z")
        XCTAssertEqual(LiveFixtureIndex.fixtureMatches(live: [live], schedule: rows).keys.sorted(), [0])
        XCTAssertTrue(LiveFixtureIndex.fixtureMatches(live: [live], schedule: rows, excluding: [0]).isEmpty,
                      "an excluded row is never claimed, and the other day's row is out of the window")
    }

    func testFixtureMatchGivesEachDoubleheaderGameItsOwnRow() {
        let first = game(id: "10", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                         at: "2026-10-16T17:00:00")
        let second = game(id: "11", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                          at: "2026-10-16T20:00:00")
        let liveFirst = game(id: "401", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                             at: "2026-10-16T17:05Z")
        let liveSecond = game(id: "402", league: "4424", home: "Tampa Bay Rays", away: "Cleveland Guardians",
                              at: "2026-10-16T20:10Z")
        let matches = LiveFixtureIndex.fixtureMatches(live: [liveSecond, liveFirst], schedule: [first, second])
        XCTAssertEqual(matches[0]?.idEvent, "401")
        XCTAssertEqual(matches[1]?.idEvent, "402")
    }
}
