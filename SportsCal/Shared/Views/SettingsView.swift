//
//  SettingsView.swift
//  SettingsView
//
//  Created by Umar Haroon on 8/8/21.
//

import SwiftUI
import SportsCalModel
import RevenueCatUI
import os

// MARK: - Shared Section Views

struct DeveloperSettingsSection: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(GameViewModel.self) private var viewModel
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(Favorites.self) private var favorites

    @State private var whatsNewPreview: WhatsNewRelease?
    /// The onboarding flow run again from Settings. It starts from what's already
    /// switched on, and Continue applies the picks for real (Skip leaves them alone).
    @State private var onboardingSheet: SheetType?

    static var isTestFlight: Bool {
        guard let path = Bundle.main.appStoreReceiptURL?.path else { return false }
        return path.contains("sandboxReceipt")
    }

    /// Developer tooling is hidden from App Store production users: visible in
    /// DEBUG builds and TestFlight betas only.
    static var isAvailable: Bool {
        #if DEBUG
        return true
        #else
        return isTestFlight
        #endif
    }

    var body: some View {
        if Self.isAvailable {
            developerSection
        }
    }

    @ViewBuilder
    private var developerSection: some View {
        @Bindable var bindableAppStorage = appStorage

        // Theme switching is still in progress, so it stays behind debug mode
        // (which TestFlight builds turn on automatically).
        if appStorage.debugMode {
            Section {
                Picker("Theme", selection: $bindableAppStorage.appTheme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Design")
            } footer: {
                Text("Classic is the original design. Ambient is a dark airport-board-style redesign. Modern is the new SF Pro–based system with adaptive sport palette, an adaptive Today screen, and a refreshed Browse and game detail.")
            }
        }

        Section("Developer") {
            Toggle("Debug Mode", isOn: $bindableAppStorage.debugMode)
            if appStorage.debugMode {
                // Bind directly to NetworkHandler.currentEnvironment (the value the
                // resolver actually reads). serverEnvironment is @ObservationIgnored
                // @AppStorage, so a $bindableAppStorage binding sends no observation
                // mutation and `.onChange` won't reliably fire — the selection then
                // never reaches the resolver and the picker appears stuck on Auto.
                Picker("Server", selection: Binding(
                    get: { NetworkHandler.currentEnvironment },
                    set: { newValue in
                        appStorage.serverEnvironment = newValue
                        NetworkHandler.currentEnvironment = newValue
                        Task { await NetworkHandler.refreshEnvironment() }
                    }
                )) {
                    ForEach(ServerEnvironment.allCases, id: \.self) { env in
                        Text(env.displayName).tag(env)
                    }
                }
                LocalServerStatusView()
                APNsEnvironmentMismatchBanner()
                PushDiagnosticsRow()
                #if DEBUG
                Toggle("Mock Pro Subscription", isOn: Binding(
                    get: { subscriptionManager.isPro },
                    set: { subscriptionManager.setMockPro($0) }
                ))
                #endif
                Button("Dump Caches") {
                    do {
                        try viewModel.dumpCaches()
                    } catch {
                        AppLogger.general.error("Cache dump failed: \(error.localizedDescription)")
                    }
                }
                Toggle("Game count HUD", isOn: $bindableAppStorage.showGameCountHUD)
                Toggle("Show filtered-out games", isOn: $bindableAppStorage.showFilteredOutGames)
                NavigationLink("Game count audit") {
                    GameCountAuditView()
                        .environment(viewModel)
                        .environment(appStorage)
                        .navigationTitle("Game count audit")
                }
                Button("Show What's New") {
                    whatsNewPreview = WhatsNewStore.newestRelease
                }
                .disabled(WhatsNewStore.newestRelease == nil)
                .sheet(item: $whatsNewPreview) { release in
                    WhatsNewSheet(release: release)
                        .environment(appStorage)
                        .environment(viewModel)
                }
                Button("Reset What's New (next launch)") {
                    WhatsNewStore.clearSeen()
                }
                Button("Run Onboarding Again") {
                    onboardingSheet = .onboarding
                }
                .sheet(item: $onboardingSheet) { _ in
                    OnboardingPage(sheetType: $onboardingSheet)
                        .environment(appStorage)
                        .environment(viewModel)
                        .environment(favorites)
                        .interactiveDismissDisabled()
                }
                NavigationLink("Edge case gallery") {
                    EdgeCaseGalleryView()
                        .navigationTitle("Edge case gallery")
                }
                NavigationLink("iCloud Sync diagnostics") {
                    CloudSyncDiagnosticsView()
                }
                #if os(iOS)
                NavigationLink("Live Activity Testing") {
                    DebugLiveActivityTestView()
                        .environment(viewModel)
                        .environment(appStorage)
                }
                NavigationLink("Live Activity Playground") {
                    LiveActivityPlaygroundView()
                }
                NavigationLink("Replay Testing") {
                    DebugReplayTestView()
                        .environment(viewModel)
                        .environment(appStorage)
                }
                #endif
            }
        }
    }
}

