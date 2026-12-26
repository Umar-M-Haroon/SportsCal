//
//  MenuBarLabel.swift
//  SportsCal
//

#if os(macOS)
import SwiftUI
import SportsCalModel

// MARK: - Preferences

/// Which live games the menu bar label rotates through (Settings › General › Menu Bar).
enum MenuBarRotation: String, CaseIterable, Identifiable {
    case favoritesThenAll
    case allLive
    case favoritesOnly
    case followed
    case iconOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .favoritesThenAll: String(localized: "Favorites, then all live games")
        case .allLive: String(localized: "All live games")
        case .favoritesOnly: String(localized: "Favorite teams only")
        case .followed: String(localized: "Followed games only")
        case .iconOnly: String(localized: "Just the icon")
        }
    }
}

/// What the label shows when there's nothing to rotate through.
enum MenuBarIdleDisplay: String, CaseIterable, Identifiable {
    case nextFavorite
    case todayCount
    case icon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nextFavorite: String(localized: "Countdown to your next favorite")
        case .todayCount: String(localized: "Number of games today")
        case .icon: String(localized: "Just the icon")
        }
    }
}

enum MenuBarPrefs {
    static let rotationKey = "menuBar.rotation"
    static let intervalKey = "menuBar.interval"
    static let idleKey = "menuBar.whenIdle"
    static let showsClockKey = "menuBar.showsClock"
    static let followedKey = "menuBar.followedGameIDs"
    static let pinnedKey = "menuBar.pinnedGameID"
    /// Whether the menu bar extra is in the menu bar at all. On unless turned off in
    /// Settings or onboarding.
    static let isShownKey = "menuBar.isShown"

    static let intervals: [Double] = [3, 5, 10, 20, 30]
}

/// Games followed for the menu bar: the Mac's "Follow", since it has no Live
/// Activities. Stored as comma-separated game ids in `menuBar.followedGameIDs`.
enum MenuBarFollows {
    /// Older follows fall off past this; finished games never rotate anyway.
    private static let limit = 50

    static func ids(_ raw: String) -> [String] {
        raw.split(separator: ",").map(String.init)
    }

    static func contains(_ id: String, in raw: String) -> Bool {
        ids(raw).contains(id)
    }

    static func toggled(_ id: String, in raw: String) -> String {
        var list = ids(raw)
        if let index = list.firstIndex(of: id) {
            list.remove(at: index)
        } else {
            list.append(id)
        }
        return list.suffix(limit).joined(separator: ",")
    }

    /// The live games the label rotates through for `rotation`. A pinned live game
    /// takes the label to itself (unless the label is set to the icon).
    static func rotatingGames(
        rotation: MenuBarRotation,
        live: [GameWithTeams],
        isFavorite: (Game) -> Bool,
        followedRaw: String,
        pinnedID: String
    ) -> [GameWithTeams] {
        if rotation == .iconOnly { return [] }
        if !pinnedID.isEmpty, let pinned = live.first(where: { $0.game.id == pinnedID }) {
            return [pinned]
        }
        switch rotation {
        case .iconOnly:
            return []
        case .allLive:
            return live
        case .favoritesOnly:
            return live.filter { isFavorite($0.game) }
        case .favoritesThenAll:
            let favorites = live.filter { isFavorite($0.game) }
            return favorites.isEmpty ? live : favorites
        case .followed:
            let followed = Set(ids(followedRaw))
            return live.filter { followed.contains($0.game.id) }
        }
    }
}

// MARK: - Label

/// The MenuBarExtra label. Reads the view model itself rather than taking values
/// computed in the App's scene body: SwiftUI doesn't reliably re-run a scene body
/// for the menu bar label when observed models change, which froze the label on
/// whatever the last unrelated update produced (a live game stuck on 1').
struct MenuBarStatusLabel: View {
    let viewModel: GameViewModel
    let favorites: Favorites
    let subscriptionManager: SubscriptionManager

    @AppStorage(MenuBarPrefs.pinnedKey) private var pinnedID = ""
    @AppStorage(MenuBarPrefs.rotationKey) private var rotation: MenuBarRotation = .favoritesThenAll
    @AppStorage(MenuBarPrefs.intervalKey) private var interval: Double = 5
    @AppStorage(MenuBarPrefs.idleKey) private var idle: MenuBarIdleDisplay = .nextFavorite
    @AppStorage(MenuBarPrefs.showsClockKey) private var showsClock = true
    @AppStorage(MenuBarPrefs.followedKey) private var followedRaw = ""

