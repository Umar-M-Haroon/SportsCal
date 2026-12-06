//
//  SettingsPages.swift
//  SportsCal
//
//  The pages Settings pushes to (Notifications, Schedule & Display,
//  Personalization) and the building blocks the Settings home is made of: the
//  Pro card, iOS-style icon rows and Pro-locked rows. The section views are
//  shared with the Mac Settings window, which lays them out in tabs.
//

import SwiftUI
import SportsCalModel

// MARK: - Building blocks

/// The colored rounded-square icon iOS Settings uses for its rows.
struct SettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A Settings home row: icon tile, title, and a short summary of what's set.
struct SettingsRowLabel<Trailing: View>: View {
    let title: String
    let systemImage: String
    let color: Color
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: systemImage, color: color)
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            trailing
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

extension SettingsRowLabel where Trailing == EmptyView {
    init(title: String, systemImage: String, color: Color) {
        self.init(title: title, systemImage: systemImage, color: color) { EmptyView() }
    }
}

/// "PRO" capsule for rows a free user can see but not change.
struct SettingsProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.appAccent))
            .accessibilityLabel("Requires Scoreline Pro")
    }
}

/// A Pro setting. Subscribers get the real control; everyone else sees the
/// current value with a PRO badge, and tapping it opens the paywall instead of
/// sitting there greyed out.
struct ProGatedRow<Control: View>: View {
    let title: String
    let value: String
    let feature: ProFeature
    @Binding var showPaywall: Bool
    @ViewBuilder var control: Control

    @Environment(SubscriptionManager.self) private var subscriptionManager

