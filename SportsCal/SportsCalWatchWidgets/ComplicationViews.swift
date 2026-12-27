//
//  ComplicationViews.swift
//  SportsCalWatchWidgets
//
//  The accessory-family layouts every watch complication renders a game with:
//  circular, rectangular, inline and corner, each with team-sport, cricket, tennis,
//  golf/leaderboard and race variants.
//
//  `liveDetail` false (team complication without Pro) keeps the live state but hides
//  the score and clock: a progress ring and "Live" stand in for them.
//

import SwiftUI
import WidgetKit
import SportsCalModel

/// What an empty complication says.
struct ComplicationEmptyState {
    var symbol: String = "sportscourt"
    var title: String = String(localized: "No games")
    var detail: String? = nil
}

// MARK: - Router

struct ComplicationGameView: View {
    let model: ComplicationGameModel?
    var liveDetail: Bool = true
    var empty = ComplicationEmptyState()
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: ComplicationCircularView(model: model, liveDetail: liveDetail, empty: empty)
            case .accessoryRectangular: ComplicationRectangularView(model: model, liveDetail: liveDetail, empty: empty)
            case .accessoryInline: ComplicationInlineView(model: model, liveDetail: liveDetail, empty: empty)
            case .accessoryCorner: ComplicationCornerView(model: model, liveDetail: liveDetail, empty: empty)
            default: ComplicationRectangularView(model: model, liveDetail: liveDetail, empty: empty)
            }
        }
        .widgetURL(model?.url)
        .containerBackground(for: .widget) { Color.clear }
    }
}

/// Whether the score/clock can be shown for this model.
private func showsLiveDetail(_ model: ComplicationGameModel, _ liveDetail: Bool) -> Bool {
    liveDetail || model.phase != .live
}

// MARK: - Circular

struct ComplicationCircularView: View {
    let model: ComplicationGameModel?
    let liveDetail: Bool
    let empty: ComplicationEmptyState

