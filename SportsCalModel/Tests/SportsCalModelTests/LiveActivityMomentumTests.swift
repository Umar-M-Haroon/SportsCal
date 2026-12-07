import XCTest
@testable import SportsCalModel

/// The Momentum style's game history: built a change at a time, bounded in size,
/// stable when nothing changed (so it never causes a push on its own).
final class LiveActivityMomentumTests: XCTestCase {

    func test_firstPointSeedsBothSeries() {
        let momentum = LiveActivityMomentum.advancing(nil, homeScore: 3, awayScore: 0, homeWinPct: 61)
        XCTAssertEqual(momentum.margin, [3])
        XCTAssertEqual(momentum.homeWinPct, [61])
        XCTAssertNil(momentum.winProbabilitySeries, "one point isn't a line")
    }

    func test_unchangedValuesReturnTheSameState() {
        let first = LiveActivityMomentum.advancing(nil, homeScore: 1, awayScore: 0, homeWinPct: 55)
        let again = LiveActivityMomentum.advancing(first, homeScore: 1, awayScore: 0, homeWinPct: 55)
        XCTAssertEqual(first, again)
        // A tick without win probability keeps the last one rather than adding a point.
        XCTAssertEqual(LiveActivityMomentum.advancing(first, homeScore: 1, awayScore: 0, homeWinPct: nil), first)
    }

    func test_soccerBuildsAMarginLineWithoutWinProbability() {
        var momentum: LiveActivityMomentum?
        for (home, away) in [(0, 0), (1, 0), (1, 1), (2, 1)] {
            momentum = .advancing(momentum, homeScore: home, awayScore: away, homeWinPct: nil)
        }
        XCTAssertEqual(momentum?.margin, [0, 1, 0, 1])
        XCTAssertNil(momentum?.homeWinPct)
        XCTAssertNil(momentum?.winProbabilitySeries)
        XCTAssertEqual(momentum?.marginSeries, [0, 1, 0, 1])
    }

    func test_winProbabilityStartingMidGameAlignsToTheEnd() {
        var momentum = LiveActivityMomentum.advancing(nil, homeScore: 0, awayScore: 0, homeWinPct: nil)
        momentum = .advancing(momentum, homeScore: 2, awayScore: 0, homeWinPct: nil)
        momentum = .advancing(momentum, homeScore: 2, awayScore: 0, homeWinPct: 60)
        momentum = .advancing(momentum, homeScore: 2, awayScore: 3, homeWinPct: 45)
        XCTAssertEqual(momentum.margin, [0, 2, 2, -1])
        XCTAssertEqual(momentum.homeWinPct, [60, 45])
    }

    func test_staysBoundedAndKeepsTheLatestPoint() {
        var momentum: LiveActivityMomentum?
        for change in 1...500 {
            momentum = .advancing(momentum, homeScore: change, awayScore: 0, homeWinPct: change % 101)
        }
        let result = try! XCTUnwrap(momentum)
        XCTAssertLessThanOrEqual(result.margin.count, LiveActivityMomentum.capacity)
        XCTAssertGreaterThan(result.margin.count, LiveActivityMomentum.capacity / 2)
        XCTAssertEqual(result.margin.last, 500)
        XCTAssertEqual(result.homeWinPct?.last, 500 % 101)
        XCTAssertEqual(result.margin.count, result.homeWinPct?.count)
        XCTAssertEqual(result.margin, result.margin.sorted(), "points stay in game order")
        // Comfortably inside the 4KB push budget.
        let bytes = try! JSONEncoder().encode(result).count
        XCTAssertLessThan(bytes, 300)
    }

    func test_decodesWithoutOptionalFields() throws {
        let decoded = try JSONDecoder().decode(LiveActivityMomentum.self, from: Data(#"{"margin":[0,1]}"#.utf8))
        XCTAssertEqual(decoded.marginSeries, [0, 1])
        XCTAssertNil(decoded.stride)
    }
}
