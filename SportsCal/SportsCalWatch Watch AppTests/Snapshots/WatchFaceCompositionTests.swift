//
//  WatchFaceCompositionTests.swift
//  SportsCalWatch Watch AppTests
//
//  App Store shots of the complications: the real complication views drawn on a
//  watch-face-like composition (the simulator can't be driven into the face editor),
//  at the exact App Store pixel sizes. Writes to docs/design/watch-3.9/faces/.
//  Scores are moments seen live on Dec 27 2026 (prod /watch/snapshot and the app).
//

#if os(watchOS)
import SwiftUI
import Testing
import UIKit
import WidgetKit
@testable import SportsCalWatch_Watch_App
import SportsCalModel

@MainActor
struct WatchFaceCompositionTests {
    private static func at(_ hours: Double) -> Date { Date().addingTimeInterval(hours * 3600) }

    private static let teams = [
        Team(idTeam: "134934", strTeam: "Dallas Cowboys", strTeamShort: "DAL"),
        Team(idTeam: "134928", strTeam: "Jacksonville Jaguars", strTeamShort: "JAX"),
        Team(idTeam: "134865", strTeam: "Golden State Warriors", strTeamShort: "GSW"),
        Team(idTeam: "134886", strTeam: "Minnesota Timberwolves", strTeamShort: "MIN"),
        Team(idTeam: "134840", strTeam: "New Jersey Devils", strTeamShort: "NJD"),
        Team(idTeam: "134830", strTeam: "Boston Bruins", strTeamShort: "BOS"),
        Team(idTeam: "134939", strTeam: "Detroit Lions", strTeamShort: "DET"),
        Team(idTeam: "134935", strTeam: "New York Giants", strTeamShort: "NYG"),
    ]

    private static var cowboys: Game {
        Game(idEvent: "2475608", idLeague: "4391", strLeague: "NFL", idHomeTeam: "134934", idAwayTeam: "134928",
             strHomeTeam: "Dallas Cowboys", strAwayTeam: "Jacksonville Jaguars", intHomeScore: "17", intAwayScore: "20",
             strStatus: "in", strProgress: "11:50 - 3rd", strTimestamp: at(-1.6).ISO8601Format(), isCompleted: false,
             isoDate: at(-1.6), homeTeamColor: "002a5c", awayTeamColor: "007487")
    }

    private static var warriors: Game {
        Game(idEvent: "2602109", idLeague: "4387", strLeague: "NBA", idHomeTeam: "134865", idAwayTeam: "134886",
             strHomeTeam: "Golden State Warriors", strAwayTeam: "Minnesota Timberwolves", intHomeScore: "48", intAwayScore: "28",
             strStatus: "in", strProgress: "6:38 - 2nd", strTimestamp: at(-0.8).ISO8601Format(), isCompleted: false,
             isoDate: at(-0.8), homeTeamColor: "fdb927", awayTeamColor: "266092")
    }

    private static var devils: Game {
        Game(idEvent: "2592099", idLeague: "4380", strLeague: "NHL", idHomeTeam: "134840", idAwayTeam: "134830",
             strHomeTeam: "New Jersey Devils", strAwayTeam: "Boston Bruins", intHomeScore: "1", intAwayScore: "4",
             strStatus: "in", strProgress: "8:53 - 3rd", strTimestamp: at(-2).ISO8601Format(), isCompleted: false,
             isoDate: at(-2), homeTeamColor: "e30b2b", awayTeamColor: "fcb514")
    }

    private static var lions: Game {
        Game(idEvent: "2475609", idLeague: "4391", strLeague: "NFL", idHomeTeam: "134939", idAwayTeam: "134935",
             strHomeTeam: "Detroit Lions", strAwayTeam: "New York Giants",
             strTimestamp: at(17.5).ISO8601Format(), isCompleted: false, isoDate: at(17.5),
             homeTeamColor: "0076b6", awayTeamColor: "0b2265")
    }

