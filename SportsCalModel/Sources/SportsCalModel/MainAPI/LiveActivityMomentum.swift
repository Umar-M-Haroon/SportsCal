//
//  LiveActivityMomentum.swift
//  SportsCalModel
//
//  The game so far, compressed for a Live Activity's push payload: the Pro
//  "Momentum" style draws it as a sparkline of win probability, or of the score
//  margin where the feed has no win probability (soccer, hockey).
//

import Foundation

/// A coarse history of a team-sport game, carried in the Live Activity content state.
///
/// Built incrementally from the last state a device was sent (the server keeps it per
/// device; the app carries it over from the running activity), so it costs no extra
/// pushes: a point only changes when the score or win probability already did.
///
/// Size is bounded: at most `capacity` points. When full, every other point is dropped
/// and each point from then on stands for twice as many changes (`stride`), so the
/// line always spans the whole game at roughly even density. At 24 points of two small
/// integers it adds about 200 bytes to a payload capped at 4KB.
public struct LiveActivityMomentum: Codable, Hashable, Sendable {
    public static let capacity = 24

    /// Home score minus away score at each point, oldest first.
    public var margin: [Int]
    /// Home win probability (0...100) at each point. Aligned to the *end* of `margin`:
    /// win probability can start mid-game, so this may be shorter. Nil when the feed
    /// has never sent one.
    public var homeWinPct: [Int]?
    /// Changes each point stands for (a power of two); nil means 1.
    public var stride: Int?
    /// Changes folded into the last point so far; nil means 0.
    public var pending: Int?

    public init(margin: [Int], homeWinPct: [Int]? = nil, stride: Int? = nil, pending: Int? = nil) {
        self.margin = margin
        self.homeWinPct = homeWinPct
        self.stride = stride
        self.pending = pending
    }

    /// `previous` advanced to the current score and win probability. The last point
    /// always holds the latest values; it is replaced in place until it has absorbed
    /// `stride` changes, then a new point starts. Unchanged values return `previous`
    /// as is, so a state that didn't change still compares equal.
    public static func advancing(_ previous: LiveActivityMomentum?,
                                 homeScore: Int, awayScore: Int, homeWinPct: Int?) -> LiveActivityMomentum {
        let margin = homeScore - awayScore
        let pct = homeWinPct.map { min(max($0, 0), 100) }
        guard var next = previous, !next.margin.isEmpty else {
            return LiveActivityMomentum(margin: [margin], homeWinPct: pct.map { [$0] })
        }
        // Win probability that drops out for a tick keeps its last value.
        let effectivePct = pct ?? next.homeWinPct?.last
        if next.margin.last == margin, next.homeWinPct?.last == effectivePct {
            return next
        }
        let stride = max(next.stride ?? 1, 1)
        let pending = (next.pending ?? 0) + 1
        if pending < stride {
            // Fold the change into the last point.
            next.margin[next.margin.count - 1] = margin
            if let effectivePct {
                if next.homeWinPct?.isEmpty == false {
                    next.homeWinPct![next.homeWinPct!.count - 1] = effectivePct
                } else {
                    next.homeWinPct = [effectivePct]
                }
            }
            next.pending = pending
            return next
        }
        next.margin.append(margin)
        if let effectivePct {
            next.homeWinPct = (next.homeWinPct ?? []) + [effectivePct]
        }
        next.pending = nil
        if next.margin.count > capacity {
            next.margin = Self.halved(next.margin)
            next.homeWinPct = next.homeWinPct.map(Self.halved)
            next.stride = stride * 2
        }
        return next
    }

    /// Every other value, counted back from the last so the latest point survives.
    static func halved(_ values: [Int]) -> [Int] {
        guard values.count > 1 else { return values }
        let last = values.count - 1
        return values.indices.filter { (last - $0) % 2 == 0 }.map { values[$0] }
    }

    /// The win-probability line when there are at least two points of it.
    public var winProbabilitySeries: [Int]? {
        guard let pct = homeWinPct, pct.count >= 2 else { return nil }
        return pct
    }

    /// The margin line when there are at least two points and the score has moved.
    public var marginSeries: [Int]? {
        guard margin.count >= 2 else { return nil }
        return margin
    }
}
