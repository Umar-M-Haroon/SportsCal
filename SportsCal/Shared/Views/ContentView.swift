//
//  ContentView.swift
//  Shared
//
//  Created by Umar Haroon on 7/2/21.
//

import SwiftUI
import CoreSpotlight
#if os(iOS)
import EventKit
#endif
import WidgetKit
import StoreKit
import SportsCalModel
import TipKit
import os
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

enum SheetType: Identifiable {
    var id: String {
        switch self {
        case .settings:
            return "settings"
        case .onboarding:
            return "onboarding"
        case .calendar(_):
            return "calendar"
        case .detail:
            return "detail"
        case .listDetail(games: _):
            return "listDetail"
        case .paywall:
            return "paywall"
        case .whatsNew(let release):
            return "whatsNew-\(release.version)"
        case .notificationPrimer:
            return "notificationPrimer"
        case .trialSummary:
            return "trialSummary"
        }
    }
    case settings, onboarding
    case calendar(game: Game?)
    case detail
    case listDetail(games: Array<(key: DateComponents, value: Array<Game>)>, liveGames: [Game])
    case paywall
    case whatsNew(WhatsNewRelease)
    case notificationPrimer
    case trialSummary(TrialSummary)
}

/// When to check for a rating prompt beyond launch and foreground: right after a happy
/// moment deeper in the app, and on the Mac whenever the app becomes active (a Mac app
/// stays running, so its scene never "returns to the foreground"); the Mac's resign
/// restarts the time-in-app clock. (A separate modifier keeps ContentView's body within
/// the type checker's budget.)
private struct RatingPromptTriggers: ViewModifier {
    let moment: () -> Void
    let appBecameActive: () -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .onReceive(NotificationCenter.default.publisher(for: .ratingMomentDidOccur)) { _ in moment() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                appBecameActive()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                RatingsManager.shared.noteResignedActive()
            }
        #else
        content
            .onReceive(NotificationCenter.default.publisher(for: .ratingMomentDidOccur)) { _ in moment() }
        #endif
    }
}

#if os(macOS)
/// The Mac's stand-in for "returned to the foreground". A Mac app keeps running with
/// its scene `.active` when the user switches away, closes and reopens the window, or
/// the Mac sleeps, so the `scenePhase` hooks never refresh anything there (3.9: scores
/// stayed stale until relaunch). This refreshes on activation and wake, drops the
/// socket on sleep (it dies silently and took up to 75s to notice), and checks every
/// five minutes while a window is on screen, so games that start later still connect.
private struct MacForegroundRefresh: ViewModifier {
    let viewModel: GameViewModel

    private static let tick = Timer.publish(every: 5 * 60, on: .main, in: .common).autoconnect()

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                resume()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                viewModel.suspendWebSocketForBackground()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                resume()
            }
            .onReceive(Self.tick) { _ in
                guard NSApp.isActive || NSApp.windows.contains(where: {
                    $0.isVisible && $0.occlusionState.contains(.visible)
                }) else { return }
                resume()
            }
    }

    /// Same as the iOS foreground path: throttled (a live-only refresh inside two
    /// minutes of the last full fetch), never shows the loading state over data.
    private func resume() {
        viewModel.refreshOnForegroundIfNeeded()
        viewModel.ensureWebSocketConnected()
    }
}
#endif

/// Runs `action` when the last sheet closes (iOS; a separate modifier keeps
/// ContentView's body within the type checker's budget).
private struct OnSheetsCleared: ViewModifier {
    let isClear: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            // At launch (the action waits a moment and re-checks for a sheet).
            .task { action() }
            .onChange(of: isClear) { _, clear in
                if clear { action() }
            }
        #else
        content
        #endif
    }
}

/// The Pro ask at a Live Activity moment (iOS): a game just went onto the Lock
/// Screen from Follow, or the app came back while one is running (auto-follow and
/// Big Games start them by push). Waits a beat so the activity is seen first, and
/// only asks when no other sheet is up. A separate modifier keeps ContentView's
/// body within the type checker's budget.
private struct LiveActivityUpsellTriggers: ViewModifier {
    let canPresent: () -> Bool
    let present: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        #if canImport(ActivityKit) && os(iOS)
        content
            .onReceive(NotificationCenter.default.publisher(for: .liveActivityStartedFromApp)) { _ in
                consider(.liveActivityStarted, after: .seconds(2.5))
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { consider(.liveActivityRunning, after: .seconds(1.5)) }
            }
            // A cold launch arrives already active; give the launch sheets time to claim it.
            .task { consider(.liveActivityRunning, after: .seconds(3)) }
        #else
        content
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    private func consider(_ trigger: UpsellTrigger, after delay: Duration) {
        guard !SubscriptionManager.shared.isPro else { return }
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard UIApplication.shared.applicationState == .active,
                  canPresent(),
                  LiveActivityUpsellPolicy.hasStylableActivityRunning else { return }
            UpsellCoordinator.shared.requestLiveActivityMoment(trigger, present: present)
        }
    }
    #endif
}

#if os(macOS)
enum MacSidebarItem: Hashable {
    case games          // All Sports
    case liveNow
    case favorites
    case sport(SportType)
    case team(String)   // favorite team id
    case injuries       // the injury report, in place of the board
    case fantasy        // the Fantasy hub, in place of the board
}

