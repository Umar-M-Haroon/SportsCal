//
//  File.swift
//  
//
//  Created by Umar Haroon on 2/23/23.
//

import Foundation
import Vapor
import Queues
import RediStack
import SportsCalModel
import Logging
import VaporAPNS
import APNSCore

struct ESPNFetchJob: AsyncScheduledJob {
    private static let logger = Logger(label: "com.sportscal.espn-fetch")
    
    func run(context: Queues.QueueContext) async throws {
        let isDebug = context.application.environment == .development

        // Leader-election: only one replica may execute a given tick.
        //
        // ttl was 50s, sized against the next minutely tick back when this job made ~28
        // upstream requests. The hourly forward-window refresh now makes ~480, which can
        // outlast 50s on a slow ESPN — the lock would then expire mid-run and the next tick
        // would execute runUnderLock concurrently: racing `latestSchedule` writes and, worse,
        // duplicate push-to-start notifications (sendPushToStartForNewGames diffs against a
        // `latestLiveInfo` the other run is rewriting). 180s covers the heavy tick; the cost
        // of a crashed run is skipping at most two minutely ticks, which is harmless.
        _ = try await JobLock.withLock(
            context.application.kv,
            name: "espn-fetch",
            ttl: 180,
            instanceID: context.application.instanceID,
            logger: Self.logger,
            body: { try await self.runUnderLock(context: context, isDebug: isDebug) }
        )
    }

    private func runUnderLock(context: Queues.QueueContext, isDebug: Bool) async throws {
        let redis = context.application.redis
        let liveKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug)

        // Each shared blob is decoded once per tick and passed down: the live snapshot
        // (also the push-to-start baseline), the ESPN→TSDB team-ID map, and the schedule.
        //
        // Prune any cached "in-progress" games whose scheduled start is >8h in the past.
        // Runs every tick — including ticks where we skip the ESPN fetch — so a game that
        // ended during an idle window doesn't stay pinned as live forever.
        let latestLiveResult = await pruneStaleCachedLiveGames(context: context, isDebug: isDebug)

        // Compute the active-league set once. nil = cold start (both schedule sources
        // empty) — treat as "fetch everything" so we populate cache for the next tick.
        let active = await Integrator.activeLeaguesCached(redis: redis, isDebug: isDebug)

        // NASCAR Cup: rebuilt from NASCAR's live feed for any race weekend in progress. Not
        // gated on `active`: that window keys off the race start, and Friday practice is
        // two days before it. Outside race weekends this is a Redis read, no fetch.
        // IndyCar the same way, from ESPN's current board.
        var nascar = await NASCARService.liveGames(app: context.application, isDebug: isDebug)
            + IndyCarService.liveGames(app: context.application, isDebug: isDebug)
        for series in AlKamelSeries.allCases {
            nascar += await AlKamelService.liveGames(series, app: context.application, isDebug: isDebug)
        }

        if let active, active.isEmpty, nascar.isEmpty {
            // Nothing is live, so skip the live-score work — but still refresh the forward
            // schedule window. It is the schedule backfill, and a quiet period is exactly
            // when the calendar is emptiest and it matters most; returning here would leave
            // it dead through every offseason. It is internally gated to once an hour.
            Self.logger.info("No live or upcoming games — skipping ESPN live score fetch")
            let espnToTSDB = await Self.loadESPNIDMap(redis: redis, isDebug: isDebug)
            await refreshForwardWindowIntoSchedule(
                context: context, isDebug: isDebug, liveResult: nil, espnToTSDB: espnToTSDB, basis: nil
            )
            await JobHeartbeat.recordSuccess(.espnFetch, app: context.application, isDebug: isDebug)
            return
        }

        let soccerScoreboards = try await redis.get( RedisEndpoint.ESPN.latestSoccerScoreboards.getValue(isDebug: isDebug), asJSON: [Leagues: Scoreboard].self)

        let soccerEvents = soccerScoreboards?.compactMap({ (league, scoreboard) in
            LiveEvent(events: scoreboard, league: league)
        }).reduce(into: LiveEvent(events: [])) { partialResult, next in
            partialResult.events += next.events
        }

        let tennisScoreboards = try await redis.get( RedisEndpoint.ESPN.latestTennisScoreboards.getValue(isDebug: isDebug), asJSON: [Leagues: Scoreboard].self)

        // Deduped, and in a fixed league order.
        //
        // ESPN publishes a combined slam's entire draw on both the `atp` and the `wta`
        // board — the same match IDs, women's matches included — so concatenating the two
        // boards emitted every US Open match twice: 608 redundant rows, ~46% of the live
        // payload. The rows are now identical (the tour comes from each match's draw, not
        // from the board), so keeping the first is lossless. Sorting by league first makes
        // "first" deterministic; dictionary order is not, and a winner that changed between
        // ticks made the delta protocol treat all 608 as changed on every push.
        let tennisEvents = tennisScoreboards.map(Self.tennisLiveEvent(from:))

        Self.logger.info("Fetching ESPN live scores", metadata: [
            "activeLeagues": "\(active?.count ?? -1)"  // -1 = cold start, fetch-all
        ])
        let espnResult = await Integrator.getESPNLiveScore(context.application.client, activeLeagues: active)

        // Load ESPN-ID → TheSportsDB-ID mapping for team ID translation
        let espnToTSDB = await Self.loadESPNIDMap(redis: redis, isDebug: isDebug)

        // Build alias resolver from the cached teams payload (populated by ESPNTeamFetchJob).
        // Used by mergeSportEvents to collapse duplicates whose team names differ across
        // ESPN/TSDB but resolve to the same TSDB team via strAlternate or curated aliases.
        let cachedTeams = try await redis.get(
            RedisEndpoint.teams.getValue(isDebug: isDebug),
            asJSON: [Team].self
        ) ?? []
        let aliasResolver = TeamAliasResolver(teams: cachedTeams, logger: Self.logger)

        var newResult = latestLiveResult.map({ score in
            return LiveScore(nba: returnUpdatedEvents(events: [], espnEvents: espnResult.nba?.events ?? []),
                             mlb: returnUpdatedEvents(events:  [], espnEvents: espnResult.mlb?.events ?? []),
                             soccer: returnUpdatedEvents(events: [], espnEvents: soccerEvents?.events ?? []),
                             nfl: returnUpdatedEvents(events: [], espnEvents: espnResult.nfl?.events ?? []),
                             nhl: returnUpdatedEvents(events: [], espnEvents: espnResult.nhl?.events ?? []),
                             golf: returnUpdatedEvents(events: [], espnEvents: espnResult.golf?.events ?? []),
                             tennis: returnUpdatedEvents(events: [], espnEvents: tennisEvents?.events ?? []),
                             racing: returnUpdatedEvents(events: [], espnEvents: espnResult.racing?.events ?? []))
        })
        if newResult == nil {
            newResult = espnResult
        }

        // College football: this week's FBS board (~1 MB on a Saturday), fetched only
        // while a college game is live or about to start — the active-league window is
        // the throttle. Folded into the football bucket here, before play-by-play and ID
        // translation, so college games get excitement scores too; translation leaves
        // them alone because their bucket is "ncaaf", not "nfl".
        if active?.contains(.ncaaf) ?? true,
           let collegeBoard = try? await Integrator.getESPNScoreboard(for: .ncaaf, context.application.client),
           let collegeEvent = LiveEvent(events: collegeBoard, league: .ncaaf) {
            var result = newResult ?? LiveScore()
            result.nfl = LiveEvent.merging(result.nfl, collegeEvent)
            newResult = result
        }

        if !nascar.isEmpty {
            var result = newResult ?? LiveScore()
            result.racing = Self.replacingGames(in: result.racing, with: nascar)
            newResult = result
        }

        // Cricket: one ESPN score panel (every competition, today + live), fetched while a
        // cricket league is active. A multi-day Test stays active until its end date (see
        // `Integrator.activeLeagues`). A failed fetch keeps last tick's bucket rather than
        // blanking live Tests; team IDs are ESPN's own (`cricket-` prefixed), never
        // translated.
        if active.map({ $0.contains(where: \.isCricket) }) ?? true {
            var result = newResult ?? LiveScore()
            if let cricket = await ESPNCricketJob.liveGames(client: context.application.client) {
                result.cricket = cricket.isEmpty ? nil : LiveEvent(events: cricket)
            } else {
                result.cricket = latestLiveResult?.cricket
            }
            newResult = result
        }

        // The rebuild is ESPN's scoreboard, which never has basketball fouls and runs or
        // hockey strength: carry them over from the snapshot it replaces (this tick's
        // play-by-play pass then refreshes the basketball ones).
        newResult = newResult.map { LiveMerge.carryingSupplementalState(into: $0, from: latestLiveResult) }

        // The schedule bridges ESPN event IDs to TheSportsDB ones for play-by-play keys,
        // and is the base the forward-window merge writes onto. Decoded once here; the
        // final write reuses it unless another job wrote the schedule in between.
        let scheduleSnapshot = try? await ScheduleStore.read(app: context.application, isDebug: isDebug)

        // Per-event play-by-play enrichment runs against `newResult` (which has soccer/tennis
        // merged in) BEFORE team ID translation strips `lastPlayScoreboardID` off rebuilt games.
        // Writes to SQLite / Redis under PBP-{id}, and hands back the excitement score of each
        // finished game so the schedule can carry it.
        //
        // The ESPN-only basketball leagues (NCAA Tournament, WNBA) are fetched here so their
        // games get play-by-play under their own ESPN slug, but only join the basketball
        // bucket after ID translation (below). Their excitement is stamped on directly.
        var espnOnlyBasketball: [LiveEvent] = []
        for league in [Leagues.ncaaMBBTournament, .wnba] where active?.contains(league) ?? true {
            guard let scoreboard = try? await Integrator.getESPNScoreboard(for: league, context.application.client),
                  let liveEvent = LiveEvent(events: scoreboard, league: league) else { continue }
            let carried = LiveMerge.carryingSupplementalState(into: LiveScore(nba: liveEvent), from: latestLiveResult)
            espnOnlyBasketball.append(carried.nba ?? liveEvent)
        }
        //
        // Live basketball games also get their fouls, timeouts and current run, counted
        // from those plays (ESPN's scoreboard has none of them).
        if let current = newResult {
            let enrichment = await enrichWithPlays(
                from: current, extraBasketball: espnOnlyBasketball.flatMap(\.events),
                schedule: scheduleSnapshot?.schedule, context: context, isDebug: isDebug
            )
            if !enrichment.excitement.isEmpty || !enrichment.tallies.isEmpty {
                newResult = Self.applyingTallies(enrichment.tallies, to: Self.applyingExcitement(enrichment.excitement, to: current))
                espnOnlyBasketball = espnOnlyBasketball.map { event in
                    let score = Self.applyingExcitement(enrichment.excitement, to: LiveScore(nba: event))
                    return Self.applyingTallies(enrichment.tallies, to: score).nba ?? event
                }
            }
        }

        // Translate ESPN team IDs to TheSportsDB IDs in all live games
        // This must happen BEFORE merging NCAA games, since ESPN IDs are per-sport
        // and NCAA team IDs can collide with NBA team IDs in the mapping
        if !espnToTSDB.isEmpty {
            newResult = newResult.map { translateTeamIDs(in: $0, using: espnToTSDB) }
        }

        // Merge the ESPN-only basketball leagues (NCAA Tournament, WNBA) into the
        // basketball bucket AFTER ID translation to avoid their ESPN IDs being
        // incorrectly mapped to NBA TheSportsDB IDs.
        for liveEvent in espnOnlyBasketball {
            var result = newResult ?? LiveScore()
            result.nba = LiveEvent.merging(result.nba, liveEvent)
            newResult = result
        }

        // Everything above took seconds; the LiveTicker may have published fresher scores
        // to `latestLiveInfo` in the meantime. Re-read it and keep any concurrently
        // updated game that is further along than ours, so scores never go backwards.
        if let built = newResult {
            let current = try? await redis.get(liveKey, asJSON: LiveScore.self)
            let reconciled = LiveMerge.preservingConcurrentUpdates(ours: built, baseline: latestLiveResult, current: current)
            if !reconciled.preserved.isEmpty {
                Self.logger.info("Kept \(reconciled.preserved.count) concurrently-updated live game(s)")
            }
            newResult = reconciled.liveScore
        }

        // Detect newly started games and send push-to-start notifications. Each live
        // game's schedule (TheSportsDB) ID is resolved first: the app follows games by
        // the schedule's ID, the board names them by ESPN's.
        if let newResult {
            let aliases = await resolveEventAliases(
                live: newResult, schedule: scheduleSnapshot?.schedule, resolver: aliasResolver,
                kv: context.application.kv, isDebug: isDebug, now: context.application.appClock.now
            )
            await sendPushToStartForNewGames(
                newResult: newResult,
                previousResult: latestLiveResult,
                aliases: aliases,
                context: context,
                isDebug: isDebug
            )
        }

        try await redis.setex(RedisEndpoint.ESPN.latestFullLiveInfo.getValue(isDebug: isDebug), toJSON: newResult, expirationInSeconds: 60 * 30)
        try await redis.set(liveKey, toJSON: newResult)

