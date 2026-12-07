import XCTest
@testable import SportsCalModel

/// The bracket's derived state: champion, round to open on, ESPN date parsing.
final class PlayoffBracketTests: XCTestCase {
    private func team(_ id: String) -> PlayoffBracket.Team {
        .init(id: id, displayName: "Team \(id)", shortName: id, abbreviation: id, color: nil, logo: nil, record: nil)
    }

    private func bracket(firstState: PlayoffBracket.State, finalState: PlayoffBracket.State,
                         finalWinner: Bool) -> PlayoffBracket {
        let first = PlayoffBracket.Round(id: "r1", name: "Round 1", startDate: "2027-01-16T05:00Z", endDate: nil, matchups: [
            .init(id: "bye", top: .init(team: team("1"), seed: 1), bottom: .empty, isBye: true),
            .init(id: "g1", top: .init(team: team("2"), seed: 2, isWinner: firstState == .final),
                  bottom: .init(team: team("3"), seed: 3), state: firstState),
        ])
        let final = PlayoffBracket.Round(id: "final", name: "Final", startDate: nil, endDate: nil, matchups: [
            .init(id: "f", top: .init(team: team("1"), seed: 1, isWinner: finalWinner),
                  bottom: .init(team: team("2"), seed: 2), state: finalState,
                  topFeeder: "bye", bottomFeeder: "g1"),
        ])
        return PlayoffBracket(league: Leagues.nfl.rawValue, season: 2026, title: "Test",
                              phase: .set, rounds: [first, final])
    }

    func testCurrentRoundSkipsByesAndFinishedRounds() {
        XCTAssertEqual(bracket(firstState: .scheduled, finalState: .scheduled, finalWinner: false).currentRoundIndex, 0)
        XCTAssertEqual(bracket(firstState: .live, finalState: .scheduled, finalWinner: false).currentRoundIndex, 0)
        XCTAssertEqual(bracket(firstState: .final, finalState: .scheduled, finalWinner: false).currentRoundIndex, 1)
        XCTAssertEqual(bracket(firstState: .final, finalState: .final, finalWinner: true).currentRoundIndex, 1)
    }

    func testChampionOnlyOnceTheFinalIsOver() {
        XCTAssertNil(bracket(firstState: .final, finalState: .live, finalWinner: false).champion)
        XCTAssertEqual(bracket(firstState: .final, finalState: .final, finalWinner: true).champion?.id, "1")
    }

    func testByeAdvancesItsTeam() {
        let bye = bracket(firstState: .scheduled, finalState: .scheduled, finalWinner: false).rounds[0].matchups[0]
        XCTAssertEqual(bye.advancing?.id, "1")
        XCTAssertFalse(bye.isSet)
    }

    func testRoundTripAndMinuteDates() throws {
        let original = bracket(firstState: .live, finalState: .scheduled, finalWinner: false)
        let decoded = try JSONDecoder().decode(PlayoffBracket.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        // ESPN's minute-precision dates ("…T05:00Z") must parse.
        XCTAssertNotNil(decoded.rounds[0].start)
        XCTAssertEqual(decoded.liveMatchups.map(\.id), ["g1"])
    }

    func testBracketLeagues() {
        XCTAssertTrue(Leagues.nfl.hasPlayoffBracket)
        XCTAssertTrue(Leagues.ncaaf.hasPlayoffBracket)
        XCTAssertFalse(Leagues.nba.hasPlayoffBracket)
    }
}
