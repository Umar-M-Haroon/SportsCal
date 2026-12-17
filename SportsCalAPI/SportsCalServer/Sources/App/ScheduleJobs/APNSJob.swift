//
//  APNSJob.swift
//
//
//  Created by Umar Haroon on 11/1/22.
//

import Foundation
import Queues
import SportsCalModel
import Logging

struct APNSJob: AsyncScheduledJob {
    private static let logger = Logger(label: "com.sportscal.apns-job")

    func run(context: Queues.QueueContext) async throws {
        let app = context.application
        let isDebug = app.environment == .development
        guard app.storage[APNSConfiguredKey.self] == true else { return }

        // Leader-election: minutely tick; ttl 50s gives a 10s safety margin
        // before the next tick. Multi-replica deploys: only one wins per tick.
        _ = try await JobLock.withLock(
            app.kv,
            name: "apns-job",
            ttl: 50,
            instanceID: app.instanceID,
            logger: Self.logger,
            body: {
                try await APNSJob.runOnce(
                    kv: app.kv,
                    apns: app.apnsSending,
                    clock: app.appClock,
                    isDebug: isDebug,
                    logger: Self.logger,
                    metrics: app.pushMetrics,
                    telemetry: app.telemetry
                )
                await JobHeartbeat.recordSuccess(.apns, app: app, isDebug: isDebug)
            }
        )
    }

    /// Extracted loop body so tests can exercise it without booting the queue runner.
    /// Keeping the pipeline in a single function keeps the control flow readable.
    /// `metrics` is optional so unit tests can skip metrics wiring when they
    /// only care about behavior.
    static func runOnce(
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        isDebug: Bool,
        logger: Logger,
        metrics: PushMetrics? = nil,
        telemetry: Telemetry? = nil
    ) async throws {
        let runStart = clock.now
        // Always iterate BOTH keyspaces regardless of the server's own
        // environment: a single instance must dispatch sandbox tokens (Xcode
        // dev devices) and production tokens (TestFlight / App Store) to their
        // respective APNS gateways. The prefix is the load-bearing signal for
        // which gateway to use.
        //
        // Keys come from the registration SET index (SCAN fallback / periodic reconcile
        // inside `APNSRegistrationIndex`), not a full-keyspace SCAN every minute.
        let prodKeys = try await APNSRegistrationIndex.registrationKeys(environment: .production, kv: kv, logger: logger)
        let sandboxKeys = try await APNSRegistrationIndex.registrationKeys(environment: .sandbox, kv: kv, logger: logger)
        await metrics?.recordScanSize(prod: prodKeys.count, sandbox: sandboxKeys.count)
        // Heartbeat on EVERY tick, even idle ones: an empty run used to return
        // here silently, indistinguishable from a dead scheduler or crashed
        // worker. The persisted counter answers "is the job alive?" regardless of
        // registration count.
        await telemetry?.info("apns.tick", [
            "prod": "\(prodKeys.count)",
            "sandbox": "\(sandboxKeys.count)",
        ])
        guard !prodKeys.isEmpty || !sandboxKeys.isEmpty else { return }

        let liveScoreKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug).rawValue
        let liveScore = try await kv.getJSON(liveScoreKey, as: LiveScore.self)

        var events: [Game] = []
        events.append(contentsOf: liveScore?.mlb?.events ?? [])
        events.append(contentsOf: liveScore?.nfl?.events ?? [])
        events.append(contentsOf: liveScore?.nba?.events ?? [])
        events.append(contentsOf: liveScore?.soccer?.events ?? [])
        events.append(contentsOf: liveScore?.nhl?.events ?? [])
        events.append(contentsOf: liveScore?.golf?.events ?? [])
        events.append(contentsOf: liveScore?.tennis?.events ?? [])
        events.append(contentsOf: liveScore?.racing?.events ?? [])
        // No cricket: no score alerts or Live Activities for it in v1 (its scores are
        // display text, the activity state's are Ints). TODO(cricket): Live Activities.
        // Codes and team colours for F1 activities; only read when a race weekend is in the feed.
        let f1Standings: F1Standings? = (liveScore?.racing?.events.isEmpty ?? true) ? nil
            : try? await kv.getJSON(RedisEndpoint.ESPN.f1Standings.getValue(isDebug: isDebug).rawValue, as: F1Standings.self)
        // An activity the app started from a schedule row is registered under the
        // schedule's (TheSportsDB) ID; the board names the game by ESPN's. ESPNFetchJob
        // records each live game's other IDs, so look those up once for the whole tick.
        var started: [String] = []
        for event in events where event.strStatus != "pre" {
            if let id = event.idEvent { started.append(id) }
        }
        let aliases = await EventAliasStore.load(started, kv: kv, isDebug: isDebug)
        let gamesByAlias = EventAliasStore.gamesByAlias(events, aliases: aliases)

