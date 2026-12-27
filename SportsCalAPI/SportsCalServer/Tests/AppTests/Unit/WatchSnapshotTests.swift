@testable import App
import XCTVapor
import Redis
import Crypto
import SportsCalModel

/// `/watch/snapshot`: a few days around the watch's today, live scores laid over the
/// schedule, each followed team's next game, slimmed; `/widget/schedule` unchanged.
final class WatchSnapshotTests: XCTestCase {
    // 2026-12-26 18:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_798_308_000)
    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86_400

    private func game(_ id: String, _ home: String, _ away: String, at date: Date,
                      status: String = "pre", league: String = "4387",
                      home score: String? = nil, away awayScore: String? = nil) -> Game {
        TestGameFactory.make(idEvent: id, idLeague: league, strHomeTeam: home, strAwayTeam: away,
                             intHomeScore: score, intAwayScore: awayScore, strStatus: status,
                             strTimestamp: ISO8601DateFormatter().string(from: date), isoDate: date)
    }

    private func query(_ configure: (inout WatchSnapshotQuery) -> Void = { _ in }) -> WatchSnapshotQuery {
        var q = WatchSnapshotQuery()
        configure(&q)
        return q
    }

    // MARK: - Window

    func testWindowFollowsTheWatchTimeZone() {
        // UTC-7: local "today" is Dec 26 07:00 UTC → Dec 27 07:00 UTC.
        let q = query { $0.utcOffset = -7 * 3600; $0.pastDays = 0; $0.aheadDays = 0 }
        let (start, end) = q.window(now: now)
        XCTAssertEqual(start, Date(timeIntervalSince1970: 1_798_243_200 + 7 * 3600))
        XCTAssertEqual(end.timeIntervalSince(start), day)

        let lateTonightLocal = game("A", "Lakers", "Celtics", at: start.addingTimeInterval(23 * hour))
        let tomorrowLocal = game("B", "Lakers", "Celtics", at: end.addingTimeInterval(hour))
        let ids = WatchSnapshotBuilder.games(fixtures: [lateTonightLocal, tomorrowLocal], live: [], query: q, now: now)
            .compactMap(\.idEvent)
        XCTAssertEqual(ids, ["A"])
    }

    func testQueryBoundsAndParsing() throws {
        let app = Application(.testing)
        defer { app.shutdown() }
        let req = Request(application: app, url: URI(string: "/x?sports=hockey,basketball,curling&tz=999999&past=9&ahead=-1&limit=5000&scope=live&cricket=1"), on: app.eventLoopGroup.next())
        let q = WatchSnapshotQuery(query: req.query)
        XCTAssertEqual(q.sports, [.hockey, .basketball])
        XCTAssertEqual(q.utcOffset, 14 * 3600)
        XCTAssertEqual(q.pastDays, WatchSnapshotQuery.maxPastDays)
        XCTAssertEqual(q.aheadDays, 0)
        XCTAssertEqual(q.limit, WatchSnapshotQuery.maxLimit)
        XCTAssertTrue(q.liveOnly)
        XCTAssertEqual(Set(q.wireKeys), [.nhl, .nba])
    }

    func testWireKeysFollowOptIns() {
        XCTAssertFalse(query().wireKeys.contains(.cricket), "cricket is opt-in like /widget/schedule")
        XCTAssertFalse(query().wireKeys.contains(.ncaaf))
        let optedIn = query { $0.filter = WidgetCollegeFilter(includeCollege: true, includeCricket: true) }
        XCTAssertTrue(optedIn.wireKeys.contains(.cricket))
        XCTAssertTrue(optedIn.wireKeys.contains(.ncaaf))
    }

    // MARK: - Live overlay