        // Merge ESPN data into cached schedule so /schedules reflects live scores, and pull
        // forward the upcoming-days window so the calendar is populated months ahead.
        await refreshForwardWindowIntoSchedule(
            context: context, isDebug: isDebug, liveResult: newResult,
            espnToTSDB: espnToTSDB, basis: scheduleSnapshot, resolver: aliasResolver
        )
        await JobHeartbeat.recordSuccess(.espnFetch, app: context.application, isDebug: isDebug)
    }

    /// The ESPN team ID → TheSportsDB team ID map maintained by ESPNTeamFetchJob.
    static func loadESPNIDMap(redis: any RedisClient, isDebug: Bool) async -> [String: String] {
        let key = RedisEndpoint.ESPN.espnIDMap.getValue(isDebug: isDebug)
        return (try? await redis.get(key, asJSON: [String: String].self)) ?? [:]
    }

    /// Merges the forward schedule window — and the live result when there is one — into the
    /// cached schedule. Split out of `runUnderLock` so the quiet-period path can still run the
    /// backfill without doing the live-score work.
    ///
    /// The window fetch (up to ~480 ESPN requests) happens first, outside any lock; only the
    /// final re-read → merge → write runs under the shared schedule write lock, so a
    /// concurrent enrichment job's write is merged onto rather than overwritten.
    private func refreshForwardWindowIntoSchedule(
        context: Queues.QueueContext,
        isDebug: Bool,
        liveResult: LiveScore?,
        espnToTSDB: [String: String],
        basis: ScheduleStore.Snapshot?,
        resolver: TeamAliasResolver? = nil
    ) async {
        let redis = context.application.redis
        // Cheap existence check: nothing to merge into until ScheduleUpdateJob seeds it.
        guard let exists = try? await redis.exists(ScheduleStore.scheduleKey(isDebug: isDebug)).get(),
              exists > 0 else { return }

        // ~4 months: far enough that the calendar and browse are populated for the
        // whole upcoming NBA/NHL season even while TheSportsDB is still catching up.
        var window = await fetchForwardScheduleWindowIfStale(context: context, isDebug: isDebug, daysAhead: 120)

        // The window is raw ESPN, so it carries ESPN team ids. The rest of the schedule is
        // keyed by TheSportsDB ids (the live result was translated before it got here), and
        // anything appended from the window is what the client sees for months of upcoming
        // fixtures — untranslated, team-id lookups like TeamDetailView silently miss them.
        if !espnToTSDB.isEmpty {
            window = translateTeamIDs(in: window, using: espnToTSDB)
        }

        // Dedup across the two sources before merging: `merging` is a plain concatenation,
        // and the same fixture can be in both the live board and the window's first day
        // (ESPN's day boundaries are timezone-shifted). Without this, a game TheSportsDB
        // doesn't have yet — exactly the backfill case — gets appended twice.
        let enriched = Self.dedupedByEventID(liveResult?.merging(with: window) ?? window)

        // Reuse the caller's resolver when there is one; otherwise load the cached teams so
        // the quiet path gets the same alias-collapsing the live path does.
        let aliasResolver: TeamAliasResolver
        if let resolver {
            aliasResolver = resolver
        } else {
            let teams = (try? await redis.get(
                RedisEndpoint.teams.getValue(isDebug: isDebug), asJSON: [Team].self
            )) ?? []
            aliasResolver = TeamAliasResolver(teams: teams, logger: Self.logger)
        }
        do {
            let outcome = try await ScheduleStore.update(
                app: context.application, isDebug: isDebug, logger: Self.logger,
                writer: "ESPNFetchJob", basis: basis
            ) { schedule in
                guard let schedule else { return nil }
                return mergeESPNIntoSchedule(schedule: schedule, espn: enriched, resolver: aliasResolver)
            }
            if outcome == .written {
                Self.logger.info("Schedule updated with ESPN live data")
            }
        } catch {
            Self.logger.warning("Schedule merge write failed: \(error)")
        }
    }

    // MARK: - Stale Cache Prune

    /// Prunes stale in-progress games from the live cache and returns the (possibly
    /// pruned) snapshot, which the caller reuses as this tick's baseline instead of
    /// decoding the blob a second time.
    private func pruneStaleCachedLiveGames(context: Queues.QueueContext, isDebug: Bool) async -> LiveScore? {
        let liveKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug)
        let fullKey = RedisEndpoint.ESPN.latestFullLiveInfo.getValue(isDebug: isDebug)

        guard var cached = try? await context.application.redis.get(liveKey, asJSON: LiveScore.self) else { return nil }
        let removed = cached.removeStaleLiveGames()
        guard removed > 0 else { return cached }

        Self.logger.info("Pruned \(removed) stale in-progress game(s) from live cache")
        try? await context.application.redis.set(liveKey, toJSON: cached)
        // Mirror to the detailed (30-min TTL) key if it still exists, so consumers of
        // /all-live-games see the prune too.
        if let exists = try? await context.application.redis.exists(fullKey), exists > 0 {
            try? await context.application.redis.set(fullKey, toJSON: cached)
        }
        return cached
    }

    // MARK: - Play-by-Play Enrichment (NBA / NFL / NHL / MLB)

    private struct PBPCandidate {
        let game: Game
        let sport: String      // "basketball" | "baseball" | "football" | "hockey"
        let league: String     // "nba" | "mlb" | "nfl" | "nhl" | "college-football" | soccer slug
        /// TheSportsDB event ID for the same game, resolved via schedule matching.
        /// When present, plays are cached under this key so iOS clients (which carry
        /// TSDB IDs after the schedule merge) hit the cache on /plays/:eventID.
        let tsdbEventID: String?
    }

    /// Enriches live NBA/NFL/NHL/MLB games with full play-by-play data from ESPN's
    /// `/summary?event={id}` endpoint, writing per-event `CachedPlays` to Redis.
    ///
    /// Conditional on `lastPlay.id` from the scoreboard — if the cached ID already matches,
    /// we skip the ESPN call entirely. Bounded at 6 concurrent fetches to keep ESPN load low.
    /// What one play-by-play pass hands back, by ESPN event ID.
    struct PBPEnrichment {
        var excitement: [String: Int] = [:]
        var tallies: [String: BasketballPlayTally] = [:]

        mutating func record(_ scored: ScoredEvent?) {
            guard let scored else { return }
            if let score = scored.score { excitement[scored.eventID] = score }
            if let tally = scored.tally { tallies[scored.eventID] = tally }
        }
    }

    private func enrichWithPlays(
        from liveScore: LiveScore,
        extraBasketball: [Game] = [],
        schedule: LiveScore?,
        context: Queues.QueueContext,
        isDebug: Bool
    ) async -> PBPEnrichment {
        // The iOS client carries TheSportsDB event IDs after the schedule merge, while
        // espnResult carries ESPN IDs. The caller's schedule bridges them.

        var candidates: [PBPCandidate] = []
        // Each basketball game is fetched under its own league's slug: a WNBA or NCAA event
        // ID asked of the "nba" summary comes back empty (or as some other game).
        for game in (liveScore.nba?.events ?? []) + extraBasketball where shouldEnrichPBP(game) {
            candidates.append(PBPCandidate(
                game: game, sport: "basketball", league: Self.basketballSlug(for: game),
                tsdbEventID: findTSDBEventID(for: game, in: schedule?.nba?.events)
            ))
        }
        for game in liveScore.nfl?.events ?? [] where !game.isCollegeFootball && shouldEnrichPBP(game) {
            candidates.append(PBPCandidate(
                game: game, sport: "football", league: "nfl",
                tsdbEventID: findTSDBEventID(for: game, in: schedule?.nfl?.events)
            ))
        }
        for game in liveScore.nhl?.events ?? [] where shouldEnrichPBP(game) {
            candidates.append(PBPCandidate(
                game: game, sport: "hockey", league: "nhl",
                tsdbEventID: findTSDBEventID(for: game, in: schedule?.nhl?.events)
            ))
        }
        for game in liveScore.mlb?.events ?? [] where shouldEnrichPBP(game) {
            candidates.append(PBPCandidate(
                game: game, sport: "baseball", league: "mlb",
                tsdbEventID: findTSDBEventID(for: game, in: schedule?.mlb?.events)
            ))
        }
        // Soccer spans many leagues — each game's ESPN slug comes from its `idLeague`
        // (EPL → eng.1, La Liga → esp.1, etc. — see Leagues.espnSlug).
        for game in liveScore.soccer?.events ?? [] where shouldEnrichPBP(game) {
            guard let leagueID = game.idLeague, let leagueInt = Int(leagueID),
                  let leagueEnum = Leagues(rawValue: leagueInt),
                  let slug = leagueEnum.espnSlug else { continue }
            candidates.append(PBPCandidate(
                game: game, sport: "soccer", league: slug,
                tsdbEventID: findTSDBEventID(for: game, in: schedule?.soccer?.events)
            ))
        }

        // College games ride in the football bucket but are budgeted: only featured games
        // (Playoff / ranked / Power Four), in priority order, at most
        // `CollegePBPPolicy.fetchesPerTick` ESPN fetches a tick. They go last, so the
        // other sports are never starved, and have no TheSportsDB event to bridge to.
        let collegeOnBoard = (liveScore.nfl?.events ?? []).filter(\.isCollegeFootball)
        await CollegeFetchLedger.shared.prune(keeping: Set(collegeOnBoard.compactMap(\.idEvent)))
        let collegeOrder = CollegePBPPolicy.ordered(
            collegeOnBoard.filter { shouldEnrichPBP($0) },
            lastFetched: await CollegeFetchLedger.shared.snapshot()
        )
        let collegeCandidates = collegeOrder.map { game in
            PBPCandidate(
                game: game, sport: "football",
                league: Leagues.ncaaf.espnSlug ?? "college-football",
                tsdbEventID: nil
            )
        }
        // Slots go in priority order, not in the order concurrent checks finish: first find
        // which games actually need an ESPN fetch (unchanged plays and archived finals
        // don't), then grant the budget down the priority list.
        let collegeSkips = await collegeSkipResults(collegeCandidates, context: context, isDebug: isDebug)
        let collegeGrant = CollegePBPPolicy.grant(
            collegeCandidates, limit: CollegePBPPolicy.fetchesPerTick,
            needsFetch: { collegeSkips[$0.game.idEvent ?? ""] == nil }
        )
        for candidate in collegeGrant.granted {
            if let id = candidate.game.idEvent { await CollegeFetchLedger.shared.record(id) }
        }
        candidates += collegeGrant.granted

        // Games that needed nothing still report their excitement.
        var enrichment = PBPEnrichment()
        for case .skipped(let scored?) in collegeSkips.values {
            enrichment.record(scored)
        }

        guard !candidates.isEmpty else { return enrichment }

        // Merge new [tsdbID → espnID/sport/league] into the persistent ESPN-Event-Map so the
        // /plays/:eventID on-demand path can resolve a client-supplied TSDB ID back to ESPN.
        await updateEventIDMap(candidates: candidates, context: context, isDebug: isDebug)

        var fetched = 0
        var skipped = collegeSkips.count
        var failed = 0

        await withTaskGroup(of: PBPResult.self) { group in
            let maxConcurrent = 6
            var iterator = candidates.makeIterator()
            var inFlight = 0

            func addNext() {
                guard let candidate = iterator.next() else { return }
                inFlight += 1
                group.addTask { [self] in
                    await processPBPCandidate(candidate, context: context, isDebug: isDebug)
                }
            }

            for _ in 0..<min(maxConcurrent, candidates.count) { addNext() }

            while let result = await group.next() {
                inFlight -= 1
                switch result {
                case .fetched(let scored):
                    fetched += 1
                    enrichment.record(scored)
                case .skipped(let scored):
                    skipped += 1
                    enrichment.record(scored)
                case .failed:
                    failed += 1
                }
                addNext()
            }
        }

        Self.logger.info("PBP enrichment: fetched \(fetched), skipped \(skipped) (unchanged lastPlay.id or archived), failed \(failed)")
        if !collegeOrder.isEmpty {
            Self.logger.info("College PBP budget", metadata: [
                "onBoard": "\(collegeOnBoard.count)",
                "featured": "\(collegeOrder.count)",
                "fetched": "\(collegeGrant.granted.count)",
                "limit": "\(CollegePBPPolicy.fetchesPerTick)",
                "deferred": "\(collegeGrant.deferred)",
            ])
        }
        return enrichment
    }

    /// Stamps each live basketball game's play-by-play tally (fouls, timeouts, run) onto
    /// its situation, by ESPN event ID.
    static func applyingTallies(_ tallies: [String: BasketballPlayTally], to liveScore: LiveScore) -> LiveScore {
        guard !tallies.isEmpty, let events = liveScore.nba?.events else { return liveScore }
        var result = liveScore
        result.nba = LiveEvent(events: events.map { game in
            guard game.strStatus == "in", let id = game.idEvent, let tally = tallies[id],
                  var situation = game.situation else { return game }
            tally.apply(to: &situation)
            var stamped = game
            stamped.situation = situation
            return stamped
        })
        return result
    }

    /// Stamps each game's excitement score onto the snapshot, by ESPN event ID.
    static func applyingExcitement(_ scores: [String: Int], to liveScore: LiveScore) -> LiveScore {
        var result = liveScore
        for (_, keyPath) in LiveScore.sportKeyPaths {
            guard let events = result[keyPath: keyPath]?.events else { continue }
            result[keyPath: keyPath] = LiveEvent(events: events.map { game in
                guard let id = game.idEvent, let score = scores[id], game.excitement != score else { return game }
                var scored = game
                scored.excitement = score
                return scored
            })
        }
        return result
    }

    /// The ESPN league slug for a basketball game: "nba", "wnba" or
    /// "mens-college-basketball", from its `idLeague`.
    static func basketballSlug(for game: Game) -> String {
        game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))?.espnSlug ?? "nba"
    }

    /// Whether a game should be considered for PBP enrichment.
    /// Live in-progress games always qualify. Completed games qualify once (to capture the
    /// full final PBP) — callers must additionally check the Redis cache to avoid re-fetching.
    private func shouldEnrichPBP(_ game: Game) -> Bool {
        guard game.idEvent != nil else { return false }
        if game.strStatus == "in" { return true }
        if game.strStatus == "post" && game.isCompleted == true { return true }
        return false
    }

    /// An excitement score (finals) or a basketball tally (live) for one event, by its ESPN ID.
    struct ScoredEvent {
        let eventID: String
        let score: Int?
        var tally: BasketballPlayTally? = nil
    }

    private enum PBPResult {
        case fetched(ScoredEvent?)
        case skipped(ScoredEvent?)
        case failed
    }

    /// Matches an ESPN game to a scheduled (TSDB) game by team names + day.
    /// Returns the schedule game's `idEvent` (TSDB ID) when a match is found.
    private func findTSDBEventID(for espnGame: Game, in scheduleEvents: [Game]?) -> String? {
        guard let scheduleEvents, !scheduleEvents.isEmpty else { return nil }
        let espnDay = dayString(from: espnGame)
        let espnHome = normalizeTeamName(espnGame.strHomeTeam)
        let espnAway = normalizeTeamName(espnGame.strAwayTeam)
        for scheduleGame in scheduleEvents {
            let scheduleDay = dayString(from: scheduleGame)
            guard espnDay == scheduleDay else { continue }
            let scheduleHome = normalizeTeamName(scheduleGame.strHomeTeam)
            let scheduleAway = normalizeTeamName(scheduleGame.strAwayTeam)
            if scheduleHome == espnHome && scheduleAway == espnAway {
                return scheduleGame.idEvent
            }
        }
        return nil
    }

    /// Merges a per-candidate [tsdbID → EventIDMapping] dictionary into the persistent
    /// `ESPN-Event-Map` Redis key so the /plays/:eventID route can do on-demand lookups.
    private func updateEventIDMap(
        candidates: [PBPCandidate],
        context: Queues.QueueContext,
        isDebug: Bool
    ) async {
        var additions: [String: ESPNEventMapping] = [:]
        for candidate in candidates {
            guard let tsdbID = candidate.tsdbEventID,
                  let espnID = candidate.game.idEvent else { continue }
            additions[tsdbID] = ESPNEventMapping(
                espnEventID: espnID, sport: candidate.sport, league: candidate.league
            )
        }
        guard !additions.isEmpty else { return }
        await ESPNEventMapStore.record(additions, kv: context.application.kv, isDebug: isDebug, logger: Self.logger)
    }

    /// The skip result for each college candidate that needs no ESPN fetch this tick,
    /// keyed by ESPN event ID. Checked concurrently; absent means "needs a fetch".
    private func collegeSkipResults(
        _ candidates: [PBPCandidate],
        context: Queues.QueueContext,
        isDebug: Bool
    ) async -> [String: PBPResult] {
        await withTaskGroup(of: (String, PBPResult?).self) { group in
            for candidate in candidates {
                guard let id = candidate.game.idEvent else { continue }
                group.addTask { [self] in
                    (id, await pbpSkipResult(candidate, context: context, isDebug: isDebug))
                }
            }
            var skips: [String: PBPResult] = [:]
            for await (id, skip) in group {
                if let skip { skips[id] = skip }
            }
            return skips
        }
    }

    /// The result for a candidate that needs no ESPN fetch — unchanged plays, or a final
    /// already archived — or nil when it does.
    private func pbpSkipResult(
        _ candidate: PBPCandidate,
        context: Queues.QueueContext,
        isDebug: Bool
    ) async -> PBPResult? {
        guard let espnEventID = candidate.game.idEvent else { return .failed }
        let primaryKey: RedisKey
        if let tsdbID = candidate.tsdbEventID {
            primaryKey = RedisEndpoint.ESPN.playByPlay(tsdbID).getValue(isDebug: isDebug)
        } else {
            primaryKey = RedisEndpoint.ESPN.playByPlay(espnEventID).getValue(isDebug: isDebug)
        }
        let cached = try? await context.application.redis.get(primaryKey, asJSON: CachedPlays.self)
        let isFinal = (candidate.game.strStatus == "post" && candidate.game.isCompleted == true)
        func scored(_ score: Int?, tally: BasketballPlayTally? = nil) -> ScoredEvent? {
            guard score != nil || tally != nil else { return nil }
            return ScoredEvent(eventID: espnEventID, score: score, tally: tally)
        }

        // The cached snapshot matches the current scoreboard lastPlay.id AND its finality
        // state matches. This is the common case during live play when nothing has
        // changed between :15 ticks.
        if let cached,
           let currentLastPlayID = candidate.game.lastPlayScoreboardID,
           cached.lastPlayId == currentLastPlayID,
           cached.isFinal == isFinal {
            return .skipped(scored(cached.excitement, tally: isFinal ? nil : cached.basketballTally))
        }

        // A final game is moved to the archive and dropped from Redis, so the check above
        // can't see it, and it used to be re-fetched from ESPN on every tick for as long as
        // it stayed on the scoreboard. The archive is the record once a game is over.
        // Rows archived before the extras existed are fetched once more to fill them in.
        if isFinal,
           let archive = context.application.pbpArchive,
           let extras = try? await archive.finalExtras(eventID: espnEventID) {
            return .skipped(scored(extras.excitement))
        }
        return nil
    }

    private func processPBPCandidate(
        _ candidate: PBPCandidate,
        context: Queues.QueueContext,
        isDebug: Bool
    ) async -> PBPResult {
        if let skip = await pbpSkipResult(candidate, context: context, isDebug: isDebug) {
            return skip
        }
        guard let espnEventID = candidate.game.idEvent else { return .failed }
        // Prefer the TSDB key (what iOS clients send). Fall back to ESPN ID if no match.
        let primaryKey: RedisKey
        let secondaryKey: RedisKey?
        if let tsdbID = candidate.tsdbEventID {
            primaryKey = RedisEndpoint.ESPN.playByPlay(tsdbID).getValue(isDebug: isDebug)
            secondaryKey = RedisEndpoint.ESPN.playByPlay(espnEventID).getValue(isDebug: isDebug)
        } else {
            primaryKey = RedisEndpoint.ESPN.playByPlay(espnEventID).getValue(isDebug: isDebug)
            secondaryKey = nil
        }

        let isFinal = (candidate.game.strStatus == "post" && candidate.game.isCompleted == true)
        func scored(_ score: Int?, tally: BasketballPlayTally? = nil) -> ScoredEvent? {
            guard score != nil || tally != nil else { return nil }
            return ScoredEvent(eventID: espnEventID, score: score, tally: tally)
        }

        do {
            let summary = try await ESPNNetworking.getPlayByPlaySummary(
                req: context.application.client,
                sport: candidate.sport,
                league: candidate.league,
                eventId: espnEventID
            )
            // Football's plays live under drives; reading only the top-level list cached
            // an empty play-by-play for every NFL game.
            let plays = summary.allPlays
            let clientFacingID = candidate.tsdbEventID ?? espnEventID
            let league = candidate.game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))
            let extras = summary.extras(league: league, isFinal: isFinal)
            var payload = CachedPlays(
                eventID: clientFacingID,
                // The skip check compares this to the scoreboard's lastPlay.id. Drive play
                // IDs aren't guaranteed to share that format, so for football record the
                // scoreboard's own ID rather than risk a re-fetch on every tick.
                lastPlayId: summary.playsFromDrives
                    ? (candidate.game.lastPlayScoreboardID ?? plays.last?.id ?? "")
                    : (plays.last?.id ?? candidate.game.lastPlayScoreboardID ?? ""),
                plays: plays,
                isFinal: isFinal,
                fetchedAt: Date(),
                extras: extras
            )
            payload.apply(extras)
            await storeLivePlayerFeed(
                summary: summary, candidate: candidate, espnEventID: espnEventID,
                league: league, isFinal: isFinal, context: context, isDebug: isDebug
            )
            // Fouls and timeouts need each play's team, which the cached plays don't keep;
            // count them now (ESPN team IDs: this runs before the TheSportsDB translation).
            if candidate.sport == "basketball", !isFinal {
                payload.basketballTally = BasketballPlayTally(
                    plays: plays, teamIDs: summary.playTeamIDs ?? [],
                    homeTeamID: candidate.game.idHomeTeam, awayTeamID: candidate.game.idAwayTeam,
                    league: league
                )
            }
            if isFinal {
                // Final state: persist to the SQLite archive (durable, no TTL) and flush the
                // hot Redis keys so we don't double-store the same blob. Falls back to a Redis
                // 24h TTL if the archive isn't available for some reason.
                if let archive = context.application.pbpArchive {
                    do {
                        try await archive.upsert(
                            cached: payload,
                            espnEventID: espnEventID,
                            tsdbEventID: candidate.tsdbEventID,
                            sport: candidate.sport,
                            league: candidate.league
                        )
                        _ = try? await context.application.redis.delete(primaryKey).get()
                        if let secondaryKey {
                            _ = try? await context.application.redis.delete(secondaryKey).get()
                        }
                    } catch {
                        Self.logger.warning("PBP archive upsert failed — falling back to Redis TTL", metadata: [
                            "eventID": "\(espnEventID)", "error": "\(error)"
                        ])
                        try await context.application.redis.setex(
                            primaryKey, toJSON: payload, expirationInSeconds: 60 * 60 * 24
                        )
                    }
                } else {
                    try await context.application.redis.setex(
                        primaryKey, toJSON: payload, expirationInSeconds: 60 * 60 * 24
                    )
                    if let secondaryKey {
                        try? await context.application.redis.setex(
                            secondaryKey, toJSON: payload, expirationInSeconds: 60 * 60 * 24
                        )
                    }
                }
            } else {
                // Live: overwritten next tick when `lastPlay.id` changes. The TTL only
                // catches games that never reach the final/archive path (postponed,
                // dropped off the board) so their keys don't live forever.
                try await context.application.redis.setex(
                    primaryKey, toJSON: payload, expirationInSeconds: CachedPlays.liveTTLSeconds
                )
                if let secondaryKey {
                    try? await context.application.redis.setex(
                        secondaryKey, toJSON: payload, expirationInSeconds: CachedPlays.liveTTLSeconds
                    )
                }
            }
            return .fetched(scored(extras.excitement, tally: payload.basketballTally))
        } catch {
            Self.logger.debug("PBP fetch failed", metadata: [
                "sport": "\(candidate.sport)",
                "eventID": "\(espnEventID)",
                "error": "\(error)"
            ])
            return .failed
        }
    }

    /// Keeps the server-only `LivePlayerFeed` for custom player alerts, from the summary
    /// just fetched. Best-effort: a failure here must never cost the play-by-play.
    private func storeLivePlayerFeed(
        summary: ESPNSummaryResponse,
        candidate: PBPCandidate,
        espnEventID: String,
        league: Leagues?,
        isFinal: Bool,
        context: Queues.QueueContext,
        isDebug: Bool
    ) async {
        guard candidate.sport != "soccer" else { return }
        if let sport = league.map(SportType.init(league:)), candidate.league == FantasyService.espnPath(for: sport)?.league {
            await FantasyService.ingest(
                summary: summary, sport: sport, espnEventID: espnEventID, tsdbEventID: candidate.tsdbEventID,
                app: context.application, isDebug: isDebug
            )
        }
        guard let feed = LivePlayerFeed(
            summary: summary,
            sportType: league.map(SportType.init(league:)),
            espnEventID: espnEventID,
            tsdbEventID: candidate.tsdbEventID,
            sport: candidate.sport,
            league: candidate.league,
            isFinal: isFinal,
            fetchedAt: Date()
        ) else { return }
        let key = RedisEndpoint.ESPN.livePlayers(espnEventID).getValue(isDebug: isDebug)
        do {
            try await context.application.redis.setex(key, toJSON: feed, expirationInSeconds: LivePlayerFeed.ttlSeconds)
        } catch {
            Self.logger.debug("Live player feed write failed", metadata: [
                "eventID": "\(espnEventID)", "error": "\(error)"
            ])
        }
    }

    // MARK: - Forward schedule window

    /// Max ESPN day-board fetches in flight while building the forward window.
    static let forwardWindowConcurrency = 6

    /// `bucket` with each of `games` swapped in for the game with the same `idEvent`, or
    /// appended when there is none. For sources that own their games outright (NASCAR),
    /// where a fresh copy is the whole truth rather than an overlay.
    static func replacingGames(in bucket: LiveEvent?, with games: [Game]) -> LiveEvent {
        let fresh = Dictionary(games.compactMap { game in game.idEvent.map { ($0, game) } }, uniquingKeysWith: { _, new in new })
        var seen = Set<String>()
        var events: [Game] = (bucket?.events ?? []).map { game in
            guard let id = game.idEvent, let replacement = fresh[id] else { return game }
            seen.insert(id)
            return replacement
        }
        events += games.filter { game in game.idEvent.map { !seen.contains($0) } ?? true }
        return LiveEvent(events: events)
    }

    /// The live tennis bucket from the per-tour ESPN boards: one row per match.
    ///
    /// ESPN serves a combined event's entire draw (a slam, Indian Wells, Miami, Madrid,
    /// Rome, Cincinnati…) on both the `atp` and the `wta` board under the same match IDs.
    /// Each row takes its tour from its draw (`TennisDraw`), not from the board, so the two
    /// copies are identical and keeping the first is lossless. Boards are walked in a fixed
    /// league order so "first" is the same every tick — a winner that flipped between ticks
    /// made the v2 delta protocol (keyed by idEvent) re-send the whole draw on every push.
    /// Draw placeholders are schedule-only; on the live feed they'd show as a live card.
    /// `internal` for tests.
    static func tennisLiveEvent(from boards: [Leagues: Scoreboard]) -> LiveEvent {
        let ordered = boards.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { league -> [Game] in
            guard let board = boards[league] else { return [] }
            return LiveEvent(events: board, league: league)?.events ?? []
        }
        let matches = ordered.filter { !$0.isTennisDrawPlaceholder }
        return LiveEvent(events: dedupedByEventID(matches))
    }

    /// Keeps the first occurrence of each event ID. A game without one can't be addressed,
    /// so it passes through untouched rather than being collapsed against other ID-less games.
    static func dedupedByEventID(_ games: [Game]) -> [Game] {
        var seen = Set<String>()
        return games.filter { game in
            guard let id = game.idEvent else { return true }
            return seen.insert(id).inserted
        }
    }

    /// Collapses duplicate events within each sport bucket, keeping first occurrence.
    /// `LiveScore.merging` concatenates without dedup, so the live board and the forward
    /// window can each contribute the same fixture. `internal` for tests.
    static func dedupedByEventID(_ score: LiveScore) -> LiveScore {
        func dedup(_ event: LiveEvent?) -> LiveEvent? {
            guard let event else { return nil }
            return LiveEvent(events: dedupedByEventID(event.events))
        }
        return LiveScore(
            nba: dedup(score.nba), mlb: dedup(score.mlb), soccer: dedup(score.soccer),
            nfl: dedup(score.nfl), nhl: dedup(score.nhl), golf: dedup(score.golf),
            tennis: dedup(score.tennis), racing: dedup(score.racing),
            cricket: dedup(score.cricket),
            f1Standings: score.f1Standings, worldCup: score.worldCup
        )
    }

    /// Fetches one league's next `daysAhead` day-boards and returns its games, deduped by
    /// event id. Bounded at `forwardWindowConcurrency` in flight — an unbounded fan-out here
    /// would fire `daysAhead` requests at ESPN at once and trip its global 429 breaker, which
    /// halts *all* ESPN traffic.
    ///
    /// Days are keyed in US Eastern because that is how ESPN buckets its boards; the id dedup
    /// absorbs the resulting overlap at the UTC boundary. `internal` so tests can drive the
    /// real implementation rather than a copy of it.
    static func forwardWindowGames(
        league: Leagues,
        daysAhead: Int,
        client: some Client,
        now: Date = Date()
    ) async -> [Game] {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        df.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = df.timeZone

        let days: [Int] = (1...max(1, daysAhead)).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            return Int(df.string(from: date))
        }

        var collected: [Game] = []
        var iterator = days.makeIterator()
        await withTaskGroup(of: [Game].self) { group in
            func addNext() {
                guard let ymd = iterator.next() else { return }
                group.addTask {
                    do {
                        let scoreboard = try await Integrator.getESPNScoreboard(for: league, client, dates: ymd)
                        return LiveEvent(events: scoreboard, league: league)?.events ?? []
                    } catch {
                        logger.debug("Forward window fetch failed", metadata: [
                            "league": "\(league)", "date": "\(ymd)", "error": "\(error)"
                        ])
                        return []
                    }
                }
            }
            for _ in 0..<min(forwardWindowConcurrency, days.count) { addNext() }
            while let games = await group.next() {
                collected.append(contentsOf: games)
                addNext()
            }
        }

        var seen = Set<String>()
        return collected.filter { game in
            guard let id = game.idEvent else { return true }
            return seen.insert(id).inserted
        }
    }

    /// Fetches ESPN scoreboards for the next `daysAhead` days for each of the four big
    /// team leagues and caches the result.
    ///
    /// This is also our schedule backfill. TheSportsDB is the primary schedule source, but
    /// it publishes new seasons late — in Aug 2026 it carried 17 NBA games for all of
    /// 2026-27 while ESPN had the full season — so a TSDB-only schedule leaves the calendar
    /// empty months ahead. Everything ESPN reports in the window is carried (not just
    /// `playoff != nil`, which was the old behaviour and dropped every regular-season game);
    /// `mergeESPNIntoSchedule` then matches what TSDB already has and appends only the rest.
    ///
    /// Safe to re-run: the hourly TheSportsDB rebuild resets the schedule from scratch, and
    /// the append path's `alreadyScheduled` check drops any fixture TSDB has since published,
    /// so appended games can't accumulate or duplicate.
    ///
    /// Refreshed every 60 minutes — the fetch is bounded at
    /// `forwardWindowConcurrency` in flight, so the wider horizon costs seconds, not minutes.
    private func fetchForwardScheduleWindowIfStale(
        context: Queues.QueueContext,
        isDebug: Bool,
        daysAhead: Int
    ) async -> LiveScore {
        let cacheKey = RedisEndpoint.ESPN.postseasonWindow.getValue(isDebug: isDebug)
        let updateKey = RedisEndpoint.ESPN.postseasonWindowLastUpdate.getValue(isDebug: isDebug)

        // The claim alone paces refreshes — deliberately NOT `claim && cachedExists`.
        // Requiring the cached value too means a missing/evicted `cacheKey` (first boot,
        // maxmemory eviction, or the `try?`-swallowed setex failing on a multi-MB value)
        // makes this fall through on EVERY minutely tick and start another 480-request
        // window. Returning an empty window for the rest of the hour is the safe failure:
        // the schedule keeps whatever it already had, and the next hour retries.
        if let lastUpdate = try? await context.application.redis.get(updateKey, asJSON: Date.self),
           Date().timeIntervalSince(lastUpdate) < 60 * 60 {
            return (try? await context.application.redis.get(cacheKey, asJSON: LiveScore.self)) ?? LiveScore()
        }

        // Claim the refresh BEFORE fetching, not after. This job's JobLock ttl (50s) was
        // sized when the window was 28 sequential requests; it is now 480, which can
        // outlast the lock. If the marker were only written on completion, every
        // subsequent minutely tick would see a stale marker, take the expired lock, and
        // start its own 480-request window — runs stacking until ESPN's global 429
        // breaker trips and halts all ESPN traffic. Claiming up front bounds this to one
        // refresh per hour no matter how long a run takes or how it fails.
        //
        // The claim carries a TTL slightly over the refresh interval so a process that
        // dies mid-refresh cannot wedge the window permanently; the previous window stays
        // served from `cacheKey` in the meantime.
        try? await context.application.redis.setex(updateKey, toJSON: Date(), expirationInSeconds: 60 * 70)

        let playoffLeagues: [(league: Leagues, sport: SportType)] = [
            (.nba, .basketball), (.nhl, .hockey), (.mlb, .mlb), (.nfl, .nfl)
        ]

        var eventsBySport: [SportType: [Game]] = [:]
        for (league, sport) in playoffLeagues {
            let collected = await Self.forwardWindowGames(
                league: league, daysAhead: daysAhead, client: context.application.client
            )
            if !collected.isEmpty {
                eventsBySport[sport] = collected
            }
        }

        let window = LiveScore(
            nba: eventsBySport[.basketball].map { LiveEvent(events: $0) },
            mlb: eventsBySport[.mlb].map { LiveEvent(events: $0) },
            nfl: eventsBySport[.nfl].map { LiveEvent(events: $0) },
            nhl: eventsBySport[.hockey].map { LiveEvent(events: $0) }
        )

        // Cache TTL is deliberately longer than the refresh interval: the marker above is
        // what paces refreshes, and keeping the last good window past its refresh window
        // means a failed refresh degrades to slightly-stale rather than to nothing.
        try? await context.application.redis.setex(cacheKey, toJSON: window, expirationInSeconds: 60 * 90)
        let total = [window.nba, window.mlb, window.nfl, window.nhl].compactMap { $0?.events.count }.reduce(0, +)
        Self.logger.info("Forward schedule window refreshed", metadata: [
            "daysAhead": "\(daysAhead)", "totalGames": "\(total)"
        ])
        return window
    }

    /// Detects newly started games and sends push-to-start APNS notifications
    /// to users who have those teams as favorites.
    private func sendPushToStartForNewGames(
        newResult: LiveScore,
        previousResult: LiveScore?,
        aliases: [String: Set<String>],
        context: Queues.QueueContext,
        isDebug: Bool
    ) async {
        let newlyStarted = Self.detectNewlyStartedGames(newResult: newResult, previousResult: previousResult)
        guard !newlyStarted.isEmpty else { return }
        Self.logger.info("Detected \(newlyStarted.count) newly started games for push-to-start")

        // Per-game "went live" record so we can later answer "how late did ESPN flip
        // this game to `in` relative to its scheduled kickoff?" without guessing.
        // The detection is minutely, so this server timestamp ≈ ESPN's flip time ±60s.
        let now = context.application.appClock.now
        for game in newlyStarted {
            let lateByMin = game.isoDate.map { now.timeIntervalSince($0) / 60 }
            Self.logger.info("Game went live", metadata: [
                "eventID": "\(game.idEvent ?? "?")",
                "league": "\(game.idLeague ?? "?")",
                "match": "\(game.strHomeTeam) vs \(game.strAwayTeam)",
                "scheduledKickoff": "\(game.strTimestamp ?? "?")",
                "espnFlippedLateByMin": "\(lateByMin.map { String(format: "%.1f", $0) } ?? "?")",
            ])
        }

        guard context.application.storage[APNSConfiguredKey.self] == true else {
            Self.logger.warning("APNS not configured — skipping push-to-start notifications")
            return
        }

        await Self.runPushToStartPhase(
            newlyStarted: newlyStarted,
            aliases: aliases,
            kv: context.application.kv,
            apns: context.application.apnsSending,
            clock: context.application.appClock,
            isDebug: isDebug,
            logger: Self.logger,
            metrics: context.application.pushMetrics,
            telemetry: context.application.telemetry
        )
    }

    // MARK: - Testable helpers

    /// Pure transition detection — a game is "newly started" when its `strStatus`
    /// first flips to `"in"` between the previous tick and this one. Kept static
    /// + pure so the branch is trivially unit-testable with two LiveScore inputs.
    static func detectNewlyStartedGames(newResult: LiveScore, previousResult: LiveScore?) -> [Game] {
        let allNewGames = collectAllGamesFromLiveScore(newResult)
        let allPreviousGames = collectAllGamesFromLiveScore(previousResult)

        let previousIDs = Set(
            allPreviousGames
                .filter { !$0.hasDoneStatus && $0.strStatus == "in" }
                .compactMap(\.idEvent)
        )
        return allNewGames.filter { game in
            guard let eventID = game.idEvent,
                  game.strStatus == "in",
                  !previousIDs.contains(eventID) else { return false }
            return true
        }
    }

    /// Static equivalent of `collectAllGames(from:)` — needed because the transition
    /// detection logic is also static. Keeping them in lockstep matters: a divergence
    /// here would break the push-to-start pipeline silently.
    static func collectAllGamesFromLiveScore(_ liveScore: LiveScore?) -> [Game] {
        guard let liveScore else { return [] }
        var games: [Game] = []
        games.append(contentsOf: liveScore.nba?.events ?? [])
        games.append(contentsOf: liveScore.mlb?.events ?? [])
        games.append(contentsOf: liveScore.soccer?.events ?? [])
        games.append(contentsOf: liveScore.nfl?.events ?? [])
        games.append(contentsOf: liveScore.nhl?.events ?? [])
        games.append(contentsOf: liveScore.golf?.events ?? [])
        games.append(contentsOf: liveScore.tennis?.events ?? [])
        games.append(contentsOf: liveScore.racing?.events ?? [])
        // Cricket is left out on purpose: no Live Activities for cricket in v1. Its scores
        // are display text ("137 & 144/2 (40 ov)"), and the activity content state's
        // `homeScore`/`awayScore` are Ints.
        // TODO(cricket): Live Activities — needs a cricket content state (innings text).
        return games
    }

    /// Scans push-to-start registrations, matches newly-started games against
    /// favorites and auto-follow event IDs, and dispatches pushes through the
    /// APNSSending seam. Deduplicates via `SentPushToStart-{token}-{eventID}` keys.
    ///
    /// An auto-follow ID matches a game by any ID it goes by: the board's ESPN ID or
    /// the schedule's TheSportsDB ID (`aliases`, ESPN ID → others; read from
    /// `EventAliasStore` when nil). The app follows by the schedule's ID. Matches and
    /// the push itself stay keyed by the ESPN ID, so a game is pushed once per install.
    ///
    /// Iterates both production (`PushToStart-`) and sandbox (`debug-PushToStart-`)
    /// keyspaces unconditionally so a single server can serve both Xcode dev
    /// devices and TestFlight / App Store users at the same time.
    static func runPushToStartPhase(
        newlyStarted: [Game],
        aliases: [String: Set<String>]? = nil,
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        isDebug: Bool,
        logger: Logger,
        metrics: PushMetrics? = nil,
        telemetry: Telemetry? = nil
    ) async {
        let envPrefixes: [(prefix: String, env: APNSEnvironment)] = [
            ("PushToStartByInstall-", .production),
            ("debug-PushToStartByInstall-", .sandbox),
        ]

        let newlyStartedIDs = Set(newlyStarted.compactMap(\.idEvent))
        var aliasesByID: [String: Set<String>] = [:]
        if let aliases {
            aliasesByID = aliases
        } else {
            aliasesByID = await EventAliasStore.load(Array(newlyStartedIDs), kv: kv, isDebug: isDebug)
        }

        let (teamShortByID, teamNameByID, teamShortByName) = await loadTeamAbbreviationTables(kv: kv, isDebug: isDebug)

        for spec in envPrefixes {
            let installKeys = (try? await kv.scanKeys(matching: "\(spec.prefix)*")) ?? []
            if !installKeys.isEmpty {
                logger.info("Scanning \(installKeys.count) push-to-start installs [\(spec.env.rawValue)]")
            }

            for installKey in installKeys {
                guard let install = try? await kv.getJSON(installKey, as: PushToStartInstall.self) else { continue }
                let favoritesSet = Set(install.favorites)
                let eventIDsSet = Set(install.eventIDs)

                // Per-install dedup of matches: a game on the favorites list AND
                // the auto-follow list must only fire once. Use a set of eventIDs.
                var matchedEventIDs = Set<String>()
                for game in newlyStarted {
                    guard let eventID = game.idEvent, install.accepts(game) else { continue }
                    let isFavoriteMatch = install.followsTeam(in: game, favorites: favoritesSet)
                    let gameIDs = EventAliasStore.ids(of: game, in: aliasesByID)
                    let isEventIDMatch = newlyStartedIDs.contains(eventID) && !eventIDsSet.isDisjoint(with: gameIDs)
                    guard isFavoriteMatch || isEventIDMatch else { continue }
                    guard matchedEventIDs.insert(eventID).inserted else { continue }

                    let via = isFavoriteMatch ? (isEventIDMatch ? "favorites+eventID" : "favorites") : "eventID"
                    logger.info("Matching \(game.strHomeTeam) vs \(game.strAwayTeam) → install \(install.installID.prefix(8))... token \(install.token.prefix(8))... [\(spec.env.rawValue)] (via \(via))")
                    await sendPushToStartNotification(
                        game: game,
                        token: install.token,
                        environment: spec.env,
                        kv: kv,
                        apns: apns,
                        clock: clock,
                        logger: logger,
                        metrics: metrics,
                        telemetry: telemetry,
                        teamShortByID: teamShortByID,
                        teamNameByID: teamNameByID,
                        teamShortByName: teamShortByName
                    )
                }
            }
        }
    }

    /// Loads the cached teams payload and builds the three lookup tables
    /// push-to-start needs for compact-island abbreviations: ID→short (primary),
    /// ID→name (cross-sport collision validation), and name→short (fallback when
    /// the ID is wrong). Shared by the transition path and the already-live path.
    static func loadTeamAbbreviationTables(
        kv: KeyValueStore,
        isDebug: Bool
    ) async -> (shortByID: [String: String], nameByID: [String: String], shortByName: [String: String]) {
        let teamsKey = RedisEndpoint.teams.getValue(isDebug: isDebug).rawValue
        var teamShortByID: [String: String] = [:]
        var teamNameByID: [String: String] = [:]
        var teamShortByName: [String: String] = [:]
        if let teams = try? await kv.getJSON(teamsKey, as: [Team].self) {
            for team in teams {
                guard let id = team.idTeam else { continue }
                if let name = team.strTeam {
                    teamNameByID[id] = name
                    if let short = team.strTeamShort, !short.isEmpty {
                        teamShortByID[id] = short
                        teamShortByName[name] = short
                    }
                } else if let short = team.strTeamShort, !short.isEmpty {
                    teamShortByID[id] = short
                }
            }
        }
        return (teamShortByID, teamNameByID, teamShortByName)
    }

    /// Fires push-to-start for games that are ALREADY live when a single install
    /// registers. The scheduled path only sends on the not-`in`→`in` transition,
    /// so a user who taps "Follow" (or "Follow World Cup") mid-match would get no
    /// Live Activity until the next kickoff. Called inline from the register route.
    ///
    /// Matches the install's favorites / auto-follow event IDs against the live
    /// scoreboard and sends a start for each. The shared
    /// `SentPushToStart-{token}-{eventID}` claim inside `sendPushToStartNotification`
    /// dedupes against the transition path, so this never double-fires.
    static func sendStartsForAlreadyLiveGames(
        install: PushToStartInstall,
        liveGames: [Game],
        environment: APNSEnvironment,
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        isDebug: Bool,
        logger: Logger,
        metrics: PushMetrics? = nil,
        telemetry: Telemetry? = nil
    ) async {
        let favoritesSet = Set(install.favorites)
        let eventIDsSet = Set(install.eventIDs)
        guard !favoritesSet.isEmpty || !eventIDsSet.isEmpty else { return }

        let liveNow = liveGames.filter { $0.strStatus == "in" && !$0.hasDoneStatus }
        guard !liveNow.isEmpty else { return }

        let (teamShortByID, teamNameByID, teamShortByName) = await loadTeamAbbreviationTables(kv: kv, isDebug: isDebug)
        // The install may follow by the schedule's ID; ESPNFetchJob records each live
        // game's other IDs every tick.
        var aliases: [String: Set<String>] = [:]
        if !eventIDsSet.isEmpty {
            aliases = await EventAliasStore.load(liveNow.compactMap(\.idEvent), kv: kv, isDebug: isDebug)
        }

        var matchedEventIDs = Set<String>()
        for game in liveNow {
            guard let eventID = game.idEvent, install.accepts(game) else { continue }
            let isFavoriteMatch = install.followsTeam(in: game, favorites: favoritesSet)
            let isEventIDMatch = !eventIDsSet.isDisjoint(with: EventAliasStore.ids(of: game, in: aliases))
            guard isFavoriteMatch || isEventIDMatch else { continue }
            guard matchedEventIDs.insert(eventID).inserted else { continue }

            let via = isFavoriteMatch ? (isEventIDMatch ? "favorites+eventID" : "favorites") : "eventID"
            logger.info("Already-live match \(game.strHomeTeam) vs \(game.strAwayTeam) → install \(install.installID.prefix(8))... [\(environment.rawValue)] (via \(via))")
            await sendPushToStartNotification(
                game: game,
                token: install.token,
                environment: environment,
                kv: kv,
                apns: apns,
                clock: clock,
                logger: logger,
                metrics: metrics,
                telemetry: telemetry,
                teamShortByID: teamShortByID,
                teamNameByID: teamNameByID,
                teamShortByName: teamShortByName
            )
        }
    }

    /// Sends a push-to-start APNS notification, deduplicating via
    /// `SentPushToStart-{token}-{eventID}` keys (8h TTL). Cleans up stale tokens
    /// when APNS reports the token as dead.
    ///
    /// `environment` selects which APNS gateway to send to (sandbox vs production)
    /// and which Redis keyspace to read/delete from for dedup and cleanup.
    /// Live Activity `awayTeam` attribute for F1. Must match the app's
    /// `GameViewModel.raceActivitySubtitle` so update matching agrees.
    static func raceActivitySubtitle(for game: Game) -> String {
        if let tour = game.golfTour { return tour.leagueName }
        return game.racingSeries?.leagueName ?? "Formula 1"
    }

    static func sendPushToStartNotification(
        game: Game,
        token: String,
        environment: APNSEnvironment,
        kv: KeyValueStore,
        apns: APNSSending,
        clock: AppClock,
        logger: Logger,
        metrics: PushMetrics? = nil,
        telemetry: Telemetry? = nil,
        teamShortByID: [String: String] = [:],
        teamNameByID: [String: String] = [:],
        teamShortByName: [String: String] = [:]
    ) async {
        guard let eventID = game.idEvent else { return }
        let homeTeam = game.strHomeTeam
        // F1's and golf's strAwayTeam is whoever leads right now; a static attribute would
        // freeze it. Golf follows the tour's board; the app names a player when one is a favourite.
        let awayTeam = game.usesLeaderboardActivity ? Self.raceActivitySubtitle(for: game) : game.strAwayTeam
        // Validate the ID-based lookup by name to guard against cross-sport ID collisions
        // (e.g. ESPN NBA ID 18 ≠ ESPN NHL ID 18 — a wrong translation would return "LAC"
        // for the Knicks). Fall back to name-based lookup if the ID resolves to a different team.
        // Races have no team code: label the island with the series ("INDY", "WEC").
        let raceShort: String? = game.isRace ? LiveActivityRace.seriesCode(for: game) : nil
        let homeTeamShort = raceShort ?? game.idHomeTeam.flatMap { id -> String? in
            guard teamNameByID[id] == homeTeam else { return nil }
            return teamShortByID[id]
        } ?? teamShortByName[homeTeam] ?? game.homeAbbreviation.nilIfBlankCode
        let awayTeamShort = game.idAwayTeam.flatMap { id -> String? in
            guard teamNameByID[id] == awayTeam else { return nil }
            return teamShortByID[id]
        } ?? teamShortByName[awayTeam] ?? (game.usesLeaderboardActivity ? nil : game.awayAbbreviation.nilIfBlankCode)

        // Dedup key namespacing follows the registration's environment so a
        // sandbox token and a prod token watching the same event don't share
        // dedup state (one's success would silence the other).
        //
        // Atomic SET NX EX: only one caller — across all server instances — wins
        // the claim. Losers skip silently. Closes the TOCTOU window the previous
        // exists() → setString() pair had between multi-replica deploys.
        let sentKey = RedisEndpoint.sentPushToStart(token, eventID).getValue(isDebug: environment == .sandbox).rawValue
        let claimed = (try? await kv.setIfAbsent(sentKey, value: "1", ttl: 60 * 60 * 8)) ?? false
        guard claimed else {
            logger.info("Lost push-to-start claim for \(eventID) → \(token.prefix(8))... — skipping")
            await metrics?.recordDedup(hit: true)
            return
        }
        await metrics?.recordDedup(hit: false)

        let attributes = LiveSportAttributes(
            homeTeam: homeTeam,
            awayTeam: awayTeam,
            eventID: eventID,
            homeTeamShort: homeTeamShort,
            awayTeamShort: awayTeamShort,
            displaysHomeFirst: game.displaysHomeFirst ? true : nil,
            homeColorHex: game.isIndividualSport ? nil : game.homeTeamColor,
            awayColorHex: game.isIndividualSport ? nil : game.awayTeamColor,
            homeBadgeURL: game.isIndividualSport ? nil : game.strHomeTeamBadge,
            awayBadgeURL: game.isIndividualSport ? nil : game.strAwayTeamBadge,
            sport: game.sportType?.rawValue
        )
        let tennisSets = game.isTennisMatch ? game.tennisSetsWon : nil
        let contentState = ContentState(
            homeScore: tennisSets?.home ?? Int(game.intHomeScore ?? "") ?? 0,
            awayScore: tennisSets?.away ?? Int(game.intAwayScore ?? "") ?? 0,
            status: game.strStatus,
            progress: game.strProgress,
            // F1's and golf's lastPlay is the full leaderboard: too big for APNS, and
            // `race` covers it.
            lastPlay: game.usesLeaderboardActivity || game.isTennisMatch ? nil : game.lastPlay,
            situation: LiveActivitySituation(game.situation),
            race: APNSJob.leaderboardContent(event: game, f1Standings: nil, following: awayTeam),
            soccer: LiveActivitySoccer(game: game),
            tennis: LiveActivityTennis(game: game)
        )

        do {
            // Send on the registered gateway; on badDeviceToken, retry the opposite
            // one. A device that registered under the wrong APNS environment (e.g. a
            // sandbox token labeled production) would otherwise never receive a start.
            let (_, delivered) = try await sendWithEnvironmentFallback(primary: environment) { env in
                try await apns.sendPushToStart(
                    deviceToken: token,
                    appID: "com.KomodoLLC.SportsCal",
                    attributes: attributes,
                    contentState: contentState,
                    alertTitle: game.usesLeaderboardActivity ? homeTeam : "\(homeTeam) vs \(awayTeam)",
                    alertBody: game.isRace ? "Session is live"
                        : (game.golfTour != nil ? "Play is under way" : (game.isTennisMatch ? "Match is starting now!" : "Game is starting now!")),
                    timestamp: Int(clock.now.timeIntervalSince1970),
                    environment: env
                )
            }
            if delivered != environment {
                logger.warning("push-to-start for \(eventID) delivered on \(delivered.rawValue) after \(environment.rawValue) returned badDeviceToken — token \(token.prefix(8))... registered under the wrong APNS environment")
                await telemetry?.warning("pushtostart.env_corrected", [
                    "registered": environment.rawValue,
                    "delivered": delivered.rawValue,
                    "event": eventID,
                ])
            }
            logger.info("Sent push-to-start for \(homeTeam) vs \(awayTeam) to token \(token.prefix(8))... [\(delivered.rawValue)]")
            await metrics?.recordSend(kind: .start)
            await telemetry?.info("pushtostart.sent", ["event": eventID, "env": delivered.rawValue])
        } catch let sendError as APNSSendError {
            logger.error("Failed to send push-to-start for event \(eventID) [\(environment.rawValue)]: \(sendError.reason.rawValue) \(sendError.underlying ?? "")")
            await metrics?.recordError(sendError.reason)
            await telemetry?.error("pushtostart.failed", ["event": eventID, "reason": sendError.reason.rawValue])
            if sendError.isStaleToken {
                // Both gateways rejected the token → genuinely dead. Remove the
                // install across the matching keyspace.
                logger.warning("Removing stale push-to-start token \(token.prefix(8))... [\(environment.rawValue)]")
                // Reverse-index lookup gives us the installID so we can delete the
                // install record without iterating every install in the namespace.
                let indexKey = RedisEndpoint.pushToStartTokenIndex(token).getValue(isDebug: environment == .sandbox).rawValue
                var toDelete: [String] = [indexKey]
                if let installID = try? await kv.getString(indexKey) {
                    let installKey = RedisEndpoint.pushToStartByInstall(installID).getValue(isDebug: environment == .sandbox).rawValue
                    toDelete.append(installKey)
                }
                // Also clear this token's dedup claims (both env namespaces) so a
                // re-registration of the SAME token isn't blocked from retrying for
                // the 8h claim TTL — the bug that left re-registered devices stuck.
                for prefix in ["SentPushToStart-", "debug-SentPushToStart-"] {
                    if let claims = try? await kv.scanKeys(matching: "\(prefix)\(token)-*") {
                        toDelete.append(contentsOf: claims)
                    }
                }
                _ = try? await kv.delete(toDelete)
                await metrics?.recordCleanup(reason: sendError.reason.rawValue)
                // A registration removed here is the long-TTL downside materializing:
                // a token that rotated or died without the client re-registering.
                // Watch this against `pushtostart.token_rotated` to tune the TTL.
                await telemetry?.warning("pushtostart.token_cleaned", [
                    "reason": sendError.reason.rawValue,
                    "env": environment.rawValue,
                ])
            } else {
                // Transient: release the claim so the next cycle can retry rather
                // than waiting out the 8h TTL with no actual notification delivered.
                _ = try? await kv.delete([sentKey])
            }
        } catch {
            logger.error("Failed to send push-to-start for event \(eventID) [\(environment.rawValue)]: \(error)")
            await metrics?.recordError(.other)
            await telemetry?.error("pushtostart.failed", ["event": eventID, "reason": "other"])
            _ = try? await kv.delete([sentKey])
        }
    }

    /// Collects all games from all sports in a LiveScore
    private func collectAllGames(from liveScore: LiveScore?) -> [Game] {
        guard let liveScore else { return [] }
        var games: [Game] = []
        games.append(contentsOf: liveScore.nba?.events ?? [])
        games.append(contentsOf: liveScore.mlb?.events ?? [])
        games.append(contentsOf: liveScore.soccer?.events ?? [])
        games.append(contentsOf: liveScore.nfl?.events ?? [])
        games.append(contentsOf: liveScore.nhl?.events ?? [])
        games.append(contentsOf: liveScore.golf?.events ?? [])
        games.append(contentsOf: liveScore.tennis?.events ?? [])
        games.append(contentsOf: liveScore.racing?.events ?? [])
        return games
    }

    /// Translates ESPN team IDs to TheSportsDB IDs in all games within a LiveScore
    /// The `ESPN-ID-Map` scope for `game`: its league's bucket, else the bucket it rides in.
    static func mappingBucket(for game: Game, fallback: String) -> String {
        game.idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:))?.sportBucket ?? fallback
    }

    private func translateTeamIDs(in liveScore: LiveScore, using mapping: [String: String]) -> LiveScore {
        // Keys in the mapping are sport-scoped (e.g. "nba:18") to prevent cross-sport
        // collisions where ESPN reuses the same numeric ID across different sports.
        // The scope is the game's own league where it has one: the football bucket also
        // holds college games, whose ESPN IDs overlap the NFL's (Auburn is 2, the Bills
        // are 2) and which have no TheSportsDB IDs to translate to.
        func translateEvents(_ events: [Game], bucket fallbackBucket: String) -> [Game] {
            events.map { game in
                let bucket = Self.mappingBucket(for: game, fallback: fallbackBucket)
                let homeID = game.idHomeTeam.flatMap { mapping["\(bucket):\($0)"] } ?? game.idHomeTeam
                let awayID = game.idAwayTeam.flatMap { mapping["\(bucket):\($0)"] } ?? game.idAwayTeam
                guard homeID != game.idHomeTeam || awayID != game.idAwayTeam else { return game }
                return game.updated(idHomeTeam: homeID, idAwayTeam: awayID)
            }
        }

        return LiveScore(
            nba: liveScore.nba.map { LiveEvent(events: translateEvents($0.events, bucket: "nba")) },
            mlb: liveScore.mlb.map { LiveEvent(events: translateEvents($0.events, bucket: "mlb")) },
            soccer: liveScore.soccer.map { LiveEvent(events: translateEvents($0.events, bucket: "soccer")) },
            nfl: liveScore.nfl.map { LiveEvent(events: translateEvents($0.events, bucket: "nfl")) },
            nhl: liveScore.nhl.map { LiveEvent(events: translateEvents($0.events, bucket: "nhl")) },
            golf: liveScore.golf.map { LiveEvent(events: translateEvents($0.events, bucket: "golf")) },
            tennis: liveScore.tennis.map { LiveEvent(events: translateEvents($0.events, bucket: "tennis")) },
            racing: liveScore.racing.map { LiveEvent(events: translateEvents($0.events, bucket: "racing")) },
            // ESPN-only with its own namespaced IDs (`cricket-…`): nothing to translate.
            cricket: liveScore.cricket
        )
    }
    
    // MARK: - Schedule Merge

    /// Merges ESPN live data into the TheSportsDB-sourced schedule, updating scores/statuses
    /// while preserving TheSportsDB identifiers and scheduled start times.
    func mergeESPNIntoSchedule(schedule: LiveScore, espn: LiveScore, resolver: TeamAliasResolver) -> LiveScore {
        LiveScore(
            nba: mergeSportEvents(schedule: schedule.nba, espn: espn.nba, resolver: resolver),
            mlb: mergeSportEvents(schedule: schedule.mlb, espn: espn.mlb, resolver: resolver),
            soccer: mergeSportEvents(schedule: schedule.soccer, espn: espn.soccer, resolver: resolver),
            nfl: mergeSportEvents(schedule: schedule.nfl, espn: espn.nfl, resolver: resolver),
            nhl: mergeSportEvents(schedule: schedule.nhl, espn: espn.nhl, resolver: resolver),
            golf: mergeSportEvents(schedule: schedule.golf, espn: espn.golf, resolver: resolver),
            tennis: mergeSportEvents(schedule: schedule.tennis, espn: espn.tennis, resolver: resolver),
            racing: mergeSportEvents(schedule: schedule.racing, espn: espn.racing, resolver: resolver),
            // Same upstream on both sides, so an exact idEvent merge (`mergeSportEvents`'
            // team-name matching and field-by-field rebuild would drop `endDate`).
            cricket: ESPNCricketJob.mergingLive(schedule: schedule.cricket, live: espn.cricket),
            // Ridealong enrichments live on the schedule blob; carry them through or
            // every live tick wipes them until the hourly enrichment jobs re-attach
            // (symptom: Bracket CTA / F1 standings flicker in and out on the client).
            f1Standings: schedule.f1Standings ?? espn.f1Standings,
            worldCup: schedule.worldCup ?? espn.worldCup
        )
    }

    /// Normalizes team names to handle abbreviation differences
    /// (e.g., "LA Clippers" → "los angeles clippers", "NY Knicks" → "new york knicks")
    func normalizeTeamName(_ name: String) -> String {
        var result = name.lowercased()
        // Common city abbreviations — order matters (longer matches first)
        let abbreviations: [(abbreviation: String, full: String)] = [
            ("la ", "los angeles "),
            ("ny ", "new york "),
            ("nyc ", "new york city "),
            ("nyrb", "new york red bulls"),
            ("okc ", "oklahoma city "),
            ("phx ", "phoenix "),
            ("gs ", "golden state "),
            ("no ", "new orleans "),
            ("sa ", "san antonio "),
            ("sl ", "salt lake "),
            ("stl ", "st. louis "),
            ("kc ", "kansas city "),
            ("tb ", "tampa bay "),
            ("ne ", "new england "),
            ("mn ", "minnesota "),
            ("ind ", "indiana "),
        ]
        for (abbr, full) in abbreviations {
            if result.hasPrefix(abbr) {
                result = full + result.dropFirst(abbr.count)
                break
            }
        }
        // Also normalize FC/SC positioning for soccer (e.g., "FC Barcelona" vs "Barcelona FC")
        result = result.replacingOccurrences(of: " fc", with: "")
        result = result.replacingOccurrences(of: "fc ", with: "")
        result = result.replacingOccurrences(of: " sc", with: "")
        result = result.replacingOccurrences(of: "sc ", with: "")
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Club words that one source prints and the other doesn't: "NK Celje" ≡ "Celje",
    /// "Athletic Club" ≡ "Athletic Bilbao", "Racing de Santander" ≡ "Racing Santander".
    private static let clubWords: Set<String> = [
        "fc", "cf", "sc", "ac", "afc", "nk", "sk", "fk", "bk", "if", "sv", "tsv", "vfl", "vfb",
        "cd", "ud", "rc", "ss", "as", "us", "club", "de", "do", "da", "of", "the",
    ]

    /// A deliberately lossy key for matching the same fixture across two sources: accents
    /// folded ("Białystok" ≡ "Bialystok"), punctuation dropped ("Hapoel Be'er" ≡ "hapoelbeer")
    /// and club words removed. Used only after the exact and alias keys miss.
    /// Letters Unicode folding leaves alone because they are their own letter, not an
    /// accented one — "Białystok" folds to "białystok", never "bialystok".
    private static let letterSubstitutions: [Character: String] = [
        "ł": "l", "ø": "o", "đ": "d", "ð": "d", "ß": "ss", "æ": "ae", "œ": "oe",
        "þ": "th", "ħ": "h", "ı": "i", "ŋ": "n",
    ]

    func looseTeamKey(_ name: String) -> String {
        let lowered = name.lowercased()
        let substituted = String(lowered.flatMap { Self.letterSubstitutions[$0] ?? String($0) })
        let folded = substituted.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !Self.clubWords.contains($0) }
        return words.joined()
    }

    /// Whether two loose keys name the same club. One being a prefix of the other covers a
    /// source truncating the name ("Deportivo" for "Deportivo de A Coruña", "Hapoel Be'er"
    /// for "Hapoel Be'er Sheva"). The length floor keeps "Real" from swallowing every
    /// "Real …", and the caller additionally requires the same league, day, kickoff and a
    /// match on the opposing side.
    func looselySameTeam(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        let (shorter, longer) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        guard shorter.count >= 5 else { return false }
        return longer.hasPrefix(shorter)
    }

    /// Merges ESPN events into a single sport's schedule events.
    /// Matches by team IDs + day, falls back to team names + day, normalized names + day,
    /// alias-aware canonical key + day, or event name for individual sports.
    func mergeSportEvents(schedule: LiveEvent?, espn: LiveEvent?, resolver: TeamAliasResolver) -> LiveEvent? {
        guard let schedule else { return espn }
        guard let espn, !espn.events.isEmpty else { return schedule }

        let index = FixtureIndex(espn: espn.events, resolver: resolver, job: self)

        var matchedESPNIDs = Set<String>()

        // Days ESPN actively returned games for in this fetch. A cached entry
        // with an ESPN-style id (`401…`) on one of these days that ESPN no
        // longer reports is stale (rescheduled/removed upstream) and gets
        // pruned — otherwise these stick in the cache indefinitely.
        //
        // College football shares the football bucket with the NFL, so a day counts as
        // "reported" only by a board of the same kind: the NFL's Thursday board says
        // nothing about Thursday's college games, and would otherwise prune every one.
        let espnReportedDays: Set<String> = Set(espn.events.map { "\($0.isCollegeFootball)|\(dayString(from: $0))" })

        let merged: [Game] = schedule.events.compactMap { scheduleGame -> Game? in
            let day = dayString(from: scheduleGame)
            let espnMatch = index.match(scheduleGame, logsFallbacks: true)

            if let match = espnMatch {
                matchedESPNIDs.insert(match.id)
            }

            guard let espnGame = espnMatch else {
                if let id = scheduleGame.idEvent, id.hasPrefix("401"),
                   espnReportedDays.contains("\(scheduleGame.isCollegeFootball)|\(day)") {
                    return nil
                }
                return scheduleGame
            }

            // Merge: ESPN dynamic fields onto schedule identity fields
            // Don't take ESPN scores for pre-game events (ESPN returns "0" which
            // causes the client to show a score view instead of the game time)
            let isPreGame = espnGame.strStatus == "pre"
            return Game(
                idLiveScore: scheduleGame.idLiveScore,
                idEvent: scheduleGame.idEvent,
                strSport: nil,
                idLeague: scheduleGame.idLeague,
                strLeague: nil,
                idHomeTeam: scheduleGame.idHomeTeam,
                idAwayTeam: scheduleGame.idAwayTeam,
                strHomeTeam: espnGame.strHomeTeam,
                strAwayTeam: espnGame.strAwayTeam,
                strHomeTeamBadge: scheduleGame.strHomeTeamBadge ?? espnGame.strHomeTeamBadge,
                strAwayTeamBadge: scheduleGame.strAwayTeamBadge ?? espnGame.strAwayTeamBadge,
                intHomeScore: isPreGame ? scheduleGame.intHomeScore : (espnGame.intHomeScore ?? scheduleGame.intHomeScore),
                intAwayScore: isPreGame ? scheduleGame.intAwayScore : (espnGame.intAwayScore ?? scheduleGame.intAwayScore),
                strStatus: espnGame.strStatus ?? scheduleGame.strStatus,
                strProgress: espnGame.strProgress ?? scheduleGame.strProgress,
                strTimestamp: scheduleGame.strTimestamp,
                lastPlay: espnGame.lastPlay ?? scheduleGame.lastPlay,
                homeLinescores: espnGame.homeLinescores ?? scheduleGame.homeLinescores,
                awayLinescores: espnGame.awayLinescores ?? scheduleGame.awayLinescores,
                homeLeaders: espnGame.homeLeaders ?? scheduleGame.homeLeaders,
                awayLeaders: espnGame.awayLeaders ?? scheduleGame.awayLeaders,
                isCompleted: espnGame.isCompleted ?? scheduleGame.isCompleted,
                isoDate: scheduleGame.isoDate,
                leaderboardEntries: espnGame.leaderboardEntries ?? scheduleGame.leaderboardEntries,
                // Live ticks rebuild sessions from ESPN alone: keep the teams, gaps,
                // qualifying times and race distance the schedule build added.
                sessions: espnGame.sessions?.carryingEnrichment(from: scheduleGame.sessions) ?? scheduleGame.sessions,
                venueName: scheduleGame.venueName ?? espnGame.venueName,
                homeTeamColor: espnGame.homeTeamColor ?? scheduleGame.homeTeamColor,
                awayTeamColor: espnGame.awayTeamColor ?? scheduleGame.awayTeamColor,
                homeRecord: espnGame.homeRecord ?? scheduleGame.homeRecord,
                awayRecord: espnGame.awayRecord ?? scheduleGame.awayRecord,
                circuitInfo: scheduleGame.circuitInfo ?? espnGame.circuitInfo,
                // Golf course + pars come only from ESPN; without this the merge stripped
                // the scorecard off every matched tournament.
                // ESPN's scoreboard has no purse/cut/defending champion: keep the
                // enrichment job's context on top of each fresh copy.
                golfCourseInfo: espnGame.golfCourseInfo?.withContext(from: scheduleGame.golfCourseInfo) ?? scheduleGame.golfCourseInfo,
                legDisplay: espnGame.legDisplay ?? scheduleGame.legDisplay,
                aggregateScore: espnGame.aggregateScore ?? scheduleGame.aggregateScore,
                // College ranks come only from ESPN, so its nil is final: a team that
                // drops out of the Top 25 must not keep the schedule's old number.
                homeSeed: Game.mergedSeed(fresh: espnGame.homeSeed, stale: scheduleGame.homeSeed, idLeague: scheduleGame.idLeague),
                awaySeed: Game.mergedSeed(fresh: espnGame.awaySeed, stale: scheduleGame.awaySeed, idLeague: scheduleGame.idLeague),
                homeConference: espnGame.homeConference ?? scheduleGame.homeConference,
                awayConference: espnGame.awayConference ?? scheduleGame.awayConference,
                // Preserve tournament identity from the structured schedule — without this the
                // merge strips tournamentName/round off every matched tennis game, collapsing
                // browse back into the two flat "ATP Tour"/"WTA Tour" buckets.
                tournamentName: scheduleGame.tournamentName ?? espnGame.tournamentName,
                round: scheduleGame.round ?? espnGame.round,
                // Same reason: `drawSlug` is what decides a tennis match's tour, so losing
                // it here would put every merged match back under whichever league the
                // board happened to carry.
                drawSlug: scheduleGame.drawSlug ?? espnGame.drawSlug,
                homeInjuries: scheduleGame.homeInjuries ?? espnGame.homeInjuries,
                awayInjuries: scheduleGame.awayInjuries ?? espnGame.awayInjuries,
                raceTiming: scheduleGame.raceTiming ?? espnGame.raceTiming,
                playoff: espnGame.playoff ?? scheduleGame.playoff,
                lastPlayScoreboardID: espnGame.lastPlayScoreboardID ?? scheduleGame.lastPlayScoreboardID,
                // Golf: only ESPN knows the Thursday-Sunday span, so dropping it here put a
                // merged tournament back on a single day.
                endDate: espnGame.endDate ?? scheduleGame.endDate,
                season: scheduleGame.season ?? espnGame.season,
                // ESPN's season.type is authoritative; TheSportsDB's round codes are the fallback.
                seasonPhase: espnGame.seasonPhase ?? scheduleGame.seasonPhase,
                sportsDBRound: scheduleGame.sportsDBRound ?? espnGame.sportsDBRound,
                // Live-only, so ESPN's or nothing: a schedule copy is a stale snapshot.
                situation: espnGame.situation,
                // Sticky: ESPN drops a game off its board a day after it ends, and the
                // schedule copy is then the only place the score lives.
                excitement: espnGame.excitement ?? scheduleGame.excitement,
                // ESPN's copy whole (a fresh nil winner beats a stale one); the schedule's
                // only once ESPN has dropped the game off its board.
                scoreboardExtras: espnGame.scoreboardExtras ?? scheduleGame.scoreboardExtras,
                homeAbbreviation: espnGame.homeAbbreviation ?? scheduleGame.homeAbbreviation,
                awayAbbreviation: espnGame.awayAbbreviation ?? scheduleGame.awayAbbreviation,
                // ESPN's TBD flag describes ESPN's time; it only applies while the kept
                // timestamp is that same time.
                timeTBD: scheduleGame.strTimestamp == espnGame.strTimestamp ? espnGame.timeTBD : scheduleGame.timeTBD
            )
        }

        // Append ESPN-only games (no TheSportsDB match),
        // but skip games that already exist in the schedule by normalized team+day
        // or by alias-resolved canonical key (catches "LA Clippers" vs "Los Angeles
        // Clippers", "PSG" vs "Paris Saint-Germain", etc.). Day keys hold kickoff
        // times so a second same-teams game on one UTC day isn't wrongly dropped.
        var scheduleByDay: [String: [Date?]] = [:]
        var scheduleCanonicalKeys: [String: [Date?]] = [:]
        for game in schedule.events {
            let day = dayString(from: game)
            let home = normalizeTeamName(game.strHomeTeam)
            let away = normalizeTeamName(game.strAwayTeam)
            let date = game.isoDate ?? game.getDate()
            scheduleByDay["\(home)|\(away)|\(day)", default: []].append(date)
            scheduleByDay["\(away)|\(home)|\(day)", default: []].append(date)
            scheduleCanonicalKeys[resolver.dedupKey(home: game.strHomeTeam, away: game.strAwayTeam, leagueID: game.idLeague, day: day), default: []].append(date)
        }

        // Same-fixture test against the schedule rows behind a key: within the
        // kickoff window (or either side undated — the conservative legacy skip).
        func alreadyScheduled(_ dates: [Date?]?, _ game: Game) -> Bool {
            guard let dates, !dates.isEmpty else { return false }
            guard let gameDate = game.isoDate ?? game.getDate() else { return true }
            return dates.contains { scheduled in
                guard let scheduled else { return true }
                return abs(scheduled.timeIntervalSince(gameDate)) <= Self.sameFixtureWindow
            }
        }

        let unmatchedESPN = espn.events.filter { game in
            guard !matchedESPNIDs.contains(game.id) else { return false }
            let day = dayString(from: game)
            let home = normalizeTeamName(game.strHomeTeam)
            let away = normalizeTeamName(game.strAwayTeam)
            let key = "\(home)|\(away)|\(day)"
            if alreadyScheduled(scheduleByDay[key], game) { return false }
            let canonicalKey = resolver.dedupKey(home: game.strHomeTeam, away: game.strAwayTeam, leagueID: game.idLeague, day: day)
            if alreadyScheduled(scheduleCanonicalKeys[canonicalKey], game) {
                Self.logger.warning("alias dedup: dropped unmatched ESPN game", metadata: [
                    "espnHome": "\(game.strHomeTeam)",
                    "espnAway": "\(game.strAwayTeam)",
                    "league": "\(game.idLeague ?? "-")",
                    "day": "\(day)"
                ])
                return false
            }
            return true
        }

        return LiveEvent(events: merged + unmatchedESPN)
    }

    /// Two records within this window count as the same fixture; farther apart they
    /// are different games (last night's post-UTC-midnight game vs. today's, or the
    /// two halves of a doubleheader — real games are never twice within 3h).
    static let sameFixtureWindow: TimeInterval = 3 * 3600

    /// Resolves a day-keyed lookup that may hold several same-teams games: picks the
    /// candidate closest to the schedule game's kickoff, refusing anything beyond
    /// `sameFixtureWindow`. Without this, a finished game's ESPN result gets overlaid
    /// onto the same matchup's later game on the same UTC day — users see "already
    /// finished" games that haven't started. Undated candidates keep legacy behavior.
    /// (Static: also used by ScheduleUpdateJob.mergeEnrichment, which had the same bug.)
    static func closestByKickoff(_ candidates: [Game]?, to scheduleGame: Game) -> Game? {
        guard let candidates, !candidates.isEmpty else { return nil }
        guard let target = scheduleGame.isoDate ?? scheduleGame.getDate() else { return candidates.first }
        var best: (game: Game, distance: TimeInterval)?
        for candidate in candidates {
            // Undated candidate: can't disambiguate — accept it (pre-fix behavior).
            guard let date = candidate.isoDate ?? candidate.getDate() else { return candidate }
            let distance = abs(date.timeIntervalSince(target))
            if best == nil || distance < best!.distance { best = (candidate, distance) }
        }
        guard let best, best.distance <= Self.sameFixtureWindow else { return nil }
        return best.game
    }

    /// Extracts a "YYYY-MM-DD" day string from a Game for same-day matching.
    func dayString(from game: Game) -> String {
        if let date = game.isoDate {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            df.timeZone = TimeZone(secondsFromGMT: 0)
            return df.string(from: date)
        }
        // Fallback: extract from strTimestamp prefix
        if let ts = game.strTimestamp, ts.count >= 10 {
            return String(ts.prefix(10))
        }
        return ""
    }

    func returnUpdatedEvents(events: [Game], espnEvents: [Game]) -> LiveEvent {
        let newEvents: [Game] = espnEvents.compactMap { event in
            if let foundEvent = events.first(where: {$0.strHomeTeam == event.strHomeTeam && $0.strAwayTeam == event.strAwayTeam}) {
                // Only include essential fields - strSport/strLeague are computed from idLeague
                // Deprecated fields removed: strPlayer, idPlayer, intEventScore, intEventScoreTotal, strEventTime, dateEvent, updated
                let sameTime: Bool = foundEvent.strTimestamp == event.strTimestamp
                let timeTBD: Bool? = sameTime ? event.timeTBD : foundEvent.timeTBD
                let homeAbbreviation: String? = event.homeAbbreviation ?? foundEvent.homeAbbreviation
                let awayAbbreviation: String? = event.awayAbbreviation ?? foundEvent.awayAbbreviation
                return Game(idLiveScore: foundEvent.idLiveScore, idEvent: foundEvent.idEvent, strSport: nil, idLeague: foundEvent.idLeague, strLeague: nil, idHomeTeam: foundEvent.idHomeTeam, idAwayTeam: foundEvent.idAwayTeam, strHomeTeam: foundEvent.strHomeTeam, strAwayTeam: foundEvent.strAwayTeam, strHomeTeamBadge: foundEvent.strHomeTeamBadge, strAwayTeamBadge: foundEvent.strAwayTeamBadge, intHomeScore: event.intHomeScore, intAwayScore: event.intAwayScore, strStatus: event.strStatus, strProgress: event.strProgress, strTimestamp: foundEvent.strTimestamp, lastPlay: event.lastPlay, homeLinescores: event.homeLinescores, awayLinescores: event.awayLinescores, homeLeaders: event.homeLeaders, awayLeaders: event.awayLeaders, isCompleted: event.isCompleted, isoDate: Game.getDate(timestamp: foundEvent.strTimestamp), leaderboardEntries: event.leaderboardEntries, sessions: event.sessions, venueName: event.venueName, homeTeamColor: event.homeTeamColor ?? foundEvent.homeTeamColor, awayTeamColor: event.awayTeamColor ?? foundEvent.awayTeamColor, homeRecord: event.homeRecord ?? foundEvent.homeRecord, awayRecord: event.awayRecord ?? foundEvent.awayRecord, legDisplay: event.legDisplay, aggregateScore: event.aggregateScore, homeSeed: event.homeSeed, awaySeed: event.awaySeed, homeConference: event.homeConference ?? foundEvent.homeConference, awayConference: event.awayConference ?? foundEvent.awayConference, tournamentName: foundEvent.tournamentName ?? event.tournamentName, round: foundEvent.round ?? event.round, drawSlug: foundEvent.drawSlug ?? event.drawSlug, playoff: event.playoff, season: foundEvent.season ?? event.season, seasonPhase: event.seasonPhase ?? foundEvent.seasonPhase, sportsDBRound: foundEvent.sportsDBRound ?? event.sportsDBRound, situation: event.situation, excitement: event.excitement ?? foundEvent.excitement, scoreboardExtras: event.scoreboardExtras ?? foundEvent.scoreboardExtras, homeAbbreviation: homeAbbreviation, awayAbbreviation: awayAbbreviation, timeTBD: timeTBD)
            } else {
                return event
            }
        }
        if newEvents.isEmpty {
            return LiveEvent(events: espnEvents)
        }

        return LiveEvent(events: newEvents)
    }
}
extension Game {
    func getDate() -> Date? {
        DateFormatters.backupISOFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        DateFormatters.backupISOFormatter.timeZone = .init(secondsFromGMT: 0)
        guard let timestamp = strTimestamp else { return nil }
        if let date = DateFormatters.isoFormatter.date(from: timestamp) {
            return date
        }
        if let date = DateFormatters.backupISOFormatter.date(from: timestamp) {
            return date
        }
        DateFormatters.backupISOFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let date = DateFormatters.backupISOFormatter.date(from: timestamp) {
            return date
        }
        return nil
    }
    static func getDate(timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        DateFormatters.backupISOFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        DateFormatters.backupISOFormatter.timeZone = .init(secondsFromGMT: 0)
        if let date = DateFormatters.isoFormatter.date(from: timestamp) {
            return date
        }
        if let date = DateFormatters.backupISOFormatter.date(from: timestamp) {
            return date
        }
        DateFormatters.backupISOFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let date = DateFormatters.backupISOFormatter.date(from: timestamp) {
            return date
        }
        return nil
    }
}

