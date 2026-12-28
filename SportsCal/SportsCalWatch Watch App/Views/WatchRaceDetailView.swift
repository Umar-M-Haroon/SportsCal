//
//  WatchRaceDetailView.swift
//  SportsCalWatch
//
//  Detail view for F1 races.
//  Shows top 5 drivers with position, name, constructor, gap.
//

import SwiftUI
import SportsCalModel

struct WatchRaceDetailView: View {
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
                    Image(systemName: "flag.checkered.2.crossed")
                        .font(.title3)
                        .foregroundStyle(WatchTokens.sport(.racing))
                    Text(game.strHomeTeam)
                        .font(.watch(14, weight: .semibold, in: typeSize))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    WatchStatusChip(phase: WatchIndividualPhase.phase(for: game, isLive: isLive))
                }

                // Sessions (if available)
                if let sessions = game.sessions, !sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(sessions.enumerated()), id: \.offset) { _, session in
                            HStack {
                                Text(session.displayName)
                                    .font(.watch(10, in: typeSize))
                                Spacer()
                                if let status = session.status {
                                    Text(status)
                                        .font(.watch(9, in: typeSize))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // Leaderboard
                if !leaderboard.isEmpty {
                    VStack(spacing: 0) {
                        if !typeSize.isAccessibilitySize {
                            HStack(spacing: 4) {
                                Text("P", comment: "Column header: race position")
                                    .frame(width: WatchLeaderboardRow.positionWidth(typeSize), alignment: .leading)
                                Text("Driver")
                                Spacer(minLength: 2)
                                Text("Gap")
                            }
                            .font(.watch(9, weight: .semibold, in: typeSize))
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 4)
                            .accessibilityHidden(true)
                        }

                        ForEach(Array(leaderboard.enumerated()), id: \.offset) { index, entry in
                            WatchLeaderboardRow(position: entry.position, name: entry.name, secondary: entry.constructor,
                                                trailing: entry.gap ?? (entry.position == 1 ? String(localized: "Leader") : nil))
                            if index < leaderboard.count - 1 { Divider() }
                        }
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
        .navigationTitle("Race")
        .containerBackground(WatchIndividualPhase.background(.racing, isLive: isLive), for: .navigation)
        .userActivity("com.komodo.SportsCal.gameDetail") { activity in
            activity.title = game.strHomeTeam
            activity.isEligibleForHandoff = true
            if let eventID = game.idEvent {
                activity.userInfo = ["eventID": eventID]
                activity.webpageURL = URL(string: "https://sportscal.app/g/\(eventID)") // must be http(s): UAUserActivity aborts on other schemes
            }
        }
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
