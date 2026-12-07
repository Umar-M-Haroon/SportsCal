import XCTest
import Foundation
@testable import App
import SportsCalModel

/// Playoff brackets from recorded ESPN responses (trimmed):
/// - NFL 2025 postseason (Jan–Feb 2026), weeks 1–5, with the final 2025 standings;
/// - NFL 2026 placeholders ("TBD at TBD") with Week 13 standings — a projection;
/// - the same 2025 postseason mid-Divisional (one game live), derived from the above;
/// - CFP 2025 (complete) and CFP 2026 (field set, quarterfinal opponents TBD), plus
///   the 2026 seedings and committee polls.
final class PlayoffBracketBuilderTests: XCTestCase {
    private func load<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // Unit
            .deletingLastPathComponent()      // AppTests
            .appendingPathComponent("Fixtures/\(name)")
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: fixture))
    }

    private func events(_ name: String) throws -> [ESPNPostseasonScoreboard.Event] {
        try load(name, as: ESPNPostseasonScoreboard.self).allEvents
    }

    private func abbreviations(_ matchup: PlayoffBracket.Matchup?) -> [String?] {
        [matchup?.top.team?.abbreviation, matchup?.bottom.team?.abbreviation]
    }

    // MARK: NFL, complete

    private func nfl2025() throws -> PlayoffBracket {
        NFLPlayoffBracketBuilder.build(season: 2025, events: try events("nfl_postseason_2025.json"),
                                       standings: try load("nfl_standings_2025.json", as: ESPNSeedStandings.self))
    }

    func testNFLRoundsSkipTheProBowl() throws {
        let bracket = try nfl2025()
        XCTAssertEqual(bracket.rounds.map(\.name), ["Wild Card", "Divisional", "Conference", "Super Bowl"])
        XCTAssertEqual(bracket.rounds.map(\.matchups.count), [8, 4, 2, 1])
        XCTAssertFalse(bracket.allMatchups.contains { $0.top.team?.abbreviation == "AFC" })
        XCTAssertEqual(bracket.phase, .complete)
        XCTAssertEqual(bracket.champion?.abbreviation, "SEA")
    }

    func testNFLWildCardSeedsAndOrderFollowReseeding() throws {
        let bracket = try nfl2025()
        let wildCard = bracket.rounds[0].matchups
        // #1 Denver's bye, then the game whose winner (#6 Buffalo, the lowest left)
        // went to Denver, then the two feeding the other Divisional game.
        XCTAssertEqual(wildCard.prefix(4).map(\.id), ["afc-wc-bye", "afc-wc-3v6", "afc-wc-2v7", "afc-wc-4v5"])
        let bye = wildCard[0]
        XCTAssertTrue(bye.isBye)
        XCTAssertEqual(bye.top.team?.abbreviation, "DEN")
        XCTAssertEqual(bye.top.seed, 1)
        XCTAssertFalse(bye.top.isProjected)

        let jaxBuf = try XCTUnwrap(bracket.matchup(id: "afc-wc-3v6"))
        XCTAssertEqual(abbreviations(jaxBuf), ["JAX", "BUF"])
        XCTAssertEqual([jaxBuf.top.seed, jaxBuf.bottom.seed], [3, 6])
        XCTAssertEqual([jaxBuf.top.score, jaxBuf.bottom.score], ["24", "27"])
        XCTAssertTrue(jaxBuf.bottom.isWinner)
        XCTAssertEqual(jaxBuf.state, .final)
        XCTAssertEqual(jaxBuf.eventID, "401772977")
        XCTAssertEqual(jaxBuf.section, "AFC")
    }

    func testNFLDivisionalPairsTopSeedWithLowestLeft() throws {
        let bracket = try nfl2025()
        let d1 = try XCTUnwrap(bracket.matchup(id: "afc-div-1"))
        XCTAssertEqual(abbreviations(d1), ["DEN", "BUF"])
        XCTAssertEqual(d1.topFeeder, "afc-wc-bye")
        XCTAssertEqual(d1.bottomFeeder, "afc-wc-3v6")
        let d2 = try XCTUnwrap(bracket.matchup(id: "afc-div-2"))
        XCTAssertEqual(abbreviations(d2), ["NE", "HOU"])
        XCTAssertEqual(d2.topFeeder, "afc-wc-2v7")
        XCTAssertEqual(d2.bottomFeeder, "afc-wc-4v5")

        let nfc1 = try XCTUnwrap(bracket.matchup(id: "nfc-div-1"))
        XCTAssertEqual(abbreviations(nfc1), ["SEA", "SF"])
        let nfc2 = try XCTUnwrap(bracket.matchup(id: "nfc-div-2"))
        XCTAssertEqual(abbreviations(nfc2), ["CHI", "LAR"])
        XCTAssertTrue(nfc2.bottom.isWinner)
    }

    func testNFLChampionshipsAndSuperBowl() throws {
        let bracket = try nfl2025()
        let afc = try XCTUnwrap(bracket.matchup(id: "afc-conf"))
        XCTAssertEqual(abbreviations(afc), ["DEN", "NE"])
        XCTAssertEqual(afc.advancing?.abbreviation, "NE")
        XCTAssertEqual(afc.title, "AFC Championship")
        let superBowl = try XCTUnwrap(bracket.matchup(id: "superbowl"))
        XCTAssertEqual(superBowl.title, "Super Bowl LX")
        // AFC on top, NFC below, whatever ESPN's home/away.
        XCTAssertEqual(abbreviations(superBowl), ["NE", "SEA"])
        XCTAssertEqual([superBowl.top.score, superBowl.bottom.score], ["13", "29"])
        XCTAssertEqual(superBowl.topFeeder, "afc-conf")
        XCTAssertEqual(superBowl.bottomFeeder, "nfc-conf")
    }

    // MARK: NFL, projection

    func testNFLProjectionFromStandingsWithPlaceholderDates() throws {
        let bracket = NFLPlayoffBracketBuilder.build(
            season: 2026, events: try events("nfl_postseason_2026_placeholders.json"),
            standings: try load("nfl_standings_2026_week13.json", as: ESPNSeedStandings.self))
        XCTAssertEqual(bracket.phase, .projected)
        XCTAssertNil(bracket.champion)

        let bye = try XCTUnwrap(bracket.matchup(id: "afc-wc-bye"))
        XCTAssertEqual(bye.top.team?.abbreviation, "BUF")
        XCTAssertTrue(bye.top.isProjected)
        let twoSeven = try XCTUnwrap(bracket.matchup(id: "afc-wc-2v7"))
        XCTAssertEqual(abbreviations(twoSeven), ["DEN", "NE"])
        XCTAssertTrue(twoSeven.top.isProjected && twoSeven.bottom.isProjected)
        XCTAssertEqual(twoSeven.top.team?.record, "9-3")
        XCTAssertNil(twoSeven.eventID, "Conference-less placeholders can't be placed")

        let d1 = try XCTUnwrap(bracket.matchup(id: "nfc-div-1"))
        XCTAssertEqual(d1.top.team?.abbreviation, "SF")
        XCTAssertNil(d1.bottom.team)
        XCTAssertEqual(d1.bottom.placeholder, "Lowest seed left")

        // Round dates from ESPN's placeholders; conference games and the Super Bowl
        // carry their own.
        XCTAssertEqual(bracket.rounds[0].startDate, "2027-01-16T05:00Z")
        XCTAssertEqual(bracket.rounds[0].endDate, "2027-01-18T05:00Z")
        XCTAssertEqual(bracket.matchup(id: "afc-conf")?.eventID, "401872921")
        XCTAssertEqual(bracket.matchup(id: "nfc-conf")?.eventID, "401872920")
        XCTAssertEqual(bracket.matchup(id: "afc-conf")?.isTimeSet, false)
        let superBowl = try XCTUnwrap(bracket.matchup(id: "superbowl"))
        XCTAssertEqual(superBowl.title, "Super Bowl LXI")
        XCTAssertEqual(superBowl.date, "2027-02-14T23:30Z")
        XCTAssertTrue(superBowl.isTimeSet)
        XCTAssertEqual(superBowl.top.placeholder, "AFC champion")
    }

    // MARK: NFL, live

    func testNFLLiveDivisionalRound() throws {
        let bracket = NFLPlayoffBracketBuilder.build(
            season: 2025, events: try events("nfl_postseason_2025_live.json"),
            standings: try load("nfl_standings_2025.json", as: ESPNSeedStandings.self))
        XCTAssertEqual(bracket.phase, .live)
        XCTAssertEqual(bracket.currentRoundIndex, 1)
        let live = try XCTUnwrap(bracket.matchup(id: "afc-div-1"))
        XCTAssertEqual(live.state, .live)
        XCTAssertEqual(live.statusDetail, "3rd 4:21")
        XCTAssertEqual(abbreviations(live), ["DEN", "BUF"])
        XCTAssertEqual([live.top.score, live.bottom.score], ["17", "20"])
        XCTAssertFalse(live.top.isWinner || live.bottom.isWinner)

        let upcoming = try XCTUnwrap(bracket.matchup(id: "afc-div-2"))
        XCTAssertEqual(upcoming.state, .scheduled)
        XCTAssertNil(upcoming.top.score)
        let conference = try XCTUnwrap(bracket.matchup(id: "afc-conf"))
        XCTAssertNil(conference.top.team)
        XCTAssertEqual(conference.top.placeholder, "Divisional winner")
    }

    // MARK: CFP

    private func rankings2026() throws -> PollRankings {
        let response = try load("cfb_cfp_rankings_2026.json", as: ESPNRankingsResponse.self)
        return try XCTUnwrap(PollRankingsBuilder.latest(league: .ncaaf, response: response))
    }

    func testCFPCompleteBracketBySeed() throws {
        let bracket = CFPBracketBuilder.build(season: 2025, events: try events("cfb_postseason_2025.json"), rankings: nil)
        XCTAssertEqual(bracket.rounds.map(\.matchups.count), [4, 4, 2, 1])
        XCTAssertEqual(bracket.phase, .complete)
        XCTAssertEqual(bracket.champion?.abbreviation, "IU")

        let firstRound = bracket.rounds[0].matchups
        XCTAssertEqual(firstRound.map(\.id), ["cfp-r1-8v9", "cfp-r1-5v12", "cfp-r1-7v10", "cfp-r1-6v11"])
        XCTAssertEqual(abbreviations(firstRound[0]), ["OU", "ALA"])
        XCTAssertEqual([firstRound[0].top.seed, firstRound[0].bottom.seed], [8, 9])

        let quarterfinals = bracket.rounds[1].matchups
        XCTAssertEqual(quarterfinals.map(\.title), ["Rose Bowl", "Orange Bowl", "Cotton Bowl", "Sugar Bowl"])
        XCTAssertEqual(quarterfinals.map { $0.top.team?.abbreviation }, ["IU", "TTU", "OSU", "UGA"])
        XCTAssertEqual(quarterfinals[0].bottomFeeder, "cfp-r1-8v9")
        XCTAssertEqual(quarterfinals[1].bottom.team?.abbreviation, "ORE")

        let semifinals = bracket.rounds[2].matchups
        XCTAssertEqual(semifinals.map(\.title), ["Peach Bowl", "Fiesta Bowl"])
        XCTAssertEqual(abbreviations(semifinals[0]), ["IU", "ORE"])
        XCTAssertEqual(abbreviations(semifinals[1]), ["MISS", "MIA"])
        XCTAssertEqual(semifinals[1].topFeeder, "cfp-qf-3", "Ole Miss came through the Sugar Bowl")
        XCTAssertEqual(semifinals[1].bottomFeeder, "cfp-qf-2")

        let final = try XCTUnwrap(bracket.matchup(id: "cfp-final"))
        XCTAssertEqual(abbreviations(final), ["IU", "MIA"])
        XCTAssertEqual([final.top.score, final.bottom.score], ["27", "21"])
        XCTAssertFalse(bracket.allMatchups.contains { $0.top.isProjected || $0.bottom.isProjected })
    }

    func testCFPFieldSetQuarterfinalsWaitOnFirstRound() throws {
        let bracket = CFPBracketBuilder.build(season: 2026, events: try events("cfb_postseason_2026.json"),
                                              rankings: try rankings2026())
        XCTAssertEqual(bracket.phase, .set)
        let firstRound = bracket.rounds[0].matchups
        XCTAssertEqual(firstRound.map { abbreviations($0) },
                       [["BYU", "IU"], ["TEX", "BOIS"], ["MIA", "TTU"], ["TENN", "IOWA"]])
        XCTAssertTrue(firstRound.allSatisfy { $0.isSet && $0.eventID != nil })

        let quarterfinals = bracket.rounds[1].matchups
        XCTAssertEqual(quarterfinals.map { $0.top.team?.abbreviation }, ["UGA", "WAKE", "UTAH", "ND"])
        XCTAssertEqual(quarterfinals.map(\.title), ["Peach Bowl", "Rose Bowl", "Fiesta Bowl", "Cotton Bowl"])
        XCTAssertNil(quarterfinals[0].bottom.team)
        XCTAssertEqual(quarterfinals[0].bottom.placeholder, "#8/#9 winner")
        XCTAssertEqual(quarterfinals[0].eventID, "401874342")

        // Semifinal bowls aren't tied to a half yet: placed by date.
        let semifinals = bracket.rounds[2].matchups
        XCTAssertEqual(semifinals.map(\.title), ["Orange Bowl", "Sugar Bowl"])
        XCTAssertEqual(semifinals[0].top.placeholder, "Peach Bowl winner")
        XCTAssertEqual(bracket.matchup(id: "cfp-final")?.eventID, "401874322")
        XCTAssertEqual(bracket.rounds[0].startDate, "2026-12-19T01:00Z")
    }

    func testCFPProjectionFromCommitteeRankings() throws {
        var rankings = try rankings2026()
        rankings.polls.removeAll { $0.id == "22" }
        let bracket = CFPBracketBuilder.build(season: 2026, events: [], rankings: rankings)
        XCTAssertEqual(bracket.phase, .projected)
        let first = bracket.rounds[0].matchups[0]
        XCTAssertEqual(abbreviations(first), ["BYU", "IU"])
        XCTAssertTrue(first.top.isProjected)
        // The committee's #12 (USC), not the seeded #12 (Boise State, an auto bid).
        XCTAssertEqual(bracket.matchup(id: "cfp-r1-5v12")?.bottom.team?.abbreviation, "USC")
    }

    func testCFPWithNothingKnownIsTBD() {
        let bracket = CFPBracketBuilder.build(season: 2027, events: [], rankings: nil)
        XCTAssertEqual(bracket.phase, .tbd)
        XCTAssertEqual(bracket.rounds[0].matchups[0].top.placeholder, "#8 seed")
    }

    func testBowlNames() {
        XCTAssertEqual(CFPBracketBuilder.bowlName("College Football Playoff Quarterfinal at the Rose Bowl Presented by Prudential"), "Rose Bowl")
        XCTAssertEqual(CFPBracketBuilder.bowlName("College Football Playoff Quarterfinal at the Goodyear Cotton Bowl Classic"), "Cotton Bowl")
        XCTAssertEqual(CFPBracketBuilder.bowlName("College Football Playoff Semifinal at the Chick-fil-A Peach Bowl"), "Peach Bowl")
        XCTAssertNil(CFPBracketBuilder.bowlName("College Football Playoff First Round Game"))
    }
}
