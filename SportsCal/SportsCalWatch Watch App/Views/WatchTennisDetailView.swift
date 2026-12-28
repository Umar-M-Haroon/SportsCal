//
//  WatchTennisDetailView.swift
//  SportsCalWatch
//
//  Detail view for tennis matches.
//  Shows player names and set-by-set score columns.
//

import SwiftUI
import SportsCalModel

struct WatchTennisDetailView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let game: Game
    /// False for snapshots (ImageRenderer can't draw a ScrollView).
    var scrolls = true
    /// Set columns: narrow enough that a 40mm watch keeps the player's surname.
    private var setWidth: CGFloat { WatchTypeScale.scaled(18, typeSize) }

    var body: some View {
        WatchPageScroll(enabled: scrolls) {
            VStack(spacing: 12) {
                // Header
                VStack(spacing: 4) {
                    Image(systemName: "tennis.racket")
                        .font(.title3)
                        .foregroundStyle(WatchTokens.sport(.tennis))
                    WatchStatusChip(phase: WatchIndividualPhase.phase(for: game, isLive: isLive))
                }

                // Score Table
                VStack(spacing: 0) {
                    let setCount = max(
                        game.homeLinescores?.count ?? 0,
                        game.awayLinescores?.count ?? 0
                    )

                    // Header
                    if setCount > 0 {
                        HStack(spacing: 4) {
                            Text(typeSize.isAccessibilitySize ? "" : String(localized: "Player"))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(0..<setCount, id: \.self) { i in
                                Text("S\(i + 1)", comment: "Column header: tennis set number")
                                    .frame(width: setWidth)
                            }
                            Text("W", comment: "Column header: tennis sets won")
                                .frame(width: setWidth)
                        }
                        .font(.watch(9, weight: .semibold, in: typeSize))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)
                    }

                    // Away player
                    playerScoreRow(
                        name: game.strAwayTeam,
                        linescores: game.awayLinescores,
                        setsWon: game.intAwayScore,
                        setCount: setCount
                    )

                    Divider()

                    // Home player
                    playerScoreRow(
                        name: game.strHomeTeam,
                        linescores: game.homeLinescores,
                        setsWon: game.intHomeScore,
                        setCount: setCount
                    )
                }
                .situationCard()

                // Match date
                if !isLive, let date = game.standardDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.watch(11, in: typeSize))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Match")
        .containerBackground(WatchIndividualPhase.background(.tennis, isLive: isLive), for: .navigation)
        .userActivity("com.komodo.SportsCal.gameDetail") { activity in
            activity.title = "\(game.strAwayTeam) vs \(game.strHomeTeam)"
            activity.isEligibleForHandoff = true
            if let eventID = game.idEvent {
                activity.userInfo = ["eventID": eventID]
                activity.webpageURL = URL(string: "https://sportscal.app/g/\(eventID)") // must be http(s): UAUserActivity aborts on other schemes
            }
        }
    }

    private func playerScoreRow(name: String, linescores: [Double]?, setsWon: String?, setCount: Int) -> some View {
        // The name beside the sets when it fits; on its own line above them on a
        // small watch or at large text sizes.
        let nameText = Text(typeSize.isAccessibilitySize ? name : WatchNames.short(name))
            .font(.watch(11, weight: .medium, in: typeSize))
        let sets = HStack(spacing: 4) {
            ForEach(0..<setCount, id: \.self) { i in
                let scores = linescores ?? []
                Text(i < scores.count ? "\(Int(scores[i]))" : "–")
                    .font(.watch(12, weight: .medium, design: .monospaced, in: typeSize))
                    .frame(width: setWidth)
            }
            Text(setsWon ?? "–")
                .font(.watch(12, weight: .bold, design: .monospaced, in: typeSize))
                .frame(width: setWidth)
        }
        let stacked = VStack(alignment: .leading, spacing: 2) {
            nameText.lineLimit(2)
            sets.frame(maxWidth: .infinity, alignment: .trailing)
        }
        return Group {
            if typeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        nameText.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        sets
                    }
                    stacked
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([name, linescores.map { $0.map { String(Int($0)) }.joined(separator: " ") },
                                  setsWon.flatMap { Int($0) }.map { String(localized: "\($0) sets won") }].compactMap { $0 }.joined(separator: ", ")))
    }

    private var isLive: Bool { WatchIndividualPhase.isLive(game) }
}
