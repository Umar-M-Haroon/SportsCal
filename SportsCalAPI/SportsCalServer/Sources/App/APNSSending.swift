import Foundation
import Vapor
import APNSCore
import VaporAPNS
import SportsCalModel

/// Alert content attached to a Live Activity update so iOS surfaces a banner +
/// plays the notification sound/haptic — i.e. the phone vibrates on the lock
/// screen when a goal is scored. A plain (non-alerting) update only redraws the
/// activity silently.
struct LiveActivityAlert: Sendable, Equatable {
    let title: String
    let body: String
}

/// Recorded metadata for a push send attempt. Tests use this to assert that the
/// right payload went to the right device token without touching real APNS.
struct APNSSendResult: Sendable {
    enum Kind: Sendable { case update, end, start, alert }
    let kind: Kind
    let deviceToken: String
    let appID: String
    let timestamp: Int
    let topic: String?
}

/// Structured error type surfaced through the seam so tests can simulate specific
/// APNS failure modes without constructing a real `APNSError`. Production code
/// only branches on `isUnregistered` / `isBadDeviceToken` today, so that's all we
/// expose for now; extend as new branches get added.
struct APNSSendError: Error, Sendable, Equatable {
    enum Reason: String, Sendable, Equatable {
        case unregistered
        case badDeviceToken
        case tooManyRequests
        case payloadTooLarge
        case internalServerError
        case tokenAuthFailure
        case other
    }
    let reason: Reason
    let underlying: String?

    var isUnregistered: Bool { reason == .unregistered }
    var isBadDeviceToken: Bool { reason == .badDeviceToken }
    /// Either `.unregistered` or `.badDeviceToken` — both are terminal signals
    /// that the token is permanently dead and should be cleaned up from storage.
    var isStaleToken: Bool { isUnregistered || isBadDeviceToken }
}

extension APNSSendError {
    /// Normalize a thrown error (real APNSError or anything else) into our domain type.
    static func from(_ error: Error) -> APNSSendError {
        if let apnsError = error as? APNSError {
            switch apnsError.reason {
            case .unregistered: return .init(reason: .unregistered, underlying: "\(apnsError)")
            case .badDeviceToken: return .init(reason: .badDeviceToken, underlying: "\(apnsError)")
            case .tooManyRequests: return .init(reason: .tooManyRequests, underlying: "\(apnsError)")
            case .payloadTooLarge: return .init(reason: .payloadTooLarge, underlying: "\(apnsError)")
            case .internalServerError: return .init(reason: .internalServerError, underlying: "\(apnsError)")
            case .invalidProviderToken, .expiredProviderToken, .missingProviderToken:
                return .init(reason: .tokenAuthFailure, underlying: "\(apnsError)")
            default:
                return .init(reason: .other, underlying: "\(apnsError)")
            }
        }
        return .init(reason: .other, underlying: "\(error)")
    }
}

/// Runs an APNS send for `primary`; if APNS rejects the token as `badDeviceToken`,
/// retries the opposite gateway and reports whichever environment delivered.
///
/// Why: a device can register under the wrong APNS environment — most commonly a
/// *sandbox* push token labeled `production` because the client derives its hint
/// from `#if DEBUG` rather than the actual `aps-environment` entitlement (an
/// Xcode build on the same device mints a sandbox token under the keychain-shared
/// install ID). A send to only the labeled gateway then fails with
/// `badDeviceToken` forever. Trying the opposite gateway delivers anyway and
/// makes the mismatch observable via the returned `delivered` value.
///
/// Only `badDeviceToken` triggers the retry. `unregistered` means the token was
/// valid for its environment but the activity/app is gone — the other gateway
/// won't help — so that error propagates unchanged. If the opposite gateway also
/// fails, its error propagates so the caller's cleanup runs.
func sendWithEnvironmentFallback(
    primary: APNSEnvironment,
    _ send: (APNSEnvironment) async throws -> APNSSendResult
) async throws -> (result: APNSSendResult, delivered: APNSEnvironment) {
    do {
        let result = try await send(primary)
        return (result, primary)
    } catch let error as APNSSendError where error.isBadDeviceToken {
        let opposite: APNSEnvironment = primary == .production ? .sandbox : .production
        let result = try await send(opposite)
        return (result, opposite)
    }
}

