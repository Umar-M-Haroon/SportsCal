@testable import App
import XCTVapor

/// Rate-limit offenders are persisted so a rejection spike can be attributed
/// after the container (and its logs) is replaced by a deploy.
final class RateLimitOffendersTests: XCTestCase {
    func testInstallIdentityIsKeptVerbatim() {
        XCTAssertEqual(RateLimitOffenders.redact("id:ABC-123"), "id:ABC-123")
    }

    func testIPv4IsTruncatedToSlash24() {
        XCTAssertEqual(RateLimitOffenders.redact("ip:203.0.113.77"), "ip:203.0.113.0/24")
    }

    func testIPv6IsTruncatedToSlash48() {
        XCTAssertEqual(RateLimitOffenders.redact("ip:2001:db8:abcd:12::5"), "ip:2001:db8:abcd::/48")
        XCTAssertEqual(RateLimitOffenders.redact("ip:2001:db8::1"), "ip:2001:db8::/48")
    }

    func testMalformedIPDoesNotLeak() {
        XCTAssertEqual(RateLimitOffenders.redact("ip:unknown"), "ip:unknown")
        XCTAssertEqual(RateLimitOffenders.redact("ip:not.an.ip"), "ip:unknown")
    }

    func testMemberShapeAndKey() {
        XCTAssertEqual(
            RateLimitOffenders.member(bucket: "rl:write", identity: "ip:198.51.100.9", route: "POST /v2025/register"),
            "rl:write|ip:198.51.100.0/24|POST /v2025/register"
        )
        XCTAssertEqual(RateLimitOffenders.key(day: 20793), "ratelimit:offenders:20793")
    }
}
