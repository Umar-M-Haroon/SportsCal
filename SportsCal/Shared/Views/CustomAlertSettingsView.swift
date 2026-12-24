//
//  CustomAlertSettingsView.swift
//  SportsCal
//
//  Settings → Player & Game Alerts: the followed players' alerts (edit or delete)
//  and Game Alerts, a toggle per late-game situation for each sport, covering the
//  user's favorite teams or every game of the league. Game Alerts are Pro: free
//  users see them locked, with a preview of what one looks like.
//

import SwiftUI
import SportsCalModel

/// The Settings row that opens Player & Game Alerts.
struct CustomAlertsSettingsSection: View {
    @Environment(Favorites.self) private var favorites

    var body: some View {
        Section {
            NavigationLink {
                CustomAlertSettingsView()
            } label: {
                HStack {
                    Label("Player & Game Alerts", systemImage: "bell.badge")
                    Spacer()
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Text("Know the moment your player scores or a game gets tight.")
        }
    }

    private var summary: String {
        let players = favorites.followedPlayers.count
        let situations = CustomAlertStore.shared.situationPrefs.hasAny
        switch (players, situations) {
        case (0, false): return ""
        case (0, true): return String(localized: "Game alerts on")
        case (1, _): return String(localized: "1 player")
        default: return "\(players) players"
        }
    }
}

struct CustomAlertSettingsView: View {
    @Environment(Favorites.self) private var favorites

    @State private var editing: PlayerRef?
    @State private var showPaywall = false

    private var store: CustomAlertStore { .shared }
    private var isPro: Bool { SubscriptionManager.shared.isPro }
    private var allowsSituations: Bool { store.limits.allowsSituations }

    var body: some View {
        Form {
            playersSection
            if !allowsSituations {
                lockedPreviewSection
            }
            ForEach(CustomAlertCatalog.situationSports, id: \.self) { sport in
                situationSection(sport)
            }
        }
        .navigationTitle("Player & Game Alerts")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(item: $editing) { player in
            PlayerAlertSheet(player: player)
                .environment(favorites)
        }
        .sheet(isPresented: $showPaywall) {
            SubscriptionSheet(subscriptionPresented: $showPaywall)
        }
    }

    // MARK: Player Alerts

    private var playersSection: some View {
        Section {
            if favorites.followedPlayers.isEmpty {
                Text("Tap a player in a game's box score or Key Players to follow them and pick what to hear about.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(favorites.followedPlayers) { player in
                Button {
                    editing = player
                } label: {
                    playerRow(player)
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                for index in offsets {
                    let player = favorites.followedPlayers[index]
                    store.removeRules(forAthlete: player.athleteID)
                    favorites.unfollow(athleteID: player.athleteID)
                }
            }
        } header: {
            Text("Player Alerts")
        } footer: {
            if !isPro {
                Text("Free includes one player with one alert. Scoreline Pro covers every player you follow, with as many alerts as you like.")
            }
        }
    }

    private func playerRow(_ player: PlayerRef) -> some View {
        let rules = store.rules(forAthlete: player.athleteID)
        let paused = rules.contains(where: store.isPaused)
        return HStack(spacing: 12) {
            Image(systemName: player.sport.systemImage)
                .foregroundStyle(player.sport.color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.name).foregroundStyle(.primary)
                Text(rules.isEmpty ? String(localized: "Following, no alerts") : CustomAlertCatalog.summary(of: rules, sport: player.sport))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if paused {
                Label("Paused", systemImage: "pause.circle")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Paused: over the free limit")
            }
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    // MARK: Game Alerts

    private var lockedPreviewSection: some View {
        Section {
            CustomAlertPreviewCard(
                title: String(localized: "Lakers vs Celtics: one-possession game, under 2 minutes"),
                detail: String(localized: "4th Quarter · Celtics 104, Lakers 102")
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            Button {
                requestPro()
            } label: {
                Label("Unlock Game Alerts with Scoreline Pro", systemImage: "lock.open")
            }
        } header: {
            Text("Game Alerts")
        } footer: {
            Text("Get a heads-up when a game gets tight: crunch time, the tying run at the plate, a pulled goalie. No Live Activity needed.")
        }
    }

    private func situationSection(_ sport: SportType) -> some View {
        let prefs = store.situationPrefs
        let league = AlertRule.mainLeague(for: sport)
        let leagueName = league.map { "\($0)".uppercased() } ?? sport.displayName
        return Section {
            if allowsSituations {
                Picker("Games", selection: Binding(
                    get: { prefs.coversAllGames(sport) },
                    set: { store.setCoversAllGames(sport, $0) }
                )) {
                    Text("My Teams").tag(false)
                    Text("All \(leagueName)").tag(true)
                }
                .pickerStyle(.segmented)
            }
            ForEach(CustomAlertCatalog.situations(for: sport), id: \.self) { kind in
                situationToggle(kind, sport: sport, isOn: prefs.isOn(kind, sport: sport))
            }
        } header: {
            Label(sport.displayName, systemImage: sport.systemImage)
        } footer: {
            if allowsSituations, !prefs.coversAllGames(sport), !prefs.enabledKinds(sport: sport).isEmpty {
                Text("For \(leagueName) games your favorite teams play.")
            }
        }
    }

    @ViewBuilder
    private func situationToggle(_ kind: ClutchMoment.Kind, sport: SportType, isOn: Bool) -> some View {
        if allowsSituations {
            Toggle(isOn: Binding(
                get: { isOn },
                set: { on in
                    store.setSituation(kind, sport: sport, on: on)
                    if on {
                        MonetizationTelemetry.customAlertRuleCreated(kind: .gameSituation, sport: sport)
                        NotificationManager.requestNotificationAccessIfNeeded()
                    }
                }
            )) {
                situationLabel(kind)
            }
        } else {
            Button {
                requestPro()
            } label: {
                HStack {
                    situationLabel(kind)
                    Spacer()
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Requires Scoreline Pro")
        }
    }

    private func situationLabel(_ kind: ClutchMoment.Kind) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(CustomAlertCatalog.title(kind))
            Text(CustomAlertCatalog.detail(kind))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func requestPro() {
        MonetizationTelemetry.customAlertCapHit(kind: .gameSituation)
        MonetizationTelemetry.gateHit(.customAlerts)
        UpsellCoordinator.shared.requestExplicit(.customAlertCap) {
            showPaywall = true
        }
    }
}

/// A mock lock-screen banner for the locked Game Alerts preview.
struct CustomAlertPreviewCard: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bell.badge.fill")
                .font(.footnote)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.appAccent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("SCORELINE")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("now")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Example alert: \(title). \(detail)")
    }
}

// MARK: - Followed games

/// Settings → Notifications: the games this install follows ("Follow this game"),
/// each with its moments, swipe to unfollow. Hidden when there are none.
struct FollowedGamesSettingsSection: View {
    private var store: CustomAlertStore { .shared }

    var body: some View {
        let rules = store.gameRules.sorted { ($0.game?.startTime ?? 0) < ($1.game?.startTime ?? 0) }
        if !rules.isEmpty {
            Section {
                ForEach(rules) { rule in
                    FollowedGameRow(rule: rule, isPaused: store.isPaused(rule))
                }
                .onDelete { offsets in
                    for index in offsets { store.unfollowGame(ruleID: rules[index].id) }
                }
            } header: {
                Text("Followed Games")
            } footer: {
                Text("Follow a game from its bell button or by pressing and holding it. Games drop off this list once they're over.")
            }
        }
    }
}

private struct FollowedGameRow: View {
    let rule: AlertRule
    let isPaused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: rule.sport.systemImage)
                .foregroundStyle(rule.sport.color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                if let game = rule.game {
                    Text(GameFollowRules.matchup(game, sport: rule.sport))
                    Text(game.startDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(GameFollowRules.summary(rule))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isPaused {
                Label("Paused", systemImage: "pause.circle")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Paused: needs Scoreline Pro")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The game detail toolbar's bell: opens the follow sheet for Pro, the paywall for
/// free. Hidden for games that can't be followed (individual sports, finals) and
/// while the server doesn't support following.
struct GameFollowToolbarButton: View {
    let game: Game

    @State private var showSheet = false
    @State private var showPaywall = false

    private var store: CustomAlertStore { .shared }

    var body: some View {
        let rule = store.gameRule(for: game)
        if store.canFollowGames, rule != nil || GameFollowRules.canFollow(game) {
            Button {
                if SubscriptionManager.shared.canUse(.customAlerts) {
                    showSheet = true
                } else {
                    GameFollowPaywall.request { showPaywall = true }
                }
            } label: {
                Label(rule == nil ? String(localized: "Follow Game") : String(localized: "Following Game"),
                      systemImage: rule == nil ? "bell" : "bell.fill")
            }
            .help(rule == nil ? String(localized: "Get alerts for this game") : String(localized: "Change this game's alerts"))
            .sheet(isPresented: $showSheet) {
                GameFollowSheet(game: game)
            }
            .sheet(isPresented: $showPaywall) {
                SubscriptionSheet(subscriptionPresented: $showPaywall)
            }
        }
    }
}

/// For a game's context menu: "Follow Game" (every moment), then a toggle per
/// moment and "Stop Following". Free users get the paywall.
struct GameFollowMenu: View {
    let game: Game

    @Environment(\.requestPaywall) private var requestPaywall

    private var store: CustomAlertStore { .shared }

    var body: some View {
        let rule = store.gameRule(for: game)
        if store.canFollowGames, rule != nil || GameFollowRules.canFollow(game) {
            if !SubscriptionManager.shared.canUse(.customAlerts) {
                Button {
                    GameFollowPaywall.request { requestPaywall() }
                } label: {
                    Label("Follow Game (Pro)", systemImage: "bell")
                }
            } else if let rule {
                Menu {
                    let moments = Set(rule.moments ?? [])
                    ForEach(GameAlertMoment.allCases, id: \.self) { moment in
                        Toggle(moment.title(sport: rule.sport), isOn: Binding(
                            get: { moments.contains(moment) },
                            set: { on in
                                var updated = moments
                                if on { updated.insert(moment) } else { updated.remove(moment) }
                                store.setGameFollow(game, moments: updated)
                            }
                        ))
                    }
                    Divider()
                    Button(role: .destructive) {
                        store.unfollowGame(ruleID: rule.id)
                    } label: {
                        Label("Stop Following", systemImage: "bell.slash")
                    }
                } label: {
                    Label("Following Game", systemImage: "bell.fill")
                }
            } else {
                Button {
                    store.setGameFollow(game, moments: Set(GameAlertMoment.allCases))
                    GameFollowPaywall.followed(game)
                } label: {
                    Label("Follow Game", systemImage: "bell")
                }
            }
        }
    }
}

/// The follow sheet: a toggle per moment, Follow / Save, Stop Following.
struct GameFollowSheet: View {
    let game: Game

    @Environment(\.dismiss) private var dismiss
    @State private var moments: Set<GameAlertMoment>

    private var store: CustomAlertStore { .shared }
    private var sport: SportType { game.sportType ?? .basketball }

    init(game: Game) {
        self.game = game
        let existing = CustomAlertStore.shared.gameRule(for: game)?.moments
        _moments = State(initialValue: Set(existing ?? GameAlertMoment.allCases))
    }

    private var isFollowing: Bool { store.gameRule(for: game) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(game.matchupTitle)
                            .font(.headline)
                        if let date = game.standardDate {
                            Text(date, format: .dateTime.weekday(.wide).month().day().hour().minute())
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    ForEach(GameAlertMoment.allCases, id: \.self) { moment in
                        Toggle(isOn: Binding(
                            get: { moments.contains(moment) },
                            set: { on in
                                if on { moments.insert(moment) } else { moments.remove(moment) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(moment.title(sport: sport))
                                Text(moment.detail(sport: sport))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Notify me when")
                } footer: {
                    Text("Alerts come from Scoreline's servers, so you don't need a Live Activity running. If one is, it covers the close finish itself.")
                }

                if isFollowing {
                    Section {
                        Button("Stop Following This Game", role: .destructive) {
                            store.setGameFollow(game, moments: [])
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Game Alerts")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isFollowing ? String(localized: "Save") : String(localized: "Follow")) {
                        let wasFollowing = isFollowing
                        store.setGameFollow(game, moments: moments)
                        if !wasFollowing, !moments.isEmpty { GameFollowPaywall.followed(game) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!isFollowing && moments.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 380)
        #endif
    }
}

/// Telemetry and permission plumbing shared by the follow entry points.
enum GameFollowPaywall {
    static func request(present: () -> Void) {
        MonetizationTelemetry.customAlertCapHit(kind: .game)
        MonetizationTelemetry.gateHit(.customAlerts)
        UpsellCoordinator.shared.requestExplicit(.customAlertCap, present: present)
    }

    static func followed(_ game: Game) {
        if let sport = game.sportType {
            MonetizationTelemetry.customAlertRuleCreated(kind: .game, sport: sport)
        }
        NotificationManager.requestNotificationAccessIfNeeded()
    }
}
