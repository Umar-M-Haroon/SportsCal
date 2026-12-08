import XCTest
import SportsCalModel
@testable import Scoreline

/// Pins the client half of the push-to-start handshake: the registration
/// decision (PushToStartRegistrationPlanner) and the wire format of the
/// registration request that the server's `PushToStartRegistration` decoder
/// and install-keyed dedup depend on. The server half is pinned by
/// RegistrationCodableTests + RoutesTests in the Vapor package.
final class PushToStartRegistrationTests: XCTestCase {

    // MARK: - Planner

    func testNilWhenNothingToRegister() {
        XCTAssertNil(PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: true, favoriteTeams: [], autoFollowEventIDs: []))
        XCTAssertNil(PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: false, favoriteTeams: ["Lakers"], autoFollowEventIDs: []))
    }

    func testFavoritesSuppressedWhenToggleOff_eventIDsStillRegister() {
        let payload = PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: false,
            favoriteTeams: ["Lakers"],
            autoFollowEventIDs: ["evt1"]
        )
        XCTAssertEqual(payload, PushToStartPayload(favorites: [], eventIDs: ["evt1"]))
    }

    func testFavoritesAndEventsBothIncluded() {
        let payload = PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: true,
            favoriteTeams: ["Lakers", "Celtics"],
            autoFollowEventIDs: ["evt2", "evt1"]
        )
        XCTAssertEqual(payload, PushToStartPayload(
            favorites: ["Celtics", "Lakers"],
            eventIDs: ["evt1", "evt2"]
        ))
    }

    func testFavoritesOnly() {
        let payload = PushToStartRegistrationPlanner.payload(
            autoFollowFavorites: true,
            favoriteTeams: ["Lakers"],
            autoFollowEventIDs: []
        )
        XCTAssertEqual(payload, PushToStartPayload(favorites: ["Lakers"], eventIDs: []))
    }

    // MARK: - Request wire format

    private func bodyJSON(of request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRegistrationRequestShape() async throws {
        let request = try await NetworkHandler.pushToStartRegistrationRequest(
            token: "tok-A", favorites: ["Lakers"], eventIDs: ["evt1"])

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertTrue(request.url!.path.hasSuffix("/pushToStart/register"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-API-Key"))

        // Tests run on the Simulator, which only mints sandbox tokens, whatever the
        // signing (an ad-hoc build embeds no profile). The server routes to the
        // matching APNS gateway off this header.
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-APNS-Env"), "sandbox")

        let body = try bodyJSON(of: request)
        XCTAssertEqual(body["token"] as? String, "tok-A")
        XCTAssertEqual(body["favorites"] as? [String], ["Lakers"])
        XCTAssertEqual(body["eventIDs"] as? [String], ["evt1"])
    }

    func testEventIDsKeyAbsentWhenEmpty() async throws {
        // The server decodes `eventIDs` as optional; an empty array and an
        // absent key are both valid, but absence is the pinned legacy shape.
        let request = try await NetworkHandler.pushToStartRegistrationRequest(
            token: "tok-A", favorites: ["Lakers"], eventIDs: [])

        let body = try bodyJSON(of: request)
        XCTAssertNil(body["eventIDs"])
        XCTAssertEqual(body["favorites"] as? [String], ["Lakers"])
    }

    func testInstallIDHeaderIsStableAcrossRequests() async throws {
        // The server keys all push-to-start state by install ID; a value that
        // changed between requests would orphan registrations (C7).
        let first = try await NetworkHandler.pushToStartRegistrationRequest(
            token: "tok-A", favorites: ["Lakers"], eventIDs: [])
        let second = try await NetworkHandler.pushToStartRegistrationRequest(
            token: "tok-B", favorites: ["Lakers"], eventIDs: [])

        let firstID = try XCTUnwrap(first.value(forHTTPHeaderField: "X-Install-ID"))
        let secondID = try XCTUnwrap(second.value(forHTTPHeaderField: "X-Install-ID"))
        XCTAssertFalse(firstID.isEmpty)
        XCTAssertEqual(firstID, secondID)
    }

    // MARK: - APNS environment detection

    /// Wraps an entitlements plist in a fake CMS container — the binary prefix the
    /// real `embedded.mobileprovision` has around the plain-text plist — to prove
    /// the parser slices the plist out rather than choking on the wrapper bytes.
    private func provisioningProfile(apsEnvironment: String?) -> Data {
        let entitlement = apsEnvironment.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
          <key>Entitlements</key>
          <dict>\(entitlement)</dict>
        </dict>
        </plist>
        """
        var data = Data([0x30, 0x82, 0x00, 0xFF, 0x06, 0x09]) // bogus PKCS#7 header bytes
        data.append(plist.data(using: .isoLatin1)!)
        data.append(Data([0x00, 0x01, 0x02]))                 // trailing signature bytes
        return data
    }

    /// A Release-from-Xcode build carries a `development` entitlement (sandbox
    /// token) even though `#if DEBUG` is false — must resolve to sandbox so the
    /// server picks the right gateway and APNS doesn't reject it as badDeviceToken.
    func testDevelopmentEntitlementResolvesToSandbox() {
        XCTAssertEqual(NetworkHandler.apnsEnvironment(fromProfile: provisioningProfile(apsEnvironment: "development")), "sandbox")
    }

    func testProductionEntitlementResolvesToProduction() {
        XCTAssertEqual(NetworkHandler.apnsEnvironment(fromProfile: provisioningProfile(apsEnvironment: "production")), "production")
    }

    func testMissingProfileDefaultsToProduction() {
        // App Store / TestFlight builds ship no embedded provisioning profile.
        XCTAssertEqual(NetworkHandler.apnsEnvironment(fromProfile: nil), "production")
    }

    func testMissingApsEntitlementDefaultsToProduction() {
        XCTAssertEqual(NetworkHandler.apnsEnvironment(fromProfile: provisioningProfile(apsEnvironment: nil)), "production")
    }

    func testGarbageProfileDataDefaultsToProduction() {
        XCTAssertEqual(NetworkHandler.apnsEnvironment(fromProfile: Data([0x00, 0x01, 0x02, 0x03])), "production")
    }
}

/// The prime-time football helper: which NFL games count as Thursday, Sunday and
/// Monday night, and how its follows merge with hand-picked ones.
final class PrimetimeAutoFollowTests: XCTestCase {
    private func game(_ id: String, _ iso: String, league: Leagues = .nfl, status: String = "NS") -> Game {
        Game(idEvent: id, idLeague: "\(league.rawValue)", strHomeTeam: "Home \(id)", strAwayTeam: "Away \(id)",
             strStatus: status, isoDate: ISO8601DateFormatter().date(from: iso))
    }

    func testNightWindowsInEasternTime() {
        XCTAssertEqual(PrimetimeSlot.slot(for: game("tnf", "2026-12-11T01:15:00Z")), .thursday)  // Thu 8:15pm ET
        XCTAssertEqual(PrimetimeSlot.slot(for: game("snf", "2026-12-14T01:20:00Z")), .sunday)    // Sun 8:20pm ET
        XCTAssertEqual(PrimetimeSlot.slot(for: game("mnf", "2026-12-15T01:15:00Z")), .monday)    // Mon 8:15pm ET
        XCTAssertEqual(PrimetimeSlot.slot(for: game("mnf2", "2026-12-15T00:15:00Z")), .monday)   // Mon 7:15pm ET doubleheader
    }

    func testDaytimeSaturdayAndOtherLeaguesAreNotPrimetime() {
        XCTAssertNil(PrimetimeSlot.slot(for: game("sun1", "2026-12-13T18:00:00Z")))              // Sun 1pm ET
        XCTAssertNil(PrimetimeSlot.slot(for: game("sun4", "2026-12-13T21:25:00Z")))              // Sun 4:25pm ET
        XCTAssertNil(PrimetimeSlot.slot(for: game("sat", "2026-12-20T01:15:00Z")))               // Sat 8:15pm ET
        XCTAssertNil(PrimetimeSlot.slot(for: game("nba", "2026-12-14T01:00:00Z", league: .nba)))
    }

    func testEventIDsOnlyPickedWindowsAndUnfinishedGames() {
        let games = [
            game("tnf", "2026-12-11T01:15:00Z"),
            game("snf", "2026-12-14T01:20:00Z"),
            game("snfDone", "2026-12-07T01:20:00Z", status: "FT"),
            game("mnf", "2026-12-15T01:15:00Z"),
        ]
        let now = ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z")!
        XCTAssertEqual(PrimetimeAutoFollow.eventIDs(in: games, slots: [.sunday, .monday], now: now), ["snf", "mnf"])
        XCTAssertEqual(PrimetimeAutoFollow.eventIDs(in: games, slots: [], now: now), [])
        // A not-started game that kicked off a day ago is stale, not upcoming.
        let later = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
        XCTAssertEqual(PrimetimeAutoFollow.eventIDs(in: games, slots: [.thursday], now: later), [])
    }

    func testReconcileAddsAndKeepsHandPickedFollows() {
        let r = PrimetimeAutoFollow.reconcile(followed: ["manual", "snf"], added: [], wanted: ["snf", "mnf"],
                                              known: ["manual", "snf", "mnf"])
        XCTAssertEqual(r.followed, ["manual", "snf", "mnf"])
        // "snf" was already followed by hand, so the helper doesn't own it.
        XCTAssertEqual(r.added, ["mnf"])
    }

    func testSwitchingOffUnfollowsOnlyOwnedGamesStillInTheSchedule() {
        let r = PrimetimeAutoFollow.reconcile(followed: ["manual", "snf", "mnf", "gone"], added: ["mnf", "gone"],
                                              wanted: [], known: ["manual", "snf", "mnf"])
        XCTAssertEqual(r.followed, ["manual", "snf", "gone"])
        XCTAssertEqual(r.added, ["gone"])
    }
}

