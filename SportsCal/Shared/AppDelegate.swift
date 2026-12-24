//
//  AppDelegate.swift
//  AppDelegate
//
//  Created by Umar Haroon on 8/21/21.
//

import Foundation
import Sentry
import SportsCalModel
import UserNotifications
import os
#if os(iOS)
import GoogleMobileAds
#endif

/// Sentry setup, shared by the iOS and Mac app delegates.
enum CrashReporting {
    /// Starts Sentry from a background queue. Sentry builds its client (file moves,
    /// previous-session state) on the calling thread and hops to main only for the
    /// parts that need it, so this keeps roughly 70 ms off the launch path.
    static func start() {
        guard !Constants.sentryDSN.isEmpty else {
            AppLogger.general.error("Sentry DSN missing — crash reporting disabled for this build")
            return
        }
        #if DEBUG
        // Xcode runs stay out of Sentry: their unsymbolicated hangs open new issues
        // that read like customer problems. Launch with `-SentryInDebug YES` to
        // test reporting (events still land under environment "debug").
        guard UserDefaults.standard.bool(forKey: "SentryInDebug") else {
            AppLogger.general.info("Sentry off in Debug; pass -SentryInDebug YES to enable")
            return
        }
        #endif
        DispatchQueue.global(qos: .userInitiated).async {
            Perf.measure("sentryStart") {
                SentrySDK.start(configureOptions: configure)
            }
        }
    }

    private static func configure(_ options: Options) {
        options.dsn = Constants.sentryDSN
        #if DEBUG
        // Unset, the environment defaults to "production": Xcode runs then file
        // app-hang issues (unsymbolicated, so one issue per hang) and alert like
        // real users. Alert rules filter to environment:production.
        options.environment = "debug"
        #endif
        options.tracesSampleRate = 0.05
        options.beforeSend = { event in
            // Redact breadcrumbs that may carry device tokens or push payloads.
            event.breadcrumbs = event.breadcrumbs?.map { crumb in
                if let message = crumb.message,
                   message.contains("token") || message.contains("notification") {
                    crumb.message = "[REDACTED]"
                }
                return crumb
            }
            return event
        }
    }
}

#if os(macOS)
import AppKit

extension CrashReporting {
    /// Mac app-hang reports were almost all from a backgrounded app as the Mac
    /// slept or woke (SPORTS-CAL-A9): the main thread blocks in a Core Animation
    /// commit while the GPU powers down or up, with the display off. Nobody sees
    /// those, so hang tracking pauses from sleep (system or display) until a few
    /// seconds after wake. A hang once the Mac is awake is still reported.
    static func pauseHangTrackingWhileAsleep() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                wakeGeneration += 1
                SentrySDK.pauseAppHangTracking()
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                wakeGeneration += 1
                let generation = wakeGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    // A sleep in the meantime keeps it paused.
                    guard generation == wakeGeneration else { return }
                    SentrySDK.resumeAppHangTracking()
                }
            }
        }
    }

    // Only touched on the main queue.
    nonisolated(unsafe) private static var wakeGeneration = 0
}
#endif

extension Notification.Name {
    /// Posted when the user taps a game notification; userInfo carries "eventID".
    static let openGameFromNotification = Notification.Name("OpenGameFromNotification")
}

