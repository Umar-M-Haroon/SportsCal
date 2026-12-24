import XCTest
@testable import SportsCalModel

/// The basketball tournament's region helpers on `PlayoffBracket`.
final class TournamentBracketTests: XCTestCase {
    private typealias IDs = PlayoffBracket.TournamentRoundID

    private func team(_ id: String) -> PlayoffBracket.Team {
        .init(id: id, displayName: "Team \(id)", shortName: id, abbreviation: id, color: nil, logo: nil, record: nil)
    }

    private func matchup(_ id: String, _ region: String?, _ a: String?, _ b: String?) -> PlayoffBracket.Matchup {
        .init(id: id, section: region, top: .init(team: a.map(team)), bottom: .init(team: b.map(team)))
    }

    private var bracket: PlayoffBracket {
        PlayoffBracket(league: Leagues.ncaaMBBTournament.rawValue, season: 2026, title: "Tournament", phase: .set, rounds: [
            .init(id: IDs.opening, name: "First Four", startDate: "2026-03-17T23:40Z", endDate: nil,
                  matchups: [matchup("midwest-ff-16", "Midwest", "47", "2378")]),
            .init(id: IDs.firstRound, name: "First Round", startDate: "2026-03-19T16:15Z", endDate: nil, matchups: [
                matchup("east-r64-1v16", "East", "150", "2561"), matchup("midwest-r64-1v16", "Midwest", "130", nil),
            ]),
            .init(id: IDs.elite8, name: "Elite Eight", startDate: nil, endDate: nil, matchups: [
                matchup("east-e8", "East", nil, nil), matchup("midwest-e8", "Midwest", nil, nil),
            ]),
            .init(id: IDs.finalFour, name: "Final Four", startDate: nil, endDate: nil, matchups: [matchup("final-four-1", nil, nil, nil)]),
            .init(id: IDs.final, name: "Championship", startDate: nil, endDate: nil, matchups: [matchup("championship", nil, nil, nil)]),
        ], regions: ["East", "Midwest"])
    }

    func testRegionRoundsKeepOnlyThatRegionAndSkipTheOpeningRound() {
        let rounds = bracket.regionRounds("Midwest")
        XCTAssertEqual(rounds.map(\.id), [IDs.firstRound, IDs.elite8])
        XCTAssertEqual(rounds.flatMap(\.matchups).map(\.id), ["midwest-r64-1v16", "midwest-e8"])
        XCTAssertEqual(bracket.openingGames(in: "Midwest").map(\.id), ["midwest-ff-16"])
        XCTAssertTrue(bracket.openingGames(in: "East").isEmpty)
        XCTAssertEqual(bracket.regionBracket("East").title, "East Region")
    }

    func testRegionOfATeam() {
        XCTAssertEqual(bracket.region(of: "2378"), "Midwest")
        XCTAssertEqual(bracket.region(of: "150"), "East")
        XCTAssertNil(bracket.region(of: "999"))
    }

    func testFromRoundDropsEarlierRounds() {
        XCTAssertEqual(bracket.from(round: IDs.elite8).rounds.map(\.id), [IDs.elite8, IDs.finalFour, IDs.final])
        XCTAssertEqual(bracket.from(round: "nope").rounds.count, 5)
    }

    func testFieldAndSelectionSunday() throws {
        XCTAssertTrue(bracket.hasField)
        var empty = bracket
        empty.regions = []
        XCTAssertTrue(empty.isRegional)
        XCTAssertFalse(empty.hasField)
        // First Four on Tuesday March 17, 2026 → Selection Sunday March 15.
        let sunday = try XCTUnwrap(bracket.selectionSunday())
        let parts = Calendar.usEastern.dateComponents([.month, .day, .weekday], from: sunday)
        XCTAssertEqual([parts.month, parts.day, parts.weekday], [3, 15, 1])
    }

    func testOldPayloadsWithoutRegionsStillDecode() throws {
        let json = #"{"league":4391,"season":2025,"title":"NFL Playoffs","phase":"set","rounds":[]}"#
        let decoded = try JSONDecoder().decode(PlayoffBracket.self, from: Data(json.utf8))
        XCTAssertNil(decoded.regions)
        XCTAssertFalse(decoded.isRegional)
        XCTAssertTrue(Leagues.ncaaMBBTournament.hasPlayoffBracket)
    }
}