/// Small pulsing red dot signalling live activity (respects Reduce Motion).
///
/// The pulse is a Core Animation layer animation, not a SwiftUI
/// `repeatForever`: SwiftUI drives those from the main thread every frame,
/// which re-laid out the whole sidebar List at display rate (~10% CPU idle).
struct LivePulseDot: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> PulseDotView { PulseDotView() }

    func updateNSView(_ view: PulseDotView, context: Context) {
        view.setPulsing(!reduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PulseDotView, context: Context) -> CGSize? {
        CGSize(width: 7, height: 7)
    }

    final class PulseDotView: NSView {
        private let dot = CALayer()
        private var isPulsing: Bool?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            dot.backgroundColor = NSColor(Color.appLive).cgColor
            layer?.addSublayer(dot)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            dot.frame = bounds
            dot.cornerRadius = min(bounds.width, bounds.height) / 2
        }

        func setPulsing(_ pulsing: Bool) {
            guard pulsing != isPulsing else { return }
            isPulsing = pulsing
            dot.removeAllAnimations()
            guard pulsing else { return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.6
            scale.toValue = 1.0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.45
            fade.toValue = 1.0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.8
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.isRemovedOnCompletion = false
            dot.add(group, forKey: "pulse")
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                dot.backgroundColor = NSColor(Color.appLive).cgColor
            }
        }
    }
}
#endif