    var body: some View {
        if let model {
            content(model)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.spokenSummary(liveDetail: liveDetail))
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: empty.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel(empty.title)
        }
    }

    @ViewBuilder
    private func content(_ model: ComplicationGameModel) -> some View {
        switch model.phase {
        case .live where showsLiveDetail(model, liveDetail) && model.hasScores && (model.layout == .teams || model.layout == .cricket):
            scoreStack(model)
        case .final where model.hasScores && (model.layout == .teams || model.layout == .cricket):
            scoreStack(model)
        case .live, .likelyLive:
            progressRing(model)
        default:
            upcoming(model)
        }
    }

    /// Two stacked "CODE score" rows, the leader brighter.
    private func scoreStack(_ model: ComplicationGameModel) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                scoreRow(model.away)
                scoreRow(model.home)
                Text(model.phase == .final ? String(localized: "F", comment: "Circular complication: final (one letter)") : (model.game.strProgress.map(Self.tinyClock) ?? "•"))
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .foregroundStyle(model.phase == .final ? Color.secondary : ComplicationStyle.live)
                    .lineLimit(1)
            }
            .padding(.horizontal, 3)
        }
    }

    private func scoreRow(_ side: ComplicationSide) -> some View {
        HStack(spacing: 2) {
            Text(String(side.code.prefix(3)))
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(side.color)
            Text(side.score ?? "–")
                .font(.system(size: 13, weight: side.isAhead ? .heavy : .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .widgetAccentable(side.isAhead)
        }
        .lineLimit(1)
    }

    /// Elapsed game time as a ring (animates without timeline reloads), the opponent or
    /// leader in the middle.
    @ViewBuilder
    private func progressRing(_ model: ComplicationGameModel) -> some View {
        if let start = model.kickoff, let end = model.end, start < end {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                centerLabel(model, live: true)
            }
            .progressViewStyle(.circular)
            .tint(ComplicationStyle.live)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                centerLabel(model, live: true)
            }
        }
    }

    private func upcoming(_ model: ComplicationGameModel) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                centerLabel(model, live: false)
                if let kickoff = model.kickoff {
                    Text(ComplicationStyle.tinyKickoffText(kickoff))
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                }
            }
            .padding(3)
        }
    }

    @ViewBuilder
    private func centerLabel(_ model: ComplicationGameModel, live: Bool) -> some View {
        switch model.layout {
        case .teams, .cricket, .tennisMatch:
            VStack(spacing: -1) {
                if model.focus != nil {
                    Text(model.matchupJoiner)
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(String(model.opponent.code.prefix(4)))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(model.opponent.color)
                        .widgetAccentable()
                } else {
                    Text(String(model.away.code.prefix(4)))
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(model.away.color)
                    Text(String(model.home.code.prefix(4)))
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(model.home.color)
                }
                if live {
                    Text("LIVE")
                        .font(.system(size: 7, weight: .heavy, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(ComplicationStyle.live)
                }
            }
            .minimumScaleFactor(0.6)
            .lineLimit(1)
        case .leaderboard, .race:
            VStack(spacing: 0) {
                Image(systemName: model.sport.widgetSystemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ComplicationStyle.sportColor(model.sport))
                    .widgetAccentable()
                if live, let short = model.leaderShort {
                    Text(short)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
            }
        }
    }

    /// "Q3 4:12" → "Q3", "62'" stays, "Top 7th" → "T7".
    nonisolated static func tinyClock(_ progress: String) -> String {
        let first = progress.split(separator: " ").first.map(String.init) ?? progress
        return String(first.prefix(4))
    }
}

// MARK: - Rectangular

struct ComplicationRectangularView: View {
    let model: ComplicationGameModel?
    let liveDetail: Bool
    let empty: ComplicationEmptyState

    var body: some View {
        if let model {
            VStack(alignment: .leading, spacing: 1) {
                header(model)
                switch model.layout {
                case .teams, .cricket, .tennisMatch: sides(model)
                case .leaderboard: leaderboard(model)
                case .race: race(model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.spokenSummary(liveDetail: liveDetail))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Label(empty.title, systemImage: empty.symbol)
                    .font(.system(.headline, design: .rounded))
                    .widgetAccentable()
                if let detail = empty.detail {
                    Text(detail)
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // Header: sport glyph + event, status on the right.
    private func header(_ model: ComplicationGameModel) -> some View {
        HStack(spacing: 3) {
            Image(systemName: model.sport.widgetSystemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ComplicationStyle.sportColor(model.sport))
                .widgetAccentable()
            Text(model.eventName)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            statusBadge(model)
                .layoutPriority(1)
        }
    }

    @ViewBuilder
    private func statusBadge(_ model: ComplicationGameModel) -> some View {
        switch model.phase {
        case .upcoming:
            if let kickoff = model.kickoff {
                Text(ComplicationStyle.kickoffText(kickoff))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .widgetAccentable()
            }
        case .live where showsLiveDetail(model, liveDetail):
            liveText(model.status ?? String(localized: "Live"))
        case .live, .likelyLive:
            if let kickoff = model.kickoff {
                HStack(spacing: 2) {
                    Circle().fill(ComplicationStyle.live).frame(width: 4, height: 4)
                    Text(kickoff, style: .timer)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ComplicationStyle.live)
                        .frame(maxWidth: 44, alignment: .trailing)
                }
                .lineLimit(1)
            } else {
                liveText(String(localized: "Live"))
            }
        case .final:
            Text(model.status ?? WatchSpokenStatus.finalStatus)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func liveText(_ text: String) -> some View {
        HStack(spacing: 2) {
            Circle().fill(ComplicationStyle.live).frame(width: 4, height: 4)
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(ComplicationStyle.live)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // Two team/player rows: colour bar, name, score (or sets / runs).
    @ViewBuilder
    private func sides(_ model: ComplicationGameModel) -> some View {
        let scores = showsLiveDetail(model, liveDetail)
        sideRow(model.away, score: scores ? score(model, home: false) : nil)
        sideRow(model.home, score: scores ? score(model, home: true) : nil)
        if model.phase.isInProgress && !scores {
            Text("Live scores with Pro")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func score(_ model: ComplicationGameModel, home: Bool) -> String? {
        switch model.layout {
        case .tennisMatch:
            guard let homeSets = model.game.homeLinescores, let awaySets = model.game.awayLinescores else { return nil }
            return (home ? homeSets : awaySets).map { String(Int($0)) }.joined(separator: " ")
        case .cricket:
            let side = home ? model.home : model.away
            guard let runs = side.score else { return nil }
            if model.phase == .live, let overs = model.game.cricketOvers(for: home ? .home : .away) {
                return "\(runs) (\(overs.replacingOccurrences(of: " ov", with: "")))"
            }
            return runs
        default:
            return (home ? model.home : model.away).score
        }
    }

    private func sideRow(_ side: ComplicationSide, score: String?) -> some View {
        HStack(spacing: 4) {
            Capsule()
                .fill(side.color)
                .frame(width: 3, height: 13)
                .widgetAccentable()
            Text(side.name)
                .font(.system(size: 15, weight: side.isFocus || side.isAhead ? .semibold : .regular, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 2)
            if let score {
                Text(score)
                    .font(.system(size: 15, weight: side.isAhead ? .bold : .medium, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .widgetAccentable(side.isAhead)
            }
        }
    }

    @ViewBuilder
    private func leaderboard(_ model: ComplicationGameModel) -> some View {
        if model.phase != .upcoming, let leader = model.leaderLine {
            Text(leader)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
            if let second = model.runnerUpLine {
                Text(second)
                    .font(.system(size: 13, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            Text(model.game.isIndividualSport ? model.game.strHomeTeam : model.eventName)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if let kickoff = model.kickoff {
                Text(kickoff, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func race(_ model: ComplicationGameModel) -> some View {
        if model.phase.isInProgress || model.phase == .final, let leader = model.leaderLine {
            Text(leader)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(1)
            if let second = model.runnerUpLine {
                Text(second)
                    .font(.system(size: 13, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if let session = model.nextSession {
            Text(session.name)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(1)
            Text(ComplicationStyle.kickoffText(session.start))
                .font(.system(size: 13, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            Text(model.game.strHomeTeam)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Inline

struct ComplicationInlineView: View {
    let model: ComplicationGameModel?
    let liveDetail: Bool
    let empty: ComplicationEmptyState

    var body: some View {
        if let model {
            ViewThatFits {
                label(model, text: Self.text(for: model, liveDetail: liveDetail, compact: false))
                label(model, text: Self.text(for: model, liveDetail: liveDetail, compact: true))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.spokenSummary(liveDetail: liveDetail))
        } else {
            Label(empty.title, systemImage: empty.symbol)
        }
    }

    private func label(_ model: ComplicationGameModel, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: model.sport.widgetSystemImage)
            Text(text).monospacedDigit()
        }
    }

    /// "BOS 102–98 LAL Q4 2:10", "@ LAL 7:30 PM", "Masters · 1 Scheffler −12", "Race 3:00 PM".
    static func text(for model: ComplicationGameModel, liveDetail: Bool, compact: Bool) -> String {
        switch model.layout {
        case .teams, .cricket, .tennisMatch:
            let away = compact ? model.away.code : (model.layout == .tennisMatch ? ComplicationGameModel.surname(model.away.name) : model.away.code)
            let home = compact ? model.home.code : (model.layout == .tennisMatch ? ComplicationGameModel.surname(model.home.name) : model.home.code)
            switch model.phase {
            case .upcoming:
                let when = model.kickoff.map { ComplicationStyle.kickoffText($0, compact: compact) } ?? ""
                if model.focus != nil { return "\(model.matchupJoiner) \(model.opponent.code) \(when)" }
                return String(localized: "\(away) @ \(home) \(when)", comment: "Inline complication: away @ home, kickoff")
            case .live where showsLiveDetail(model, liveDetail), .final:
                if model.layout == .tennisMatch, let sets = model.tennisSets {
                    return String(localized: "\(away) v \(home) \(sets)", comment: "Inline complication: tennis players and set scores")
                }
                let score = "\(away) \(model.away.score ?? "0")–\(model.home.score ?? "0") \(home)"
                if compact { return score }
                return [score, model.status].compactMap { $0 }.joined(separator: " ")
            case .live, .likelyLive:
                if model.focus != nil { return String(localized: "\(model.matchupJoiner) \(model.opponent.code) · Live") }
                return String(localized: "\(away) @ \(home) · Live")
            }
        case .leaderboard:
            let name = compact ? String(model.eventName.prefix(14)) : model.eventName
            if model.phase != .upcoming, let leader = model.leaderLine { return compact ? leader : "\(name) · \(leader)" }
            return [name, model.kickoff.map { ComplicationStyle.kickoffText($0, compact: true) }].compactMap { $0 }.joined(separator: " ")
        case .race:
            if model.phase.isInProgress || model.phase == .final, let leader = model.leaderLine {
                return compact ? leader : "\(model.game.strHomeTeam) · \(leader)"
            }
            if let session = model.nextSession {
                return "\(compact ? session.name.prefix(6) : Substring(session.name)) \(ComplicationStyle.kickoffText(session.start, compact: compact))"
            }
            return model.game.strHomeTeam
        }
    }
}

// MARK: - Corner

struct ComplicationCornerView: View {
    let model: ComplicationGameModel?
    let liveDetail: Bool
    let empty: ComplicationEmptyState

    var body: some View {
        if let model {
            center(model)
                .widgetLabel { label(model) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.spokenSummary(liveDetail: liveDetail))
        } else {
            Image(systemName: empty.symbol)
                .font(.system(size: 20, weight: .semibold))
                .widgetAccentable()
                .widgetLabel(empty.title)
        }
    }

    @ViewBuilder
    private func center(_ model: ComplicationGameModel) -> some View {
        let scored = model.hasScores && (model.layout == .teams || model.layout == .cricket)
        if scored && (model.phase == .final || (model.phase == .live && showsLiveDetail(model, liveDetail))) {
            Text("\(model.away.score ?? "0")-\(model.home.score ?? "0")")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .widgetAccentable()
        } else if let short = Self.cornerShort(model, liveDetail: liveDetail) {
            // Golf: the leader's score ("-12"); racing: P1's code ("VER"), or the next
            // session's time before the lights go out.
            Text(short)
                .font(.system(size: short.count > 4 ? 13 : 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ComplicationStyle.sportColor(model.sport))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .widgetAccentable()
        } else if model.layout == .teams || model.layout == .cricket || model.layout == .tennisMatch {
            Text(String((model.focus != nil ? model.opponent : model.home).code.prefix(3)))
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle((model.focus != nil ? model.opponent : model.home).color)
                .minimumScaleFactor(0.6)
                .widgetAccentable()
        } else {
            Image(systemName: model.sport.widgetSystemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ComplicationStyle.sportColor(model.sport))
                .widgetAccentable()
        }
    }

    /// The corner's centre text for golf and racing, nil for the sport icon.
    nonisolated static func cornerShort(_ model: ComplicationGameModel, liveDetail: Bool) -> String? {
        guard model.layout == .leaderboard || model.layout == .race else { return nil }
        let underway = (model.phase == .live && liveDetail) || model.phase == .final
        if underway, let short = model.leaderShort, !short.isEmpty { return short }
        if model.layout == .race, model.phase == .upcoming {
            if let session = model.nextSession { return ComplicationStyle.tinyKickoffText(session.start) }
            if let kickoff = model.kickoff { return ComplicationStyle.tinyKickoffText(kickoff) }
        }
        return nil
    }

    /// The curved label: game progress while it's on, the matchup and time before.
    @ViewBuilder
    private func label(_ model: ComplicationGameModel) -> some View {
        if model.phase.isInProgress, let start = model.kickoff, let end = model.end, start < end {
            ProgressView(timerInterval: start...end, countsDown: false) {
                Text(ComplicationInlineView.text(for: model, liveDetail: liveDetail, compact: true))
            }
            .tint(ComplicationStyle.live)
        } else {
            Text(ComplicationInlineView.text(for: model, liveDetail: liveDetail, compact: true))
        }
    }
}

// MARK: - VoiceOver

extension ComplicationGameModel {
    /// What VoiceOver reads for any complication family: "Boston Celtics 102, Los Angeles
    /// Lakers 98, 4th quarter 2:10"; "Boston Celtics at Los Angeles Lakers, 7:30 PM";
    /// "The Masters, leader Scheffler -12"; "Australian Grand Prix, Qualifying, Sat 3:00 PM".
    func spokenSummary(liveDetail: Bool, now: Date = Date()) -> String {
        let scores = phase == .final || (phase == .live && liveDetail)
        switch layout {
        case .teams, .cricket, .tennisMatch:
            if scores, hasScores || layout == .tennisMatch {
                var awayScore = away.score, homeScore = home.score
                if layout == .tennisMatch, let homeSets = game.homeLinescores, let awaySets = game.awayLinescores {
                    awayScore = awaySets.map { String(Int($0)) }.joined(separator: " ")
                    homeScore = homeSets.map { String(Int($0)) }.joined(separator: " ")
                }
                return WatchSpokenStatus.scoreLine(away: away.name, awayScore: awayScore, home: home.name,
                                                   homeScore: homeScore, status: status, sport: sport)
            }
            let matchup = String(localized: "\(away.name) at \(home.name)")
            if phase.isInProgress { return "\(matchup), \(String(localized: "Live"))" }
            guard let kickoff else { return matchup }
            return "\(matchup), \(ComplicationStyle.kickoffText(kickoff, now: now))"
        case .leaderboard:
            var parts = [eventName]
            if phase != .upcoming, let leader = game.resolvedLeaderboard.first, scores {
                parts.append(String(localized: "leader \(leader.name) \(leader.score)"))
            } else if phase.isInProgress {
                parts.append(String(localized: "Live"))
            } else if let kickoff {
                parts.append(ComplicationStyle.kickoffText(kickoff, now: now))
            }
            return parts.joined(separator: ", ")
        case .race:
            var parts = [game.strHomeTeam]
            if phase != .upcoming, let leader = game.resolvedLeaderboard.first, scores {
                parts.append(String(localized: "leader \(leader.name)"))
            } else if phase.isInProgress {
                parts.append(String(localized: "Live"))
            } else if let session = nextSession {
                parts.append(session.name)
                parts.append(ComplicationStyle.kickoffText(session.start, now: now))
            } else if let kickoff {
                parts.append(ComplicationStyle.kickoffText(kickoff, now: now))
            }
            return parts.joined(separator: ", ")
        }
    }
}
