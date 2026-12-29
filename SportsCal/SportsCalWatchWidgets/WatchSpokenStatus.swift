//
//  WatchSpokenStatus.swift
//  SportsCalWatchWidgets
//
//  VoiceOver text for scores and game clocks on the watch: "Q4 2:10" reads as
//  "4th quarter 2:10", "67'" as "67th minute", and a score line as
//  "Boston Celtics 102, Los Angeles Lakers 98, 4th quarter 2:10".
//
//  Compiled into the watch app and the watch widget extension (complications), so
//  the list rows, the live screen and every complication speak the same way.
//

import Foundation
import SportsCalModel

nonisolated enum WatchSpokenStatus {
    /// A game clock or status as it should be spoken. Text it doesn't recognise
    /// (server status like "Final/OT", "Halftime") passes through unchanged.
    static func spoken(_ status: String, sport: SportType? = nil) -> String {
        let trimmed = status.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return status }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        let head = parts[0]
        let tail = parts.count > 1 ? parts[1] : nil

        func joined(_ spokenHead: String) -> String {
            tail.map { "\(spokenHead) \($0)" } ?? spokenHead
        }

        let upper = head.uppercased()
        // Quarters: "Q4", "Q4 2:10".
        if upper.hasPrefix("Q"), let number = Int(upper.dropFirst()) {
            return joined(String(localized: "\(ordinal(number)) quarter"))
        }
        // Hockey periods: "P2", "P2 12:04".
        if upper.hasPrefix("P"), let number = Int(upper.dropFirst()), sport != .racing {
            return joined(String(localized: "\(ordinal(number)) period"))
        }
        // Overtime: "OT", "2OT", "OT 3:12".
        if upper == "OT" { return joined(String(localized: "Overtime")) }
        if upper.hasSuffix("OT"), let number = Int(upper.dropLast(2)) {
            return joined(String(localized: "\(ordinal(number)) overtime"))
        }
        // Soccer minutes: "67'", "90'+3'".
        if head.hasSuffix("'") || head.hasSuffix("’") {
            let minute = head.replacingOccurrences(of: "’", with: "'")
            let pieces = minute.split(separator: "+").map { $0.replacingOccurrences(of: "'", with: "") }
            if let base = pieces.first.flatMap({ Int($0) }) {
                if pieces.count == 2, let added = Int(pieces[1]) {
                    return joined(String(localized: "\(ordinal(base)) minute, plus \(added)"))
                }
                return joined(String(localized: "\(ordinal(base)) minute"))
            }
        }
        // Baseball halves: "Top 7th", "Bot 7th", "Mid 7th", "End 7th".
        if let tail, let inning = leadingNumber(tail) {
            switch head.lowercased() {
            case "top": return String(localized: "Top of the \(ordinal(inning))")
            case "bot", "bottom": return String(localized: "Bottom of the \(ordinal(inning))")
            case "mid", "middle": return String(localized: "Middle of the \(ordinal(inning))")
            case "end": return String(localized: "End of the \(ordinal(inning))")
            default: break
            }
        }
        switch upper {
        case "HT": return String(localized: "Halftime")
        case "FT": return String(localized: "Full time")
        default: return trimmed
        }
    }

    /// A live game's status as VoiceOver should say it: "Live, 4th quarter 2:10", or
    /// just "Live" when the status adds nothing (none, or cricket's own "Live"), so it
    /// never reads "Live, Live".
    static func liveLabel(_ status: String?, sport: SportType? = nil) -> String {
        guard let detail = liveDetail(status) else { return String(localized: "Live") }
        return String(localized: "Live, \(spoken(detail, sport: sport))")
    }

    /// The status beside a live marker: nil when it's empty or only says "live".
    static func liveDetail(_ status: String?) -> String? {
        guard let trimmed = status?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return ["live", "in progress", "in"].contains(trimmed.lowercased()) ? nil : trimmed
    }

    /// "Boston Celtics 102, Los Angeles Lakers 98, 4th quarter 2:10". Scores are left
    /// out when nil (upcoming), the status when nil.
    static func scoreLine(away: String, awayScore: String?, home: String, homeScore: String?,
                          status: String?, sport: SportType?) -> String {
        var parts = [
            [away, awayScore].compactMap { $0 }.joined(separator: " "),
            [home, homeScore].compactMap { $0 }.joined(separator: " "),
        ]
        if let status, !status.isEmpty { parts.append(spoken(status, sport: sport)) }
        return parts.joined(separator: ", ")
    }

    /// "Final" as a game status on the watch and its complications ("Endstand" in German).
    /// Its own key: the app's shared "Final" is also a round name (a cup final).
    static var finalStatus: String {
        String(localized: "watch.status.final", defaultValue: "Final",
               comment: "Game status once a game is over, on the watch and its complications")
    }

    /// The server's final status with the plain English "Final" / "FT" swapped for the
    /// localized word; anything more specific ("Final/OT", "AET") stays as sent.
    static func finalLabel(_ displayStatus: String?) -> String {
        guard let displayStatus, !["final", "ft", "full time", "post"].contains(displayStatus.lowercased()) else {
            return finalStatus
        }
        return displayStatus
    }

    /// "4th", "4.", "4e" in the user's language.
    static func ordinal(_ number: Int) -> String {
        ordinalFormatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }

    private static let ordinalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter
    }()

    private static func leadingNumber(_ text: String) -> Int? {
        Int(text.prefix { $0.isNumber })
    }
}
