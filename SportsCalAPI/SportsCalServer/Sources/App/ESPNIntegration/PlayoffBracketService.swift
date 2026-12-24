//
//  PlayoffBracketService.swift
//
//  `/bracket/:leagueID`: the NFL playoffs, the College Football Playoff (both assembled
//  by `PlayoffBracketBuilder`) and the men's college basketball tournament
//  (`TournamentBracketBuilder`), cached in Redis so app traffic never reaches ESPN.
//
//  The bracket is rebuilt every 10 minutes, or every minute while a playoff game is on
//  (a short-lived flag set by the previous build) — the app overlays its own live
//  scores on top, so the bracket only has to keep up with who advanced.
//

import Foundation
import Vapor
import SportsCalModel

enum PlayoffBracketService {
    private static let site = "https://site.api.espn.com/apis/site/v2/sports/football"
    private static let standingsBase = "https://site.api.espn.com/apis/v2/sports/football"

    private static func key(_ name: String, isDebug: Bool) -> String {
        (isDebug ? "debug-" : "") + name
    }

    /// - Parameter season: an earlier season ("2025" for the playoffs of January 2026);
    ///   nil for the current one.
    static func bracket(league: Leagues, season: Int?, app: Application, isDebug: Bool) async throws -> String {
        let suffix = season.map(String.init) ?? "current"
        let liveKey = key("Bracket Live-\(league.rawValue)-\(suffix)", isDebug: isDebug)
        let isLive = ((try? await app.kv.getString(liveKey)) ?? nil) != nil
        return try await UpstreamCache.value(
            kv: app.kv,
            key: key("Bracket-\(league.rawValue)-\(suffix)", isDebug: isDebug),
            freshFor: isLive ? 60 : 10 * 60,
            keepFor: 7 * 24 * 3600,
            logger: app.logger
        ) {
            let bracket: PlayoffBracket
            switch league {
            case .nfl:
                bracket = try await buildNFL(season: season, app: app)
            case .ncaaf:
                bracket = try await buildCFP(season: season, app: app, isDebug: isDebug)
            case .ncaaMBBTournament:
                bracket = try await buildTournament(season: season, app: app, isDebug: isDebug)
            default:
                throw Abort(.notFound)
            }
            if bracket.phase == .live || startsSoon(bracket) {
                try? await app.kv.setString(liveKey, value: "1", ttl: 15 * 60)
            }
            return encodeResult(res: bracket)
        }
    }

    /// A game kicks off within the next 15 minutes.
    static func startsSoon(_ bracket: PlayoffBracket, now: Date = Date()) -> Bool {
        for matchup in bracket.allMatchups where matchup.state == .scheduled && matchup.isTimeSet {
            guard let kickoff = matchup.kickoff else { continue }
            let gap = kickoff.timeIntervalSince(now)
            if gap > 0 && gap < 15 * 60 { return true }
        }
        return false
    }

    // MARK: NFL

    private static func buildNFL(season: Int?, app: Application) async throws -> PlayoffBracket {
        var standingsURL = "\(standingsBase)/nfl/standings"
        if let season { standingsURL += "?season=\(season)" }
        let standings: ESPNSeedStandings? = try? await ESPNNetworking.performGet(app.client, URI(string: standingsURL))
            .content.decode(ESPNSeedStandings.self)
        guard let year = season ?? standings?.season?.year else {
            throw Abort(.badGateway, reason: "ESPN standings had no season")
        }
        let client = app.client
        // Wild Card, Divisional, Conference, Pro Bowl/Super Bowl, Super Bowl.
        let events: [ESPNPostseasonScoreboard.Event] = await withTaskGroup(of: [ESPNPostseasonScoreboard.Event].self) { group in
            for week in 1...5 {
                group.addTask {
                    let uri = URI(string: "\(site)/nfl/scoreboard?seasontype=3&dates=\(year)&week=\(week)")
                    let board: ESPNPostseasonScoreboard? = try? await ESPNNetworking.performGet(client, uri)
                        .content.decode(ESPNPostseasonScoreboard.self)
                    return board?.allEvents ?? []
                }
            }
            var out: [ESPNPostseasonScoreboard.Event] = []
            for await batch in group { out.append(contentsOf: batch) }
            return out
        }
        if events.isEmpty && standings == nil {
            throw Abort(.badGateway, reason: "ESPN had neither NFL postseason games nor standings")
        }
        return NFLPlayoffBracketBuilder.build(season: year, events: events, standings: standings)
    }

