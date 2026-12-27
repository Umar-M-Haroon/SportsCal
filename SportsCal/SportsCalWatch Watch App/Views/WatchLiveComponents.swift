//
//  WatchLiveComponents.swift
//  SportsCalWatch Watch App
//
//  Building blocks of the live game screen: team colours, the status chip, the
//  per-sport situation widgets (bases diamond, down-and-distance strip, power play)
//  and the play-feed row. Each is small and previewable on its own.
//

import SwiftUI
import SportsCalModel

// MARK: - Team colours

enum WatchTeamColor {
    /// A team's hex colour ("1D428A" / "#1D428A") nudged to read on the watch's black:
    /// near-black lifts toward white. Nil when unknown or malformed.
    static func color(_ hex: String?) -> Color? {
        guard let rgb = rgb(hex) else { return nil }
        let color = Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1)
        return luminance(rgb) < 0.2 ? color.mix(with: .white, by: 0.4) : color
    }

    /// The colour as it is, for a solid fill, and the ink that reads on it. Grey with
    /// white ink when unknown.
    static func slab(_ hex: String?) -> (fill: Color, ink: Color) {
        guard let rgb = rgb(hex) else { return (Color(white: 0.24), .white) }
        let fill = Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1)
        return (fill, luminance(rgb) > 0.6 ? .black : .white)
    }

    private static func rgb(_ hex: String?) -> (r: Double, g: Double, b: Double)? {
        guard var hex = hex?.trimmingCharacters(in: .whitespaces) else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    private static func luminance(_ rgb: (r: Double, g: Double, b: Double)) -> Double {
        0.2126 * rgb.r + 0.7152 * rgb.g + 0.0722 * rgb.b
    }
}

// MARK: - One side, resolved for display

/// Everything the score page draws for one team.
struct WatchSide: Equatable {
    let side: GameSituation.Side
    let name: String
    let code: String
    let score: String
    let colorHex: String?
    let isAhead: Bool
    let record: String?
    let redCards: Int
    let timeouts: Int?

    var color: Color? { WatchTeamColor.color(colorHex) }
}

extension Game {
    /// Both sides in display order (home first for soccer), ready to draw.
    func watchSides(teams: [Team]) -> (first: WatchSide, second: WatchSide) {
        func code(_ id: String?, _ name: String, _ abbreviation: String?) -> String {
            if let abbreviation, !abbreviation.isEmpty { return abbreviation }
            if let team = Team.getTeamInfoFrom(teams: teams, teamID: id, teamName: name), let short = team.strTeamShort {
                return short
            }
            return Team.shortCode(strTeamShort: nil, name: name, idTeam: id)
        }
        let home = WatchSide(side: .home, name: strHomeTeam, code: code(idHomeTeam, strHomeTeam, homeAbbreviation),
                             score: compactScore(home: true) ?? "0", colorHex: homeTeamColor,
                             isAhead: isAhead(home: true), record: homeRecord,
                             redCards: sportType == .soccer ? redCards(.home) : 0,
                             timeouts: sportType == .nfl ? situation?.homeTimeouts : nil)
        let away = WatchSide(side: .away, name: strAwayTeam, code: code(idAwayTeam, strAwayTeam, awayAbbreviation),
                             score: compactScore(home: false) ?? "0", colorHex: awayTeamColor,
                             isAhead: isAhead(home: false), record: awayRecord,
                             redCards: sportType == .soccer ? redCards(.away) : 0,
                             timeouts: sportType == .nfl ? situation?.awayTimeouts : nil)
        return displayOrdered(home: home, away: away)
    }
}

// MARK: - Status chip

/// Where the game is: a pulsing live clock, a grey FINAL pill, or the start time.
struct WatchStatusChip: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    enum Phase: Equatable {
        case live(String?)
        case final(String)
        case upcoming(Date?)
    }

    let phase: Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch phase {
        case .live(let clock):
            HStack(spacing: 4) {
                Circle()
                    .fill(WatchTokens.live)
                    .frame(width: 6, height: 6)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                Text(clock ?? String(localized: "LIVE"))
                    .font(.watch(13, weight: .bold, design: .rounded, in: typeSize))
                    .monospacedDigit()
                    .foregroundStyle(WatchTokens.live)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(clock.map { String(localized: "Live, \(WatchSpokenStatus.spoken($0))") } ?? String(localized: "Live")))
        case .final(let label):
            Text(label.uppercased())
                .font(.watch(11, weight: .heavy, design: .monospaced, in: typeSize))
                .tracking(1.5)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(WatchTokens.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(WatchTokens.alt, in: Capsule())
        case .upcoming(let date):
            if let date {
                VStack(spacing: 0) {
                    Text(date, style: .time)
                        .font(.watch(14, weight: .semibold, design: .rounded, in: typeSize))
                    if !Calendar.current.isDateInToday(date) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(.watch(10, design: .rounded, in: typeSize))
                            .foregroundStyle(WatchTokens.inkSoft)
                    }
                }
            } else {
                Text("Upcoming")
                    .font(.watch(12, weight: .semibold, design: .rounded, in: typeSize))
                    .foregroundStyle(WatchTokens.inkSoft)
            }
        }
    }
}

