@testable import App
import XCTest
import Logging
import SportsCalModel

/// The app follows games by the schedule's ID — TheSportsDB's for most team sports
/// (49ers @ Chargers is `2475582`) — while the live board, and so every push job,
/// names them by ESPN's (`401873124`). `EventAliasStore` bridges the two; these tests
/// pin that a schedule-ID follow starts a Live Activity, that it still fires once,
/// and that APNSJob updates find a schedule-ID activity.
final class EventAliasTests: XCTestCase {

    private var kv: InMemoryKeyValueStore!
    private var apns: MockAPNSClient!
    private var clock: MutableClock!
    private let logger = Logger(label: "test.event-alias")

    private let tsdbID = "2475582"
    private let espnID = "401873124"
    private let kickoff = Date(timeIntervalSince1970: 1_797_999_300)   // Dec 2026, a Thursday night

    override func setUp() async throws {
        clock = MutableClock()
        kv = InMemoryKeyValueStore(clock: clock)
        apns = MockAPNSClient()
    }

    /// The board's copy: ESPN event ID, team IDs already translated to TheSportsDB's.
    private func espnGame(status: String = "in") -> Game {
        TestGameFactory.make(idEvent: espnID, idLeague: "4391", idHomeTeam: "135908", idAwayTeam: "134948",
                             strHomeTeam: "Los Angeles Chargers", strAwayTeam: "San Francisco 49ers",
                             strStatus: status, isoDate: kickoff)
    }

    /// The schedule's copy of the same game.
    private func scheduleGame(id: String? = nil, kickoff: Date? = nil) -> Game {
        TestGameFactory.make(idEvent: id ?? tsdbID, idLeague: "4391", idHomeTeam: "135908", idAwayTeam: "134948",
                             strHomeTeam: "Los Angeles Chargers", strAwayTeam: "San Francisco 49ers",
                             strStatus: "NS", isoDate: kickoff ?? self.kickoff)
    }

    private func seedInstall(installID: String = "i1", token: String = "t1",
                             favorites: [String] = [], eventIDs: [String] = []) async throws -> PushToStartInstall {
        let install = PushToStartInstall(installID: installID, token: token, favorites: favorites,
                                         eventIDs: eventIDs, environment: .production)
        try await kv.setJSON("PushToStartByInstall-" + installID, value: install, ttl: nil)
        try await kv.setString("PushToStartTokenIndex-" + token, value: installID, ttl: nil)
        return install
    }

    // MARK: - Resolution

    func test_eventAliases_pairsTheLiveGameWithItsScheduleID() {
        let job = ESPNFetchJob()
        let aliases = job.eventAliases(
            wanted: [espnID],
            live: TestGameFactory.liveScore(nfl: [espnGame()]),
            schedule: TestGameFactory.liveScore(nfl: [scheduleGame()]),
            resolver: TeamAliasResolver(teams: []),
            now: kickoff.addingTimeInterval(60)
        )
        XCTAssertEqual(aliases, [espnID: [tsdbID]])
    }

    func test_eventAliases_ignoresRowsOutsideTheWindowAndTheGameItself() {
        let job = ESPNFetchJob()
        let lastSeason = scheduleGame(id: "1999999", kickoff: kickoff.addingTimeInterval(-300 * 24 * 3600))
        let espnBackfilled = scheduleGame(id: espnID)   // the ESPN backfill row: same ID, nothing to alias
        let aliases = job.eventAliases(
            wanted: [espnID],
            live: TestGameFactory.liveScore(nfl: [espnGame()]),
            schedule: TestGameFactory.liveScore(nfl: [lastSeason, espnBackfilled]),
            resolver: TeamAliasResolver(teams: []),
            now: kickoff.addingTimeInterval(60)
        )
        XCTAssertTrue(aliases.isEmpty)
    }

