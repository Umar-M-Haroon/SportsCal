//
//  TrialSummaryTests.swift
//  SportsCalTests
//

import XCTest
@testable import Scoreline

final class TrialSummaryTests: XCTestCase {

    private let day: TimeInterval = 86_400
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "TrialSummaryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func trial(length: TimeInterval, start: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> TrialStatus {
        TrialStatus(startDate: start, endDate: start.addingTimeInterval(length), willRenew: true, productIdentifier: "annual")
    }

    func testTwoWeekTrialOpensOnDayTen() {
        let t = trial(length: 14 * day)
        XCTAssertFalse(TrialSummaryPolicy.isInWindow(t, now: t.startDate.addingTimeInterval(9 * day)))
        XCTAssertTrue(TrialSummaryPolicy.isInWindow(t, now: t.startDate.addingTimeInterval(10 * day)))
        XCTAssertTrue(TrialSummaryPolicy.isInWindow(t, now: t.endDate.addingTimeInterval(-60)))
        XCTAssertFalse(TrialSummaryPolicy.isInWindow(t, now: t.endDate), "never after the trial ended")
    }

    func testShortTrialsScaleAndTinyOnesNeverShow() {
        let week = trial(length: 7 * day)
        XCTAssertFalse(TrialSummaryPolicy.isInWindow(week, now: week.startDate.addingTimeInterval(4 * day)))
        XCTAssertTrue(TrialSummaryPolicy.isInWindow(week, now: week.startDate.addingTimeInterval(5 * day)))
        let tiny = trial(length: 2 * day)
        XCTAssertFalse(TrialSummaryPolicy.isInWindow(tiny, now: tiny.endDate.addingTimeInterval(-3600)))
    }

    func testOfferedOncePerTrial() {
        let t = trial(length: 14 * day)
        let now = t.startDate.addingTimeInterval(11 * day)
        XCTAssertTrue(TrialSummaryPolicy.shouldOffer(t, now: now, defaults: defaults))
        TrialSummaryPolicy.markShown(t, defaults: defaults)
        XCTAssertFalse(TrialSummaryPolicy.shouldOffer(t, now: now, defaults: defaults))
        XCTAssertFalse(TrialSummaryPolicy.shouldOffer(nil, now: now, defaults: defaults))
    }

    func testLedgerDedupesAndCountsOnlyTheTrial() {
        let t = trial(length: 14 * day)
        ProUsageLedger.note(.alert, id: "before", at: t.startDate.addingTimeInterval(-day), defaults: defaults)
        ProUsageLedger.note(.alert, id: "a", at: t.startDate.addingTimeInterval(day), defaults: defaults)
        ProUsageLedger.note(.alert, id: "a", at: t.startDate.addingTimeInterval(2 * day), defaults: defaults)
        ProUsageLedger.note(.alert, id: "b", at: t.startDate.addingTimeInterval(3 * day), defaults: defaults)
        ProUsageLedger.note(.reminder, id: "r", at: t.startDate.addingTimeInterval(day), defaults: defaults)

        let summary = TrialSummary.counted(for: t, renewalPrice: "$9.99/year", defaults: defaults)
        XCTAssertEqual(summary.alerts, 2)
        XCTAssertEqual(summary.reminders, 1)
        XCTAssertEqual(summary.liveActivities, 0)
        XCTAssertFalse(summary.isEmpty)
    }

    func testFeatureRawValuesMatchServerAllowList() {
        // Mirrors `ClientTelemetryEvent.reachFeatures` on the server.
        let server: Set<String> = [
            "game_detail", "browse", "calendar", "team_page", "league_hub", "match_centre",
            "playoff_bracket", "fantasy", "themes", "share_card", "menu_bar",
        ]
        XCTAssertEqual(Set(MonetizationTelemetry.Feature.allCases.map(\.rawValue)), server)
    }
}