// MARK: - Baseball

/// Three bases as a diamond, runners filled, with the outs as dots beneath.
struct WatchBasesView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let onFirst: Bool
    let onSecond: Bool
    let onThird: Bool
    let outs: Int?
    var tint: Color = WatchTokens.star

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                base(onSecond).offset(y: -6)
                base(onThird).offset(x: -10, y: 4)
                base(onFirst).offset(x: 10, y: 4)
            }
            .frame(width: 34, height: 26)
            if let outs {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(index < outs ? WatchTokens.ink : WatchTokens.inkFaint.opacity(0.5))
                            .frame(width: 5, height: 5)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
    }

    private func base(_ occupied: Bool) -> some View {
        Rectangle()
            .fill(occupied ? tint : Color.clear)
            .overlay(Rectangle().stroke(occupied ? tint : WatchTokens.inkSoft, lineWidth: 1.2))
            .frame(width: 9, height: 9)
            .rotationEffect(.degrees(45))
    }

    private var spoken: String {
        let runners = [onFirst ? String(localized: "first") : nil, onSecond ? String(localized: "second") : nil,
                       onThird ? String(localized: "third") : nil].compactMap { $0 }
        let base = runners.isEmpty ? String(localized: "Bases empty") : String(localized: "Runners on \(runners.formatted())")
        return outs.map { String(localized: "\(base), \($0) outs") } ?? base
    }
}

// MARK: - Football

/// The field as a strip: the ball's spot, which way the offence is going, the red zone.
struct WatchFieldStrip: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Yards from the away end zone (ESPN's 0-100 `yardLine`).
    let yardLine: Int
    let possession: GameSituation.Side?
    let isRedZone: Bool
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = width * CGFloat(min(max(yardLine, 0), 100)) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Color.green.opacity(0.22))
                // Midfield
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1).offset(x: width / 2)
                if isRedZone {
                    Capsule()
                        .fill(WatchTokens.live.opacity(0.35))
                        .frame(width: width * 0.2)
                        .offset(x: possession == .home ? 0 : width * 0.8)
                }
                Image(systemName: possession == .home ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill")
                    .font(.watch(7, in: typeSize))
                    .foregroundStyle(tint)
                    .offset(x: max(0, min(width - 7, x - 3.5)))
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

/// Three pips for football timeouts left.
struct WatchTimeoutPips: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let count: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index < count ? tint : tint.opacity(0.25))
                    .frame(width: 6, height: 2.5)
            }
        }
        .accessibilityLabel(Text("\(count) timeouts left"))
    }
}

// MARK: - Possession mark

/// A small dot beside the team with the ball (or at bat).
struct WatchPossessionMark: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let sport: SportType?

    var body: some View {
        Image(systemName: symbol)
            .font(.watch(8, weight: .bold, in: typeSize))
            .foregroundStyle(WatchTokens.star)
            .accessibilityLabel(Text(sport == .mlb ? String(localized: "At bat") : String(localized: "Has the ball")))
    }

    private var symbol: String {
        switch sport {
        case .nfl: return "football.fill"
        case .basketball: return "basketball.fill"
        case .mlb: return "baseball.fill"
        default: return "circle.fill"
        }
    }
}

// MARK: - Feed row

/// One play in the wrist feed: time on top, the text, and the score after a scoring play.
struct WatchFeedRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: WatchFeedItem
    var sideColor: Color? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            marker
                .frame(width: 10)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                if let time = item.time {
                    Text(time)
                        .font(.watch(10, weight: .semibold, design: .monospaced, in: typeSize))
                        .foregroundStyle(WatchTokens.inkFaint)
                }
                Text(item.text)
                    .font(.watch(13, weight: item.kind == .score ? .semibold : .regular, design: .rounded, in: typeSize))
                    .foregroundStyle(item.kind == .play ? WatchTokens.inkSoft : WatchTokens.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let score = item.score {
                    Text(score)
                        .font(.watch(12, weight: .heavy, design: .rounded, in: typeSize))
                        .monospacedDigit()
                        .foregroundStyle(.tint)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var marker: some View {
        switch item.kind {
        case .score:
            Circle().fill(sideColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint)).frame(width: 7, height: 7)
        case .card:
            RoundedRectangle(cornerRadius: 1)
                .fill(item.isRed == true ? Color.red : Color.yellow)
                .frame(width: 6, height: 9)
        case .play:
            Circle().stroke(WatchTokens.inkFaint, lineWidth: 1).frame(width: 5, height: 5)
        }
    }
}

// MARK: - Previews

#Preview("Bases · 1st & 3rd, 2 out") {
    WatchBasesView(onFirst: true, onSecond: false, onThird: true, outs: 2)
}

#Preview("Field strip · red zone") {
    WatchFieldStrip(yardLine: 88, possession: .away, isRedZone: true, tint: .white)
        .padding()
}