struct ContentView: View {
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.requestReview) private var requestReview
    /// A rating check waiting out the time-in-app floor (`RatingPromptDecision.wait`).
    @State private var pendingReviewCheck: Task<Void, Never>?

    @State var shouldShowSettings: Bool = false

    @State private var sheetType: SheetType? = nil

    @State var shouldShowSportsCalProAlert: Bool = false
    @State private var showPaywall: Bool = false

    @State var teamString: String? = ""

    @Environment(UserDefaultStorage.self) private var storage
    @Environment(Favorites.self) private var favorites

    @Environment(GameViewModel.self) private var viewModel

    @State var calendarShowFavoritesOnly: Bool = false
    @State private var selectedTab: Int = 0
    @State private var spotlightGameID: String?
    @State private var spotlightCalendarDate: Date?
    /// Nav path for the Browse stack so a Spotlight team tap can push TeamDetailView.
    /// Everything pushed onto this stack must be value-based (`Team`, `BrowseRoute`):
    /// a view-destination `NavigationLink` below a path-driven push makes SwiftUI
    /// push the team twice.
    @State private var browseTeamPath = NavigationPath()
    /// The notification primer was considered this launch.
    @State private var primerOffered = false

    #if os(macOS)
    @State private var sidebarSelection: MacSidebarItem? = ContentView.debugStartSidebar ?? .games
    #if os(macOS)
    /// Sports set to "only my teams" that none of the user's teams has a game in.
    /// Cached: the sidebar re-renders on every live tick.
    @State private var emptyFavoritesOnlySports: Set<SportType> = []
    /// The sidebar warning whose fix-it popover is open.
    @State private var emptyNoteSport: SportType?
    @State private var pickTeamsSport: SportType?
    #endif
    @Environment(\.openWindow) private var openWindow
    #endif

    private var showStaleBanner: Bool {
        viewModel.showsStaleBanner
    }

    private var showOfflinePlaceholder: Bool {
        viewModel.showsOfflinePlaceholder
    }

    @ViewBuilder
    private var offlinePlaceholder: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: .appSpace4) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                Text("You're offline")
                    .font(.title3.weight(.semibold))
                Text("Connect to the internet to load games.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") { viewModel.getInfo() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.appSpace5)
        }
    }

    /// Relative "x min ago" label from the model's last-success timestamp.
    private var staleAgoLabel: String {
        guard let last = viewModel.lastSuccessfulFetch else { return "earlier" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: last, relativeTo: Date())
    }

    var body: some View {
        mainNavigation
            .safeAreaInset(edge: .top) {
                if showStaleBanner {
                    StaleDataBanner(
                        lastUpdatedAgo: staleAgoLabel,
                        isOffline: viewModel.isOffline,
                        retryAction: { viewModel.getInfo() }
                    )
                    .padding(.horizontal, .appSpace3)
                    .padding(.top, 4)
                    .background(Color.appBackground)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if storage.showGameCountHUD {
                    GameCountHUD()
                        .environment(viewModel)
                        .environment(storage)
                        .allowsHitTesting(true)
                }
            }
            .overlay {
                if showOfflinePlaceholder {
                    offlinePlaceholder
                        .transition(.opacity)
                }
            }
            .animation(.default, value: showOfflinePlaceholder)
            .refreshable {
                // Await the fetch so the pull-to-refresh spinner stays up until the
                // data has actually arrived (getInfo() returns immediately).
                await viewModel.refresh()
            }
            // Keep team-page "alert me for every game" notifications in step with the
            // schedule: new fixtures get scheduled, moved ones retimed. Also on every
            // foreground (below) — a reschedule doesn't change the game count, and games
            // drift into the scheduling window day by day.
            .task(id: viewModel.totalGames?.count ?? 0) {
                reconcileTeamAlerts()
                // The launch check runs before the feed loads, so a favorite's
                // win can only be seen once games arrive.
                requestReviewIfEligible()
            }
            .modifier(AlertRegistrationTriggers(reconcile: reconcileTeamAlerts, proStatusChanged: proStatusChanged,
                                                customAlertsChanged: syncCustomAlerts))
            .alert("Scoreline Pro", isPresented: $shouldShowSportsCalProAlert) {
                Button("Subscribe") { sheetType = .paywall }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This feature requires Scoreline Pro")
            }
            .sheet(item: $sheetType) { sheetType in
                switch sheetType {
                case .settings:
                    #if os(iOS)
                    SettingsView(sheetType: $sheetType)
                        .environment(storage)
                        .environment(viewModel)
                    #else
                    EmptyView()
                    #endif
                case .onboarding:
                    OnboardingPage(sheetType: $sheetType)
                        .environment(storage)
                        .environment(viewModel)
                        .environment(favorites)
                        // A downward scroll on the teams page used to throw the whole
                        // flow away mid-way; Skip is the way out.
                        .interactiveDismissDisabled()
                        .onDisappear { RatingsManager.shared.noteInterruption() }
                case .calendar(let eventGame):
                    #if os(iOS)
                    if let game = eventGame {
                        makeCalendarEvent(game: game)
                    }
                    #else
                    EmptyView()
                    #endif
                case .detail:
                    DetailView()
                case .listDetail(let listGames, let liveGames):
                    ListDetailView(listGames: listGames, liveGames: liveGames, sheetType: $sheetType)
                        .environment(storage)
                        .environment(viewModel)
                        .environment(favorites)
                        .presentationDetents([.medium, .large])
                case .paywall:
                    SubscriptionSheet(subscriptionPresented: $showPaywall)
                case .whatsNew(let release):
                    WhatsNewSheet(release: release, onOpen: openFromWhatsNew)
                        .environment(storage)
                        .environment(viewModel)
                        .onDisappear { RatingsManager.shared.noteInterruption() }
                case .notificationPrimer:
                    NotificationPrimerSheet()
                        .onDisappear { RatingsManager.shared.noteInterruption() }
                case .trialSummary(let summary):
                    TrialSummarySheet(summary: summary)
                        .onDisappear { RatingsManager.shared.noteInterruption() }
                }
            }
            .onChange(of: showPaywall) { _, newValue in
                if !newValue { sheetType = nil }
            }
            // The notification primer waits until the launch sheets (What's New,
            // the paywall) are gone, so the system prompt never covers them.
            .modifier(OnSheetsCleared(isClear: sheetType == nil, action: offerNotificationPrimer))
            .modifier(LiveActivityUpsellTriggers(canPresent: { sheetType == nil }, present: { sheetType = .paywall }))
            .modifier(TrialSummaryTriggers(canPresent: { sheetType == nil }, present: { sheetType = .trialSummary($0) }))
            #if os(iOS)
            // "Get Pro on iPhone" on the watch: show the paywall now if we're in front,
            // else on the next foreground (below).
            .onReceive(NotificationCenter.default.publisher(for: .watchRequestedPaywall)) { _ in
                if scenePhase == .active, sheetType == nil, PhoneWatchSyncService.shared.takePendingPaywallRequest() {
                    sheetType = .paywall
                }
            }
            #endif
            .onChange(of: scenePhase) { oldPhase, newPhase in
                if newPhase == .active {
                    // Throttled (skips if the last fetch was < 2 min ago) and runs as a
                    // background refresh, so a quick app-switch doesn't flash the
                    // loading state or re-download the whole schedule.
                    viewModel.refreshOnForegroundIfNeeded()
                    viewModel.ensureWebSocketConnected()
                    #if os(iOS)
                    if sheetType == nil, PhoneWatchSyncService.shared.takePendingPaywallRequest() {
                        sheetType = .paywall
                    }
                    #endif
                    reconcileTeamAlerts()
                    // Returning to the app after a win (e.g. a Live Activity
                    // just ended) is the happiest moment to ask (after a beat).
                    RatingsManager.shared.noteBecameActive()
                    requestReviewIfEligible()
                } else {
                    RatingsManager.shared.noteResignedActive()
                }
            }
            .onChange(of: storage.hiddenCompetitions) { _, _ in
                viewModel.filterSports()
            }
            .modifier(RefiltersOnBasketballSwitches(storage: storage, viewModel: viewModel))
            .onChange(of: storage.shouldShowWorldCup) { _, _ in
                viewModel.filterSports(force: true)
                viewModel.reconcileWorldCupFollows()
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSyncManager.didApplyRemoteUpdateNotification)) { _ in
                viewModel.filterSports()
            }
            .onChange(of: storage.debugMode) { _, _ in
                viewModel.updateLiveData()
            }
            .onAppear {
                // The launch flow belongs to the first window only; a second
                // window (Split View, a popped-out game) opens straight to content.
                LaunchOnce.run("launchFlow") {
                    Perf.event("mainWindowAppear")
                    WidgetCenter.shared.reloadAllTimelines()
                    // Post-update notes take the launch (no rating prompt on top of
                    // them); fresh installs get onboarding instead. Marked seen on
                    // show so a force-quit doesn't bring it back.
                    RatingsManager.shared.noteBecameActive()
                    if let whatsNew = WhatsNewStore.releaseForLaunch(
                        isFreshInstall: viewModel.appStorage.shouldShowOnboarding
                    ) {
                        WhatsNewStore.markSeen()
                        RatingsManager.shared.noteInterruption()
                        MonetizationTelemetry.whatsNewShown(version: whatsNew.version)
                        sheetType = .whatsNew(whatsNew)
                    } else {
                        requestReviewIfEligible()
                        if viewModel.appStorage.shouldShowOnboarding {
                            sheetType = .onboarding
                        }
                    }
                    // Check if launched via OpenSportIntent
                    checkIntentOpenSport()
                    #if DEBUG
                    // `-ForcePaywall YES` opens the paywall at launch, even for Pro
                    // users, so the sheet can be checked without a gate. Pass a trigger
                    // instead (`-ForcePaywall theme`) to see the contextual version.
                    if let force = UserDefaults.standard.string(forKey: "ForcePaywall") {
                        if let trigger = UpsellTrigger(rawValue: force) {
                            UpsellCoordinator.shared.noteDirectOpen(trigger)
                        }
                        sheetType = .paywall
                    }
                    #endif
                }
            }
            // Explicit upgrade taps from deeply nested surfaces (the ad card)
            // present the paywall in this window only.
            .environment(\.requestPaywall, RequestPaywallAction { sheetType = .paywall })
            #if os(macOS)
            .modifier(MainWindowPaywallRouting { sheetType = .paywall })
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .openGameFromNotification), perform: openGameFromNotification)
            .onAppear(perform: openPendingNotificationGame)
            .onReceive(NotificationCenter.default.publisher(for: .favoritesDidChange)) { _ in
                // One-time activation signal — emitted here (app target) rather
                // than in Favorites, which also compiles into watch/widget where
                // the telemetry helper (and Sentry) aren't available.
                let players = favorites.players
                Task { await GolfAlertRegistrar.sync(players: players, storage: storage) }
                // Game Alerts for "my teams" follow the favorites.
                syncCustomAlerts()
                // Once per install: the helper owns the "didEmitFirstFavorite" flag.
                if !favorites.teamIDs.isEmpty {
                    MonetizationTelemetry.activationFirstFavorite()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .liveActivityStartedFromApp)) { _ in
                MonetizationTelemetry.firstLiveActivity(source: "follow")
                ProUsageLedger.observeForeground()
            }
            #if os(macOS)
            .modifier(MacForegroundRefresh(viewModel: viewModel))
            #endif
            .modifier(RatingPromptTriggers(moment: requestReviewAfterMoment, appBecameActive: {
                RatingsManager.shared.noteBecameActive()
                requestReviewIfEligible()
            }))
            .onOpenURL { url in
                handleDeepLink(url)
            }
            #if os(iOS)
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                handleSpotlightActivity(activity)
            }
            #endif
    }

    /// Once per launch at most: the notification primer for undecided users who
    /// are past onboarding, when no other sheet is up.
    private func offerNotificationPrimer() {
        guard !primerOffered, !viewModel.appStorage.shouldShowOnboarding else { return }
        primerOffered = true
        Task { @MainActor in
            guard await NotificationPrimer.shouldOffer() else { return }
            try? await Task.sleep(for: .seconds(1))
            guard sheetType == nil else { primerOffered = false; return }
            NotificationPrimer.markShown()
            sheetType = .notificationPrimer
        }
    }

    /// A What's New button: Fantasy or Injuries, in Browse (the Mac sidebar).
    private func openFromWhatsNew(_ destination: WhatsNewDestination) {
        sheetType = nil
        #if os(macOS)
        sidebarSelection = destination == .fantasy ? .fantasy : .injuries
        #else
        browseTeamPath = NavigationPath([destination == .fantasy ? BrowseRoute.fantasy : BrowseRoute.injuries])
        selectedTab = 2
        #endif
    }

    /// Browse › Fantasy (the Fantasy sidebar item on the Mac): `scoreline://fantasy`,
    /// the App Store in-app event's link.
    private func openFantasy() {
        dismissSheetForNavigation()
        #if os(macOS)
        browseTeamPath = NavigationPath()
        sidebarSelection = .fantasy
        #else
        browseTeamPath = NavigationPath([BrowseRoute.fantasy])
        selectedTab = 2
        #endif
    }

    /// A league's bracket in Browse (`scoreline://bracket/<id>`, the Playoff Picture
    /// widget). On the Mac it's pushed over whatever the sidebar shows.
    private func openPlayoffBracket(_ league: Leagues) {
        dismissSheetForNavigation()
        browseTeamPath = NavigationPath([BrowseRoute.playoffBracket(league)])
        #if !os(macOS)
        selectedTab = 2
        #endif
    }

    /// A sheet would cover the screen a link opens. Onboarding stays: it has to finish.
    private func dismissSheetForNavigation() {
        if let sheetType, case .onboarding = sheetType { return }
        sheetType = nil
    }

    /// A tapped game notification opens that game, in one window only:
    /// the active one, or (on a cold launch, before any is active) the
    /// first to claim it a moment later.
    private func openGameFromNotification(_ note: Notification) {
        guard let eventID = note.userInfo?["eventID"] as? String else { return }
        let token = note.userInfo?["token"] as? String ?? eventID
        openGame(eventID: eventID, fixture: note.userInfo?["fixture"] as? GameLinkFixture, token: token)
    }

    /// A notification tapped before this window was listening (a cold launch).
    private func openPendingNotificationGame() {
        guard let request = PendingGameOpen.take() else { return }
        openGame(eventID: request.eventID, fixture: request.fixture, token: request.token)
    }

    /// Opens a game's detail from a notification, a Live Activity, a widget or a link.
    ///
    /// Live alerts and activities often carry an ESPN id that only the live feed shares,
    /// while schedule rows carry TheSportsDB ids; `fixture` (the teams, from newer pushes
    /// and from links) finds the game under its other id, including once it has finished.
    /// A cold launch has neither feed yet, so the id gets a few seconds to resolve. One
    /// that never does just leaves the Games tab showing, rather than "Game not found".
    private func openGame(eventID: String, fixture: GameLinkFixture?, token: String) {
        // They came to see a game: no Live Activity prompt on top of it.
        UpsellCoordinator.shared.noteGameOpenedExternally()
        let open = {
            guard SceneEventClaim.claim(token) else { return }
            dismissSheetForNavigation()
            #if !os(macOS)
            selectedTab = 0
            #endif
            Task { @MainActor in
                var askedHistory = false
                for attempt in 0..<24 {
                    if let game = viewModel.game(forEventID: eventID, fixture: fixture) {
                        #if os(macOS)
                        // Mac gives a game its own detail window rather than switching
                        // the main window's page.
                        openWindow(id: "game-detail", value: game.id)
                        #else
                        spotlightGameID = game.id
                        #endif
                        return
                    }
                    // Past the first couple of seconds (the live feed's turn), an id still
                    // unknown may be an older game: ask the history once the schedule is in.
                    if attempt >= 4, !askedHistory, viewModel.totalGames != nil {
                        askedHistory = true
                        await viewModel.loadHistoricalGame(eventID: eventID)
                        continue
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        if scenePhase == .active {
            open()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: open)
        }
    }

    // MARK: - Platform Navigation

    @ViewBuilder
    private var mainNavigation: some View {
        #if os(macOS)
        NavigationSplitView {
            macSidebar
        } detail: {
            macDetail
        }
        #else
        TabView(selection: $selectedTab) {
            NavigationStack {
                DayPage(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, spotlightGameID: $spotlightGameID)
                    .environment(viewModel)
                    .environment(storage)
                    .environment(favorites)
                .navigationTitle("Scoreline")
                .toolbar { settingsToolbarItem }
                .navigationDestination(for: Team.self) { team in
                    TeamDetailView(team: team)
                        .environment(viewModel)
                        .environment(favorites)
                }
            }
            .tabItem {
                Label("Games", systemImage: "sportscourt")
            }
            .tag(0)

            #if os(iOS)
            NavigationStack {
                CalendarPage(sheetType: $sheetType, showFavoritesOnly: $calendarShowFavoritesOnly, spotlightDate: $spotlightCalendarDate)
                    .environment(viewModel)
                    .environment(favorites)
                    .environment(storage)
                    .navigationTitle("Scoreline")
                    .navigationDestination(for: Team.self) { team in
                        TeamDetailView(team: team)
                            .environment(viewModel)
                            .environment(favorites)
                    }
                    .toolbar {
                        settingsToolbarItem
                        ToolbarItem {
                            Button {
                                calendarShowFavoritesOnly.toggle()
                            } label: {
                                Image(systemName: calendarShowFavoritesOnly ? "star.fill" : "star")
                                    .foregroundColor(calendarShowFavoritesOnly ? .yellow : .gray)
                            }
                            .accessibilityLabel(calendarShowFavoritesOnly ? String(localized: "Show all teams") : String(localized: "Show favorites only"))
                        }
                    }
            }
            .tabItem {
                Label("Calendar", systemImage: "calendar")
            }
            .tag(1)
            #endif

            // Experimental — disabled. Re-enable to explore the timeline-style day view.
            // NavigationStack {
            //     DayTimelineView(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert)
            //         .environment(viewModel)
            //         .environment(storage)
            //         .environment(favorites)
            //         .navigationTitle("Timeline")
            //         .toolbar { settingsToolbarItem }
            // }
            // .tabItem {
            //     Label("Timeline", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
            // }
            // .tag(3)

            NavigationStack(path: $browseTeamPath) {
                BrowsePage()
                    .environment(viewModel)
                    .environment(storage)
                    .environment(favorites)
                .navigationTitle("Scoreline")
                .toolbar { settingsToolbarItem }
                .navigationDestination(for: Team.self) { team in
                    TeamDetailView(team: team)
                        .environment(viewModel)
                        .environment(favorites)
                }
                .navigationDestination(for: BrowseRoute.self) { route in
                    switch route {
                    case .teams:
                        TeamsListView()
                            .environment(viewModel)
                            .environment(favorites)
                    case .injuries:
                        InjuriesView()
                            .environment(favorites)
                    case .injury(let id, let name):
                        InjuryRouteView(id: id, name: name)
                            .environment(favorites)
                    case .fantasy:
                        FantasyHubView()
                            .environment(favorites)
                    case .sport(let sport):
                        BrowseSportView(sport: sport)
                            .environment(viewModel)
                            .environment(storage)
                            .environment(favorites)
                    case .playoffBracket(let league):
                        PlayoffBracketScreen(league: league)
                            .environment(viewModel)
                            .environment(favorites)
                    }
                }
            }
            .tabItem {
                Label("Browse", systemImage: "rectangle.grid.2x2")
            }
            #if os(iOS)
            .tag(2)
            #else
            .tag(1)
            #endif
        }
        #endif
    }

    #if os(macOS)
    /// Store screenshots: `-MacStartSidebar fantasy|injuries|live|favorites` opens
    /// the Mac window on that page. Debug builds only.
    private static var debugStartSidebar: MacSidebarItem? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "MacStartSidebar") {
        case "fantasy": return .fantasy
        case "injuries": return .injuries
        case "live": return .liveNow
        case "favorites": return .favorites
        default: return nil
        }
        #else
        return nil
        #endif
    }
    #endif

    // MARK: - macOS Sidebar

    #if os(macOS)
    private var macSidebar: some View {
        List(selection: $sidebarSelection) {
            Section {
                Label("All Sports", systemImage: "sportscourt")
                    .tag(MacSidebarItem.games)
                sidebarScopeRow("Live Now", systemImage: "dot.radiowaves.left.and.right",
                                count: viewModel.liveEvents.count, isLive: true)
                    .tag(MacSidebarItem.liveNow)
                sidebarScopeRow("Favorites", systemImage: "star.fill",
                                count: favoritesTodayCount, tint: .yellow)
                    .tag(MacSidebarItem.favorites)
                sidebarScopeRow("Injuries", systemImage: "cross.case.fill", count: 0, tint: .red)
                    .tag(MacSidebarItem.injuries)
                sidebarScopeRow("Fantasy", systemImage: "football.fill", count: 0, tint: Color.app(.nfl))
                    .tag(MacSidebarItem.fantasy)
            }

            Section("Sports") {
                ForEach(storage.enabledSports, id: \.self) { sport in
                    sidebarSportRow(sport)
                        .tag(MacSidebarItem.sport(sport))
                }
            }

            Section("My Teams") {
                if sidebarFavoriteTeams.isEmpty {
                    favoritesNudge
                } else {
                    ForEach(sidebarFavoriteTeams, id: \.idTeam) { team in
                        if let id = team.idTeam {
                            sidebarTeamRow(team)
                                .tag(MacSidebarItem.team(id))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Scoreline")
        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        .sheet(item: $pickTeamsSport) { sport in
            FollowTeamsSheet(sport: sport)
                .environment(viewModel)
                .environment(storage)
                .environment(favorites)
        }
        .task(id: FavoritesOnlyKey(version: storage.preferenceVersion,
                                   follows: favorites.teamIDs.count + favorites.legacyTeamNames.count,
                                   games: viewModel.totalGames?.count ?? 0)) {
            emptyFavoritesOnlySports = Set(SportType.allCases.filter { sport in
                storage.favoritesOnly(for: sport)
                    && !FavoriteReach.hasGames(in: sport, viewModel: viewModel, favorites: favorites)
            })
        }
    }

    private struct FavoritesOnlyKey: Equatable {
        var version: Int
        var follows: Int
        var games: Int
    }

    private var favoritesTodayCount: Int {
        viewModel.gamesWithTeams(for: Date()).filter { favorites.contains($0.game) }.count
    }

    private var sidebarFavoriteTeams: [Team] {
        favorites.teamIDs
            .compactMap { TeamsManager.shared.team(byID: $0) }
            .sorted { ($0.strTeam ?? "") < ($1.strTeam ?? "") }
    }

    /// Shown in the "My Teams" section when the user follows no teams yet — a
    /// gentle prompt explaining how to populate it.
    private var favoritesNudge: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "star.circle.fill")
                .foregroundStyle(.yellow)
                .imageScale(.large)
            VStack(alignment: .leading, spacing: 2) {
                Text("Follow your teams")
                    .font(.subheadline.weight(.medium))
                Text("Tap the ☆ on any game to keep its team here for quick access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    private func sidebarScopeRow(_ title: String, systemImage: String, count: Int,
                                 isLive: Bool = false, tint: Color? = nil) -> some View {
        HStack {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint ?? (isLive ? Color.appLive : Color.appInkSoft))
            }
            Spacer()
            if isLive, count > 0 {
                HStack(spacing: 4) {
                    LivePulseDot()
                    Text("\(count)")
                        .font(.appFootnote.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(Color.appLive)
            } else if count > 0 {
                Text("\(count)")
                    .font(.appFootnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sidebarTeamRow(_ team: Team) -> some View {
        let next = team.idTeam.flatMap { viewModel.nextGame(forTeamID: $0) }
        return HStack(spacing: 8) {
            sidebarTeamBadge(team.strTeamBadge)
            VStack(alignment: .leading, spacing: 1) {
                Text(team.strTeam ?? String(localized: "Team"))
                    .lineLimit(1)
                if let next, let date = next.standardDate {
                    Text(Calendar.current.isDateInToday(date)
                         ? date.formatted(date: .omitted, time: .shortened)
                         : date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        // System caption, not the mono design-system footnote:
                        // sidebar subtitles read as native macOS text.
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func sidebarTeamBadge(_ badge: String?) -> some View {
        Group {
            if let badge, let url = URL(string: badge) {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fit)
                } placeholder: {
                    Image(systemName: "shield.fill").foregroundStyle(.tertiary)
                }
            } else {
                Image(systemName: "shield.fill").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 20, height: 20)
    }

    private func sidebarSportRow(_ sport: SportType) -> some View {
        HStack {
            Label {
                Text(sport.displayName)
            } icon: {
                Image(systemName: sport.systemImage)
                    .foregroundStyle(Color.app(sport))
            }
            Spacer()
            if emptyFavoritesOnlySports.contains(sport) {
                Button {
                    emptyNoteSport = sport
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .imageScale(.small)
                }
                .buttonStyle(.plain)
                .help("Showing only your teams, and none of them has \(sport.displayName) games coming up. Click to fix.")
                .popover(isPresented: Binding(
                    get: { emptyNoteSport == sport },
                    set: { if !$0 { emptyNoteSport = nil } }
                ), arrowEdge: .trailing) {
                    EmptyFavoritesNote(
                        text: FavoriteReach.emptyNote(sport.displayName, sport: sport),
                        pickTeams: {
                            emptyNoteSport = nil
                            pickTeamsSport = sport
                        },
                        showAllGames: {
                            emptyNoteSport = nil
                            setFavoritesOnly(sport, false)
                        },
                        pickTitle: FavoriteReach.pickTitle(sport)
                    )
                    .padding(14)
                    .frame(width: 280)
                }
            } else if storage.favoritesOnly(for: sport) {
                Text("MY TEAMS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .help("Showing only your teams' \(sport.displayName) games")
            }
            if let count = viewModel.liveGameCountsBySport[sport], count > 0 {
                HStack(spacing: 3) {
                    Circle()
                        .fill(Color.appLive)
                        .frame(width: 5, height: 5)
                    Text("\(count) LIVE")
                        // System caption, not the mono design-system footnote.
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(Color.appLive)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.appLive.opacity(0.12), in: Capsule())
            }
        }
        .contextMenu {
            Picker("Games", selection: Binding(
                get: { storage.favoritesOnly(for: sport) },
                set: { setFavoritesOnly(sport, $0) }
            )) {
                Text("All Games").tag(false)
                Text(FavoriteReach.hasTeams(sport) ? String(localized: "Only My Teams") : String(localized: "Only Who I Follow")).tag(true)
            }
            .pickerStyle(.inline)
            Divider()
            Button(FavoriteReach.pickTitle(sport)) { pickTeamsSport = sport }
        }
    }

    private func setFavoritesOnly(_ sport: SportType, _ value: Bool) {
        storage.setFavoritesOnly(sport, value: value)
        storage.bumpPreferenceVersion()
        viewModel.filterSports()
    }

    @ViewBuilder
    private var macDetail: some View {
        // Every sidebar selection drives the day board, scoped by the chosen
        // filter (all / live / favorites / sport / team). The board itself is
        // the same DayPage; only its `macScope` changes.
        NavigationStack(path: $browseTeamPath) {
            Group {
                if sidebarSelection == .injuries {
                    InjuriesView()
                } else if sidebarSelection == .fantasy {
                    FantasyHubView()
                } else {
                    DayPage(
                        shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert,
                        spotlightGameID: $spotlightGameID,
                        dayScope: dayScope(for: sidebarSelection ?? .games)
                    )
                }
            }
            .environment(viewModel)
            .environment(storage)
            .environment(favorites)
            .navigationTitle(macDetailTitle)
            .toolbar {
                if case .team(let id) = sidebarSelection ?? .games,
                   let team = TeamsManager.shared.team(byID: id) {
                    ToolbarItem {
                        Button {
                            browseTeamPath = NavigationPath([team])
                        } label: {
                            Label("Team Page", systemImage: "info.circle")
                        }
                        .help("Schedule, standings and roster for \(team.strTeam ?? String(localized: "this team"))")
                    }
                }
                if case .sport(let sport) = sidebarSelection ?? .games {
                    ToolbarItem {
                        Button {
                            browseTeamPath = NavigationPath([BrowseRoute.sport(sport)])
                        } label: {
                            Label("Browse \(sport.displayName)", systemImage: "square.grid.2x2")
                        }
                        .help("Every league, standings and the full season for \(sport.displayName)")
                    }
                }
                ToolbarItem {
                    Button {
                        browseTeamPath = NavigationPath([BrowseRoute.teams])
                    } label: {
                        Label("All Teams", systemImage: "person.3")
                    }
                    .help("Browse and follow any team")
                }
            }
            .navigationDestination(for: Team.self) { team in
                TeamDetailView(team: team)
                    .environment(viewModel)
                    .environment(favorites)
            }
            .navigationDestination(for: BrowseRoute.self) { route in
                switch route {
                case .teams:
                    TeamsListView()
                        .environment(viewModel)
                        .environment(favorites)
                case .injuries:
                    InjuriesView()
                        .environment(favorites)
                case .injury(let id, let name):
                    InjuryRouteView(id: id, name: name)
                        .environment(favorites)
                case .fantasy:
                    FantasyHubView()
                        .environment(favorites)
                case .sport(let sport):
                    BrowseSportView(sport: sport)
                        .environment(viewModel)
                        .environment(storage)
                        .environment(favorites)
                case .playoffBracket(let league):
                    PlayoffBracketScreen(league: league)
                        .environment(viewModel)
                        .environment(favorites)
                }
            }
        }
        // A new sidebar scope starts from its board, not a team page left open.
        .onChange(of: sidebarSelection) { _, _ in browseTeamPath = NavigationPath() }
    }

    private func dayScope(for item: MacSidebarItem) -> DayScope {
        switch item {
        case .games:        return .all
        case .liveNow:      return .liveNow
        case .favorites:    return .favorites
        case .sport(let s): return .sport(s)
        case .team(let id): return .team(id)
        case .injuries:     return .all
        case .fantasy:      return .all
        }
    }

    private var macDetailTitle: String {
        switch sidebarSelection ?? .games {
        case .games:        return String(localized: "All Sports")
        case .liveNow:      return String(localized: "Live Now")
        case .favorites:    return String(localized: "Favorites")
        case .sport(let s): return s.displayName
        case .team(let id): return TeamsManager.shared.team(byID: id)?.strTeam ?? String(localized: "Team")
        case .injuries:     return String(localized: "Injuries")
        case .fantasy:      return String(localized: "Fantasy")
        }
    }
    #endif

    /// Subscribing (or lapsing) changes which alerts fire: the team and golfer
    /// allowances, and whether running Live Activities buzz.
    private func proStatusChanged() {
        reconcileTeamAlerts()
        #if canImport(ActivityKit) && os(iOS)
        viewModel.reRegisterAllActivityTokens()
        #endif
    }

    private func reconcileTeamAlerts() {
        // Followed golfers' alerts are pushed too; following is the opt-in.
        let players = favorites.players
        Task { await GolfAlertRegistrar.sync(players: players, storage: storage) }
        syncCustomAlerts()
        let teamIDs = storage.teamAlertTeamIDs
        guard let games = viewModel.totalGames, !games.isEmpty else { return }
        // Server-pushed soccer match alerts follow the same team list. Runs even with
        // no teams left, so turning the last one off unregisters.
        Task { await SoccerAlertRegistrar.sync(games: games, storage: storage, isPro: SubscriptionManager.shared.isPro) }
        guard !teamIDs.isEmpty else { return }
        TeamAlertScheduler.reconcile(games: games, teamIDs: teamIDs,
                                     isPro: SubscriptionManager.shared.isPro)
    }

    /// Player and Game Alerts and followed games: re-sent when they change, weekly, on
    /// a new push token, and when Pro status changes (all of which land here). The Mac
    /// syncs too, so a game followed from its toolbar alerts there.
    private func syncCustomAlerts() {
        let games = viewModel.totalGames
        let teamIDs = favorites.teamIDs
        Task { await CustomAlertRegistrar.sync(games: games, favoriteTeamIDs: teamIDs) }
    }

    // MARK: - Deep Link Handling

    /// Handles Spotlight search result taps.
    private func handleSpotlightActivity(_ activity: NSUserActivity) {
        guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }

        if identifier.hasPrefix("game-") {
            let eventID = String(identifier.dropFirst("game-".count))
            spotlightGameID = eventID
            selectedTab = 0
        } else if identifier.hasPrefix("team-") {
            let name = String(identifier.dropFirst("team-".count))
            if let team = TeamsManager.shared.team(byNameOrAlias: name) {
                browseTeamPath = NavigationPath([team])
                selectedTab = 2
            } else {
                // Team not in cache — fall back to the favorites-filtered games view.
                calendarShowFavoritesOnly = true
                selectedTab = 0
            }
        } else if let (id, name) = SpotlightIndexer.injury(fromIdentifier: identifier) {
            browseTeamPath = NavigationPath([BrowseRoute.injury(id: id, name: name)])
            selectedTab = 2
        } else if identifier.hasPrefix("date-") {
            let dateString = String(identifier.dropFirst("date-".count))
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            if let date = formatter.date(from: dateString) {
                spotlightCalendarDate = date
                selectedTab = 1
            }
        }
    }

    /// Routes an incoming link: a widget or Live Activity tap (`scoreline://game/<id>`,
    /// and `sportscal://` from widgets built before 3.6), the App Store event's
    /// `scoreline://fantasy`, or a universal link (shared game / World Cup bracket).
    /// The bracket route surfaces World Cup content (full hub-screen routing would need
    /// threading DayPage's `worldCupHubPresented` binding up to here).
    private func handleDeepLink(_ url: URL) {
        switch AppLink.parse(url) {
        case .game(let id, let fixture):
            // One window per tap: every open window hears the URL.
            openGame(eventID: id, fixture: fixture, token: "link-\(url.absoluteString)-\(Date().timeIntervalSince1970.rounded())")
        case .fantasy:
            openFantasy()
        case .playoffBracket(let leagueID):
            if let league = Leagues(rawValue: leagueID), league.hasPlayoffBracket {
                openPlayoffBracket(league)
            }
        case .worldCupBracket:
            storage.shouldShowWorldCup = true
            storage.recomputeEnabledSports()
            viewModel.filterSports(force: true)
            selectedTab = 0
        case .none:
            break
        }
    }

    /// Asks for an App Store rating at a happy moment: a followed team's win, a Live
    /// Activity that just went final, game details read on a few days, a fantasy win
    /// (see `RatingMoment`). Always the system prompt, decided by `RatingsPolicy.decide`:
    /// only after the user has been in the app a little while (a check that comes too
    /// early waits and looks again), never over a sheet or during onboarding, never
    /// within half an hour of What's New, the paywall or a primer, never while the feed
    /// is offline or stale, and within Apple's 3-in-365-days with 30 days between asks.
    ///
    /// Called at launch, when the feed loads, on every foreground (on the Mac, when the
    /// app becomes active) and right after a moment; repeat calls are cheap no-ops.
    private func requestReviewIfEligible() {
        let ratings = RatingsManager.shared
        #if canImport(ActivityKit) && os(iOS)
        // Ended by the server's final push and still on the Lock Screen; one the user
        // stopped or swiped away is dismissed and no longer listed.
        for activity in Activity<LiveSportActivityAttributes>.activities
        where RatingsPolicy.isNormalLiveActivityEnd(isEnded: activity.activityState == .ended,
                                                    status: activity.content.state.status) {
            ratings.noteLiveActivityFinished(eventID: activity.attributes.eventID)
        }
        #endif
        let winEventID = ratings.recentFavoriteWinEventID(in: viewModel.totalGames ?? [], favorites: favorites)
        if let winEventID { ratings.noteFavoriteWin(eventID: winEventID) }
        let moment = ratings.currentMoment(favoriteWinEventID: winEventID)
        let context = ratings.context(moment: moment, launches: viewModel.appStorage.launches,
                                      isActive: isAppActiveForReview, isCovered: isReviewCovered,
                                      hasProblem: viewModel.showsOfflinePlaceholder || viewModel.showsStaleBanner)
        switch RatingsPolicy.decide(context) {
        case .ask(let moment):
            pendingReviewCheck?.cancel()
            ratings.recordPrompt(for: moment)
            requestReview()
        case .wait(let seconds):
            pendingReviewCheck?.cancel()
            pendingReviewCheck = Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds + 0.5))
                guard !Task.isCancelled else { return }
                requestReviewIfEligible()
            }
        case .skip:
            break
        }
    }

    /// The window is frontmost: the scene is active (iOS), the app is active (Mac).
    private var isAppActiveForReview: Bool {
        #if os(macOS)
        NSApp.isActive && scenePhase == .active
        #else
        scenePhase == .active
        #endif
    }

    /// A sheet or alert is up, or onboarding hasn't finished.
    private var isReviewCovered: Bool {
        sheetType != nil || shouldShowSportsCalProAlert || viewModel.appStorage.shouldShowOnboarding
    }

    /// A moment from deeper in the app (a game detail closed, the fantasy hub): give the
    /// screen a beat to settle, then ask if nothing's covering it.
    private func requestReviewAfterMoment() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            requestReviewIfEligible()
        }
    }

    /// Checks if the app was opened via OpenSportIntent and switches to that sport.
    private func checkIntentOpenSport() {
        let defaults = UserDefaults(suiteName: "group.Komodo.SportsCal")
        guard let sportRaw = defaults?.string(forKey: "intentOpenSport") else { return }
        defaults?.removeObject(forKey: "intentOpenSport")

        if let sportType = SportType(rawValue: sportRaw) {
            storage.switchTo(sportType: sportType)
            viewModel.filterSports(force: true)
            selectedTab = 0
        }
    }

    #if os(iOS)
    @ToolbarContentBuilder
    private var settingsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                shouldShowSettings = true
                sheetType = .settings
            } label: {
                Image(systemName: "gear")
            }
        }
    }
    #endif

    #if os(iOS)
    func makeCalendarEvent(game: Game) -> CalendarRepresentable {
        let eventStore = EKEventStore()
        AppLogger.calendar.info("Making calendar event for game \(game.strAwayTeam) @ \(game.strHomeTeam)")
        let event = EKEvent(eventStore: eventStore)
        // Race weekends: "Dutch Grand Prix — Race" at the Race's start, not FP1's.
        event.title = game.eventTitle()
        if let gameDate = game.eventStartDate() ?? game.standardDate {
            event.startDate = gameDate
            event.endDate = gameDate.afterHoursFromNow(hours: game.eventDurationHours())
        }
        return CalendarRepresentable(eventStore: eventStore, event: event)
    }
    #endif
}

#Preview {
    ContentView()
        .environment(UserDefaultStorage())
        .environment(Favorites())
        .environment(GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites()))
}
/// Re-syncs server-side alert registrations when the push token arrives or Pro status
/// changes. Kept out of `ContentView.body`'s modifier chain, which is already at the
/// edge of what the type checker finishes in time on macOS.
private struct AlertRegistrationTriggers: ViewModifier {
    let reconcile: () -> Void
    let proStatusChanged: () -> Void
    let customAlertsChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .apnsDeviceTokenDidUpdate)) { _ in
                reconcile()
            }
            .onChange(of: SubscriptionManager.shared.isPro) { _, _ in
                proStatusChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: .customAlertRulesDidChange)) { _ in
                customAlertsChanged()
            }
    }
}

/// Re-filters when the basketball league switches (NBA / WNBA / college) change. They
/// live in Settings, which has no view model to re-filter with.
private struct RefiltersOnBasketballSwitches: ViewModifier {
    let storage: UserDefaultStorage
    let viewModel: GameViewModel
    @State private var last: BasketballPreference?

    func body(content: Content) -> some View {
        content.onChange(of: storage.preferenceVersion) { _, _ in
            let basketball = storage.basketballPreference
            guard basketball != last else { return }
            last = basketball
            viewModel.filterSports()
        }
    }
}