/// Thin abstraction over the two APNS send shapes our code actually uses:
/// live-activity update/end, and push-to-start. Tests swap in `MockAPNSClient`
/// to record calls and simulate errors.
///
/// `environment` is per-call, not per-instance: a single server may serve both
/// sandbox tokens (Xcode dev devices) and production tokens (TestFlight / App
/// Store) at the same time, and each token must be sent to its own APNS gateway.
protocol APNSSending: Sendable {
    func sendLiveActivityUpdate(
        deviceToken: String,
        appID: String,
        contentState: ContentState,
        isFinal: Bool,
        alert: LiveActivityAlert?,
        timestamp: Int,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult

    func sendPushToStart(
        deviceToken: String,
        appID: String,
        attributes: LiveSportAttributes,
        contentState: ContentState,
        alertTitle: String,
        alertBody: String,
        timestamp: Int,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult

    /// A plain alert notification (no Live Activity). `eventID` rides in the payload
    /// so a tap opens the game; alerts for one match share a notification thread.
    /// `options` adds a notification category, extra payload keys and a collapse ID
    /// (custom alerts); soccer and golf alerts send none.
    func sendAlert(
        deviceToken: String,
        appID: String,
        title: String,
        body: String,
        eventID: String,
        type: String,
        options: AlertOptions,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult
}

extension APNSSending {
    /// A plain alert with no category or extra keys (soccer, golf).
    func sendAlert(
        deviceToken: String,
        appID: String,
        title: String,
        body: String,
        eventID: String,
        type: String,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult {
        try await sendAlert(
            deviceToken: deviceToken, appID: appID, title: title, body: body,
            eventID: eventID, type: type, options: AlertOptions(), environment: environment
        )
    }
}

/// The optional parts of a plain alert.
struct AlertOptions: Sendable, Equatable {
    /// `aps.category`, for the app's notification actions.
    var category: String? = nil
    /// Payload `ruleID` (custom alerts).
    var ruleID: String? = nil
    /// Payload `athleteID` (custom player alerts).
    var athleteID: String? = nil
    /// `apns-collapse-id` (at most 64 bytes): an APNS redelivery replaces rather than repeats.
    var collapseID: String? = nil
    /// The game's teams, league and start. `eventID` is the live board's ESPN id, which the
    /// app no longer holds once the game leaves its live feed; the fixture finds the
    /// schedule row (TheSportsDB id) instead (`GameLinkResolver` in the model).
    var fixture: GameLinkFixture? = nil
}

/// Custom keys on a plain alert, read by the app's notification tap handler.
/// New keys are optional and additive: older apps ignore them.
struct AlertPayload: Codable, Sendable, Equatable {
    let eventID: String
    let type: String
    var ruleID: String? = nil
    var athleteID: String? = nil
    // `GameLinkFixture.PayloadKey`: the fixture, for finding the game under its other id.
    var home: String? = nil
    var away: String? = nil
    var league: String? = nil
    /// Unix seconds.
    var kickoff: Int? = nil
}

extension AlertPayload {
    init(eventID: String, type: String, options: AlertOptions) {
        self.init(eventID: eventID, type: type, ruleID: options.ruleID, athleteID: options.athleteID,
                  home: options.fixture?.home, away: options.fixture?.away, league: options.fixture?.league,
                  kickoff: options.fixture?.kickoff.map { Int($0.timeIntervalSince1970) })
    }
}

/// Production implementation that delegates to `VaporAPNS`. Picks the APNS
/// gateway per call from the supplied `environment` so a single server can
/// dispatch both sandbox and production tokens.
final class VaporAPNSSending: APNSSending {
    let application: Application

    init(application: Application) {
        self.application = application
    }

    private func client(for environment: APNSEnvironment) async -> APNSGenericClient {
        switch environment {
        case .sandbox: return await application.apns.client(.development)
        case .production: return await application.apns.client(.production)
        }
    }

    func sendLiveActivityUpdate(
        deviceToken: String,
        appID: String,
        contentState: ContentState,
        isFinal: Bool,
        alert: LiveActivityAlert?,
        timestamp: Int,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult {
        let client = await client(for: environment)
        let notification = APNSLiveActivityNotification(
            expiration: isFinal ? .none : .immediately,
            priority: .immediately,
            appID: appID,
            contentState: contentState,
            event: isFinal ? .end : .update,
            alert: alert.map {
                APNSAlertNotificationContent(title: .raw($0.title), body: .raw($0.body))
            },
            timestamp: timestamp,
            // Without a dismissal date iOS keeps an ended activity on the Lock Screen
            // for up to 4 hours, where it sat on top of the next game's new activity.
            // The final score stays up long enough to see, then clears the way.
            dismissalDate: isFinal ? .date(Date().addingTimeInterval(LiveActivityTiming.finalDismissal)) : .none
        )
        do {
            try await client.sendLiveActivityNotification(notification, deviceToken: deviceToken)
            return APNSSendResult(
                kind: isFinal ? .end : .update,
                deviceToken: deviceToken,
                appID: appID,
                timestamp: timestamp,
                topic: nil
            )
        } catch {
            throw APNSSendError.from(error)
        }
    }

    func sendPushToStart(
        deviceToken: String,
        appID: String,
        attributes: LiveSportAttributes,
        contentState: ContentState,
        alertTitle: String,
        alertBody: String,
        timestamp: Int,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult {
        let client = await client(for: environment)
        let notification = APNSStartLiveActivityNotification(
            expiration: .immediately,
            priority: .immediately,
            appID: appID,
            contentState: contentState,
            timestamp: timestamp,
            attributes: attributes,
            attributesType: "LiveSportActivityAttributes",
            alert: APNSAlertNotificationContent(
                title: .raw(alertTitle),
                body: .raw(alertBody)
            )
        )
        do {
            // collapseID = eventID coalesces any APNS retry/redelivery into the
            // same Live Activity instead of spawning a duplicate on the device.
            try await client.sendStartLiveActivityNotification(
                notification,
                deviceToken: deviceToken,
                collapseID: attributes.eventID
            )
            return APNSSendResult(
                kind: .start,
                deviceToken: deviceToken,
                appID: appID,
                timestamp: timestamp,
                topic: nil
            )
        } catch {
            throw APNSSendError.from(error)
        }
    }

    func sendAlert(
        deviceToken: String,
        appID: String,
        title: String,
        body: String,
        eventID: String,
        type: String,
        options: AlertOptions,
        environment: APNSEnvironment
    ) async throws -> APNSSendResult {
        let client = await client(for: environment)
        var notification = APNSAlertNotification(
            alert: APNSAlertNotificationContent(title: .raw(title), body: .raw(body)),
            // A goal alert an hour late is worse than none.
            expiration: .timeIntervalSince1970InSeconds(Int(Date().timeIntervalSince1970) + 15 * 60),
            priority: .immediately,
            topic: appID,
            payload: AlertPayload(eventID: eventID, type: type, options: options),
            sound: .default,
            threadID: eventID,
            category: options.category
        )
        notification.collapseID = options.collapseID
        do {
            try await client.sendAlertNotification(notification, deviceToken: deviceToken)
            return APNSSendResult(
                kind: .alert,
                deviceToken: deviceToken,
                appID: appID,
                timestamp: Int(Date().timeIntervalSince1970),
                topic: appID
            )
        } catch {
            throw APNSSendError.from(error)
        }
    }
}

struct APNSSendingKey: StorageKey {
    typealias Value = APNSSending
}

extension Application {
    var apnsSending: APNSSending {
        get { storage[APNSSendingKey.self] ?? VaporAPNSSending(application: self) }
        set { storage[APNSSendingKey.self] = newValue }
    }
}

extension Request {
    var apnsSending: APNSSending { application.apnsSending }
}

/// Live Activity timing shared by the APNs senders.
enum LiveActivityTiming {
    /// How long a finished game's activity stays on the Lock Screen (15 minutes).
    static let finalDismissal: TimeInterval = 15 * 60
}
