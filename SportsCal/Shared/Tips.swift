//
//  Tips.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 2/17/26.
//

import TipKit

struct CalendarFavoritesTip: Tip {
    var title: Text {
        Text("Filter to Favorites")
    }
    var message: Text? {
        Text("Tap to show only your favorite teams on the calendar.")
    }
    var image: Image? {
        Image(systemName: "star.fill")
    }
}

struct LiveActivityTip: Tip {
    var title: Text {
        Text("Follow Live Games")
    }
    var message: Text? {
        Text("Auto-follow upcoming games to get a Live Activity when they start.")
    }
    var image: Image? {
        Image(systemName: "clock.badge")
    }
}

/// On a live game's Follow button: following a game in progress is one tap.
struct FollowLiveGameTip: Tip {
    var title: Text {
        Text("Put This Game on Your Lock Screen")
    }
    var message: Text? {
        Text("Follow it live with a Live Activity: the score and clock, without opening the app.")
    }
    var image: Image? {
        Image(systemName: "clock.badge")
    }
}

struct SportFilterTip: Tip {
    var title: Text {
        Text("Filter by Sport")
    }
    var message: Text? {
        Text("Use the filter button to show one sport at a time.")
    }
    var image: Image? {
        Image(systemName: "line.3.horizontal.decrease.circle")
    }
}

struct FavoriteTeamSuggestionTip: Tip {
    @Parameter static var suggestedTeamName: String = ""

    var title: Text {
        Text("Add \(Self.suggestedTeamName) to Favorites?")
    }
    var message: Text? {
        Text("You check their games often. Add them for quicker access.")
    }
    var image: Image? {
        Image(systemName: "star.badge.plus")
    }
    var rules: [Rule] {
        #Rule(Self.$suggestedTeamName) { $0 != "" }
    }
}

// MARK: - Fantasy (3.5)

/// Browse → the Fantasy banner, until the hub has been opened once.
struct FantasyHubTip: Tip {
    static let hubOpened = Event(id: "fantasyHubOpened")

    var title: Text {
        Text("Fantasy Football, Live")
    }
    var message: Text? {
        Text("See who's going off and who's letting you down this week, scored your way.")
    }
    var image: Image? {
        Image(systemName: "football.fill")
    }
    var rules: [Rule] {
        #Rule(Self.hubOpened) { $0.donations.count == 0 }
    }
}

/// The hub's scoring chip, for anyone who hasn't brought in a league yet.
struct FantasyImportTip: Tip {
    @Parameter static var hasLeague: Bool = true

    var title: Text {
        Text("Bring In Your League")
    }
    var message: Text? {
        Text("Import from Sleeper or ESPN so points match your league's scoring and My Team shows your roster.")
    }
    var image: Image? {
        Image(systemName: "person.3.fill")
    }
    var rules: [Rule] {
        #Rule(Self.$hasLeague) { $0 == false }
    }
}

/// Game detail's fantasy card, once the hub tip is out of the way.
struct FantasyGameTip: Tip {
    var title: Text {
        Text("Fantasy Points in Every NFL Game")
    }
    var message: Text? {
        Text("The game's studs and stinkers, and every player's points in the box score. Tap a player to see how they add up.")
    }
    var image: Image? {
        Image(systemName: "chart.bar.fill")
    }
}

// MARK: - Playoff Picture widget (3.7)

/// Games tab, through the college and pro football playoffs: points football fans
/// at the Playoff Picture widget until they add one (or close the tip). Almost
/// nobody finds Home Screen widgets on their own.
struct PlayoffWidgetTip: Tip {
    @Parameter static var isEligible: Bool = false

    var title: Text {
        Text("The Playoffs on Your Home Screen")
    }
    var message: Text? {
        Text("Add the Playoff Picture widget for this round's games, live scores and your team's path. Touch and hold the Home Screen, tap Edit › Add Widget, then search Scoreline.")
    }
    var image: Image? {
        Image(systemName: "trophy.fill")
    }
    var rules: [Rule] {
        #Rule(Self.$isEligible) { $0 == true }
    }
}

#if os(iOS) && canImport(WidgetKit)
import WidgetKit

extension PlayoffWidgetTip {
    /// The widget's kind in SportsWidget/PlayoffPictureWidget.swift.
    static let widgetKind = "PlayoffPictureWidget"

    /// Eligible while a playoff is on for a sport that's turned on (football's from
    /// mid-December to mid-February, the basketball tournament's from mid-March to
    /// early April), and no Playoff Picture widget is on the Home Screen yet. Adding
    /// one retires the tip for good.
    static func refreshEligibility(footballOn: Bool, basketballOn: Bool = false, now: Date = .now) {
        let inSeason = (footballOn && isPlayoffSeason(now)) || (basketballOn && isTournamentSeason(now))
        guard inSeason else {
            isEligible = false
            return
        }
        WidgetCenter.shared.getCurrentConfigurations { result in
            let hasWidget = (try? result.get())?.contains { $0.kind == widgetKind } ?? false
            Task { @MainActor in
                if hasWidget {
                    PlayoffWidgetTip().invalidate(reason: .actionPerformed)
                }
                isEligible = !hasWidget
            }
        }
    }

    /// Mid-December (CFP first round) through mid-February (the pro final).
    static func isPlayoffSeason(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return false }
        switch month {
        case 12: return day >= 15
        case 1: return true
        case 2: return day <= 15
        default: return false
        }
    }

    /// Selection Sunday week (March 10) through the title game (early April).
    static func isTournamentSeason(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return false }
        return (month == 3 && day >= 10) || (month == 4 && day <= 10)
    }
}
#endif
