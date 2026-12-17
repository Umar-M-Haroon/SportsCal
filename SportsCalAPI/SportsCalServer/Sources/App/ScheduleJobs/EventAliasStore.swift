//
//  EventAliasStore.swift
//  SportsCalServer
//
//  ESPN event ID → the other IDs the same game goes by.
//
//  The live board (`latestLiveInfo`) carries ESPN event IDs, but the app's schedule
//  carries TheSportsDB's for most team-sport games. Whatever the app registers by
//  game — auto-follow IDs for push-to-start (Big Games, World Cup, long-press follow),
//  a running Live Activity's install marker — may therefore name the TheSportsDB ID,
//  while every server job that acts on a live game holds the ESPN one.
//
//  ESPNFetchJob resolves each in-progress game's aliases once (by the same fixture
//  pairing the schedule merge uses) and records them here, one key per game with a
//  TTL. Readers do one MGET a tick for the games they're looking at:
//  push-to-start (scheduled + already-live paths), the alert jobs' Live Activity
//  check, and APNSJob's update matching.
//
//  Values are comma-joined IDs. An empty value is a recorded miss ("no other ID"),
//  kept briefly so an ESPN-only game isn't re-matched against the schedule every tick.
//

import Foundation
import Logging
import SportsCalModel

enum EventAliasStore {
    /// Longer than any game is live, so a game resolved at kickoff stays resolved.
    static let ttl: TimeInterval = 18 * 60 * 60
    /// A miss is retried this often (the schedule may gain the game, or its names may line up).
    static let missTTL: TimeInterval = 10 * 60

    static func key(_ espnEventID: String, isDebug: Bool) -> String {
        RedisEndpoint.ESPN.eventAliases(espnEventID).getValue(isDebug: isDebug).rawValue
    }

    /// The recorded aliases of each ID that has a record, misses included (as an empty
    /// set). IDs with no record are absent. One MGET per 500 IDs.
    static func load(_ espnEventIDs: [String], kv: KeyValueStore, isDebug: Bool) async -> [String: Set<String>] {
        let ids = Array(Set(espnEventIDs.filter { !$0.isEmpty }))
        guard !ids.isEmpty else { return [:] }
        var out: [String: Set<String>] = [:]
        for chunk in ids.chunked(into: 500) {
            let keys = chunk.map { key($0, isDebug: isDebug) }
            guard let values = try? await kv.mget(keys) else { continue }
            for (id, value) in zip(chunk, values) {
                guard let value else { continue }
                out[id] = decode(value)
            }
        }
        return out
    }

    /// Records each game's aliases; an empty set records a miss.
    static func record(_ aliases: [String: Set<String>], kv: KeyValueStore, isDebug: Bool) async {
        for (id, others) in aliases where !id.isEmpty {
            let value = others.subtracting([id]).sorted().joined(separator: ",")
            try? await kv.setString(key(id, isDebug: isDebug), value: value, ttl: value.isEmpty ? missTTL : ttl)
        }
    }

    /// Every ID `game` goes by: its own plus any recorded alias.
    static func ids(of game: Game, in aliases: [String: Set<String>]) -> Set<String> {
        guard let eventID = game.idEvent else { return [] }
        var ids = aliases[eventID] ?? []
        ids.insert(eventID)
        return ids
    }

    /// Alias ID → the live game it names, for lookups that start from a registered ID.
    /// An ID that names two games (never expected) keeps the first.
    static func gamesByAlias(_ games: [Game], aliases: [String: Set<String>]) -> [String: Game] {
        var out: [String: Game] = [:]
        for game in games {
            guard let eventID = game.idEvent, let others = aliases[eventID] else { continue }
            for alias in others where alias != eventID && out[alias] == nil {
                out[alias] = game
            }
        }
        return out
    }

    private static func decode(_ value: String) -> Set<String> {
        var ids = Set<String>()
        for part in value.split(separator: ",") where !part.isEmpty {
            ids.insert(String(part))
        }
        return ids
    }
}
