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
import UserNotifications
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
    let title: LocalizedStringKey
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
    init(title: LocalizedStringKey, systemImage: String, color: Color) {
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
                    Text("Get Pro")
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
            ProGatedRow(title: String(localized: "Show games up to"),
                        value: String(localized: "\(appStorage.durations.displayName) ahead"),
                        feature: .proSettings,
                        showPaywall: $showPaywall) {
                Picker("Show games up to", selection: $bindableAppStorage.durations) {
                    ForEach(Durations.allCases, id: \.self) { duration in
                        Text("\(duration.displayName) ahead").tag(duration)
                    }
                }
            }
            ProGatedRow(title: String(localized: "Past games"),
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
            ProGatedRow(title: String(localized: "Countdown to start"),
                        value: appStorage.showStartTime ? String(localized: "On") : String(localized: "Off"),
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
        guard let duration else { return String(localized: "Hide") }
        switch duration {
        case .oneDay: return String(localized: "Last 1 day")
        case .oneWeek: return String(localized: "Last 1 week")
        case .twoWeeks: return String(localized: "Last 2 weeks")
        case .threeWeeks: return String(localized: "Last 3 weeks")
        case .oneMonth: return String(localized: "Last 1 month")
        case .twoMonths: return String(localized: "Last 2 months")
        case .sixMonths: return String(localized: "Last 6 months")
        case .oneYear: return String(localized: "Last 1 year")
        }
    }

    private var previewDates: [Date] {
        [Date.now, Date.dateAfterDaysFromNow(days: 1), Date.dateAfterDaysFromNow(days: 3)]
    }

    private func previewCaption(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return String(localized: "Today") }
        if Calendar.current.isDateInTomorrow(date) { return String(localized: "Tomorrow") }
        return String(localized: "In 3 days")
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

/// The system's notification authorization for Scoreline, kept for the Settings
/// hub row and the Notifications page. Re-read whenever the app comes forward,
/// since the user changes it in the system's Settings.
@MainActor @Observable
final class NotificationPermission {
    static let shared = NotificationPermission()

    /// Nil until first read.
    private(set) var status: UNAuthorizationStatus?

    var isDenied: Bool { status == .denied }
    var isNotDetermined: Bool { status == .notDetermined }

    func refresh() async {
        let current = await Self.currentStatus()
        if current != status { status = current }
    }

    nonisolated private static func currentStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Scoreline's page in the system's notification settings.
    static var systemSettingsURL: URL? {
        #if os(iOS)
        URL(string: UIApplication.openNotificationSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
        #endif
    }
}

/// Reads the notification authorization on appear and each time the app becomes active.
struct RefreshesNotificationPermission: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { await NotificationPermission.shared.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await NotificationPermission.shared.refresh() } }
            }
            #if os(macOS)
            // The Settings window's scene phase doesn't always move when the app
            // comes back from System Settings.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await NotificationPermission.shared.refresh() }
            }
            #endif
    }
}

extension View {
    func refreshesNotificationPermission() -> some View {
        modifier(RefreshesNotificationPermission())
    }
}

/// Top of the Notifications page: when notifications are off for the app, a way to
/// the system settings; when the user hasn't been asked yet, the notification primer.
/// Nothing once they're on.
struct NotificationPermissionSection: View {
    @Environment(\.openURL) private var openURL
    @State private var showPrimer = false

    private var permission: NotificationPermission { .shared }

    var body: some View {
        Group {
            if permission.isDenied {
                Section {
                    banner(systemImage: "bell.slash.fill",
                           title: String(localized: "Notifications are off"),
                           detail: String(localized: "Scoreline can't alert you about your games until notifications are on in \(settingsName)."))
                    Button("Open \(settingsName)") {
                        if let url = NotificationPermission.systemSettingsURL { openURL(url) }
                    }
                }
            } else if permission.isNotDetermined {
                Section {
                    banner(systemImage: "bell.badge.fill",
                           title: String(localized: "Notifications aren't on yet"),
                           detail: String(localized: "Turn them on to hear when your teams play and when games get close."))
                    Button("Allow Notifications") {
                        NotificationPrimer.markShown()
                        showPrimer = true
                    }
                }
            }
        }
        .sheet(isPresented: $showPrimer, onDismiss: {
            Task { await NotificationPermission.shared.refresh() }
        }) {
            NotificationPrimerSheet()
        }
    }

