//
//  SportsCalWatchWidgetsBundle.swift
//  SportsCalWatchWidgets
//
//  Watch widget extension entry point.
//  Complications: "Games" (schedule, per sport), "Team" (one team or all favorites),
//  and the Smart Stack card that surfaces a favorite game around kickoff.
//  Shared files (Provider, WidgetAppIntents, complication views) are included
//  via Xcode target membership from SportsWidget/.
//

import WidgetKit
import SwiftUI

@main
struct SportsCalWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SportsCalWatchWidget()
        WatchTeamWidget()
        WatchSmartStackWidget()
    }
}
