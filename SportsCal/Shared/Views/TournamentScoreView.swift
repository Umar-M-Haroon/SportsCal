//
//  TournamentScoreView.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 2/7/26.
//

import SwiftUI
import SportsCalModel

/// Displays a golf/tennis tournament with a mini leaderboard instead of head-to-head
struct TournamentScoreView: View {
    var game: Game
    @Environment(Favorites.self) private var favorites
    @Environment(GameViewModel.self) private var viewModel
    @Binding var shouldShowSportsCalProAlert: Bool
    @Binding var sheetType: SheetType?
    var isLive: Bool
    @ScaledMetric(relativeTo: .caption) private var positionWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .subheadline) private var scoreWidth: CGFloat = 34

    /// "Tied 3rd, Scottie Scheffler, -12, through 14."
    private func rowLabel(entry: LeaderboardEntry, position: String, isFavorite: Bool) -> String {
        var parts = [GolfScoreStyle.spokenPosition(position), entry.name]
        if isFavorite { parts.append(String(localized: "favorite")) }
        parts.append(entry.score)
        if let today = entry.today, entry.isOnCourse { parts.append(String(localized: "today \(today)", comment: "Golf VoiceOver: today's round score")) }
        if let thru = entry.thruHole {
            parts.append(thru == "F" ? String(localized: "finished round") : String(localized: "through \(thru.replacingOccurrences(of: "*", with: ""))", comment: "Golf VoiceOver: holes completed, \"through 14\""))
        } else if let tee = GolfScoreStyle.teeTimeText(entry) {
            parts.append(String(localized: "tees off \(tee)"))
        }
        return parts.joined(separator: ", ")
    }

    private var sportType: SportType? {
        guard let id = game.idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) else { return nil }
        return SportType(league: league)
    }

    /// Top 5 + any favorite players not already in top 5
    private var displayEntries: [LeaderboardEntry] {
        let all = game.resolvedLeaderboard
        var result = Array(all.prefix(5))
        let favoriteExtras = all.dropFirst(5).filter { favorites.containsPlayer($0.name) }
        for fav in favoriteExtras.prefix(3) {
            result.append(fav)
        }
        return result
    }

    /// The event's tour, when it isn't the default one for its sport (the PGA TOUR for
    /// golf). Nil for tennis, which already groups by tournament.
    private var secondaryTourName: String? {
        guard let raw = game.idLeague, let id = Int(raw), let league = Leagues(rawValue: id),
              league.isGolf, league != .pga else { return nil }
        return league.leagueName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Tournament header
            HStack {
                if viewModel.appStorage.debugMode, game.idEvent?.hasPrefix(DebugGameFactory.isFakeEventPrefix) == true {
                    Text("DEBUG")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .background(.orange, in: RoundedRectangle(cornerRadius: 4))
                }
                if let sport = sportType {
                    Image(systemName: sport.systemImage)
                        .foregroundColor(sport.color)
                }
                if game.isMajor {
                    Text("MAJOR")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.gradient)
                        .clipShape(Capsule())
                }
                Text(game.strHomeTeam)
                    .font(.headline)
                if let tour = secondaryTourName {
                    // Golf runs several tours in the same week — without this, a LIV or
                    // LPGA event is indistinguishable from the PGA TOUR one beside it.
                    Text(tour)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                if isLive {
                    Text("LIVE")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red)
                        .clipShape(Capsule())
                }
            }

            // Round / status info
            if let progress = game.displayStatus {
                Text(progress)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            // Mini leaderboard
            let entries = displayEntries
            if !entries.isEmpty {
                let positions = game.resolvedLeaderboard.golfPositionLabelsByName()
                VStack(spacing: 4) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        let isFavPlayer = favorites.containsPlayer(entry.name)
                        let position = positions[entry.name] ?? "\(entry.position)"
                        HStack(spacing: 6) {
                            Text(position)
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                                .frame(minWidth: positionWidth, alignment: .trailing)
                            HeadshotView(url: entry.headshot, size: 24)
                            if isFavPlayer {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundColor(.yellow)
                            }
                            Text(entry.name)
                                .font(.subheadline)
                                .fontWeight(index == 0 || isFavPlayer ? .semibold : .regular)
                                .lineLimit(1)
                            if entry.isCut == true {
                                Text("CUT")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.red.opacity(0.8))
                                    .clipShape(Capsule())
                            } else if let movement = entry.movement, movement != 0 {
                                HStack(spacing: 1) {
                                    Image(systemName: movement < 0 ? "arrow.up" : "arrow.down")
                                    Text("\(abs(movement))")
                                }
                                .font(.caption2)
                                .foregroundColor(movement < 0 ? .green : .red)
                            }
                            Spacer()
                            if entry.isOnCourse, let thru = entry.thruHole, let today = entry.today {
                                // Today's round and where they are in it.
                                Text("\(today) · \(thru)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            } else if entry.thruHole == nil, let tee = GolfScoreStyle.teeTimeText(entry) {
                                Text(tee)
                                    .font(.caption2)
                                    .foregroundColor(.appAccent)
                            } else if let thru = entry.thruHole {
                                Text(thru)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Text(entry.score)
                                .font(.subheadline.monospacedDigit())
                                .fontWeight(index == 0 ? .semibold : .regular)
                                .foregroundColor(index == 0 ? GolfScoreStyle.color(toPar: entry.score) : .secondary)
                                .frame(minWidth: scoreWidth, alignment: .trailing)
                        }
                        .opacity(entry.isCut == true ? 0.5 : 1.0)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(rowLabel(entry: entry, position: position, isFavorite: isFavPlayer))
                    }
                }
            } else if game.strAwayTeam != "TBD" {
                // Fallback: show leader info when leaderboard isn't available
                HStack {
                    Text(game.strAwayTeam)
                        .font(.subheadline)
                    Spacer()
                    if let score = game.intAwayScore {
                        Text(score)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }
                }
            } else if let date = game.standardDate {
                // Scheduled tournament with no details yet
                GameTimeLabel(date: date, includeDate: true)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            // Action menu
            HStack {
                Spacer()
                Menu {
                    CalendarButton(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, game: game)
                    NotifyButton(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, game: game)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Spacer()
            }
        }
        .padding(.vertical, 4)
    }
}
