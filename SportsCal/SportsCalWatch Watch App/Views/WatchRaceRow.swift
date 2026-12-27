//
//  WatchRaceRow.swift
//  SportsCalWatch
//
//  Compact F1 race row for Apple Watch.
//

import SwiftUI
import SportsCalModel

struct WatchRaceRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game

    var body: some View {
        let accent = WatchTokens.sport(.racing)
        NavigationLink(value: game) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "flag.checkered.2.crossed")
                        .font(.watch(12, in: typeSize))
                        .foregroundStyle(accent)
                    Text(game.strHomeTeam)
                        .font(.watch(12, weight: .semibold, design: .rounded, in: typeSize))
                        .foregroundStyle(WatchTokens.ink)
                        .lineLimit(1)
                    Spacer()
                    if isLive {
                        WatchLiveTag(period: nil)
                    }
                }

                if isLive, let leader = game.resolvedLeaderboard.first {
                    HStack(spacing: 4) {
                        Text("P\(leader.position)")
                            .font(.watch(11, weight: .bold, design: .monospaced, in: typeSize))
                            .foregroundStyle(accent)
                        Text(leader.name)
                            .font(.watch(11, design: .rounded, in: typeSize))
                            .foregroundStyle(WatchTokens.ink)
                            .lineLimit(1)
                        Spacer()
                        if let gap = leader.gap, !gap.isEmpty {
                            Text(gap)
                                .font(.watch(10, design: .monospaced, in: typeSize))
                                .foregroundStyle(WatchTokens.inkSoft)
                        }
                    }
                } else if let date = game.standardDate {
                    HStack {
                        if let progress = game.strProgress {
                            Text(progress)
                                .font(.watch(10, design: .monospaced, in: typeSize))
                                .foregroundStyle(WatchTokens.inkSoft)
                        } else {
                            Text(date, style: .time)
                                .font(.watch(10, design: .monospaced, in: typeSize))
                                .foregroundStyle(WatchTokens.inkSoft)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: WatchTokens.hit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenSummary))
        }
    }

    /// "Australian Grand Prix, Live, leader Max Verstappen" / "…, 3:00 PM".
    private var spokenSummary: String {
        var parts = [game.strHomeTeam]
        if isLive {
            parts.append(String(localized: "Live"))
            if let leader = game.resolvedLeaderboard.first { parts.append(String(localized: "leader \(leader.name)")) }
        } else if let progress = game.strProgress {
            parts.append(progress)
        } else if let date = game.standardDate {
            parts.append(date.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: ", ")
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
