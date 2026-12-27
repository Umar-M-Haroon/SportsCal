//
//  WatchOnboardingView.swift
//  SportsCalWatch
//
//  First-launch set-up on the watch: pick sports, then (optionally) teams to follow.
//  Works with no iPhone in reach; whatever the iPhone has already synced is preselected,
//  and later syncs from the phone take over as usual.
//

import SwiftUI
import SportsCalModel

struct WatchOnboardingView: View {
    @Environment(WatchViewModel.self) private var viewModel
    @Binding var isPresented: Bool

    @State private var selectedSports: Set<SportType> = []
    @State private var selectedTeams: Set<String> = []
    @State private var path: [Step] = []

    enum Step: Hashable { case teams }

    var body: some View {
        NavigationStack(path: $path) {
            WatchSportPickerList(selection: $selectedSports) {
                VStack(spacing: 4) {
                    Text("Pick Your Sports")
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .foregroundStyle(WatchTokens.ink)
                    Text("Select the sports you follow")
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(WatchTokens.inkSoft)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            } footer: {
                Button(hasTeamSports ? String(localized: "Next") : String(localized: "Get Started")) {
                    if hasTeamSports { path.append(.teams) } else { finish() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSports.isEmpty)
                .handGestureShortcut(.primaryAction, isEnabled: !selectedSports.isEmpty)
            }
            .navigationDestination(for: Step.self) { _ in
                WatchTeamSportsList(sports: teamSports, selection: $selectedTeams) {
                    Button(selectedTeams.isEmpty ? String(localized: "Skip") : String(localized: "Done")) {
                        finish()
                    }
                    .buttonStyle(.borderedProminent)
                    .handGestureShortcut(.primaryAction)
                }
                .navigationTitle("Your Teams")
            }
        }
        .onAppear {
            guard selectedSports.isEmpty else { return }
            // Preselect what the iPhone already synced; a fresh watch starts empty.
            if viewModel.hasSyncedSportPreferences { selectedSports = viewModel.enabledSports }
            selectedTeams = viewModel.favoriteTeams
        }
    }

    private var teamSports: [SportType] {
        SportType.allCases.filter { selectedSports.contains($0) && $0.hasTeams }
    }

    private var hasTeamSports: Bool { !teamSports.isEmpty }

    private func finish() {
        viewModel.applySetup(sports: selectedSports, favorites: selectedTeams)
        isPresented = false
    }
}

// MARK: - Sports

/// A checklist of every sport with a header above and a button below (onboarding).
struct WatchSportPickerList<Header: View, Footer: View>: View {
    @Binding var selection: Set<SportType>
    @ViewBuilder var header: Header
    @ViewBuilder var footer: Footer

    var body: some View {
        List {
            header
                .listRowBackground(Color.clear)
            ForEach(SportType.allCases, id: \.self) { sport in
                WatchCheckRow(
                    title: sport.watchName,
                    systemImage: sport.widgetSystemImage,
                    accent: WatchTokens.sport(sport),
                    lines: 1,
                    isOn: selection.contains(sport)
                ) {
                    if selection.contains(sport) { selection.remove(sport) } else { selection.insert(sport) }
                }
            }
            footer
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }
}

/// A full-width row that toggles: icon, title, and a check when on. The whole row is
/// the tap target.
struct WatchCheckRow: View {
    let title: String
    let systemImage: String
    var accent: Color = .accentColor
    var onSymbol = "checkmark.circle.fill"
    var offSymbol = "circle"
    /// Team names may wrap to two lines; sport names shrink to stay on one.
    var lines = 2
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(accent)
                    .frame(minWidth: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.body, design: .rounded).weight(isOn ? .semibold : .regular))
                    .foregroundStyle(WatchTokens.ink)
                    .lineLimit(lines)
                    .minimumScaleFactor(lines == 1 ? 0.7 : 0.85)
                Spacer(minLength: 4)
                Image(systemName: isOn ? onSymbol : offSymbol)
                    .foregroundStyle(isOn ? accent : WatchTokens.inkFaint)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: WatchTokens.hit)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Teams

/// The team sports to pick teams from, each opening its league-grouped team list.
/// Onboarding and Settings › Favorites share it.
struct WatchTeamSportsList<Footer: View>: View {
    let sports: [SportType]
    @Binding var selection: Set<String>
    @ViewBuilder var footer: Footer

    var body: some View {
        List {
            if sports.isEmpty {
                Text("Turn on a team sport to follow teams.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(WatchTokens.inkSoft)
                    .listRowBackground(Color.clear)
            }
            ForEach(sports, id: \.self) { sport in
                NavigationLink {
                    WatchTeamPickerView(sport: sport, selection: $selection)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: sport.widgetSystemImage)
                            .foregroundStyle(WatchTokens.sport(sport))
                            .frame(minWidth: 22)
                            .accessibilityHidden(true)
                        Text(sport.watchName)
                            .font(.system(.body, design: .rounded))
                        Spacer(minLength: 4)
                    }
                    .frame(minHeight: WatchTokens.hit)
                }
            }
            if !selection.isEmpty {
                Text("\(selection.count) teams followed")
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(WatchTokens.inkSoft)
                    .listRowBackground(Color.clear)
            }
            footer
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }
}

extension WatchTeamSportsList where Footer == EmptyView {
    init(sports: [SportType], selection: Binding<Set<String>>) {
        self.init(sports: sports, selection: selection) { EmptyView() }
    }
}

/// One sport's teams, grouped by league, fetched from the server (no iPhone needed).
/// Starred teams are followed.
struct WatchTeamPickerView: View {
    let sport: SportType
    @Binding var selection: Set<String>

    @State private var groups: [WatchTeamGroup] = []
    @State private var state: LoadState = .loading

    enum LoadState { case loading, loaded, failed }

    var body: some View {
        List {
            switch state {
            case .loading:
                ProgressView("Loading teams…")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            case .failed:
                VStack(spacing: 8) {
                    WatchEmptyState.offline
                    Button("Try Again") { Task { await load() } }
                        .handGestureShortcut(.primaryAction)
                }
                .listRowBackground(Color.clear)
            case .loaded where groups.isEmpty:
                WatchEmptyState(symbol: sport.widgetSystemImage,
                                title: String(localized: "No teams playing soon"),
                                detail: String(localized: "Follow them on iPhone, or check back nearer the season."))
                    .listRowBackground(Color.clear)
            case .loaded:
                ForEach(groups) { group in
                    Section(groups.count > 1 ? group.league : "") {
                        ForEach(group.teams, id: \.self) { team in
                            WatchCheckRow(title: team, systemImage: sport.widgetSystemImage,
                                          accent: WatchTokens.star, onSymbol: "star.fill", offSymbol: "star",
                                          isOn: selection.contains(team)) {
                                if selection.contains(team) { selection.remove(team) } else { selection.insert(team) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(sport.watchName)
        .task { if groups.isEmpty { await load() } }
    }

    private func load() async {
        state = .loading
        do {
            groups = try await WatchFeed.teamGroups(for: sport)
            state = .loaded
        } catch {
            state = .failed
        }
    }
}
