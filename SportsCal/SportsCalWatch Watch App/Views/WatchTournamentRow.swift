//
//  WatchTournamentRow.swift
//  SportsCalWatch
//
//  Compact tournament row for Golf/Tennis on Apple Watch.
//

import SwiftUI
import SportsCalModel

struct WatchTournamentRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game

    var body: some View {
        let sportType = game.sportType ?? .golf
        let accent = WatchTokens.sport(sportType)
        NavigationLink(value: game) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: sportType.widgetSystemImage)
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
                        Text("\(leader.position).")
                            .font(.watch(11, weight: .bold, design: .monospaced, in: typeSize))
                            .foregroundStyle(accent)
                        Text(leader.name)
                            .font(.watch(11, design: .rounded, in: typeSize))
                            .foregroundStyle(WatchTokens.ink)
                            .lineLimit(1)
                        Spacer()
                        Text(leader.score)
                            .font(.watch(11, weight: .semibold, design: .monospaced, in: typeSize))
                            .foregroundStyle(WatchTokens.ink)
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

    /// "The Masters, Live, leader Scottie Scheffler -12" / "…, 3:00 PM".
    private var spokenSummary: String {
        var parts = [game.strHomeTeam]
        if isLive {
            parts.append(String(localized: "Live"))
            if let leader = game.resolvedLeaderboard.first {
                parts.append(String(localized: "leader \(leader.name) \(leader.score)"))
            }
        } else if let progress = game.strProgress {
            parts.append(progress)
        } else if let date = game.standardDate {
            parts.append(date.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: ", ")
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