    func testLiveScoresAreLaidOverTheSchedule() {
        let fixture = game("N1", "Lakers", "Celtics", at: now.addingTimeInterval(-hour))
        let live = game("N1", "Lakers", "Celtics", at: now.addingTimeInterval(-hour), status: "in",
                        home: "54", away: "50")
        let games = WatchSnapshotBuilder.games(fixtures: [fixture], live: [live], query: query(), now: now)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games.first?.intHomeScore, "54")
        XCTAssertEqual(games.first?.strStatus, "in")
    }

    func testLiveMatchesByTeamsWhenIDsDiffer() {
        let fixture = game("TSDB-1", "Kings", "Ducks", at: now.addingTimeInterval(-hour), league: "4380")
        let live = game("ESPN-9", "Kings", "Ducks", at: now.addingTimeInterval(-hour), status: "in", league: "4380",
                        home: "2", away: "1")
        let games = WatchSnapshotBuilder.mergeLive([live], into: [fixture])
        XCTAssertEqual(games.map(\.idEvent), ["TSDB-1"], "no duplicate for the ESPN copy")
        XCTAssertEqual(games.first?.intHomeScore, "2")
    }

    func testUnscheduledLiveGameIsAppendedOnlyForRequestedSports() {
        let nhlLive = game("H9", "Kings", "Ducks", at: now, status: "in", league: "4380", home: "1", away: "0")
        let nbaLive = game("N9", "Lakers", "Celtics", at: now, status: "in", home: "10", away: "8")
        let q = query { $0.sports = [.basketball] }
        let ids = WatchSnapshotBuilder.games(fixtures: [], live: [nhlLive, nbaLive], query: q, now: now).compactMap(\.idEvent)
        XCTAssertEqual(ids, ["N9"])
    }

    // MARK: - Favourites, scope, limit

    func testFollowedTeamsNextGameRidesAlongOutsideTheWindow() {
        let q = query { $0.favorites = ["Lakers"] }
        let far = game("F1", "Lakers", "Suns", at: now.addingTimeInterval(10 * day))
        let farther = game("F2", "Lakers", "Jazz", at: now.addingTimeInterval(12 * day))
        let other = game("O1", "Kings", "Suns", at: now.addingTimeInterval(10 * day))
        let ids = WatchSnapshotBuilder.games(fixtures: [farther, far, other], live: [], query: q, now: now).compactMap(\.idEvent)
        XCTAssertEqual(ids, ["F1"], "only the next one, only for followed teams")
    }

    func testLiveScopeKeepsUnderwayRecentFinalsAndStartingSoon() {
        let q = query { $0.liveOnly = true }
        let underway = game("U", "A", "B", at: now.addingTimeInterval(-hour), status: "in", home: "1", away: "0")
        let final = game("F", "C", "D", at: now.addingTimeInterval(-3 * hour), status: "FT", home: "2", away: "2")
        let oldFinal = game("OF", "E", "F", at: now.addingTimeInterval(-20 * hour), status: "FT", home: "2", away: "2")
        let soon = game("S", "G", "H", at: now.addingTimeInterval(30 * 60))
        let later = game("L", "I", "J", at: now.addingTimeInterval(5 * hour))
        let ids = Set(WatchSnapshotBuilder.games(fixtures: [underway, final, oldFinal, soon, later], live: [], query: q, now: now)
            .compactMap(\.idEvent))
        XCTAssertEqual(ids, ["U", "F", "S"])
    }

    func testLimitKeepsLiveThenFavoritesThenNearest() {
        let q = query { $0.limit = 3; $0.favorites = ["Fav"] }
        let fixtures = [
            game("far", "A", "B", at: now.addingTimeInterval(40 * hour)),
            game("near", "C", "D", at: now.addingTimeInterval(hour)),
            game("fav", "Fav", "E", at: now.addingTimeInterval(45 * hour)),
            game("live", "G", "H", at: now.addingTimeInterval(-hour), status: "in", home: "0", away: "0"),
        ]
        let ids = Set(WatchSnapshotBuilder.games(fixtures: fixtures, live: [], query: q, now: now).compactMap(\.idEvent))
        XCTAssertEqual(ids, ["live", "fav", "near"])
    }

    func testSlimDropsHeavyFields() {
        let leaders = [GameLeader(category: "pts", categoryDisplay: "Points", playerName: "X", displayValue: "30", headshot: "https://h")]
        let heavy = Game(idEvent: "N1", idLeague: "4387", strHomeTeam: "Lakers", strAwayTeam: "Celtics",
                         strHomeTeamBadge: "https://badge", intHomeScore: "1", intAwayScore: "0", strStatus: "in",
                         lastPlay: "1\n2\n3\n4\n5", homeLeaders: leaders, isoDate: now,
                         homeInjuries: [InjuryReport(playerName: "Y", status: "Out")])
        let live = WatchSnapshotBuilder.slim(heavy, keepLeaders: true)
        XCTAssertNil(live.strHomeTeamBadge)
        XCTAssertNil(live.homeInjuries)
        XCTAssertEqual(live.lastPlay, "1\n2\n3")
        XCTAssertEqual(live.homeLeaders?.first?.playerName, "X")
        XCTAssertNil(live.homeLeaders?.first?.headshot)
        XCTAssertNil(WatchSnapshotBuilder.slim(heavy, keepLeaders: false).homeLeaders)
    }

    // MARK: - Route

    private static let apiKey = "test-key"

    private func makeApp() async throws -> (Application, InMemoryKeyValueStore) {
        let app = Application(.testing)
        let kv = InMemoryKeyValueStore()
        app.kv = kv
        app.redis.configuration = try RedisConfiguration(hostname: "127.0.0.1", port: 1)
        let hash = SHA256.hash(data: Data(Self.apiKey.utf8)).map { String(format: "%02x", $0) }.joined()
        setenv("API_KEY_HASH", hash, 1)
        await LastKnownGoodCache.shared.reset()
        await DerivedPayloadCache.shared.reset()
        await WatchSnapshotIndex.shared.reset()
        SourceVersionMemo.shared.reset()
        try routes(app)
        return (app, kv)
    }

    func testRouteServesWindowWithLiveScoresAndOldWidgetRouteStillWorks() async throws {
        let (app, kv) = try await makeApp()
        defer { app.shutdown() }
        let realNow = Date()
        let today = game("N1", "Lakers", "Celtics", at: realNow.addingTimeInterval(-hour))
        let nextWeek = game("N2", "Lakers", "Suns", at: realNow.addingTimeInterval(7 * day))
        let hockey = game("H1", "Kings", "Ducks", at: realNow.addingTimeInterval(hour), league: "4380")
        var schedule = TestGameFactory.liveScore(nba: [today, nextWeek])
        schedule.nhl = LiveEvent(events: [hockey])
        try await kv.setJSON(ScheduleStore.scheduleKey(isDebug: false).rawValue, value: schedule, ttl: nil)
        let live = TestGameFactory.liveScore(nba: [
            game("N1", "Lakers", "Celtics", at: realNow.addingTimeInterval(-hour), status: "in", home: "60", away: "58"),
        ])
        try await kv.setJSON(RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: false).rawValue, value: live, ttl: nil)
        try await kv.setJSON(RedisEndpoint.teams.getValue(isDebug: false).rawValue, value: [Team](), ttl: nil)

        let headers: HTTPHeaders = ["X-API-Key": Self.apiKey]
        var etag = ""
        try app.test(.GET, "v2025/watch/snapshot?sports=basketball&tz=0", headers: headers) { res in
            XCTAssertEqual(res.status, .ok)
            etag = res.headers.first(name: .eTag) ?? ""
            let body = try JSONDecoder().decode(WatchSnapshotResponse.self, from: Data(res.body.string.utf8))
            XCTAssertEqual(body.games.map(\.idEvent), ["N1"], "hockey not asked for; next week is outside the window")
            XCTAssertEqual(body.games.first?.intHomeScore, "60")
        }
        XCTAssertFalse(etag.isEmpty)
        var conditional = headers
        conditional.add(name: .ifNoneMatch, value: etag)
        try app.test(.GET, "v2025/watch/snapshot?sports=basketball&tz=0", headers: conditional) { res in
            XCTAssertEqual(res.status, .notModified)
        }
        try app.test(.GET, "v2025/watch/snapshot?sports=basketball&favorites=Lakers&tz=0", headers: headers) { res in
            let body = try JSONDecoder().decode(WatchSnapshotResponse.self, from: Data(res.body.string.utf8))
            XCTAssertEqual(body.games.map(\.idEvent), ["N1", "N2"], "a followed team's next game rides along")
        }
        try app.test(.GET, "v2025/widget/schedule?sports=basketball&limit=10", headers: headers) { res in
            XCTAssertEqual(res.status, .ok, "shipped watches and widgets keep their endpoint")
        }
    }
}
