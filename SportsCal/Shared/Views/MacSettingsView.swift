//
//  MacSettingsView.swift
//  SportsCal
//
//  macOS-only tabbed Settings view for use in a Settings scene.
//

#if os(macOS)
import SwiftUI
import SportsCalModel

struct MacSettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gear") }
            // Settings → Themes (accent color; alternate icons are iOS-only).
            NavigationStack { ThemeSettingsView() }
                .tabItem { Label("Themes", systemImage: "paintpalette") }
            SportsSettingsTab()
                .tabItem { Label("Sports", systemImage: "sportscourt") }
            NotificationsSettingsTab()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
            NavigationStack {
                FantasySettingsPage()
                    .formStyle(.grouped)
            }
            .environment(FantasySettings.shared)
            .tabItem { Label("Fantasy", systemImage: "football") }
            AdvancedSettingsTab()
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
            AboutSettingsTab()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        // Fixed settings-window size: grouped Forms scroll within it, so tab
        // switches don't bounce the window height around.
        .frame(width: 520, height: 500)
    }
}

// MARK: - Tabs

private struct GeneralSettingsTab: View {
    var body: some View {
        NavigationStack {
            Form {
                ScheduleDisplaySettingsSections()
                MenuBarSettingsSection()
                PersonalizationSettingsSections()
            }
            .formStyle(.grouped)
        }
    }
}

private struct SportsSettingsTab: View {
    var body: some View {
        NavigationStack {
            Form {
                LeagueVisibilitySection(sport: "soccer", leagues: Leagues.allCases.filter(\.isSoccer))
                Section {
                    // Real per-league switches (NBA, WNBA, college), not visibility
                    // rows: the WNBA and college basketball are off unless switched on.
                    DisclosureGroup("Visible basketball competitions") {
                        BasketballLeagueToggles()
                    }
                }
                LeagueVisibilitySection(sport: "football", leagues: [.nfl])
                LeagueVisibilitySection(sport: "hockey", leagues: [.nhl])
                LeagueVisibilitySection(sport: "baseball", leagues: [.mlb])
                LeagueVisibilitySection(sport: "golf", leagues: Leagues.allCases.filter(\.isGolf))
                LeagueVisibilitySection(sport: "tennis", leagues: Leagues.allCases.filter(\.isTennis))
                LeagueVisibilitySection(sport: "racing", leagues: Leagues.allCases.filter(\.isRacing))
                LeagueVisibilitySection(sport: "cricket", leagues: Leagues.allCases.filter(\.isCricket))
            }
            .formStyle(.grouped)
        }
    }
}

/// One sport's "Visible … competitions" disclosure: a row per league that hides
/// or shows it.
private struct LeagueVisibilitySection: View {
    let sport: String
    let leagues: [Leagues]

    @Environment(UserDefaultStorage.self) private var appStorage

    var body: some View {
        Section {
            DisclosureGroup("Visible \(sport) competitions") {
                ForEach(leagues, id: \.self) { league in
                    CompetitionView(league: league, isShown: !appStorage.hiddenCompetitions.contains(league.leagueName))
                }
            }
        }
    }
}

/// The system permission, plus the server-pushed alert sections where the Mac
/// keeps them registered (`CustomAlertSupport.isAvailable`). Live Activities stay
/// on the iOS page.
private struct NotificationsSettingsTab: View {
    @Environment(\.openURL) private var openURL

    private var permission: NotificationPermission { .shared }

    var body: some View {
        NavigationStack {
            Form {
                NotificationPermissionSection()
                ServerAlertSettingsSections()
                Section {
                    LabeledContent("Notifications", value: statusText)
                    Button("Open System Notification Settings") {
                        if let url = NotificationPermission.systemSettingsURL { openURL(url) }
                    }
                } footer: {
                    if !CustomAlertSupport.isAvailable {
                        Text("Player, game-situation, soccer and golf alerts are set up in Scoreline on iPhone. Follow a single game here with the bell in its toolbar.")
                    }
                }
            }
            .formStyle(.grouped)
        }
        .refreshesNotificationPermission()
    }

    private var statusText: String {
        switch permission.status {
        case .authorized, .provisional, .ephemeral: return String(localized: "On")
        case .denied: return String(localized: "Off")
        case .notDetermined: return String(localized: "Not set up")
        case .none: return ""
        @unknown default: return ""
        }
    }
}

private struct AdvancedSettingsTab: View {
    var body: some View {
        NavigationStack {
            Form {
                DeveloperSettingsSection()
            }
            .formStyle(.grouped)
        }
    }
}

private struct AboutSettingsTab: View {
    var body: some View {
        MacAboutView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
