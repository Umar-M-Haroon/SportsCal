//
//  WatchGameRow.swift
//  SportsCalWatch
//
//  Compact game row for team sports on Apple Watch.
//  Text abbreviations only — no badge images (more legible at 40mm, saves memory).
//

import SwiftUI
import SportsCalModel

struct WatchGameRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game
    let teams: [Team]
    let isFavorite: Bool

    var body: some View {
        NavigationLink(value: game) {
            HStack(spacing: 6) {
                sportIcon
                VStack(alignment: .leading, spacing: 2) {
                    if isLive {
                        liveContent
                    } else if game.isCompleted == true {
                        finalContent
                    } else {
                        upcomingContent
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: WatchTokens.hit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenSummary))
        }
    }

    /// "Boston Celtics 102, Los Angeles Lakers 98, 4th quarter 2:10"; "…, Final";
    /// "Boston Celtics at Los Angeles Lakers, 7:30 PM".
    private var spokenSummary: String {
        if isLive || game.isCompleted == true {
            let status = isLive ? (game.displayStatus ?? String(localized: "Live")) : WatchSpokenStatus.finalStatus
            return WatchSpokenStatus.scoreLine(away: game.strAwayTeam, awayScore: game.compactScore(home: false) ?? "0",
                                               home: game.strHomeTeam, homeScore: game.compactScore(home: true) ?? "0",
                                               status: status, sport: game.sportType)
        }
        let matchup = String(localized: "\(game.strAwayTeam) at \(game.strHomeTeam)")
        guard let date = game.standardDate else { return matchup }
        return "\(matchup), \(date.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: - Sport Icon

    private var sportIcon: some View {
        Group {
            if let sportType = game.sportType {
                Image(systemName: sportType.widgetSystemImage)
                    .font(.watch(12, in: typeSize))
                    .foregroundStyle(WatchTokens.sport(sportType))
                    .frame(width: 16)
            }
        }
    }

    // MARK: - Live Game

    private var liveContent: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(awayAbbr)
                    .font(.watch(13, weight: isFavorite && favoriteTeams.contains(game.strAwayTeam) ? .bold : .regular, design: .rounded, in: typeSize))
                Spacer()
                Text(game.compactScore(home: false) ?? "0")
                    .font(.watch(13, weight: .heavy, design: .rounded, in: typeSize))
                    .monospacedDigit()
            }
            HStack(spacing: 4) {
                Text(homeAbbr)
                    .font(.watch(13, weight: isFavorite && favoriteTeams.contains(game.strHomeTeam) ? .bold : .regular, design: .rounded, in: typeSize))
                Spacer()
                Text(game.compactScore(home: true) ?? "0")
                    .font(.watch(13, weight: .heavy, design: .rounded, in: typeSize))
                    .monospacedDigit()
            }
            if let progress = game.displayStatus {
                WatchLiveTag(period: progress)
            }
        }
    }

    // MARK: - Final Score

    private var finalContent: some View {
        let homeWon = game.isAhead(home: true)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(awayAbbr)
                    .font(.watch(13, design: .rounded, in: typeSize))
                    .foregroundStyle(homeWon ? WatchTokens.inkSoft : WatchTokens.ink)
                Spacer()
                Text(game.compactScore(home: false) ?? "0")
                    .font(.watch(13, weight: .heavy, design: .rounded, in: typeSize))
                    .monospacedDigit()
                    .foregroundStyle(homeWon ? WatchTokens.inkSoft : WatchTokens.ink)
            }
            HStack(spacing: 4) {
                Text(homeAbbr)
                    .font(.watch(13, design: .rounded, in: typeSize))
                    .foregroundStyle(homeWon ? WatchTokens.ink : WatchTokens.inkSoft)
                Spacer()
                Text(game.compactScore(home: true) ?? "0")
                    .font(.watch(13, weight: .heavy, design: .rounded, in: typeSize))
                    .monospacedDigit()
                    .foregroundStyle(homeWon ? WatchTokens.ink : WatchTokens.inkSoft)
            }
            Text(WatchSpokenStatus.finalStatus.uppercased())
                .font(.watch(9, weight: .semibold, design: .monospaced, in: typeSize))
                .tracking(1)
                .foregroundStyle(WatchTokens.inkFaint)
        }
    }

    // MARK: - Upcoming Game

    private var upcomingContent: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(awayAbbr) vs \(homeAbbr)")
                .font(.watch(13, weight: isFavorite ? .semibold : .regular, design: .rounded, in: typeSize))
            if let date = game.standardDate {
                Text(date, style: .time)
                    .font(.watch(11, design: .monospaced, in: typeSize))
                    .foregroundStyle(WatchTokens.inkSoft)
            }
        }
    }

    // MARK: - Helpers

    private var isLive: Bool { WatchLivePhase.isLive(game) }

    private var homeAbbr: String {
        if let code = game.homeAbbreviation, !code.isEmpty { return code }
        return abbreviation(teamID: game.idHomeTeam, name: game.strHomeTeam)
    }

    private var awayAbbr: String {
        if let code = game.awayAbbreviation, !code.isEmpty { return code }
        return abbreviation(teamID: game.idAwayTeam, name: game.strAwayTeam)
    }

    private var favoriteTeams: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "Favorites") ?? [])
    }

    private func abbreviation(teamID: String?, name: String) -> String {
        if let team = Team.getTeamInfoFrom(teams: teams, teamID: teamID, teamName: name),
           let short = team.strTeamShort {
            return short
        }
        return Team.shortCode(strTeamShort: nil, name: name)
    }
}
