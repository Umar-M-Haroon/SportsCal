//
//  UpcomingGameView.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 10/26/22.
//
import SwiftUI
import SportsCalModel

struct UpcomingGameView: View {
    var homeTeam: Team 
    var awayTeam: Team
    var game: Game!
    @Binding var showCountdown: Bool
    @State var accessibilityLabel: String = "days: hours"
    @Environment(Favorites.self) private var favorites
    @Binding var shouldShowSportsCalProAlert: Bool
    @Binding var sheetType: SheetType?
    @State var dateFormat: Int
    @Environment(GameViewModel.self) private var viewModel
    var isFavorite: Bool = false
    var navigationDisabled: Bool = false
    /// The competition, under "vs", where the list around the row doesn't say it.
    var competitionLabel: String? = nil
    var formatter =  Date.RelativeFormatStyle(presentation: .numeric, capitalizationContext: .beginningOfSentence)

    private var isStartingSoon: Bool {
        guard let date = game.standardDate else { return false }
        let interval = date.timeIntervalSinceNow
        return interval > 0 && interval <= 1800 // within 30 minutes
    }

    private var timeColor: Color {
        // "Starting soon" = warning red so it pops; otherwise soft ink that
        // matches the design system's ink hierarchy. Drops the legacy orange
        // (which clashed with the Modern theme's sport accents).
        isStartingSoon ? Color.appLive : Color.appInkSoft
    }

    /// Away on the left, home on the left for soccer (`Game.displaysHomeFirst`).
    private func sideColumn(_ side: GameSituation.Side, leading: Bool) -> some View {
        let isHome = side == .home
        let team = isHome ? homeTeam : awayTeam
        return IndividualTeamView(teamURL: team.strTeamBadge, shortName: team.strTeamShort, longName: team.strTeam,
                                  score: Int((isHome ? game.intHomeScore : game.intAwayScore) ?? ""), isWinning: false, isAway: leading,
                                  record: isHome ? game.homeRecord : game.awayRecord, seed: isHome ? game.homeSeed : game.awaySeed,
                                  seedIsRank: game.isCollegeFootball)
            .frame(maxWidth: .infinity)
    }

