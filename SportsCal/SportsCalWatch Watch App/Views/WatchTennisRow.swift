//
//  WatchTennisRow.swift
//  SportsCalWatch
//
//  Compact tennis match row for Apple Watch.
//

import SwiftUI
import SportsCalModel

struct WatchTennisRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game

    var body: some View {
        let accent = WatchTokens.sport(.tennis)
        NavigationLink(value: game) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "tennis.racket")
                        .font(.watch(12, in: typeSize))
                        .foregroundStyle(accent)
                    if let progress = game.displayStatus {
                        Text(progress)
                            .font(.watch(10, weight: .semibold, design: .monospaced, in: typeSize))
                            .foregroundStyle(isLive ? WatchTokens.live : WatchTokens.inkSoft)
                    }
                    Spacer()
                    if isLive {
                        WatchLiveTag(period: nil)
                    }
                }

                // Player rows with set scores
                playerRow(name: game.strAwayTeam, linescores: game.awayLinescores)
                playerRow(name: game.strHomeTeam, linescores: game.homeLinescores)

                if !isLive, let date = game.standardDate {
                    Text(date, style: .time)
                        .font(.watch(10, design: .monospaced, in: typeSize))
                        .foregroundStyle(WatchTokens.inkSoft)
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: WatchTokens.hit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenSummary))
        }
    }

    private func playerRow(name: String, linescores: [Double]?) -> some View {
        HStack(spacing: 4) {
            Text(name)
                .font(.watch(11, design: .rounded, in: typeSize))
                .foregroundStyle(WatchTokens.ink)
                .lineLimit(1)
            Spacer()
            if let scores = linescores {
                ForEach(Array(scores.enumerated()), id: \.offset) { _, score in
                    Text("\(Int(score))")
                        .font(.watch(11, weight: .semibold, design: .monospaced, in: typeSize))
                        .monospacedDigit()
                        .foregroundStyle(WatchTokens.ink)
                        .frame(width: 14)
                }
            }
        }
    }

    /// "Jannik Sinner 4 6 2, Carlos Alcaraz 6 4 3, 3rd Set" / "…, 3:00 PM".
    private var spokenSummary: String {
        func sets(_ scores: [Double]?) -> String? {
            scores.map { $0.map { String(Int($0)) }.joined(separator: " ") }
        }
        var status = game.displayStatus
        if !isLive, game.isCompleted != true, let date = game.standardDate {
            status = date.formatted(date: .omitted, time: .shortened)
        }
        return WatchSpokenStatus.scoreLine(away: game.strAwayTeam, awayScore: sets(game.awayLinescores),
                                           home: game.strHomeTeam, homeScore: sets(game.homeLinescores),
                                           status: status, sport: .tennis)
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
