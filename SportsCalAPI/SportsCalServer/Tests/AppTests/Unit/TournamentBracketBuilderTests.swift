import XCTest
import Foundation
@testable import App
import SportsCalModel

/// The men's college basketball tournament from recorded ESPN scoreboards (trimmed):
/// - 2026, complete (67 games: First Four + 63);
/// - 2026 as of Selection Sunday, derived from the above: nothing played, the First
///   Four winners' first-round spots TBD, every later round "TBD vs TBD";
/// - 2027 placeholders as ESPN lists them in December 2026: 75 TBD games (12 in the
///   opening round, a 76-team field), no regions.
/// Region order East, South, West, Midwest is ESPN core's bracket locations for 2026
/// (first-round games 1, 9, 17, 25).
final class TournamentBracketBuilderTests: XCTestCase {
    private typealias IDs = PlayoffBracket.TournamentRoundID
    private let order2026 = ["East", "South", "West", "Midwest"]

    private func events(_ name: String) throws -> [ESPNPostseasonScoreboard.Event] {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        return try JSONDecoder().decode(ESPNPostseasonScoreboard.self, from: Data(contentsOf: fixture)).allEvents
    }

    private func abbreviations(_ matchup: PlayoffBracket.Matchup?) -> [String?] {
        [matchup?.top.team?.abbreviation, matchup?.bottom.team?.abbreviation]
    }

