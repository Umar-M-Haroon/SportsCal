//
//  WatchSnapshot.swift
//  SportsCalServer
//
//  `GET /v2025/watch/snapshot`: everything the Apple Watch app shows, in one small
//  response. A few days of games around today (in the watch's own time zone) for the
//  sports it has on, with live scores already laid over them, plus each followed
//  team's next game, so a background refresh is one request.
//
//  Before this the watch made two requests: `/widget/schedule` (the next N games,
//  favourites first, so a followed team's games months away could crowd out today's)
//  and `/live` (every sport's live games with leaders and situation, whatever the watch
//  shows). Both stay as they were for shipped watch apps and widgets.
//
//  Query (all optional):
//  - `sports`: `SportType` raw values, comma separated. Empty means every sport the
//    opt-ins below allow.
//  - `favorites`: followed team names, comma separated.
//  - `cfb`, `cfbSel`, `nfl`, `motorsport`, `cricket`: as `/widget/schedule`
//    (`WidgetCollegeFilter`).
//  - `tz`: the watch's offset from GMT in seconds, so "today" is the watch's today.
//  - `past` / `ahead`: whole days before / after today (defaults 1 and 2).
//  - `limit`: most games returned (default 120).
//  - `scope=live`: only games under way, finished in the last few hours or starting
//    within the hour (the foreground poll while a game is live).
//

import Foundation
import Vapor
import SportsCalModel

/// A parsed, bounded `/watch/snapshot` request.
struct WatchSnapshotQuery {
    var sports: Set<SportType> = []
    var favorites: Set<String> = []
    var filter = WidgetCollegeFilter()
    /// Seconds east of GMT, clamped to real time zones.
    var utcOffset = 0
    var pastDays = 1
    var aheadDays = 2
    var limit = 120
    var liveOnly = false

    static let maxPastDays = 2
    static let maxAheadDays = 3
    static let maxLimit = 200
    static let maxFavorites = 40

    init() {}

    init(query: URLQueryContainer) {
        let sportsRaw = (try? query.get(String.self, at: "sports")) ?? ""
        sports = Set(sportsRaw.split(separator: ",").compactMap { SportType(rawValue: String($0)) })
        let favoritesRaw = (try? query.get(String.self, at: "favorites")) ?? ""
        favorites = Set(favoritesRaw.split(separator: ",").prefix(Self.maxFavorites).map(String.init))
        filter = WidgetCollegeFilter(query: query)
        let offset = (try? query.get(Int.self, at: "tz")) ?? 0
        utcOffset = min(max(offset, -14 * 3600), 14 * 3600)
        pastDays = Self.clamp(try? query.get(Int.self, at: "past"), default: 1, max: Self.maxPastDays)
        aheadDays = Self.clamp(try? query.get(Int.self, at: "ahead"), default: 2, max: Self.maxAheadDays)
        limit = min(max((try? query.get(Int.self, at: "limit")) ?? 120, 1), Self.maxLimit)
        liveOnly = (try? query.get(String.self, at: "scope")) == "live"
    }

    private static func clamp(_ value: Int?, default fallback: Int, max upper: Int) -> Int {
        min(max(value ?? fallback, 0), upper)
    }

    /// The schedule slices to read. Opt-in sports (cricket) and slices (college
    /// football, racing series beyond F1) follow the filter, as `/widget/schedule` does.
    var wireKeys: [LiveScore.WireKey] {
        var wanted = sports.isEmpty ? Set(SportType.allCases) : sports
        if !filter.includeCricket { wanted.remove(.cricket) }
        var keys: [LiveScore.WireKey] = []
        for sport in SportType.allCases where wanted.contains(sport) {
            keys.append(contentsOf: LiveScore.wireKeys(for: sport, college: filter.includeCollege,
                                                       motorsport: filter.includeMotorsport))
        }
        return keys
    }

    /// Whether a game of this sport was asked for (games with no known sport pass).
    func wants(_ game: Game) -> Bool {
        guard !sports.isEmpty, let sport = game.sportType else { return true }
        return sports.contains(sport)
    }