    var body: some View {
        let isPro = subscriptionManager.isPro
        let showsGames = isPro && rotation != .iconOnly
        MenuBarLabel(
            games: isPro ? MenuBarFollows.rotatingGames(
                rotation: rotation,
                live: viewModel.liveEventsWithTeams,
                isFavorite: { favorites.contains($0) },
                followedRaw: followedRaw,
                pinnedID: pinnedID
            ) : [],
            upcomingFavorite: showsGames ? {
                let liveIDs = Set(viewModel.liveEvents.map(\.id))
                return viewModel.todayFavoriteGamesWithTeams.first { gwt in
                    guard let d = gwt.game.standardDate else { return false }
                    return d > Date() && !liveIDs.contains(gwt.game.id)
                }
            }() : nil,
            todayCount: showsGames ? viewModel.todayGames.count : 0,
            interval: interval,
            idleDisplay: idle,
            showsClock: showsClock
        )
    }
}


struct MenuBarLabel: View {
    /// Already filtered and ordered by `MenuBarFollows.rotatingGames`.
    let games: [GameWithTeams]
    let upcomingFavorite: GameWithTeams?
    let todayCount: Int
    let interval: Double
    let idleDisplay: MenuBarIdleDisplay
    let showsClock: Bool

    @State private var tick = 0
    /// Drives the countdown. The label only redraws when its inputs change, so
    /// without this "in 20m" stays frozen until the next schedule refresh.
    @State private var now = Date()

    var body: some View {
        content
            // Only ticks while there's more than one game to show, so an idle menu
            // bar costs nothing.
            .task(id: RotationKey(interval: interval, rotates: games.count > 1)) {
                guard games.count > 1 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(max(interval, 1)))
                    if Task.isCancelled { break }
                    tick += 1
                }
            }
            // Ticks once a minute, on the minute, only while a countdown is showing.
            .task(id: showsCountdown) {
                guard showsCountdown else { return }
                while !Task.isCancelled {
                    now = Date()
                    let intoMinute = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                    try? await Task.sleep(for: .seconds(60 - intoMinute + 0.05))
                }
            }
    }

    private var showsCountdown: Bool {
        games.isEmpty && idleDisplay == .nextFavorite && upcomingFavorite != nil
    }

    private struct RotationKey: Equatable {
        let interval: Double
        let rotates: Bool
    }

    // The menu bar draws a label's first Text (and Image) only, so each state is a
    // single Text with any symbol interpolated into it.
    @ViewBuilder
    private var content: some View {
        if !games.isEmpty {
            Text(liveText(games[tick % games.count]))
                .monospacedDigit()
        } else if idleDisplay == .nextFavorite, let upcoming = upcomingFavorite,
                  let gameDate = upcoming.game.standardDate, gameDate > now {
            Text(upcomingText(upcoming, gameDate: gameDate))
                .monospacedDigit()
        } else if idleDisplay != .icon, todayCount > 0 {
            Text("\(Image(systemName: "sportscourt.fill")) \(todayCount)")
                .monospacedDigit()
        } else {
            Image(systemName: "sportscourt.fill")
        }
    }

    private func liveText(_ gwt: GameWithTeams) -> String {
        let game = gwt.game
        var text: String
        if game.isIndividualSport {
            let name = Team.shortCode(strTeamShort: gwt.homeTeam?.strTeamShort, name: game.strHomeTeam, idTeam: gwt.homeTeam?.idTeam)
            if let leader = game.resolvedLeaderboard.first {
                text = "\(name) \(leader.score)"
            } else {
                text = name
            }
        } else {
            let awaySeed = game.awaySeed.map { "(\($0)) " } ?? ""
            let homeSeed = game.homeSeed.map { "(\($0)) " } ?? ""
            let away = awaySeed + Team.shortCode(strTeamShort: gwt.awayTeam?.strTeamShort, name: game.strAwayTeam, idTeam: gwt.awayTeam?.idTeam)
            let home = homeSeed + Team.shortCode(strTeamShort: gwt.homeTeam?.strTeamShort, name: game.strHomeTeam, idTeam: gwt.homeTeam?.idTeam)
            if let awayScore = game.compactScore(home: false), let homeScore = game.compactScore(home: true) {
                text = "\(away) \(awayScore) - \(home) \(homeScore)"
            } else {
                text = "\(away) @ \(home)"
            }
        }
        if showsClock, let status = game.displayStatus, !status.isEmpty {
            text += " · \(status)"
        }
        return text
    }

    private func upcomingText(_ gwt: GameWithTeams, gameDate: Date) -> String {
        let remaining = gameDate.timeIntervalSince(now)
        let name = Team.shortCode(strTeamShort: gwt.homeTeam?.strTeamShort, name: gwt.game.strHomeTeam, idTeam: gwt.homeTeam?.idTeam)
        if remaining > 6 * 3600 {
            return "⭑ \(name) \(Self.shortTimeFormatter.string(from: gameDate))"
        }
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        return hours > 0 ? String(localized: "⭑ \(name) in \(hours)h \(minutes)m") : String(localized: "⭑ \(name) in \(minutes)m")
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        // Compact "7:30p" where the locale uses a 12-hour clock; "19:30" elsewhere.
        f.setLocalizedDateFormatFromTemplate("jmm")
        if f.dateFormat.contains("a") {
            f.dateFormat = "h:mma"
            f.amSymbol = "a"
            f.pmSymbol = "p"
        }
        return f
    }()
}