        try await dispatchBatch(
            keys: prodKeys,
            keyPrefix: "APNS-",
            environment: .production,
            events: events,
            gamesByAlias: gamesByAlias,
            f1Standings: f1Standings,
            kv: kv,
            apns: apns,
            clock: clock,
            isDebug: isDebug,
            logger: logger,
            metrics: metrics
        )
        try await dispatchBatch(
            keys: sandboxKeys,
            keyPrefix: "debug-APNS-",
            environment: .sandbox,
            events: events,
            gamesByAlias: gamesByAlias,
            f1Standings: f1Standings,
            kv: kv,
            apns: apns,
            clock: clock,
            isDebug: isDebug,
            logger: logger,
            metrics: metrics
        )
        await metrics?.recordDuration(clock.now.timeIntervalSince(runStart))
    }

    /// Iterate one keyspace and dispatch its tokens through the matching APNS
    /// gateway. Extracted so `runOnce` can run two passes — production and
    /// sandbox — without duplicating the iteration logic.
    private static func dispatchBatch(
        keys: [String],
        keyPrefix: String,
        environment: APNSEnvironment,
        events: [Game],
        gamesByAlias: [String: Game],
        f1Standings: F1Standings?,
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        isDebug: Bool,
        logger: Logger,
        metrics: PushMetrics?
    ) async throws {
        guard !keys.isEmpty else { return }
        // Bound the MGET argument count (a single 10k-arg MGET is a latency spike)
        // by chunking, collecting the present registrations.
        var pending: [(key: String, raw: String)] = []
        var expired: [String] = []
        for chunk in keys.chunked(into: 500) {
            let values = try await kv.mget(chunk)
            for (offset, key) in chunk.enumerated() {
                if let raw = values[offset] {
                    pending.append((key: key, raw: raw))
                } else {
                    expired.append(key)
                }
            }
        }
        // Registrations expire by TTL (12h), which Redis can't reflect in the index.
        await APNSRegistrationIndex.remove(expired, environment: environment, kv: kv)

        // Process with bounded concurrency (~8 simultaneous APNS sends) instead of
        // fully serially. The atomic per-(token, event, state) claim inside
        // processRegistration keeps concurrent tasks from sending duplicates.
        await withTaskGroup(of: Void.self) { group in
            let maxConcurrent = 8
            var iterator = pending.makeIterator()
            func addNext() {
                guard let item = iterator.next() else { return }
                group.addTask {
                    await processRegistration(
                        key: item.key,
                        rawValue: item.raw,
                        events: events,
                        gamesByAlias: gamesByAlias,
                        f1Standings: f1Standings,
                        keyPrefix: keyPrefix,
                        environment: environment,
                        kv: kv,
                        apns: apns,
                        clock: clock,
                        isDebug: isDebug,
                        logger: logger,
                        metrics: metrics
                    )
                }
            }
            for _ in 0..<Swift.min(maxConcurrent, pending.count) { addNext() }
            while await group.next() != nil { addNext() }
        }
    }

    /// Processes a single registration: match → claim → send → cleanup. Extracted
    /// from `dispatchBatch` so a bounded TaskGroup can run many in parallel.
    /// Non-throwing and self-contained: a Redis hiccup on one registration is
    /// logged/skipped rather than aborting the whole batch.
    private static func processRegistration(
        key: String,
        rawValue: String,
        events: [Game],
        gamesByAlias: [String: Game],
        f1Standings: F1Standings?,
        keyPrefix: String,
        environment: APNSEnvironment,
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        isDebug: Bool,
        logger: Logger,
        metrics: PushMetrics?
    ) async {
        let registration = decodeRegistration(from: rawValue)
        guard let event = matchEvent(events: events, registration: registration, gamesByAlias: gamesByAlias) else { return }
        // Races and golf have no scores (intHomeScore is nil): they carry the running
        // order in `race` instead, and never `lastPlay`, which for them is the whole
        // leaderboard. Tennis has no score either: sets won stand in, the games in `tennis`.
        let homeScore: Int
        let awayScore: Int
        if event.usesLeaderboardActivity {
            homeScore = 0
            awayScore = 0
        } else if event.isTennisMatch {
            let sets = event.tennisSetsWon
            homeScore = sets.home
            awayScore = sets.away
        } else {
            guard let home = Int(event.intHomeScore ?? ""),
                  let away = Int(event.intAwayScore ?? "") else { return }
            homeScore = home
            awayScore = away
        }
        let race = Self.leaderboardContent(event: event, f1Standings: f1Standings, following: registration.awayTeam)
        let tennis = LiveActivityTennis(game: event)
        let lastPlay = event.usesLeaderboardActivity || event.isTennisMatch ? nil : event.lastPlay

        let tokenString = tokenFromKey(key, prefix: keyPrefix)
        let now = Int(clock.now.timeIntervalSince1970)

        // What this device was last sent. Per device, not per game: with one key per game,
        // the first device to be processed recorded the new state and every device after it
        // compared equal and was skipped — only the first eight (the send concurrency) on
        // any one game ever got an update.
        let stateKey = RedisEndpoint.eventState(event.id + "-" + tokenString).getValue(isDebug: isDebug).rawValue

        if !event.hasDoneStatus {
            let situation = LiveActivitySituation(event.situation)
            let savedState = try? await kv.getJSON(stateKey, as: ContentState.self)
            let contentState = ContentState(
                homeScore: homeScore,
                awayScore: awayScore,
                status: event.strStatus,
                progress: event.strProgress,
                lastPlay: lastPlay,
                situation: situation,
                race: race,
                soccer: LiveActivitySoccer(game: event),
                tennis: tennis,
                momentum: momentum(for: event, homeScore: homeScore, awayScore: awayScore,
                                   homeWinPct: situation?.homeWinPct, previous: savedState)
            )
            guard savedState != contentState else { return }
            // Atomic per-(token, eventID, contentState) claim: only one server
            // instance — across all replicas — wins permission to send this exact
            // update. The stateKey cache write moves below the claim so a lost-claim
            // caller doesn't trample it.
            let stateHash = contentState.stableHash()
            let claimKey = RedisEndpoint.eventStateClaim(event.id + "-" + tokenString, stateHash).getValue(isDebug: isDebug).rawValue
            let claimed = (try? await kv.setIfAbsent(claimKey, value: "1", ttl: 60 * 60 * 12)) ?? false
            guard claimed else {
                await metrics?.recordDedup(hit: true)
                logger.info("Lost update claim for \(event.id) → \(tokenString.prefix(8))... — skipping")
                return
            }
            await metrics?.recordDedup(hit: false)
            try? await kv.setJSON(stateKey, value: contentState, ttl: 60 * 60 * 12)
            // If the score went up versus the last state we pushed, send an
            // *alerting* update so the device vibrates / banners on the lock
            // screen. Clock ticks and status changes stay silent.
            // Free installs get the same updates, silently: alerting is a Pro perk.
            var alert = registration.allowsAlerts
                ? scoreAlert(event: event, homeScore: homeScore, awayScore: awayScore, previous: savedState)
                : nil
            // No score? Maybe a moment worth looking up for: the tying run at the plate,
            // a one-score game in the red zone. Each moment alerts a device once.
            var clutchClaim: ClutchClaim?
            if alert == nil, registration.allowsAlerts,
               let moment = clutchMoment(event: event, homeScore: homeScore, awayScore: awayScore, previous: savedState),
               let claim = await claimClutchAlert(moment, eventID: event.id, token: tokenString, kv: kv, isDebug: isDebug) {
                clutchClaim = claim
                alert = LiveActivityAlert(title: moment.title, body: moment.body)
                logger.info("Clutch alert for \(event.id) → \(tokenString.prefix(8))...: \(moment.kind.rawValue)")
            }
            do {
                // On badDeviceToken, retry the opposite gateway: the update token
                // inherits the same env mislabeling as the push-to-start token, so
                // without this an activity would start but never update its score.
                let (_, delivered) = try await sendWithEnvironmentFallback(primary: environment) { env in
                    try await apns.sendLiveActivityUpdate(
                        deviceToken: tokenString,
                        appID: "com.KomodoLLC.SportsCal",
                        contentState: contentState,
                        isFinal: false,
                        alert: alert,
                        timestamp: now,
                        environment: env
                    )
                }
                if delivered != environment {
                    logger.warning("APNS update for \(event.id) delivered on \(delivered.rawValue) after \(environment.rawValue) returned badDeviceToken — token \(tokenString.prefix(8))... registered under the wrong APNS environment")
                }
                await metrics?.recordSend(kind: .update)
                // Only a delivered clutch alert counts against the per-game allowance.
                if let clutchClaim {
                    _ = try? await kv.increment(clutchClaim.countKey, ttl: Self.clutchAlertTTL)
                }
                // Slide the registration TTL forward so an active activity never
                // expires mid-game even if the client can't run BGAppRefresh.
                _ = try? await kv.expire(key, ttl: 60 * 60 * 12)
            } catch let sendError as APNSSendError {
                logger.error("Failed to send APNS update for \(event.id) [\(environment.rawValue)]: \(sendError.reason.rawValue) \(sendError.underlying ?? "")")
                await metrics?.recordError(sendError.reason)
                if sendError.isStaleToken {
                    _ = try? await kv.delete([key])
                    await APNSRegistrationIndex.remove([key], environment: environment, kv: kv)
                    await metrics?.recordCleanup(reason: sendError.reason.rawValue)
                } else {
                    // Release the claims so the next tick can retry — otherwise a
                    // single transient error would silence updates for 12h, and the
                    // clutch moment would be spent without ever reaching the device.
                    _ = try? await kv.delete([claimKey] + (clutchClaim.map { [$0.momentKey] } ?? []))
                }
            } catch {
                logger.error("Failed to send APNS update for \(event.id) [\(environment.rawValue)]: \(error)")
                await metrics?.recordError(.other)
                _ = try? await kv.delete([claimKey] + (clutchClaim.map { [$0.momentKey] } ?? []))
            }
        } else {
            logger.info("Ending live activity for game \(key)")
            // The final card keeps the Momentum line, ending on the final score.
            let savedState = try? await kv.getJSON(stateKey, as: ContentState.self)
            let contentState = ContentState(
                homeScore: homeScore,
                awayScore: awayScore,
                status: event.strStatus,
                progress: event.strProgress,
                lastPlay: lastPlay,
                race: race,
                soccer: LiveActivitySoccer(game: event),
                tennis: tennis,
                momentum: momentum(for: event, homeScore: homeScore, awayScore: awayScore,
                                   homeWinPct: nil, previous: savedState)
            )
            do {
                let (_, delivered) = try await sendWithEnvironmentFallback(primary: environment) { env in
                    try await apns.sendLiveActivityUpdate(
                        deviceToken: tokenString,
                        appID: "com.KomodoLLC.SportsCal",
                        contentState: contentState,
                        isFinal: true,
                        alert: nil,
                        timestamp: now,
                        environment: env
                    )
                }
                if delivered != environment {
                    logger.warning("APNS end for \(event.id) delivered on \(delivered.rawValue) after \(environment.rawValue) returned badDeviceToken")
                }
                await metrics?.recordSend(kind: .end)
            } catch let sendError as APNSSendError {
                logger.error("Failed to send APNS end for \(event.id) [\(environment.rawValue)]: \(sendError.reason.rawValue) \(sendError.underlying ?? "")")
                await metrics?.recordError(sendError.reason)
            } catch {
                logger.error("Failed to send APNS end for \(event.id) [\(environment.rawValue)]: \(error)")
                await metrics?.recordError(.other)
            }
            _ = try? await kv.delete([key, stateKey])
            await APNSRegistrationIndex.remove([key], environment: environment, kv: kv)
        }
    }

    // MARK: - Helpers (internal for unit tests)

    /// The Momentum history for a team-sport game, advanced from what this device was
    /// last sent. Nil for races, golf, tennis and cricket (whose runs don't make a
    /// margin line). Unchanged score and win probability leave it as it was, so it
    /// never makes a state differ, and so never causes a push, on its own.
    static func momentum(for event: Game, homeScore: Int, awayScore: Int, homeWinPct: Int?,
                         previous: ContentState?) -> LiveActivityMomentum? {
        guard !event.usesLeaderboardActivity, !event.isTennisMatch, event.sportType != .cricket else { return nil }
        return .advancing(previous?.momentum, homeScore: homeScore, awayScore: awayScore, homeWinPct: homeWinPct)
    }

    /// The leaderboard a race or golf activity shows. A golf activity's `awayTeam`
    /// attribute names the player it follows (or the tour, for the whole board).
    static func leaderboardContent(event: Game, f1Standings: F1Standings?, following: String?) -> LiveActivityRace? {
        if event.isRace { return LiveActivityRace(game: event, standings: f1Standings) }
        if event.golfTour != nil { return LiveActivityRace(golf: event, following: following) }
        return nil
    }

    /// Builds an alert for an *alerting* Live Activity update when a team's score
    /// has increased since the last state we pushed — i.e. a goal / score just
    /// happened. Returns nil when there's no prior state (don't alert on the first
    /// push after a follow/restart) or when neither score went up (clock ticks,
    /// status flips, or a score correction downward).
    static func scoreAlert(
        event: Game,
        homeScore: Int,
        awayScore: Int,
        previous: ContentState?
    ) -> LiveActivityAlert? {
        guard let previous else { return nil }
        // Only low-frequency, high-value sports alert — basketball/baseball and
        // the individual sports stay silent. Shared rule lives on SportType.
        guard event.sportType?.alertsOnScoreChange == true else { return nil }
        let homeScored = homeScore > previous.homeScore
        let awayScored = awayScore > previous.awayScore
        guard homeScored || awayScored else { return nil }

        let title: String
        switch event.sportType {
        case .soccer: title = "⚽️ Goal!"
        case .hockey: title = "🏒 Goal!"
        default: title = "Score!"
        }
        let body = "\(event.strHomeTeam) \(homeScore) – \(awayScore) \(event.strAwayTeam)"
        return LiveActivityAlert(title: title, body: body)
    }

    /// Most clutch alerts one device gets for one game. The rules are narrow, but extra
    /// innings or a back-and-forth fourth quarter can string several together.
    static let maxClutchAlertsPerGame = 4

    /// The clutch moment in `event` right now, if any. See `ClutchMoment`.
    static func clutchMoment(event: Game, homeScore: Int, awayScore: Int, previous: ContentState?) -> ClutchMoment? {
        guard let sport = event.sportType, let situation = event.situation else { return nil }
        // Only win probability is needed from before, to spot the favourite flipping.
        let before = previous?.situation?.homeWinPct.map { GameSituation(homeWinProbability: Double($0) / 100) }
        let league = event.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))
        return ClutchMoment.detect(
            sport: sport, league: league, phase: event.resolvedSeasonPhase, situation: situation, previous: before,
            homeScore: homeScore, awayScore: awayScore,
            homeName: event.strHomeTeam, awayName: event.strAwayTeam
        )
    }

    static let clutchAlertTTL: TimeInterval = 60 * 60 * 12

    /// A won claim to send one clutch alert. The caller counts it against the per-game
    /// allowance once delivered (`countKey`), or releases `momentKey` if the send fails.
    struct ClutchClaim {
        let momentKey: String
        let countKey: String
    }

    /// Claims the right to alert this device about `moment`: once per moment, and while
    /// fewer than `maxClutchAlertsPerGame` have been delivered for the game. The moment
    /// claim is atomic, so concurrent jobs can't both send the same moment.
    static func claimClutchAlert(_ moment: ClutchMoment, eventID: String, token: String, kv: KeyValueStore, isDebug: Bool) async -> ClutchClaim? {
        let countKey = RedisEndpoint.clutchAlertCount("\(eventID)-\(token)").getValue(isDebug: isDebug).rawValue
        let delivered = (try? await kv.getString(countKey)).flatMap { $0.flatMap(Int.init) } ?? 0
        guard delivered < maxClutchAlertsPerGame else { return nil }
        let momentKey = RedisEndpoint.clutchAlert("\(eventID)-\(token)-\(moment.key)").getValue(isDebug: isDebug).rawValue
        guard (try? await kv.setIfAbsent(momentKey, value: "1", ttl: clutchAlertTTL)) == true else { return nil }
        return ClutchClaim(momentKey: momentKey, countKey: countKey)
    }

    /// Parses the Redis value into a registration. Supports both the JSON shape
    /// (new) and a legacy plain-eventID string that pre-dates the JSON migration.
    static func decodeRegistration(from rawValue: String) -> APNSRegistration {
        if let data = rawValue.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(APNSRegistration.self, from: data) {
            return parsed
        }
        return APNSRegistration(eventID: rawValue, homeTeam: nil, awayTeam: nil)
    }

    /// Match an event from the live scoreboard. Tries eventID first, then the game
    /// that ID is an alias of (a schedule/TheSportsDB ID, see `EventAliasStore`), then
    /// falls back to case-insensitive team-name match. Kept pure for unit-testability.
    static func matchEvent(events: [Game], registration: APNSRegistration, gamesByAlias: [String: Game] = [:]) -> Game? {
        if let found = events.first(where: { $0.idEvent == registration.eventID }) {
            return found
        }
        if let aliased = gamesByAlias[registration.eventID] {
            return aliased
        }
        if let home = registration.homeTeam, let away = registration.awayTeam {
            let homeLower = home.lowercased()
            let awayLower = away.lowercased()
            return events.first(where: {
                $0.strHomeTeam.lowercased() == homeLower && $0.strAwayTeam.lowercased() == awayLower
            })
        }
        return nil
    }

    /// `APNS-abc123` → `abc123`; `debug-APNS-abc123` → `abc123`. The token itself
    /// contains only hex digits so there's never a stray `-` inside to worry about.
    static func tokenFromKey(_ key: String, prefix: String) -> String {
        if key.hasPrefix(prefix) {
            return String(key.dropFirst(prefix.count))
        }
        return key
    }
}