    // MARK: College Football Playoff

    private static func buildCFP(season: Int?, app: Application, isDebug: Bool) async throws -> PlayoffBracket {
        // The rankings route's cached copy: its season is the current one, and its
        // seedings / committee polls seed a bracket ESPN hasn't filled in.
        var rankings: PollRankings?
        if let body = try? await PollRankingsService.latest(league: .ncaaf, app: app, isDebug: isDebug) {
            rankings = try? JSONDecoder().decode(PollRankings.self, from: Data(body.utf8))
        }
        guard let year = season ?? rankings?.season ?? fallbackCollegeSeason() else {
            throw Abort(.badGateway, reason: "No college football season")
        }
        let uri = URI(string: "\(site)/college-football/scoreboard?seasontype=3&groups=80&dates=\(year)&limit=300")
        let board = try await ESPNNetworking.performGet(app.client, uri).content.decode(ESPNPostseasonScoreboard.self)
        return CFPBracketBuilder.build(season: year, events: board.allEvents, rankings: rankings)
    }

    // MARK: College basketball tournament

    private static let basketballSite = "https://site.api.espn.com/apis/site/v2/sports/basketball/mens-college-basketball"
    private static let basketballCore = "https://sports.core.api.espn.com/v2/sports/basketball/leagues/mens-college-basketball"

    private static func buildTournament(season: Int?, app: Application, isDebug: Bool) async throws -> PlayoffBracket {
        let year = season ?? basketballSeason()
        let uri = URI(string: "\(basketballSite)/scoreboard?dates=\(year)&seasontype=3&groups=100&limit=300")
        let board = try await ESPNNetworking.performGet(app.client, uri).content.decode(ESPNPostseasonScoreboard.self)
        let events = board.allEvents
        let order = await regionOrder(season: year, events: events, app: app, isDebug: isDebug)
        return TournamentBracketBuilder.build(season: year, events: events, regionOrder: order)
    }

    /// The regions in bracket order from ESPN's core API: one first-round game per
    /// region, its `bracketLocation` (1–8 first region, 9–16 second…). Cached for the
    /// season once all four are known; nil before Selection Sunday or when ESPN fails.
    private static func regionOrder(season: Int, events: [ESPNPostseasonScoreboard.Event],
                                    app: Application, isDebug: Bool) async -> [String]? {
        var sample: [String: String] = [:]
        for game in PlayoffBracketParsing.games(events) where !game.isPlaceholder {
            guard let note = TournamentBracketBuilder.parse(game.headline), note.kind == .firstRound,
                  let region = note.region, sample[region] == nil else { continue }
            sample[region] = game.eventID
        }
        guard sample.count == 4 else { return nil }
        let names = sample.keys.sorted().joined(separator: ",")
        let client = app.client
        let body = try? await UpstreamCache.value(
            kv: app.kv,
            key: key("Bracket Regions-\(Leagues.ncaaMBBTournament.rawValue)-\(season)-\(names)", isDebug: isDebug),
            freshFor: 7 * 24 * 3600,
            keepFor: 90 * 24 * 3600,
            logger: app.logger
        ) {
            var locations: [String: Int] = [:]
            for (region, eventID) in sample {
                let uri = URI(string: "\(basketballCore)/events/\(eventID)/competitions/\(eventID)")
                let competition = try await ESPNNetworking.performGet(client, uri).content.decode(ESPNTournamentCompetition.self)
                guard let location = competition.tournamentMatchup?.bracketLocation else {
                    throw Abort(.badGateway, reason: "No bracket location for \(region)")
                }
                locations[region] = location
            }
            return TournamentBracketBuilder.regionOrder(locations: locations).joined(separator: "|")
        }
        guard let body, !body.isEmpty else { return nil }
        return body.components(separatedBy: "|")
    }

    /// ESPN's basketball season is named for the year it ends in: from August on, next year's.
    private static func basketballSeason(now: Date = Date()) -> Int {
        let parts = Calendar.usEastern.dateComponents([.year, .month], from: now)
        let year = parts.year ?? 2027
        return (parts.month ?? 1) >= 8 ? year + 1 : year
    }

    /// Before February the season is last year's.
    private static func fallbackCollegeSeason(now: Date = Date()) -> Int? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let parts = calendar.dateComponents([.year, .month], from: now)
        guard let year = parts.year, let month = parts.month else { return nil }
        return month < 3 ? year - 1 : year
    }
}