// MARK: - Pro marking

/// The menu bar's live scores are Pro. Free users see a "Pro" badge on its
/// settings and follow button, and either opens the paywall.
@MainActor
enum MenuBarPro {
    /// Shows the paywall in a main window (the Settings window, game windows and
    /// the menu bar have no paywall of their own).
    ///
    /// Closes the menu bar panel first: left open, it kept key status and
    /// StoreKit's purchase sheet had no window to attach to, so purchases started
    /// from the menu bar came back cancelled. Exactly one main window shows the
    /// paywall (the frontmost); with none open (the user closed it and kept the
    /// app in the menu bar), one is opened and shows it when it appears.
    static func requestPaywall(openWindow: OpenWindowAction) {
        closeMenuBarPanel()
        NSApp.activate()
        UpsellCoordinator.shared.noteDirectOpen(.menuBar)
        if let window = MainWindows.frontmost() {
            window.makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .requestPaywall, object: window)
        } else {
            MainWindows.paywallPending = true
            openWindow(id: MainWindows.sceneID)
        }
    }

    /// The `MenuBarExtra(.window)` panel has no public dismiss; it's SwiftUI's
    /// `MenuBarExtraWindow`, which reopens normally from the status item.
    private static func closeMenuBarPanel() {
        for window in NSApp.windows where window.isVisible
            && String(describing: type(of: window)).contains("MenuBarExtra") {
            window.orderOut(nil)
        }
    }
}

/// On a main window: presents the paywall for requests from the menu bar,
/// Settings or a game window (none has a paywall of its own). A request is
/// addressed to one main window, so only that one presents it.
struct MainWindowPaywallRouting: ViewModifier {
    var present: () -> Void
    @State private var hostWindow: NSWindow?

    func body(content: Content) -> some View {
        content
            .background(HostWindowReader { window in
                hostWindow = window
                MainWindows.register(window)
                // Opened by a paywall request made while no main window was open.
                if window != nil, MainWindows.takePendingPaywall() { present() }
            })
            .onReceive(NotificationCenter.default.publisher(for: .requestPaywall)) { note in
                let target = (note.object as? NSWindow) ?? MainWindows.frontmost()
                if target == nil || target === hostWindow { present() }
            }
    }
}

/// The Mac's main (ContentView) windows, so a paywall request from outside them
/// lands in exactly one.
@MainActor
enum MainWindows {
    static let sceneID = "main"
    private static var windows: [WeakWindow] = []
    /// Set when the paywall was asked for with no main window open; the next
    /// main window to appear presents it.
    static var paywallPending = false

    private struct WeakWindow { weak var window: NSWindow? }

    static func register(_ window: NSWindow?) {
        windows.removeAll { $0.window == nil }
        guard let window, !windows.contains(where: { $0.window === window }) else { return }
        windows.append(WeakWindow(window: window))
    }

    static func contains(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return windows.contains { $0.window === window }
    }