// MARK: - iOS Settings View

/// Settings home: the Pro card, then one row per page (Sports & Leagues,
/// Notifications, Fantasy, Appearance, Schedule & Display, Personalization), then
/// subscription and support. Developer tools sit in their own page at the bottom
/// on TestFlight and debug builds.
struct SettingsView: View {
    @Environment(UserDefaultStorage.self) private var appStorage
    @Binding var sheetType: SheetType?
    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var showSportPicker: Bool = false
    @State private var showRestoreResult = false
    @State private var restoreMessage = ""
    #if os(iOS)
    @State private var showCustomerCenter = false
    #endif
    @State private var showPaywall = false
    @State private var whatsNewRelease: WhatsNewRelease?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                if !SubscriptionManager.isManagedExternally {
                    Section {
                        SettingsProCard(onUpgrade: openPaywall, onManage: manageAction)
                    }
                }

                Section {
                    Button {
                        showSportPicker = true
                    } label: {
                        HStack {
                            SettingsRowLabel(title: "Sports & Leagues", systemImage: "sportscourt.fill", color: .green) {
                                Text(enabledSportsSummary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                    #if os(iOS)
                    NavigationLink {
                        NotificationsSettingsPage()
                    } label: {
                        SettingsRowLabel(title: "Notifications", systemImage: "bell.badge.fill", color: .red) {
                            if NotificationPermission.shared.isDenied {
                                Label("Off", systemImage: "exclamationmark.triangle.fill")
                                    .labelStyle(.titleAndIcon)
                                    .foregroundStyle(.orange)
                                    .accessibilityLabel("Notifications off")
                            } else {
                                Text(notificationsSummary)
                            }
                        }
                    }
                    #endif
                    if showsFantasyRow {
                        NavigationLink {
                            FantasySettingsPage()
                                .environment(FantasySettings.shared)
                        } label: {
                            SettingsRowLabel(title: "Fantasy", systemImage: "football.fill", color: Color.app(.nfl)) {
                                Text(FantasySettingsPage.summary(FantasySettings.shared))
                            }
                        }
                    }
                    NavigationLink {
                        ThemeSettingsView()
                    } label: {
                        SettingsRowLabel(title: "Appearance", systemImage: "paintpalette.fill", color: .purple) {
                            Circle()
                                .fill(Color.appAccent)
                                .frame(width: 14, height: 14)
                                .accessibilityHidden(true)
                        }
                    }
                    NavigationLink {
                        ScheduleDisplaySettingsPage()
                    } label: {
                        SettingsRowLabel(title: "Schedule & Display", systemImage: "calendar", color: .blue) {
                            Text(appStorage.durations.rawValue)
                        }
                    }
                    NavigationLink {
                        PersonalizationSettingsPage()
                    } label: {
                        SettingsRowLabel(title: "Personalization", systemImage: "sparkles", color: .orange) {
                            Text(appStorage.showSuggestedForYou ? String(localized: "Suggestions on") : String(localized: "Suggestions off"))
                        }
                    }
                }

                subscriptionSection

                Section {
                    if let release = WhatsNewPolicy.latestRelease(for: WhatsNewStore.appVersion) {
                        Button {
                            whatsNewRelease = release
                        } label: {
                            SettingsRowLabel(title: "What's New in \(release.version)", systemImage: "gift.fill", color: .pink)
                        }
                        .foregroundStyle(.primary)
                    }
                    Button {
                        MonetizationTelemetry.rateRowTapped()
                        if let url = URL(string: "https://apps.apple.com/app/id1580232928?action=write-review") {
                            openURL(url)
                        }
                    } label: {
                        SettingsRowLabel(title: "Rate Scoreline", systemImage: "star.bubble.fill", color: .yellow)
                    }
                    .foregroundStyle(.primary)
                    Button {
                        let subject = "Scoreline Support (v\(appVersionString))"
                            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                        if let url = URL(string: "mailto:\(Self.supportEmail)?subject=\(subject)") {
                            openURL(url)
                        }
                    } label: {
                        SettingsRowLabel(title: "Contact Support", systemImage: "envelope.fill", color: .teal)
                    }
                    .foregroundStyle(.primary)
                } header: {
                    Text("Support")
                } footer: {
                    Text("Scoreline \(appVersionString)")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }

                if DeveloperSettingsSection.isAvailable {
                    Section {
                        NavigationLink {
                            Form { DeveloperSettingsSection() }
                                .navigationTitle("Developer")
                        } label: {
                            SettingsRowLabel(title: "Developer", systemImage: "hammer.fill", color: .gray) {
                                Text(appStorage.debugMode ? String(localized: "Debug on") : "")
                            }
                        }
                    } footer: {
                        Text("TestFlight and debug builds only. Debug mode turns on in-progress features.")
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        sheetType = nil
                    }
                }
            }
            .navigationTitle("Settings")
            .alert("Restore Purchases", isPresented: $showRestoreResult) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(restoreMessage)
            }
            #if os(iOS)
            .presentCustomerCenter(isPresented: $showCustomerCenter, onDismiss: {
                showCustomerCenter = false
            })
            #endif
            .refreshesNotificationPermission()
            .onAppear {
                if DeveloperSettingsSection.isTestFlight {
                    appStorage.debugMode = true
                }
            }
            .sheet(isPresented: $showPaywall) {
                SubscriptionSheet(subscriptionPresented: $showPaywall)
            }
            .sheet(isPresented: $showSportPicker) {
                SportPickerSheet()
                    .environment(appStorage)
                    .environment(viewModel)
            }
            .sheet(item: $whatsNewRelease) { release in
                WhatsNewSheet(release: release)
                    .environment(appStorage)
                    .environment(viewModel)
            }
        }
    }

