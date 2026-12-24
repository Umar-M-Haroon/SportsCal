//
//  SportsCalApp.swift
//  Shared
//
//  Created by Umar Haroon on 7/2/21.
//

import SwiftUI
import SportsCalModel
import os
import TipKit
import RevenueCat
#if os(iOS)
import BackgroundTasks
import WatchConnectivity
#endif
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
@main
struct SportsCalApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    // Mirrors UserDefaultStorage.appTheme, which is @ObservationIgnored there —
    // a scene-level @AppStorage is what actually invalidates the menu bar.
    @AppStorage("appTheme") private var menuAppTheme: AppTheme = .classic
    @AppStorage("debugMode") private var menuDebugMode = false
    @AppStorage("board.emptyStyle") private var boardEmptyStyle: BoardEmptyStyle = .rail
    @AppStorage("board.liveFirst") private var boardLiveFirst = true
    #if os(macOS)
    @AppStorage(MenuBarPrefs.isShownKey) private var menuBarShown = true
    #endif
    #endif
    @State private var versionChecker = APIVersionChecker.shared

    @State var appStorage = UserDefaultStorage()
    @State var favorites = Favorites()
    @State private var engagementTracker = EngagementTracker()
    @State private var serverDiscovery = LocalServerDiscovery()
    @State private var subscriptionManager = SubscriptionManager.shared
    @State private var fantasySettings = FantasySettings.shared
    @State private var viewModel: GameViewModel

    init() {
        let initToken = Perf.begin("appInit")
        defer { Perf.end("appInit", initToken) }
        // Touch TeamsManager.shared first so its disk-cached teams are loaded
        // before Favorites' init runs — that lets the legacy-shape migration
        // resolve as many name → ID entries as possible on the spot.
        _ = TeamsManager.shared
        // Decide new-install vs upgraded-legacy before anything below (or the
        // first onAppear's `launches += 1`) writes the signals it reads.
        InstallCohort.resolveAtLaunch()
        let storage = UserDefaultStorage()
        let favs = Favorites()
        let tracker = EngagementTracker()
        _appStorage = State(initialValue: storage)
        _favorites = State(initialValue: favs)
        _engagementTracker = State(initialValue: tracker)
        #if canImport(ActivityKit) && os(iOS)
        // One-shot purge of polluted App Group badge files from the
        // alternate-name caching era. Must run before the view model
        // starts caching badges so the new canonical-name files write cleanly.
        GameViewModel.purgeStaleAppGroupBadgesIfNeeded()
        #endif
        let vm = GameViewModel(appStorage: storage, favorites: favs)
        vm.engagementTracker = tracker
        _viewModel = State(initialValue: vm)
        #if canImport(ActivityKit) && os(iOS)
        // Subscribe to Activity<>.activityUpdates BEFORE iOS gets a chance to
        // create a push-to-start activity in the background-launch case. Apple's
        // docs are explicit: the system wakes our process when a push-to-start
        // arrives so we can request the per-activity push token; if we wire the
        // listener only from a foreground-only path (`getInfo()`), the wake
        // window passes without us POSTing the token and the activity sits at
        // its initial state with no updates until the user opens the app.
        vm.startActivityUpdatesListener()
        #endif
        #if DEBUG
        // `-TipsReset YES` brings every tip back, to check them as a new user would.
        if UserDefaults.standard.bool(forKey: "TipsReset") { try? Tips.resetDatastore() }
        // `-TipsHide YES` keeps tips off screen, for store screenshots.
        if UserDefaults.standard.bool(forKey: "TipsHide") { Tips.hideAllTipsForTesting() }
        #if os(macOS)
        // `-MacWindowSize 1440x900` sizes the main window, for store screenshots.
        if let size = UserDefaults.standard.string(forKey: "MacWindowSize")?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else { return }
                window.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
            }
        }
        #endif
        #endif
        try? Tips.configure()
        CloudSyncManager.shared.startSync(storage: storage, favorites: favs)
        #if os(iOS)
        PhoneWatchSyncService.shared.activate()
        #endif
    }

    /// Once-per-process launch work, run from the first window's onAppear.
    private func onLaunch() {
        appStorage.launches += 1
        // RevenueCat waits until the first screen is up; `isPro` is the cached
        // value until then, and anything that needs RevenueCat sooner configures
        // it through `SubscriptionManager.purchases`.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            SubscriptionManager.shared.configure()
        }
        MonetizationTelemetry.appActive()
        MonetizationTelemetry.observeForegroundActivation()
        NetworkHandler.currentEnvironment = appStorage.serverEnvironment
        Task { await NetworkHandler.refreshEnvironment() }
        TeamsManager.shared.refreshIfStale()
        #if os(iOS)
        // Index whatever teams are already cached on disk; the
        // teamsManagerDidUpdate hook re-indexes after a network refresh.
        let cachedTeams = TeamsManager.shared.teams
        let currentFavorites = favorites.teams
        if !cachedTeams.isEmpty {
            Task.detached(priority: .utility) {
                SpotlightIndexer.indexAllTeams(cachedTeams, favorites: currentFavorites)
            }
        }
        // Injured players in Spotlight ("Jock Landale" → out, ankle, back Dec 6). Waits
        // out launch; refreshes at most hourly from here, and the feed re-indexes.
        let followedTeams = favorites
        InjuryStore.shared.isFollowedTeam = { name in followedTeams.contains(name) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            await InjuryStore.shared.refreshIfStale(maxAge: 60 * 60)
        }
        #endif
        if isTestFlight {
            appStorage.debugMode = true
        } else {
            #if !DEBUG
            // debugMode persists, so a tester who moves to the App Store build would keep
            // the dev-server scan and debug paths. Only TestFlight and Xcode builds get it.
            if appStorage.debugMode { appStorage.debugMode = false }
            #endif
        }
        if appStorage.debugMode {
            serverDiscovery.start()
        }
    }

    var isTestFlight: Bool {
        guard let path = Bundle.main.appStoreReceiptURL?.path else {
            return false
        }
        return path.contains("sandboxReceipt")
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
                .measuresCheaplyForWindowSizing()
                #if os(iOS)
                .modifier(WindowAdScope())
                #endif
                .appAccentScope()
                .environment(subscriptionManager)
                .environment(appStorage)
                .environment(favorites)
                .environment(viewModel)
                .environment(engagementTracker)
                .environment(fantasySettings)
                .onAppear {
                    // Every window runs onAppear; launch bookkeeping runs once.
                    LaunchOnce.run("appLaunch") { onLaunch() }
                }
                #if os(iOS)
                // Themes are Pro: a lapsed subscriber returns to the primary icon
                // (the accent falls back by itself in AppAccentScope). `isPro` is
                // seeded from the cached value, so true→false is a real lapse.
                .onChange(of: subscriptionManager.isPro) { _, isPro in
                    if !isPro { AppIconChoice.resetIfNotEntitled() }
                }
                #endif
                .onChange(of: appStorage.debugMode) { _, newValue in
                    if newValue {
                        serverDiscovery.start()
                    } else {
                        serverDiscovery.stop()
                        NetworkHandler.localServerHost = nil
                    }
                }
                .onChange(of: serverDiscovery.discoveredHost) { _, newHost in
                    NetworkHandler.localServerHost = newHost
                    Task { await NetworkHandler.refreshEnvironment() }
                }
                .environment(serverDiscovery)
                .onReceive(NotificationCenter.default.publisher(for: .favoritesDidChange)) { _ in
                    #if os(iOS)
                    PhoneWatchSyncService.shared.syncAllPreferences()
                    let currentFavorites = favorites.teams
                    let allTeams = TeamsManager.shared.teams
                    Task.detached(priority: .utility) {
                        SpotlightIndexer.indexAllTeams(allTeams, favorites: currentFavorites)
                    }
                    #endif
                }
                .onReceive(NotificationCenter.default.publisher(for: .teamsManagerDidUpdate)) { _ in
                    #if os(iOS)
                    let currentFavorites = favorites.teams
                    let allTeams = TeamsManager.shared.teams
                    Task.detached(priority: .utility) {
                        SpotlightIndexer.indexAllTeams(allTeams, favorites: currentFavorites)
                    }
                    #endif
                }
                // `preferenceVersion` bumps on every preference change the watch mirrors —
                // including college picks and the NFL/college split, which leave
                // `enabledSports` unchanged while football stays on.
                .onChange(of: appStorage.preferenceVersion) { _, _ in
                    #if os(iOS)
                    PhoneWatchSyncService.shared.syncAllPreferences()
                    #endif
                }
                .alert("Update Required", isPresented: $versionChecker.updateRequired) {
                    Button("Update Now") {
                        if let url = URL(string: "https://apps.apple.com/app/id1565214492") {
                            openURL(url)
                        }
                    }
                } message: {
                    if let minVersion = versionChecker.minAppVersion {
                        Text("Please update to version \(minVersion) or later to continue using Scoreline.")
                    } else {
                        Text("Please update to the latest version to continue using Scoreline.")
                    }
                }
        }
        #if os(macOS)
        .defaultSize(width: 1000, height: 700)
        .commands {
            // App menu → custom About panel (dedicated window).
            CommandGroup(replacing: .appInfo) {
                Button("About Scoreline") { openWindow(id: "about") }
            }
            // File → Print the visible schedule.
            CommandGroup(replacing: .printItem) {
                Button("Print Schedule…") {
                    NotificationCenter.default.post(name: .printSchedule, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)
            }
            // Dedicated "Games" menu for the app's core navigation verbs.
            CommandMenu("Games") {
                Button("Refresh") { viewModel.getInfo() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Find Game…") {
                    NotificationCenter.default.post(name: .focusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("Jump to Today") {
                    NotificationCenter.default.post(name: .jumpToToday, object: nil)
                }
                .keyboardShortcut("t", modifiers: .command)
                Button("Go to Date…") {
                    NotificationCenter.default.post(name: .goToDate, object: nil)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button("Previous Day") {
                    NotificationCenter.default.post(name: .previousDay, object: nil)
                }
                .keyboardShortcut("[", modifiers: .command)
                Button("Next Day") {
                    NotificationCenter.default.post(name: .nextDay, object: nil)
                }
                .keyboardShortcut("]", modifiers: .command)
                Divider()
                Button("Toggle Inspector") {
                    NotificationCenter.default.post(name: .toggleInspector, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Toggle Agenda / Sections") {
                    NotificationCenter.default.post(name: .toggleLayoutMode, object: nil)
                }
                .keyboardShortcut("l", modifiers: .command)
                // Layout modes only exist in the EFRemix window; the Classic
                // board has a single layout, so the command is disabled there.
                // Same rule as UserDefaultStorage.effectiveAppTheme.
                .disabled(!(menuDebugMode && menuAppTheme == .efRemix))
                Button("Show Only Favorites") {
                    NotificationCenter.default.post(name: .toggleFavoritesOnly, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Toggle("Live Games First", isOn: $boardLiveFirst)
                Picker("Sports Without Games", selection: $boardEmptyStyle) {
                    ForEach(BoardEmptyStyle.menuChoices) { Text($0.title).tag($0) }
                }
            }
            // Help → support + privacy.
            CommandGroup(replacing: .help) {
                Button("Contact Support") {
                    let subject = "Scoreline for Mac Support"
                        .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let url = URL(string: "mailto:support@komodollc.com?subject=\(subject)") {
                        openURL(url)
                    }
                }
                Button("Privacy Policy") {
                    if let url = URL(string: "https://sportscal.app/privacy") { openURL(url) }
                }
            }
        }
        #endif
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if newPhase == .background {
                // Publish the widget snapshot, Spotlight index and Siri donations now.
                // During live play these are coalesced to at most once a minute, and
                // backgrounding is the moment the widget's copy actually has to be
                // current — this is the one place freshness outranks the budget.
                viewModel.flushDerivedSideEffects()
                #if os(iOS)
                viewModel.suspendWebSocketForBackground()
                scheduleAppRefresh()
                #endif
            } else if newPhase == .active {
                // Foregrounding: kick the WebSocket back to life if it gave up while backgrounded,
                // and re-register Live Activity push tokens so the server's 12h TTL stays fresh
                // even when BGAppRefresh hasn't fired in a while.
                viewModel.ensureWebSocketConnected()
                // Daily-active ping (no-op after the first of the UTC day).
                MonetizationTelemetry.appActive()
                MonetizationTelemetry.observeForegroundActivation()
                #if canImport(ActivityKit) && os(iOS)
                viewModel.reRegisterAllActivityTokens()
                #endif
                #if os(iOS)
                // Back from the Home Screen with the widget added: retire the tip.
                PlayoffWidgetTip.refreshEligibility(footballOn: appStorage.shouldShowNFL || appStorage.shouldShowCFB)
                #endif
            }
        }
        #if os(iOS)
        .backgroundTaskIfAvailable()
        #endif

        #if os(macOS)
        MenuBarExtra(isInserted: $menuBarShown) {
            if subscriptionManager.isPro {
                MenuBarContentView()
                    .appAccentScope()
                    .environment(appStorage)
                    .environment(favorites)
                    .environment(viewModel)
                    .environment(engagementTracker)
            } else {
                VStack(spacing: 12) {
                    Text("Scoreline Pro")
                        .font(.headline)
                    Text("Subscribe to Scoreline Pro to see live scores in your menu bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Subscribe…") {
                        // Bring the main window forward, then ask ContentView to
                        // present the paywall (it listens for .requestPaywall).
                        NSApp.activate(ignoringOtherApps: true)
                        UpsellCoordinator.shared.noteDirectOpen(.menuBar)
                        NotificationCenter.default.post(name: .requestPaywall, object: nil)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(width: 240)
            }
        } label: {
            MenuBarStatusLabel(viewModel: viewModel, favorites: favorites, subscriptionManager: subscriptionManager)
        }
        .menuBarExtraStyle(.window)

        Settings {
            MacSettingsView()
                .appAccentScope()
                .environment(appStorage)
                .environment(favorites)
                .environment(viewModel)
                .environment(engagementTracker)
                .environment(serverDiscovery)
                .environment(subscriptionManager)
        }

        Window("About Scoreline", id: "about") {
            MacAboutView()
                .environment(subscriptionManager)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        #endif

        // Detail-in-its-own-window — opened via "Open in New Window" on any game
        // (Mac, iPad, and the unfolded iPhone Duo).
        WindowGroup(id: "game-detail", for: String.self) { $gameID in
            GameDetailWindow(gameID: gameID)
                #if os(iOS)
                .modifier(WindowAdScope())
                #endif
                .appAccentScope()
                .environment(viewModel)
                .environment(favorites)
                .environment(appStorage)
                // Team links push TeamDetailView → AdaptiveGameDetail, which is
                // classic GameDetailView under the Classic theme and needs this.
                .environment(engagementTracker)
                .environment(subscriptionManager)
                .environment(fantasySettings)
        }
        #if os(macOS)
        .defaultSize(width: 460, height: 660)
        #endif
    }

    #if os(iOS)
    nonisolated static let backgroundRefreshIdentifier = "com.KomodoLLC.SportsCal.updateGamesAndActivities"

    /// Submit a BGAppRefreshTaskRequest. iOS treats `earliestBeginDate` as a hint —
    /// the actual run depends on user activity, charging, and budget, but giving a
    /// 4-hour floor avoids burning the system's quota on requests we don't need that
    /// soon. Static + nonisolated so the .backgroundTask handler can re-queue itself
    /// without hopping back to the main actor (BGTaskScheduler is thread-safe).
    nonisolated static func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: backgroundRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            AppLogger.general.info("Background refresh scheduled for ≥ \(request.earliestBeginDate?.formatted() ?? "?")")
        } catch BGTaskScheduler.Error.unavailable {
            // Simulator and Mac Catalyst don't support BGTaskScheduler — log once and move on.
            AppLogger.general.notice("Background refresh unavailable in this environment")
        } catch {
            AppLogger.general.error("Background refresh scheduling failed: \(error.localizedDescription)")
        }
    }

    func scheduleAppRefresh() { Self.scheduleAppRefresh() }
    #endif
}

#if os(macOS)
extension Notification.Name {
    static let jumpToToday = Notification.Name("com.scoreline.jumpToToday")
    /// Menu-driven commands acting on the focused main window's state.
    static let previousDay = Notification.Name("com.scoreline.previousDay")
    static let nextDay = Notification.Name("com.scoreline.nextDay")
    static let toggleInspector = Notification.Name("com.scoreline.toggleInspector")
    static let toggleLayoutMode = Notification.Name("com.scoreline.toggleLayoutMode")
    static let toggleFavoritesOnly = Notification.Name("com.scoreline.toggleFavoritesOnly")
    static let printSchedule = Notification.Name("com.scoreline.printSchedule")
    static let focusSearch = Notification.Name("com.scoreline.focusSearch")
    static let goToDate = Notification.Name("com.scoreline.goToDate")
}
#endif

#if os(iOS)
extension Scene {
    func backgroundTaskIfAvailable() -> some Scene {
        self.backgroundTask(.appRefresh(SportsCalApp.backgroundRefreshIdentifier)) {
            AppLogger.general.info("Running background task")

            // Always queue the next refresh first — if the body crashes or times out,
            // we still want the chain to continue.
            SportsCalApp.scheduleAppRefresh()

            // Refresh schedule + teams disk caches so the next cold launch shows fresh
            // games on the first frame, without the user waiting on the network.
            await GameViewModel.refreshCachesInBackground()

#if canImport(ActivityKit) && os(iOS)
            // Re-register current push tokens for all active Live Activities so the
            // server-side Redis TTL stays fresh while we're backgrounded.
            for activity in Activity<LiveSportActivityAttributes>.activities {
                if let tokenData = activity.pushToken {
                    let tokenString = tokenData.map { String(format: "%02x", $0) }.joined()
                    AppLogger.liveActivity.info("Background re-registering token for \(activity.attributes.eventID): \(tokenString.prefix(12))...")
                    do {
                        try await NetworkHandler.subscribeToLiveActivityUpdate(
                            token: tokenString,
                            eventID: activity.attributes.eventID,
                            homeTeam: activity.attributes.homeTeam,
                            awayTeam: activity.attributes.awayTeam,
                            alerts: GameViewModel.activityAlertsAllowed
                        )
                    } catch {
                        AppLogger.liveActivity.error("Error updating on background: \(error.localizedDescription)")
                    }
                }
            }
#endif
        }
    }
}
#endif

#if os(iOS)
/// Gives each window its own `NativeAdManager`. A Google native ad can be
/// registered to only one view, so two windows (Split View on iPad or the iPhone
/// Duo) sharing one manager would hand the same creative to both.
private struct WindowAdScope: ViewModifier {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var adManager = NativeAdManager()
    @State private var showPaywall = false
    /// Ads (and the consent form that gates them) wait until onboarding is done:
    /// nothing renders an ad there, and a consent form over the welcome screen is
    /// a poor first impression. Observed here so finishing onboarding starts them.
    @AppStorage("shouldShowOnboarding") private var isOnboarding: Bool = true

    func body(content: Content) -> some View {
        content
            .environment(adManager)
            // The ad card's "Remove ads with Pro" presents in its own window. The
            // main window's ContentView sets its own action; this one serves
            // windows without it, like a popped-out game.
            .environment(\.requestPaywall, RequestPaywallAction { showPaywall = true })
            .sheet(isPresented: $showPaywall) {
                SubscriptionSheet(subscriptionPresented: $showPaywall)
            }
            .task(id: isOnboarding) {
                guard !isOnboarding, !subscriptionManager.isPro, AdConfiguration.isEnabled else { return }
                // Defer ad preloading off the launch-critical window. Each
                // native ad warms a GoogleMobileAds WKWebView (its own
                // WebContent/GPU/Networking helper processes); kicking off
                // a batch during the first frames is the dominant launch
                // jank. Wait for the UI to settle, then warm a small batch —
                // the feed's own `refreshOnAppear(target:)` tops it up later.
                try? await Task.sleep(for: .seconds(1))
                // Consent first (shown only where required); no ads without it.
                guard await AdConsent.gather() else { return }
                adManager.preloadAds(count: 2)
            }
            .onChange(of: subscriptionManager.isPro) { _, newValue in
                if !newValue && AdConfiguration.isEnabled {
                    // Match the feed's refresh target; a feed never renders
                    // more than `maxAdsPerScreen`, so don't over-request.
                    adManager.preloadAds(count: AdConfiguration.maxAdsPerScreen + 1)
                }
            }
    }
}
#endif


private extension View {
    /// On the Mac, a window group's minimum size comes from its content, so before
    /// the first frame SwiftUI measured the whole board just to learn how small the
    /// window may get: ~60% of building the main window at launch. The window root
    /// answers sizing from a fixed minimum instead of measuring its content.
    @ViewBuilder
    func measuresCheaplyForWindowSizing() -> some View {
        #if os(macOS)
        WindowRootLayout(minimum: CGSize(width: 760, height: 520)) { self }
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Fills whatever it's given and never asks its child for a size: the window's
/// minimum is `minimum`, not a measurement of the content.
private struct WindowRootLayout: Layout {
    let minimum: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: max(proposal.width ?? minimum.width, minimum.width),
               height: max(proposal.height ?? minimum.height, minimum.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}
#endif