    /// The main window nearest the front (`orderedWindows` is front to back).
    static func frontmost() -> NSWindow? {
        let live = windows.compactMap(\.window).filter(\.isVisible)
        return NSApp.orderedWindows.first { w in live.contains { $0 === w } } ?? live.first
    }

    static func takePendingPaywall() -> Bool {
        defer { paywallPending = false }
        return paywallPending
    }
}

struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.appAccent))
            .accessibilityLabel("Scoreline Pro")
    }
}

// MARK: - Follow button (game and race pages)

/// "Menu Bar" in a Mac game page's action row: follows the game so the label
/// shows it while live ("Followed games only"). Pro, like the label; a free user
/// sees it with a Pro badge and gets the paywall.
struct MenuBarFollowButton: View {
    let game: Game
    @AppStorage(MenuBarPrefs.followedKey) private var followedRaw = ""
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !isGameCompleted(game) {
            let isPro = subscriptionManager.isPro
            let isFollowing = isPro && MenuBarFollows.contains(game.id, in: followedRaw)
            Button {
                if isPro {
                    followedRaw = MenuBarFollows.toggled(game.id, in: followedRaw)
                } else {
                    MenuBarPro.requestPaywall(openWindow: openWindow)
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: isFollowing ? "menubar.rectangle" : "menubar.arrow.up.rectangle")
                        .font(.title3)
                        .foregroundColor(isFollowing ? .appAccent : .secondary)
                        .overlay(alignment: .topTrailing) {
                            if !isPro { ProBadge().offset(x: 16, y: -6) }
                        }
                    Text(isFollowing ? String(localized: "In Menu Bar") : String(localized: "Menu Bar"))
                        .font(.caption2)
                        .foregroundColor(isFollowing ? .appAccent : .secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .help(!isPro ? "Live scores in the menu bar are part of Scoreline Pro"
                  : isFollowing ? "Stop following in the menu bar" : "Follow this game in the menu bar")
        }
    }
}

// MARK: - Settings

/// Settings › General › Menu Bar.
struct MenuBarSettingsSection: View {
    @AppStorage(MenuBarPrefs.rotationKey) private var rotation: MenuBarRotation = .favoritesThenAll
    @AppStorage(MenuBarPrefs.intervalKey) private var interval: Double = 5
    @AppStorage(MenuBarPrefs.idleKey) private var idle: MenuBarIdleDisplay = .nextFavorite
    @AppStorage(MenuBarPrefs.showsClockKey) private var showsClock = true
    @AppStorage(MenuBarPrefs.followedKey) private var followedRaw = ""
    @AppStorage(MenuBarPrefs.isShownKey) private var isShown = true
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let isPro = subscriptionManager.isPro
        Section {
            Toggle("Show Scoreline in the menu bar", isOn: $isShown)
            if !isPro {
                HStack {
                    Text("Live scores in your menu bar are part of Scoreline Pro.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Upgrade…") { MenuBarPro.requestPaywall(openWindow: openWindow) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Group {
                Picker("Show", selection: $rotation) {
                    ForEach(MenuBarRotation.allCases) { Text($0.title).tag($0) }
                }
                if rotation != .iconOnly {
                    Picker("Switch games every", selection: $interval) {
                        ForEach(MenuBarPrefs.intervals, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Toggle("Show the game clock", isOn: $showsClock)
                    Picker("When nothing's live", selection: $idle) {
                        ForEach(MenuBarIdleDisplay.allCases) { Text($0.title).tag($0) }
                    }
                }
                if rotation == .followed, !followedRaw.isEmpty {
                    Button("Unfollow All Games") { followedRaw = "" }
                }
            }
            .disabled(!isPro || !isShown)
        } header: {
            HStack(spacing: 6) {
                Text("Menu Bar")
                ProBadge()
            }
        } footer: {
            Text(footer(isPro: isPro))
        }
    }

    private func footer(isPro: Bool) -> String {
        if !isPro { return String(localized: "Without Pro, the menu bar shows only the Scoreline icon.") }
        if rotation == .followed {
            return String(localized: "Follow a game with Menu Bar on its page, or right-click it in the menu bar list. A pinned game always shows.")
        }
        return String(localized: "A game pinned from the menu bar list always shows on its own.")
    }
}
#endif