/// SET index of Live Activity registration keys (`APNS-{token}` / `debug-APNS-{token}`),
/// one per APNS environment, so APNSJob reads its registrations from the index instead
/// of SCANning the whole keyspace twice a minute.
///
/// Writers keep it current: the register route calls `add`, the deregister route and
/// APNSJob's own deletes call `remove`, and APNSJob drops members whose key has expired.
/// A SCAN reconcile runs when the index is first used (backfilling registrations made
/// before the index existed) and then at most every `reconcileInterval`, as a safety net
/// for any writer that doesn't maintain it (e.g. an older replica mid-deploy).
///
/// Stores without SET support (the in-memory test fake) fall back to SCAN every time.
enum APNSRegistrationIndex {
    static let reconcileInterval: TimeInterval = 10 * 60

    static func keyPrefix(_ environment: APNSEnvironment) -> String {
        environment == .sandbox ? "debug-APNS-" : "APNS-"
    }

    static func environment(forRegistrationKey key: String) -> APNSEnvironment? {
        if key.hasPrefix("debug-APNS-") { return .sandbox }
        if key.hasPrefix("APNS-") { return .production }
        return nil
    }

    static func indexKey(_ environment: APNSEnvironment) -> String {
        RedisEndpoint.apnsRegistrationIndex.getValue(isDebug: environment == .sandbox).rawValue
    }

