@testable import App
import XCTVapor

/// Covers the persisted-telemetry path: RedisTelemetry writes per-day counters,
/// and KeyValueStore.increment arms a TTL that can't get stuck (the failure mode
/// that bricked the write rate-limit).
final class TelemetryTests: XCTestCase {

    func testRecordsPerDayCountersByEventAndLevel() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let telemetry = RedisTelemetry(kv: kv, clock: clock)

        await telemetry.info("push.sent")
        await telemetry.info("push.sent")
        await telemetry.warning("ratelimit.rejected")

        let day = Int(clock.now.timeIntervalSince1970) / 86_400
        let snapshot = kv.rawSnapshot
        XCTAssertEqual(snapshot["telemetry:push.sent:\(day)"], "2")
        XCTAssertEqual(snapshot["telemetry:ratelimit.rejected:\(day)"], "1")
    }

    func testCountersBucketByDay() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let telemetry = RedisTelemetry(kv: kv, clock: clock)

        await telemetry.info("push.sent")
        let day1 = Int(clock.now.timeIntervalSince1970) / 86_400
        clock.advance(by: 86_400) // next day
        await telemetry.info("push.sent")
        let day2 = Int(clock.now.timeIntervalSince1970) / 86_400

        let snapshot = kv.rawSnapshot
        XCTAssertEqual(snapshot["telemetry:push.sent:\(day1)"], "1")
        XCTAssertEqual(snapshot["telemetry:push.sent:\(day2)"], "1")
    }

    func testChannelFieldKeysCounterPerChannel() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let telemetry = RedisTelemetry(kv: kv, clock: clock)

        await telemetry.info("client.paywall_shown", ["channel": "appstore"])
        await telemetry.info("client.paywall_shown", ["channel": "debug"])
        await telemetry.info("client.paywall_shown", ["channel": "appstore"])

        let day = TelemetryKeys.epochDay(clock.now)
        let snapshot = kv.rawSnapshot
        XCTAssertEqual(snapshot["telemetry:client.paywall_shown:appstore:\(day)"], "2")
        XCTAssertEqual(snapshot["telemetry:client.paywall_shown:debug:\(day)"], "1")
        XCTAssertNil(snapshot["telemetry:client.paywall_shown:\(day)"],
                     "channel-tagged events must not also write the legacy key")
    }

    func testClientCountersBreakoutsAreAllowListed() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)

        await counters.record(event: "paywall_shown", channel: "appstore", platform: "ios",
                              installID: "A", fields: ["trigger": "post_onboarding"])
        await counters.record(event: "paywall_shown", channel: "appstore", platform: "ios",
                              installID: "A", fields: ["trigger": "made-up-by-a-leaked-key"])
        await counters.record(event: "gate_hit", channel: "testflight", platform: "macos",
                              installID: "B", fields: ["feature": "goalAlerts", "other": "x"])

        let day = TelemetryKeys.epochDay(clock.now)
        let snapshot = kv.rawSnapshot
        XCTAssertEqual(snapshot["telemetry:client.paywall_shown:appstore:trigger=post_onboarding:\(day)"], "1")
        XCTAssertEqual(snapshot["telemetry:client.paywall_shown:appstore:trigger=other:\(day)"], "1",
                       "unknown values collapse to `other` so cardinality stays bounded")
        XCTAssertEqual(snapshot["telemetry:client.gate_hit:testflight:feature=goalAlerts:\(day)"], "1")
        XCTAssertFalse(snapshot.keys.contains { $0.contains("other=x") }, "non-allow-listed fields aren't broken out")
    }

    // MARK: - Paywall funnel

    func testPaywallFunnelEventsAreAllowListed() {
        for event in ["paywall_shown", "paywall_dismissed", "purchase_completed", "trial_started",
                      "paywall_plan_selected", "paywall_purchase_started", "paywall_purchase_cancelled",
                      "paywall_purchase_failed", "paywall_restore", "pro_activated"] {
            XCTAssertTrue(ClientTelemetryEvent.allowedEvents.contains(event), event)
        }
        XCTAssertTrue(ClientTelemetryEvent.uniqueEvents.contains("paywall_purchase_started"))
        XCTAssertFalse(ClientTelemetryEvent.uniqueEvents.contains("paywall_plan_selected"),
                       "plan taps are per-event only")
        // Every broken-out field has a bounded value set (else every value is `other`).
        for field in Set(ClientTelemetryEvent.breakoutFields.values.flatMap { $0 }) {
            XCTAssertNotNil(ClientTelemetryEvent.breakoutValues[field], "no value set for \(field)")
        }
    }

    func testPaywallFunnelBreakoutsAreBounded() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let rec = { (event: String, platform: String, fields: [String: String]) in
            await counters.record(event: event, channel: "appstore", platform: platform, installID: "A", fields: fields)
        }

        await rec("paywall_shown", "macos", ["trigger": "menu_bar", "featured": "menuBar", "platform": "macos"])
        await rec("paywall_shown", "ios", ["trigger": "direct", "featured": "bogus", "platform": "unknown"])
        await rec("paywall_dismissed", "ios", ["trigger": "settings", "outcome": "closed"])
        await rec("paywall_dismissed", "ios", ["trigger": "settings", "outcome": "rage-quit"])
        await rec("paywall_plan_selected", "ios", ["plan": "lifetime"])
        await rec("paywall_purchase_started", "ios", ["plan": "annual", "trigger": "ad_card", "platform": "ios"])
        await rec("paywall_purchase_cancelled", "ios", ["plan": "annual"])
        await rec("paywall_purchase_failed", "ios", ["plan": "weekly"])
        await rec("paywall_restore", "ios", ["result": "none"])
        await rec("purchase_completed", "ios", ["plan": "monthly", "trigger": "feature_gate", "platform": "ios"])
        await rec("pro_activated", "macos", ["via": "sync", "period": "paid", "platform": "macos"])
        await rec("pro_activated", "ios", ["via": "hack", "period": "trial"])

        let day = TelemetryKeys.epochDay(clock.now)
        let snapshot = kv.rawSnapshot
        func count(_ event: String, _ dim: String) -> String? {
            snapshot["telemetry:client.\(event):appstore:\(dim):\(day)"]
        }
        XCTAssertEqual(count("paywall_shown", "trigger=menu_bar"), "1")
        XCTAssertEqual(count("paywall_shown", "featured=menuBar"), "1")
        XCTAssertEqual(count("paywall_shown", "platform=macos"), "1")
        XCTAssertEqual(count("paywall_shown", "trigger=direct"), "1")
        XCTAssertEqual(count("paywall_shown", "featured=other"), "1", "unknown featured collapses to other")
        XCTAssertEqual(count("paywall_shown", "platform=other"), "1", "unknown platform collapses to other")
        XCTAssertEqual(count("paywall_dismissed", "trigger=settings"), "2")
        XCTAssertEqual(count("paywall_dismissed", "outcome=closed"), "1")
        XCTAssertEqual(count("paywall_dismissed", "outcome=other"), "1")
        XCTAssertEqual(count("paywall_plan_selected", "plan=lifetime"), "1")
        XCTAssertEqual(count("paywall_purchase_started", "plan=annual"), "1")
        XCTAssertEqual(count("paywall_purchase_started", "trigger=ad_card"), "1")
        XCTAssertEqual(count("paywall_purchase_started", "platform=ios"), "1")
        XCTAssertEqual(count("paywall_purchase_cancelled", "plan=annual"), "1")
        XCTAssertEqual(count("paywall_purchase_failed", "plan=other"), "1")
        XCTAssertEqual(count("paywall_restore", "result=none"), "1")
        XCTAssertEqual(count("purchase_completed", "plan=monthly"), "1")
        XCTAssertEqual(count("purchase_completed", "trigger=feature_gate"), "1")
        XCTAssertEqual(count("purchase_completed", "platform=ios"), "1")
        XCTAssertEqual(count("pro_activated", "via=sync"), "1")
        XCTAssertEqual(count("pro_activated", "via=other"), "1", "unknown via collapses to other")
        XCTAssertEqual(count("pro_activated", "period=trial"), "1")
        XCTAssertEqual(count("pro_activated", "period=paid"), "1")
        XCTAssertNil(count("purchase_completed", "platform=macos"), "a sync is not a sale")
        XCTAssertFalse(snapshot.keys.contains { $0.contains("bogus") || $0.contains("weekly") || $0.contains("rage") })

        let started = try await kv.hllCount([TelemetryKeys.unique("client.paywall_purchase_started", channel: "appstore", day: day)])
        XCTAssertEqual(started, 1, "purchase starts are counted per user")
    }

    func testAppActiveFeedsPerChannelPlatformDAU() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let day = TelemetryKeys.epochDay(clock.now)

        for id in ["A", "B", "A"] {
            await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: id, fields: [:])
        }
        await counters.record(event: "app_active", channel: "appstore", platform: "macos", installID: "C", fields: [:])
        await counters.record(event: "app_active", channel: "debug", platform: "ios", installID: "DEV", fields: [:])
        clock.advance(by: 86_400)
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "A", fields: [:])
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "D", fields: [:])

        let iosDay1 = TelemetryKeys.dau(channel: "appstore", platform: "ios", day: day)
        let iosDay2 = TelemetryKeys.dau(channel: "appstore", platform: "ios", day: day + 1)
        let macDay1 = TelemetryKeys.dau(channel: "appstore", platform: "macos", day: day)
        let dauIOS = try await kv.hllCount([iosDay1])
        let dauAll = try await kv.hllCount([iosDay1, macDay1])
        let twoDay = try await kv.hllCount([iosDay1, iosDay2, macDay1])
        XCTAssertEqual(dauIOS, 2, "repeat pings from one install count once")
        XCTAssertEqual(dauAll, 3, "PFCOUNT over platforms unions them")
        XCTAssertEqual(twoDay, 4, "multi-day union = WAU/MAU; A counted once")
        XCTAssertEqual(iosDay1, "telemetry:dau:appstore:ios:\(day)")
        XCTAssertNotNil(kv.ttl(iosDay1), "HLL keys must carry a TTL")
        XCTAssertLessThanOrEqual(kv.ttl(iosDay1) ?? .infinity, ClientTelemetryCounters.uniqueRetention)
    }

    func testFunnelEventsFeedUniqueInstallHLL() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let day = TelemetryKeys.epochDay(clock.now)

        for id in ["A", "A", "A", "B"] {
            await counters.record(event: "paywall_shown", channel: "appstore", platform: "ios", installID: id, fields: [:])
        }
        await counters.record(event: "rating_prompt_shown", channel: "appstore", platform: "ios", installID: "A", fields: [:])
        await counters.record(event: "paywall_shown", channel: "appstore", platform: "ios", installID: nil, fields: [:])

        let key = TelemetryKeys.unique("client.paywall_shown", channel: "appstore", day: day)
        XCTAssertEqual(key, "telemetry:uniq:client.paywall_shown:appstore:\(day)")
        let uniques = try await kv.hllCount([key])
        XCTAssertEqual(uniques, 2)
        XCTAssertNil(kv.rawSnapshot[TelemetryKeys.unique("client.rating_prompt_shown", channel: "appstore", day: day)],
                     "only allow-listed funnel events get an HLL")
    }

    func testRatingPromptRequestedBreaksOutByMoment() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let day = TelemetryKeys.epochDay(clock.now)
        let rec = { (event: String, id: String, trigger: String) in
            await counters.record(event: event, channel: "appstore", platform: "ios", installID: id,
                                  fields: ["trigger": trigger, "platform": "macos"])
        }

        for event in ["rating_prompt_requested", "rating_moment_noted", "rate_row_tapped", "rating_prompt_shown"] {
            XCTAssertTrue(ClientTelemetryEvent.allowedEvents.contains(event), event)
        }
        await rec("rating_prompt_requested", "A", "favorite_win")
        await rec("rating_prompt_requested", "B", "game_detail_days")
        await rec("rating_prompt_requested", "B", "post_onboarding") // a paywall trigger, not a moment
        await rec("rating_moment_noted", "A", "live_activity_final")
        await rec("rating_moment_noted", "A", "fantasy_win")

        let snapshot = kv.rawSnapshot
        func count(_ event: String, _ dim: String) -> String? {
            snapshot["telemetry:client.\(event):appstore:\(dim):\(day)"]
        }
        XCTAssertEqual(count("rating_prompt_requested", "trigger=favorite_win"), "1")
        XCTAssertEqual(count("rating_prompt_requested", "trigger=game_detail_days"), "1")
        XCTAssertEqual(count("rating_prompt_requested", "trigger=other"), "1",
                       "paywall trigger values don't leak into the rating breakout")
        XCTAssertEqual(count("rating_prompt_requested", "platform=macos"), "3")
        XCTAssertEqual(count("rating_moment_noted", "trigger=live_activity_final"), "1")
        XCTAssertEqual(count("rating_moment_noted", "trigger=fantasy_win"), "1")

        let asked = try await kv.hllCount([TelemetryKeys.unique("client.rating_prompt_requested", channel: "appstore", day: day)])
        XCTAssertEqual(asked, 2, "asks are counted per user")
        XCTAssertNil(snapshot[TelemetryKeys.unique("client.rating_moment_noted", channel: "appstore", day: day)])
    }

    func testFeatureOpenedFeedsPerFeatureReachHLL() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let day = TelemetryKeys.epochDay(clock.now)
        let rec = { (id: String, feature: String) in
            await counters.record(event: "feature_opened", channel: "appstore", platform: "ios", installID: id,
                                  fields: ["feature": feature, "platform": "ios"])
        }

        await rec("A", "fantasy")
        await rec("A", "fantasy")
        await rec("B", "fantasy")
        await rec("A", "browse")
        await rec("C", "goalAlerts") // a ProFeature, not a reach surface

        XCTAssertTrue(ClientTelemetryEvent.allowedEvents.contains("feature_opened"))
        let snapshot = kv.rawSnapshot
        XCTAssertEqual(snapshot["telemetry:client.feature_opened:appstore:feature=fantasy:\(day)"], "3")
        XCTAssertEqual(snapshot["telemetry:client.feature_opened:appstore:feature=other:\(day)"], "1",
                       "gate_hit's `feature` values don't leak into feature_opened")
        let fantasyKey = TelemetryKeys.unique(ClientTelemetryEvent.reachEvent("fantasy"), channel: "appstore", day: day)
        XCTAssertEqual(fantasyKey, "telemetry:uniq:client.feature_opened.fantasy:appstore:\(day)")
        let fantasy = try await kv.hllCount([fantasyKey])
        XCTAssertEqual(fantasy, 2)
        let any = try await kv.hllCount([TelemetryKeys.unique("client.feature_opened", channel: "appstore", day: day)])
        XCTAssertEqual(any, 3)
        XCTAssertFalse(snapshot.keys.contains { $0.contains("feature_opened.goalAlerts") })

        let reach = try await AdminController().featureReachCounts(kv: kv, channels: ["appstore"], today: day)
        XCTAssertEqual(reach["fantasy"]?.d7, 2)
        XCTAssertEqual(reach["browse"]?.d30, 1)
        XCTAssertEqual(reach["menu_bar"]?.d30, 0)
    }

    func testOversizedOrEmptyInstallIDIsNotCounted() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let day = TelemetryKeys.epochDay(clock.now)

        for id in [String(repeating: "x", count: 65), ""] {
            await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: id, fields: [:])
        }
        await counters.record(event: "app_active", channel: "appstore", platform: "ios",
                              installID: String(repeating: "y", count: 64), fields: [:])

        let dau = try await kv.hllCount([TelemetryKeys.dau(channel: "appstore", platform: "ios", day: day)])
        XCTAssertEqual(dau, 1, "install IDs over 64 chars (or empty) never reach PFADD")
    }

    func testIncrementArmsTTLOnCreation() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let count = try await kv.increment("counter", ttl: 100)
        XCTAssertEqual(count, 1)
        XCTAssertNotNil(kv.ttl("counter"), "first increment must arm a TTL")
    }

    func testIncrementKeepsExistingTTL() async throws {
        // EXPIRE … NX semantics: a later increment with a larger ttl must NOT
        // extend the window — the counter resets cleanly at the original expiry.
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        _ = try await kv.increment("counter", ttl: 100)
        _ = try await kv.increment("counter", ttl: 9_999)
        let ttl = try XCTUnwrap(kv.ttl("counter"))
        XCTAssertLessThanOrEqual(ttl, 100, "TTL must not be extended by later increments")
    }

    // MARK: - Retention cohorts

    func testRetentionInstallDayValidation() {
        let today = 20_400
        XCTAssertEqual(RetentionCohorts.installDay(from: ["install_day": "20400"], today: today), 20_400)
        XCTAssertEqual(RetentionCohorts.installDay(from: ["install_day": "20355"], today: today), 20_355, "45 days back is the cap")
        XCTAssertNil(RetentionCohorts.installDay(from: ["install_day": "20354"], today: today))
        XCTAssertNil(RetentionCohorts.installDay(from: ["install_day": "20401"], today: today), "no future days")
        XCTAssertNil(RetentionCohorts.installDay(from: ["install_day": "x"], today: today))
        XCTAssertNil(RetentionCohorts.installDay(from: [:], today: today))
        XCTAssertNil(RetentionCohorts.installDay(from: ["install_day": "20400", "cohort": "legacy"], today: today))
    }

    func testRetentionWeekStartIsMonday() {
        // Epoch day 4 = Mon 1970-01-05; day 10 = Sun 1970-01-11; day 11 = Mon.
        XCTAssertEqual(RetentionCohorts.weekStart(4), 4)
        XCTAssertEqual(RetentionCohorts.weekStart(10), 4)
        XCTAssertEqual(RetentionCohorts.weekStart(11), 11)
        // 2026-11-02 (Mon) = epoch day 20759; 2026-11-06 (Fri) = 20763.
        XCTAssertEqual(RetentionCohorts.weekStart(20_763), 20_759)
    }

    func testRetentionKeysSchema() {
        XCTAssertEqual(TelemetryKeys.cohort(channel: "appstore", installDay: 20_400), "telemetry:cohort:appstore:20400")
        XCTAssertEqual(TelemetryKeys.retention(channel: "appstore", installDay: 20_400, age: 7),
                       "telemetry:ret:appstore:20400:d7")
        XCTAssertTrue(TelemetryKeys.isHLL("telemetry:ret:appstore:20400:d7"))
        XCTAssertFalse(TelemetryKeys.isHLL("telemetry:client.app_active:appstore:20400"))
    }

    func testRetentionPingDayThirtyMarksD30Only() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let today = TelemetryKeys.epochDay(clock.now)
        await counters.record(event: "app_active", channel: "testflight", platform: "ios", installID: "X",
                              fields: ["install_day": String(today - 30)])
        let keys = Set(kv.rawSnapshot.keys.filter { $0.hasPrefix(TelemetryKeys.retentionPrefix) })
        XCTAssertEqual(keys, ["telemetry:ret:testflight:\(today - 30):d30"])
    }

    // MARK: - Team segment

    func testTeamSegmentAcceptsOnlyKnownValues() {
        XCTAssertEqual(TeamSegment.segment(from: ["seg": "team"]), "team")
        XCTAssertEqual(TeamSegment.segment(from: ["seg": "league"]), "league")
        XCTAssertNil(TeamSegment.segment(from: ["seg": "Team"]))
        XCTAssertNil(TeamSegment.segment(from: ["seg": "lakers"]), "never a free-form key segment")
        XCTAssertNil(TeamSegment.segment(from: [:]), "old clients send nothing")
    }

    func testSegmentKeysSchema() {
        XCTAssertEqual(TelemetryKeys.cohort(channel: "appstore", segment: "team", installDay: 20_400),
                       "telemetry:cohort:appstore:team:20400")
        XCTAssertEqual(TelemetryKeys.retention(channel: "appstore", segment: "league", installDay: 20_400, age: 7),
                       "telemetry:ret:appstore:league:20400:d7")
        XCTAssertEqual(TelemetryKeys.segmentDAU(channel: "appstore", segment: "team", day: 20_400),
                       "telemetry:segdau:appstore:team:20400")
        XCTAssertTrue(TelemetryKeys.isHLL("telemetry:segdau:appstore:team:20400"))
        XCTAssertTrue(TelemetryKeys.isHLL("telemetry:cohort:appstore:team:20400"))
        // Channels and segments never share a name, so the split keys can't alias
        // an unsplit cohort/day-N key.
        XCTAssertTrue(ClientTelemetryEvent.allowedChannels.isDisjoint(with: TeamSegment.allowed))
    }

    func testSegmentedPingFeedsSplitAndUnsplitKeys() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let today = TelemetryKeys.epochDay(clock.now)
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "T",
                              fields: ["install_day": String(today - 7), "seg": "team"])
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "L",
                              fields: ["install_day": String(today - 7), "seg": "league"])

        let installDay = today - 7
        let all = try await kv.hllCount([TelemetryKeys.cohort(channel: "appstore", installDay: installDay)])
        let team = try await kv.hllCount([TelemetryKeys.cohort(channel: "appstore", segment: "team", installDay: installDay)])
        let leagueD7 = try await kv.hllCount([
            TelemetryKeys.retention(channel: "appstore", segment: "league", installDay: installDay, age: 7),
        ])
        let teamD7 = try await kv.hllCount([
            TelemetryKeys.retention(channel: "appstore", segment: "team", installDay: installDay, age: 7),
        ])
        let unsplitD7 = try await kv.hllCount([TelemetryKeys.retention(channel: "appstore", installDay: installDay, age: 7)])
        let teamDAU = try await kv.hllCount([TelemetryKeys.segmentDAU(channel: "appstore", segment: "team", day: today)])
        XCTAssertEqual(all, 2, "the unsplit cohort is unchanged")
        XCTAssertEqual(unsplitD7, 2)
        XCTAssertEqual(team, 1)
        XCTAssertEqual(teamD7, 1)
        XCTAssertEqual(leagueD7, 1)
        XCTAssertEqual(teamDAU, 1)
    }

    func testUnknownOrMissingSegmentMintsNoSplitKeys() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let today = TelemetryKeys.epochDay(clock.now)
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "A",
                              fields: ["install_day": String(today - 1)])
        await counters.record(event: "app_active", channel: "appstore", platform: "ios", installID: "B",
                              fields: ["install_day": String(today - 1), "seg": "bogus"])
        let keys = kv.rawSnapshot.keys
        XCTAssertFalse(keys.contains { $0.hasPrefix(TelemetryKeys.segmentDAUPrefix) })
        XCTAssertFalse(keys.contains { $0.contains(":bogus:") || $0.contains(":team:") || $0.contains(":league:") })
        let cohort = try await kv.hllCount([TelemetryKeys.cohort(channel: "appstore", installDay: today - 1)])
        XCTAssertEqual(cohort, 2, "both still join the unsplit cohort")
    }

    func testLegacySegmentedPingFeedsOnlyTheSegmentDAU() async throws {
        let clock = MutableClock()
        let kv = InMemoryKeyValueStore(clock: clock)
        let counters = ClientTelemetryCounters(kv: kv, clock: clock)
        let today = TelemetryKeys.epochDay(clock.now)
        await counters.record(event: "app_active", channel: "appstore", platform: "macos", installID: "OLD",
                              fields: ["cohort": "legacy", "seg": "league"])
        let snapshot = kv.rawSnapshot
        XCTAssertFalse(snapshot.keys.contains { $0.hasPrefix(TelemetryKeys.cohortPrefix) })
        XCTAssertFalse(snapshot.keys.contains { $0.hasPrefix(TelemetryKeys.retentionPrefix) })
        let leagueDAU = try await kv.hllCount([TelemetryKeys.segmentDAU(channel: "appstore", segment: "league", day: today)])
        XCTAssertEqual(leagueDAU, 1, "existing users still split the DAU")
    }
}
