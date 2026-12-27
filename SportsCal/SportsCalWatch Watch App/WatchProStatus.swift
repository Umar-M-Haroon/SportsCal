//
//  WatchProStatus.swift
//  SportsCalWatch Watch App (also compiled into SportsCalWatchWidgetsExtension)
//
//  Read side of the Pro flag mirrored from the iPhone. The watch-live track owns the
//  sync (writing `watch.isPro`); complications only read it. Placeholder until that
//  lands: if the merged sync ships its own `WatchProStatus`, keep theirs and drop this
//  file, as long as `WatchProStatus.isPro` still reads the same key.
//

import Foundation

enum WatchProStatus {
    /// UserDefaults key the iPhone→watch sync writes.
    static let key = "watch.isPro"
    /// Shared between the watch app and its widget extension once both carry the
    /// app-group entitlement. Without it, `UserDefaults(suiteName:)` is process-local,
    /// so the standard-defaults fallback keeps the app's own reads working.
    static let appGroup = "group.Komodo.SportsCal"

    static var isPro: Bool {
        if UserDefaults(suiteName: appGroup)?.bool(forKey: key) == true { return true }
        return UserDefaults.standard.bool(forKey: key)
    }
}