private extension Optional where Wrapped == String {
    /// The game's own team code ("COLO"), for teams the `/teams` directory lacks
    /// (college, cricket). Without it the widget derives one from the name, and
    /// "Colorado Buffaloes" became "CBU".
    var nilIfBlankCode: String? {
        guard let code = self?.trimmingCharacters(in: .whitespaces), !code.isEmpty else { return nil }
        return code
    }
}

// MARK: - Fixture matching

extension ESPNFetchJob {
    /// ESPN games indexed every way the schedule merge pairs a schedule row with one:
    /// same event id, team ids, names, normalized names, alias-canonical key, loose names,
    /// one club's id, and event name for golf/F1 — each within the kickoff window.
    ///
    /// Built once per sport bucket. `mergeSportEvents` uses it to overlay ESPN onto the
    /// schedule; `eventAliases` uses the very same pairing to learn which schedule
    /// (TheSportsDB) id a live ESPN game goes by, so the two can never disagree.
    struct FixtureIndex {
        let job: ESPNFetchJob
        let resolver: TeamAliasResolver
        let espnByTeamIDs: [String: [Game]]
        let espnByTeamNames: [String: [Game]]
        let espnByNormalizedNames: [String: [Game]]
        let espnByCanonicalKey: [String: [Game]]
        let espnByEventName: [String: Game]
        let espnByEventID: [String: Game]
        let espnByLeagueDay: [String: [Game]]