    /// Restore, and where an ad consent message applies, the user's way to change
    /// their answer (Pro has no ads, so nothing to choose). Hidden entirely on
    /// builds whose purchases are managed elsewhere.
    @ViewBuilder
    private var subscriptionSection: some View {
        #if os(iOS)
        let showsPrivacy = !subscriptionManager.isPro && AdConsent.privacyOptionsRequired
        #else
        let showsPrivacy = false
        #endif
        if !SubscriptionManager.isManagedExternally || showsPrivacy {
            Section {
                if !SubscriptionManager.isManagedExternally {
                    Button("Restore Purchases") {
                        Task {
                            let restored = await subscriptionManager.restorePurchases()
                            restoreMessage = restored
                                ? "Your purchases have been restored."
                                : "No previous purchases were found to restore."
                            showRestoreResult = true
                        }
                    }
                }
                #if os(iOS)
                if showsPrivacy {
                    Button("Privacy Choices") {
                        Task { await AdConsent.presentPrivacyOptions() }
                    }
                }
                #endif
            } header: {
                Text("Purchases")
            }
        }
    }

    private func openPaywall() {
        UpsellCoordinator.shared.noteDirectOpen(.settings)
        showPaywall = true
    }

    /// RevenueCat Customer Center (plan details, cancel/refund, win-back offers)
    /// is iOS-only in RevenueCatUI.
    private var manageAction: (() -> Void)? {
        #if os(iOS)
        return {
            subscriptionManager.configure()
            showCustomerCenter = true
        }
        #else
        return nil
        #endif
    }

    /// Support inbox shown in the Support section. Update if the address changes.
    private static let supportEmail = "support@komodollc.com"

    private var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var enabledSportsSummary: String {
        let enabled = appStorage.enabledSports
        if enabled.isEmpty { return String(localized: "None") }
        if enabled.count <= 2 { return enabled.map(\.displayName).joined(separator: ", ") }
        return "\(enabled.count) sports"
    }

    /// Fantasy is football-only: shown while the NFL is on, or once a league is imported.
    private var showsFantasyRow: Bool {
        appStorage.enabledSports.contains(.nfl) || !FantasySettings.shared.leagues.isEmpty
    }

