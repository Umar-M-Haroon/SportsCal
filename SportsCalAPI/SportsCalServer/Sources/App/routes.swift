import Vapor
import SportsCalModel
import VaporAPNS
import APNSCore
import RediStack

/// In-process last-known-good cache for near-static payloads served straight
/// from Redis. A transient Redis failure (timeout, pool exhaustion, dropped
/// connection) on the `/teams` read was rethrowing as HTTP 500 — Sentry
/// `SPORTS-CAL-38` logged 356 of these across 7 users, and the app reads an
/// empty/failed teams fetch as "no games / unknown team" (see the ★1 review).
/// Teams data changes rarely, so serving the last good payload turns those
/// blips into a slightly-stale success instead of a hard failure.
actor LastKnownGoodCache {
    static let shared = LastKnownGoodCache()

    /// The in-process schedule plus its content version (`PayloadVersion`), the key of
    /// every slice derived from it, and its per-sport calendar versions, the base of the
    /// `/schedules` ETags (see `ScheduleCalendarVersion`).
    struct ScheduleSnapshot: Sendable {
        let value: String
        let version: String
        let calendar: [String: String]?
        let age: TimeInterval
    }

    private var teams: String?
    private var schedules: String?
    private var schedulesVersion: String?
    private var schedulesCalendar: [String: String]?
    private var schedulesStoredAt: Date?
    func storeTeams(_ value: String) { teams = value }
    var teamsValue: String? { teams }

    /// Stores a schedule read from Redis and returns its content version. The version
    /// is computed once per *new* schedule: re-storing identical bytes (the common case,
    /// since the blob changes at most minutely) costs one `memcmp` and keeps the version.
    @discardableResult
    func storeSchedules(_ value: String, calendar: [String: String]? = nil) -> String {
        schedulesStoredAt = Date()
        schedulesCalendar = calendar
        if let schedules, let schedulesVersion, PayloadVersion.bytesEqual(schedules, value) {
            return schedulesVersion
        }
        let version = PayloadVersion.of(value)
        schedules = value
        schedulesVersion = version
        return version
    }

    /// Snapshot plus its age, so callers can distinguish "fresh enough to serve
    /// without touching Redis" from "stale but better than a 500".
    var schedulesSnapshot: ScheduleSnapshot? {
        guard let schedules, let schedulesVersion, let schedulesStoredAt else { return nil }
        return ScheduleSnapshot(value: schedules, version: schedulesVersion, calendar: schedulesCalendar,
                                age: Date().timeIntervalSince(schedulesStoredAt))
    }

    /// Test hook: forget everything (the cache is process-global).
    func reset() {
        teams = nil
        schedules = nil
        schedulesVersion = nil
        schedulesCalendar = nil
        schedulesStoredAt = nil
    }
}

/// Memo for endpoints that must *transform* a cached Redis blob rather than serve it
/// verbatim — a per-sport slice of the schedule, a pruned live snapshot.
///
/// `/schedules` and `/teams` avoid the problem entirely by returning the cached string
/// as-is; the comment there records that decoding and re-encoding it burned ~5s of CPU
/// per call. The endpoints below can't do that because their output isn't the input,
/// but the transform is deterministic, so it only has to happen once per generation of
/// the source blob instead of once per request.
///
/// Each variant holds one entry, stamped with the content version of the source it was
/// built from (`LastKnownGoodCache` / `SourceVersionMemo` compute it once per new blob,
/// so a lookup here is a short string compare rather than hashing megabytes inside the
/// actor). A version mismatch means "regenerate"; nothing needs a TTL and the cache is
/// bounded by the number of variants.
///
/// Note that the stamp is per variant, not global. Variants are built from *different*
/// source blobs — the per-sport slices come from `latestSchedule`, the pruned live
/// snapshot from `latestLiveInfo` — so a single shared generation counter would have
/// each endpoint's miss evict the other's entry, and under traffic to both the hit rate
/// would collapse to roughly zero.
actor DerivedPayloadCache {
    static let shared = DerivedPayloadCache()

    private struct Entry {
        let sourceVersion: String
        let value: String
    }

    private var entries: [String: Entry] = [:]

    func value(variant: String, version: String, source: String, build: (String) -> String?) -> String? {
        if let hit = entries[variant], hit.sourceVersion == version { return hit.value }
        guard let built = build(source) else { return nil }
        entries[variant] = Entry(sourceVersion: version, value: built)
        return built
    }

    func reset() { entries = [:] }
}

/// The current schedule blob, its content version, and its per-sport calendar versions:
/// the in-process snapshot when it is under 30s old, otherwise a Redis read (falling
/// back to the stale snapshot when Redis fails). Shared by `/schedules` and
/// `/sport/:sport`, so neither drags the multi-MB blob through the Redis pool per request.
///
/// `version` changes with any byte (live ticks included) and keys derived slices;
/// `calendar` changes only when a cached copy would be wrong, and builds the
/// `/schedules` ETags. It is nil until the first write that records it.
func currentSchedule(_ req: Request) async throws -> (value: String, version: String, calendar: [String: String]?) {
    if let snap = await LastKnownGoodCache.shared.schedulesSnapshot, snap.age < 30 {
        return (snap.value, snap.version, snap.calendar)
    }
    let isDebug = req.application.environment == .development
    do {
        let read = try await ScheduleStore.readRaw(kv: req.kv, isDebug: isDebug)
        guard let raw = read.body, !raw.isEmpty else {
            throw NetworkError.invalidData
        }
        let version = await LastKnownGoodCache.shared.storeSchedules(raw, calendar: read.calendar)
        return (raw, version, read.calendar)
    } catch {
        // Redis blip (or missing key): a stale schedule beats a 500 — the app is
        // unusable without this endpoint.
        if let snap = await LastKnownGoodCache.shared.schedulesSnapshot {
            req.logger.warning("schedules: Redis read failed, serving last-known-good (age \(Int(snap.age))s) — \(String(reflecting: error))")
            return (snap.value, snap.version, snap.calendar)
        }
        throw error
    }
}

/// Shared snapshot of the live-info WS frame: one Redis fetch (and one hash)
/// per ~1.5s process-wide, no matter how many /ws clients are connected.
/// Callers polling within the freshness window — or while another caller's
/// refresh is in flight — get the previous frame immediately (stale-while-
/// revalidate; actor reentrancy during the awaited fetch is what lets them in).
actor LiveFrameCache {
    /// Frames without college football — every client that didn't send `cfb=1`.
    static let shared = LiveFrameCache()
    /// Frames with college football, for clients that opted in.
    static let withCollege = LiveFrameCache()

    /// How long a fetched frame is served before another fetch is attempted. Injectable
    /// so tests can drive the sequence machinery without sleeping between frames.
    private let refreshInterval: TimeInterval

    init(refreshInterval: TimeInterval = 1.5) {
        self.refreshInterval = refreshInterval
    }

    private var frame = "{}"
    private var hash = "{}".hashValue
    private var fetchedAt = Date.distantPast
    private var refreshing = false

    // MARK: Delta state (v2 clients)
    //
    // Computed once per refresh, process-wide, and shared by every v2 client. In the
    // steady state all of them sit exactly one sequence behind, so they all send the
    // same pre-encoded delta string — the whole point being that a tick which moves
    // one score costs one game on the wire rather than the entire snapshot.

    /// Monotonic frame counter. Bumped only when the payload actually changed.
    private var seq = 0
    /// Per-game signature of the current frame, keyed by event ID — the input to the
    /// next diff. Holds signatures, not `Game`s: this is retained between ticks and
    /// the games themselves are large.
    private var signatures: [String: Int] = [:]
    /// The `seq - 1` → `seq` delta, already encoded. Nil when the last refresh
    /// couldn't produce one (first frame, or a decode failure).
    private var encodedDelta: String?
    /// The current snapshot as a `full` envelope, encoded lazily on first request and
    /// reused until the next refresh — new clients and clients that fell behind by
    /// more than one sequence share it.
    private var encodedFull: String?
    /// Enrichment carried by the last frame, so a delta can omit it when it hasn't
    /// moved. `applying(delta:)` reads absent enrichment as "unchanged".
    private var lastEnrichment: (f1: F1Standings?, worldCup: WorldCupEnrichment?)
    /// How many `/ws` clients are on the delta protocol. Zero means nobody can consume
    /// a delta, so `advance()` skips the diff entirely.
    private var deltaSubscribers = 0

    func subscribeToDeltas() { deltaSubscribers += 1 }
    func unsubscribeFromDeltas() { deltaSubscribers = max(0, deltaSubscribers - 1) }

    func current(fetch: () async -> String?) async -> (frame: String, hash: Int) {
        await refreshIfStale(fetch: fetch)
        return (frame, hash)
    }

    /// The frame a v2 client should be sent given the sequence it last accepted, or
    /// nil when it is already current.
    ///
    /// A client exactly one sequence behind gets the shared delta. Anything else —
    /// a new connection, or one whose send took longer than a tick — gets a full
    /// frame, which is correct and self-correcting rather than an error path.
    func next(after clientSeq: Int?, fetch: () async -> String?) async -> (payload: String, seq: Int)? {
        await refreshIfStale(fetch: fetch)
        guard clientSeq != seq else { return nil }

        if let clientSeq, clientSeq == seq - 1, let encodedDelta {
            return (encodedDelta, seq)
        }

        if encodedFull == nil {
            // The cached `frame` string is already the `LiveScore` JSON this envelope
            // wraps, so splice it in rather than decoding a multi-MB snapshot and
            // re-encoding it byte-for-byte — the same round trip `/schedules` was
            // fixed to stop paying.
            encodedFull = #"{"seq":\#(seq),"kind":"full","live":\#(frame)}"#
        }
        guard let encodedFull else { return nil }
        return (encodedFull, seq)
    }

    private func refreshIfStale(fetch: () async -> String?) async {
        guard Date().timeIntervalSince(fetchedAt) >= refreshInterval, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if let fresh = await fetch(), fresh != frame {
            frame = fresh
            hash = fresh.hashValue
            advance()
        }
        // Stamp even on failure/no-change so a Redis blip doesn't turn every
        // client's next tick into another fetch attempt.
        fetchedAt = Date()
    }

    /// Diffs the new frame against the previous one and bumps the sequence.
    private func advance() {
        seq += 1
        encodedFull = nil

        // Nobody on the delta protocol: skip the diff entirely. It costs a full JSON
        // decode of the multi-MB snapshot, a walk over every game, and an encode — all
        // synchronously on this actor, which every v1 client's `current()` also waits
        // on. Until v2 clients ship that would be pure new work, every 1.5s, for a
        // payload no one reads. `signatures` is cleared so the first v2 client to
        // arrive is served a `full` frame and starts a fresh baseline.
        guard deltaSubscribers > 0 else {
            encodedDelta = nil
            signatures = [:]
            return
        }

        guard let live = decodeFrame() else {
            // Undecodable frame: v2 clients can still be served, but only as `full`
            // (which will fail the same decode and yield an empty snapshot) — the
            // important thing is that we don't hand out a delta built from nothing.
            encodedDelta = nil
            signatures = [:]
            return
        }

        var newSignatures: [String: Int] = [:]
        // Enrichment rides along only when it actually moved. `WorldCupEnrichment` is
        // the bracket plus scorers plus squads — stamping it into every 1.5s delta
        // would undo most of the payload reduction during exactly the tournament this
        // was built for.
        var changed = LiveScore(
            f1Standings: live.f1Standings == lastEnrichment.f1 ? nil : live.f1Standings,
            worldCup: live.worldCup == lastEnrichment.worldCup ? nil : live.worldCup
        )
        lastEnrichment = (live.f1Standings, live.worldCup)

        for (_, keyPath) in LiveScore.sportKeyPaths {
            guard let events = live[keyPath: keyPath]?.events else { continue }
            var changedGames: [Game] = []
            for game in events {
                // A game with no event ID can't be addressed by a delta, so it never
                // goes in one; it reaches clients via `full` frames only.
                guard let id = game.idEvent else { continue }
                let signature = LiveScore.liveSignature(of: game)
                newSignatures[id] = signature
                if signatures[id] != signature { changedGames.append(game) }
            }
            if !changedGames.isEmpty {
                changed[keyPath: keyPath] = LiveEvent(events: changedGames)
            }
        }

        let removed = signatures.keys.filter { newSignatures[$0] == nil }
        let previousSignatures = signatures
        signatures = newSignatures

        // No previous frame to diff against — the next client is getting a `full`
        // anyway, so there is nothing meaningful to encode.
        guard !previousSignatures.isEmpty else {
            encodedDelta = nil
            return
        }

        encodedDelta = Self.encode(
            LiveFrame(seq: seq, kind: .delta, live: changed, removed: removed.isEmpty ? nil : removed)
        )
    }

    private func decodeFrame() -> LiveScore? {
        guard let data = frame.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LiveScore.self, from: data)
    }

    private static func encode(_ frame: LiveFrame) -> String? {
        guard let data = try? JSONEncoder().encode(frame) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct WSSendTimeout: Error {}

/// Races a WebSocket send against a deadline. `ws.send` completes only when the
/// frame reaches the kernel socket buffer, so a client that stopped reading
/// suspends it forever — the caller must treat WSSendTimeout as "client is dead".
func withWSSendDeadline(seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> Void) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw WSSendTimeout()
        }
        // First finisher wins: a completed send cancels the timer; a fired timer
        // surfaces WSSendTimeout (cancelling the group doesn't unqueue the frame —
        // the caller closes the socket, which is what actually frees the buffers).
        do {
            try await group.next()
        } catch {
            group.cancelAll()
            throw error
        }
        group.cancelAll()
    }
}