        init(espn events: [Game], resolver: TeamAliasResolver, job: ESPNFetchJob) {
            self.job = job
            self.resolver = resolver
            // Build ESPN lookup dictionaries. Values are ARRAYS: the same two teams can
            // meet twice on one UTC day (an MLB evening game lands after UTC midnight on
            // the same UTC date as the next afternoon's game, plus true doubleheaders),
            // so a day key alone is ambiguous — the caller disambiguates by kickoff time.
            // Key: (lowercased homeTeamID, lowercased awayTeamID, dayString)
            var espnByTeamIDs: [String: [Game]] = [:]
            // Key: (lowercased homeTeamName, lowercased awayTeamName, dayString)
            var espnByTeamNames: [String: [Game]] = [:]
            // Key: (normalized homeTeamName, normalized awayTeamName, dayString)
            var espnByNormalizedNames: [String: [Game]] = [:]
            // Key: alias-resolved canonical key (catches "PSG" ≡ "Paris Saint-Germain" etc.)
            var espnByCanonicalKey: [String: [Game]] = [:]
            // Key: league|lowercased event/tournament name (for individual sports). The league
            // is part of the key so two series running a same-named event can't cross-match.
            var espnByEventName: [String: Game] = [:]
            // Key: idEvent. Only ever equal when both copies came from the same upstream
            // (NASCAR games are built from NASCAR's feed on both sides), so it is exact.
            var espnByEventID: [String: Game] = [:]
            // Key: league|day — the pool the loose name fallback scans.
            var espnByLeagueDay: [String: [Game]] = [:]

            for game in events {
                let day = job.dayString(from: game)

                if let homeID = game.idHomeTeam, let awayID = game.idAwayTeam,
                   !homeID.isEmpty, !awayID.isEmpty {
                    let key = "\(homeID.lowercased())|\(awayID.lowercased())|\(day)"
                    espnByTeamIDs[key, default: []].append(game)
                }

                let nameKey = "\(game.strHomeTeam.lowercased())|\(game.strAwayTeam.lowercased())|\(day)"
                espnByTeamNames[nameKey, default: []].append(game)

                espnByLeagueDay["\(game.idLeague ?? "-")|\(day)", default: []].append(game)

                let normalizedKey = "\(job.normalizeTeamName(game.strHomeTeam))|\(job.normalizeTeamName(game.strAwayTeam))|\(day)"
                espnByNormalizedNames[normalizedKey, default: []].append(game)

                let canonicalKey = resolver.dedupKey(home: game.strHomeTeam, away: game.strAwayTeam, leagueID: game.idLeague, day: day)
                espnByCanonicalKey[canonicalKey, default: []].append(game)

                // Golf/F1 carry the event name in strHomeTeam (strAwayTeam is "TBD"/leader), so a
                // name-only match is correct. Tennis matches are real head-to-heads — keying by home
                // player alone (no day) makes one live match match ALL of that player's season games,
                // bleeding today's score/status across every tournament. Exclude them; tennis still
                // matches legitimately via the team-name+day path above.
                if game.isIndividualSport && !game.isTennisMatch {
                    espnByEventName["\(game.idLeague ?? "-")|\(game.strHomeTeam.lowercased())"] = game
                }
                if let id = game.idEvent, !id.isEmpty {
                    espnByEventID[id] = game
                }
            }

            self.espnByTeamIDs = espnByTeamIDs
            self.espnByTeamNames = espnByTeamNames
            self.espnByNormalizedNames = espnByNormalizedNames
            self.espnByCanonicalKey = espnByCanonicalKey
            self.espnByEventName = espnByEventName
            self.espnByEventID = espnByEventID
            self.espnByLeagueDay = espnByLeagueDay
        }