    func testHeadlines() {
        let east = TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - East Region - 1st Round")
        XCTAssertEqual(east?.region, "East")
        XCTAssertEqual(east?.kind, .firstRound)
        XCTAssertEqual(TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - Midwest Region - First Four")?.kind, .opening)
        XCTAssertEqual(TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - Opening Round")?.kind, .opening)
        XCTAssertNil(TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - Opening Round")?.region)
        XCTAssertEqual(TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - Final Four")?.kind, .finalFour)
        XCTAssertEqual(TournamentBracketBuilder.parse("NCAA Men's Basketball Championship - National Championship")?.kind, .final)
        XCTAssertNil(TournamentBracketBuilder.parse("College Football Playoff Quarterfinal at the Rose Bowl"))
    }

    // MARK: 2026, complete

    private func complete2026(order: [String]? = ["East", "South", "West", "Midwest"]) throws -> PlayoffBracket {
        TournamentBracketBuilder.build(season: 2026, events: try events("ncaab_tournament_2026.json"), regionOrder: order)
    }

    func testCompleteShape() throws {
        let bracket = try complete2026()
        XCTAssertEqual(bracket.regions, order2026)
        XCTAssertEqual(bracket.rounds.map(\.id), [IDs.opening, IDs.firstRound, IDs.secondRound, IDs.sweet16,
                                                  IDs.elite8, IDs.finalFour, IDs.final])
        XCTAssertEqual(bracket.rounds.map(\.name), ["First Four", "First Round", "Second Round", "Sweet 16",
                                                    "Elite Eight", "Final Four", "Championship"])
        XCTAssertEqual(bracket.rounds.map(\.matchups.count), [4, 32, 16, 8, 4, 2, 1])
        XCTAssertEqual(bracket.phase, .complete)
        XCTAssertEqual(bracket.champion?.abbreviation, "MICH")
        // Every game found its slot.
        XCTAssertEqual(Set(bracket.allMatchups.compactMap(\.eventID)).count, 67)
        XCTAssertTrue(bracket.allMatchups.allSatisfy { $0.state == .final && $0.advancing != nil })
    }

    func testRegionFollowsSeeds() throws {
        let bracket = try complete2026()
        let east = bracket.regionRounds("East")
        XCTAssertEqual(east.map(\.matchups.count), [8, 4, 2, 1])
        XCTAssertEqual(east[0].matchups.map { [$0.top.seed, $0.bottom.seed] },
                       [[1, 16], [8, 9], [5, 12], [4, 13], [6, 11], [3, 14], [7, 10], [2, 15]])
        XCTAssertEqual(abbreviations(east[0].matchups[0]), ["DUKE", "SIE"])
        // Second round: Duke beat TCU (the 8/9 winner), Michigan State beat Louisville.
        XCTAssertEqual(abbreviations(east[1].matchups[0]), ["DUKE", "TCU"])
        XCTAssertEqual(east[1].matchups[0].topFeeder, "east-r64-1v16")
        XCTAssertEqual(east[1].matchups[0].bottomFeeder, "east-r64-8v9")
        XCTAssertEqual(abbreviations(east[1].matchups[2]), ["LOU", "MSU"])
        XCTAssertEqual(abbreviations(east[3].matchups[0]), ["DUKE", "CONN"])
        XCTAssertEqual(east[3].matchups[0].advancing?.abbreviation, "CONN")
    }

    func testPlayInGamesFeedTheirSeedLine() throws {
        let bracket = try complete2026()
        let midwest = bracket.openingGames(in: "Midwest")
        XCTAssertEqual(midwest.map(\.id), ["midwest-ff-11", "midwest-ff-16"])
        let firstRound = try XCTUnwrap(bracket.matchup(id: "midwest-r64-1v16"))
        XCTAssertEqual(firstRound.bottomFeeder, "midwest-ff-16")
        XCTAssertEqual(abbreviations(firstRound), ["MICH", "HOW"])
        XCTAssertEqual(try XCTUnwrap(bracket.matchup(id: "midwest-r64-6v11")).bottom.team?.abbreviation, "M-OH")
    }

    func testFinalFourPairsRegionsInBracketOrder() throws {
        let bracket = try complete2026()
        let semis = bracket.rounds[5].matchups
        XCTAssertEqual(semis.map(\.topFeeder), ["east-e8", "west-e8"])
        XCTAssertEqual(abbreviations(semis[0]), ["CONN", "ILL"])
        XCTAssertEqual(abbreviations(semis[1]), ["ARIZ", "MICH"])
        XCTAssertEqual(abbreviations(bracket.rounds[6].matchups.first), ["CONN", "MICH"])
    }

    func testWithoutESPNOrderTheFinalFourSaysWhichRegionsMeet() throws {
        XCTAssertEqual(try complete2026(order: nil).regions, order2026)
        XCTAssertEqual(TournamentBracketBuilder.regionOrder(locations: ["Midwest": 25, "East": 1, "West": 17, "South": 9]),
                       order2026)
    }

    // MARK: 2026, Selection Sunday

    func testSelectionSunday() throws {
        let bracket = TournamentBracketBuilder.build(season: 2026, events: try events("ncaab_tournament_2026_selection.json"),
                                                     regionOrder: order2026)
        XCTAssertEqual(bracket.phase, .set)
        XCTAssertEqual(bracket.rounds.map(\.matchups.count), [4, 32, 16, 8, 4, 2, 1])
        let r64 = try XCTUnwrap(bracket.matchup(id: "midwest-r64-1v16"))
        XCTAssertEqual(r64.top.team?.abbreviation, "MICH")
        XCTAssertNil(r64.bottom.team)
        XCTAssertEqual(r64.bottom.seed, 16)
        XCTAssertEqual(r64.bottom.placeholder, "HOW / UMBC")
        XCTAssertEqual(r64.state, .scheduled)
        // Later rounds have no teams but keep ESPN's dates.
        let r32 = try XCTUnwrap(bracket.matchup(id: "east-r32-1"))
        XCTAssertNil(r32.top.team)
        XCTAssertEqual(r32.top.placeholder, "1/16 winner")
        XCTAssertNotNil(r32.date)
        XCTAssertNotNil(bracket.rounds[5].matchups[0].date)
        XCTAssertEqual(bracket.rounds[5].matchups[0].top.placeholder, "East champion")
    }

    // MARK: 2027, before selection

    func testBeforeSelectionSunday() throws {
        let bracket = TournamentBracketBuilder.build(season: 2027, events: try events("ncaab_tournament_2027_placeholders.json"),
                                                     regionOrder: nil)
        XCTAssertEqual(bracket.phase, .tbd)
        XCTAssertEqual(bracket.regions, [])
        XCTAssertFalse(bracket.hasField)
        XCTAssertEqual(bracket.openingRound?.name, "Opening Round")
        XCTAssertEqual(bracket.rounds.first?.startDate, "2027-03-16T04:00Z")
        XCTAssertEqual(bracket.rounds.map(\.matchups.count), [0, 0, 0, 0, 0, 2, 1])
        XCTAssertNotNil(bracket.rounds.last?.matchups.first?.date)
        let sunday = try XCTUnwrap(bracket.selectionSunday())
        XCTAssertEqual(Calendar.usEastern.dateComponents([.month, .day], from: sunday), DateComponents(month: 3, day: 14))
    }
}
