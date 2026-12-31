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


/// The playoff helpers (NFL postseason, College Football Playoff) and the shared
/// reconcile that unions every helper's games.
final class PlayoffAutoFollowTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

    private func game(_ id: String, league: Leagues, phase: SeasonPhase? = nil, headline: String? = nil,
                      home: String? = nil, away: String? = nil, iso: String = "2027-01-10T21:30:00Z",
                      status: String = "pre") -> Game {
        Game(idEvent: id, idLeague: "\(league.rawValue)", strHomeTeam: home ?? "Home \(id)",
             strAwayTeam: away ?? "Away \(id)", strStatus: status, isoDate: ISO8601DateFormatter().date(from: iso),
             playoff: headline.map { PlayoffContext(seriesTitle: $0) }, seasonPhase: phase)
    }

    // MARK: Postseason detection

    func testNFLPostseasonGamesAreNFLPlayoffs() {
        XCTAssertEqual(PlayoffFollow.kind(for: game("wc", league: .nfl, phase: .postseason)), .nfl)
        // ESPN-built rows carry the headline too; the phase is what counts.
        XCTAssertEqual(PlayoffFollow.kind(for: game("sb", league: .nfl, phase: .postseason, headline: "Super Bowl LXI")), .nfl)
        // No stamped phase, but a playoff context: resolvedSeasonPhase reads it as postseason.
        XCTAssertEqual(PlayoffFollow.kind(for: game("div", league: .nfl, headline: "AFC Divisional Playoffs")), .nfl)
    }

    func testRegularSeasonPreseasonAndProBowlAreNot() {
        XCTAssertNil(PlayoffFollow.kind(for: game("w17", league: .nfl)))
        XCTAssertNil(PlayoffFollow.kind(for: game("w17r", league: .nfl, phase: .regular)))
        XCTAssertNil(PlayoffFollow.kind(for: game("hof", league: .nfl, phase: .preseason)))
        XCTAssertNil(PlayoffFollow.kind(for: game("pb", league: .nfl, phase: .postseason, headline: "Pro Bowl Games")))
        XCTAssertNil(PlayoffFollow.kind(for: game("pb2", league: .nfl, phase: .postseason, home: "NFC", away: "AFC")))
        // Other leagues' postseasons don't count.
        XCTAssertNil(PlayoffFollow.kind(for: game("nba", league: .nba, phase: .postseason)))
    }

    // MARK: CFP vs other bowls

    func testCFPGamesByHeadline() {
        let headlines = [
            "College Football Playoff First Round Game",
            "College Football Playoff Quarterfinal at the Rose Bowl Presented by Prudential",
            "College Football Playoff Semifinal at the Capital One Orange Bowl",
            "College Football Playoff National Championship Presented by AT&T",
        ]
        for (index, headline) in headlines.enumerated() {
            XCTAssertEqual(PlayoffFollow.kind(for: game("cfp\(index)", league: .ncaaf, phase: .postseason, headline: headline)),
                           .cfp, headline)
        }
    }

    func testOtherBowlsAndRegularCollegeGamesAreNotCFP() {
        XCTAssertNil(PlayoffFollow.kind(for: game("mayo", league: .ncaaf, phase: .postseason, headline: "Duke's Mayo Bowl")))
        XCTAssertNil(PlayoffFollow.kind(for: game("rose-old", league: .ncaaf, phase: .postseason, headline: "Rose Bowl Game Presented by Prudential")))
        // A postseason college game with no headline at all (e.g. a TheSportsDB-only row).
        XCTAssertNil(PlayoffFollow.kind(for: game("bowl", league: .ncaaf, phase: .postseason)))
        XCTAssertNil(PlayoffFollow.kind(for: game("conf", league: .ncaaf, headline: nil)))
        // The CFP toggle never picks up an NFL game, nor the NFL one a CFP game.
        XCTAssertNotEqual(PlayoffFollow.kind(for: game("cfpnfl", league: .nfl, phase: .postseason,
                                                       headline: "College Football Playoff Semifinal")), .cfp)
    }

    // MARK: Event IDs

    func testEventIDsPerPickedPlayoffSkippingFinishedGames() {
        let games = [
            game("wc", league: .nfl, phase: .postseason),
            game("wcDone", league: .nfl, phase: .postseason, iso: "2026-12-10T21:30:00Z", status: "post"),
            game("w18", league: .nfl, phase: .regular),
            game("qf", league: .ncaaf, phase: .postseason, headline: "College Football Playoff Quarterfinal at the Rose Bowl"),
            game("mayo", league: .ncaaf, phase: .postseason, headline: "Duke's Mayo Bowl"),
            // Matchup not set yet: still followed by its event ID.
            game("tbd", league: .nfl, phase: .postseason, home: "TBD", away: "TBD"),
        ]
        XCTAssertEqual(PlayoffAutoFollow.eventIDs(in: games, playoffs: [.nfl], now: now), ["wc", "tbd"])
        XCTAssertEqual(PlayoffAutoFollow.eventIDs(in: games, playoffs: [.cfp], now: now), ["qf"])
        XCTAssertEqual(PlayoffAutoFollow.eventIDs(in: games, playoffs: [], now: now), [])
    }

    func testWantedUnionsPrimetimeAndPlayoffs() {
        // A Saturday-night Wild Card game is a playoff game but not prime-time (no Saturday slot);
        // a Sunday-night Wild Card game is both.
        let games = [
            game("satWC", league: .nfl, phase: .postseason, iso: "2027-01-10T01:15:00Z"),
            game("sunWC", league: .nfl, phase: .postseason, iso: "2027-01-11T01:20:00Z"),
            game("snf", league: .nfl, phase: .regular, iso: "2026-12-21T01:20:00Z"),
        ]
        XCTAssertEqual(AutoFollowHelpers.wantedEventIDs(in: games, slots: [.sunday], playoffs: [], now: now), ["sunWC", "snf"])
        XCTAssertEqual(AutoFollowHelpers.wantedEventIDs(in: games, slots: [], playoffs: [.nfl], now: now), ["satWC", "sunWC"])
        XCTAssertEqual(AutoFollowHelpers.wantedEventIDs(in: games, slots: [.sunday], playoffs: [.nfl], now: now),
                       ["satWC", "sunWC", "snf"])
    }

    // MARK: Multi-helper reconcile

    func testSwitchingOneHelperOffKeepsGamesAnotherHelperStillWants() {
        let games = [
            game("satWC", league: .nfl, phase: .postseason, iso: "2027-01-10T01:15:00Z"),
            game("sunWC", league: .nfl, phase: .postseason, iso: "2027-01-11T01:20:00Z"),
            game("snf", league: .nfl, phase: .regular, iso: "2026-12-21T01:20:00Z"),
            game("manual", league: .nfl, phase: .postseason, iso: "2027-01-11T18:00:00Z"),
        ]
        let known = Set(games.compactMap(\.idEvent))

        // Both on; "manual" (also a playoff game) was followed by hand beforehand.
        let both = AutoFollowHelpers.wantedEventIDs(in: games, slots: [.sunday], playoffs: [.nfl], now: now)
        let first = AutoFollowHelpers.reconcile(followed: ["manual"], added: [], wanted: both, known: known)
        XCTAssertEqual(first.followed, ["manual", "satWC", "sunWC", "snf"])
        XCTAssertEqual(first.added, ["satWC", "sunWC", "snf"])

        // NFL Playoffs off: the Saturday game goes; the Sunday-night one stays for prime-time;
        // the hand-picked one is untouched.
        let primetimeOnly = AutoFollowHelpers.wantedEventIDs(in: games, slots: [.sunday], playoffs: [], now: now)
        let second = AutoFollowHelpers.reconcile(followed: first.followed, added: first.added,
                                                 wanted: primetimeOnly, known: known)
        XCTAssertEqual(second.followed, ["manual", "sunWC", "snf"])
        XCTAssertEqual(second.added, ["sunWC", "snf"])

        // Prime-time off too: everything the helpers own goes, the hand-picked game stays.
        let third = AutoFollowHelpers.reconcile(followed: second.followed, added: second.added, wanted: [], known: known)
        XCTAssertEqual(third.followed, ["manual"])
        XCTAssertEqual(third.added, [])
    }

    func testHandUnfollowedHelperGameIsNotOwnedAnymore() {
        // The user removed "sunWC" by hand from a helper-added set: it drops out of `added`
        // (intersection with followed) and the next pass re-adds it only while wanted.
        let r = AutoFollowHelpers.reconcile(followed: ["snf"], added: ["sunWC", "snf"], wanted: ["snf"],
                                            known: ["sunWC", "snf"])
        XCTAssertEqual(r.followed, ["snf"])
        XCTAssertEqual(r.added, ["snf"])
    }
}