    private var notificationsSummary: String {
        let players = favorites.followedPlayers.count
        if players == 1 { return "1 player" }
        if players > 1 { return "\(players) players" }
        return appStorage.autoFollowFavorites ? String(localized: "Auto-follow on") : ""
    }
}

#Preview {
    @Previewable @State var storage = UserDefaultStorage()
    @Previewable @State var favorites = Favorites()
    @Previewable @State var viewModel = GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites())

    SettingsView(sheetType: Binding<SheetType?>.constant(.settings))
        .environment(storage)
        .environment(viewModel)
        .environment(favorites)
        .environment(SubscriptionManager.shared)
        .environment(EngagementTracker())
}

struct LocalServerStatusView: View {
    @Environment(LocalServerDiscovery.self) private var discovery
    @Environment(UserDefaultStorage.self) private var appStorage
    @State private var manualHost: String = ""
    @State private var resolvedEnv: ServerEnvironment = NetworkHandler.resolvedEnvironment

    var body: some View {
        HStack {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text("Local Server:")
                .font(.subheadline)
            Spacer()
            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let host = discovery.discoveredHost {
            HStack {
                Text(host)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        HStack {
            Text("Active: ")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(activeLabel)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        TextField("Manual host override", text: $manualHost)
            .font(.caption.monospaced())
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .onSubmit {
                let trimmed = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                NetworkHandler.localServerHost = trimmed.isEmpty ? discovery.discoveredHost : trimmed
            }
            .onReceive(NotificationCenter.default.publisher(for: .serverEnvironmentDidChange)) { _ in
                resolvedEnv = NetworkHandler.resolvedEnvironment
            }
            .task {
                // Trigger a fresh probe when the panel appears.
                await NetworkHandler.refreshEnvironment()
                resolvedEnv = NetworkHandler.resolvedEnvironment
            }
    }

    private var activeLabel: String {
        let prefix = appStorage.serverEnvironment == .auto
            ? String(localized: "Auto → \(resolvedEnv.displayName): ")
            : ""
        return prefix + NetworkHandler.baseURL()
    }

    private var statusColor: Color {
        if discovery.discoveredHost != nil { return .green }
        if discovery.isSearching { return .orange }
        return .gray
    }

    private var statusText: String {
        if discovery.discoveredHost != nil { return "Connected" }
        if discovery.isSearching { return String(localized: "Searching...") }
        return String(localized: "Not Found")
    }
}

/// Warns when the APNs environment baked into the build can't pair with the
/// currently-selected server: debug builds use sandbox tokens, release builds
/// use production tokens. A mismatch silently drops notifications.
struct APNsEnvironmentMismatchBanner: View {
    @State private var resolved: ServerEnvironment = NetworkHandler.resolvedEnvironment

    private var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    private var message: String? {
        if isDebugBuild && resolved == .prod {
            return String(localized: "Debug build → Prod server: your sandbox APNs token won't pair with prod's production APNs key. Push-to-Start and Live Activities will appear to register, but no pushes will arrive.")
        }
        if !isDebugBuild && resolved != .prod {
            return String(localized: "Release build → \(resolved.displayName): your production APNs token won't pair with the dev server's sandbox APNs key. Push-to-Start and Live Activities will appear to register, but no pushes will arrive.")
        }
        return nil
    }

    var body: some View {
        Group {
            if let message {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .serverEnvironmentDidChange)) { _ in
            resolved = NetworkHandler.resolvedEnvironment
        }
    }
}

struct PushDiagnosticsRow: View {
    @State private var diagnostics = PushRegistrationDiagnostics.shared

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .medium
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Push Diagnostics")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Text("Last registered:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(registeredLabel)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Token:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(diagnostics.lastTokenPrefix.map { "\($0)…" } ?? "—")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Live Activities:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(diagnostics.activeLiveActivities)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let err = diagnostics.lastError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    private var registeredLabel: String {
        guard let date = diagnostics.lastRegisteredAt,
              let env = diagnostics.lastEnvironment else { return String(localized: "Never") }
        return "\(env.displayName) @ \(Self.timestampFormatter.string(from: date))"
    }
}

extension DateFormatter.Style {
    func toExample(date: Date = .now) -> String {
        return DateFormatters.styled(dateStyle: self, relative: false).string(from: date)
    }
    func relativeExample(date: Date = .now) -> String {
        return DateFormatters.styled(dateStyle: self, relative: true).string(from: date)
    }
}