    static func reconcileMarkerKey(_ environment: APNSEnvironment) -> String {
        RedisEndpoint.apnsRegistrationIndexReconciled.getValue(isDebug: environment == .sandbox).rawValue
    }

    /// Adds a registration key (call right after writing it). Best-effort: the periodic
    /// reconcile picks up anything a failed add missed.
    static func add(_ registrationKey: String, kv: KeyValueStore) async {
        guard let sets = kv as? RedisSetStore,
              let environment = environment(forRegistrationKey: registrationKey) else { return }
        try? await sets.setAdd(indexKey(environment), members: [registrationKey])
    }

    /// Removes a registration key (call right after deleting it). Best-effort: APNSJob
    /// also drops members whose key no longer exists.
    static func remove(_ registrationKey: String, kv: KeyValueStore) async {
        guard let environment = environment(forRegistrationKey: registrationKey) else { return }
        await remove([registrationKey], environment: environment, kv: kv)
    }

    static func remove(_ registrationKeys: [String], environment: APNSEnvironment, kv: KeyValueStore) async {
        guard !registrationKeys.isEmpty, let sets = kv as? RedisSetStore else { return }
        try? await sets.setRemove(indexKey(environment), members: registrationKeys)
    }

    /// Every registration key in one environment's keyspace.
    static func registrationKeys(environment: APNSEnvironment, kv: KeyValueStore, logger: Logger) async throws -> [String] {
        let pattern = "\(keyPrefix(environment))*"
        guard let sets = kv as? RedisSetStore else {
            return try await kv.scanKeys(matching: pattern)
        }
        let indexKey = indexKey(environment)
        var members = Set(try await sets.setMembers(indexKey))

        // The marker claim paces the reconcile across replicas: one SCAN per interval.
        let due = (try? await kv.setIfAbsent(reconcileMarkerKey(environment), value: "1", ttl: reconcileInterval)) ?? false
        if due {
            let scanned = try await kv.scanKeys(matching: pattern)
            let missing = Set(scanned).subtracting(members)
            if !missing.isEmpty {
                try await sets.setAdd(indexKey, members: Array(missing))
                members.formUnion(missing)
                logger.info("APNS registration index reconciled", metadata: [
                    "environment": "\(environment.rawValue)", "added": "\(missing.count)", "total": "\(members.count)"
                ])
            }
        }
        return members.sorted()
    }
}