    /// The watch's local day window: `pastDays` before today through `aheadDays` after.
    func window(now: Date) -> (start: Date, end: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: utcOffset) ?? TimeZone(identifier: "UTC")!
        let today = calendar.startOfDay(for: now)
        let start = today.addingTimeInterval(-Double(pastDays) * 86_400)
        let end = today.addingTimeInterval(Double(aheadDays + 1) * 86_400)
        return (start, end)
    }
}

struct WatchSnapshotResponse: Codable {
    let games: [Game]
    let teams: [Team]
    /// When the server built this, so the watch can tell how old a cached copy is.
    let generatedAt: Date
}

/// Pure assembly of the watch snapshot, kept apart from Redis and caching for tests.
enum WatchSnapshotBuilder {
    /// How far past the window a followed team's next game is looked for.
    static let favoriteLookahead: TimeInterval = 30 * 86_400
    /// `scope=live`: how long a finished game stays, so the watch sees the final score.
    static let recentFinalWindow: TimeInterval = 6 * 3600
    /// `scope=live`: how soon a game must start to be included.
    static let startingSoonWindow: TimeInterval = 3600

    /// Under way: started, not finished. ESPN's `in` or any non-pre, non-final status.
    static func isInProgress(_ game: Game) -> Bool {
        if game.hasDoneStatus { return false }
        guard let status = game.strStatus, !status.isEmpty else { return false }
        return status != "pre" && status != "NS" && status != "TBD" && status != "PST" && status != "CANC"
    }

    /// Finished. `hasDoneStatus` also counts not-started ("pre", "NS") as done.
    static func isFinished(_ game: Game) -> Bool {
        let status = game.strStatus ?? ""
        if status == "pre" || status == "NS" || status.isEmpty { return game.isCompleted == true }
        return game.hasDoneStatus
    }

    static func isFavorite(_ game: Game, _ favorites: Set<String>) -> Bool {
        favorites.contains(game.strHomeTeam) || favorites.contains(game.strAwayTeam)
    }

    /// The games for `query`: `fixtures` (schedule games from the requested slices)
    /// with `live` laid over them, cut to the window, trimmed to the limit and slimmed.
    static func games(fixtures: [Game], live: [Game], query: WatchSnapshotQuery, now: Date) -> [Game] {
        let admitted = fixtures.filter { query.filter.admits($0, favorites: query.favorites) }
        let liveAdmitted = live.filter { query.wants($0) && query.filter.admits($0, favorites: query.favorites) }
        let merged = mergeLive(liveAdmitted, into: admitted)
        let (start, end) = query.window(now: now)

        var picked: [Game] = []
        var pickedIDs = Set<String>()
        func pick(_ game: Game) {
            if let id = game.idEvent {
                guard pickedIDs.insert(id).inserted else { return }
            }
            picked.append(game)
        }

        for game in merged where inWindow(game, start: start, end: end, liveOnly: query.liveOnly, now: now) {
            pick(game)
        }
        if !query.liveOnly {
            for game in nextFavoriteGames(merged, favorites: query.favorites, after: end) {
                pick(game)
            }
        }

        let limited = limit(picked, to: query.limit, favorites: query.favorites, now: now)
        let ordered = limited.sorted { (Self.start(of: $0) ?? .distantFuture) < (Self.start(of: $1) ?? .distantFuture) }
        return ordered.map { slim($0, keepLeaders: isInProgress($0)) }
    }

    static func start(of game: Game) -> Date? {
        ScheduleWindow.span(of: game)?.start
    }

    static func inWindow(_ game: Game, start: Date, end: Date, liveOnly: Bool, now: Date) -> Bool {
        if isInProgress(game) { return true }
        guard let span = ScheduleWindow.span(of: game) else { return false }
        if liveOnly {
            if isFinished(game) {
                return span.end >= now.addingTimeInterval(-recentFinalWindow) && span.start <= now
            }
            return span.start >= now && span.start <= now.addingTimeInterval(startingSoonWindow)
        }
        return span.end >= start && span.start < end
    }

