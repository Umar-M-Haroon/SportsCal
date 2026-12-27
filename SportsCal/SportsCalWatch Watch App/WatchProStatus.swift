//
//  WatchProStatus.swift
//  SportsCalWatch Watch App
//
//  The iPhone's Pro status and Themes accent, mirrored to the watch.
//
//  The watch never sells anything: the phone owns the RevenueCat entitlement and
//  sends `watch.isPro` (and its already Pro-gated accent) in the WatchConnectivity
//  application context. `WatchSyncService` stores both here; views and the
//  complications read them back.
//
//  Stored in the app-group suite so the watch widget extension can read it too once
//  both targets carry the group entitlement. Without the entitlement the suite is
//  simply private to the process, which is still correct for the app.
//

import SwiftUI

enum WatchProStatus {
    /// App group shared by the watch app and its complications.
    static let suiteName = "group.Komodo.SportsCal"
    /// Bool: the paired iPhone has an active Pro entitlement.
    static let isProKey = "watch.isPro"
    /// Int, 0xRRGGBB: the effective Themes accent (absent = the default look).
    static let accentHexKey = "watch.accentHex"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    /// Whether the paired iPhone has Pro. False until the phone has said otherwise.
    static func isPro(in defaults: UserDefaults = defaults) -> Bool {
        #if DEBUG
        // Previews and screenshot runs: `-watch.mockPro YES`.
        if UserDefaults.standard.bool(forKey: "watch.mockPro") { return true }
        #endif
        return defaults.bool(forKey: isProKey)
    }

    /// The Themes accent as 0xRRGGBB, nil for the default look.
    static func accentHex(in defaults: UserDefaults = defaults) -> Int? {
        guard defaults.object(forKey: accentHexKey) != nil else { return nil }
        let value = defaults.integer(forKey: accentHexKey)
        return value >= 0 ? value : nil
    }

    /// The accent to tint with: the phone's choice, only while Pro.
    static func effectiveAccent(in defaults: UserDefaults = defaults) -> Color? {
        guard isPro(in: defaults), let hex = accentHex(in: defaults) else { return nil }
        return Color(accentHex: hex)
    }

    /// Records what the phone sent. A nil accent clears it (the default look).
    static func store(isPro: Bool, accentHex: Int?, in defaults: UserDefaults = defaults) {
        defaults.set(isPro, forKey: isProKey)
        if let accentHex, accentHex >= 0 {
            defaults.set(accentHex, forKey: accentHexKey)
        } else {
            defaults.removeObject(forKey: accentHexKey)
        }
    }
}
