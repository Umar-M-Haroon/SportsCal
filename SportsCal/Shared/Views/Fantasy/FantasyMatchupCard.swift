//
//  FantasyMatchupCard.swift
//  SportsCal
//
//  "This week's matchup" at the top of the Fantasy hub: the user's team against this
//  week's opponent in their imported league, live totals and projections, who's
//  playing now and who's still to play, and where the league's playoffs stand
//  ("Semifinal · Week 16", "Eliminated"). Tapping through shows both lineups.
//
//  Points are the league's own (Sleeper / ESPN) where it has them, else our FPTS with
//  the league's scoring; `FantasyMatchupBoard` decides per player.
//

import SwiftUI
import SportsCalModel

struct FantasyMatchupCard: View {
    let matchup: FantasyMatchup
    let board: FantasyMatchupBoard
    let league: FantasyLeague
    var eliminatedTeams: Set<String> = []

    private var sport: SportType { league.sport }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            scoreRow
            if board.opponent != nil || !board.me.players.isEmpty {
                FantasyMatchupProgressBar(me: board.me.projected, opponent: board.opponent?.projected, tint: Color.app(sport))
            }
            statusLines
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: matchup.playoff?.isPlayoffs == true ? "trophy.fill" : "person.2.fill")
                .foregroundStyle(Color.app(sport))
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let badge = matchup.playoff?.badge {
                FantasyStateBadge(text: badge, state: matchup.playoff?.state)
            }
        }
    }

    /// "Semifinal · Week 16 · Office League", "Week 14 · Office League".
    private var title: String {
        let week = matchup.playoff?.label ?? String(localized: "Week \(matchup.week)")
        return "\(week) · \(league.name)"
    }

    // MARK: Scores

    private var scoreRow: some View {
        HStack(alignment: .top, spacing: 8) {
            column(board.me, fallbackName: "My team", alignment: .leading,
                   isAhead: board.opponent.map { board.me.total > $0.total } ?? false)
            Text("vs")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 22)
            if let opponent = board.opponent {
                column(opponent, fallbackName: "Opponent", alignment: .trailing, isAhead: opponent.total > board.me.total)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(matchup.playoff?.state == .bye ? String(localized: "Bye this round") : String(localized: "No matchup"))
                        .font(.subheadline.weight(.semibold))
                    Text(matchup.playoff?.state == .bye ? String(localized: "Through to the next round") : String(localized: "Nothing to play this week"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func column(_ side: FantasyMatchupBoard.SideScore, fallbackName: String, alignment: HorizontalAlignment,
                        isAhead: Bool) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(teamName(side) ?? fallbackName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(FantasyScoring.format(side.total))
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isAhead ? Color.primary : Color.secondary)
                .contentTransition(.numericText())
            Text("Proj \(FantasyScoring.format(side.projected))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func teamName(_ side: FantasyMatchupBoard.SideScore) -> String? {
        league.teams.first { $0.id == side.teamID }?.name ?? side.name
    }

    // MARK: Who's playing

    @ViewBuilder
    private var statusLines: some View {
        let me = board.me
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.counts(me))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if !me.playingNow.isEmpty {
                namesLine(label: String(localized: "Playing now"), names: me.playingNow.map { Self.shortName($0) }, color: Color.appLive)
            }
            if !me.yetToPlay.isEmpty {
                namesLine(label: String(localized: "Still to play"), names: me.yetToPlay.map { Self.shortName($0) }, color: .secondary)
            }
            if let opponent = board.opponent, !opponent.playingNow.isEmpty || !opponent.yetToPlay.isEmpty {
                Text("\(teamName(opponent) ?? String(localized: "Opponent")): \(opponent.playingNow.count) playing, \(opponent.yetToPlay.count) to play")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if matchup.playoff?.state == .regularSeason, let start = matchup.playoff?.playoffStartWeek {
                Text("Playoffs start Week \(start)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func namesLine(label: String, names: [String], color: Color) -> some View {
        (Text(label + ": ").foregroundStyle(color).fontWeight(.semibold) + Text(names.joined(separator: ", ")))
            .font(.caption)
            .lineLimit(2)
    }

    /// "2 playing now · 4 to play · 3 done".
    static func counts(_ side: FantasyMatchupBoard.SideScore) -> String {
        var parts: [String] = []
        if !side.playingNow.isEmpty { parts.append(String(localized: "\(side.playingNow.count) playing now")) }
        if !side.yetToPlay.isEmpty { parts.append(String(localized: "\(side.yetToPlay.count) to play")) }
        if !side.done.isEmpty { parts.append(String(localized: "\(side.done.count) done")) }
        return parts.isEmpty ? String(localized: "No starters set") : parts.joined(separator: " · ")
    }

    /// "Allen", "DET D/ST".
    static func shortName(_ score: FantasyMatchupBoard.PlayerScore) -> String {
        if score.line?.isDST == true || score.position == "DST" || score.player.slot == "D/ST" {
            return score.line?.teamAbbreviation.map { "\($0) D/ST" } ?? score.name
        }
        let parts = score.name.split(separator: " ")
        guard parts.count > 1 else { return score.name }
        // "Amon-Ra St. Brown" → "St. Brown"; drop "Jr." / "III".
        let suffixes: Set<String> = ["Jr.", String(localized: "Sr."), "II", "III", "IV", "V"]
        var tail = parts.dropFirst().filter { !suffixes.contains(String($0)) }
        if tail.isEmpty { tail = Array(parts.dropFirst()) }
        return tail.joined(separator: " ")
    }
}

/// How far ahead each side is on projections, as one split bar.
struct FantasyMatchupProgressBar: View {
    let me: Double
    let opponent: Double?
    let tint: Color

    var body: some View {
        let total = me + (opponent ?? 0)
        let share = total > 0 && opponent != nil ? max(0.04, min(0.96, me / total)) : 1
        GeometryReader { proxy in
            HStack(spacing: 2) {
                Capsule().fill(tint).frame(width: proxy.size.width * share)
                if opponent != nil {
                    Capsule().fill(Color.secondary.opacity(0.3))
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct FantasyStateBadge: View {
    let text: String
    let state: FantasyPlayoffStatus.State?

    var body: some View {
        let color: Color = switch state {
        case .champion: .appPositive
        case .eliminated, .runnerUp, .missedPlayoffs: .appNegative
        default: .secondary
        }
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

// MARK: - Detail

/// Both lineups side by side in sections, each starter's points, projection and game.
struct FantasyMatchupDetailView: View {
    let matchup: FantasyMatchup
    let board: FantasyMatchupBoard
    let league: FantasyLeague
    var eliminatedTeams: Set<String> = []

    var body: some View {
        List {
            Section {
                FantasyMatchupCard(matchup: matchup, board: board, league: league, eliminatedTeams: eliminatedTeams)
            }
            lineup(board.me, title: name(board.me) ?? "My team")
            if let opponent = board.opponent {
                lineup(opponent, title: name(opponent) ?? "Opponent")
            }
            Section {
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle(matchup.playoff?.roundName ?? "Week \(matchup.week)")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var footer: String {
        var parts = [String(localized: "Points are \(league.provider.displayName)'s where it has them; otherwise counted with \(league.scoring.name). Projections add each player's season average for the part of the game still to play.")]
        if hasEliminated {
            parts.append(String(localized: "OUT: the player's NFL team is out of playoff contention."))
        }
        return parts.joined(separator: " ")
    }

    private var hasEliminated: Bool {
        (board.me.players + (board.opponent?.players ?? [])).contains { isOut($0) }
    }

    private func name(_ side: FantasyMatchupBoard.SideScore) -> String? {
        league.teams.first { $0.id == side.teamID }?.name ?? side.name
    }

    private func isOut(_ score: FantasyMatchupBoard.PlayerScore) -> Bool {
        guard !eliminatedTeams.isEmpty else { return false }
        let keys = [score.player.teamID, score.line?.teamID, score.player.teamAbbreviation?.uppercased(),
                    score.line?.teamAbbreviation?.uppercased()]
        return keys.contains { $0.map(eliminatedTeams.contains) == true }
    }

    @ViewBuilder
    private func lineup(_ side: FantasyMatchupBoard.SideScore, title: String) -> some View {
        Section {
            if side.players.isEmpty {
                Text("No starters set.").foregroundStyle(.secondary)
            }
            ForEach(side.players) { row($0) }
            if !side.bench.isEmpty {
                DisclosureGroup("Bench (\(side.bench.count))") {
                    ForEach(side.bench) { row($0) }
                }
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Text(FantasyScoring.format(side.total) + " pts").monospacedDigit()
            }
        }
    }

    private func row(_ score: FantasyMatchupBoard.PlayerScore) -> some View {
        HStack(spacing: 10) {
            Text(score.player.slot ?? score.position ?? "")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(score.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if isOut(score) {
                        Text("OUT")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.appNegative)
                            .accessibilityLabel("Team out of the NFL playoffs")
                    }
                }
                Text(statusText(score))
                    .font(.caption)
                    .foregroundStyle(score.status == .playing ? Color.appLive : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(FantasyScoring.format(score.points))
                    .font(.body.weight(.bold))
                    .monospacedDigit()
                if score.projected != score.points {
                    Text("Proj \(FantasyScoring.format(score.projected))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func statusText(_ score: FantasyMatchupBoard.PlayerScore) -> String {
        let team = score.line?.teamAbbreviation ?? score.player.teamAbbreviation
        let status: String
        switch score.status {
        case .playing: status = score.line?.gameStatus ?? String(localized: "Playing")
        case .done: status = String(localized: "Final")
        case .yetToPlay(let date): status = date?.formatted(.dateTime.weekday(.abbreviated).hour().minute()) ?? String(localized: "Yet to play")
        case .noGame: status = score.line == nil && score.player.officialPoints == nil ? String(localized: "No game") : String(localized: "Bye")
        }
        let position = score.position
        return [position, team, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - Preview

#Preview("Matchup card") {
    let slate = FantasySlate.preview
    let league = FantasyLeague(
        id: "sleeper.preview", provider: .sleeper, providerLeagueID: "preview", name: "Office League", season: 2026,
        sport: .nfl, scoring: .nflHalfPPR,
        teams: [.init(id: "1", name: "Gibbs Me A Break", athleteIDs: []), .init(id: "2", name: "Chase the Bag", athleteIDs: [])],
        myTeamID: "1", importedAt: Date())
    let matchup = FantasyMatchup(
        leagueID: league.id, week: 13,
        me: .init(teamID: "1", starters: [
            .init(id: "4430737", athleteID: "4430737", slot: "RB", officialPoints: 25.4),
            .init(id: "3918298", athleteID: "3918298", slot: "QB"),
        ]),
        opponent: .init(teamID: "2", starters: [
            .init(id: "4241479", athleteID: "4241479", slot: "WR"),
            .init(id: "4372016", athleteID: "4372016", slot: "TE"),
        ]),
        playoff: FantasyPlayoffStatus(state: .alive, round: 2, rounds: 3, weeks: [16], playoffStartWeek: 15, playoffTeams: 6)
    )
    let board = FantasyMatchupBoard(matchup: matchup, slate: slate, scoring: .nflHalfPPR)
    return NavigationStack {
        List {
            Section { FantasyMatchupCard(matchup: matchup, board: board, league: league) }
        }
    }
}