    /// Each followed team's first game starting at or after `after`, within the lookahead.
    static func nextFavoriteGames(_ games: [Game], favorites: Set<String>, after: Date) -> [Game] {
        guard !favorites.isEmpty else { return [] }
        let horizon = after.addingTimeInterval(favoriteLookahead)
        let upcoming = games.compactMap { game -> (Date, Game)? in
            guard isFavorite(game, favorites), let date = start(of: game), date >= after, date < horizon else { return nil }
            return (date, game)
        }.sorted { $0.0 < $1.0 }
        var remaining = favorites
        var result: [Game] = []
        for (_, game) in upcoming where !remaining.isEmpty {
            let home = remaining.remove(game.strHomeTeam)
            let away = remaining.remove(game.strAwayTeam)
            if home != nil || away != nil { result.append(game) }
        }
        return result
    }

    /// Keeps live games, then favourites, then the games nearest now.
    static func limit(_ games: [Game], to limit: Int, favorites: Set<String>, now: Date) -> [Game] {
        guard games.count > limit else { return games }
        func rank(_ game: Game) -> Int {
            if isInProgress(game) { return 0 }
            return isFavorite(game, favorites) ? 1 : 2
        }
        func distance(_ game: Game) -> TimeInterval {
            guard let date = start(of: game) else { return .greatestFiniteMagnitude }
            return abs(date.timeIntervalSince(now))
        }
        let sorted = games.sorted { lhs, rhs in
            let l = rank(lhs), r = rank(rhs)
            if l != r { return l < r }
            return distance(lhs) < distance(rhs)
        }
        return Array(sorted.prefix(limit))
    }

    // MARK: - Live overlay

    private static func teamKey(_ game: Game) -> String {
        "\(game.strHomeTeam.lowercased())|\(game.strAwayTeam.lowercased())|\(game.idLeague ?? "")"
    }

    /// Lays each live game over its scheduled game: by event ID, else by teams and league
    /// within a day. Live games under way with no scheduled game are appended.
    static func mergeLive(_ live: [Game], into fixtures: [Game]) -> [Game] {
        guard !live.isEmpty else { return fixtures }
        var liveByID: [String: Game] = [:]
        var liveByTeams: [String: Game] = [:]
        for game in live {
            if let id = game.idEvent, liveByID[id] == nil { liveByID[id] = game }
            liveByTeams[teamKey(game)] = game
        }
        var used = Set<String>()
        var merged: [Game] = []
        merged.reserveCapacity(fixtures.count)
        for fixture in fixtures {
            var match: Game?
            if let id = fixture.idEvent, let byID = liveByID[id] {
                match = byID
            } else if let byTeams = liveByTeams[teamKey(fixture)], sameDay(byTeams, fixture) {
                match = byTeams
            }
            guard let match else {
                merged.append(fixture)
                continue
            }
            used.insert(match.idEvent ?? teamKey(match))
            // A pre-game live entry adds nothing the schedule doesn't have.
            if match.strStatus == "pre" || match.strStatus == "NS" {
                merged.append(fixture)
            } else {
                merged.append(overlay(live: match, onto: fixture))
            }
        }
        for game in live where !used.contains(game.idEvent ?? teamKey(game)) && isInProgress(game) {
            merged.append(game)
        }
        return merged
    }

    private static func sameDay(_ a: Game, _ b: Game) -> Bool {
        guard let x = start(of: a), let y = start(of: b) else { return true }
        return abs(x.timeIntervalSince(y)) < 18 * 3600
    }