        /// The ESPN game `scheduleGame` is, or nil. `logsFallbacks` logs the looser
        /// (alias / loose-name / one-id) pairings, as the merge always has.
        func match(_ scheduleGame: Game, logsFallbacks: Bool) -> Game? {
            func log(_ message: @autoclosure () -> Logger.Message, metadata: @autoclosure () -> Logger.Metadata) {
                guard logsFallbacks else { return }
                ESPNFetchJob.logger.warning(message(), metadata: metadata())
            }
            let day = job.dayString(from: scheduleGame)
            var espnMatch: Game?
            // College and NFL rows never match each other: untranslated ESPN team IDs
            // overlap across the two (Auburn is 2, the Bills are 2).
            func closest(_ candidates: [Game]?) -> Game? {
                ESPNFetchJob.closestByKickoff(candidates?.filter { $0.isCollegeFootball == scheduleGame.isCollegeFootball }, to: scheduleGame)
            }

            // Same upstream, same event.
            if let id = scheduleGame.idEvent, !id.isEmpty {
                espnMatch = espnByEventID[id]
            }

            // Primary: match by team IDs + day
            if espnMatch == nil, let homeID = scheduleGame.idHomeTeam, let awayID = scheduleGame.idAwayTeam,
               !homeID.isEmpty, !awayID.isEmpty {
                let key = "\(homeID.lowercased())|\(awayID.lowercased())|\(day)"
                espnMatch = closest(espnByTeamIDs[key])
            }

            // Fallback: match by team names + day
            if espnMatch == nil {
                let nameKey = "\(scheduleGame.strHomeTeam.lowercased())|\(scheduleGame.strAwayTeam.lowercased())|\(day)"
                espnMatch = closest(espnByTeamNames[nameKey])
            }

            // Fallback: match by normalized team names + day (handles "LA" vs "Los Angeles" etc.)
            if espnMatch == nil {
                let normalizedKey = "\(job.normalizeTeamName(scheduleGame.strHomeTeam))|\(job.normalizeTeamName(scheduleGame.strAwayTeam))|\(day)"
                espnMatch = closest(espnByNormalizedNames[normalizedKey])
            }

            // Fallback: alias-aware canonical key (handles "PSG" ≡ "Paris Saint-Germain" etc.).
            // When this is the path that finds the match, log it so we can see which alias
            // pairings are landing in production and grow the curated seed accordingly.
            if espnMatch == nil {
                let canonicalKey = resolver.dedupKey(home: scheduleGame.strHomeTeam, away: scheduleGame.strAwayTeam, leagueID: scheduleGame.idLeague, day: day)
                if let aliasMatch = closest(espnByCanonicalKey[canonicalKey]) {
                    log("alias dedup: collapsed ESPN game", metadata: [
                        "espnHome": "\(aliasMatch.strHomeTeam)",
                        "espnAway": "\(aliasMatch.strAwayTeam)",
                        "scheduleHome": "\(scheduleGame.strHomeTeam)",
                        "scheduleAway": "\(scheduleGame.strAwayTeam)",
                        "league": "\(scheduleGame.idLeague ?? "-")",
                        "day": "\(day)"
                    ])
                    espnMatch = aliasMatch
                }
            }

            // Fallback: loose names within the same league and day. This is what catches the
            // spelling drift the keys above can't ("NK Celje" ≡ "Celje", "Jagiellonia
            // Białystok" ≡ "Jagiellonia Bialystok", "Deportivo" ≡ "Deportivo de A Coruña") —
            // without it the unmatched ESPN row is appended and the fixture shows twice.
            // Both sides must match and the kickoffs must agree, so two different fixtures
            // between similarly named clubs can't collapse into one.
            if espnMatch == nil, !scheduleGame.isIndividualSport {
                let homeKey = job.looseTeamKey(scheduleGame.strHomeTeam)
                let awayKey = job.looseTeamKey(scheduleGame.strAwayTeam)
                let candidates = (espnByLeagueDay["\(scheduleGame.idLeague ?? "-")|\(day)"] ?? []).filter {
                    job.looselySameTeam(homeKey, job.looseTeamKey($0.strHomeTeam))
                        && job.looselySameTeam(awayKey, job.looseTeamKey($0.strAwayTeam))
                }
                if let looseMatch = ESPNFetchJob.closestByKickoff(candidates, to: scheduleGame) {
                    log("loose dedup: collapsed ESPN game", metadata: [
                        "espnHome": "\(looseMatch.strHomeTeam)",
                        "espnAway": "\(looseMatch.strAwayTeam)",
                        "scheduleHome": "\(scheduleGame.strHomeTeam)",
                        "scheduleAway": "\(scheduleGame.strAwayTeam)",
                        "league": "\(scheduleGame.idLeague ?? "-")",
                        "day": "\(day)"
                    ])
                    espnMatch = looseMatch
                }
            }

            // Fallback: one club's id on the same side. ESPN can name the *other* club
            // differently enough to defeat every name key above ("FC Cologne" ≡ "Köln",
            // "Czechia" ≡ "Czech Republic"), and when that club's ESPN id was never mapped
            // to TheSportsDB's the full id key misses too — the fixture was then appended
            // and listed twice. A club can't play two games in one league inside the
            // kickoff window, so one matching id plus league, day and kickoff is enough.
            // Dated candidates only: `closestByKickoff` accepts an undated one blind.
            if espnMatch == nil, !scheduleGame.isIndividualSport {
                func sameID(_ a: String?, _ b: String?) -> Bool {
                    guard let a, let b, !a.isEmpty else { return false }
                    return a.lowercased() == b.lowercased()
                }
                let candidates = (espnByLeagueDay["\(scheduleGame.idLeague ?? "-")|\(day)"] ?? []).filter {
                    ($0.isoDate ?? $0.getDate()) != nil
                        && (sameID(scheduleGame.idHomeTeam, $0.idHomeTeam) || sameID(scheduleGame.idAwayTeam, $0.idAwayTeam))
                }
                if let idMatch = closest(candidates) {
                    log("one-id dedup: collapsed ESPN game", metadata: [
                        "espnHome": "\(idMatch.strHomeTeam)",
                        "espnAway": "\(idMatch.strAwayTeam)",
                        "scheduleHome": "\(scheduleGame.strHomeTeam)",
                        "scheduleAway": "\(scheduleGame.strAwayTeam)",
                        "league": "\(scheduleGame.idLeague ?? "-")",
                        "day": "\(day)"
                    ])
                    espnMatch = idMatch
                }
            }

            // Individual sports: match by event/tournament name (golf/F1 only — see build above).
            if espnMatch == nil && scheduleGame.isIndividualSport && !scheduleGame.isTennisMatch {
                espnMatch = espnByEventName["\(scheduleGame.idLeague ?? "-")|\(scheduleGame.strHomeTeam.lowercased())"]
            }

            return espnMatch
        }
    }
}

