//
//  ComplicationRenderTests.swift
//  SportsCalWatch Watch AppTests
//
//  Renders every complication layout × state to PNG (docs/design/watch-3.9/) for
//  design review, and checks each one produces an image. The layouts are compiled
//  into the watch app from SportsCalWatchWidgets/ for exactly this. Sizes are the
//  46mm accessory slots; on a real face the system adds tinting and the corner's
//  curved label, which a plain render can't show.
//

#if os(watchOS)
import SwiftUI
import Testing
import UIKit
import WidgetKit
@testable import SportsCalWatch_Watch_App
import SportsCalModel

@MainActor
struct ComplicationRenderTests {
    private static func at(_ hours: Double) -> Date { Date().addingTimeInterval(hours * 3600) }
    private static let teams = [
        Team(idTeam: "134860", strTeam: "Boston Celtics", strTeamShort: "BOS"),
        Team(idTeam: "134867", strTeam: "Los Angeles Lakers", strTeamShort: "LAL"),
    ]

    private static func nba(_ hours: Double, home: String? = nil, away: String? = nil, status: String? = nil,
                            progress: String? = nil, completed: Bool = false) -> Game {
        Game(idEvent: "n1", idLeague: "4387", strLeague: "NBA", idHomeTeam: "134867", idAwayTeam: "134860",
             strHomeTeam: "Los Angeles Lakers", strAwayTeam: "Boston Celtics", intHomeScore: home, intAwayScore: away,
             strStatus: status, strProgress: progress, strTimestamp: at(hours).ISO8601Format(), isCompleted: completed,
             isoDate: at(hours), homeTeamColor: "552583", awayTeamColor: "007A33")
    }

    /// (name, game, phase, focus on the Celtics)
    private static var cases: [(String, Game, ComplicationPhase, Bool)] {
        [
            ("nba-upcoming", nba(3), .upcoming, false),
            ("team-upcoming", nba(3), .upcoming, true),
            ("nba-live", nba(-1.2, home: "98", away: "102", status: "in", progress: "Q4 2:10"), .live, false),
            ("nba-final", nba(-3, home: "110", away: "114", status: "post", progress: "Final", completed: true), .final, false),
            ("soccer-live", Game(idEvent: "s1", idLeague: "4328", strLeague: "Premier League", strHomeTeam: "Arsenal",
                                 strAwayTeam: "Chelsea", intHomeScore: "2", intAwayScore: "1", strStatus: "in", strProgress: "67'",
                                 strTimestamp: at(-1.1).ISO8601Format(), isoDate: at(-1.1), homeTeamColor: "EF0107",
                                 awayTeamColor: "034694", homeAbbreviation: "ARS", awayAbbreviation: "CHE"), .live, false),
            ("golf-live", Game(idEvent: "g1", idLeague: "4425", strHomeTeam: "The Masters", strAwayTeam: "Scottie Scheffler",
                               strStatus: "in", strProgress: "Round 3", strTimestamp: at(-2).ISO8601Format(), isoDate: at(-2),
                               leaderboardEntries: [LeaderboardEntry(name: "Scottie Scheffler", score: "-12", position: 1, thruHole: "14"),
                                                    LeaderboardEntry(name: "Rory McIlroy", score: "-10", position: 2, thruHole: "15")]), .live, false),
            ("tennis-live", Game(idEvent: "t1", idLeague: "4464", strHomeTeam: "Carlos Alcaraz", strAwayTeam: "Jannik Sinner",
                                 intHomeScore: "1", intAwayScore: "1", strStatus: "in", strProgress: "3rd Set",
                                 strTimestamp: at(-1.5).ISO8601Format(), homeLinescores: [6, 4, 3], awayLinescores: [4, 6, 2],
                                 isoDate: at(-1.5), tournamentName: "Australian Open"), .live, false),
            ("race-upcoming", Game(idEvent: "r1", idLeague: "4370", strHomeTeam: "Australian Grand Prix", strAwayTeam: "",
                                   strTimestamp: at(26).ISO8601Format(), isoDate: at(26),
                                   sessions: [EventSession(sessionType: "qual", sessionName: "Qualifying", date: at(5).ISO8601Format())]), .upcoming, false),
            ("race-live", Game(idEvent: "r2", idLeague: "4370", strHomeTeam: "Australian Grand Prix", strAwayTeam: "",
                               strStatus: "in", strProgress: "Lap 34/58", strTimestamp: at(-0.8).ISO8601Format(), isoDate: at(-0.8),
                               leaderboardEntries: [LeaderboardEntry(name: "Max Verstappen", score: "1", position: 1),
                                                    LeaderboardEntry(name: "Lando Norris", score: "2", position: 2, gap: "+2.4")]), .live, false),
            ("cricket-live", Game(idEvent: "c1", idLeague: "4460", strLeague: "IPL", strHomeTeam: "Mumbai Indians",
                                  strAwayTeam: "Chennai Super Kings", intHomeScore: "144/2", intAwayScore: "187/6", strStatus: "in",
                                  strProgress: "2nd innings", strTimestamp: at(-2.5).ISO8601Format(), isoDate: at(-2.5),
                                  homeTeamColor: "004BA0", awayTeamColor: "F9CD05", homeAbbreviation: "MI", awayAbbreviation: "CSK"), .live, false),
        ]
    }