    var body: some View {
        let content = VStack(spacing: 6) {
                HStack {
                    sideColumn(game.displayedSides.first, leading: true)
                    VStack(alignment: .center, spacing: 4) {
                        if let date = game.standardDate {
                            if isStartingSoon {
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(Color.appLive)
                                        .frame(width: 5, height: 5)
                                    GameTimeLabel(date: date, isTBD: game.isTimeTBD)
                                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                                        .foregroundStyle(timeColor)
                                }
                            } else {
                                GameTimeLabel(date: date, isTBD: game.isTimeTBD)
                                    .font(.system(.subheadline, design: .monospaced).weight(.medium))
                                    .foregroundStyle(timeColor)
                            }
                            Text("vs")
                                .font(.system(.caption2, design: .monospaced))
                                .tracking(1)
                                .foregroundStyle(Color.appInkFaint)
                        }
                        if let number = game.doubleheaderGame {
                            Text("Game \(number)")
                                .font(.caption2)
                                .foregroundStyle(Color.appInkSoft)
                        }
                        if let network = game.broadcasts?.first {
                            Label(network, systemImage: "tv")
                                .labelStyle(.titleAndIcon)
                                .font(.caption2)
                                .foregroundStyle(Color.appInkSoft)
                                .lineLimit(1)
                                .accessibilityLabel("On \(network)")
                        }
                        if let competitionLabel {
                            Text(competitionLabel)
                                .font(.caption2)
                                .foregroundStyle(Color.appInkFaint)
                                .lineLimit(1)
                        }
                    }
                        .fixedSize(horizontal: true, vertical: false)
                    sideColumn(game.displayedSides.second, leading: false)
                }

                // Baseball: the probable starters, away on the left like the teams.
                if game.homeProbable != nil || game.awayProbable != nil {
                    ProbablePitchersLine(away: game.awayProbable, home: game.homeProbable)
                }

                // Venue for favorites
                if isFavorite, let venue = game.venueName {
                    Text(venue)
                        .font(.caption2)
                        .foregroundStyle(Color.appInkFaint)
                        .frame(maxWidth: .infinity)
                }

                if game.playoff != nil {
                    PlayoffPill(
                        game: game,
                        homeTeamShort: homeTeam.strTeamShort,
                        awayTeamShort: awayTeam.strTeamShort
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                if game.isPreseason {
                    PreseasonPill()
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .contextMenu {
                #if canImport(ActivityKit) && os(iOS)
                AutoFollowButton(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
                    .environment(viewModel)
                #endif
                FavoriteMenu(game: game)
                    .environment(favorites)
                CalendarButton(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, game: game)
                NotifyButton(shouldShowSportsCalProAlert: $shouldShowSportsCalProAlert, sheetType: $sheetType, game: game)
                GameFollowMenu(game: game)
                #if os(iOS)
                OpenGameInNewWindowButton(game: game)
                #endif
            }

        if navigationDisabled {
            content
        } else {
            NavigationLink {
                AdaptiveGameDetail(game: game, homeTeam: homeTeam, awayTeam: awayTeam)
                    .environment(viewModel)
                    .environment(favorites)
            } label: {
                content
            }
            .buttonStyle(.plain)
        }
    }
}

/// "J. Berrios 9-5, 4.17 ERA · R. Ray 9-4, 2.92 ERA" under an upcoming baseball row.
struct ProbablePitchersLine: View {
    let away: ProbablePitcher?
    let home: ProbablePitcher?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            pitcher(away, alignment: .leading)
            Image(systemName: "baseball.fill")
                .font(.caption2)
                .foregroundStyle(Color.appInkFaint)
            pitcher(home, alignment: .trailing)
        }
        .font(.caption2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Probable pitchers: \(away?.name ?? String(localized: "to be announced")) and \(home?.name ?? String(localized: "to be announced"))")
    }

    private func pitcher(_ pitcher: ProbablePitcher?, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(pitcher?.name ?? "TBA")
                .foregroundStyle(Color.appInkSoft)
                .lineLimit(1)
            if let record = pitcher?.record {
                Text(record)
                    .foregroundStyle(Color.appInkFaint)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }
}

#Preview {
    @Previewable @State var favorites = Favorites()
    @Previewable @State var storage = UserDefaultStorage()
    @Previewable @State var viewModel = GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites())
    
    List {
        GameScoreView(homeTeam:
                .init(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), homeScore: 119, awayScore: 89, game:
                .init(strLeague: "\(Leagues.nba.rawValue)", strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strProgress: "Bottom 6th", strTimestamp: "2022-10-30T00:03:00", isoDate: nil), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(nil), isLive: true)
            .environment(favorites)
            .environment(viewModel)
        GameScoreView(homeTeam: .init(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), homeScore: 12, awayScore: 4, game: .init(strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strTimestamp: "2022-10-30T00:03:00", isoDate: nil), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(nil), isLive: true)
            .environment(favorites)
            .environment(viewModel)
        GameScoreView(homeTeam: .init(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), homeScore: 4, awayScore: 3, game: .init(strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strTimestamp: "2022-10-30T00:03:00", isoDate: nil), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(nil), isLive: true)
            .environment(favorites)
            .environment(viewModel)
        GameScoreView(homeTeam: .init(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), homeScore: 4, awayScore: 6, game: .init(strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strTimestamp: "2022-10-30T00:03:00", isoDate: nil), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(nil), isLive: true)
            .environment(favorites)
            .environment(viewModel)
        UpcomingGameView(homeTeam: Team(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), game: .init(strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strTimestamp: "2022-11-21T11:11:00+00:00", isoDate: nil), showCountdown: .constant(true), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(.none), dateFormat: 2, isFavorite: false)
            .environment(favorites)
            .environment(viewModel)
        UpcomingGameView(homeTeam: Team(strTeam: "Colorado Rockies", strTeamShort: "COL", strAlternate: "COL", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/wvbk1d1550584627.png"), awayTeam: Team(strTeam: "Houston Astros", strTeamShort: "HOU", strAlternate: "HOU", strTeamBadge: "https://www.thesportsdb.com/images/media/team/badge/miwigx1521893583.png"), game: .init(strHomeTeam: "4", strAwayTeam: "6", strStatus: "3P", strTimestamp: "2023-03-28T11:12:10+00:00", isoDate: nil), showCountdown: .constant(true), shouldShowSportsCalProAlert: .constant(false), sheetType: .constant(.none), dateFormat: 2, isFavorite: false)
            .environment(favorites)
            .environment(viewModel)
    }
}