// MARK: - Event aliases

extension ESPNFetchJob {
    /// How far back and ahead of now a schedule row's kickoff may be to pair with a live
    /// game. Golf's start date is Thursday while it's live on Sunday; a team game kicked
    /// off within hours. Bounds the scan and keeps last season's same-named event out.
    static let aliasLookback: TimeInterval = 4 * 24 * 60 * 60
    static let aliasLookahead: TimeInterval = 24 * 60 * 60

    /// The games aliases are kept for: in progress, in a bucket push-to-start covers.
    static func inProgressGames(_ live: LiveScore) -> [Game] {
        collectAllGamesFromLiveScore(live).filter { game in
            game.idEvent != nil && game.strStatus == "in" && !game.hasDoneStatus
        }
    }

    /// The schedule ID(s) each wanted live game goes by, when it isn't its own ESPN ID.
    /// Pairs by `FixtureIndex`, bucket by bucket, exactly as the schedule merge does, so
    /// the ID found is the one the merged schedule — and so the app — carries. Pure.
    func eventAliases(
        wanted: Set<String>,
        live: LiveScore,
        schedule: LiveScore,
        resolver: TeamAliasResolver,
        now: Date
    ) -> [String: Set<String>] {
        guard !wanted.isEmpty else { return [:] }
        let buckets: [(schedule: LiveEvent?, live: LiveEvent?)] = [
            (schedule.nba, live.nba), (schedule.mlb, live.mlb), (schedule.soccer, live.soccer),
            (schedule.nfl, live.nfl), (schedule.nhl, live.nhl), (schedule.golf, live.golf),
            (schedule.tennis, live.tennis), (schedule.racing, live.racing),
        ]
        let earliest = now.addingTimeInterval(-Self.aliasLookback)
        let latest = now.addingTimeInterval(Self.aliasLookahead)
        var aliases: [String: Set<String>] = [:]
        for bucket in buckets {
            var liveGames: [Game] = []
            for game in bucket.live?.events ?? [] {
                if let id = game.idEvent, wanted.contains(id) { liveGames.append(game) }
            }
            guard !liveGames.isEmpty, let scheduleGames = bucket.schedule?.events else { continue }
            let index = FixtureIndex(espn: liveGames, resolver: resolver, job: self)
            for scheduleGame in scheduleGames {
                guard let scheduleID = scheduleGame.idEvent, !scheduleID.isEmpty,
                      let kickoff = scheduleGame.isoDate ?? scheduleGame.getDate(),
                      kickoff >= earliest, kickoff <= latest else { continue }
                guard let espnID = index.match(scheduleGame, logsFallbacks: false)?.idEvent,
                      espnID != scheduleID else { continue }
                aliases[espnID, default: []].insert(scheduleID)
            }
        }
        return aliases
    }

