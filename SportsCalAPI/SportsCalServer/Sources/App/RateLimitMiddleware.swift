import Vapor
import Redis
@preconcurrency import RediStack
import Crypto

/// Fixed-window rate limit backed by Redis INCR + EXPIRE. Keys on the per-device
/// `X-Install-ID` when present, else the client IP (honoring X-Forwarded-For
/// since we sit behind Caddy). Fail-open on Redis errors — a Redis blip should
/// not take the API offline.
///
/// History / why it's shaped this way: identity used to key on the hashed
/// `X-API-Key`, but every install ships the SAME shared app key, so that
/// collapsed the entire user base into one bucket — the write limit of 20/60s
/// applied globally, and once that bucket lost its TTL the counter climbed
/// forever and silently 429'd every write (registration, live-activity) for
/// weeks. Two guards now prevent a recurrence: (1) per-device identity, and
/// (2) `EXPIRE … NX` on every hit so a counter can never get stuck without a TTL.
///
/// Bypass hardening: because identity is a CLIENT-SUPPLIED header, an attacker
/// can send a fresh random `X-Install-ID` per request and land every request in
/// its own bucket, defeating the per-install limit entirely. To close that
/// without reintroducing the global-bucket regression, we ALSO enforce a
/// separate, much-more-generous per-IP ceiling (`ipCeiling`). Legit users keyed
/// to one install ID never approach it; users behind carrier-grade NAT share
/// only the generous ceiling; a single host cycling install IDs hits it fast.
struct RateLimitMiddleware: AsyncMiddleware {
    let limit: Int
    let windowSeconds: Int
    let keyPrefix: String
    /// Optional per-IP request ceiling per window, enforced IN ADDITION to the
    /// per-install `limit`. Set well above `limit` (it's an abuse backstop, not
    /// the primary limit) so shared-NAT users aren't caught. Nil disables it.
    let ipCeiling: Int?

    init(limit: Int, windowSeconds: Int, keyPrefix: String, ipCeiling: Int? = nil) {
        self.limit = limit
        self.windowSeconds = windowSeconds
        self.keyPrefix = keyPrefix
        self.ipCeiling = ipCeiling
    }

    func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
        let identity = Self.identity(for: request)

        // Primary per-identity bucket (per-install when an X-Install-ID is sent).
        if let rejection = try await checkBucket(
            "\(keyPrefix):\(identity)", limit: limit, identity: identity, request: request
        ) { throw rejection }

        // Per-IP ceiling. Only meaningful when identity is install-based; when it
        // already IS the IP the primary bucket covers it, so skip the double count.
        if let ipCeiling, identity.hasPrefix("id:") {
            let ip = Self.clientIP(for: request)
            if let rejection = try await checkBucket(
                "\(keyPrefix):ipcap:\(ip)", limit: ipCeiling, identity: "ip:\(ip)", request: request
            ) { throw rejection }
        }

        return try await next.respond(to: request)
    }

    /// Increments `bucket`, arms its TTL, and returns an Abort to throw if the
    /// count exceeds `limit`. Returns nil when under the limit. Fails OPEN (nil)
    /// on Redis errors — a Redis blip should not take the API offline.
    private func checkBucket(_ bucket: String, limit: Int, identity: String, request: Request) async throws -> Abort? {
        let count: Int
        do {
            count = try await request.redis.increment(RedisKey(bucket)).get()
            // Arm the window on every hit, not just when count == 1: `EXPIRE … NX`
            // is a no-op when a TTL already exists, but it self-heals any key that
            // somehow lost its expiry — the failure mode that bricked all writes.
            // Requires Redis 7+ for the NX flag.
            _ = try? await request.redis.send(command: "EXPIRE", with: [
                bucket.convertedToRESPValue(),
                Int64(windowSeconds).convertedToRESPValue(),
                "NX".convertedToRESPValue()
            ]).get()
        } catch {
            request.logger.warning("Rate limit Redis error, failing open", metadata: ["error": "\(error)"])
            return nil
        }

        guard count > limit else { return nil }
        // Throw (via caller) rather than return a bare Response: a returned 429
        // never reaches ErrorMiddleware, so it logs nothing — which is precisely
        // how the global-write-bucket regression went unnoticed. Recording a
        // counter here makes a future spike alertable.
        let route = Self.routeLabel(for: request)
        let bucketName = bucket.hasPrefix("\(keyPrefix):ipcap:") ? "\(keyPrefix):ipcap" : keyPrefix
        await request.telemetry.warning("ratelimit.rejected", [
            "bucket": bucketName,
            "identity": identity,
            "route": route,
            "count": "\(count)",
            "limit": "\(limit)",
        ])
        // The log line above dies with the container on every deploy, and the
        // telemetry counter is only a daily total. Persist WHO was rejected so a
        // spike can be attributed after the fact (see `RateLimitOffenders`).
        await RateLimitOffenders.record(
            bucket: bucketName,
            identity: identity,
            route: route,
            day: TelemetryKeys.epochDay(request.appClock.now),
            redis: request.redis
        )
        return Abort(.tooManyRequests, headers: [
            "Retry-After": "\(windowSeconds)",
            "X-RateLimit-Limit": "\(limit)",
        ])
    }

    /// Per-device first. `X-Install-ID` is a stable per-install identifier the
    /// client sends on every write endpoint; the shared `X-API-Key` is
    /// deliberately NOT used as identity (it's identical across all installs).
    /// Falls back to the forwarded client IP, then the socket peer.
    static func identity(for request: Request) -> String {
        if let install = request.headers.first(name: "X-Install-ID"), !install.isEmpty {
            return "id:\(install)"
        }
        return "ip:\(clientIP(for: request))"
    }

    /// The matched route pattern (`/v2025/live/:id`), not the concrete URL, so
    /// offender rows group by endpoint. Route middleware runs after routing, so
    /// `request.route` is normally set; fall back to the raw path.
    static func routeLabel(for request: Request) -> String {
        if let route = request.route {
            return "\(route.method.rawValue) /" + route.path.map(\.description).joined(separator: "/")
        }
        return "\(request.method.rawValue) \(request.url.path)"
    }

    /// Best-effort client IP. Trusts `X-Forwarded-For`'s first hop because the
    /// app sits behind Caddy, which overwrites it — the origin must NOT be
    /// directly reachable, or XFF becomes spoofable and the ceiling evadable.
    static func clientIP(for request: Request) -> String {
        if let forwarded = request.headers.first(name: "X-Forwarded-For") {
            let first = forwarded.split(separator: ",").first.map {
                $0.trimmingCharacters(in: .whitespaces)
            } ?? forwarded
            if !first.isEmpty { return first }
        }
        return request.remoteAddress?.ipAddress ?? "unknown"
    }
}