    func test_resolveEventAliases_recordsForOtherReaders_andRecordsMisses() async {
        let job = ESPNFetchJob()
        let espnOnly = TestGameFactory.make(idEvent: "401999999", idLeague: "4391", strHomeTeam: "Nowhere",
                                            strAwayTeam: "Elsewhere", strStatus: "in", isoDate: kickoff)
        let live = TestGameFactory.liveScore(nfl: [espnGame(), espnOnly])
        let resolved = await job.resolveEventAliases(
            live: live, schedule: TestGameFactory.liveScore(nfl: [scheduleGame()]),
            resolver: TeamAliasResolver(teams: []), kv: kv, isDebug: false, now: kickoff.addingTimeInterval(60)
        )
        XCTAssertEqual(resolved[espnID], [tsdbID])
        XCTAssertEqual(resolved["401999999"], [])

        let stored = await EventAliasStore.load([espnID, "401999999"], kv: kv, isDebug: false)
        XCTAssertEqual(stored[espnID], [tsdbID])
        XCTAssertEqual(stored["401999999"], [], "a miss is recorded so it isn't re-matched every tick")

        // The miss expires sooner than a hit, so a late schedule row gets picked up.
        clock.advance(by: EventAliasStore.missTTL + 1)
        let later = await EventAliasStore.load([espnID, "401999999"], kv: kv, isDebug: false)
        XCTAssertEqual(later[espnID], [tsdbID])
        XCTAssertNil(later["401999999"])
    }

    // MARK: - Push-to-start, transition path

    func test_scheduleIDFollow_firesForTheESPNGame() async throws {
        _ = try await seedInstall(eventIDs: [tsdbID])
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], aliases: [espnID: [tsdbID]],
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertEqual(apns.recorded.count, 1)
        XCTAssertEqual(apns.recorded.first?.kind, .start)
        XCTAssertEqual(apns.recorded.first?.attributes?.eventID, espnID, "the activity carries the board's ID")
    }

    func test_scheduleIDFollow_readsRecordedAliasesWhenNoneArePassed() async throws {
        _ = try await seedInstall(eventIDs: [tsdbID])
        await EventAliasStore.record([espnID: [tsdbID]], kv: kv, isDebug: false)
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertEqual(apns.recorded.count, 1)
    }

    func test_withoutAnAlias_aScheduleIDFollowStillDoesNotMatch() async throws {
        _ = try await seedInstall(eventIDs: [tsdbID])
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], aliases: [:],
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertTrue(apns.recorded.isEmpty)
    }

    func test_favoriteAndScheduleIDAndESPNID_sendOnce() async throws {
        _ = try await seedInstall(favorites: ["San Francisco 49ers"], eventIDs: [tsdbID, espnID])
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], aliases: [espnID: [tsdbID]],
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        // A second tick (or the other replica) must not push it again either.
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], aliases: [espnID: [tsdbID]],
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertEqual(apns.recorded.count, 1)
    }

    // MARK: - Push-to-start, already-live path

    func test_alreadyLive_scheduleIDFollow_starts_andDedupesWithTheTransitionPath() async throws {
        let install = try await seedInstall(eventIDs: [tsdbID])
        await EventAliasStore.record([espnID: [tsdbID]], kv: kv, isDebug: false)
        await ESPNFetchJob.sendStartsForAlreadyLiveGames(
            install: install, liveGames: [espnGame()], environment: .production,
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertEqual(apns.recorded.count, 1)
        await ESPNFetchJob.runPushToStartPhase(
            newlyStarted: [espnGame()], aliases: [espnID: [tsdbID]],
            kv: kv, apns: apns, clock: clock, isDebug: false, logger: logger
        )
        XCTAssertEqual(apns.recorded.count, 1, "both paths claim the ESPN ID")
    }

    // MARK: - APNSJob update matching

    func test_matchEvent_findsAScheduleIDActivityByAlias() {
        let board = [espnGame()]
        let registration = APNSRegistration(eventID: tsdbID, homeTeam: "LA Chargers", awayTeam: "SF 49ers")
        XCTAssertNil(APNSJob.matchEvent(events: board, registration: registration), "names differ, no alias: no match")
        let byAlias = EventAliasStore.gamesByAlias(board, aliases: [espnID: [tsdbID]])
        XCTAssertEqual(APNSJob.matchEvent(events: board, registration: registration, gamesByAlias: byAlias)?.idEvent, espnID)
    }
}
