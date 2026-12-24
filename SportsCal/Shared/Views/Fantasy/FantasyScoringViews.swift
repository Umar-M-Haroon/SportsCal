//
//  FantasyScoringViews.swift
//  SportsCal
//
//  Choosing how fantasy points are scored: the presets (free), a custom scoring the
//  user edits, and leagues imported from Sleeper or ESPN (both Pro,
//  `ProFeature.fantasyLeagues`). Sleeper imports go through our server (its player IDs
//  need mapping); ESPN imports run on this device so private-league cookies never
//  leave it.
//

import SwiftUI
import WebKit
import SportsCalModel

// MARK: - Picker

struct FantasyScoringPicker: View {
    let sport: SportType

    @Environment(FantasySettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var showPaywall = false
    @State private var showEditor = false
    @State private var showImport = false
    @State private var detailLeagueID: String?

    private var selection: FantasySettings.Selection { settings.selection(for: sport) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(FantasyScoring.presets(for: sport)) { preset in
                        choiceRow(preset.name, subtitle: Self.presetSubtitle(preset),
                                  isSelected: selection == .preset(preset.id)) {
                            choose(.preset(preset.id))
                        }
                    }
                } header: {
                    Text("Presets")
                }

                Section {
                    if settings.hasCustomScoring(for: sport) {
                        choiceRow(settings.customScoring(for: sport)?.name ?? String(localized: "My scoring"),
                                  subtitle: String(localized: "Your own points per stat"),
                                  isSelected: selection == .custom, locked: !settings.isEntitled) {
                            gated { choose(.custom) }
                        }
                    }
                    Button {
                        gated { showEditor = true }
                    } label: {
                        lockedLabel(settings.hasCustomScoring(for: sport) ? String(localized: "Edit Custom Scoring…") : String(localized: "Create Custom Scoring…"),
                                    systemImage: "slider.horizontal.3")
                    }
                } header: {
                    Text("Custom")
                }

                Section {
                    ForEach(settings.leagues(for: sport)) { league in
                        HStack {
                            choiceRow(league.name,
                                      subtitle: [league.provider.displayName, league.myTeam?.name].compactMap { $0 }.joined(separator: " · "),
                                      isSelected: selection == .league(league.id), locked: !settings.isEntitled) {
                                gated { choose(.league(league.id)) }
                            }
                            Button {
                                detailLeagueID = league.id
                            } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(league.name) settings")
                        }
                    }
                    Button {
                        gated { showImport = true }
                    } label: {
                        lockedLabel("Import League…", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("Your leagues")
                } footer: {
                    Text(settings.isEntitled
                         ? String(localized: "Use your Sleeper or ESPN league's scoring, and see your roster under My Team.")
                         : ProFeature.fantasyLeagues.blurb + " " + String(localized: "Custom scoring and league import need Scoreline Pro."))
                }
            }
            .navigationTitle("Scoring")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showEditor) {
                FantasyCustomScoringEditor(sport: sport) { dismiss() }
            }
            .navigationDestination(isPresented: $showImport) {
                FantasyLeagueImportView(sport: sport) { dismiss() }
            }
            .navigationDestination(item: $detailLeagueID) { id in
                FantasyLeagueDetailView(leagueID: id)
            }
        }
        .sheet(isPresented: $showPaywall) {
            SubscriptionSheet(subscriptionPresented: $showPaywall)
        }
    }

    private func choose(_ selection: FantasySettings.Selection) {
        settings.select(selection, for: sport)
        dismiss()
    }

    /// Runs `action` for Pro users; asks everyone else to subscribe.
    private func gated(_ action: () -> Void) {
        if settings.isEntitled {
            action()
        } else {
            MonetizationTelemetry.gateHit(.fantasyLeagues)
            UpsellCoordinator.shared.requestExplicit(.fantasy) { showPaywall = true }
        }
    }

    private func choiceRow(_ title: String, subtitle: String?, isSelected: Bool, locked: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if locked {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).imageScale(.small)
                } else if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(Color.appAccent).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func lockedLabel(_ title: String, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if !settings.isEntitled {
                Text("PRO")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.appAccent.opacity(0.14), in: Capsule())
            }
        }
    }

    static func presetSubtitle(_ scoring: FantasyScoring) -> String {
        let perReception = scoring.weights[FantasyStatKey.NFL.receptions] ?? 0
        return perReception == 0 ? String(localized: "No points per reception") : String(localized: "\(FantasyScoring.format(perReception)) per reception")
    }
}