/// Persisted, per-day "who got rate limited" leaderboard. One sorted set per UTC
/// epoch day, `ratelimit:offenders:{day}`, member `bucket|identity|route`, score =
/// rejections. Kept outside the `telemetry:` prefix because the admin counter
/// scan MGETs everything under it as strings.
///
/// Privacy: install IDs are random per-install UUIDs and are kept as-is so they
/// can be matched against registrations. IPs are truncated to their network
/// (/24 for IPv4, /48 for IPv6) — enough to spot a bot network or carrier NAT,
/// not enough to identify a person.
///
/// Bounded: the set is trimmed to the top `maxMembers` after every write, so a
/// client cycling install IDs can't grow it without limit, and it expires after
/// 30 days. Best-effort — every Redis error is swallowed.
enum RateLimitOffenders {
    static let maxMembers = 500
    static let retention: Int64 = 60 * 60 * 24 * 30

    static func key(day: Int) -> String { "ratelimit:offenders:\(day)" }

    static func member(bucket: String, identity: String, route: String) -> String {
        "\(bucket)|\(redact(identity))|\(route)"
    }

    /// `ip:1.2.3.4` → `ip:1.2.3.0/24`; `ip:2001:db8:1:2::5` → `ip:2001:db8:1::/48`.
    /// Install identities pass through unchanged.
    static func redact(_ identity: String) -> String {
        guard identity.hasPrefix("ip:") else { return identity }
        let ip = String(identity.dropFirst(3))
        if ip.contains(":") {
            // Groups before any "::" are literal; keep at most the first three.
            let head = ip.components(separatedBy: "::").first ?? ""
            let groups = head.split(separator: ":").prefix(3)
            return "ip:" + groups.joined(separator: ":") + "::/48"
        }
        let octets = ip.split(separator: ".")
        guard octets.count == 4 else { return "ip:unknown" }
        return "ip:\(octets[0]).\(octets[1]).\(octets[2]).0/24"
    }

    static func record(bucket: String, identity: String, route: String, day: Int, redis: any RedisClient) async {
        let key = RedisKey(key(day: day))
        let member = member(bucket: bucket, identity: identity, route: route)
        _ = try? await redis.send(command: "ZINCRBY", with: [
            key.convertedToRESPValue(), 1.convertedToRESPValue(), member.convertedToRESPValue(),
        ]).get()
        _ = try? await redis.send(command: "EXPIRE", with: [
            key.convertedToRESPValue(), retention.convertedToRESPValue(), "NX".convertedToRESPValue(),
        ]).get()
        // Keep only the top `maxMembers` (ranks are ascending by score).
        _ = try? await redis.send(command: "ZREMRANGEBYRANK", with: [
            key.convertedToRESPValue(), 0.convertedToRESPValue(), (-(maxMembers + 1)).convertedToRESPValue(),
        ]).get()
    }

    struct Offender: Content, Equatable {
        var bucket: String
        var identity: String
        var route: String
        var rejections: Int
    }

    /// Top `limit` offenders for `day`, most rejections first.
    static func top(day: Int, limit: Int, redis: any RedisClient) async -> [Offender] {
        guard let reply = try? await redis.send(command: "ZREVRANGE", with: [
            key(day: day).convertedToRESPValue(), 0.convertedToRESPValue(),
            (limit - 1).convertedToRESPValue(), "WITHSCORES".convertedToRESPValue(),
        ]).get(), let items = reply.array else { return [] }
        var rows: [Offender] = []
        var index = 0
        while index + 1 < items.count {
            defer { index += 2 }
            guard let member = items[index].string,
                  let score = items[index + 1].string.flatMap(Double.init) else { continue }
            let parts = member.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            rows.append(Offender(bucket: parts[0], identity: parts[1], route: parts[2], rejections: Int(score)))
        }
        return rows
    }
}
