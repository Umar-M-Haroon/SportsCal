//
//  WatchTournamentDetailView.swift
//  SportsCalWatch
//
//  Detail view for golf/tennis tournaments.
//  Shows top 5 leaderboard with position, name, score, thruHole.
//

import SwiftUI
import SportsCalModel

struct WatchTournamentDetailView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game
    /// False for snapshots (ImageRenderer can't draw a ScrollView).
    var scrolls = true

    private var leaderboard: [LeaderboardEntry] {
        Array(game.resolvedLeaderboard.prefix(5))
    }

    var body: some View {
        WatchPageScroll(enabled: scrolls) {
            VStack(spacing: 10) {
                // Header
                VStack(spacing: 4) {
                    let sportType = game.sportType ?? .golf
                    Image(systemName: sportType.widgetSystemImage)
                        .font(.title3)
                        .foregroundStyle(WatchTokens.sport(sportType))
                    Text(game.strHomeTeam)
                        .font(.watch(14, weight: .semibold, in: typeSize))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    WatchStatusChip(phase: WatchIndividualPhase.phase(for: game, isLive: isLive))
                }

                // Leaderboard
                if !leaderboard.isEmpty {
                    // Drops the Thru column when the names wouldn't fit (40mm).
                    ViewThatFits(in: .horizontal) {
                        table(showsThru: true)
                        table(showsThru: false)
                    }
                    .situationCard()
                } else if let date = game.standardDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.watch(12, in: typeSize))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Leaderboard")
        .containerBackground(WatchIndividualPhase.background(game.sportType ?? .golf, isLive: isLive), for: .navigation)
        .userActivity("com.komodo.SportsCal.gameDetail") { activity in
            activity.title = game.strHomeTeam
            activity.isEligibleForHandoff = true
            if let eventID = game.idEvent {
                activity.userInfo = ["eventID": eventID]
                activity.webpageURL = URL(string: "https://sportscal.app/g/\(eventID)") // must be http(s): UAUserActivity aborts on other schemes
            }
        }
    }

    private func table(showsThru: Bool) -> some View {
        VStack(spacing: 0) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    Text(verbatim: "#").frame(width: WatchLeaderboardRow.positionWidth(typeSize), alignment: .leading)
                    Text("Player")
                    Spacer(minLength: 2)
                    if showsThru {
                        Text("Thru", comment: "Column header: golf holes played")
                            .frame(width: WatchLeaderboardRow.detailWidth(typeSize))
                    }
                    Text("Score").frame(minWidth: WatchLeaderboardRow.trailingWidth(typeSize), alignment: .trailing)
                }
                .font(.watch(9, weight: .semibold, in: typeSize))
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            }

            ForEach(Array(leaderboard.enumerated()), id: \.offset) { index, entry in
                WatchLeaderboardRow(position: entry.position, name: entry.name,
                                    detail: showsThru ? entry.thruHole : nil, trailing: entry.score)
                if index < leaderboard.count - 1 { Divider() }
            }
        }
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
