//
//  FantasyRoutes.swift
//  SportsCalServer
//
//  GET /fantasy/:sport/slate[?week=N&seasontype=2]  → FantasySlate
//  GET /fantasy/event/:eventID                      → [FantasyPlayerLine]
//  GET /fantasy/import/sleeper/:username            → FantasySleeperUser
//  GET /fantasy/import/sleeper/league/:id?userID=   → FantasyLeague
//  GET /fantasy/sleeper/:leagueID/matchup?roster=&week= → FantasyMatchup
//  GET /fantasy/:sport/averages?ids=a,b,c             → [athleteID: FantasySeasonAverage]
//
//  Lines carry raw stats, not points: the app scores them with whichever scoring the
//  user picked (a preset, their own, an imported league's).
//

import Foundation
import SportsCalModel
import Redis
import Vapor

func registerFantasyRoutes(on routes: RoutesBuilder, app: Application) {
    let fantasy = routes.grouped("fantasy")

    fantasy.get(":sport", "slate") { req async throws -> String in
        guard let sport = req.parameters.get("sport").flatMap(SportType.init(rawValue:)),
              FantasyScoring.supports(sport) else {
            throw Abort(.notFound)
        }
        let week = try? req.query.get(Int.self, at: "week")
        let seasonType = try? req.query.get(Int.self, at: "seasontype")
        if let week, !(1...25).contains(week) { throw Abort(.badRequest) }
        if let seasonType, !(1...3).contains(seasonType) { throw Abort(.badRequest) }
        let slate = try await FantasyService.slate(
            sport: sport, week: week, seasonType: seasonType, app: req.application, isDebug: req.isDebugEnvironment
        )
        return encodeResult(res: slate)
    }

    fantasy.get(":sport", "averages") { req async throws -> String in
        guard req.parameters.get("sport").flatMap(SportType.init(rawValue:)) == .nfl,
              let raw = try? req.query.get(String.self, at: "ids") else {
            throw Abort(.badRequest)
        }
        var ids: Set<String> = []
        for part in raw.split(separator: ",") {
            let id = String(part)
            guard !id.isEmpty, id.count <= 20,
                  id.allSatisfy({ $0.isNumber || $0.isLetter || $0 == "-" }) else { throw Abort(.badRequest) }
            ids.insert(id)
        }
        guard !ids.isEmpty, ids.count <= 80 else { throw Abort(.badRequest) }
        let averages = try await FantasyService.averages(athleteIDs: ids, app: req.application)
        return encodeResult(res: averages)
    }

    // Polled about once a minute while a user's games are live; every answer is cached
    // 30s, so Sleeper sees at most a few requests a minute per league.
    fantasy.grouped(RateLimitMiddleware(limit: 40, windowSeconds: 60, keyPrefix: "rl:fantasy-matchup", ipCeiling: 200))
        .get("sleeper", ":leagueID", "matchup") { req async throws -> String in
            guard let leagueID = req.parameters.get("leagueID"),
                  let roster = try? req.query.get(Int.self, at: "roster"),
                  let week = try? req.query.get(Int.self, at: "week") else {
                throw Abort(.badRequest)
            }
            let matchup = try await SleeperMatchupService.matchup(
                leagueID: leagueID, rosterID: roster, week: week, app: req.application, isDebug: req.isDebugEnvironment
            )
            return encodeResult(res: matchup)
        }

    fantasy.get("event", ":eventID") { req async throws -> String in
        guard let eventID = req.parameters.get("eventID"), !eventID.isEmpty, eventID.count <= 20,
              eventID.allSatisfy(\.isNumber) else {
            throw Abort(.badRequest)
        }
        let lines = try await FantasyService.eventLines(eventID: eventID, app: req.application, isDebug: req.isDebugEnvironment)
        return encodeResult(res: lines)
    }

    // Imports reach a third party per request; keep them well under Sleeper's own
    // 1000/min limit even if a key leaks.
    let imports = fantasy.grouped("import")
        .grouped(RateLimitMiddleware(limit: 30, windowSeconds: 60, keyPrefix: "rl:fantasy-import", ipCeiling: 120))

    imports.get("sleeper", "league", ":leagueID") { req async throws -> String in
        guard let leagueID = req.parameters.get("leagueID") else { throw Abort(.badRequest) }
        let userID = try? req.query.get(String.self, at: "userID")
        let league = try await SleeperImport.league(id: leagueID, userID: userID, app: req.application, isDebug: req.isDebugEnvironment)
        return encodeResult(res: league)
    }

    imports.get("sleeper", ":username") { req async throws -> String in
        guard let username = req.parameters.get("username") else { throw Abort(.badRequest) }
        let user = try await SleeperImport.user(username: username, app: req.application)
        return encodeResult(res: user)
    }
}

extension Request {
    var isDebugEnvironment: Bool { application.environment == .development }
}