    /// The scheduled game with the live feed's score, status and progress over it.
    /// One value per statement, so the Linux compiler type-checks it quickly.
    static func overlay(live: Game, onto scheduled: Game) -> Game {
        let homeScore = live.intHomeScore ?? scheduled.intHomeScore
        let awayScore = live.intAwayScore ?? scheduled.intAwayScore
        let status = live.strStatus ?? scheduled.strStatus
        let progress = live.strProgress ?? scheduled.strProgress
        let lastPlay = live.lastPlay ?? scheduled.lastPlay
        let homeLines = live.homeLinescores ?? scheduled.homeLinescores
        let awayLines = live.awayLinescores ?? scheduled.awayLinescores
        let completed = live.isCompleted ?? scheduled.isCompleted
        let leaderboard = live.leaderboardEntries ?? scheduled.leaderboardEntries
        let sessions = live.sessions ?? scheduled.sessions
        let extras = live.scoreboardExtras ?? scheduled.scoreboardExtras
        let excitement = live.excitement ?? scheduled.excitement
        return Game(
            idEvent: scheduled.idEvent,
            idLeague: scheduled.idLeague,
            idHomeTeam: scheduled.idHomeTeam,
            idAwayTeam: scheduled.idAwayTeam,
            strHomeTeam: scheduled.strHomeTeam,
            strAwayTeam: scheduled.strAwayTeam,
            strHomeTeamBadge: scheduled.strHomeTeamBadge ?? live.strHomeTeamBadge,
            strAwayTeamBadge: scheduled.strAwayTeamBadge ?? live.strAwayTeamBadge,
            intHomeScore: homeScore,
            intAwayScore: awayScore,
            strStatus: status,
            strProgress: progress,
            strTimestamp: scheduled.strTimestamp,
            lastPlay: lastPlay,
            homeLinescores: homeLines,
            awayLinescores: awayLines,
            homeLeaders: live.homeLeaders,
            awayLeaders: live.awayLeaders,
            isCompleted: completed,
            isoDate: scheduled.isoDate ?? live.isoDate,
            leaderboardEntries: leaderboard,
            sessions: sessions,
            venueName: scheduled.venueName ?? live.venueName,
            homeTeamColor: scheduled.homeTeamColor ?? live.homeTeamColor,
            awayTeamColor: scheduled.awayTeamColor ?? live.awayTeamColor,
            homeRecord: scheduled.homeRecord ?? live.homeRecord,
            awayRecord: scheduled.awayRecord ?? live.awayRecord,
            circuitInfo: scheduled.circuitInfo ?? live.circuitInfo,
            legDisplay: scheduled.legDisplay ?? live.legDisplay,
            aggregateScore: live.aggregateScore ?? scheduled.aggregateScore,
            homeSeed: scheduled.homeSeed ?? live.homeSeed,
            awaySeed: scheduled.awaySeed ?? live.awaySeed,
            homeConference: scheduled.homeConference,
            awayConference: scheduled.awayConference,
            tournamentName: scheduled.tournamentName ?? live.tournamentName,
            round: scheduled.round ?? live.round,
            drawSlug: scheduled.drawSlug ?? live.drawSlug,
            playoff: live.playoff ?? scheduled.playoff,
            endDate: scheduled.endDate ?? live.endDate,
            season: scheduled.season ?? live.season,
            seasonPhase: live.seasonPhase ?? scheduled.seasonPhase,
            sportsDBRound: scheduled.sportsDBRound ?? live.sportsDBRound,
            situation: live.situation,
            excitement: excitement,
            scoreboardExtras: extras,
            homeAbbreviation: scheduled.homeAbbreviation ?? live.homeAbbreviation,
            awayAbbreviation: scheduled.awayAbbreviation ?? live.awayAbbreviation,
            timeTBD: scheduled.timeTBD
        )
    }

    // MARK: - Slimming

