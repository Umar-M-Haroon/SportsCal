//
//  WatchScreenshotMode.swift
//  SportsCalWatch Watch App
//
//  DEBUG-only launch arguments for App Store screenshot runs, so `simctl` can put
//  any screen up without taps:
//    -watch.screenshotTab live|today|favorites|settings   root page to open on
//    -watch.screenshotPage 0|1|2                          live screen page (score/plays/box)
//    -watch.screenshotGame <idEvent>                      open that game's live screen
//  (`simctl openurl` can't reach a watch app: LaunchServices error 115.)
//

import Foundation

enum WatchScreenshotMode {
    static var initialTab: WatchTab? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "watch.screenshotTab") {
        case "live": return .liveNow
        case "today": return .today
        case "favorites": return .favorites
        case "settings": return .settings
        default: return nil
        }
        #else
        return nil
        #endif
    }

    static var gameID: String? {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "watch.screenshotGame")
        #else
        return nil
        #endif
    }

    static var initialGamePage: Int {
        #if DEBUG
        return UserDefaults.standard.integer(forKey: "watch.screenshotPage")
        #else
        return 0
        #endif
    }
}