/// One install sent ~1,500 push-to-start registrations in a day: every schedule fetch
/// added another token listener and observers. Identical registrations now collapse.
final class PushToStartDedupeTests: XCTestCase {
    private let payload = PushToStartPayload(favorites: ["Colorado Avalanche"], eventIDs: ["1"])

    func testIdenticalRegistrationIsSkippedWithinTheRepeatInterval() {
        let key = PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: false)
        let sent = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(PushToStartRegistrationPlanner.shouldSend(key: key, last: (key, sent), now: sent.addingTimeInterval(1)))
        XCTAssertFalse(PushToStartRegistrationPlanner.shouldSend(key: key, last: (key, sent), now: sent.addingTimeInterval(3600)))
    }

    func testIdenticalRegistrationGoesAgainAfterTheRepeatInterval() {
        let key = PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: false)
        let sent = Date(timeIntervalSince1970: 1_000_000)
        let later = sent.addingTimeInterval(PushToStartRegistrationPlanner.repeatInterval)
        XCTAssertTrue(PushToStartRegistrationPlanner.shouldSend(key: key, last: (key, sent), now: later))
    }

    func testFirstRegistrationAlwaysGoes() {
        let key = PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: false)
        XCTAssertTrue(PushToStartRegistrationPlanner.shouldSend(key: key, last: nil, now: Date()))
    }

    func testAnyChangeSendsAtOnce() {
        let sent = Date()
        let base = PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: false)
        let changes = [
            PushToStartRegistrationPlanner.key(token: "def", payload: payload, collegeFootball: false),
            PushToStartRegistrationPlanner.key(token: "abc", payload: PushToStartPayload(favorites: ["Colorado Avalanche", "Denver Nuggets"], eventIDs: ["1"]), collegeFootball: false),
            PushToStartRegistrationPlanner.key(token: "abc", payload: PushToStartPayload(favorites: ["Colorado Avalanche"], eventIDs: []), collegeFootball: false),
            PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: true),
            PushToStartRegistrationPlanner.key(token: "abc", payload: payload, collegeFootball: false, server: "http://localhost/v2025"),
        ]
        for key in changes {
            XCTAssertNotEqual(key, base)
            XCTAssertTrue(PushToStartRegistrationPlanner.shouldSend(key: key, last: (base, sent), now: sent.addingTimeInterval(1)))
        }
    }
}