// MARK: - Custom editor

struct FantasyCustomScoringEditor: View {
    let sport: SportType
    var finish: () -> Void = {}

    @Environment(FantasySettings.self) private var settings
    @State private var draft: FantasyScoring?

    var body: some View {
        Form {
            if let draft = Binding($draft) {
                Section {
                    TextField("Name", text: draft.name)
                    Menu {
                        ForEach(FantasyScoring.presets(for: sport)) { preset in
                            Button(preset.name) {
                                draft.wrappedValue.weights = preset.weights
                                draft.wrappedValue.rules = preset.rules
                            }
                        }
                    } label: {
                        Label("Start from a preset", systemImage: "arrow.counterclockwise")
                    }
                } footer: {
                    Text("Yards score per yard: 0.04 is a point every 25 yards, 0.1 a point every 10.")
                }

                ForEach(Self.groups(for: sport), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.keys, id: \.self) { key in
                            weightRow(key, draft: draft)
                        }
                    }
                }

                if !draft.wrappedValue.rules.isEmpty {
                    Section {
                        ForEach(Array(draft.wrappedValue.rules.enumerated()), id: \.offset) { _, rule in
                            LabeledContent(Self.ruleTitle(rule), value: FantasyBreakdownSheet.signed(rule.points))
                        }
                    } header: {
                        Text("Bonuses & tiers")
                    } footer: {
                        Text("These come from the preset you started from.")
                    }
                }
            }
        }
        .navigationTitle("Custom Scoring")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let draft else { return }
                    settings.setCustomScoring(draft)
                    settings.select(.custom, for: sport)
                    finish()
                }
                .disabled(draft?.name.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            }
        }
        .onAppear {
            if draft == nil { draft = settings.customScoring(for: sport) }
        }
    }

    private func weightRow(_ key: String, draft: Binding<FantasyScoring>) -> some View {
        let weight = Binding<Double>(
            get: { draft.wrappedValue.weights[key] ?? 0 },
            set: { draft.wrappedValue.weights[key] = $0 == 0 ? nil : $0 }
        )
        return HStack {
            Text(FantasyStatKey.label(key))
            Spacer()
            TextField("0", value: weight, format: .number.precision(.fractionLength(0...3)))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(maxWidth: 80)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
                .accessibilityLabel("\(FantasyStatKey.label(key)) points")
        }
    }

    struct Group {
        let title: String
        let keys: [String]
    }

    /// The editable stats by family, in `FantasyStatKey.editable` order.
    static func groups(for sport: SportType) -> [Group] {
        let keys = FantasyStatKey.editable(for: sport)
        let families: [(String, (String) -> Bool)] = [
            ("Passing", { $0.hasPrefix("passing.") }),
            ("Rushing", { $0.hasPrefix("rushing.") }),
            ("Receiving", { $0.hasPrefix("receiving.") }),
            ("Kicking", { $0.hasPrefix("kicking.") }),
            ("Defense / Special Teams", { $0.hasPrefix("dst.") }),
        ]
        var used = Set<String>()
        var out: [Group] = []
        for (title, matches) in families {
            let inFamily = keys.filter(matches)
            used.formUnion(inFamily)
            if !inFamily.isEmpty { out.append(Group(title: title, keys: inFamily)) }
        }
        let rest = keys.filter { !used.contains($0) }
        if !rest.isEmpty { out.insert(Group(title: String(localized: "Other"), keys: rest), at: min(3, out.count)) }
        return out
    }

    static func ruleTitle(_ rule: FantasyScoring.Rule) -> String {
        let label = FantasyStatKey.label(rule.stat)
        if let max = rule.max {
            return "\(label) \(FantasyScoring.format(rule.min))–\(FantasyScoring.format(max - 1))"
        }
        return "\(label) \(FantasyScoring.format(rule.min))+"
    }
}

// MARK: - Import

struct FantasyLeagueImportView: View {
    let sport: SportType
    var finish: () -> Void = {}