#Preview("Status chips") {
    VStack(spacing: 8) {
        WatchStatusChip(phase: .live("Q4 2:14"))
        WatchStatusChip(phase: .final("Final/OT"))
        WatchStatusChip(phase: .upcoming(.now.addingTimeInterval(7200)))
    }
}

#Preview("Feed rows") {
    VStack(alignment: .leading, spacing: 8) {
        WatchFeedRow(item: WatchFeedItem(id: "1", kind: .score, time: "Q4 2:14", text: "LeBron James makes 26-foot three point jumper", score: "112-108"))
        WatchFeedRow(item: WatchFeedItem(id: "2", kind: .play, time: "Q4 2:31", text: "Tatum defensive rebound"))
        WatchFeedRow(item: WatchFeedItem(id: "3", kind: .card, time: "67'", text: "Rodri", isRed: false))
    }
    .padding(.horizontal)
}

// MARK: - Individual sports (tennis, golf, racing)

/// Shared status and backdrop for the tennis, race and tournament screens, so they
/// match the team-sport live screen.
enum WatchIndividualPhase {
    /// Under way: a status that isn't pre-event or final, and not completed. Unlike
    /// team games, tournaments and races can be live with no score.
    static func isLive(_ game: Game) -> Bool {
        guard let status = game.strStatus?.lowercased(), !status.isEmpty, game.isCompleted != true else { return false }
        let notLive: Set<String> = ["ft", "aet", "aot", "pen", "final", "final/ot", "post", "pre",
                                    "not started", "ns", "canc", "pst", "postponed", "cancelled", "match finished"]
        guard !notLive.contains(status) else { return false }
        let progress = (game.strProgress ?? "").lowercased()
        return !(progress.hasPrefix("final") && !progress.hasPrefix("final lap"))
    }

    static func phase(for game: Game, isLive: Bool) -> WatchStatusChip.Phase {
        if isLive { return .live(game.displayStatus) }
        if game.isCompleted == true { return .final(WatchSpokenStatus.finalLabel(game.displayStatus)) }
        return .upcoming(game.standardDate)
    }

    /// The sport's colour washing down to black; grey once it's over.
    static func background(_ sport: SportType, isLive: Bool) -> LinearGradient {
        let top = isLive ? WatchTokens.sport(sport).opacity(0.4) : Color(white: 0.16)
        return LinearGradient(colors: [top, .black], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Names

enum WatchNames {
    /// "Scottie Scheffler" → "S. Scheffler", for tight leaderboard and tennis columns.
    /// Single names and already-short ones pass through.
    static func short(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count > 1, name.count > 12, let first = parts.first?.first else { return name }
        return "\(first). " + parts.dropFirst().joined(separator: " ")
    }
}

// MARK: - Leaderboard row (golf, racing)

/// One leaderboard line: position, name (and team), then a detail column and the
/// score or gap. Fixed columns at normal text sizes, with first initials on long
/// names so a 40mm watch still shows the surname; two stacked lines with full names
/// at accessibility sizes.
struct WatchLeaderboardRow: View {
    let position: Int
    let name: String
    var secondary: String? = nil
    var detail: String? = nil
    let trailing: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    static func positionWidth(_ typeSize: DynamicTypeSize) -> CGFloat { WatchTypeScale.scaled(16, typeSize) }
    static func detailWidth(_ typeSize: DynamicTypeSize) -> CGFloat { WatchTypeScale.scaled(24, typeSize) }
    static func trailingWidth(_ typeSize: DynamicTypeSize) -> CGFloat { WatchTypeScale.scaled(34, typeSize) }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        positionText
                        Text(name).font(.watch(11, in: typeSize)).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if let secondary { secondaryText(secondary) }
                        Spacer(minLength: 2)
                        if let detail { detailText(detail) }
                        if let trailing { trailingText(trailing) }
                    }
                }
            } else {
                HStack(spacing: 4) {
                    positionText.frame(width: Self.positionWidth(typeSize), alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        // Ideal width = the whole name, so a parent ViewThatFits can tell
                        // when it would truncate.
                        Text(WatchNames.short(name)).font(.watch(11, in: typeSize)).lineLimit(1)
                        if let secondary { secondaryText(secondary) }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 2)
                    if let detail { detailText(detail).frame(width: Self.detailWidth(typeSize)) }
                    if let trailing {
                        trailingText(trailing).frame(minWidth: Self.trailingWidth(typeSize), alignment: .trailing)
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([String(position), name, secondary, trailing, detail].compactMap { $0 }.joined(separator: ", ")))
    }

    private var positionText: some View {
        Text("\(position)")
            .font(.watch(11, weight: .semibold, design: .monospaced, in: typeSize))
    }

    private func secondaryText(_ text: String) -> some View {
        Text(text).font(.watch(9, in: typeSize)).foregroundStyle(.secondary).lineLimit(1)
    }

    private func detailText(_ text: String) -> some View {
        Text(text).font(.watch(10, in: typeSize)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
    }

    private func trailingText(_ text: String) -> some View {
        Text(text).font(.watch(11, weight: .semibold, in: typeSize)).lineLimit(1).monospacedDigit()
            .fixedSize()
    }
}
