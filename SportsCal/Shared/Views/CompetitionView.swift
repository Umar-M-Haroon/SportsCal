//
//  CompetitionView.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 4/4/22.
//

import SwiftUI
import NukeUI
import SportsCalModel
import WidgetKit

/// How much of a sport or league the user sees. One choice in place of the old pair of
/// switches ("shown" plus a star "Favorites only"), whose meaning wasn't clear.
enum ScheduleShowMode: Hashable, CaseIterable {
    case hidden, allGames, myTeams

    var title: String {
        switch self {
        case .hidden: String(localized: "Hidden")
        case .allGames: String(localized: "All games")
        case .myTeams: String(localized: "Only my teams")
        }
    }
}

/// Whether any of the user's teams (or players) has a game in the loaded schedule, so a
/// "only my teams" choice that would leave a sport or league empty can say so.
enum FavoriteReach {
    @MainActor
    static func hasGames(in sport: SportType, league: Leagues? = nil,
                         viewModel: GameViewModel, favorites: Favorites) -> Bool {
        let matcher = favorites.matcher
        let leagueID = league.map { String($0.rawValue) }
        return (viewModel.gamesDict[sport] ?? []).contains { game in
            (leagueID == nil || game.idLeague == leagueID) && matcher.matches(game)
        }
    }

    /// The note under a sport or league set to "only my teams" that none of the user's
    /// teams play in.
    static func emptyNote(_ name: String, sport: SportType) -> String {
        hasTeams(sport)
            ? String(localized: "None of your teams have \(name) games coming up, so it will stay empty.")
            : sport == .racing
                ? String(localized: "None of the drivers you follow are in \(name) events right now, so it will stay empty.")
                : String(localized: "None of the players you follow are in \(name) events right now, so it will stay empty.")
    }

    /// Golf, tennis and racing follow players, not teams: no team picker to offer.
    static func hasTeams(_ sport: SportType) -> Bool {
        ![.golf, .tennis, .racing].contains(sport)
    }

    static func pickTitle(_ sport: SportType) -> String {
        hasTeams(sport) ? String(localized: "Pick Teams…") : (sport == .racing ? String(localized: "Pick Drivers…") : String(localized: "Pick Players…"))
    }
}

/// The warning shown when "only my teams" leaves something empty, with the two ways
/// out: follow some teams there, or go back to every game.
struct EmptyFavoritesNote: View {
    var text: String
    var pickTeams: (() -> Void)? = nil
    var showAllGames: (() -> Void)? = nil
    /// "Pick Teams…", or "Pick Players…" / "Pick Drivers…" for golf, tennis and racing.
    var pickTitle = String(localized: "Pick Teams…")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if pickTeams != nil || showAllGames != nil {
                HStack(spacing: 8) {
                    if let pickTeams {
                        Button(pickTitle, action: pickTeams)
                            .buttonStyle(.borderedProminent)
                    }
                    if let showAllGames {
                        Button("Show All Games", action: showAllGames)
                            .buttonStyle(.bordered)
                    }
                }
                .controlSize(.small)
                #if os(iOS)
                .buttonBorderShape(.capsule)
                #endif
            }
        }
    }
}

/// One competition's visibility: hidden, every game, or only the user's teams.
struct CompetitionView: View {
    var league: Leagues
    @State var isShown: Bool = true
    @State private var mode: ScheduleShowMode = .allGames
    @State private var pickingTeams = false
    @Environment(UserDefaultStorage.self) private var appStorage
    @Environment(GameViewModel.self) private var viewModel: GameViewModel?
    @Environment(Favorites.self) private var favorites: Favorites?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                logo
                Text(league.leagueName)
                    .foregroundStyle(mode == .hidden ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Picker(league.leagueName, selection: $mode) {
                    ForEach(ScheduleShowMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            if showsEmptyNote {
                EmptyFavoritesNote(
                    text: FavoriteReach.emptyNote(league.leagueName, sport: SportType(league: league)),
                    pickTeams: { pickingTeams = true },
                    showAllGames: { mode = .allGames },
                    pickTitle: FavoriteReach.pickTitle(SportType(league: league))
                )
                .padding(.leading, 34)
            }
        }
        .sheet(isPresented: $pickingTeams) {
            FollowTeamsSheet(sport: SportType(league: league), league: league)
        }
        .onChange(of: mode) { _, newValue in apply(newValue) }
        .onAppear {
            mode = !isShown || appStorage.hiddenCompetitions.contains(league.leagueName)
                ? .hidden
                : (appStorage.isFavoritesOnly(competition: league.leagueName) ? .myTeams : .allGames)
        }
    }

    private var logo: some View {
        let logoURL = colorScheme == .dark ? league.darkLogoURL : league.logoURL
        return Group {
            if let logoURL {
                LazyImage(request: ImageRequest(url: logoURL, processors: [.resize(size: CGSize(width: 24, height: 24))])) { state in
                    if let image = state.image {
                        image.resizable().aspectRatio(contentMode: .fit)
                    } else {
                        placeholderLogo
                    }
                }
            } else {
                placeholderLogo
            }
        }
        .frame(width: 24, height: 24)
        .opacity(mode == .hidden ? 0.45 : 1)
    }

    private var placeholderLogo: some View {
        Image(systemName: SportType(league: league).systemImage)
            .foregroundStyle(.secondary)
    }

    private var showsEmptyNote: Bool {
        guard mode == .myTeams, let viewModel, let favorites else { return false }
        return !FavoriteReach.hasGames(in: SportType(league: league), league: league,
                                       viewModel: viewModel, favorites: favorites)
    }

    private func apply(_ mode: ScheduleShowMode) {
        let name = league.leagueName
        if mode == .hidden {
            if !appStorage.hiddenCompetitions.contains(name) {
                appStorage.hiddenCompetitions.append(name)
            }
        } else {
            appStorage.hiddenCompetitions.removeAll { $0 == name }
            appStorage.setFavoritesOnly(competition: name, value: mode == .myTeams)
        }
        isShown = mode != .hidden
        appStorage.syncHiddenCompetitions()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

#Preview {
    @Previewable @State var storage = UserDefaultStorage()
    @Previewable @State var favorites = Favorites()
    @Previewable @State var viewModel = GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites())
    Form {
        Section {
            ForEach([Leagues.English_Premier_League, .La_Liga, .Serie_A, .Ligue_1], id: \.self) { league in
                CompetitionView(league: league)
            }
        }
    }
    .formStyle(.grouped)
    .environment(storage)
    .environment(favorites)
    .environment(viewModel)
    .onAppear {
        storage.hiddenCompetitions.removeAll { $0 == Leagues.Ligue_1.leagueName }
        storage.setFavoritesOnly(competition: Leagues.Serie_A.leagueName, value: true)
    }
}
