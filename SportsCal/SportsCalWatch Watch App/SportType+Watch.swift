//
//  SportType+Watch.swift
//  SportsCalWatch
//
//  SportType UI extensions for Watch app views.
//  Mirrors WidgetInteractiveIntents.swift extensions for the Watch app target.
//

import SwiftUI
import SportsCalModel

extension SportType {
    var widgetSystemImage: String {
        switch self {
        case .soccer: return "soccerball"
        case .basketball: return "basketball.fill"
        case .hockey: return "hockey.puck.fill"
        case .mlb: return "baseball.fill"
        case .nfl: return "football.fill"
        case .golf: return "figure.golf"
        case .tennis: return "tennis.racket"
        case .racing: return "flag.checkered.2.crossed"
        case .cricket: return "cricket.ball"
        }
    }

    /// The sport's name on the watch, localized (same keys as the iPhone's `displayName`).
    /// `capitalized` is model text ("NBA", "Soccer") and stays English.
    var watchName: String {
        switch self {
        case .soccer: return String(localized: "Soccer")
        case .basketball: return String(localized: "Basketball")
        case .hockey: return String(localized: "Hockey")
        case .mlb: return String(localized: "Baseball")
        case .nfl: return String(localized: "Football")
        case .golf: return String(localized: "Golf")
        case .tennis: return String(localized: "Tennis")
        case .racing: return String(localized: "Racing")
        case .cricket: return String(localized: "Cricket")
        }
    }

    /// Sports with teams to follow (golf, tennis and racing follow players instead).
    var hasTeams: Bool {
        switch self {
        case .golf, .tennis, .racing: return false
        default: return true
        }
    }

    var widgetColor: Color {
        switch self {
        case .basketball: return .orange
        case .soccer: return .green
        case .hockey: return .blue
        case .mlb: return .red
        case .nfl: return .brown
        case .golf: return .mint
        case .tennis: return .yellow
        case .racing: return .red
        case .cricket: return .brown
        }
    }
}
