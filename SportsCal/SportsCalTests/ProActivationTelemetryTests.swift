import XCTest
@testable import Scoreline

/// Only paywall purchases count as sales; restores and other-device syncs don't.
final class ProActivationTelemetryTests: XCTestCase {
    func testPaywallPurchaseIsASale() {
        let ctx = ["plan": "annual", "trigger": "menu_bar"]
        let paid = MonetizationTelemetry.activationEvent(paywallContext: ctx, restoring: false, isTrial: false)
        XCTAssertEqual(paid.event, "purchase_completed")
        XCTAssertEqual(paid.fields, ctx)
        let trial = MonetizationTelemetry.activationEvent(paywallContext: ctx, restoring: false, isTrial: true)
        XCTAssertEqual(trial.event, "trial_started")
    }

    func testSyncOnAnotherDeviceIsNotASale() {
        let r = MonetizationTelemetry.activationEvent(paywallContext: nil, restoring: false, isTrial: false)
        XCTAssertEqual(r.event, "pro_activated")
        XCTAssertEqual(r.fields, ["via": "sync", "period": "paid"])
    }

    func testRestoreIsNotASale() {
        let r = MonetizationTelemetry.activationEvent(paywallContext: nil, restoring: true, isTrial: true)
        XCTAssertEqual(r.event, "pro_activated")
        XCTAssertEqual(r.fields, ["via": "restore", "period": "trial"])
    }
}
