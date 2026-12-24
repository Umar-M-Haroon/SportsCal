//
//  TeamDetailView.swift
//  SportsCal
//
//  A team profile screen: badge + name header with recent form, a follow toggle, the
//  next (or live) game, and the team's schedule — every loaded game, grouped season →
//  phase (preseason / regular season / play-in / playoffs) in date order, opened
//  scrolled to the current game — plus its league table, team alerts, and
//  profile/roster. Built from the games already loaded into GameViewModel.
//
//  Reached via `.navigationDestination(for: Team.self)` or a view-destination link.
//  Everything this screen pushes (games, opponents) goes through item-based
//  destinations, so it can sit on any stack without mixing value and view links.
//

import SwiftUI
import SportsCalModel
import NukeUI
#if os(iOS)
import EventKit
import EventKitUI
#endif

struct TeamDetailView: View {
    let team: Team
    @Environment(\.openURL) private var openURL

    /// The team's TheSportsDB id when the server knows it (public pages and feeds
    /// are keyed by it). Synthetic ids for players and ESPN-only teams don't qualify.
    private var webTeamID: String? {
        guard let id = team.idTeam, TeamsManager.shared.team(byID: id) != nil else { return nil }
        return id
    }

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites
    @Environment(SubscriptionManager.self) private var subscriptionManager

    /// Extended profile + roster, loaded lazily from the server. Nil until the fetch
    /// resolves; an empty/failed fetch leaves it nil so the section shows "unavailable".
    @State private var detail: TeamDetail?
    @State private var didLoadDetail = false

    @State private var standing: Standing?
    @State private var standingsLeague: Leagues?
    @State private var didLoadStandings = false
    @State private var showFullTable = false
    @State private var seasonStats: TeamSeasonStats?

    /// Scroll to the current game once, when the schedule first has one — never again,
    /// or every live-score tick would yank the list back.
    @State private var didScrollToAnchor = false
    @State private var teamAlertsOn = false
    /// Set by NotifyButton's per-game reminder gate and by the team-alert gate.
    @State private var shouldShowSportsCalProAlert = false
    /// True when the team-alert gate raised the alert, for its specific message.
    @State private var proAlertIsForTeamAlerts = false
    @State private var sheetType: SheetType?
    @State private var selectedGameID: String?
    @State private var selectedOpponent: Team?

    /// The schedule's main league, kept for following: a college basketball team carries
    /// a bare ESPN ID, which only the league marks as college.
    @State private var primaryLeague: Leagues?

    private var isFavorited: Bool { favorites.contains(team: team, league: primaryLeague) }

    // MARK: - Body

