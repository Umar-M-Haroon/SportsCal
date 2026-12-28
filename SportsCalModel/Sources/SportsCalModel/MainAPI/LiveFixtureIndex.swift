//
//  LiveFixtureIndex.swift
//  SportsCalModel
//
//  Finds the schedule copy of a game that is live, so lists that show live games in their
//  own section can leave them out below.
//

import Foundation

/// The live feed and the schedule describe the same game under different ids: live games
/// come from ESPN (`401898409`), schedule rows from TheSportsDB (`2548865`). Matching on
/// `Game.id` alone misses them, and the game is listed twice.
///
/// A schedule row is the live game's copy when the ids match, or else when league and
/// both team names match and the kickoff is within three hours — the window the server's
/// schedule merge uses. Each live game claims only its nearest such row, so the other
/// half of a doubleheader stays listed.
public struct LiveFixtureIndex: Sendable {
    private let claimed: Set<String>

    private static let window: TimeInterval = 3 * 60 * 60

    /// - Parameters:
    ///   - live: the games shown as live.
    ///   - schedule: the rows that may hold their copies — the list about to be filtered.
    public init(live: [Game], schedule: [Game]) {
        guard !live.isEmpty else { claimed = []; return }
        let liveIDs = Set(live.map(\.id))
        var claimed = Set<String>()
        var claimedIndices = Set<Int>()
        for index in schedule.indices where liveIDs.contains(schedule[index].id) {
            claimed.insert(schedule[index].id)
            claimedIndices.insert(index)
        }
        let unclaimedLive = live.filter { !claimed.contains($0.id) }
        for index in Self.fixtureMatches(live: unclaimedLive, schedule: schedule, excluding: claimedIndices).keys {
            claimed.insert(schedule[index].id)
        }
        self.claimed = claimed
    }

    /// The schedule row each live game is a copy of when their ids differ: same league and
    /// both team names, kickoff within three hours, the nearest such row. Each row goes to
    /// one live game at most, so the other half of a doubleheader is left alone.
    ///
    /// Rows outside three hours of every live kickoff are skipped before any key is built,
    /// so this is cheap over a whole season's schedule (the live merge runs it every tick).
    /// - Parameters:
    ///   - live: live games with no schedule row of the same id.
    ///   - schedule: the rows to search.
    ///   - excluded: indices into `schedule` already matched some other way.
    /// - Returns: index into `schedule` → the live game that is its copy.
    public static func fixtureMatches(live: [Game], schedule: [Game], excluding excluded: Set<Int> = []) -> [Int: Game] {
        var candidates: [(game: Game, key: String, kickoff: Date)] = []
        for game in live {
            guard let key = key(game), let kickoff = kickoff(game) else { continue }
            candidates.append((game, key, kickoff))
        }
        guard let earliest = candidates.map(\.kickoff).min(),
              let latest = candidates.map(\.kickoff).max() else { return [:] }
        let lower = earliest.addingTimeInterval(-window)
        let upper = latest.addingTimeInterval(window)

        var rows: [String: [(index: Int, kickoff: Date)]] = [:]
        for index in schedule.indices where !excluded.contains(index) {
            let row = schedule[index]
            guard let kickoff = kickoff(row), kickoff >= lower, kickoff <= upper,
                  let key = key(row) else { continue }
            rows[key, default: []].append((index, kickoff))
        }
        guard !rows.isEmpty else { return [:] }

        var matches: [Int: Game] = [:]
        for candidate in candidates {
            var best: (index: Int, gap: TimeInterval)?
            for row in rows[candidate.key] ?? [] where matches[row.index] == nil {
                let gap = abs(row.kickoff.timeIntervalSince(candidate.kickoff))
                guard gap <= window else { continue }
                if let current = best, current.gap <= gap { continue }
                best = (row.index, gap)
            }
            if let best { matches[best.index] = candidate.game }
        }
        return matches
    }

    public var isEmpty: Bool { claimed.isEmpty }

    /// Whether `game` is the schedule copy of a live game.
    public func contains(_ game: Game) -> Bool {
        claimed.contains(game.id)
    }

    private static func kickoff(_ game: Game) -> Date? {
        game.isoDate ?? game.strTimestamp.flatMap(DateParsers.parse)
    }

    private static func key(_ game: Game) -> String? {
        guard let league = game.idLeague, !league.isEmpty else { return nil }
        return "\(league)|\(game.strHomeTeam.lowercased())|\(game.strAwayTeam.lowercased())"
    }
}