    var body: some View {
        if subscriptionManager.canUse(feature) {
            control
        } else {
            Button {
                UpsellCoordinator.shared.noteDirectOpen(.settings)
                showPaywall = true
            } label: {
                HStack {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(value)
                        .foregroundStyle(.secondary)
                    SettingsProBadge()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Scoreline Pro")
        }
    }
}

/// The card at the top of Settings: an offer for free users, a thank-you and a
/// Manage button for subscribers.
struct SettingsProCard: View {
    let onUpgrade: () -> Void
    let onManage: (() -> Void)?

    @Environment(SubscriptionManager.self) private var subscriptionManager

    var body: some View {
        if subscriptionManager.isPro {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "star.fill", color: .appAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scoreline Pro")
                        .font(.headline)
                    Text("Thanks for supporting Scoreline")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let onManage {
                    Button("Manage", action: onManage)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        } else {
            Button(action: onUpgrade) {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "star.fill", color: .appAccent)
                        .scaleEffect(1.15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Scoreline Pro")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("Player alerts, themes and no ads")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text("Try Pro")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.appAccent))
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Schedule & Display

/// How far ahead and back the schedule reaches, countdowns, and how dates read.
/// Sections only, so the iOS page and the Mac General tab can both hold them.
struct ScheduleDisplaySettingsSections: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @State private var showPaywall = false

    private static let dateStyles: [DateFormatter.Style] = [.short, .medium, .long, .full]

    var body: some View {
        @Bindable var bindableAppStorage = appStorage

        Section {
            ProGatedRow(title: "Show games up to",
                        value: "\(appStorage.durations.rawValue) ahead",
                        feature: .proSettings,
                        showPaywall: $showPaywall) {
                Picker("Show games up to", selection: $bindableAppStorage.durations) {
                    ForEach(Durations.allCases, id: \.self) { duration in
                        Text("\(duration.rawValue) ahead").tag(duration)
                    }
                }
            }
            ProGatedRow(title: "Past games",
                        value: pastGamesLabel(appStorage.hidePastEvents ? nil : appStorage.hidePastGamesDuration),
                        feature: .proSettings,
                        showPaywall: $showPaywall) {
                Picker("Past games", selection: pastGamesSelection) {
                    Text("Hide").tag(Durations?.none)
                    ForEach(Durations.allCases, id: \.self) { duration in
                        Text(pastGamesLabel(duration)).tag(Optional(duration))
                    }
                }
            }
            ProGatedRow(title: "Countdown to start",
                        value: appStorage.showStartTime ? "On" : "Off",
                        feature: .proSettings,
                        showPaywall: $showPaywall) {
                Toggle("Countdown to start", isOn: $bindableAppStorage.showStartTime)
            }
        } header: {
            Text("Schedule")
        } footer: {
            Text("A shorter window keeps the schedule quick to scroll. Past games stay with their final scores for as long as you choose.")
        }
        .sheet(isPresented: $showPaywall) {
            SubscriptionSheet(subscriptionPresented: $showPaywall)
        }

        Section {
            Picker("Date style", selection: $bindableAppStorage.dateFormat) {
                ForEach(Self.dateStyles, id: \.self) { style in
                    Text(style.toExample(date: .now)).tag(Int(style.rawValue))
                }
            }
            Toggle("Relative dates", isOn: $bindableAppStorage.useRelativeValue)
            ForEach(previewDates, id: \.self) { date in
                HStack {
                    Text(previewCaption(for: date))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatted(date))
                        .monospacedDigit()
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Dates")
        } footer: {
            Text("Relative dates say Today and Tomorrow instead of the date.")
        }
    }

    /// One picker for "hide past games" and "how far back", which used to be two
    /// rows where the second was greyed out whenever the first was on.
    private var pastGamesSelection: Binding<Durations?> {
        Binding(
            get: { appStorage.hidePastEvents ? nil : appStorage.hidePastGamesDuration },
            set: { newValue in
                if let newValue {
                    appStorage.hidePastGamesDuration = newValue
                    appStorage.hidePastEvents = false
                } else {
                    appStorage.hidePastEvents = true
                }
            }
        )
    }

    private func pastGamesLabel(_ duration: Durations?) -> String {
        guard let duration else { return "Hide" }
        return "Last \(duration.rawValue.lowercased())"
    }

    private var previewDates: [Date] {
        [Date.now, Date.dateAfterDaysFromNow(days: 1), Date.dateAfterDaysFromNow(days: 3)]
    }

    private func previewCaption(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return "In 3 days"
    }

    private func formatted(_ date: Date) -> String {
        let style = DateFormatter.Style(rawValue: UInt(appStorage.dateFormat)) ?? .medium
        return DateFormatters.styled(dateStyle: style, relative: appStorage.useRelativeValue).string(from: date)
    }
}

struct ScheduleDisplaySettingsPage: View {
    var body: some View {
        Form {
            ScheduleDisplaySettingsSections()
        }
        .navigationTitle("Schedule & Display")
    }
}

// MARK: - Personalization

struct PersonalizationSettingsSections: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(EngagementTracker.self) private var engagementTracker
    @State private var showResetConfirm = false

    var body: some View {
        @Bindable var bindableAppStorage = appStorage

        Section {
            Toggle("Suggested For You", isOn: $bindableAppStorage.showSuggestedForYou)
        } header: {
            Text("Personalization")
        } footer: {
            Text("Shows games from teams you've been checking on the Day tab, even if they aren't favorites.")
        }
        Section {
            Button("Reset Suggestions", role: .destructive) {
                showResetConfirm = true
            }
            .confirmationDialog("Reset Suggestions?", isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { engagementTracker.reset() }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Clears the on-device history of teams you've viewed. Nothing leaves your device.")
            }
        }
    }
}

struct PersonalizationSettingsPage: View {
    var body: some View {
        Form {
            PersonalizationSettingsSections()
        }
        .navigationTitle("Personalization")
    }
}

// MARK: - Notifications

#if os(iOS)
/// Every alert setting in one place: Live Activities, player and game alerts,
/// and the soccer and golf alert kinds.
struct NotificationsSettingsPage: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var bindableAppStorage = appStorage

        Form {
            Section {
                Toggle("Auto-follow favorite games", isOn: $bindableAppStorage.autoFollowFavorites)
            } header: {
                Text("Live Activities")
            } footer: {
                Text("Starts a Live Activity automatically when your favorite teams play.")
            }
            CustomAlertsSettingsSection()
            SoccerAlertSettingsSection()
            GolfAlertSettingsSection()
            Section {
                Button("Open iOS Notification Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
            } footer: {
                Text("Turn Scoreline's notifications, sounds and Live Activities on or off for the whole app.")
            }
        }
        .navigationTitle("Notifications")
    }
}
#endif

/// Which soccer match alerts to get for teams with alerts on (lineups, goals,
/// cards, VAR, half/full time). Pushed by the server, so changes re-register.
struct SoccerAlertSettingsSection: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(GameViewModel.self) private var viewModel
    @Environment(SubscriptionManager.self) private var subscriptionManager
    /// `soccerAlertKinds` reads straight from UserDefaults, which SwiftUI can't
    /// observe; mirror it here so the toggles redraw.
    @State private var kinds: Set<SoccerAlertKind> = []

    var body: some View {
        Section {
            ForEach(SoccerAlertKind.allCases, id: \.self) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { kinds.contains(kind) },
                    set: { isOn in
                        if isOn { kinds.insert(kind) } else { kinds.remove(kind) }
                        appStorage.soccerAlertKinds = kinds
                        Task {
                            await SoccerAlertRegistrar.sync(games: viewModel.totalGames ?? [], storage: appStorage,
                                                            isPro: subscriptionManager.isPro)
                        }
                    }
                ))
            }
        } header: {
            Text("Soccer Match Alerts")
        } footer: {
            Text("For soccer teams you've turned alerts on for. Turn them on from a team's page.")
        }
        .onAppear { kinds = appStorage.soccerAlertKinds }
    }
}

/// Which alerts to get for followed golfers (teeing off, taking the lead, finishing a
/// round). Pushed by the server, so changes re-register.
struct GolfAlertSettingsSection: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(Favorites.self) private var favorites
    @Environment(SubscriptionManager.self) private var subscriptionManager
    /// `golfAlertKinds` reads straight from UserDefaults, which SwiftUI can't observe;
    /// mirror it here so the toggles redraw.
    @State private var kinds: Set<GolfAlertKind> = []

    var body: some View {
        Section {
            ForEach(GolfAlertKind.allCases, id: \.self) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { kinds.contains(kind) },
                    set: { isOn in
                        if isOn { kinds.insert(kind) } else { kinds.remove(kind) }
                        appStorage.golfAlertKinds = kinds
                        let players = favorites.players
                        Task { await GolfAlertRegistrar.sync(players: players, storage: appStorage) }
                    }
                ))
            }
        } header: {
            Text("Golf Player Alerts")
        } footer: {
            Text(subscriptionManager.isPro
                 ? "For golfers you follow. Follow a player from a tournament's leaderboard."
                 : "For the first golfer you follow; Scoreline Pro covers everyone you follow. Follow a player from a tournament's leaderboard.")
        }
        .onAppear { kinds = appStorage.golfAlertKinds }
    }
}

#Preview("Schedule & Display") {
    NavigationStack { ScheduleDisplaySettingsPage() }
        .environment(UserDefaultStorage())
        .environment(SubscriptionManager.shared)
}

#if os(iOS)
#Preview("Notifications") {
    NavigationStack { NotificationsSettingsPage() }
        .environment(UserDefaultStorage())
        .environment(Favorites())
        .environment(GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites()))
        .environment(SubscriptionManager.shared)
}
#endif