    var body: some View {
        // Derived once per render: one pass over the loaded games instead of one per
        // section. `totalGames` runs to thousands of rows.
        let schedule = TeamSchedule(
            team: team,
            games: viewModel.totalGames ?? [],
            liveEvents: viewModel.liveEvents
        )
        let seasons = TeamSeasonSchedule(games: schedule.allGames)

        ScrollViewReader { proxy in
            List {
                Section {
                    header(schedule)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if let featured = schedule.live.first ?? schedule.next {
                    Section(schedule.live.isEmpty ? String(localized: "Next Game") : String(localized: "Live Now")) {
                        nextGameCard(featured, isLive: !schedule.live.isEmpty)
                    }
                }

                TeamInjuriesSection(teamName: team.strTeam)

                ForEach(seasons.seasons) { season in
                    ForEach(season.phases) { group in
                        Section {
                            ForEach(Array(group.games.enumerated()), id: \.element.id) { index, game in
                                ForEach(Self.byeWeeks(in: group.games, before: index), id: \.self) { week in
                                    byeRow(week)
                                }
                                gameRow(game)
                                    .id(game.id)
                            }
                        } header: {
                            phaseHeader(season: season, group: group)
                        }
                    }
                }

                if seasons.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No Games Scheduled",
                            systemImage: "calendar.badge.exclamationmark",
                            description: Text("There are no loaded games for this team right now.")
                        )
                    }
                }

                standingsSection

                seasonStatsSection

                alertsSection

                rosterAndInfoSections(record: schedule.record)
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .readableScrollWidth()
            .task { await InjuryStore.shared.refreshIfStale() }
            .task(id: seasons.anchorGameID) {
                guard !didScrollToAnchor, let anchor = seasons.anchorGameID else { return }
                // Let the List lay out its rows before asking it to scroll. A single
                // yield lands before the first layout pass on push, and a scrollTo
                // against an unlaid-out List is a silent no-op, so wait a frame or two.
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                proxy.scrollTo(anchor, anchor: .center)
                didScrollToAnchor = true
            }
            // The schedule only carries the last two weeks of results; the rest of the
            // season loads here. It lands above the current game, so put that back in
            // view if the page has only just opened.
            .task(id: team.idTeam ?? team.strTeam ?? "") {
                guard let key = schedule.allGames.first.map(LiveScore.WireKey.key(for:)), key != .meta else { return }
                let started = Date()
                await viewModel.loadHistory(ScheduleHistoryRequest(keys: [key], team: team.idTeam, teamName: team.strTeam))
                guard !Task.isCancelled, Date().timeIntervalSince(started) < 2, let anchor = seasons.anchorGameID else { return }
                try? await Task.sleep(for: .milliseconds(80))
                proxy.scrollTo(anchor, anchor: .center)
            }
        }
        .task(id: team.idTeam) { await loadDetail() }
        .task(id: schedule.primaryLeague?.rawValue) {
            primaryLeague = schedule.primaryLeague
            async let standings: Void = loadStandings(league: schedule.primaryLeague)
            async let ranks: Void = loadSeasonStats(league: schedule.primaryLeague)
            _ = await (standings, ranks)
        }
        .onAppear { teamAlertsOn = alertableTeamID.map { viewModel.appStorage.teamAlertTeamIDs.contains($0) } ?? false }
        .navigationTitle(team.strTeam ?? "Team")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: toggleFavorite) {
                    Image(systemName: isFavorited ? "star.fill" : "star")
                        .foregroundStyle(isFavorited ? .yellow : .secondary)
                }
                .accessibilityLabel(isFavorited ? String(localized: "Remove favorite") : String(localized: "Add favorite"))
            }
            if let calendarURL = webTeamID.flatMap(DeepLink.teamCalendarURL(teamID:)) {
                ToolbarItem(placement: .secondaryAction) {
                    Button {
                        openURL(calendarURL)
                    } label: {
                        Label("Subscribe in Calendar", systemImage: "calendar.badge.plus")
                    }
                }
            }
            if let pageURL = webTeamID.flatMap(DeepLink.teamPageURL(teamID:)) {
                ToolbarItem(placement: .secondaryAction) {
                    ShareLink(item: pageURL, subject: Text("\(team.strTeam ?? String(localized: "Team")) schedule")) {
                        Label("Share Schedule", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationDestination(item: $selectedOpponent) { opponent in
            TeamDetailView(team: opponent)
                .environment(viewModel)
                .environment(favorites)
        }
        .navigationDestination(item: $selectedGameID) { gameID in
            gameDestination(gameID)
        }
        .alert("Scoreline Pro", isPresented: $shouldShowSportsCalProAlert) {
            Button("Subscribe") { sheetType = .paywall }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(proAlertIsForTeamAlerts
                 ? "Alerts for more than one team require Scoreline Pro"
                 : "This feature requires Scoreline Pro")
        }
        .onChange(of: shouldShowSportsCalProAlert) { _, showing in
            if !showing { proAlertIsForTeamAlerts = false }
        }
        .sheet(item: $sheetType) { sheet in
            switch sheet {
            case .calendar(let eventGame):
                #if os(iOS)
                if let game = eventGame {
                    makeCalendarEvent(game: game)
                }
                #else
                EmptyView()
                #endif
            case .paywall:
                SubscriptionSheet(subscriptionPresented: Binding(
                    get: { sheetType != nil },
                    set: { if !$0 { sheetType = nil } }
                ))
            default:
                EmptyView()
            }
        }
        .onAppear { MonetizationTelemetry.featureOpened(.teamPage) }
    }

    // MARK: - Header

    private func header(_ schedule: TeamSchedule) -> some View {
        VStack(spacing: 12) {
            badge(team.strTeamBadge, size: 96)

            VStack(spacing: 4) {
                Text(team.strTeam ?? String(localized: "Team"))
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    if let sport = schedule.sport ?? profileSport {
                        Label(sport.displayName, systemImage: sport.systemImage)
                            .foregroundStyle(sport.color)
                    }
                    Text(team.shortCode)
                        .foregroundStyle(.secondary)
                    if let record = schedule.record {
                        Text("·").foregroundStyle(.tertiary)
                        Text(record)
                            .fontWeight(.semibold)
                    }
                }
                .font(.subheadline)

                if !schedule.form.isEmpty {
                    FormStrip(results: schedule.form)
                        .padding(.top, 4)
                }
            }

            Button(action: toggleFavorite) {
                Label(isFavorited ? String(localized: "Following") : String(localized: "Follow"),
                      systemImage: isFavorited ? "star.fill" : "star")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isFavorited ? .yellow : .appAccent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    // MARK: - Section headers

    private var teamNames: Set<String> {
        Set([team.strTeam, team.strAlternate].compactMap { $0 })
    }

    /// The phase name and this team's record in it; the first phase of each season also
    /// carries the season title, so a season reads as one block.
    @ViewBuilder
    private func phaseHeader(season: TeamSeasonSchedule.SeasonGroup,
                             group: TeamSeasonSchedule.PhaseGroup) -> some View {
        let record = group.record(forTeamID: team.idTeam, teamNames: teamNames)
        let isFirstPhase = group.id == season.phases.first?.id
        VStack(alignment: .leading, spacing: 6) {
            if isFirstPhase && group.phase != nil {
                Text(season.displayName)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
            }
            HStack {
                Text(group.phase?.displayName.appLocalized ?? season.displayName)
                Spacer()
                if let record {
                    Text(record)
                        .monospacedDigit()
                }
            }
        }
        .textCase(nil)
        .padding(.top, isFirstPhase ? 8 : 0)
    }

    /// Sport from the server profile's league name, for teams with no loaded games.
    private var profileSport: SportType? {
        guard let leagueName = detail?.profile?.league else { return nil }
        return Leagues.allCases.first { $0.leagueName == leagueName }.map { SportType(league: $0) }
    }

    // MARK: - Next game

    @ViewBuilder
    private func nextGameCard(_ game: Game, isLive: Bool) -> some View {
        if let teams = viewModel.getTeams(for: game) {
            let isHome = TeamSchedule.isHome(team, in: game, home: teams.home)
            let opponent = isHome ? teams.away : teams.home
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button { selectedOpponent = opponent } label: {
                        HStack(spacing: 10) {
                            badge(opponent.strTeamBadge, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(TeamFixtureLabel.text(game: game, isHome: isHome,
                                                           opponent: opponent.strTeam ?? (isHome ? game.strAwayTeam : game.strHomeTeam)))
                                    .font(.headline)
                                    .lineLimit(1)
                                if let league = game.strLeague {
                                    Text(league)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .tint(.primary)

                    Spacer(minLength: 8)

                    if isLive {
                        liveScore(game, isHome: isHome)
                    }
                }

                if isLive {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text(game.displayStatus ?? String(localized: "Live"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let date = game.standardDate {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()))
                            .font(.subheadline)
                        if date.timeIntervalSinceNow > 0, date.timeIntervalSinceNow < 7 * 24 * 60 * 60 {
                            (Text("Starts in ") + Text(date, style: .relative))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button { selectedGameID = game.id } label: {
                        Label("Details", systemImage: "info.circle")
                            .frame(maxWidth: .infinity)
                    }
                    if !isLive {
                        NotifyButton(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, game: game)
                            .frame(maxWidth: .infinity)
                        #if os(iOS)
                        Button {
                            // The event editor runs out of process and needs no calendar access.
                            sheetType = .calendar(game: game)
                        } label: {
                            Label("Calendar", systemImage: "calendar")
                                .frame(maxWidth: .infinity)
                        }
                        #endif
                    }
                }
                .buttonStyle(.bordered)
                .font(.subheadline)
                .labelStyle(.titleAndIcon)
            }
            .padding(.vertical, 4)
        }
    }

    /// "54 – 50" from this team's side, the leader emphasised.
    private func liveScore(_ game: Game, isHome: Bool) -> some View {
        let ours = Int((isHome ? game.intHomeScore : game.intAwayScore) ?? "")
        let theirs = Int((isHome ? game.intAwayScore : game.intHomeScore) ?? "")
        return HStack(spacing: 6) {
            Text(ours.map(String.init) ?? "-")
                .fontWeight((ours ?? 0) >= (theirs ?? 0) ? .bold : .regular)
            Text("–").foregroundStyle(.secondary)
            Text(theirs.map(String.init) ?? "-")
                .fontWeight((theirs ?? 0) > (ours ?? 0) ? .bold : .regular)
        }
        .font(.title2.monospacedDigit())
    }

    // MARK: - Rows

    /// The football weeks this team sits out between the game before `index` and the
    /// one at it — the bye. Empty outside a football regular season.
    static func byeWeeks(in games: [Game], before index: Int) -> [Int] {
        guard index > 0, let week = games[index].footballWeek,
              let previous = games[index - 1].footballWeek, week > previous + 1 else { return [] }
        return Array((previous + 1)..<week)
    }

    private func byeRow(_ week: Int) -> some View {
        HStack(spacing: 10) {
            Text("BYE")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 26)
            Text("Week \(week)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Week \(week), bye")
    }

    @ViewBuilder
    private func gameRow(_ game: Game) -> some View {
        if let teams = viewModel.getTeams(for: game) {
            let isHome = TeamSchedule.isHome(team, in: game, home: teams.home)
            let opponent = isHome ? teams.away : teams.home
            TeamScheduleRow(
                game: game,
                isHome: isHome,
                opponent: opponent,
                onOpponentTap: { selectedOpponent = opponent }
            )
            .contentShape(Rectangle())
            .onTapGesture { selectedGameID = game.id }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { selectedGameID = game.id }
            .contextMenu {
                Button {
                    selectedGameID = game.id
                } label: {
                    Label("Game Details", systemImage: "info.circle")
                }
                Button {
                    selectedOpponent = opponent
                } label: {
                    Label("View \(opponent.strTeam ?? "Opponent")", systemImage: "person.3")
                }
            }
        }
    }

    @ViewBuilder
    private func gameDestination(_ gameID: String) -> some View {
        let game = viewModel.liveEvents.first { $0.id == gameID }
            ?? viewModel.totalGames?.first { $0.id == gameID }
        if let game, let teams = viewModel.getTeams(for: game) {
            AdaptiveGameDetail(game: game, homeTeam: teams.home, awayTeam: teams.away)
                .environment(viewModel)
                .environment(favorites)
        } else {
            ContentUnavailableView("Game Unavailable", systemImage: "sportscourt")
        }
    }

    // MARK: - Standings

    @ViewBuilder
    private var standingsSection: some View {
        if let league = standingsLeague {
            Section {
                if !didLoadStandings {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                } else if let groups = standingGroups, !groups.isEmpty {
                    // Just the team's own group (conference / division / table) by
                    // default; the whole league on request.
                    let own = groups.filter { $0.entries.contains(where: isThisTeam) }
                    let shown = (showFullTable || own.isEmpty) ? groups : own
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, group in
                        LeagueStandingsTable(
                            name: group.name,
                            entries: group.entries,
                            leagueEntries: groups.flatMap(\.entries),
                            league: league,
                            isHighlighted: isThisTeam
                        )
                    }
                    if !own.isEmpty, groups.count > own.count {
                        Button(showFullTable ? "Show \(own.first?.name ?? String(localized: "Group")) Only" : "Show Full Standings") {
                            withAnimation { showFullTable.toggle() }
                        }
                        .font(.subheadline)
                    }
                } else {
                    Label("Standings not available", systemImage: "list.number")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
            } header: {
                Text("Standings · \(league.leagueName)")
            }
        }
    }

    // MARK: - League ranks

    @ViewBuilder
    private var seasonStatsSection: some View {
        if let seasonStats, let league = standingsLeague {
            Section {
                TeamRankCard(stats: seasonStats, accent: Color.app(SportType(league: league)))
                    .padding(.vertical, 4)
            } header: {
                Text("League Ranks")
            } footer: {
                Text("Where the \(team.strTeam ?? String(localized: "team")) rank among \(league.leagueName) teams. 1st is best.")
            }
        }
    }

    private var standingGroups: [(name: String?, entries: [Entry])]? {
        standing?.groups
    }

    /// Whether a standings row (ESPN naming) is this team (TheSportsDB naming).
    private func isThisTeam(_ entry: Entry) -> Bool {
        guard let espn = entry.team else { return false }
        let names = [team.strTeam, team.strAlternate].compactMap { $0.map(Self.normalize) }
        let espnNames = [espn.displayName, espn.shortDisplayName, espn.name]
            .compactMap { $0.map(Self.normalize) }
        if espnNames.contains(where: names.contains) { return true }
        if let abbreviation = espn.abbreviation?.uppercased(), abbreviation == team.shortCode.uppercased() {
            return true
        }
        return false
    }

    private static func normalize(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    // MARK: - Alerts

    /// The team's id when it's a real TheSportsDB team — opponents opened from a game
    /// row can be stand-ins whose `idTeam` is an event id, which can't drive alerts.
    private var alertableTeamID: String? {
        guard let id = team.idTeam, !id.isEmpty, TeamsManager.shared.team(byID: id) != nil else { return nil }
        return id
    }

    @ViewBuilder
    private var alertsSection: some View {
        if alertableTeamID != nil {
            Section {
                Toggle(isOn: Binding(get: { teamAlertsOn }, set: setTeamAlerts)) {
                    Label("Alert When Every Game Starts", systemImage: "bell.badge")
                }
                #if os(iOS)
                if isFavorited, viewModel.appStorage.autoFollowFavorites {
                    Label("Live Activities start automatically for this team's games.", systemImage: "livephoto")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                #endif
            } header: {
                Text("Alerts")
            } footer: {
                if !subscriptionManager.isPro {
                    Text("Free for one team. Scoreline Pro unlocks alerts for every team.")
                }
            }
        }
    }

    private func setTeamAlerts(_ enabled: Bool) {
        guard let id = alertableTeamID else { return }
        let storage = viewModel.appStorage
        var ids = storage.teamAlertTeamIDs
        if enabled {
            let decision = NotificationGate.teamAlertDecision(
                isPro: subscriptionManager.isPro,
                enabledTeamCount: ids.count,
                teamAlreadyEnabled: ids.contains(id)
            )
            guard decision.isAllowed else {
                if let feature = decision.blockedFeature {
                    MonetizationTelemetry.gateHit(feature)
                }
                // Flip the switch back: the binding's getter is unchanged, so without a
                // state change the UISwitch would stay showing "on".
                teamAlertsOn = true
                DispatchQueue.main.async { teamAlertsOn = false }
                // An explicit tap always gets an answer, so this skips UpsellCoordinator's
                // throttle (which is for prompts the user didn't ask for).
                proAlertIsForTeamAlerts = true
                shouldShowSportsCalProAlert = true
                return
            }
            NotificationManager.requestNotificationAccessIfNeeded()
            ids.insert(id)
        } else {
            ids.remove(id)
        }
        storage.teamAlertTeamIDs = ids
        teamAlertsOn = enabled
        TeamAlertScheduler.reconcile(
            games: viewModel.totalGames ?? [],
            teamIDs: ids,
            isPro: subscriptionManager.isPro
        )
        let games = viewModel.totalGames ?? []
        let isPro = subscriptionManager.isPro
        Task { await SoccerAlertRegistrar.sync(games: games, storage: storage, isPro: isPro) }
    }

    // MARK: - Roster & info

    private var hasProfileInfo: Bool {
        guard let p = detail?.profile else { return false }
        return [p.formedYear, p.stadium, p.stadiumLocation, p.stadiumCapacity, p.descriptionText]
            .contains { ($0?.isEmpty == false) }
    }

    @ViewBuilder
    private func rosterAndInfoSections(record: String?) -> some View {
        if record != nil || hasProfileInfo {
            Section("Info") {
                // Record comes from local ESPN game data — shows immediately, even
                // before the server profile (stadium/founded/…) resolves.
                if let record { infoRow("Record", record) }
                if let profile = detail?.profile {
                    if let founded = profile.formedYear, !founded.isEmpty { infoRow("Founded", founded) }
                    if let stadium = profile.stadium, !stadium.isEmpty { infoRow("Stadium", stadium) }
                    if let location = profile.stadiumLocation, !location.isEmpty { infoRow("Location", location) }
                    if let capacity = profile.stadiumCapacity, !capacity.isEmpty { infoRow("Capacity", capacity) }
                    if let desc = profile.descriptionText, !desc.isEmpty {
                        Text(desc)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(8)
                    }
                }
            }
        }

        if let players = detail?.players, !players.isEmpty {
            Section("Roster") {
                ForEach(players) { PlayerRow(player: $0) }
            }
        } else {
            Section("Roster & Stats") {
                if !didLoadDetail {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                } else {
                    Label("Not available for this team", systemImage: "person.3")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    // MARK: - Load

    private func loadDetail() async {
        guard !didLoadDetail, let id = team.idTeam, !id.isEmpty else { return }
        let loaded = try? await NetworkHandler.getTeamDetail(teamID: id)
        detail = loaded
        didLoadDetail = true
    }

    private func loadStandings(league: Leagues?) async {
        guard let league, league != standingsLeague || standing == nil else { return }
        standingsLeague = league
        didLoadStandings = false
        let loaded = try? await NetworkHandler.getStandings(for: String(league.rawValue))
        guard !Task.isCancelled, standingsLeague == league else { return }
        standing = loaded
        didLoadStandings = true
    }

    private func loadSeasonStats(league: Leagues?) async {
        // Stand-in teams (opponents opened from a game row) have no real id to look up.
        guard let league, let id = alertableTeamID else { return }
        let loaded = try? await NetworkHandler.getTeamSeasonStats(teamID: id, league: league)
        guard !Task.isCancelled else { return }
        seasonStats = loaded ?? nil
    }

    // MARK: - Actions

    private func toggleFavorite() {
        if favorites.contains(team: team, league: primaryLeague) {
            favorites.remove(team: team, league: primaryLeague)
        } else {
            favorites.add(team: team, league: primaryLeague)
        }
    }

    #if os(iOS)
    private func makeCalendarEvent(game: Game) -> CalendarRepresentable {
        let eventStore = EKEventStore()
        let event = EKEvent(eventStore: eventStore)
        event.title = game.matchupTitle
        if let gameDate = game.standardDate {
            event.startDate = gameDate
            event.endDate = gameDate.afterHoursFromNow(hours: 2)
        }
        return CalendarRepresentable(eventStore: eventStore, event: event)
    }
    #endif

    // MARK: - Badge

    @ViewBuilder
    private func badge(_ urlString: String?, size: CGFloat) -> some View {
        TeamBadgeImage(urlString: urlString, size: size, placeholderText: size > 60 ? team.shortCode : nil)
    }
}

// MARK: - Schedule

/// What the team page derives from the loaded games, in a single pass: the full list
/// for the season schedule, plus the live/next game, form, record and home league.
private struct TeamSchedule {
    /// Every loaded game this team plays in (schedule copies), for `TeamSeasonSchedule`.
    var allGames: [Game] = []
    /// In progress, from the live feed (whose copy carries the current score).
    var live: [Game] = []
    /// The next game to be played.
    var next: Game?
    var sport: SportType?
    /// Current season record, e.g. "12-5".
    var record: String?
    /// Last five results, oldest first — the form guide.
    var form: [FormStrip.Result] = []
    /// The competition this team plays most in — the table its standings come from.
    var primaryLeague: Leagues?

    init(team: Team, games: [Game], liveEvents: [Game], now: Date = Date()) {
        let liveIDs = Set(liveEvents.map(\.id))
        live = liveEvents.filter { Self.plays(team, in: $0) }
        var upcoming: [Game] = []
        var results: [Game] = []
        var leagueCounts: [String: Int] = [:]

        for game in games where Self.plays(team, in: game) {
            allGames.append(game)
            if let league = game.idLeague { leagueCounts[league, default: 0] += 1 }
            // Postponed / cancelled games are neither next nor a result.
            if game.isCalledOff { continue }
            switch game.scheduleState(liveIDs: liveIDs, now: now) {
            case .live:
                if !liveIDs.contains(game.id) { live.append(game) }
            case .upcoming:
                upcoming.append(game)
            case .final:
                if game.isFinalStatus { results.append(game) }
            }
        }

        live.sort { ($0.standardDate ?? .distantPast) < ($1.standardDate ?? .distantPast) }
        upcoming.sort { ($0.standardDate ?? .distantFuture) < ($1.standardDate ?? .distantFuture) }
        results.sort { ($0.standardDate ?? .distantPast) > ($1.standardDate ?? .distantPast) }
        next = upcoming.first

        sport = allGames.lazy.compactMap(\.sportType).first
        primaryLeague = leagueCounts.max { $0.value < $1.value }
            .flatMap { Int($0.key) }
            .flatMap(Leagues.init(rawValue:))

        // The next game carries the up-to-date record; fall back to the latest result.
        for game in live + upcoming + results {
            let isHome = Self.isHome(team, in: game, home: nil)
            if let r = isHome ? game.homeRecord : game.awayRecord, !r.isEmpty {
                record = r
                break
            }
        }

        form = results.prefix(5).reversed().compactMap { game in
            FormStrip.Result(game: game, isHome: Self.isHome(team, in: game, home: nil))
        }
    }

    /// Matched by stable TheSportsDB id first, falling back to name/alternate name for
    /// records missing ids.
    static func plays(_ team: Team, in game: Game) -> Bool {
        if let id = team.idTeam, !id.isEmpty,
           game.idHomeTeam == id || game.idAwayTeam == id {
            return true
        }
        return game.strHomeTeam == team.strTeam || game.strAwayTeam == team.strTeam
            || (team.strAlternate.map { game.strHomeTeam == $0 || game.strAwayTeam == $0 } ?? false)
    }

    static func isHome(_ team: Team, in game: Game, home: Team?) -> Bool {
        if let id = team.idTeam, !id.isEmpty {
            if game.idHomeTeam == id || home?.idTeam == id { return true }
            if game.idAwayTeam == id { return false }
        }
        return game.strHomeTeam == team.strTeam || game.strHomeTeam == team.strAlternate
    }
}

// MARK: - Form strip

/// "vs Chelsea" / "@ Chelsea" from a team's side of a fixture; soccer writes it the
/// way a fixture list does, "Chelsea (H)" / "Chelsea (A)".
enum TeamFixtureLabel {
    static func text(game: Game, isHome: Bool, opponent: String) -> String {
        if game.displaysHomeFirst {
            return isHome ? String(localized: "\(opponent) (H)") : String(localized: "\(opponent) (A)")
        }
        return isHome ? String(localized: "vs \(opponent)") : "@ \(opponent)"
    }
}

/// The last few results as coloured W / D / L chips, oldest on the left.
private struct FormStrip: View {
    enum Result {
        case win, loss
        /// Level score — `isSoccer` picks "D" (draw) over "T" (tie).
        case level(isSoccer: Bool)

        /// Nil when the game has no usable score.
        init?(game: Game, isHome: Bool) {
            guard let home = game.intHomeScore.flatMap({ Int($0) }),
                  let away = game.intAwayScore.flatMap({ Int($0) }) else { return nil }
            let ours = isHome ? home : away
            let theirs = isHome ? away : home
            if ours == theirs, game.shootoutScore != nil, let winner = game.winningSide {
                // A knockout tie settled on penalties: ESPN's winner went through.
                self = (winner == .home) == isHome ? .win : .loss
            } else if ours == theirs {
                self = .level(isSoccer: game.sportType == .soccer)
            } else {
                self = ours > theirs ? .win : .loss
            }
        }

        var letter: String {
            switch self {
            case .win: return "W"
            case .loss: return "L"
            case .level(let isSoccer): return isSoccer ? "D" : "T"
            }
        }

        var color: Color {
            switch self {
            case .win: return .green
            case .level: return .gray
            case .loss: return .red
            }
        }
    }

    let results: [Result]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                Text(result.letter)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(result.color.gradient, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recent form: \(results.map(\.letter).joined(separator: " "))")
    }
}

/// A single schedule line: opponent badge + name (tappable → their team page), the
/// @/vs indicator, and this team's result and score, the live score, a postponed /
/// cancelled note, or the start time.
private struct TeamScheduleRow: View {
    let game: Game
    let isHome: Bool
    let opponent: Team
    var onOpponentTap: () -> Void

    private var homeScore: Int? { game.intHomeScore.flatMap { Int($0) } }
    private var awayScore: Int? { game.intAwayScore.flatMap { Int($0) } }

    private var hasScores: Bool { homeScore != nil && awayScore != nil }

    /// This team's score first, so "W 102–98" always reads as a win. A shootout adds
    /// its own score the same way: "W 1–1 (4–3 P)".
    private var scoreText: String {
        let ours = (isHome ? homeScore : awayScore) ?? 0
        let theirs = (isHome ? awayScore : homeScore) ?? 0
        guard let pens = game.shootoutScore else { return "\(ours)–\(theirs)" }
        let side: GameSituation.Side = isHome ? .home : .away
        return "\(ours)–\(theirs) (\(pens[side])–\(pens[side.opposite]) P)"
    }

    /// In progress: has a score but isn't final, postponed, or a scheduled "pre" 0–0.
    private var isLive: Bool {
        hasScores && !game.isFinalStatus && !game.isCalledOff
            && game.strStatus != "pre" && game.strStatus != "NS"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpponentTap) {
                HStack(spacing: 10) {
                    TeamBadgeImage(urlString: opponent.strTeamBadge, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TeamFixtureLabel.text(game: game, isHome: isHome,
                                                   opponent: opponent.strTeam ?? (isHome ? game.strAwayTeam : game.strHomeTeam)))
                            .font(.subheadline)
                            .lineLimit(1)
                        if let date = game.standardDate {
                            let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                            Text(game.footballWeek.map { String(localized: "Week \($0) · \(day)") } ?? day)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            .accessibilityHint("Opens \(opponent.strTeam ?? String(localized: "the opponent"))'s team page")

            Spacer(minLength: 4)

            if game.isFinalStatus, let result = FormStrip.Result(game: game, isHome: isHome) {
                HStack(spacing: 6) {
                    Text(result.letter)
                        .font(.caption.bold())
                        .foregroundStyle(result.color)
                    Text(scoreText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else if isLive {
                HStack(spacing: 6) {
                    Text("LIVE")
                        .font(.caption2.bold())
                        .foregroundStyle(.red)
                    Text(scoreText)
                        .font(.subheadline.monospacedDigit())
                }
            } else if game.isCalledOff {
                Text(game.calledOffKind?.rawValue ?? "Cancelled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let date = game.standardDate {
                GameTimeLabel(date: date, isTBD: game.isTimeTBD)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

/// Team badge with a grey placeholder (optionally showing the team's short code).
private struct TeamBadgeImage: View {
    let urlString: String?
    let size: CGFloat
    var placeholderText: String?

    var body: some View {
        if let urlString, let url = Self.badgeURL(urlString) {
            LazyImage(request: ImageRequest(url: url, processors: [.resize(size: CGSize(width: size, height: size))])) { state in
                if let image = state.image {
                    image.resizable().aspectRatio(contentMode: .fit)
                } else {
                    placeholder
                }
            }
            .frame(width: size, height: size)
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(Color.gray.opacity(0.2))
            if let placeholderText {
                Text(placeholderText)
                    .font(.system(size: size * 0.3, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }

    private static func badgeURL(_ urlString: String) -> URL? {
        if urlString.contains("thesportsdb.com") {
            return URL(string: urlString + "/preview")
        }
        return URL(string: urlString)
    }
}

/// A single roster member: headshot, name, position, and jersey number.
private struct PlayerRow: View {
    let player: TeamPlayer

    var body: some View {
        HStack(spacing: 12) {
            headshot
            VStack(alignment: .leading, spacing: 2) {
                Text(player.name)
                    .font(.subheadline)
                    .lineLimit(1)
                if let position = player.position, !position.isEmpty {
                    Text(position)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if let number = player.number, !number.isEmpty {
                Text("#\(number)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var headshot: some View {
        if let urlString = player.headshotURL, let url = URL(string: urlString) {
            LazyImage(request: ImageRequest(url: url, processors: [.resize(size: CGSize(width: 36, height: 36))])) { state in
                if let image = state.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Circle().fill(Color.gray.opacity(0.15))
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
        } else {
            Image(systemName: "person.circle.fill")
                .resizable()
                .frame(width: 36, height: 36)
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Team link

/// Wraps game-detail hero content (badge / name) in a link to the team's page.
/// Individual sports (golf/tennis/F1) have no team to drill into, so pass
/// `isEnabled: false` and the content is returned untapped.
///
/// View-based on purpose: game rows push the game detail with view-destination
/// NavigationLinks, and mixing in a value-based `NavigationLink(value: team)` there
/// makes the stack re-push the current view instead of resolving
/// `navigationDestination(for: Team.self)` at the root. Needs a NavigationStack
/// ancestor — hosts that show a game detail outside one must provide it.
struct TeamDetailLink<Label: View>: View {
    let team: Team
    var isEnabled: Bool = true
    @ViewBuilder let label: () -> Label

    @Environment(GameViewModel.self) private var viewModel
    @Environment(Favorites.self) private var favorites

    var body: some View {
        if isEnabled {
            NavigationLink {
                TeamDetailView(team: team)
                    .environment(viewModel)
                    .environment(favorites)
            } label: {
                label()
            }
            .buttonStyle(.plain)
        } else {
            label()
        }
    }
}