/// The Auto-Follow buttons read `isAutoFollowing` inline; it lives in the app group
/// rather than a stored property, so it must register with Observation by hand or the
/// button only flips after the view is rebuilt (the "press back and go in again" bug).
@MainActor
final class AutoFollowObservationTests: XCTestCase {
    private let suite = UserDefaults(suiteName: "group.Komodo.SportsCal")
    private var saved: [String]?

    override func setUp() async throws {
        saved = suite?.stringArray(forKey: "autoFollowEventIDs")
    }

    override func tearDown() async throws {
        suite?.set(saved, forKey: "autoFollowEventIDs")
    }

    private func expectChange(_ storage: UserDefaultStorage, eventID: String,
                              file: StaticString = #filePath, line: UInt = #line,
                              _ mutate: () -> Void) {
        var changed = false
        withObservationTracking {
            _ = storage.isAutoFollowing(eventID)
        } onChange: {
            changed = true
        }
        mutate()
        XCTAssertTrue(changed, "isAutoFollowing didn't notify its observers", file: file, line: line)
    }

    func testAddAndRemoveNotifyObservers() {
        let storage = UserDefaultStorage()
        let id = "observation-test-\(UUID().uuidString)"
        expectChange(storage, eventID: id) { storage.addAutoFollow(id) }
        XCTAssertTrue(storage.isAutoFollowing(id))
        expectChange(storage, eventID: id) { storage.removeAutoFollow(id) }
        XCTAssertFalse(storage.isAutoFollowing(id))
    }

    func testExternalWriteNotifiesObservers() async {
        let storage = UserDefaultStorage()
        let id = "observation-test-\(UUID().uuidString)"
        let notified = expectation(description: "external write observed")
        withObservationTracking {
            _ = storage.isAutoFollowing(id)
        } onChange: {
            notified.fulfill()
        }
        // What TrackGameIntent / the widget's intent do: write the key directly.
        suite?.set((saved ?? []) + [id], forKey: "autoFollowEventIDs")
        await fulfillment(of: [notified], timeout: 2)
        XCTAssertTrue(storage.isAutoFollowing(id))
    }
}