    /// Every in-progress game's aliases: the recorded ones (one MGET), plus the schedule
    /// pairing for games seen for the first time, which are then recorded (misses too,
    /// briefly) for the readers outside this job. Uses the schedule already decoded this
    /// tick, so it doesn't depend on when `ESPN-Event-Map` is written.
    func resolveEventAliases(
        live: LiveScore,
        schedule: LiveScore?,
        resolver: TeamAliasResolver,
        kv: KeyValueStore,
        isDebug: Bool,
        now: Date
    ) async -> [String: Set<String>] {
        let ids = Self.inProgressGames(live).compactMap(\.idEvent)
        guard !ids.isEmpty else { return [:] }
        var aliases = await EventAliasStore.load(ids, kv: kv, isDebug: isDebug)
        let missing = Set(ids).subtracting(aliases.keys)
        // No schedule this tick: try again next tick rather than record misses.
        guard !missing.isEmpty, let schedule else { return aliases }
        let found = eventAliases(wanted: missing, live: live, schedule: schedule, resolver: resolver, now: now)
        var fresh: [String: Set<String>] = [:]
        for id in missing {
            fresh[id] = found[id] ?? []
        }
        await EventAliasStore.record(fresh, kv: kv, isDebug: isDebug)
        for (id, others) in fresh {
            aliases[id] = others
        }
        let resolved = fresh.values.filter { !$0.isEmpty }.count
        if resolved > 0 {
            Self.logger.info("Resolved schedule IDs for \(resolved) of \(fresh.count) newly live game(s)")
        }
        return aliases
    }
}
