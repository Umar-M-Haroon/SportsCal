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
struct WatchLiveSnapshots {
    /// Screen sizes in points: 46mm Series 10/11 and 49mm Ultra 3.
    private static let sizes: [(name: String, size: CGSize)] = [
        ("46mm", CGSize(width: 208, height: 248)),
        ("ultra", CGSize(width: 211, height: 257)),
    ]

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
    }

    private func render<V: View>(_ page: V, title: String, sides: (first: WatchSide, second: WatchSide),
                                 isFinal: Bool, name: String) throws {
        for (sizeName, size) in Self.sizes {
            let screen = VStack(alignment: .leading, spacing: 4) {
                // Stand-in for the system nav bar: title on the left, clock on the right.
                HStack {
                    Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
                    Spacer()
                    Text("10:09").font(.system(size: 15, weight: .medium, design: .rounded))
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                page.padding(.horizontal, 6)
                Spacer(minLength: 0)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped()
            .background(WatchGameBackground.gradient(sides: sides, isFinal: isFinal))
            .background(.black)
            .foregroundStyle(.white)
            .tint(.orange)
            .environment(\.colorScheme, .dark)

            let renderer = ImageRenderer(content: screen)
            renderer.scale = 2
            let image = try #require(renderer.cgImage, "render failed: \(name)")
            let url = Self.outputDirectory.appendingPathComponent("\(name)-\(sizeName).png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }
}
