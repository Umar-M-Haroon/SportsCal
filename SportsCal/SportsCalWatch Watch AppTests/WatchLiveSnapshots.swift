//
//  WatchLiveSnapshots.swift
//  SportsCalWatch Watch AppTests
//
//  Renders the live screen's pages to PNGs in docs/design/watch-3.9/ for design
//  review. Not an assertion suite: it only fails if rendering does. Off unless
//  WATCH_SNAPSHOTS=1 is set (TEST_RUNNER_WATCH_SNAPSHOTS=1 via xcodebuild), so a
//  normal test run doesn't rewrite the PNGs.
//

import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import SportsCalWatch_Watch_App
import SportsCalModel

@MainActor
final class WatchLiveSnapshots {
    /// Screen sizes in points: 46mm Series 10-12, 49mm Ultra 3/4, 42mm Series 10-12
    /// (the smallest current Series), 40mm SE 3 (the smallest watch), and 42mm at a large
    /// accessibility text size.
    private static let sizes: [(name: String, size: CGSize, type: DynamicTypeSize)] = [
        ("46mm", CGSize(width: 208, height: 248), .large),
        ("ultra", CGSize(width: 211, height: 257), .large),
        ("42mm", CGSize(width: 187, height: 223), .large),
        ("40mm", CGSize(width: 162, height: 197), .large),
        ("42mm-ax3", CGSize(width: 187, height: 223), .accessibility3),
    ]

    /// Every render of this run, by case, for the contact sheet.
    private var sheet: [(name: String, images: [CGImage])] = []

    nonisolated private static var outputDirectory: URL {
        // …/SportsCal/SportsCalWatch Watch AppTests/WatchLiveSnapshots.swift → repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/design/watch-3.9", isDirectory: true)
    }

    nonisolated private static var enabled: Bool { ProcessInfo.processInfo.environment["WATCH_SNAPSHOTS"] == "1" }

    @Test(.enabled(if: WatchLiveSnapshots.enabled)) func renderLiveScreens() throws {
        let cases: [(String, Game, WatchLiveLayout)] = [
            ("nba-live-scorebug", WatchPreviewData.nbaLive, .scorebug),
            ("nba-live-minimal-pro", WatchPreviewData.nbaLive, .minimal),
            ("nba-live-teamcolours-pro", WatchPreviewData.nbaLive, .teamColours),
            ("nfl-live-redzone", WatchPreviewData.nflLive, .scorebug),
            ("mlb-live-bases", WatchPreviewData.mlbLive, .scorebug),
            ("nhl-live-powerplay", WatchPreviewData.nhlLive, .scorebug),
            ("soccer-live", WatchPreviewData.soccerLive, .scorebug),
            ("nba-final", WatchPreviewData.nbaFinal, .scorebug),
            ("upcoming", WatchPreviewData.upcoming, .scorebug),
        ]
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        for (name, game, layout) in cases {
            let sides = game.watchSides(teams: [])
            let isLive = WatchLivePhase.isLive(game)
            let isFinal = !isLive && game.isCompleted == true
            let feed = game.sportType == .soccer
                ? WatchPlayFeed.soccerEvents(game.soccerDetails ?? [])
                : WatchPlayFeed.recent(game.sportType == .basketball && isLive ? WatchPreviewData.nbaPlays : [], game: game)
            let score = WatchScorePage(game: game, sides: sides, layout: layout,
                                       lastPlay: (isLive || isFinal) ? WatchPlayFeed.lastPlay(game: game, feed: feed) : nil,
                                       scrolls: false)
            try render(score, title: isLive ? "Live" : (isFinal ? "Final" : "Upcoming"), sides: sides, isFinal: isFinal, name: name)
            if !feed.isEmpty, layout == .scorebug {
                let page = WatchPlayFeedPage(sides: sides, feed: feed, keyEventsOnly: .constant(false), scrolls: false)
                try render(page, title: "Plays", sides: sides, isFinal: isFinal, name: name + "-plays")
            }
            if game.homeLinescores != nil, layout == .scorebug {
                try render(WatchBoxPage(game: game, sides: sides, scrolls: false), title: "Box", sides: sides,
                           isFinal: isFinal, name: name + "-box")
            }
        }
        try writeContactSheet(name: "contact-sheet-live")
    }