/// Resolve which APNS gateway issued the device token in this request. The iOS
/// client signals it via the `X-APNS-Env: sandbox|production` header so the
/// hint stays out of URLs and access logs. Older clients that don't send the
/// header fall back to the server's own environment for back-compat — this
/// matches the prior single-environment behavior on a per-server basis.
func resolveAPNSEnvironment(from req: Request) -> APNSEnvironment {
    if let raw = req.headers.first(name: "X-APNS-Env"),
       let env = APNSEnvironment(rawValue: raw) {
        return env
    }
    return req.application.environment == .development ? .sandbox : .production
}

/// Per-install stable identifier (UUID generated by the app on first launch,
/// persisted in Keychain). All push-to-start state is keyed by this so an APNS
/// token rotation doesn't leave a duplicate registration shadowing the new one.
/// Falls back to the supplied push token (legacy clients pre-install-id header)
/// so any duplicate it causes is at worst self-inflicted from a single device.
func resolveInstallID(from req: Request, fallbackToken: String) -> String {
    if let raw = req.headers.first(name: "X-Install-ID"), !raw.isEmpty {
        return raw
    }
    return "legacy-\(fallbackToken)"
}

func routes(_ app: Application) throws {
    // Register API version middleware globally
    app.middleware.use(APIVersionMiddleware())

    // MARK: - Unauthenticated ping
    // Cheap reachability probe used by the iOS app to auto-pick between local,
    // dev (Tailscale), and prod servers. Must stay outside rate limiting and
    // API-key middleware so HEAD requests from the env picker are free.
    app.get("ping") { _ in "pong" }
    app.on(.HEAD, "ping") { _ in HTTPStatus.ok }

    // MARK: - Public health probe
    // Unauthenticated and outside rate limiting (like /ping), but answered from a 5s
    // in-process cache so it can't be used to load Redis. 200 when Redis is reachable,
    // the schedule is fresh and every background job is within its staleness budget;
    // 503 otherwise, naming the failing checks. Exposes no secrets or key names.
    try app.register(collection: HealthController())

    // MARK: - Development-only routes (log streaming)
    if app.environment == .development {
        // Log Streaming WebSocket
        app.webSocket("ws", "logs") { req, ws async in
            await LogBroadcaster.shared.addSubscriber(ws)

            // `ws.onText`'s setter asserts it runs on the connection's event loop, but this async
            // closure executes in a detached Task off the loop — register on `ws.eventLoop`.
            ws.eventLoop.execute {
            ws.onText { ws, text in
                // Parse filter commands from client
                guard let data = text.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = json["type"] as? String, type == "filter" else {
                    return
                }

                var filter = LogFilter()

                if let levelStr = json["level"] as? String,
                   let level = Logger.Level(levelStr) {
                    filter.minLevel = level
                }

                if let labels = json["labels"] as? [String], !labels.isEmpty {
                    filter.labels = Set(labels)
                }

                if let search = json["search"] as? String, !search.isEmpty {
                    filter.searchText = search
                }

                Task {
                    await LogBroadcaster.shared.updateSubscriberFilter(ws, filter: filter)
                }
            }
            }

            // Keep alive until disconnect
            try? await ws.onClose.get()
            await LogBroadcaster.shared.removeSubscriber(ws)
        }
    }

    // MARK: - Admin Routes
    // Gated by ADMIN_API_KEY_HASH in every environment. AdminKeyMiddleware fails
    // closed if the env var is unset, so registering these unconditionally is safe.
    let adminRoutes = app.grouped(AdminKeyMiddleware())
    try adminRoutes.register(collection: AdminController())
    try adminRoutes.register(collection: ParityController())
    try adminRoutes.register(collection: LiveSourcesController())

    // MARK: - Attestation Routes (public, self-authenticating)
    // Must sit outside APIKeyMiddleware/JWTMiddleware: these are the routes a
    // client calls precisely because it does not yet hold a token. They carry
    // their own rate limit (see AttestController.boot). /attest/dev is only
    // registered off production.
    try app.register(collection: AttestController(allowDevTokens: app.environment != .production))

    // MARK: - Versioned Routes (v2025)
    // Rate limit runs before the auth check so unauthed floods get 429'd after
    // the threshold instead of costing one Redis hit per 403.
    // EitherAuthMiddleware accepts an App Attest JWT *or* the shared API key —
    // required while clients that predate 3.2 are still in the field.
    let v2025 = app.grouped(RateLimitMiddleware(limit: 300, windowSeconds: 60, keyPrefix: "rl:v2025", ipCeiling: 3000))
        .grouped("v2025")
        .grouped(app.authPolicy.readMiddleware)
    registerAPIRoutes(on: v2025, app: app)

    // MARK: - Legacy Routes (unversioned)
    // Keep for backward compatibility with older app versions
    let legacy = app.grouped(RateLimitMiddleware(limit: 300, windowSeconds: 60, keyPrefix: "rl:legacy", ipCeiling: 3000))
        .grouped(app.authPolicy.readMiddleware)
    registerAPIRoutes(on: legacy, app: app)

    // MARK: - Universal Links (public, unauthenticated)
    // Serves the apple-app-site-association at the well-known path with the
    // correct content type and NO redirect, so iOS validates `applinks:` for
    // shared game + World Cup bracket links. appID = <TeamID>.<BundleID>.
    // NOTE: requires the link host's DNS to point here + the Associated Domains
    // entitlement on the app before universal links resolve to the app.
    app.get(".well-known", "apple-app-site-association") { _ async -> Response in
        let json = """
        {"applinks":{"apps":[],"details":[{"appID":"9GDU5ZNHX7.com.KomodoLLC.SportsCal","paths":["/g/*","/wc/*"]}]}}
        """
        var headers = HTTPHeaders()
        headers.contentType = .json
        return Response(status: .ok, headers: headers, body: .init(string: json))
    }

    // Web fallback for recipients without the app: a tiny page that shows the
    // App Store smart banner and bounces to the listing. When the app IS
    // installed, iOS opens it directly (universal link) and never renders this.
    let appStoreURL = "https://apps.apple.com/app/id1580232928"
    func appStoreFallback(_ title: String) -> Response {
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="apple-itunes-app" content="app-id=1580232928">
        <title>\(title) · Scoreline</title>
        <meta http-equiv="refresh" content="0; url=\(appStoreURL)">
        </head><body><p>Opening Scoreline… <a href="\(appStoreURL)">Get the app</a>.</p></body></html>
        """
        var headers = HTTPHeaders()
        headers.contentType = .html
        return Response(status: .ok, headers: headers, body: .init(string: html))
    }
    app.get("wc", "bracket") { _ async -> Response in appStoreFallback("World Cup Bracket") }

    // MARK: - Public web pages + calendar feeds (public, unauthenticated, rate-limited)
    // SEO schedule pages (/team, /league), the /g/:id game page (which falls back to the
    // App Store bounce above for games outside the window), ICS feeds under /cal,
    // /sitemap.xml and /robots.txt. Absolute URLs use PUBLIC_BASE_URL
    // (default https://sportscal.app). See PublicWebController.
    try app.register(collection: PublicWebController(site: .fromEnvironment(Environment.get("PUBLIC_BASE_URL"))))
}

/// Registers all API routes on a given route builder.
/// This allows the same routes to be registered under both versioned and legacy paths.
private func registerAPIRoutes(on routes: RoutesBuilder, app: Application) {
    // Tighter limit for endpoints that mutate Redis state — the app API key is
    // embedded in every binary and extractable, so a leaked key shouldn't be
    // able to flood Redis with garbage registrations.
    // Per-IP ceiling here is the real DoS backstop: writes persist Redis records
    // (registrations, live-activities), so a host cycling install IDs could grow
    // Redis unbounded. 200/60s per IP tolerates a NATed building of users each
    // doing a handful of writes, but stops a single host spamming thousands.
    // From phase 2 on, writes additionally require an attested JWT from the main
    // app. Layered on top of the group's read auth rather than replacing it, so
    // the rate limit and the shared-key path stay exactly as they were and only
    // the credential requirement tightens. Every caller of these four routes
    // lives in the iOS app (Live Activity push-token observation and the
    // foreground/BGAppRefresh re-register) — the widget and watch only read — so
    // requiring an attestable platform here locks nothing else out.
    var writeRoutes = routes.grouped(RateLimitMiddleware(limit: 20, windowSeconds: 60, keyPrefix: "rl:write", ipCeiling: 200))
    if let writeAuth = app.authPolicy.writeMiddleware {
        writeRoutes = writeRoutes.grouped(writeAuth)
    }

    // MARK: - Fantasy (see Fantasy/FantasyRoutes.swift)
    registerFantasyRoutes(on: routes, app: app)


    // MARK: - Client Telemetry
    // Lightweight ingestion for client-side funnel events (paywall_shown,
    // gate_hit, purchase_completed, activation_*). Namespaced `client.<event>` and
    // fed into the same Telemetry composite as server events, so they land in the
    // Redis per-day counters (admin-viewable) and structured logs for free.
    // Fail-open by construction: a malformed body, unknown event, or oversized
    // field must never surface an error to the client's fire-and-forget call.
    // Mounted on `routes` (300/min) rather than `writeRoutes` (20/min) because
    // these are user-paced and higher-frequency than registrations.
    routes.post("telemetry") { req async throws -> HTTPStatus in
        guard let payload = try? req.content.decode(ClientTelemetryEvent.self),
              ClientTelemetryEvent.allowedEvents.contains(payload.event) else {
            return .ok
        }
        // Bound field cardinality/size so a leaked key can't bloat log/counter keys.
        var fields = (payload.fields ?? [:]).filter { $0.key.count <= 32 && $0.value.count <= 64 }
        // Normalize the channel/platform tags against allow-lists: `channel`
        // becomes a Redis key segment, so free-form values must never reach it.
        // Pre-channel app builds send neither and land in `unknown`.
        let channel = fields["channel"].flatMap {
            ClientTelemetryEvent.allowedChannels.contains($0) ? $0 : nil
        } ?? "unknown"
        let platform = fields["platform"].flatMap {
            ClientTelemetryEvent.allowedPlatforms.contains($0) ? $0 : nil
        } ?? "unknown"
        fields["channel"] = channel
        fields["platform"] = platform
        let install = req.headers.first(name: "X-Install-ID")
        if let install {
            fields["install"] = String(install.prefix(8))
        }
        await req.telemetry.info("client.\(payload.event)", fields)
        await ClientTelemetryCounters(kv: req.kv, clock: req.appClock).record(
            event: payload.event, channel: channel, platform: platform,
            installID: install, fields: fields
        )
        return .ok
    }

    //MARK: - Schedules
    // The schedule is already stored in Redis as JSON (written via setJSON). Return
    // the cached string verbatim instead of decoding it into a LiveScore and
    // re-encoding it on every request — that round-trip burned ~5s of CPU per call
    // (the dominant TTFB cost) and is pure waste since the bytes are identical.
    //
    // Served from the in-process snapshot when fresh (see `currentSchedule`): every
    // client hits this at launch and the payload is ~12MB; dragging it through the
    // Redis pool per request was the dominant pool load (a driver of the July 2026
    // pool-exhaustion outage). The blob only changes minutely, so a 30s-old copy is
    // indistinguishable to clients — live scores come from /live and the WS.
    //
    // Conditional GET: strong ETag from the schedule's content hash (computed once per
    // new schedule) plus the `cfb` variant; `If-None-Match` → 304 with no body. See
    // `HTTPCaching` for the contract.
    routes.get("schedules") { req async throws -> Response in
        let schedule = try await currentSchedule(req)
        let variant = CollegePayload.wantsCollege(req) ? "schedules:cfb=1" : "schedules"
        // The calendar version, not the content hash: live ticks rewrite the blob every
        // minute but don't change what a cached copy needs (the socket carries them).
        let etag = HTTPCaching.etag(version: schedule.calendar.map(ScheduleCalendarVersion.combined) ?? schedule.version, variant: variant)
        return HTTPCaching.respond(req, etag: etag) {
            CollegePayload.serve(schedule.value, for: req, variant: "schedules")
        }
    }

    //MARK: - Schedule slices
    // One sport's part of `/schedules` (`LiveScore.WireKey`: nba, nfl, ncaaf, …, meta),
    // each with its own calendar-version ETag, so an app downloads only the sports it
    // shows and a tennis final doesn't invalidate its NBA copy. The body is the
    // schedule's own JSON members, cut out byte-for-byte (no decode of the full blob),
    // e.g. `{"nba":{…}}`, which decodes as a `LiveScore` with one bucket.
    routes.get("schedules", "sports", ":key") { req async throws -> Response in
        guard let key = req.parameters.get("key").flatMap(LiveScore.WireKey.init(rawValue:)) else {
            throw Abort(.notFound)
        }
        let schedule = try await currentSchedule(req)
        // `?window=hot`: only recent and upcoming games (see `ScheduleWindow`). New apps
        // ask for this and fetch older games from `/schedules/history` on demand. The
        // window moves daily, so the day is part of its version.
        if req.query[String.self, at: "window"] == "hot" {
            let now = Date()
            let day = ScheduleWindow.dayIndex(now)
            let variant = "slice:\(key.rawValue):hot"
            let calendarVersion = schedule.calendar?[key.rawValue] ?? schedule.version
            let etag = HTTPCaching.etag(version: "\(calendarVersion)|\(day)", variant: variant)
            if HTTPCaching.notModified(req, etag: etag) {
                return HTTPCaching.respond(req, etag: etag) { "" }
            }
            // Rebuilt when its fixtures change or the day turns, like the ETag: live ticks
            // rewrite the blob every minute, and re-cutting every sport per tick would
            // cost seconds of CPU a minute (scores arrive over the socket anyway).
            let body = await DerivedPayloadCache.shared.value(variant: variant, version: "\(calendarVersion)|\(day)", source: schedule.value) { source in
                ScheduleWindow.hotBody(for: key, in: source, now: now)
            } ?? ScheduleWindow.hotBody(for: key, in: schedule.value, now: now)
            return HTTPCaching.respond(req, etag: etag) { body }
        }
        let variant = "slice:\(key.rawValue)"
        let etag = HTTPCaching.etag(version: schedule.calendar?[key.rawValue] ?? schedule.version, variant: variant)
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let body = await DerivedPayloadCache.shared.value(variant: variant, version: schedule.version, source: schedule.value) { source in
            ScheduleSlice.body(for: key, in: source)
        } ?? ScheduleSlice.body(for: key, in: schedule.value)
        return HTTPCaching.respond(req, etag: etag) { body }
    }

    //MARK: - Schedule history
    // Older games for apps that fetch only the hot window: one slice (`key`), narrowed by
    // any of `from`/`to` (yyyyMMdd, inclusive), `team` (ID) / `name`, `league` or `event`. Same body
    // shape as a slice. The slice's games stay decoded per calendar version
    // (`ScheduleHistoryIndex`), so a request is a filter plus a small encode.
    routes.get("schedules", "history") { req async throws -> Response in
        guard let query = ScheduleHistoryQuery(
            key: req.query[String.self, at: "key"],
            from: req.query[String.self, at: "from"],
            to: req.query[String.self, at: "to"],
            team: req.query[String.self, at: "team"],
            name: req.query[String.self, at: "name"],
            league: req.query[String.self, at: "league"],
            event: req.query[String.self, at: "event"]
        ) else {
            throw Abort(.badRequest)
        }
        let schedule = try await currentSchedule(req)
        let calendarVersion = schedule.calendar?[query.key.rawValue] ?? schedule.version
        let etag = HTTPCaching.etag(version: calendarVersion, variant: query.variant)
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let body = await ScheduleHistoryIndex.shared.body(for: query, source: schedule.value, stamp: calendarVersion)
        return HTTPCaching.respond(req, etag: etag) { body }
    }

    //MARK: - Golf tournament (full leaderboard)
    // The schedule keeps only the top five of a finished tournament (see
    // `ScheduleSlimming`); this is the whole field with scorecards, from ESPN.
    routes.get("golf", "tournament", ":league", ":event") { req async throws -> String in
        guard let league = req.parameters.get("league").flatMap(Int.init).flatMap(Leagues.init(rawValue:)), league.isGolf,
              let event = req.parameters.get("event"), event.count <= 20, event.allSatisfy(\.isNumber) else {
            throw Abort(.badRequest)
        }
        return encodeResult(res: try await GolfTournamentDetail.game(league: league, eventID: event, app: req.application))
    }

    //MARK: - Tennis head-to-head
    // Two players' singles meetings (ESPN athlete ids), from the archive of ESPN boards
    // the TennisResultsArchiveJob keeps. Served from memory; an empty list just means
    // they haven't met since `TennisResultsArchive.firstYear`.
    routes.get("tennis", "h2h", ":player", ":opponent") { req async throws -> String in
        guard let player = req.parameters.get("player"), let opponent = req.parameters.get("opponent"),
              player.count <= 12, opponent.count <= 12, player != opponent,
              ArchivedTennisMatch.isRealID(player), ArchivedTennisMatch.isRealID(opponent) else {
            throw Abort(.badRequest)
        }
        let h2h = await TennisH2HIndex.shared.headToHead(
            player: player, opponent: opponent, kv: req.kv, isDebug: req.application.environment == .development
        )
        return encodeResult(res: h2h)
    }

    //MARK: - Sport
    // Slicing one sport out of the schedule used to decode the entire multi-MB
    // `LiveScore` per request and re-encode the slice. The slice is a pure function of
    // the cached blob, so the decode and encode now happen once per schedule version,
    // and the blob itself comes from the same in-process snapshot as `/schedules`.
    routes.get("sport", ":sport") { req async throws -> Response in
        guard let sport = SportType(rawValue: req.parameters.get("sport")!) else {
            throw Abort(.badRequest)
        }
        guard let schedule = try? await currentSchedule(req) else {
            throw Abort(.badRequest)
        }
        // The football slice is a bare `LiveEvent`, so the `LiveScore` wire split that
        // hides college football from older clients doesn't apply: filter it here, on the
        // same `cfb` / `nfl` opt-ins as /widget/schedule. `cfbSel` is deliberately ignored —
        // Browse wants all of FBS, and honouring a client-chosen selection would let the
        // cache hold one multi-MB slice per conference combination (~32k of them).
        let college = WidgetCollegeFilter(query: req.query).browsingAllFBS()
        let variant = switch sport {
        case .nfl: "sport:nfl:\(college.variantKey)"
        case .racing: "sport:racing:motorsport=\(college.includeMotorsport)"
        default: "sport:\(sport.rawValue)"
        }
        let etag = HTTPCaching.etag(version: schedule.version, variant: variant)
        // A client can only hold this tag from an earlier 200 for the same schedule
        // version and variant, so the slice existed; answer 304 before building it.
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let sliced = await DerivedPayloadCache.shared.value(variant: variant, version: schedule.version, source: schedule.value) { source in
            guard let data = source.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(LiveScore.self, from: data),
                  var event = decoded.event(for: sport) else { return nil }
            if sport == .nfl || sport == .racing {
                event.events = event.events.filter { college.admits($0, favorites: []) }
            }
            return encodeResult(res: event)
        }
        guard let sliced else { throw Abort(.badRequest) }
        return HTTPCaching.respond(req, etag: etag) { sliced }
    }

    //MARK: - On-demand schedule for a specific day
    // The cached /schedules blob only spans the recent/upcoming window. This
    // endpoint fetches every ESPN league's scoreboard for an arbitrary day
    // (path param `date` = YYYYMMDD) and returns a merged LiveScore, so the
    // client can browse multi-sport schedules far outside that window. Results
    // are cached per-day (past days are immutable → long TTL).
    routes.get("schedules", "date", ":date") { req async throws -> String in
        guard let dateStr = req.parameters.get("date"),
              dateStr.count == 8, let dateInt = Int(dateStr) else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        let cacheKey = "ESPN Schedule Date \(dateInt)\(isDebug ? " DEBUG" : "")"
        let wantsCollege = CollegePayload.wantsCollege(req)
        if let cached = try? await req.kv.getString(cacheKey), !cached.isEmpty {
            return wantsCollege ? cached : CollegePayload.withoutCollege(day: cached, date: dateInt)
        }
        let (liveScore, failures) = await buildESPNScheduleForDate(dateInt: dateInt, client: req.client)
        let json = encodeResult(res: liveScore)

        // Cache on upstream SUCCESS, not on non-emptiness. A genuinely empty day (a far
        // future date, an off-day) is a real answer and must be cached — otherwise every
        // repeat request re-runs a 30-league fan-out, and this route allows 300 req/min
        // per key, which is enough to trip ESPN's global 429 breaker and take live scores
        // down for everyone. But a day whose fetches FAILED must never be cached, or an
        // outage gets pinned for 24h on a past date (what the Akamai 403 would have done).
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        fmt.timeZone = TimeZone(identifier: "America/New_York")
        let todayInt = Int(fmt.string(from: Date())) ?? dateInt
        if failures == 0 {
            let ttl: TimeInterval = dateInt < todayInt ? 86_400 : 600
            try? await req.kv.setString(cacheKey, value: json, ttl: ttl)
        } else {
            // Partial success still gets a short TTL so a flapping league can't turn this
            // route into an unbounded ESPN amplifier, but it expires soon enough to heal.
            req.logger.warning("schedules/date: \(failures) league fetch(es) failed", metadata: ["date": "\(dateInt)"])
            try? await req.kv.setString(cacheKey, value: json, ttl: 60)
        }
        return wantsCollege ? json : CollegePayload.withoutCollege(day: json, date: dateInt)
    }

    //MARK: - Teams
    // Same as /schedules: serve the cached JSON string directly rather than
    // decoding to [Team] and re-encoding it per request. ETag'd like /schedules; the
    // version is memoized per blob (one memcmp per request, a hash only on change).
    routes.get("teams") { req async throws -> Response in
        let key = RedisEndpoint.teams.getValue(isDebug: req.application.environment == .development).rawValue
        let value: String
        do {
            value = (try await req.kv.getString(key)) ?? "[]"
            // Only cache real payloads — never let an empty result poison the
            // fallback (that would re-create the "no teams" failure mode).
            if value != "[]" { await LastKnownGoodCache.shared.storeTeams(value) }
        } catch {
            guard let cached = await LastKnownGoodCache.shared.teamsValue else { throw error }
            req.logger.warning("teams: Redis read failed, serving last-known-good — \(String(reflecting: error))")
            value = cached
        }
        let version = SourceVersionMemo.shared.version(slot: "teams", source: value)
        return HTTPCaching.respond(req, etag: HTTPCaching.etag(version: version, variant: "teams")) { value }
    }

    //MARK: - Team competitions
    // `idTeam` → the competitions the team plays in (`TeamCompetitionIndex`), for
    // following a team's leagues and cups in onboarding. Rebuilt when fixtures change
    // (the calendar version), not on live ticks.
    routes.get("teams", "competitions") { req async throws -> Response in
        let schedule = try await currentSchedule(req)
        let version = schedule.calendar.map(ScheduleCalendarVersion.combined) ?? schedule.version
        let etag = HTTPCaching.etag(version: version, variant: "teams:competitions")
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let body = await DerivedPayloadCache.shared.value(variant: "teams:competitions", version: version, source: schedule.value) { source in
            TeamCompetitionBuilder.body(from: source)
        } ?? TeamCompetitionBuilder.body(from: schedule.value) ?? "{\"teams\":{}}"
        return HTTPCaching.respond(req, etag: etag) { body }
    }

    //MARK: - Injuries
    // Every open injury in the NBA, NFL, NHL and MLB (`InjuryFeed`), refreshed by
    // InjuriesEnrichmentJob. Lets the app answer "what is X out with, and for how long"
    // for any player, not just the ones on a game page.
    routes.get("injuries") { req async throws -> Response in
        let key = RedisEndpoint.ESPN.injuryFeed.getValue(isDebug: req.application.environment == .development).rawValue
        let value = (try await req.kv.getString(key)) ?? "{\"injuries\":[]}"
        let version = SourceVersionMemo.shared.version(slot: "injuries", source: value)
        return HTTPCaching.respond(req, etag: HTTPCaching.etag(version: version, variant: "injuries")) { value }
    }

    //MARK: - Play-by-Play (per-event)
    // Three-tier lookup: (1) Redis hot cache for live/in-progress games, (2) SQLite archive
    // for finalized games, (3) on-demand ESPN fetch using the `ESPN-Event-Map` or query params.
    // The player box score and scoring summary are stored with the plays (same ESPN
    // fetch, archived with finals) but only sent with `players=1`: game detail asks for
    // them, while the watch, the widget and older apps keep the plays-only payload.
    routes.get("plays", ":eventID") { req async throws -> String in
        guard let eventID = req.parameters.get("eventID"), !eventID.isEmpty else {
            throw Abort(.badRequest)
        }
        let sport = try? req.query.get(String.self, at: "sport")
        let league = try? req.query.get(String.self, at: "league")
        guard let cached = try await PlayResolver.resolve(
            req: req, eventID: eventID, sport: sport, league: league
        ) else {
            throw Abort(.notFound)
        }
        let wantsPlayers = (try? req.query.get(Int.self, at: "players")) == 1
        return encodeResult(res: wantsPlayers ? cached : cached.withoutPlayerDetail)
    }

    //MARK: - F1 session detail (lap chart, safety cars, weather, tyres)
    // Reads only what F1SessionDetailJob cached; never calls OpenF1 on a request.
    // `start` is the session's start time as the app has it (ESPN), matched within 3h.
    routes.get("f1", "session") { req async throws -> String in
        guard let raw = try? req.query.get(String.self, at: "start"), raw.count <= 40,
              let start = DateParsers.parse(raw) else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        guard let detail = try await F1SessionDetailJob.detail(
            startingNear: start, kv: req.kv, isDebug: isDebug
        ) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: detail)
    }

    //MARK: - NASCAR Cup standings and race detail
    // Both read through a short Redis cache, so app traffic never reaches NASCAR directly.
    routes.get("racing", "nascar", "standings") { req async throws -> String in
        let isDebug = req.application.environment == .development
        return encodeResult(res: try await NASCARService.standings(app: req.application, isDebug: isDebug))
    }

    // `race` is NASCAR's race ID (the game's `idEvent` is "nascar-{race}").
    routes.get("racing", "nascar", "race", ":race") { req async throws -> String in
        guard let raceID = req.parameters.get("race").flatMap(Int.init) else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        return encodeResult(res: try await NASCARService.raceDetail(raceID: raceID, app: req.application, isDebug: isDebug))
    }

    //MARK: - IndyCar / IMSA / WEC standings and race detail
    // IndyCar: one driver table. IMSA: a table per class (`ClassStandings`). WEC
    // publishes standings as PDF only (404).
    routes.get("racing", ":series", "standings") { req async throws -> String in
        let isDebug = req.application.environment == .development
        switch req.parameters.get("series") {
        case "indycar": return encodeResult(res: try await IndyCarService.standings(app: req.application, isDebug: isDebug))
        case "imsa": return encodeResult(res: try await AlKamelService.standings(.imsa, app: req.application, isDebug: isDebug))
        default: throw Abort(.notFound)
        }
    }

    // `race` is TheSportsDB's race ID (the game's `idEvent` is "{series}-{race}"). The
    // body carries every session's full results; the schedule's copy is trimmed.
    routes.get("racing", ":series", "race", ":race") { req async throws -> String in
        guard let raceID = req.parameters.get("race"), raceID.count <= 20, raceID.allSatisfy(\.isNumber) else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        switch req.parameters.get("series") {
        case "indycar":
            return encodeResult(res: try await IndyCarService.raceDetail(tsdbRaceID: raceID, app: req.application, isDebug: isDebug))
        case let series?:
            guard let series = AlKamelSeries(rawValue: series) else { throw Abort(.notFound) }
            return encodeResult(res: try await AlKamelService.raceDetail(series, tsdbRaceID: raceID, app: req.application, isDebug: isDebug))
        default:
            throw Abort(.notFound)
        }
    }

    //MARK: - Live Websocket
    routes.webSocket("ws") { req, ws async in
        let isDebug = req.application.environment == .development
        var lastSentHash: Int? = nil
        // Opt-in delta protocol. Absent (every app version already in the field) means
        // the bare-`LiveScore` behaviour below, unchanged.
        let wantsDeltas = (try? req.query.get(String.self, at: "frames")) == "v2"
        var lastSentSeq: Int? = nil
        // College football is opt-in (`cfb=1`). Each variant has its own frame cache, so
        // clients on the same variant still share one fetch, one diff and one encoding.
        let wantsCollege = CollegePayload.wantsCollege(req)
        let frames = wantsCollege ? LiveFrameCache.withCollege : LiveFrameCache.shared
        let liveKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug).rawValue
        let fetchFrame: () async -> String? = {
            guard let raw = try? await req.kv.getString(liveKey) else { return nil }
            return wantsCollege ? raw : CollegePayload.withoutCollege(raw, variant: "ws")
        }

        // The frame cache only pays for the diff while someone can consume one.
        if wantsDeltas { await frames.subscribeToDeltas() }
        defer {
            if wantsDeltas { Task { await frames.unsubscribeFromDeltas() } }
        }

        while !ws.isClosed {
            do {
                // Check if there are live or upcoming games before pushing data
                let hasGames = await Integrator.hasLiveOrUpcomingGames(
                    redis: req.application.redis,
                    isDebug: isDebug
                )

                if hasGames, wantsDeltas {
                    let pending = await frames.next(after: lastSentSeq, fetch: fetchFrame)

                    if let pending {
                        let bytes = pending.payload.utf8.count
                        if bytes > 3_000_000 {
                            req.logger.warning("Large live WS frame (v2)", metadata: ["bytes": "\(bytes)", "seq": "\(pending.seq)"])
                        }
                        do {
                            try await withWSSendDeadline(seconds: 10) { try await ws.send(pending.payload) }
                            lastSentSeq = pending.seq
                        } catch is WSSendTimeout {
                            req.logger.warning("Live WS client too slow to accept frame — closing", metadata: ["bytes": "\(bytes)"])
                            Task { try? await ws.close(code: .goingAway) }
                            break
                        }
                    }

                    try await Task.sleep(nanoseconds: 2_000_000_000) // 2s when live
                } else if hasGames {
                    // One shared fetch per tick across ALL clients (LiveFrameCache) —
                    // previously every client independently pulled the multi-MB blob
                    // from Redis every 2s, which multiplied pool load by client count
                    // during exactly the busy evenings that wedged the pool.
                    let (stringResult, currentHash) = await frames.current(fetch: fetchFrame)

                    // Only send if data actually changed (avoids redundant multi-MB pushes)
                    if currentHash != lastSentHash {
                        // Observability: the live frame outgrew the old 4 MB client
                        // cap (~4.76 MB seen). WebSocket frames bypass Caddy's gzip,
                        // so they ship uncompressed — log the size to track the
                        // culprit and confirm it stays within the client's 16 MB cap.
                        let bytes = stringResult.utf8.count
                        if bytes > 3_000_000 {
                            req.logger.warning("Large live WS frame", metadata: ["bytes": "\(bytes)"])
                        }
                        // Bounded send: ws.send only completes once the frame reaches
                        // the kernel socket buffer, so a dead/slow client (phone locked
                        // mid-game, network flip) suspends it indefinitely while multi-MB
                        // frames pile up in kernel memory. Enough of those exhausted
                        // global tcp_mem and stalled every TCP flow on the box —
                        // Redis included (July 2026 outage). Close such clients instead;
                        // they reconnect with a fresh socket when they're back.
                        do {
                            try await withWSSendDeadline(seconds: 10) { try await ws.send(stringResult) }
                            lastSentHash = currentHash
                        } catch is WSSendTimeout {
                            req.logger.warning("Live WS client too slow to accept frame — closing", metadata: ["bytes": "\(bytes)"])
                            Task { try? await ws.close(code: .goingAway) }
                            break
                        }
                    }

                    try await Task.sleep(nanoseconds: 2_000_000_000) // 2s when live
                } else {
                    // No live games — sleep longer and send lightweight heartbeat.
                    // Both cursors reset so that when play resumes the client is
                    // resynced from a full frame rather than handed a delta against
                    // state it no longer has.
                    lastSentHash = nil
                    lastSentSeq = nil
                    // A v2 client parses every frame as an envelope, so its heartbeat has
                    // to be one — and a `full` one, so that "nothing is live" clears the
                    // client's snapshot exactly as the bare `{}` does for v1. A `delta`
                    // here would merge into nothing and leave finished games on screen.
                    //
                    // The seq here is cosmetic and deliberately not read back: `lastSentSeq`
                    // is cleared just above, so the next live frame is requested with a nil
                    // cursor and answered with a `full` regardless of what this said. (The
                    // cache *can* legitimately serve seq 0 — before its first successful
                    // differing fetch — so this is not a value the protocol reserves.)
                    let heartbeat = wantsDeltas ? #"{"seq":0,"kind":"full","live":{}}"# : "{}"
                    do {
                        try await withWSSendDeadline(seconds: 10) { try await ws.send(heartbeat) }
                    } catch is WSSendTimeout {
                        req.logger.warning("Live WS client too slow to accept heartbeat — closing")
                        Task { try? await ws.close(code: .goingAway) }
                        break
                    }
                    try await Task.sleep(nanoseconds: 60_000_000_000) // 60s when idle
                }
            } catch {
                req.logger.error("WebSocket live score push failed", metadata: ["error": "\(error)"])
                break
            }
        }
    }

    //MARK: - all-live-games
    // No transform at all here — the decode and re-encode produced the same bytes that
    // came out of Redis. Serve them, as `/schedules` and `/teams` already do.
    // Kept (not removed with the other legacy routes): the admin dashboard's Live Games
    // view and the parity checker read it. No app version has ever called it.
    routes.get("all-live-games") { req async throws -> Response in
        let key = RedisEndpoint.ESPN.latestFullLiveInfo.getValue(isDebug: req.application.environment == .development).rawValue
        guard let raw = try await req.kv.getString(key) else {
            return HTTPCaching.respond(req, etag: HTTPCaching.etag(version: "none", variant: "all-live-games")) { "null" }
        }
        let wantsCollege = CollegePayload.wantsCollege(req)
        let version = SourceVersionMemo.shared.version(slot: "all-live-games", source: raw)
        let etag = HTTPCaching.etag(version: version, variant: wantsCollege ? "all-live-games:cfb=1" : "all-live-games")
        return HTTPCaching.respond(req, etag: etag) {
            CollegePayload.serve(raw, for: req, variant: "all-live-games")
        }
    }

    //MARK: DEBUG
    if app.environment == .development {
        //MARK: - livedebug websocket
        routes.webSocket("livedebug") { req, ws async in
            while !ws.isClosed {
                do {
                    var directory = req.application.directory.workingDirectory
                    directory.append("/LiveTest.json")
                    let fileURL = URL(fileURLWithPath: directory)
                    var jsonScore = try JSONDecoder().decode(LiveScore.self, from: Data(contentsOf: fileURL))
                    
                    
                    let newEvents: [Game] = jsonScore.soccer?.events
                        .compactMap({ game -> Game in
                            let newHomeScore = "\(Int.random(in: 1...5))"
                            let newAwayScore = "\(Int.random(in: 1...5))"
                            // Only include essential fields - strSport/strLeague are computed from idLeague
                            return Game(idLiveScore: game.idLiveScore, idEvent: game.idEvent, strSport: nil, idLeague: game.idLeague, strLeague: nil, idHomeTeam: game.idHomeTeam, idAwayTeam: game.idAwayTeam, strHomeTeam: game.strHomeTeam, strAwayTeam: game.strAwayTeam, strHomeTeamBadge: game.strHomeTeamBadge, strAwayTeamBadge: game.strAwayTeamBadge, intHomeScore: newHomeScore, intAwayScore: newAwayScore, strPlayer: nil, idPlayer: nil, intEventScore: nil, intEventScoreTotal: nil, strStatus: game.strStatus, strProgress: game.strProgress, strEventTime: nil, dateEvent: nil, updated: nil, strTimestamp: game.strTimestamp, isoDate: nil)

                        }) ?? []
                    jsonScore.soccer?.events = newEvents
                    try await Task.sleep(nanoseconds: 5000000000)
                    let stringResult = encodeResult(res: jsonScore)
                    try await ws.send(stringResult)
                } catch {
                    req.logger.error("Debug WebSocket live score push failed", metadata: ["error": "\(error)"])
                }
            }
        }

        //MARK: - replay (developer "replay a game as live")
        // The client connects, sends the selected `Game` shell as the first text frame,
        // and the server streams reconstructed `LiveScore` frames from that game's recorded
        // play-by-play, paced by `?speed=` (frames-per-second, default 8). Dev-only.
        // maxFrameSize is bumped well past the 16 KB default: the client's first frame carries
        // the full play-by-play array (often 100 KB–1 MB), which the default would reject.
        routes.webSocket("replay", ":eventID", maxFrameSize: .init(integerLiteral: 8 * 1024 * 1024)) { req, ws async in
            let eventID = req.parameters.get("eventID") ?? ""
            let speed = min(max((try? req.query.get(Double.self, at: "speed")) ?? 8.0, 0.1), 5000)

            // Await the game shell (first inbound text frame), with a timeout fallback so a
            // silent client doesn't leak the connection. The async `webSocket` closure runs in a
            // detached Task (off the connection's event loop), but `ws.onText`'s setter is guarded
            // by `preconditionInEventLoop()` — so we must register it on `ws.eventLoop`. Registering
            // onText + scheduleTask on the same loop also keeps the `fired` guard race-free.
            final class Once { var fired = false }
            let once = Once()
            let shellText: String? = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                ws.eventLoop.execute {
                    ws.onText { _, text in
                        guard !once.fired else { return }
                        once.fired = true
                        cont.resume(returning: text)
                    }
                    ws.eventLoop.scheduleTask(in: .seconds(15)) {
                        guard !once.fired else { return }
                        once.fired = true
                        cont.resume(returning: nil)
                    }
                }
            }

            // The handshake carries the shell and (optionally) client-fetched plays. Fall back
            // to a bare `Game` for older clients.
            let handshake: ReplayHandshake?
            let shell: Game?
            if let shellText, let shellData = shellText.data(using: .utf8) {
                handshake = try? JSONDecoder().decode(ReplayHandshake.self, from: shellData)
                shell = handshake?.shell ?? (try? JSONDecoder().decode(Game.self, from: shellData))
            } else {
                handshake = nil
                shell = nil
            }
            guard let shell, let slot = ReplayDriver.slot(for: shell) else {
                try? await ws.send(#"{"error":"replay: missing or unsupported game shell"}"#)
                try? await ws.close()
                return
            }

            // Prefer client-supplied plays; otherwise resolve them server-side.
            var plays = handshake?.plays ?? []
            if plays.isEmpty {
                let espn = ReplayDriver.espnSportLeague(for: shell)
                plays = (try? await PlayResolver.resolve(
                    req: req, eventID: eventID, sport: espn?.sport, league: espn?.league
                ))?.plays ?? []
            }
            guard !plays.isEmpty else {
                try? await ws.send(#"{"error":"replay: no play-by-play available for this game"}"#)
                try? await ws.close()
                return
            }

            req.logger.info("Replay starting for \(eventID): \(plays.count) plays at \(speed)x")
            let frames = ReplayDriver.snapshots(shell: shell, plays: plays, slot: slot)
            let delayNanos = UInt64((1_000_000_000.0 / speed).rounded())
            for frame in frames {
                if ws.isClosed { break }
                try? await ws.send(encodeResult(res: frame))
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            req.logger.info("Replay finished for \(eventID)")
        }

        //MARK: - live-debug
        routes.get("live-debug") { req async throws in
            var directory = req.application.directory.workingDirectory
            directory.append("/MockLive.json")
            let fileURL = URL(fileURLWithPath: directory)
            let jsonScore = try JSONDecoder().decode(LiveScore.self, from: Data(contentsOf: fileURL))
            let stringResult = encodeResult(res: jsonScore)
            return stringResult
        }

        //MARK: - Debug Push-to-Start Trigger
        routes.post("debug", "trigger-push-to-start") { req async throws -> String in
            struct DebugTriggerRequest: Content {
                var eventID: String
                var homeTeam: String
                var awayTeam: String
            }

            let body = try req.content.decode(DebugTriggerRequest.self)
            let apnsConfigured = req.application.storage[APNSConfiguredKey.self] ?? false

            // Iterate both prod and sandbox install keyspaces so a single dev
            // server can dispatch tests to both Xcode dev devices and TestFlight
            // tokens.
            let envSpecs: [(prefix: String, env: APNSEnvironment)] = [
                ("PushToStartByInstall-", .production),
                ("debug-PushToStartByInstall-", .sandbox),
            ]

            // Build diagnostic trace
            var trace: [String] = []
            trace.append("env=\(req.application.environment.name)")
            trace.append("apnsConfigured=\(apnsConfigured)")
            trace.append("triggerEventID=\(body.eventID)")
            trace.append("triggerHome=\(body.homeTeam)")
            trace.append("triggerAway=\(body.awayTeam)")

            var allInstalls: [(install: PushToStartInstall, env: APNSEnvironment)] = []
            for spec in envSpecs {
                let pattern = "\(spec.prefix)*"
                let scanned = (try? await req.kv.scanKeys(matching: pattern)) ?? []
                trace.append("\(spec.env.rawValue) installs=\(scanned.count)")
                for key in scanned {
                    if let install = try? await req.kv.getJSON(key, as: PushToStartInstall.self) {
                        allInstalls.append((install, spec.env))
                    }
                }
            }
            trace.append("totalInstalls=\(allInstalls.count)")

            guard !allInstalls.isEmpty else {
                let traceStr = trace.joined(separator: "\n")
                let result: [String: Any] = ["notified": 0, "tokens": [] as [String], "reason": "no_registrations", "trace": traceStr]
                let data = try JSONSerialization.data(withJSONObject: result)
                return String(data: data, encoding: .utf8)!
            }

            guard apnsConfigured else {
                let traceStr = trace.joined(separator: "\n")
                let result: [String: Any] = ["notified": 0, "tokens": [] as [String], "reason": "apns_not_configured", "trace": traceStr]
                let data = try JSONSerialization.data(withJSONObject: result)
                return String(data: data, encoding: .utf8)!
            }

            let prodClient = await req.application.apns.client(.production)
            let sandboxClient = await req.application.apns.client(.development)
            var notifiedTokens: [String] = []
            var errors: [String] = []

            for entry in allInstalls {
                let install = entry.install
                let token = install.token

                let favoritesMatch = install.favorites.contains(where: { $0 == body.homeTeam || $0 == body.awayTeam })
                let eventMatch = install.eventIDs.contains(body.eventID)

                trace.append("install=\(install.installID.prefix(8))... token=\(token.prefix(12))... [\(entry.env.rawValue)] favorites=\(install.favorites) eventIDs=\(install.eventIDs) favMatch=\(favoritesMatch) eventMatch=\(eventMatch)")

                guard favoritesMatch || eventMatch else { continue }

                let attributes = LiveSportAttributes(
                    homeTeam: body.homeTeam,
                    awayTeam: body.awayTeam,
                    eventID: body.eventID
                )
                let contentState = ContentState(
                    homeScore: 12,
                    awayScore: 9,
                    status: "in",
                    progress: "4:20 - 1st",
                    lastPlay: nil
                )

                do {
                    let notification = APNSStartLiveActivityNotification(
                        expiration: .immediately,
                        priority: .immediately,
                        appID: "com.KomodoLLC.SportsCal",
                        contentState: contentState,
                        timestamp: Int(Date().timeIntervalSince1970),
                        attributes: attributes,
                        attributesType: "LiveSportActivityAttributes",
                        alert: APNSAlertNotificationContent(
                            title: .raw("\(body.homeTeam) vs \(body.awayTeam)"),
                            body: .raw("Debug game is starting now!")
                        )
                    )
                    let client = entry.env == .sandbox ? sandboxClient : prodClient
                    try await client.sendStartLiveActivityNotification(
                        notification,
                        deviceToken: token,
                        collapseID: body.eventID
                    )
                    notifiedTokens.append(String(token.prefix(12)) + "...")
                    trace.append("SENT OK to \(token.prefix(12))... [\(entry.env.rawValue)]")
                } catch {
                    let errMsg = "\(error)"
                    errors.append("\(token.prefix(12))... [\(entry.env.rawValue)]: \(errMsg)")
                    trace.append("SEND FAILED \(token.prefix(12))... [\(entry.env.rawValue)]: \(errMsg)")
                    if let apnsError = error as? APNSError,
                       apnsError.reason == .badDeviceToken || apnsError.reason == .unregistered {
                        let isSandbox = entry.env == .sandbox
                        let installKey = RedisEndpoint.pushToStartByInstall(install.installID).getValue(isDebug: isSandbox).rawValue
                        let indexKey = RedisEndpoint.pushToStartTokenIndex(token).getValue(isDebug: isSandbox).rawValue
                        _ = try? await req.kv.delete([installKey, indexKey])
                        trace.append("Removed stale install \(install.installID.prefix(8))... [\(entry.env.rawValue)]")
                    }
                }
            }

            let traceStr = trace.joined(separator: "\n")
            var result: [String: Any] = [
                "notified": notifiedTokens.count,
                "tokens": notifiedTokens,
                "trace": traceStr
            ]
            if !errors.isEmpty { result["errors"] = errors }
            if notifiedTokens.isEmpty && allInstalls.count > 0 {
                result["reason"] = "no_match"
            }
            let data = try JSONSerialization.data(withJSONObject: result)
            return String(data: data, encoding: .utf8)!
        }

    }

    //MARK: - live
    // Pruning finished games is a deterministic function of the cached blob, so it's
    // done once per ingest generation rather than once per request. The blob is still
    // read per request (it changes every few seconds); its version costs one memcmp
    // against the previous read, and a hash only when it changed.
    routes.get("live") { req async throws -> Response in
        let key = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: req.application.environment == .development).rawValue
        guard let raw = try await req.kv.getString(key), !raw.isEmpty else {
            return HTTPCaching.respond(req, etag: HTTPCaching.etag(version: "none", variant: "live")) { "null" }
        }
        let version = SourceVersionMemo.shared.version(slot: "live", source: raw)
        let etag = HTTPCaching.etag(version: version, variant: CollegePayload.wantsCollege(req) ? "live:cfb=1" : "live")
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let pruned = await DerivedPayloadCache.shared.value(variant: "live:starting", version: version, source: raw) { source in
            guard let data = source.data(using: .utf8),
                  var result = try? JSONDecoder().decode(LiveScore.self, from: data) else { return nil }
            result.removeNonStarting()
            return encodeResult(res: result)
        }
        guard let pruned else { return Response(status: .ok, body: .init(string: "null")) }
        return HTTPCaching.respond(req, etag: etag) {
            CollegePayload.serve(pruned, for: req, variant: "live")
        }
    }

    //MARK: - liveActivity
    writeRoutes.post("liveActivity") { req async throws -> HTTPStatus in
        let body = try req.content.decode(LiveActivityRegistration.self)
        let environment = resolveAPNSEnvironment(from: req)
        let registration = APNSRegistration(
            eventID: body.eventID,
            homeTeam: body.homeTeam,
            awayTeam: body.awayTeam,
            environment: environment,
            alerts: body.alerts
        )
        let key = (environment == .sandbox ? "debug-APNS-" : "APNS-") + body.token
        // 12h matches the iOS Live Activity max lifetime; APNSJob slides this forward
        // on every successful update so an active activity never expires mid-game.
        try await req.kv.setJSON(key, value: registration, ttl: 60 * 60 * 12)
        await APNSRegistrationIndex.add(key, kv: req.kv)
        // Soccer goal alerts stand aside for a running Live Activity, which already
        // announces the goal. Only installs that say who they are can be matched. A
        // silent activity (free tier) announces nothing, so the goal alert still goes.
        if registration.allowsAlerts,
           let installID = req.headers.first(name: "X-Install-ID"), !installID.isEmpty {
            let marker = LiveActivityInstallMarker.key(installID: installID, eventID: body.eventID,
                                                       sandbox: environment == .sandbox)
            try? await req.kv.setString(marker, value: "1", ttl: 60 * 60 * 12)
        }
        return .ok
    }

    //MARK: - Soccer alerts
    // The teams (by name, as the app's games carry them) and alert kinds an install
    // wants; SoccerAlertJob pushes to it. Empty teams or kinds unregisters.
    writeRoutes.post("notifications", "soccer") { req async throws -> HTTPStatus in
        let registration = try req.content.decode(SoccerAlertRegistration.self)
        guard !registration.token.isEmpty, registration.token.count <= 200,
              registration.teams.count <= 100 else {
            throw Abort(.badRequest)
        }
        let environment = resolveAPNSEnvironment(from: req)
        let installID = resolveInstallID(from: req, fallbackToken: registration.token)
        let sandbox = environment == .sandbox
        let key = SoccerAlertDevice.key(installID: installID, sandbox: sandbox)
        let teams = registration.teams.map { String($0.prefix(80)) }
        if teams.isEmpty || registration.kinds.isEmpty {
            _ = try? await req.kv.delete([key])
            await SoccerAlertDeviceIndex.remove([key], sandbox: sandbox, kv: req.kv)
            return .ok
        }
        let device = SoccerAlertDevice(installID: installID, token: registration.token,
                                       teams: teams, kinds: registration.kinds)
        try await req.kv.setJSON(key, value: device, ttl: SoccerAlertDevice.ttl)
        await SoccerAlertDeviceIndex.add(key, sandbox: sandbox, kv: req.kv)
        req.logger.info("Registered soccer alerts for install \(installID.prefix(8))... [\(environment.rawValue)] teams=\(teams.count) kinds=\(registration.kinds.count)")
        return .ok
    }

    writeRoutes.delete("notifications", "soccer") { req async throws -> HTTPStatus in
        let body = try req.content.decode(DeregisterRequest.self)
        let environment = resolveAPNSEnvironment(from: req)
        let installID = resolveInstallID(from: req, fallbackToken: body.token)
        let sandbox = environment == .sandbox
        let key = SoccerAlertDevice.key(installID: installID, sandbox: sandbox)
        _ = try? await req.kv.delete([key])
        await SoccerAlertDeviceIndex.remove([key], sandbox: sandbox, kv: req.kv)
        return .ok
    }

    //MARK: - Custom alerts (Pro player + game alerts)
    // Replaces the install's whole rule set; the response says which rules the server
    // kept and whether it verified Pro (free: 1 player with 1 rule). Empty rules
    // unregisters. See `CustomAlertRegistration` / `CustomAlertRegistrationResponse`.
    func customAlertSandbox(_ req: Request, _ flag: Bool?) -> Bool {
        flag ?? (resolveAPNSEnvironment(from: req) == .sandbox)
    }

    writeRoutes.post("notifications", "custom") { req async throws -> Response in
        let registration = try req.content.decode(CustomAlertRegistration.self)
        let sandbox = customAlertSandbox(req, registration.sandbox)
        let installID = resolveInstallID(from: req, fallbackToken: registration.token)
        do {
            let response = try await CustomAlertRegistry.register(
                registration, installID: installID, sandbox: sandbox, kv: req.kv,
                entitlements: req.application.proEntitlements, now: Date()
            )
            req.logger.info("Registered custom alerts for install \(installID.prefix(8))... [\(sandbox ? "sandbox" : "production")] rules=\(response.rules.count) dropped=\(response.droppedRuleIDs.count) pro=\(response.isPro)")
            var headers = HTTPHeaders()
            headers.contentType = .json
            return Response(status: .ok, headers: headers, body: .init(data: try JSONEncoder().encode(response)))
        } catch is CustomAlertRegistry.InvalidRegistration {
            throw Abort(.badRequest)
        }
    }

    writeRoutes.delete("notifications", "custom") { req async throws -> HTTPStatus in
        let body = try req.content.decode(DeregisterRequest.self)
        let installID = resolveInstallID(from: req, fallbackToken: body.token)
        await CustomAlertRegistry.unregister(installID: installID, sandbox: customAlertSandbox(req, nil), kv: req.kv)
        return .ok
    }

    // "Mute this player for this game" (athleteID) or one rule for this game (ruleID).
    writeRoutes.post("notifications", "custom", "mute") { req async throws -> HTTPStatus in
        let body = try req.content.decode(CustomAlertMuteRequest.self)
        let installID = resolveInstallID(from: req, fallbackToken: body.token)
        do {
            try await CustomAlertRegistry.mute(body, installID: installID, sandbox: customAlertSandbox(req, body.sandbox), kv: req.kv)
        } catch is CustomAlertRegistry.InvalidRegistration {
            throw Abort(.badRequest)
        }
        return .ok
    }

    //MARK: - Golf alerts
    // The followed golfers (by leaderboard name) and alert kinds an install wants;
    // GolfAlertJob pushes to it. Empty players or kinds unregisters.
    writeRoutes.post("notifications", "golf") { req async throws -> HTTPStatus in
        let registration = try req.content.decode(GolfAlertRegistration.self)
        guard !registration.token.isEmpty, registration.token.count <= 200,
              registration.players.count <= 100 else {
            throw Abort(.badRequest)
        }
        let environment = resolveAPNSEnvironment(from: req)
        let installID = resolveInstallID(from: req, fallbackToken: registration.token)
        let sandbox = environment == .sandbox
        let key = GolfAlertDevice.key(installID: installID, sandbox: sandbox)
        let players = registration.players.map { String($0.prefix(80)) }
        if players.isEmpty || registration.kinds.isEmpty {
            _ = try? await req.kv.delete([key])
            await GolfAlertDeviceIndex.remove([key], sandbox: sandbox, kv: req.kv)
            return .ok
        }
        let device = GolfAlertDevice(installID: installID, token: registration.token,
                                     players: players, kinds: registration.kinds)
        try await req.kv.setJSON(key, value: device, ttl: GolfAlertDevice.ttl)
        await GolfAlertDeviceIndex.add(key, sandbox: sandbox, kv: req.kv)
        req.logger.info("Registered golf alerts for install \(installID.prefix(8))... [\(environment.rawValue)] players=\(players.count) kinds=\(registration.kinds.count)")
        return .ok
    }

    writeRoutes.delete("notifications", "golf") { req async throws -> HTTPStatus in
        let body = try req.content.decode(DeregisterRequest.self)
        let environment = resolveAPNSEnvironment(from: req)
        let installID = resolveInstallID(from: req, fallbackToken: body.token)
        let sandbox = environment == .sandbox
        let key = GolfAlertDevice.key(installID: installID, sandbox: sandbox)
        _ = try? await req.kv.delete([key])
        await GolfAlertDeviceIndex.remove([key], sandbox: sandbox, kv: req.kv)
        return .ok
    }

    // Counterpart to the POST: drop the per-activity registration on the host
    // the iOS client just left so APNSJob there stops dispatching updates. Used
    // by the iOS env-flip handler — without this, two servers' Redis instances
    // can each retain registrations for the same install and both will try to
    // push, spawning duplicate Live Activities.
    writeRoutes.delete("liveActivity") { req async throws -> HTTPStatus in
        let body = try req.content.decode(DeregisterRequest.self)
        let environment = resolveAPNSEnvironment(from: req)
        let key = (environment == .sandbox ? "debug-APNS-" : "APNS-") + body.token
        _ = try await req.kv.delete([key])
        await APNSRegistrationIndex.remove(key, kv: req.kv)
        return .ok
    }

    // Removed legacy routes (2026-10): `/livescore/:sport` (TheSportsDB pass-through
    // WebSocket with NFL and MLB swapped), `/test-call` and `/teams-by-league`. No app,
    // widget, watch or admin build in the repo's history (back to 2021) called them.

    //MARK: - World Cup
    // Knockout bracket (built by WorldCupEnrichmentJob, cached in Redis).
    routes.get("worldcup", "bracket") { req async throws -> String in
        let isDebug = req.application.environment == .development
        let key = RedisEndpoint.ESPN.worldCupBracket.getValue(isDebug: isDebug)
        let bracket = (try? await req.application.redis.get(key, asJSON: WorldCupBracket.self)) ?? WorldCupBracket()
        return encodeResult(res: bracket)
    }

    // Golden Boot / top scorers (cached in Redis).
    routes.get("worldcup", "scorers") { req async throws -> String in
        let isDebug = req.application.environment == .development
        let key = RedisEndpoint.ESPN.worldCupScorers.getValue(isDebug: isDebug)
        let scorers = (try? await req.application.redis.get(key, asJSON: [WorldCupScorer].self)) ?? []
        return encodeResult(res: scorers)
    }

    // Squad for a national team — fetched lazily from ESPN and cached 24h.
    routes.get("worldcup", "squad", ":teamID") { req async throws -> String in
        guard let teamID = req.parameters.get("teamID"), !teamID.isEmpty else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        let cacheKey: RedisKey = isDebug ? "debug-World Cup Squad-\(teamID)" : "World Cup Squad-\(teamID)"
        if let cached = try? await req.application.redis.get(cacheKey, asJSON: WorldCupSquad.self) {
            return encodeResult(res: cached)
        }
        let roster = try await ESPNNetworking.getRoster(req: req.client, league: .FIFA_World_Cup, teamID: teamID)
        let squad = WorldCupSquad(
            teamID: roster.team?.id ?? teamID,
            teamName: roster.team?.displayName ?? "",
            teamBadge: roster.team?.logos?.first?.href,
            players: roster.flatAthletes
        )
        if !squad.players.isEmpty {
            try? await req.application.redis.setex(cacheKey, toJSON: squad, expirationInSeconds: 60 * 60 * 24).get()
        }
        return encodeResult(res: squad)
    }

    // Extended team profile + roster (TheSportsDB) — fetched lazily and cached 24h.
    // Powers the iOS TeamDetailView "Roster & Stats" section. `:teamID` is a
    // TheSportsDB idTeam (the same id carried by `Team.idTeam`).
    routes.get("team", ":teamID", "info") { req async throws -> String in
        guard let teamID = req.parameters.get("teamID"), !teamID.isEmpty else {
            throw Abort(.badRequest)
        }
        // College teams live only on ESPN; TheSportsDB has no profile for them, and the
        // bare number behind "ncaaf-57" is some other team's TheSportsDB ID.
        if Leagues.collegeESPNTeamID(teamID) != nil { throw Abort(.notFound) }
        let isDebug = req.application.environment == .development
        let cacheKey: RedisKey = isDebug ? "debug-Team Detail-\(teamID)" : "Team Detail-\(teamID)"
        if let cached = try? await req.application.redis.get(cacheKey, asJSON: TeamDetail.self) {
            return encodeResult(res: cached)
        }
        let detail = await SportsDBNetworking.getTeamDetail(app: req.application, teamID: teamID)
        // Only cache real payloads so a transient upstream miss doesn't pin an empty result.
        if detail.profile != nil || !detail.players.isEmpty {
            try? await req.application.redis.setex(cacheKey, toJSON: detail, expirationInSeconds: 60 * 60 * 24).get()
        }
        return encodeResult(res: detail)
    }

    // Team season stats with league ranks ("3rd in points per game") for the team page.
    // `:teamID` is a TheSportsDB idTeam; `league` (query) is its idLeague, needed because
    // the ESPN ID map shares one "nba" bucket across NBA, WNBA and NCAA teams. 404 for a
    // league without ranks (soccer) or a team ESPN doesn't know. Cached 6h.
    routes.get("team", ":teamID", "season-stats") { req async throws -> String in
        guard let teamID = req.parameters.get("teamID"), !teamID.isEmpty,
              let leagueRaw = req.query[Int.self, at: "league"],
              let league = Leagues(rawValue: leagueRaw) else {
            throw Abort(.badRequest)
        }
        guard !TeamSeasonStats.specs(for: league).isEmpty else { throw Abort(.notFound) }
        let isDebug = req.application.environment == .development
        let cacheKey: RedisKey = isDebug ? "debug-Team Season Stats-\(league.rawValue)-\(teamID)" : "Team Season Stats-\(league.rawValue)-\(teamID)"
        let missKey: RedisKey = RedisKey(cacheKey.rawValue + "-miss")
        if let cached = try? await req.application.redis.get(cacheKey, asJSON: TeamSeasonStats.self) {
            return encodeResult(res: cached)
        }
        if (try? await req.application.redis.exists(missKey).get()) ?? 0 > 0 {
            throw Abort(.notFound)
        }
        switch await TeamSeasonStatsResolver.resolve(app: req.application, teamID: teamID, league: league, isDebug: isDebug) {
        case .stats(let stats):
            try? await req.application.redis.setex(cacheKey, toJSON: stats, expirationInSeconds: 60 * 60 * 6).get()
            return encodeResult(res: stats)
        case .unavailable:
            // Remember the miss briefly so an unmapped team doesn't cost a map load and
            // several ESPN calls on every open.
            _ = try? await req.application.redis.setex(missKey, to: "1", expirationInSeconds: 60 * 60).get()
            throw Abort(.notFound)
        case .failed:
            throw Abort(.badGateway)
        }
    }

    // Per-match soccer detail (lineups, events, shots, momentum, commentary, form,
    // head-to-head) — fetched lazily from ESPN's per-event summary and cached for as
    // long as the match state allows (see SoccerMatchService). 404 when ESPN has
    // nothing for the match, which the client treats as "not available".
    //
    // `league` (ESPN slug), `date` (yyyyMMdd UTC), `home` and `away` let the server
    // find a TheSportsDB-id game on ESPN's scoreboard when the event map doesn't know it.
    routes.get("soccer", "match", ":eventID") { req async throws -> String in
        guard let eventID = req.parameters.get("eventID"), !eventID.isEmpty, eventID.count <= 20 else {
            throw Abort(.badRequest)
        }
        let slug = (try? req.query.get(String.self, at: "league")).flatMap { slug in
            slug.count <= 40 && slug.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" } ? slug : nil
        }
        let lookup = SoccerMatchService.Lookup(
            leagueSlug: slug,
            day: try? req.query.get(Int.self, at: "date"),
            homeName: (try? req.query.get(String.self, at: "home")).map { String($0.prefix(80)) },
            awayName: (try? req.query.get(String.self, at: "away")).map { String($0.prefix(80)) }
        )
        guard let detail = try await SoccerMatchService.detail(req: req, eventID: eventID, lookup: lookup) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: detail)
    }

    // One cricket match's scorecard: batting and bowling per innings, from ESPN's
    // per-event summary (see CricketMatchService). 404 before the toss or when ESPN has
    // nothing for the match.
    routes.get("cricket", "match", ":eventID") { req async throws -> String in
        guard let eventID = req.parameters.get("eventID"), CricketMatchService.isValidEventID(eventID) else {
            throw Abort(.badRequest)
        }
        guard let card = await CricketMatchService.scorecard(app: req.application, eventID: eventID) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: card)
    }

    // One soccer competition's table (with zones and form) plus its top scorers and
    // assisters. 404 for a league that isn't soccer or has none of them.
    routes.get("soccer", "competition", ":leagueID") { req async throws -> String in
        guard let leagueID = req.parameters.get("leagueID").flatMap(Int.init),
              let league = Leagues(rawValue: leagueID),
              SportType(league: league) == .soccer else {
            throw Abort(.badRequest)
        }
        guard let hub = try await SoccerCompetitionService.hub(req: req, league: league) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: hub)
    }

    // A soccer player's bio, season lines, last five matches and next fixture.
    routes.get("soccer", "player", ":athleteID") { req async throws -> String in
        guard let athleteID = req.parameters.get("athleteID"),
              !athleteID.isEmpty, athleteID.count <= 12, athleteID.allSatisfy(\.isNumber) else {
            throw Abort(.badRequest)
        }
        guard let profile = try await SoccerCompetitionService.player(req: req, athleteID: athleteID) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: profile)
    }

    // The same detail under its original World Cup path, for app versions that predate
    // `/soccer/match`. The original keys are unchanged, so those versions decode it as before.
    routes.get("worldcup", "boxscore", ":eventID") { req async throws -> String in
        guard let eventID = req.parameters.get("eventID"), !eventID.isEmpty, eventID.count <= 20 else {
            throw Abort(.badRequest)
        }
        let lookup = SoccerMatchService.Lookup(leagueSlug: Leagues.FIFA_World_Cup.espnSlug)
        guard let detail = try await SoccerMatchService.detail(req: req, eventID: eventID, lookup: lookup) else {
            throw Abort(.notFound)
        }
        return encodeResult(res: detail)
    }

    //MARK: - Poll rankings
    // College polls (AP, Coaches, CFP…). No query: the latest week. `type` + `week`
    // (from the response's `weeks`): an earlier week of the same season.
    routes.get("rankings", ":leagueID") { req async throws -> String in
        guard let leagueID = req.parameters.get("leagueID").flatMap(Int.init),
              let league = Leagues(rawValue: leagueID), league.hasPollRankings else {
            throw Abort(.notFound)
        }
        let isDebug = req.application.environment == .development
        let seasonType = req.query[Int.self, at: "type"]
        let week = req.query[Int.self, at: "week"]
        if let seasonType, let week, (1...3).contains(seasonType), (1...30).contains(week) {
            return try await PollRankingsService.week(league: league, seasonType: seasonType, week: week,
                                                      app: req.application, isDebug: isDebug)
        }
        return try await PollRankingsService.latest(league: league, app: req.application, isDebug: isDebug)
    }

    //MARK: - Playoff bracket
    // NFL playoffs, the College Football Playoff and the men's college basketball
    // tournament (league 100). No query: the current season (a
    // projection until the field is set). `season`: an earlier one, e.g. 2025.
    routes.get("bracket", ":leagueID") { req async throws -> String in
        guard let leagueID = req.parameters.get("leagueID").flatMap(Int.init),
              let league = Leagues(rawValue: leagueID), league.hasPlayoffBracket else {
            throw Abort(.notFound)
        }
        let season = req.query[Int.self, at: "season"]
        if let season, !(2000...2100).contains(season) { throw Abort(.badRequest) }
        let isDebug = req.application.environment == .development
        return try await PlayoffBracketService.bracket(league: league, season: season,
                                                       app: req.application, isDebug: isDebug)
    }

    //MARK: - Standings
    // ESPN is called at most once per league per 10 minutes (cached in Redis, debug-
    // aware key); when ESPN fails the last good copy (kept 24h) is served instead.
    routes.get("standings", ":leagueID") { req async throws -> String in
        guard let leagueIDString = req.parameters.get("leagueID"),
              let leagueID = Int(leagueIDString),
              let league = Leagues(rawValue: leagueID) else {
            throw Abort(.badRequest)
        }
        // Leagues ESPN has no standings path for (cricket, for one) get an empty table,
        // not a 500: the apps ask for every league they show, and each 500 is a Sentry event.
        guard league.espnSlug != nil else {
            return encodeResult(res: Standing.empty(league))
        }
        let isDebug = req.application.environment == .development
        return try await UpstreamCache.value(
            kv: req.kv,
            key: (isDebug ? "debug-" : "") + "Standings Cache-\(leagueID)",
            freshFor: 10 * 60,
            keepFor: 24 * 3600,
            logger: req.logger
        ) {
            let standingsResponse = try await ESPNNetworking.getStandings(req: req.client, DecodeType: StandingsResponse.self, league: league)
            return encodeResult(res: Standing(id: league, standings: standingsResponse))
        }
    }

    //MARK: - Standings History
    // The iOS standings view still calls this, but `StandingsSnapshotJob` is disabled in
    // configure.swift, so nothing writes snapshots and the answer is normally `[]`. Kept
    // correct and cheap: one MGET for the whole window instead of up to 90 sequential GETs.
    routes.get("standings", ":leagueID", "history") { req async throws -> String in
        guard let leagueIDString = req.parameters.get("leagueID"),
              let leagueID = Int(leagueIDString),
              let _ = Leagues(rawValue: leagueID) else {
            throw Abort(.badRequest)
        }
        let days = min(max((try? req.query.get(Int.self, at: "days")) ?? 30, 1), 90)
        let isDebug = req.application.environment == .development

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        let today = Date()
        let keys: [String] = (0..<days).compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (isDebug ? "debug-" : "") + "Standings-\(leagueID)-\(formatter.string(from: date))"
        }

        let raws = (try? await req.kv.mget(keys)) ?? []
        var snapshots: [StandingsSnapshot] = raws.compactMap { raw in
            guard let data = raw?.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(StandingsSnapshot.self, from: data)
        }
        guard !snapshots.isEmpty else { return "[]" }
        snapshots.sort { $0.date < $1.date }
        return encodeResult(res: snapshots)
    }

    //MARK: - Team Stats
    // Same ESPN standings call as /standings, reshaped; cached the same way.
    routes.get("stats", ":leagueID", "teams") { req async throws -> String in
        guard let leagueIDString = req.parameters.get("leagueID"),
              let leagueID = Int(leagueIDString),
              let league = Leagues(rawValue: leagueID) else {
            throw Abort(.badRequest)
        }
        let isDebug = req.application.environment == .development
        return try await UpstreamCache.value(
            kv: req.kv,
            key: (isDebug ? "debug-" : "") + "Team Stats Cache-\(leagueID)",
            freshFor: 10 * 60,
            keepFor: 24 * 3600,
            logger: req.logger
        ) {
            let standingsResponse = try await ESPNNetworking.getStandings(
                req: req.client,
                DecodeType: StandingsResponse.self,
                league: league
            )

            // Reshape standings entries into team stat objects
            var teamStats: [[String: Any]] = []
            if let children = standingsResponse.children {
                for child in children {
                    guard let entries = child.standings?.entries else { continue }
                    for entry in entries {
                        var statDict: [String: String] = [:]
                        for stat in entry.stats ?? [] {
                            if let name = stat.name, let value = stat.displayValue {
                                statDict[name] = value
                            }
                        }
                        let teamObj: [String: Any] = [
                            "teamName": entry.team?.displayName ?? "Unknown",
                            "teamAbbreviation": entry.team?.abbreviation ?? "",
                            "teamColor": entry.team?.color ?? "",
                            "teamLogo": entry.team?.logos?.first?.href ?? "",
                            "division": child.name ?? "",
                            "stats": statDict
                        ]
                        teamStats.append(teamObj)
                    }
                }
            }

            let data = try JSONSerialization.data(withJSONObject: teamStats)
            return String(data: data, encoding: .utf8) ?? "[]"
        }
    }

    //MARK: - Player Stats (Stat Leaders)
    routes.get("stats", ":leagueID", "players") { req async throws -> String in
        guard let leagueIDString = req.parameters.get("leagueID"),
              let leagueID = Int(leagueIDString),
              let league = Leagues(rawValue: leagueID) else {
            throw Abort(.badRequest)
        }

        let isDebug = req.application.environment == .development
        let cacheKey = (isDebug ? "debug-" : "") + "PlayerStats-\(leagueID)"

        // Check Redis cache first (24h TTL)
        if let cached = try? await req.application.redis.get(RedisKey(cacheKey), as: String.self).get() {
            return cached
        }

        let leadersResponse = try await ESPNNetworking.getLeaders(
            req: req.client,
            DecodeType: LeadersResponse.self,
            league: league
        )

        var categories: [[String: Any]] = []
        for category in leadersResponse.leaders ?? [] {
            var entries: [[String: Any]] = []
            for leader in category.leaders ?? [] {
                var entry: [String: Any] = [
                    "value": leader.displayValue ?? ""
                ]
                if let athlete = leader.athlete {
                    entry["playerName"] = athlete.displayName ?? ""
                    entry["shortName"] = athlete.shortName ?? ""
                    entry["headshot"] = athlete.headshot?.href ?? ""
                    entry["position"] = athlete.position?.abbreviation ?? ""
                }
                if let team = leader.team {
                    entry["teamName"] = team.displayName ?? ""
                    entry["teamAbbreviation"] = team.abbreviation ?? ""
                    entry["teamColor"] = team.color ?? ""
                    entry["teamLogo"] = team.logos?.first?.href ?? ""
                }
                entries.append(entry)
            }
            categories.append([
                "name": category.name ?? "",
                "displayName": category.displayName ?? "",
                "abbreviation": category.abbreviation ?? "",
                "leaders": entries
            ])
        }

        let data = try JSONSerialization.data(withJSONObject: categories)
        let result = String(data: data, encoding: .utf8) ?? "[]"

        // Cache for 24 hours
        try? await req.application.redis.setex(RedisKey(cacheKey), to: result, expirationInSeconds: 60 * 60 * 24)

        return result
    }

    //MARK: - Push-to-Start Registration (install-ID keyed)
    //
    // One Redis record per install. APNS token rotation just overwrites the
    // install's record — no orphan keys can shadow the new token. Per the
    // historical bug: previously each `PushToStart-{token}` and
    // `PushToStartEvents-{token}` could outlive a rotated token for 24h and
    // both the old and new tokens would receive push-to-start for the same
    // game, spawning two Live Activities on the device.
    writeRoutes.post("pushToStart", "register") { req async throws -> HTTPStatus in
        let registration = try req.content.decode(PushToStartRegistration.self)
        let environment = resolveAPNSEnvironment(from: req)
        let isSandbox = environment == .sandbox
        let installID = resolveInstallID(from: req, fallbackToken: registration.token)

        let install = PushToStartInstall(
            installID: installID,
            token: registration.token,
            favorites: registration.favorites,
            eventIDs: registration.eventIDs ?? [],
            environment: environment,
            college: registration.college,
            collegeByID: registration.collegeByID
        )

        // If this install previously held a different token, drop the reverse
        // index pointing at it so a stale-token cleanup later won't blow away
        // the live install.
        let installKey = RedisEndpoint.pushToStartByInstall(installID).getValue(isDebug: isSandbox).rawValue
        if let existing = try? await req.kv.getJSON(installKey, as: PushToStartInstall.self),
           existing.token != registration.token {
            let staleIndex = RedisEndpoint.pushToStartTokenIndex(existing.token).getValue(isDebug: isSandbox).rawValue
            _ = try? await req.kv.delete([staleIndex])
            // Same install, new token → ActivityKit rotated the push-to-start token.
            // Surface it so we can watch rotation frequency (it determines how often
            // a long-TTL registration would otherwise go stale before a refresh).
            req.logger.info("Push-to-start token rotated for install \(installID.prefix(8))... [\(environment.rawValue)] (\(existing.token.prefix(8))... → \(registration.token.prefix(8))...)")
            await req.telemetry.warning("pushtostart.token_rotated", [
                "install": String(installID.prefix(8)),
                "env": environment.rawValue,
            ])
        }

        let indexKey = RedisEndpoint.pushToStartTokenIndex(registration.token).getValue(isDebug: isSandbox).rawValue
        do {
            try await req.kv.setJSON(installKey, value: install, ttl: PushToStartInstall.registrationTTL)
            try await req.kv.setString(indexKey, value: installID, ttl: PushToStartInstall.registrationTTL)
        } catch {
            // Capture before rethrowing: a failed persist here means the device
            // can never receive a push-to-start, and it used to vanish silently.
            await req.telemetry.error("pushtostart.register.failed", [
                "install": String(installID.prefix(8)),
                "env": environment.rawValue,
                "error": "\(error)",
            ])
            throw error
        }

        req.logger.info("Registered push-to-start install \(installID.prefix(8))... [\(environment.rawValue)] favorites=\(registration.favorites.count) eventIDs=\(install.eventIDs.count)")
        await req.telemetry.info("pushtostart.registered", [
            "install": String(installID.prefix(8)),
            "env": environment.rawValue,
            "favorites": "\(registration.favorites.count)",
            "events": "\(install.eventIDs.count)",
        ])

        // Push-to-start is otherwise transition-only: the scheduled job fires when a
        // game flips to "in". A user who follows a match that is ALREADY live (or
        // taps "Follow World Cup" mid-match) would get nothing until the next
        // kickoff. Kick off Live Activities for any followed games that are live
        // right now. Deduped against the transition path via the shared
        // SentPushToStart-{token}-{eventID} claim, so this never double-fires.
        if req.application.storage[APNSConfiguredKey.self] == true {
            let serverIsDebug = req.application.environment == .development
            let liveKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: serverIsDebug).rawValue
            if let liveScore = try? await req.kv.getJSON(liveKey, as: LiveScore.self) {
                await ESPNFetchJob.sendStartsForAlreadyLiveGames(
                    install: install,
                    liveGames: ESPNFetchJob.collectAllGamesFromLiveScore(liveScore),
                    environment: environment,
                    kv: req.kv,
                    apns: req.application.apnsSending,
                    clock: req.application.appClock,
                    isDebug: serverIsDebug,
                    logger: req.logger,
                    metrics: req.application.pushMetrics,
                    telemetry: req.application.telemetry
                )
            }
        }
        return .ok
    }

    // Counterpart to the POST: drops the install's record plus its reverse
    // index and any lingering per-event SentPushToStart markers.
    writeRoutes.delete("pushToStart", "register") { req async throws -> HTTPStatus in
        let body = try req.content.decode(DeregisterRequest.self)
        let environment = resolveAPNSEnvironment(from: req)
        let isSandbox = environment == .sandbox
        let installID = resolveInstallID(from: req, fallbackToken: body.token)

        let installKey = RedisEndpoint.pushToStartByInstall(installID).getValue(isDebug: isSandbox).rawValue
        let indexKey = RedisEndpoint.pushToStartTokenIndex(body.token).getValue(isDebug: isSandbox).rawValue
        var keysToDelete = [installKey, indexKey]
        // SentPushToStart-{token}-{eventID} markers are per-event; scan to find them all.
        let sentPattern = (isSandbox ? "debug-SentPushToStart-" : "SentPushToStart-") + body.token + "-*"
        let sentKeys = (try? await req.kv.scanKeys(matching: sentPattern)) ?? []
        keysToDelete.append(contentsOf: sentKeys)
        let deleted = (try? await req.kv.delete(keysToDelete)) ?? 0
        req.logger.info("Deregistered push-to-start install \(installID.prefix(8))... [\(environment.rawValue)] — removed \(deleted) keys (\(sentKeys.count) sent-markers)")
        return .ok
    }

    //MARK: - Watch snapshot (one slim request per watch refresh; see WatchSnapshot.swift)
    registerWatchRoutes(on: routes)

    //MARK: - Widget Schedule (lightweight combined endpoint)
    routes.get("widget", "schedule") { req async throws -> String in
        let sportsParam = (try? req.query.get(String.self, at: "sports")) ?? ""
        let limit = (try? req.query.get(Int.self, at: "limit")) ?? 6
        let favoritesParam = (try? req.query.get(String.self, at: "favorites")) ?? ""

        let requestedSports = Set(sportsParam.split(separator: ",").map(String.init))
        let favoriteTeams = Set(favoritesParam.split(separator: ",").map(String.init))

        // Load full schedule from Redis
        guard let schedule = try await req.kv.getJSON(
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: req.application.environment == .development).rawValue,
            as: LiveScore.self
        ) else {
            throw NetworkError.invalidData
        }

        // Collect events from requested sports
        let sportEvents: [(String, LiveEvent?)] = [
            ("basketball", schedule.nba),
            ("soccer", schedule.soccer),
            ("hockey", schedule.nhl),
            ("mlb", schedule.mlb),
            ("nfl", schedule.nfl),
            ("golf", schedule.golf),
            ("tennis", schedule.tennis),
            ("racing", schedule.racing),
            // Opt-in (`cricket=1`) like college football: see `WidgetCollegeFilter`.
            ("cricket", schedule.cricket),
        ]

        var allGames: [Game] = []
        for (sportName, liveEvent) in sportEvents {
            guard requestedSports.isEmpty || requestedSports.contains(sportName) else { continue }
            if let events = liveEvent?.events {
                allGames.append(contentsOf: events)
            }
        }
        // College football rides in the football bucket, so `sports=nfl` would hand it to
        // widgets and watches that predate it. It's opt-in — see `WidgetCollegeFilter`.
        let college = WidgetCollegeFilter(query: req.query)
        allGames = allGames.filter { college.admits($0, favorites: favoriteTeams) }

        // Filter to upcoming games only
        let now = Calendar.current.startOfDay(for: Date())
        allGames = allGames.filter { ($0.isoDate ?? .distantPast) >= now }

        // Sort: favorites first, then by date
        allGames.sort { g1, g2 in
            let g1Fav = favoriteTeams.contains(g1.strHomeTeam) || favoriteTeams.contains(g1.strAwayTeam)
            let g2Fav = favoriteTeams.contains(g2.strHomeTeam) || favoriteTeams.contains(g2.strAwayTeam)
            if g1Fav && !g2Fav { return true }
            if !g1Fav && g2Fav { return false }
            return (g1.isoDate ?? .distantFuture) < (g2.isoDate ?? .distantFuture)
        }

        // Trim to limit
        let trimmed = Array(allGames.prefix(limit))

        // Strip heavy fields — keep only what the widget needs
        let strippedGames = trimmed.map { game -> Game in
            // Golf gets more leaderboard entries for the dedicated leaderboard widget
            let leaderboardLimit = (game.sportType == .golf) ? 8 : 3
            let strippedLeaderboard = game.leaderboardEntries?.prefix(leaderboardLimit).map { entry in
                LeaderboardEntry(
                    name: entry.name,
                    score: entry.score,
                    position: entry.position,
                    headshot: nil,
                    thruHole: entry.thruHole,
                    rounds: [],
                    constructor: entry.constructor,
                    gap: entry.gap,
                    isCut: entry.isCut,
                    movement: entry.movement,
                    teeTime: entry.teeTime,
                    today: entry.today,
                    teeTimeDate: entry.teeTimeDate
                )
            }

            // Trim lastPlay to top 3 lines (for legacy leaderboard parsing)
            let trimmedLastPlay: String? = game.lastPlay.flatMap { lp in
                let lines = lp.split(separator: "\n", omittingEmptySubsequences: false)
                return lines.isEmpty ? nil : lines.prefix(3).joined(separator: "\n")
            }

            return Game(
                idEvent: game.idEvent,
                idLeague: game.idLeague,
                idHomeTeam: game.idHomeTeam,
                idAwayTeam: game.idAwayTeam,
                strHomeTeam: game.strHomeTeam,
                strAwayTeam: game.strAwayTeam,
                // Cricket teams aren't in `/teams` (ESPN-only, namespaced IDs), so their
                // badges ride on the game itself.
                strHomeTeamBadge: game.isCricket ? game.strHomeTeamBadge : nil,
                strAwayTeamBadge: game.isCricket ? game.strAwayTeamBadge : nil,
                intHomeScore: game.intHomeScore,
                intAwayScore: game.intAwayScore,
                strStatus: game.strStatus,
                strProgress: game.strProgress,
                strTimestamp: game.strTimestamp,
                lastPlay: trimmedLastPlay,
                homeLinescores: game.homeLinescores,
                awayLinescores: game.awayLinescores,
                isCompleted: game.isCompleted,
                isoDate: game.isoDate,
                leaderboardEntries: strippedLeaderboard.map(Array.init),
                sessions: game.sessions,
                venueName: game.venueName,
                // Team colours: two short hex strings the watch complications tint with.
                homeTeamColor: game.homeTeamColor,
                awayTeamColor: game.awayTeamColor,
                homeRecord: game.homeRecord,
                awayRecord: game.awayRecord,
                circuitInfo: game.circuitInfo,
                legDisplay: game.legDisplay,
                aggregateScore: game.aggregateScore,
                homeSeed: game.homeSeed,
                awaySeed: game.awaySeed,
                homeConference: game.homeConference,
                awayConference: game.awayConference,
                playoff: game.playoff,
                // A multi-day Test's last day.
                endDate: game.isCricket ? game.endDate : nil,
                season: game.season, seasonPhase: game.seasonPhase,
                sportsDBRound: game.sportsDBRound,
                situation: game.situation, excitement: game.excitement,
                scoreboardExtras: game.scoreboardExtras?.withoutHeavyDetail,
                homeAbbreviation: game.homeAbbreviation, awayAbbreviation: game.awayAbbreviation,
                timeTBD: game.timeTBD
            )
        }

        // Only include teams referenced by returned games
        let teamIDs = Set(strippedGames.flatMap { [$0.idHomeTeam, $0.idAwayTeam].compactMap { $0 } })
        let allTeams = try await req.kv.getJSON(
            RedisEndpoint.teams.getValue(isDebug: req.application.environment == .development).rawValue,
            as: [Team].self
        ) ?? []
        let relevantTeams = allTeams.filter { teamIDs.contains($0.idTeam ?? "") }

        let response = WidgetScheduleResponse(games: strippedGames, teams: relevantTeams)
        return encodeResult(res: response)
    }
}

/// College football on a flat `[Game]` endpoint. Clients that predate it get none:
/// they read the football bucket with no league filter, and some force-unwrap the league.
///
/// - `cfb=1` — include college games, filtered by `cfbSel`: a `CollegeFootballSelection`
///   raw value such as `top25,sec,big12`. Missing, or naming nothing we recognise, means
///   the default (Top 25); present but empty (`cfbSel=`) means followed teams only.
///   A game whose home or away team name is in `favorites` always passes.
/// - `nfl=0` — drop NFL games (college on, NFL off: the client still asks for `sports=nfl`).
/// - `motorsport=1` — include racing series other than F1 (NASCAR, …). Clients that predate
///   them render every racing game as an F1 weekend.
/// - `cricket=1` — include cricket. Clients that predate it have no `SportType.cricket`
///   and can crash on an unknown league in a flat list.
struct WidgetCollegeFilter {
    var includeCollege = false
    var selection: CollegeFootballSelection = .default
    var includeNFL = true
    var includeMotorsport = false
    var includeCricket = false

    init(includeCollege: Bool = false, selection: CollegeFootballSelection = .default, includeNFL: Bool = true,
         includeMotorsport: Bool = false, includeCricket: Bool = false) {
        self.includeCollege = includeCollege
        self.selection = selection
        self.includeNFL = includeNFL
        self.includeMotorsport = includeMotorsport
        self.includeCricket = includeCricket
    }

    init(query: URLQueryContainer) {
        includeCollege = (try? query.get(String.self, at: "cfb")) == "1"
        selection = Self.selection(from: try? query.get(String.self, at: "cfbSel"))
        includeNFL = (try? query.get(String.self, at: "nfl")) != "0"
        includeMotorsport = (try? query.get(String.self, at: "motorsport")) == "1"
        includeCricket = (try? query.get(String.self, at: "cricket")) == "1"
    }

    static func selection(from raw: String?) -> CollegeFootballSelection {
        guard let raw else { return .default }
        if raw.isEmpty { return .followedOnly }
        let parsed = CollegeFootballSelection(rawValue: raw) ?? .default
        return parsed.isFollowedOnly ? .default : parsed
    }

    /// The same opt-ins with every FBS game — for responses cached per variant, which
    /// must not multiply by the user's selection.
    func browsingAllFBS() -> WidgetCollegeFilter {
        WidgetCollegeFilter(includeCollege: includeCollege, selection: .allFBS, includeNFL: includeNFL,
                            includeMotorsport: includeMotorsport, includeCricket: includeCricket)
    }

    /// Stable cache-key fragment for the response variant this filter produces.
    var variantKey: String {
        "cfb=\(includeCollege):\(selection.rawValue):nfl=\(includeNFL):motorsport=\(includeMotorsport):cricket=\(includeCricket)"
    }

    func admits(_ game: Game, favorites: Set<String>) -> Bool {
        if game.isCricket { return includeCricket }
        if game.isMotorsportSeries { return includeMotorsport }
        if game.isCollegeFootball {
            guard includeCollege else { return false }
            let isFavorite = favorites.contains(game.strHomeTeam) || favorites.contains(game.strAwayTeam)
            return selection.admits(game, isFavorite: isFavorite)
        }
        if !includeNFL, game.idLeague == "\(Leagues.nfl.rawValue)" { return false }
        return true
    }
}

/// Lightweight response for the widget schedule endpoint
struct WidgetScheduleResponse: Codable {
    let games: [Game]
    let teams: [Team]
}

/// Whether ESPN's cricket score panel still serves `dateInt` (yyyyMMdd): future days and
/// roughly the last month.
func cricketPanelServes(_ dateInt: Int, now: Date = Date()) -> Bool {
    let fmt = DateFormatter()
    fmt.dateFormat = "yyyyMMdd"
    fmt.timeZone = TimeZone(secondsFromGMT: 0)
    fmt.locale = Locale(identifier: "en_US_POSIX")
    let earliest = Int(fmt.string(from: now.addingTimeInterval(-30 * 86_400))) ?? 0
    return dateInt >= earliest
}

func encodeResult(res: some Codable) -> String {
    let encoder = JSONEncoder()
    guard let resultString = try? encoder.encode(res) else { return "" }
    return String(data: resultString, encoding: .utf8) ?? ""
}

/// Fetches every ESPN league's scoreboard for one day (YYYYMMDD as Int) and
/// merges them into a single LiveScore grouped by sport. Mirrors the per-league
/// fetch used by `ESPNScheduleWindowJob`, but for an arbitrary date and with all
/// leagues folded into their sport's `LiveEvent`. Failures per league are
/// swallowed so one bad league doesn't sink the whole day.
/// Builds a day's multi-sport schedule from ESPN, and reports how many league fetches
/// FAILED. The caller needs that count to tell "this day genuinely has no games" (safe to
/// cache) apart from "the upstream calls failed" (must not be cached) — an empty result
/// alone cannot distinguish them, and guessing either way is harmful: caching a failure
/// pins an outage for 24h, while never caching a legitimately-empty day turns every repeat
/// request into a 30-league fan-out.
func buildESPNScheduleForDate(dateInt: Int, client: some Client) async -> (schedule: LiveScore, failures: Int) {
    let targets = Leagues.allCases.filter { $0.espnSlug != nil }
    var bySport: [SportType: [Game]] = [:]
    var failures = 0
    let maxConcurrent = 6

    await withTaskGroup(of: (Leagues, Scoreboard?).self) { group in
        var iterator = targets.makeIterator()
        func addNext() {
            guard let league = iterator.next() else { return }
            group.addTask {
                let sb = try? await Integrator.getESPNScoreboard(for: league, client, dates: dateInt)
                return (league, sb)
            }
        }
        for _ in 0..<maxConcurrent { addNext() }
        while let (league, scoreboard) = await group.next() {
            if let scoreboard, let event = LiveEvent(events: scoreboard, league: league) {
                bySport[SportType(league: league), default: []].append(contentsOf: event.events)
            } else if scoreboard == nil {
                failures += 1
            }
            addNext()
        }
    }

    // Cricket: one ESPN score panel for the day covers every competition. Rides under its
    // own `cricket` key, which app versions that predate cricket ignore. ESPN only serves
    // about a month of past cricket days (older ones 502 for good), so those aren't asked.
    if cricketPanelServes(dateInt) {
        do {
            let games = try await ESPNNetworking.getCricketScorePanel(req: client, dates: dateInt).games()
            if !games.isEmpty { bySport[.cricket] = games }
        } catch {
            failures += 1
        }
    }

    func merged(_ sport: SportType) -> LiveEvent? {
        guard let games = bySport[sport], !games.isEmpty else { return nil }
        return LiveEvent(events: games)
    }

    return (LiveScore(
        nba: merged(.basketball),
        mlb: merged(.mlb),
        soccer: merged(.soccer),
        nfl: merged(.nfl),
        nhl: merged(.hockey),
        golf: merged(.golf),
        tennis: merged(.tennis),
        racing: merged(.racing),
        cricket: merged(.cricket)
    ), failures)
}