#if os(iOS)
import UIKit

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {

        // Initialize Google Mobile Ads SDK
        #if DEBUG
        // Mark all simulators and this device as test devices so we always get test ads,
        // even if the production ad unit ID is configured. Prevents AdMob account flagging
        // from accidental clicks during development.
        MobileAds.shared.requestConfiguration.testDeviceIdentifiers = [
            "kGADSimulatorID" as String,
            "2153b390d99b5b3d68e57f2a1c16c0c1"
        ]
        #endif
        // The SDK itself starts from `AdConsent.gather()`, after the consent check
        // that runs with the deferred ad preload (off the launch-critical path).

        // Notification permission — NOT asked here for first-run users, who get
        // a contextual ask inside onboarding instead (a premature launch-time
        // prompt converts far worse). Existing users who already finished
        // onboarding keep the launch-time request. Absent key ⇒ treat as pending.
        let onboardingPending = (UserDefaults.standard.object(forKey: "shouldShowOnboarding") as? Bool) ?? true
        // Undecided users get `NotificationPrimerSheet` first (from ContentView, once
        // nothing else is on screen), and the system prompt from its button. Users
        // who already decided get the silent call, which never shows a prompt.
        if !onboardingPending {
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                if settings.authorizationStatus != .notDetermined {
                    self.requestNotificationAuthorization()
                }
            }
        }

        // Register for remote notifications (token is needed for push-to-start
        // Live Activities even before the user grants alert permission).
        application.registerForRemoteNotifications()

        // Set notification center delegate
        UNUserNotificationCenter.current().delegate = self
        // Mute / Turn off buttons on custom player and game alerts.
        CustomAlertActions.registerCategories()

        CrashReporting.start()

        return true
    }

    private func requestNotificationAuthorization() {
        let authOptions: UNAuthorizationOptions = [.alert, .badge, .sound]
        UNUserNotificationCenter.current().requestAuthorization(options: authOptions) { granted, error in
            if let error = error {
                AppLogger.notifications.error("Error requesting notification authorization: \(error.localizedDescription)")
                // `.notificationsNotAllowed` is the user's (or device policy's) choice,
                // not a bug — it fires on every launch once denied (SPORTS-CAL-7Q).
                if (error as? UNError)?.code != .notificationsNotAllowed {
                    SentrySDK.capture(error: error)
                }
            }
            MonetizationTelemetry.notificationsResolved(granted: granted)
            if granted {
                AppLogger.notifications.info("Notification authorization granted")
            } else {
                AppLogger.notifications.notice("Notification authorization denied")
            }
        }
    }

    // MARK: - Remote Notification Registration

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenString = deviceToken.map { String(format: "%02x", $0) }.joined()
        AppLogger.notifications.info("Registered for remote notifications with token: \(tokenString.prefix(12))…")

        // Store token in UserDefaults for later use
        UserDefaults(suiteName: "group.Komodo.SportsCal")?.set(tokenString, forKey: "apnsDeviceToken")

        // The soccer alert registration carries this token; ContentView re-syncs it
        // (a fresh or rotated token reaches the server this way).
        NotificationCenter.default.post(name: .apnsDeviceTokenDidUpdate, object: nil)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppLogger.notifications.error("Failed to register for remote notifications: \(error.localizedDescription)")
        SentrySDK.capture(error: error)
    }

    // MARK: - Handle Push Notifications

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable : Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // Handle incoming push notification
        AppLogger.notifications.info("Received remote notification for event: \(userInfo["eventID"] as? String ?? "unknown")")

        // Check if this is a Live Activity update
        if let eventID = userInfo["eventID"] as? String {
            handleLiveActivityUpdate(eventID: eventID, userInfo: userInfo)
        }

        // Check if this is a final score notification
        if let notificationType = userInfo["type"] as? String, notificationType == "final_score" {
            handleFinalScoreNotification(userInfo: userInfo)
        }

        completionHandler(.newData)
    }

    private func handleLiveActivityUpdate(eventID: String, userInfo: [AnyHashable: Any]) {
        // Live Activity updates are handled automatically by ActivityKit
        // This is here for any additional processing needed
        AppLogger.liveActivity.info("Live Activity update for event: \(eventID)")
    }

    private func handleFinalScoreNotification(userInfo: [AnyHashable: Any]) {
        // Parse final score data and show local notification if app is in background
        guard let homeTeam = userInfo["homeTeam"] as? String,
              let awayTeam = userInfo["awayTeam"] as? String,
              let homeScore = userInfo["homeScore"] as? Int,
              let awayScore = userInfo["awayScore"] as? Int else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Final Score")
        content.body = "\(awayTeam) \(awayScore) - \(homeTeam) \(homeScore)"
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                AppLogger.notifications.error("Error showing final score notification: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension AppDelegate: UNUserNotificationCenterDelegate {
    // Handle notification when app is in foreground
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Show notification even when app is in foreground
        ProUsageLedger.noteAlert(notification)
        completionHandler([.banner, .sound, .badge])
    }

    // Handle notification tap
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        AppLogger.notifications.info("User tapped notification for event: \(userInfo["eventID"] as? String ?? "unknown")")
        ProUsageLedger.noteAlert(response.notification)

        // A custom alert's Mute / Turn off button: act on it without opening the game.
        if CustomAlertActions.handles(response.actionIdentifier) {
            let action = response.actionIdentifier
            Task {
                await CustomAlertActions.perform(actionIdentifier: action, userInfo: userInfo)
                completionHandler()
            }
            return
        }

        // Open the game: every game notification (server alerts, local reminders) carries
        // `eventID`, and newer ones its fixture too.
        GameNotificationTap.open(userInfo: userInfo, token: response.notification.request.identifier)

        completionHandler()
    }
}