    @State private var provider: FantasyLeague.Provider = .sleeper
    @State private var username = ""
    @State private var sleeperUser: FantasySleeperUser?
    @State private var leagueID = ""
    @State private var season = FantasySeason.current()
    @State private var espnS2 = ""
    @State private var swid = ""
    @State private var showingESPNSignIn = false
    @State private var espnLeagues: [FantasyLeagueSummary]?
    @State private var showingESPNManual = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var pending: FantasyLeague?

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(FantasyLeague.Provider.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch provider {
            case .sleeper: sleeperSections
            case .espn: espnSections
            }

            Section {
                Button("Try a Demo League", systemImage: "sparkles", action: loadDemo)
            } footer: {
                Text("No league handy? Try a sample league drafted from this week's NFL games, with a team of your own.")
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.appNegative)
                }
            }
        }
        .navigationTitle("Import League")
        .disabled(isWorking)
        .overlay {
            if isWorking { ProgressView().controlSize(.large) }
        }
        .onChange(of: provider) { _, _ in errorMessage = nil }
        .navigationDestination(item: $pending) { league in
            FantasyLeagueSetupView(league: league, finish: finish)
        }
        .sheet(isPresented: $showingESPNSignIn) {
            ESPNSignInSheet(onSignedIn: espnSignedIn)
        }
    }

    // MARK: Sleeper

    @ViewBuilder
    private var sleeperSections: some View {
        Section {
            TextField("Sleeper username", text: $username)
                .textContentType(.username)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit { findSleeperLeagues() }
            Button("Find My Leagues", action: findSleeperLeagues)
                .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("Your username is on your Sleeper profile. Only public league info is read.")
        }

        if let user = sleeperUser {
            Section {
                if user.leagues.isEmpty {
                    Text("No NFL leagues this season.").foregroundStyle(.secondary)
                }
                ForEach(user.leagues) { summary in
                    Button {
                        importSleeper(summary, userID: user.userID)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.name).foregroundStyle(.primary)
                                Text([String(summary.season), summary.teamCount.map { String(localized: "\($0) teams") }]
                                        .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("\(user.displayName)'s leagues")
            }
        }
    }

    private func findSleeperLeagues() {
        let name = username.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        run {
            sleeperUser = try await NetworkHandler.fetchSleeperUser(username: name)
        } notFound: {
            String(localized: "No Sleeper user named “\(name)”.")
        }
    }

    private func importSleeper(_ summary: FantasyLeagueSummary, userID: String) {
        run {
            pending = try await NetworkHandler.fetchSleeperLeague(leagueID: summary.id, userID: userID)
        } notFound: {
            String(localized: "Couldn't find that league on Sleeper.")
        }
    }

    // MARK: Demo

    private func loadDemo() {
        run {
            var slate = try await NetworkHandler.fetchFantasySlate()
            // Early in the week the new slate has no games yet: draft from last week's
            // (the regular season's last week before the Wild Card round).
            if slate.players.count < FantasyLeague.demoMinimumPlayers, let week = slate.week {
                if week > 1 {
                    slate = try await NetworkHandler.fetchFantasySlate(week: week - 1, seasonType: slate.seasonType)
                } else if slate.isPostseason {
                    slate = try await NetworkHandler.fetchFantasySlate(week: 18, seasonType: 2)
                }
            }
            guard let league = FantasyLeague.demo(from: slate) else {
                throw NetworkHandler.FantasyError.notFound
            }
            pending = league
        } notFound: {
            String(localized: "There aren't enough games yet this week to draft a demo league.")
        }
    }

    // MARK: ESPN

    private var hasESPNCookies: Bool {
        !espnS2.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !swid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var espnSections: some View {
        Section {
            Button(hasESPNCookies ? String(localized: "Sign In Again") : String(localized: "Sign In with ESPN"),
                   systemImage: "person.crop.circle.badge.checkmark") {
                showingESPNSignIn = true
            }
        } footer: {
            Text("Sign in on ESPN's own page and your leagues show up here, private ones included. Your sign-in stays on this device and is sent only to ESPN.")
        }

        if let espnLeagues {
            Section {
                if espnLeagues.isEmpty {
                    Text("ESPN didn't list any football leagues for this account. Enter the league ID below instead.")
                        .foregroundStyle(.secondary)
                }
                ForEach(espnLeagues) { summary in
                    Button {
                        importESPN(leagueID: summary.id, season: summary.season)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.name).foregroundStyle(.primary)
                                Text([String(summary.season), summary.teamCount.map { String(localized: "\($0) teams") }]
                                        .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Your ESPN leagues")
            }
        }

        Section {
            TextField("League ID", text: $leagueID)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Stepper("Season \(String(season))", value: $season, in: 2018...(FantasySeason.current() + 1))
            Button("Import League") {
                importESPN(leagueID: leagueID.trimmingCharacters(in: .whitespaces), season: season)
            }
            .disabled(leagueID.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("Or enter a league ID")
        } footer: {
            Text("The league ID is the number after “leagueId=” in your league's web address on fantasy.espn.com. Public leagues need no sign-in.")
        }

        Section {
            DisclosureGroup("Private league cookies", isExpanded: $showingESPNManual) {
                SecureField("espn_s2", text: $espnS2)
                    .autocorrectionDisabled()
                TextField("SWID", text: $swid, prompt: Text("SWID ({…})"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            }
        } footer: {
            Text(hasESPNCookies
                 ? "Filled in from your sign-in. They stay on this device and are sent only to ESPN."
                 : "If signing in doesn't work, copy the espn_s2 and SWID cookies from fantasy.espn.com in a computer's browser (developer tools → Storage or Application → Cookies).")
        }
    }

    private func espnSignedIn(_ result: ESPNSignInResult) {
        showingESPNSignIn = false
        espnS2 = result.espnS2
        swid = result.swid
        if let seen = result.leagueIDsSeen.first, leagueID.isEmpty { leagueID = seen.id }
        run {
            var leagues = (try? await NetworkHandler.fetchESPNFantasyLeagues(espnS2: result.espnS2, swid: result.swid)) ?? []
            // Leagues the user opened while signing in, in case the fan API missed them.
            for seen in result.leagueIDsSeen where !leagues.contains(where: { $0.id == seen.id }) {
                leagues.append(FantasyLeagueSummary(id: seen.id, name: String(localized: "ESPN League \(seen.id)"),
                                                    season: seen.season ?? FantasySeason.current()))
            }
            espnLeagues = leagues
            if leagues.count == 1, let only = leagues.first {
                pending = try await fetchESPN(leagueID: only.id, season: only.season)
            }
        } notFound: {
            String(localized: "Couldn't load your ESPN leagues.")
        }
    }

    private func importESPN(leagueID id: String, season: Int) {
        run {
            pending = try await fetchESPN(leagueID: id, season: season)
        } notFound: {
            String(localized: "No ESPN league \(id) for the \(String(season)) season.")
        }
    }

    private func fetchESPN(leagueID id: String, season: Int) async throws -> FantasyLeague {
        let s2 = espnS2.trimmingCharacters(in: .whitespacesAndNewlines)
        let swidValue = swid.trimmingCharacters(in: .whitespacesAndNewlines)
        let league = try await NetworkHandler.fetchESPNFantasyLeague(
            leagueID: id, season: season, espnS2: s2, swid: swidValue)
        if !s2.isEmpty, !swidValue.isEmpty {
            ESPNFantasyCredentials.save(.init(espnS2: s2, swid: swidValue), leagueID: id)
        }
        return league
    }

    // MARK: Running

    private func run(_ work: @escaping () async throws -> Void, notFound: @escaping () -> String) {
        errorMessage = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch NetworkHandler.FantasyError.notFound {
                errorMessage = notFound()
            } catch let error as NetworkHandler.FantasyError {
                errorMessage = error.errorDescription
            } catch is DecodingError {
                errorMessage = String(localized: "That league came back in a shape we can't read yet.")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - New league setup

/// After an import: pick your team, see what scoring couldn't carry over, save.
struct FantasyLeagueSetupView: View {
    let league: FantasyLeague
    var finish: () -> Void = {}

    @Environment(FantasySettings.self) private var settings
    @State private var myTeamID: String?

    var body: some View {
        Form {
            FantasyLeagueInfoSections(league: league, myTeamID: $myTeamID)
        }
        .navigationTitle(league.name)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    var saved = league
                    saved.myTeamID = myTeamID
                    settings.upsert(saved)
                    settings.select(.league(saved.id), for: saved.sport)
                    finish()
                }
            }
        }
        .onAppear { if myTeamID == nil { myTeamID = league.myTeamID } }
    }
}

// MARK: - League detail

struct FantasyLeagueDetailView: View {
    let leagueID: String

    @Environment(FantasySettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var isSyncing = false
    @State private var errorMessage: String?
    @State private var confirmRemove = false

    var body: some View {
        Form {
            if let league = settings.league(id: leagueID) {
                let myTeam = Binding<String?>(
                    get: { settings.league(id: leagueID)?.myTeamID },
                    set: { settings.setMyTeam($0, leagueID: leagueID) }
                )
                FantasyLeagueInfoSections(league: league, myTeamID: myTeam)

                if league.isDemo {
                    Section {
                    } footer: {
                        Text("A sample league drafted from this week's NFL games. Remove it any time.")
                    }
                } else {
                Section {
                    Button {
                        Task { await resync(league) }
                    } label: {
                        HStack {
                            Label("Re-sync League", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if isSyncing { ProgressView() }
                        }
                    }
                    .disabled(isSyncing)
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(Color.appNegative)
                    }
                } footer: {
                    Text("Imported from \(league.provider.displayName) \(league.importedAt.formatted(.relative(presentation: .named))). Re-sync after trades and waiver moves.")
                }
                }

                Section {
                    Button("Remove League", role: .destructive) { confirmRemove = true }
                }
                .confirmationDialog("Remove \(league.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) {
                        settings.removeLeague(id: leagueID)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(settings.league(id: leagueID)?.name ?? "League")
    }

    private func resync(_ league: FantasyLeague) async {
        isSyncing = true
        errorMessage = nil
        defer { isSyncing = false }
        do {
            let fresh: FantasyLeague
            switch league.provider {
            case .sleeper:
                fresh = try await NetworkHandler.fetchSleeperLeague(leagueID: league.providerLeagueID, userID: nil)
            case .espn:
                let credentials = ESPNFantasyCredentials.load(leagueID: league.providerLeagueID)
                fresh = try await NetworkHandler.fetchESPNFantasyLeague(
                    leagueID: league.providerLeagueID, season: league.season,
                    espnS2: credentials?.espnS2, swid: credentials?.swid)
            }
            settings.upsert(fresh)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? String(localized: "Couldn't re-sync the league.")
        }
    }
}

/// My-team picker plus what the import couldn't carry over, shared by setup and detail.
struct FantasyLeagueInfoSections: View {
    let league: FantasyLeague
    @Binding var myTeamID: String?

    var body: some View {
        Section {
            Picker("My team", selection: $myTeamID) {
                Text("None").tag(String?.none)
                ForEach(league.teams) { team in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(team.name)
                        if let owner = team.ownerName, !owner.isEmpty {
                            Text(owner).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(Optional(team.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("My team")
        } footer: {
            Text("Your team's players show under My Team in the Fantasy hub.")
        }

        if let unmatched = league.teams.first(where: { $0.id == myTeamID })?.unmatched, !unmatched.isEmpty {
            Section {
                ForEach(unmatched, id: \.self) { Text($0) }
            } header: {
                Text("Players we couldn't match")
            } footer: {
                Text("These players won't show live points yet.")
            }
        }

        if !league.unsupportedRules.isEmpty {
            Section {
                ForEach(league.unsupportedRules, id: \.self) { rule in
                    Text(rule).font(.callout.monospaced())
                }
            } header: {
                Text("Scoring rules not applied")
            } footer: {
                Text("Points may differ slightly from \(league.provider.displayName) for players these rules touch.")
            }
        }
    }
}

// MARK: - Demo league

extension FantasyLeague {
    static let demoID = "sleeper.demo"
    /// Fewer players than this and the draft would leave teams short.
    static let demoMinimumPlayers = 40

    var isDemo: Bool { id == Self.demoID }

    /// A four-team league snake-drafted from a week's slate, best scorers first, so My
    /// Team and league scoring can be tried without a Sleeper or ESPN account (and by
    /// App Review). The user's team is the first.
    static func demo(from slate: FantasySlate, scoring: FantasyScoring = .nflHalfPPR,
                     now: Date = Date()) -> FantasyLeague? {
        guard slate.players.count >= demoMinimumPlayers else { return nil }
        // Starters, then a two-man bench.
        let slots = ["QB", "RB", "RB", "WR", "WR", "TE", "K", "DST", "RB", "WR"]
        let starterCount = 8
        var pools: [String: [FantasyPlayerLine]] = [:]
        for line in slate.players {
            let position = line.isDST ? "DST" : (line.position ?? "")
            guard slots.contains(position) else { continue }
            pools[position, default: []].append(line)
        }
        for key in pools.keys {
            pools[key]?.sort { scoring.points($0.stats) > scoring.points($1.stats) }
        }
        let names = [(String(localized: "Your Team"), String(localized: "You")), ("Gridiron Gang", "Sam"),
                     ("Fourth & Long", "Alex"), ("Hail Mary Heroes", "Jordan")]
        var rosters = Array(repeating: [String](), count: names.count)
        var starters = Array(repeating: [String](), count: names.count)
        for (round, position) in slots.enumerated() {
            let order = round.isMultiple(of: 2) ? Array(rosters.indices) : rosters.indices.reversed()
            for team in order {
                guard var pool = pools[position], !pool.isEmpty else { return nil }
                let pick = pool.removeFirst()
                pools[position] = pool
                rosters[team].append(pick.athleteID)
                if round < starterCount { starters[team].append(pick.athleteID) }
            }
        }
        let teams = names.indices.map { i in
            Team(id: String(i + 1), name: names[i].0, ownerName: names[i].1,
                 athleteIDs: rosters[i], starterIDs: starters[i])
        }
        return FantasyLeague(id: demoID, provider: .sleeper, providerLeagueID: "demo",
                             name: String(localized: "Demo League"), season: slate.season, sport: .nfl,
                             scoring: scoring, teams: teams, myTeamID: "1", importedAt: now)
    }
}

// MARK: - ESPN sign-in

/// What the sign-in sheet hands back: the cookies ESPN set once the user signed in, and
/// any league pages they opened on the way (a fallback if the fan API lists nothing).
struct ESPNSignInResult {
    var espnS2: String
    var swid: String
    var leagueIDsSeen: [(id: String, season: Int?)]
}

/// ESPN's own sign-in page in a web view with a throwaway cookie store. Once `espn_s2`
/// shows up (only a signed-in session has it; SWID exists even for guests), the
/// cookies are read and the sheet closes itself.
struct ESPNSignInSheet: View {
    var onSignedIn: (ESPNSignInResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ESPNSignInWebView(isLoading: $isLoading, onSignedIn: onSignedIn)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    if isLoading { ProgressView().padding(.top, 24) }
                }
                .navigationTitle("Sign In to ESPN")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Text("Sign in with your ESPN email. This window closes when you're in.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 640, idealHeight: 720)
        #endif
    }
}

#if os(iOS)
private typealias PlatformViewRepresentable = UIViewRepresentable
#else
private typealias PlatformViewRepresentable = NSViewRepresentable
#endif

private struct ESPNSignInWebView: PlatformViewRepresentable {
    @Binding var isLoading: Bool
    var onSignedIn: (ESPNSignInResult) -> Void

    static let startURL = URL(string: "https://www.espn.com/login?redirectUrl=https%3A%2F%2Fwww.espn.com%2Ffantasy%2Ffootball%2F")!

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeWebView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        context.coordinator.webView = webView
        webView.load(URLRequest(url: Self.startURL))
        return webView
    }

    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateUIView(_ webView: WKWebView, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) { coordinator.tearDown() }
    #else
    func makeNSView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateNSView(_ webView: WKWebView, context: Context) { context.coordinator.parent = self }
    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) { coordinator.tearDown() }
    #endif

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        var parent: ESPNSignInWebView
        weak var webView: WKWebView?
        private var leagueIDsSeen: [(id: String, season: Int?)] = []
        private var pendingCheck: Task<Void, Never>?
        private var finished = false

        init(_ parent: ESPNSignInWebView) { self.parent = parent }

        func tearDown() {
            pendingCheck?.cancel()
            webView?.configuration.websiteDataStore.httpCookieStore.remove(self)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            noteLeague(in: webView.url)
            scheduleCheck()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            noteLeague(in: navigationAction.request.url)
            return .allow
        }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in self.scheduleCheck() }
        }

        private func noteLeague(in url: URL?) {
            guard let url, let found = ESPNFantasy.leagueID(inPage: url),
                  !leagueIDsSeen.contains(where: { $0.id == found.id }) else { return }
            leagueIDsSeen.append(found)
        }

        /// Cookies change in bursts while ESPN signs in (SWID is swapped for the
        /// member's own), so wait for a quiet moment before reading them.
        private func scheduleCheck() {
            guard !finished else { return }
            pendingCheck?.cancel()
            pendingCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                await self?.checkCookies()
            }
        }

        private func checkCookies() async {
            guard !finished, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            let cookies = await store.allCookies()
            func value(_ name: String) -> String? {
                cookies.first { $0.name == name && $0.domain.hasSuffix("espn.com") && !$0.value.isEmpty }?.value
            }
            guard let s2 = value("espn_s2"), let swid = value("SWID") else { return }
            finished = true
            parent.onSignedIn(ESPNSignInResult(espnS2: s2, swid: swid,
                                               leagueIDsSeen: leagueIDsSeen))
        }
    }
}