    @Test(.enabled(if: WatchLiveSnapshots.enabled)) func renderListsAndDetails() throws {
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        let neutral = WatchPreviewData.upcoming.watchSides(teams: [])

        // List rows (Today / Live / Favorites).
        let rows = VStack(alignment: .leading, spacing: 6) {
            WatchGameRow(game: WatchPreviewData.nbaLive, teams: [], isFavorite: true)
            Divider()
            WatchGameRow(game: WatchPreviewData.nbaFinal, teams: [], isFavorite: false)
            Divider()
            WatchGameRow(game: WatchPreviewData.upcoming, teams: [], isFavorite: false)
            Divider()
            WatchTennisRow(game: WatchPreviewData.tennisLive)
            Divider()
            WatchTournamentRow(game: WatchPreviewData.golfLive)
            Divider()
            WatchRaceRow(game: WatchPreviewData.raceLive)
        }
        try render(rows, title: "Today", sides: neutral, isFinal: true, name: "list-rows")

        try render(WatchTennisDetailView(game: WatchPreviewData.tennisLive, scrolls: false), title: "Match",
                   sides: neutral, isFinal: true, background: WatchIndividualPhase.background(.tennis, isLive: true),
                   name: "tennis-detail")
        try render(WatchTournamentDetailView(game: WatchPreviewData.golfLive, scrolls: false), title: "Leaderboard",
                   sides: neutral, isFinal: true, background: WatchIndividualPhase.background(.golf, isLive: true),
                   name: "golf-detail")
        try render(WatchRaceDetailView(game: WatchPreviewData.raceLive, scrolls: false), title: "Race",
                   sides: neutral, isFinal: true, background: WatchIndividualPhase.background(.racing, isLive: true),
                   name: "race-detail")

        // Onboarding's sports checklist and the team picker's rows (List can't render here).
        let sports = VStack(spacing: 4) {
            Text("Pick Your Sports").font(.system(.headline, design: .rounded).weight(.bold))
            ForEach([SportType.basketball, .soccer, .nfl, .golf], id: \.self) { sport in
                WatchCheckRow(title: sport.watchName, systemImage: sport.widgetSystemImage,
                              accent: WatchTokens.sport(sport), lines: 1, isOn: sport != .golf) {}
            }
        }
        try render(sports, title: "", sides: neutral, isFinal: true, name: "onboarding-sports")
        let teams = VStack(spacing: 4) {
            ForEach(["Boston Celtics", "Brooklyn Nets", "Charlotte Hornets", "Los Angeles Lakers"], id: \.self) { team in
                WatchCheckRow(title: team, systemImage: SportType.basketball.widgetSystemImage, accent: WatchTokens.star,
                              onSymbol: "star.fill", offSymbol: "star", isOn: team.hasPrefix("Boston")) {}
            }
        }
        try render(teams, title: "Basketball", sides: neutral, isFinal: true, name: "onboarding-teams")
        try render(VStack { WatchEmptyState.offline }, title: "Today", sides: neutral, isFinal: true, name: "empty-offline")
        try writeContactSheet(name: "contact-sheet-sizes")
    }

    private func render<V: View>(_ page: V, title: String, sides: (first: WatchSide, second: WatchSide),
                                 isFinal: Bool, background: LinearGradient? = nil, name: String) throws {
        var images: [CGImage] = []
        defer { sheet.append((name, images)) }
        for (sizeName, size, typeSize) in Self.sizes {
            let screen = VStack(alignment: .leading, spacing: 4) {
                // Stand-in for the system nav bar: title on the left, clock on the right.
                HStack {
                    Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
                    Spacer()
                    Text("10:09").font(.system(size: 15, weight: .medium, design: .rounded))
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                // Natural height, cut off at the bottom like the top of a scrolling page.
                page.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
                Spacer(minLength: 0)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped()
            .background(background ?? WatchGameBackground.gradient(sides: sides, isFinal: isFinal))
            .background(.black)
            .foregroundStyle(.white)
            .tint(.orange)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, typeSize)

            let renderer = ImageRenderer(content: screen)
            renderer.scale = 2
            let image = try #require(renderer.cgImage, "render failed: \(name)")
            images.append(image)
            let url = Self.outputDirectory.appendingPathComponent("\(name)-\(sizeName).png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    /// One row per case, one column per size, captioned: the quickest way to compare
    /// the small watch, the Ultra and large text side by side.
    private func writeContactSheet(name: String) throws {
        let columns = Self.sizes.map(\.name)
        let grid = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("").frame(width: 120)
                ForEach(columns, id: \.self) { Text($0).font(.caption).frame(width: 211) }
            }
            ForEach(Array(sheet.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 8) {
                    Text(row.name).font(.caption2).frame(width: 120, alignment: .leading)
                    ForEach(Array(row.images.enumerated()), id: \.offset) { _, image in
                        Image(decorative: image, scale: 2).frame(width: 211, height: 257, alignment: .top)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.1))
        .foregroundStyle(.white)
        let renderer = ImageRenderer(content: grid)
        renderer.scale = 1
        let image = try #require(renderer.cgImage, "contact sheet failed")
        let url = Self.outputDirectory.appendingPathComponent("\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