#else
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Never prompt for notification permission cold at launch on macOS —
        // onboarding and the notify buttons own the contextual ask (see
        // NotificationManager.registerForRemoteNotificationsAfterGrant for
        // the post-grant APNS registration). If a previous session already
        // granted permission, re-register so score-alert pushes keep flowing.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            DispatchQueue.main.async {
                NSApplication.shared.registerForRemoteNotifications()
            }
        }

        // Set notification center delegate
        UNUserNotificationCenter.current().delegate = self
        // Mute / Turn off buttons on custom player and game alerts.
        CustomAlertActions.registerCategories()

        CrashReporting.start()
        CrashReporting.pauseHangTrackingWhileAsleep()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenString = deviceToken.map { String(format: "%02x", $0) }.joined()
        AppLogger.notifications.info("Registered for remote notifications with token: \(tokenString.prefix(12))…")
        UserDefaults(suiteName: "group.Komodo.SportsCal")?.set(tokenString, forKey: "apnsDeviceToken")
        // Re-sends the server alert registrations with it (as on iOS): without this a
        // first or rotated Mac token waited for the next favorites or rules change.
        NotificationCenter.default.post(name: .apnsDeviceTokenDidUpdate, object: nil)
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppLogger.notifications.error("Failed to register for remote notifications: \(error.localizedDescription)")
        // A macOS build without the Push Notifications capability fails here with
        // a "not properly entitled" error (NSOSStatusErrorDomain code 13). That's
        // an expected configuration state on the Mac port, not a crash — capturing
        // it on every launch spammed Sentry (SPORTS-CAL-3C: 137 events / 2 users).
        // Log it but don't page on it; real, unexpected failures still get captured.
        let ns = error as NSError
        let notEntitled = ns.code == 13
            || ns.localizedDescription.localizedCaseInsensitiveContains("not properly entitled")
        if !notEntitled {
            SentrySDK.capture(error: error)
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        ProUsageLedger.noteAlert(notification)
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        AppLogger.notifications.info("User tapped notification for event: \(userInfo["eventID"] as? String ?? "unknown")")
        ProUsageLedger.noteAlert(response.notification)

        if CustomAlertActions.handles(response.actionIdentifier) {
            let action = response.actionIdentifier
            Task {
                await CustomAlertActions.perform(actionIdentifier: action, userInfo: userInfo)
                completionHandler()
            }
            return
        }

        // Open the game: every game notification (server alerts, local reminders) carries
        // `eventID`, and newer ones its fixture too.
        GameNotificationTap.open(userInfo: userInfo, token: response.notification.request.identifier)

        completionHandler()
    }
}
#endif

/// Hands a tapped game notification to the windows: parked for a window that hasn't
/// appeared yet (cold launch), and posted for the ones already listening.
enum GameNotificationTap {
    static func open(userInfo: [AnyHashable: Any], token: String) {
        guard let eventID = userInfo["eventID"] as? String, !eventID.isEmpty else { return }
        let fixture = GameLinkFixture(payload: userInfo)
        Task { @MainActor in
            PendingGameOpen.set(.init(eventID: eventID, fixture: fixture, token: token, at: Date()))
            var info: [String: Any] = ["eventID": eventID, "token": token]
            if let fixture { info["fixture"] = fixture }
            NotificationCenter.default.post(name: .openGameFromNotification, object: nil, userInfo: info)
        }
    }
}