    /// What the watch shows of a game: no injuries, headshots, box-score detail or
    /// badges (the watch draws abbreviations), a short leaderboard and the last play.
    /// Leaders only for a game under way (the live detail screen shows them).
    static func slim(_ game: Game, keepLeaders: Bool) -> Game {
        let leaderboardLimit = game.sportType == .golf ? 8 : 5
        let leaderboard = game.leaderboardEntries.map { entries in
            entries.prefix(leaderboardLimit).map(slimEntry)
        }
        let lastPlay: String? = game.lastPlay.flatMap { text in
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return lines.isEmpty ? nil : lines.prefix(3).joined(separator: "\n")
        }
        let homeLeaders = keepLeaders ? game.homeLeaders.map(slimLeaders) : nil
        let awayLeaders = keepLeaders ? game.awayLeaders.map(slimLeaders) : nil
        let homeBadge = game.isCricket ? game.strHomeTeamBadge : nil
        let awayBadge = game.isCricket ? game.strAwayTeamBadge : nil
        let extras = game.scoreboardExtras?.withoutHeavyDetail
        return Game(
            idEvent: game.idEvent,
            idLeague: game.idLeague,
            idHomeTeam: game.idHomeTeam,
            idAwayTeam: game.idAwayTeam,
            strHomeTeam: game.strHomeTeam,
            strAwayTeam: game.strAwayTeam,
            strHomeTeamBadge: homeBadge,
            strAwayTeamBadge: awayBadge,
            intHomeScore: game.intHomeScore,
            intAwayScore: game.intAwayScore,
            strStatus: game.strStatus,
            strProgress: game.strProgress,
            strTimestamp: game.strTimestamp,
            lastPlay: lastPlay,
            homeLinescores: game.homeLinescores,
            awayLinescores: game.awayLinescores,
            homeLeaders: homeLeaders,
            awayLeaders: awayLeaders,
            isCompleted: game.isCompleted,
            isoDate: game.isoDate,
            leaderboardEntries: leaderboard,
            sessions: game.sessions,
            venueName: game.venueName,
            homeTeamColor: game.homeTeamColor,
            awayTeamColor: game.awayTeamColor,
            homeRecord: game.homeRecord,
            awayRecord: game.awayRecord,
            legDisplay: game.legDisplay,
            aggregateScore: game.aggregateScore,
            homeSeed: game.homeSeed,
            awaySeed: game.awaySeed,
            homeConference: game.homeConference,
            awayConference: game.awayConference,
            tournamentName: game.tournamentName,
            round: game.round,
            drawSlug: game.drawSlug,
            playoff: game.playoff,
            endDate: game.endDate,
            season: game.season,
            seasonPhase: game.seasonPhase,
            sportsDBRound: game.sportsDBRound,
            situation: game.situation,
            excitement: game.excitement,
            scoreboardExtras: extras,
            homeAbbreviation: game.homeAbbreviation,
            awayAbbreviation: game.awayAbbreviation,
            timeTBD: game.timeTBD
        )
    }

    private static func slimEntry(_ entry: LeaderboardEntry) -> LeaderboardEntry {
        LeaderboardEntry(
            name: entry.name,
            score: entry.score,
            position: entry.position,
            headshot: nil,
            thruHole: entry.thruHole,
            rounds: [],
            constructor: entry.constructor,
            gap: entry.gap,
            isCut: entry.isCut,
            movement: entry.movement,
            teeTime: entry.teeTime,
            today: entry.today,
            teeTimeDate: entry.teeTimeDate
        )
    }

    private static func slimLeaders(_ leaders: [GameLeader]) -> [GameLeader] {
        leaders.prefix(3).map { leader in
            GameLeader(category: leader.category, categoryDisplay: leader.categoryDisplay,
                       playerName: leader.playerName, displayValue: leader.displayValue, headshot: nil)
        }
    }
}

