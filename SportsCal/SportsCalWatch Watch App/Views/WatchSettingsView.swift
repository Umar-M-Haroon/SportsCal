//
//  WatchSettingsView.swift
//  SportsCalWatch
//
//  Minimal settings: sport toggles and favorites management.
//

import SwiftUI
import SportsCalModel

struct WatchSettingsView: View {
    @Environment(WatchViewModel.self) private var viewModel

    /// Followed teams; each change is saved and sent to the iPhone as it happens.
    private var favoritesBinding: Binding<Set<String>> {
        Binding(
            get: { viewModel.favoriteTeams },
            set: { wanted in
                let current = viewModel.favoriteTeams
                for team in wanted.subtracting(current) { viewModel.setFavorite(team, true) }
                for team in current.subtracting(wanted) { viewModel.setFavorite(team, false) }
            }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                WatchProSection()

                Section("Sports") {
                    ForEach(SportType.allCases, id: \.self) { sport in
                        Toggle(isOn: Binding(
                            get: { viewModel.enabledSports.contains(sport) },
                            set: { viewModel.toggleSport(sport, enabled: $0) }
                        )) {
                            Label {
                                Text(sport.watchName)
                                    .font(.system(.body, design: .rounded))
                            } icon: {
                                Image(systemName: sport.widgetSystemImage)
                                    .foregroundStyle(WatchTokens.sport(sport))
                            }
                        }
                    }
                }

                Section("Favorites") {
                    let favs = Array(viewModel.favoriteTeams).sorted()
                    NavigationLink {
                        WatchTeamSportsList(
                            sports: SportType.allCases.filter { viewModel.enabledSports.contains($0) && $0.hasTeams },
                            selection: favoritesBinding
                        )
                        .navigationTitle("Follow Teams")
                    } label: {
                        Label("Follow Teams", systemImage: "star")
                            .font(.system(.body, design: .rounded))
                    }
                    if favs.isEmpty {
                        Text("Follow teams here or on iPhone.")
                            .foregroundStyle(WatchTokens.inkSoft)
                            .font(.system(.caption, design: .rounded))
                    }
                    ForEach(favs, id: \.self) { team in
                        Text(team)
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(WatchTokens.ink)
                            .accessibilityHint(Text("Swipe left to unfollow"))
                    }
                    .onDelete { indexSet in
                        for index in indexSet {
                            viewModel.removeFavorite(favs[index])
                        }
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}