    private enum Family: String, CaseIterable {
        case circular, rectangular, inline, corner
        var size: CGSize {
            switch self {
            case .circular: CGSize(width: 52, height: 52)
            case .rectangular: CGSize(width: 184, height: 58)
            case .inline: CGSize(width: 184, height: 22)
            case .corner: CGSize(width: 52, height: 52)
            }
        }
    }

    @ViewBuilder
    private static func view(_ family: Family, model: ComplicationGameModel?, liveDetail: Bool) -> some View {
        let empty = ComplicationEmptyState(symbol: "star", title: "No games", detail: "Favorite teams have no games soon")
        switch family {
        case .circular: ComplicationCircularView(model: model, liveDetail: liveDetail, empty: empty)
        case .rectangular: ComplicationRectangularView(model: model, liveDetail: liveDetail, empty: empty)
        case .inline: ComplicationInlineView(model: model, liveDetail: liveDetail, empty: empty)
        case .corner: ComplicationCornerView(model: model, liveDetail: liveDetail, empty: empty)
        }
    }

    private static var outputDirectory: URL {
        // Tests/Snapshots/File.swift → SportsCal/ → repo root.
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/design/watch-3.9/complications", isDirectory: true)
    }

    @discardableResult
    private func render(_ view: some View, size: CGSize, name: String) throws -> UIImage {
        let framed = view
            .frame(width: size.width, height: size.height)
            .foregroundStyle(.white)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 3
        let image = try #require(renderer.uiImage, "\(name) didn't render")
        #expect(image.size.width > 0)
        let data = try #require(image.pngData())
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        try data.write(to: Self.outputDirectory.appendingPathComponent("\(name).png"))
        return image
    }

    @Test func rendersEveryLayoutAndState() throws {
        var rows: [(String, [UIImage])] = []
        for (name, game, phase, focus) in Self.cases {
            let model = ComplicationGameModel(game: game, teams: Self.teams, phase: phase) { focus && $0 == "Boston Celtics" }
            var images: [UIImage] = []
            for family in Family.allCases {
                images.append(try render(Self.view(family, model: model, liveDetail: true), size: family.size,
                                         name: "\(family.rawValue)-\(name)"))
            }
            rows.append((name, images))
        }
        try writeContactSheet(rows)
    }

    /// Every case × family on one page (complications/contact-sheet.png), on a dark
    /// face-like background, for review at a glance.
    private func writeContactSheet(_ rows: [(String, [UIImage])]) throws {
        let sheet = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("").frame(width: 90)
                ForEach(Family.allCases, id: \.self) { family in
                    Text(family.rawValue).font(.system(size: 10)).frame(width: family.size.width)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    Text(row.0).font(.system(size: 10)).frame(width: 90, alignment: .leading)
                    ForEach(Array(row.1.enumerated()), id: \.offset) { index, image in
                        Image(uiImage: image).resizable()
                            .frame(width: Family.allCases[index].size.width, height: Family.allCases[index].size.height)
                    }
                }
            }
        }
        .padding(10)
        .foregroundStyle(.white)
        .background(Color(white: 0.08))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 3
        let data = try #require(renderer.uiImage?.pngData(), "contact sheet didn't render")
        try data.write(to: Self.outputDirectory.appendingPathComponent("contact-sheet.png"))
    }

    @Test func rendersFreeLiveAndEmptyStates() throws {
        let live = ComplicationGameModel(game: Self.nba(-1.2, home: "98", away: "102", status: "in", progress: "Q4 2:10"),
                                         teams: Self.teams, phase: .live) { $0 == "Boston Celtics" }
        for family in Family.allCases {
            try render(Self.view(family, model: live, liveDetail: false), size: family.size, name: "\(family.rawValue)-team-live-free")
            try render(Self.view(family, model: nil, liveDetail: true), size: family.size, name: "\(family.rawValue)-empty")
        }
    }
}
#endif