    private var settingsName: String {
        #if os(iOS)
        String(localized: "Settings")
        #else
        String(localized: "System Settings")
        #endif
    }

    private func banner(systemImage: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// The server-pushed alert settings: player and game alerts, soccer match alerts and
/// golf player alerts. Only where those pushes are wired up (iOS and the Mac).
struct ServerAlertSettingsSections: View {
    var body: some View {
        if CustomAlertSupport.isAvailable {
            CustomAlertsSettingsSection()
        }
        // Followed games sync on the Mac too, so they show there as well.
        FollowedGamesSettingsSection()
        if CustomAlertSupport.isAvailable {
            SoccerAlertSettingsSection()
            GolfAlertSettingsSection()
        }
    }
}

#if os(iOS)
/// Big games to follow whoever's playing: the NFL playoffs, the College Football
/// Playoff, and Thursday, Sunday and Monday night football. Every game a toggle covers
/// starts a Live Activity on its own. Each toggle shows its next game so it's clear
/// what turning it on does.
struct BigGamesSection: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(GameViewModel.self) private var viewModel
    /// A Big Games follow was just switched on (the host may offer Pro's styles).
    var onTurnedOn: () -> Void = {}

    var body: some View {
        let _ = appStorage.preferenceVersion
        let games = viewModel.totalGames ?? []
        let now = Date()
        Section {
            ForEach(visiblePlayoffs, id: \.self) { playoff in
                Toggle(isOn: binding(for: playoff)) {
                    row(playoff.title, detail: nextGame(in: games, now: now) { PlayoffFollow.kind(for: $0) == playoff }
                        ?? playoff.span)
                }
            }
            ForEach(PrimetimeSlot.allCases, id: \.self) { slot in
                Toggle(isOn: binding(for: slot)) {
                    row(slot.title, detail: nextGame(in: games, now: now) { PrimetimeSlot.slot(for: $0) == slot })
                }
            }
        } header: {
            Text("Big Games")
        } footer: {
            Text(footer)
        }
    }

    /// The CFP toggle can only find games while college football is on (the schedule
    /// leaves it out otherwise), so it's hidden until then and the footer says why.
    private var visiblePlayoffs: [PlayoffFollow] {
        PlayoffFollow.allCases.filter { $0 != .cfp || appStorage.shouldShowCFB }
    }

    private var footer: String {
        var text = String(localized: "Starts a Live Activity for every game you pick, even when you don't follow either team.")
        if !appStorage.shouldShowNFL {
            text += " " + String(localized: "Turn on the NFL in Sports & Leagues to follow its playoff and night games.")
        }
        if !appStorage.shouldShowCFB {
            text += " " + String(localized: "Turn on College Football to follow the College Football Playoff too.")
        }
        return text
    }

    private func row(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func binding(for slot: PrimetimeSlot) -> Binding<Bool> {
        Binding(
            get: { appStorage.autoFollowPrimetimeSlots.contains(slot) },
            set: { isOn in
                var slots = appStorage.autoFollowPrimetimeSlots
                if isOn { slots.insert(slot) } else { slots.remove(slot) }
                appStorage.autoFollowPrimetimeSlots = slots
                viewModel.reconcileAutoFollowHelpers()
                if isOn { onTurnedOn() }
            }
        )
    }

    private func binding(for playoff: PlayoffFollow) -> Binding<Bool> {
        Binding(
            get: { appStorage.autoFollowPlayoffs.contains(playoff) },
            set: { isOn in
                var playoffs = appStorage.autoFollowPlayoffs
                if isOn { playoffs.insert(playoff) } else { playoffs.remove(playoff) }
                appStorage.autoFollowPlayoffs = playoffs
                viewModel.reconcileAutoFollowHelpers()
                if isOn { onTurnedOn() }
            }
        )
    }

    /// "Next: Bills at Chiefs · Sun 8:20 PM", from the loaded schedule.
    private func nextGame(in games: [Game], now: Date, matching include: (Game) -> Bool) -> String? {
        let next = games
            .filter { include($0) && AutoFollowHelpers.isUpcomingOrLive($0, now: now) }
            .compactMap { game -> (Game, Date)? in
                guard let date = game.standardDate else { return nil }
                return (game, date)
            }
            .min { $0.1 < $1.1 }
        guard let (game, date) = next else { return nil }
        // A weekday alone is ambiguous more than a week out; a TBD time isn't worth showing.
        var style = Date.FormatStyle().weekday(.abbreviated)
        if date > now.addingTimeInterval(6 * 86_400) { style = style.month(.abbreviated).day() }
        if !game.isTimeTBD { style = style.hour().minute() }
        let when = date.formatted(style)
        return String(localized: "Next: \(game.strAwayTeam) at \(game.strHomeTeam) · \(when)")
    }
}

/// Every alert setting in one place: Live Activities, player and game alerts,
/// and the soccer and golf alert kinds.
struct NotificationsSettingsPage: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(\.openURL) private var openURL
    @State private var showPaywall = false

    var body: some View {
        @Bindable var bindableAppStorage = appStorage

        Form {
            NotificationPermissionSection()
            Section {
                Toggle("Auto-follow favorite games", isOn: $bindableAppStorage.autoFollowFavorites)
            } header: {
                Text("Live Activities")
            } footer: {
                Text("Starts a Live Activity automatically when your favorite teams play.")
            }
            BigGamesSection(onTurnedOn: offerLiveActivityStyles)
            ServerAlertSettingsSections()
            Section {
                Button("Open iOS Notification Settings") {
                    if let url = NotificationPermission.systemSettingsURL {
                        openURL(url)
                    }
                }
            } footer: {
                Text("Turn Scoreline's notifications, sounds and Live Activities on or off for the whole app.")
            }
        }
        .navigationTitle("Notifications")
        .refreshesNotificationPermission()
        .sheet(isPresented: $showPaywall) {
            SubscriptionSheet(subscriptionPresented: $showPaywall)
        }
    }

    /// Just chose to get every big game on the Lock Screen: a contextual ask
    /// (throttled, once per install) leading with the Pro Live Activity styles.
    /// A beat after the switch flips, so the toggle is seen to take.
    private func offerLiveActivityStyles() {
        guard !SubscriptionManager.shared.isPro else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            UpsellCoordinator.shared.requestLiveActivityMoment(.bigGamesEnabled) { showPaywall = true }
        }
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
                Toggle(kind.title.appLocalized, isOn: Binding(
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
                Toggle(kind.title.appLocalized, isOn: Binding(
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

// MARK: - Fantasy

/// Fantasy setup in one place: imported Sleeper and ESPN leagues (each opens the
/// league page with re-sync, my team and remove), the scoring each sport uses, and
/// fantasy-points player alerts. Everything here opens the same views the Fantasy
/// hub uses.
struct FantasySettingsPage: View {
    @Environment(FantasySettings.self) private var settings
    @Environment(Favorites.self) private var favorites
    @State private var showPaywall = false
    @State private var showImport = false
    @State private var scoringSport: SportType?
    @State private var editingAlert: PlayerRef?

    private static let scoringSports = SportType.allCases.filter(FantasyScoring.supports)

    var body: some View {
        Form {
            leaguesSection
            scoringSection
            if CustomAlertSupport.isAvailable {
                alertsSection
            }
        }
        .navigationTitle("Fantasy")
        .navigationDestination(isPresented: $showImport) {
            // Saving the league pops back here (past the setup page too).
            FantasyLeagueImportView(sport: .nfl) { showImport = false }
        }
        .sheet(item: $scoringSport) { sport in
            FantasyScoringPicker(sport: sport)
                .environment(settings)
        }
        .sheet(item: $editingAlert) { player in
            PlayerAlertSheet(player: player)
                .environment(favorites)
        }
        .sheet(isPresented: $showPaywall) {
            SubscriptionSheet(subscriptionPresented: $showPaywall)
        }
    }

    // MARK: Leagues

    private var leaguesSection: some View {
        Section {
            ForEach(settings.leagues) { league in
                NavigationLink {
                    FantasyLeagueDetailView(leagueID: league.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(league.name)
                        Text(leagueSubtitle(league))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                let ids = offsets.map { settings.leagues[$0].id }
                ids.forEach(settings.removeLeague(id:))
            }
            ProGatedRow(title: String(localized: "Import League"), value: "", feature: .fantasyLeagues, showPaywall: $showPaywall) {
                Button {
                    showImport = true
                } label: {
                    Label("Import League…", systemImage: "square.and.arrow.down")
                }
            }
        } header: {
            Text("Leagues")
        } footer: {
            Text(settings.leagues.contains { $0.provider == .espn }
                 ? "Import from Sleeper or ESPN to score your league live and see your roster under My Team. Removing an ESPN league also signs it out on this device."
                 : "Import from Sleeper or ESPN to score your league live and see your roster under My Team.")
        }
    }

    private func leagueSubtitle(_ league: FantasyLeague) -> String {
        if league.isDemo { return String(localized: "Demo league") }
        return [league.provider.displayName, league.myTeam?.name].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Scoring

    private var scoringSection: some View {
        Section {
            ForEach(Self.scoringSports) { sport in
                Button {
                    scoringSport = sport
                } label: {
                    HStack {
                        Text(Self.scoringSports.count > 1 ? "\(sport.displayName) scoring" : String(localized: "Scoring"))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(settings.scoring(for: sport)?.name ?? String(localized: "Default"))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Scoring")
        } footer: {
            Text("How fantasy points are counted across the app: a preset, your own custom scoring, or one of your leagues'.")
        }
    }

    // MARK: Alerts

    /// Followed players with a fantasy-points milestone alert.
    private var fantasyAlertPlayers: [PlayerRef] {
        favorites.followedPlayers.filter { !fantasyRules(for: $0).isEmpty }
    }

    private func fantasyRules(for player: PlayerRef) -> [AlertRule] {
        CustomAlertStore.shared.rules(forAthlete: player.athleteID)
            .filter { $0.milestone?.stat == AlertMilestone.fantasyPoints }
    }

    private var alertsSection: some View {
        Section {
            let players = fantasyAlertPlayers
            if players.isEmpty {
                Text("Open a player in the Fantasy hub and tap Alert Me to hear when they reach a points total.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(players) { player in
                Button {
                    editingAlert = player
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.name).foregroundStyle(.primary)
                            Text(CustomAlertCatalog.summary(of: fantasyRules(for: player), sport: player.sport))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            NavigationLink("All Player & Game Alerts") {
                CustomAlertSettingsView()
            }
        } header: {
            Text("Fantasy Alerts")
        }
    }

    /// The hub row's summary: "2 leagues" or "Not connected".
    static func summary(_ settings: FantasySettings) -> String {
        switch settings.leagues.count {
        case 0: return String(localized: "Not connected")
        case let n: return String(localized: "\(n) leagues")
        }
    }
}

#Preview("Schedule & Display") {
    NavigationStack { ScheduleDisplaySettingsPage() }
        .environment(UserDefaultStorage())
        .environment(SubscriptionManager.shared)
}

#Preview("Fantasy") {
    NavigationStack { FantasySettingsPage() }
        .environment(FantasySettings(defaults: UserDefaults(suiteName: "fantasy.preview")!, observesCloud: false))
        .environment(Favorites())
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
