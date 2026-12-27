//
//  WatchTelemetry.swift
//  SportsCalWatch Watch App
//
//  The watch's slice of client telemetry, posted to `/v2025/telemetry` like the
//  phone's `MonetizationTelemetry` (which needs Sentry/RevenueCat and isn't in this
//  target). Every event carries `platform=watchos`, so the server counts watch DAU
//  under its own platform and keeps it out of the app totals: the watch has its own
//  install ID (its own keychain), so a phone + watch user is two installs.
//
//  Events (server allow-list in `ClientTelemetryEvent`):
//  - `app_active`: once per UTC day, on opening the app (never from a background refresh).
//  - `watch_opened`: each time the app comes to the foreground.
//  - `watch_game_opened` (`sport`): a game's detail screen.
//  - `complication_tapped` (`family`): the app opened from a complication.
//  - `watch_score_alert` (`sport`): a background score alert posted.
//  No team, league or game identifiers are sent.
//

import Foundation
import StoreKit
import SportsCalModel

enum WatchTelemetry {
    static let platform = "watchos"

    // MARK: - Events

    /// The app came to the foreground: the DAU ping (once per UTC day) and an open.
    static func appOpened() {
        appActiveOncePerDay()
        send("watch_opened")
    }

    static func gameOpened(_ game: Game) {
        send("watch_game_opened", ["sport": game.sportType?.rawValue ?? "unknown"])
    }

    static func complicationTapped(family: String) {
        send("complication_tapped", ["family": family])
    }

    static func scoreAlert(sport: SportType?) {
        send("watch_score_alert", ["sport": sport?.rawValue ?? "unknown"])
    }

    // MARK: - Complication deep link

    /// The URL a complication opens the app with (`widgetURL`), so the tap is countable.
    /// `family` is the `WidgetFamily` short name: circular, rectangular, inline, corner.
    static func complicationURL(family: String) -> URL {
        var components = URLComponents()
        components.scheme = "scoreline-watch"
        components.host = "complication"
        components.queryItems = [URLQueryItem(name: "family", value: family)]
        return components.url!
    }

    /// The family a complication URL carries, or nil if `url` isn't one.
    static func complicationFamily(from url: URL) -> String? {
        guard url.scheme == "scoreline-watch", url.host == "complication" else { return nil }
        let family = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "family" }?.value
        return family ?? "unknown"
    }

    // MARK: - Delivery

    private static let lastActiveDayKey = "watchTelemetry.appActive.lastEpochDay"

    /// Claimed up front so a burst of activations sends once; released if the send fails.
    private static func appActiveOncePerDay() {
        let day = Int(Date().timeIntervalSince1970) / 86_400
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: lastActiveDayKey) != day else { return }
        defaults.set(day, forKey: lastActiveDayKey)
        send("app_active") { delivered in
            guard !delivered else { return }
            Task { @MainActor in
                if UserDefaults.standard.integer(forKey: lastActiveDayKey) == day {
                    UserDefaults.standard.removeObject(forKey: lastActiveDayKey)
                }
            }
        }
    }

    private static func send(_ event: String, _ fields: [String: String] = [:],
                             completion: (@Sendable (Bool) -> Void)? = nil) {
        guard let url = URL(string: "\(NetworkHandler.baseURL())/telemetry") else {
            completion?(false)
            return
        }
        let installID = InstallID.current()
        let apiKey = Constants.apiKey
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let platform = Self.platform
        Task.detached(priority: .utility) {
            var tagged = fields
            tagged["channel"] = await channel()
            tagged["platform"] = platform
            tagged["build"] = build
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
            request.setValue(installID, forHTTPHeaderField: "X-Install-ID")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let body = try? JSONSerialization.data(withJSONObject: ["event": event, "fields": tagged]) else {
                completion?(false)
                return
            }
            request.httpBody = body
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            completion?((200..<300).contains(status))
        }
    }

    /// debug / testflight / appstore, as the phone reports it.
    nonisolated private static func channel() async -> String {
        #if DEBUG || targetEnvironment(simulator)
        return "debug"
        #else
        guard let result = try? await AppTransaction.shared else { return "unknown" }
        let environment: AppStore.Environment
        switch result {
        case .verified(let transaction), .unverified(let transaction, _):
            environment = transaction.environment
        }
        switch environment {
        case .production: return "appstore"
        case .sandbox: return "testflight"
        case .xcode: return "debug"
        default: return "unknown"
        }
        #endif
    }
}