/// Decoded inputs for the watch snapshot, kept in memory so a request filters games
/// instead of decoding megabytes of schedule JSON.
///
/// - Fixtures: each slice's games around today (a few days back, a month ahead),
///   rebuilt when the UTC day turns, or when the schedule has changed and the copy is
///   over `fixtureMaxAge` old. Not on every live tick: the blob changes every minute
///   and the tennis slice alone is ~17MB. Scores for today come from the live blob.
/// - Live: every game in the live blob (today's scoreboards, finals included),
///   decoded once per blob version.
/// - Teams: decoded once per teams blob version.
actor WatchSnapshotIndex {
    static let shared = WatchSnapshotIndex()

    static let fixtureMaxAge: TimeInterval = 300
    static let fixturePastDays = 3
    static let fixtureAheadDays = 32

    private struct FixtureEntry {
        let version: String
        let day: Int
        let builtAt: Date
        let games: [Game]
    }

    private var fixtures: [LiveScore.WireKey: FixtureEntry] = [:]
    private var liveVersion: String?
    private var liveGames: [Game] = []
    private var teamsVersion: String?
    private var teams: [Team] = []

    func fixtures(for key: LiveScore.WireKey, source: String, version: String, now: Date) -> [Game] {
        let day = ScheduleWindow.dayIndex(now)
        if let hit = fixtures[key], hit.day == day,
           hit.version == version || now.timeIntervalSince(hit.builtAt) < Self.fixtureMaxAge {
            return hit.games
        }
        let games = Self.decodeFixtures(for: key, in: source, now: now)
        fixtures[key] = FixtureEntry(version: version, day: day, builtAt: now, games: games)
        return games
    }

    func live(source: String, version: String) -> [Game] {
        if liveVersion == version { return liveGames }
        let decoded = (try? JSONDecoder().decode(LiveScore.self, from: Data(source.utf8)))
            .map { score in score.allGamesBySport.flatMap(\.games) } ?? []
        liveVersion = version
        liveGames = decoded
        return decoded
    }

    func teams(source: String, version: String) -> [Team] {
        if teamsVersion == version { return teams }
        let decoded = (try? JSONDecoder().decode([Team].self, from: Data(source.utf8))) ?? []
        teamsVersion = version
        teams = decoded
        return decoded
    }

    func reset() {
        fixtures = [:]
        liveVersion = nil
        liveGames = []
        teamsVersion = nil
        teams = []
    }

    /// `key`'s games whose span touches the fixture window, slimmed (they're held in memory).
    static func decodeFixtures(for key: LiveScore.WireKey, in source: String, now: Date) -> [Game] {
        let midnight = ScheduleWindow.hotStart(now: now).addingTimeInterval(Double(ScheduleWindow.hotPastDays) * 86_400)
        let start = midnight.addingTimeInterval(-Double(fixturePastDays) * 86_400)
        let end = midnight.addingTimeInterval(Double(fixtureAheadDays) * 86_400)
        let bytes = Array(source.utf8)
        let ranges = CollegePayload.topLevelValueRanges(in: bytes)
        let decoder = JSONDecoder()
        var games: [Game] = []
        for member in key.members {
            guard let range = ranges[member],
                  let event = try? decoder.decode(LiveEvent.self, from: Data(bytes[range])) else { continue }
            for game in event.events {
                guard let span = ScheduleWindow.span(of: game) else { continue }
                guard span.end >= start, span.start < end else { continue }
                games.append(WatchSnapshotBuilder.slim(game, keepLeaders: false))
            }
        }
        return games
    }
}

func registerWatchRoutes(on routes: RoutesBuilder) {
    routes.get("watch", "snapshot") { req async throws -> Response in
        let query = WatchSnapshotQuery(query: req.query)
        let isDebug = req.application.environment == .development
        let now = Date()
        let schedule = try await currentSchedule(req)
        let index = WatchSnapshotIndex.shared

        var fixtures: [Game] = []
        for key in query.wireKeys {
            fixtures += await index.fixtures(for: key, source: schedule.value, version: schedule.version, now: now)
        }

        let liveKey = RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug).rawValue
        var live: [Game] = []
        if let raw = try? await req.kv.getString(liveKey), !raw.isEmpty {
            let version = SourceVersionMemo.shared.version(slot: "watch:live", source: raw)
            live = await index.live(source: raw, version: version)
        }

        let games = WatchSnapshotBuilder.games(fixtures: fixtures, live: live, query: query, now: now)

        let teamIDs = Set(games.flatMap { [$0.idHomeTeam, $0.idAwayTeam].compactMap { $0 } })
        var teams: [Team] = []
        let teamsKey = RedisEndpoint.teams.getValue(isDebug: isDebug).rawValue
        if !teamIDs.isEmpty, let raw = try? await req.kv.getString(teamsKey), !raw.isEmpty {
            let version = SourceVersionMemo.shared.version(slot: "watch:teams", source: raw)
            teams = await index.teams(source: raw, version: version).filter { teamIDs.contains($0.idTeam ?? "") }
        }

        // The ETag covers the games and teams, not `generatedAt`: an unchanged snapshot
        // is a 304 (the watch's background refresh then has nothing to decode).
        let content = encodeResult(res: WidgetScheduleResponse(games: games, teams: teams))
        let etag = HTTPCaching.etag(version: PayloadVersion.of(content), variant: "watch")
        if HTTPCaching.notModified(req, etag: etag) {
            return HTTPCaching.respond(req, etag: etag) { "" }
        }
        let body = encodeResult(res: WatchSnapshotResponse(games: games, teams: teams, generatedAt: now))
        return HTTPCaching.respond(req, etag: etag) { body }
    }
}