    private static func model(_ game: Game, _ phase: ComplicationPhase, focus: String? = nil) -> ComplicationGameModel {
        ComplicationGameModel(game: game, teams: teams, phase: phase) { $0 == focus }
    }

    /// App Store watch sizes in points (@2x): 46mm Series 11 = 416×496 px, Ultra 3 = 422×514 px.
    private static let sizes: [(String, CGSize)] = [
        ("46mm", CGSize(width: 208, height: 248)),
        ("ultra", CGSize(width: 211, height: 257)),
    ]

    private static var outputDirectory: URL {
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/design/watch-3.9/faces", isDirectory: true)
    }

    private static let clockTime = "7:41"

    // MARK: - Faces

    /// Modular-style face: date + time, the team complication large, three circulars.
    private struct ModularFace: View {
        let size: CGSize
        var body: some View {
            let pad: CGFloat = size.width * 0.045
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("SUN 27")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(red: 1, green: 0.27, blue: 0.23))
                    Spacer()
                    Text(WatchFaceCompositionTests.clockTime)
                        .font(.system(size: 38, weight: .medium, design: .rounded))
                        .monospacedDigit()
                }
                .padding(.top, size.height * 0.06)
                Spacer(minLength: 0)
                ComplicationRectangularView(model: WatchFaceCompositionTests.model(cowboys, .live, focus: "Dallas Cowboys"),
                                            liveDetail: true, empty: ComplicationEmptyState())
                    .frame(width: size.width - pad * 2 - 12, height: 64, alignment: .leading)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.09)))
                Spacer(minLength: 0)
                HStack {
                    circular(warriors)
                    Spacer()
                    circular(devils)
                    Spacer()
                    circular(lions, phase: .upcoming)
                }
                .padding(.bottom, size.height * 0.04)
            }
            .padding(.horizontal, pad)
            .frame(width: size.width, height: size.height)
            .foregroundStyle(.white)
            .background(Color.black)
        }

        private func circular(_ game: Game, phase: ComplicationPhase = .live) -> some View {
            ComplicationCircularView(model: WatchFaceCompositionTests.model(game, phase), liveDetail: true,
                                     empty: ComplicationEmptyState())
                .frame(width: 54, height: 54)
                .background(Circle().fill(Color(white: 0.13)))
                .clipShape(Circle())
        }
    }

    /// Smart Stack: the time up top and the Favorite Games cards stacked under it.
    private struct SmartStackFace: View {
        let size: CGSize
        var body: some View {
            let pad: CGFloat = size.width * 0.04
            VStack(spacing: 6) {
                Text(WatchFaceCompositionTests.clockTime)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 8)
                    .padding(.top, size.height * 0.035)
                card(model(cowboys, .live, focus: "Dallas Cowboys"))
                card(model(warriors, .live, focus: "Golden State Warriors"))
                card(model(lions, .upcoming))
                    .opacity(0.55)
                    .scaleEffect(0.94, anchor: .top)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, pad)
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped()
            .foregroundStyle(.white)
            .background(
                LinearGradient(colors: [Color(red: 0.05, green: 0.09, blue: 0.2), .black], startPoint: .top, endPoint: .bottom)
            )
        }

        private func card(_ model: ComplicationGameModel) -> some View {
            ComplicationRectangularView(model: model, liveDetail: true, empty: ComplicationEmptyState())
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.16)))
        }

        private func model(_ game: Game, _ phase: ComplicationPhase, focus: String? = nil) -> ComplicationGameModel {
            WatchFaceCompositionTests.model(game, phase, focus: focus)
        }
    }

    private func write(_ view: some View, name: String) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.uiImage, "\(name) didn't render")
        let data = try #require(image.pngData())
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        try data.write(to: Self.outputDirectory.appendingPathComponent("\(name).png"))
    }

    @Test func rendersFaceCompositions() throws {
        for (label, size) in Self.sizes {
            try write(ModularFace(size: size), name: "face-modular-\(label)")
            try write(SmartStackFace(size: size), name: "face-smartstack-\(label)")
        }
    }
}
#endif
