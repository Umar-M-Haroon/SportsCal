//
//  AdminController.swift
//
//
//  Created by Claude Code
//

import Vapor
import Redis
import SportsCalModel
import Queues

struct AdminController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let admin = routes.grouped("api", "admin")

        // Read endpoints
        admin.get("health", use: health)
        admin.get("redis", "keys", use: redisKeys)
        admin.get("redis", "key", ":key", use: redisKey)
        admin.get("data-gaps", use: dataGaps)
        admin.get("leagues", ":league", "stats", use: leagueStats)
        admin.get("live-tsdb", use: liveTSDB)
        admin.get("live-espn", use: liveESPN)

        admin.get("push-to-start", "registrations", use: pushToStartRegistrations)
        admin.get("push-to-start", "diagnostics", use: pushToStartDiagnostics)
        admin.get("push-to-start", "device-status", use: pushToStartDeviceStatus)
        admin.get("push", "metrics", use: pushMetrics)
        admin.get("telemetry", use: telemetryCounters)

        // Write endpoints
        admin.post("redis", "invalidate", ":key", use: invalidateKey)
        admin.post("redis", "refresh", use: refreshSchedules)
        admin.post("force-refresh", use: forceRefresh)
        admin.post("jobs", "trigger", ":jobName", use: triggerJob)
        admin.delete("cache", "all", use: clearAllCache)
    }

    // MARK: - Health Endpoint

    struct HealthResponse: Content {
        let status: String
        let redis: RedisHealth
        let jobs: [JobStatus]
        let timestamp: String
    }

    struct RedisHealth: Content {
        let connected: Bool
        let keyCount: Int?
        let memory: String?
    }

    struct JobStatus: Content {
        let name: String
        let schedule: String
        /// ISO-8601 time of the job's last recorded success (`JobHeartbeat`), nil if none.
        let lastRun: String?
        /// "ok" (within `maxAgeSeconds`), "stale", or "unknown" (no heartbeat recorded).
        let status: String
        let maxAgeSeconds: Int?
    }

    func health(req: Request) async throws -> HealthResponse {
        let isDebug = req.application.environment == .development

        // Check Redis connection and get key count
        var keyCount: Int?
        var isConnected = false
        var memory: String?

        do {
            // DBSIZE is O(1); `KEYS *` blocked Redis for the whole keyspace walk.
            let size = try await req.redis.send(command: "DBSIZE").get()
            if case .integer(let count) = size {
                keyCount = count
            }

            let info = try await req.redis.send(command: "INFO", with: [.init(from: "memory")]).get()
            if case .bulkString(let buffer) = info,
               let infoString = buffer.map({ String(buffer: $0) }) {
                // Parse memory info
                let lines = infoString.components(separatedBy: "\r\n")
                if let usedMemoryLine = lines.first(where: { $0.hasPrefix("used_memory_human:") }) {
                    memory = usedMemoryLine.replacingOccurrences(of: "used_memory_human:", with: "")
                }
            }

            isConnected = true
        } catch {
            req.logger.error("Redis health check failed: \(error)")
        }

        // Real last-success times from the jobs' heartbeats, judged against each job's
        // staleness budget. Jobs without a heartbeat (team fetch, tennis, F1 session
        // detail, App Attest maintenance) are listed by their schedule only.
        let iso = ISO8601DateFormatter()
        let now = Date()
        var jobs: [JobStatus] = []
        for job in JobHeartbeat.Job.allCases {
            let last = await JobHeartbeat.lastSuccess(job, app: req.application, isDebug: isDebug)
            let status: String
            if let last {
                status = now.timeIntervalSince(last) <= job.maxAge ? "ok" : "stale"
            } else {
                status = "unknown"
            }
            jobs.append(JobStatus(
                name: job.displayName,
                schedule: job.scheduleDescription,
                lastRun: last.map { iso.string(from: $0) },
                status: status,
                maxAgeSeconds: Int(job.maxAge)
            ))
        }
        let untracked: [(String, String)] = [
            ("ESPNTennisJob", "Every minute at :02s"),
            ("ESPNTeamFetchJob", "Hourly at :38"),
            ("F1SessionDetailJob", "Hourly at :40"),
            ("AppAttestMaintenanceJob", "Hourly at :55"),
        ]
        for (name, schedule) in untracked {
            jobs.append(JobStatus(name: name, schedule: schedule, lastRun: nil, status: "untracked", maxAgeSeconds: nil))
        }

        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return HealthResponse(
            status: isConnected ? "healthy" : "degraded",
            redis: RedisHealth(connected: isConnected, keyCount: keyCount, memory: memory),
            jobs: jobs,
            timestamp: dateFormatter.string(from: Date())
        )
    }

    // MARK: - Redis Keys Endpoint

    struct RedisKeyInfo: Content {
        let key: String
        let type: String
        let size: Int?
        let ttl: Int?
    }

    struct RedisKeysResponse: Content {
        let keys: [RedisKeyInfo]
        let total: Int
    }

    func redisKeys(req: Request) async throws -> RedisKeysResponse {
        // Cursor SCAN, not `KEYS *`: KEYS is O(N) in one blocking call and stalls every
        // other Redis client (the live pipeline included) while it runs.
        let allKeys = try await req.kv.scanKeys(matching: "*").sorted()

        var keyInfos: [RedisKeyInfo] = []

        for keyString in allKeys {
            // Get key type
            let typeResponse = try await req.redis.send(command: "TYPE", with: [.init(from: keyString)]).get()
            var typeString = "unknown"
            if case .simpleString(let buffer) = typeResponse {
                typeString = String(buffer: buffer)
            }

            // Get TTL
            let ttlResponse = try await req.redis.send(command: "TTL", with: [.init(from: keyString)]).get()
            var ttl: Int?
            if case .integer(let ttlValue) = ttlResponse, ttlValue >= 0 {
                ttl = ttlValue
            }

            // Get size (approximate)
            var size: Int?
            if typeString == "string" {
                let strlenResponse = try await req.redis.send(command: "STRLEN", with: [.init(from: keyString)]).get()
                if case .integer(let length) = strlenResponse {
                    size = length
                }
            }

            keyInfos.append(RedisKeyInfo(key: keyString, type: typeString, size: size, ttl: ttl))
        }

        return RedisKeysResponse(keys: keyInfos, total: keyInfos.count)
    }

    // MARK: - Redis Key Content Endpoint

    struct RedisKeyContentResponse: Content {
        let key: String
        let type: String
        let value: String
        let ttl: Int?
    }

    func redisKey(req: Request) async throws -> RedisKeyContentResponse {
        guard let key = req.parameters.get("key") else {
            throw Abort(.badRequest, reason: "Key parameter is required")
        }

        // Get key type
        let typeResponse = try await req.redis.send(command: "TYPE", with: [.init(from: key)]).get()
        var typeString = "unknown"
        if case .simpleString(let buffer) = typeResponse {
            typeString = String(buffer: buffer)
        }

        // Get TTL
        let ttlResponse = try await req.redis.send(command: "TTL", with: [.init(from: key)]).get()
        var ttl: Int?
        if case .integer(let ttlValue) = ttlResponse, ttlValue >= 0 {
            ttl = ttlValue
        }

        // Get value
        let valueResponse = try await req.redis.get(RedisKey(key), as: String.self).get()
        let value = valueResponse ?? "null"

        return RedisKeyContentResponse(key: key, type: typeString, value: value, ttl: ttl)
    }

    // MARK: - Data Gaps Endpoint

    struct DataGapsResponse: Content {
        let leagues: [LeagueAnalysis]
        let summary: GapSummary
        let timestamp: String
    }

    struct LeagueAnalysis: Content {
        let league: String
        let leagueId: Int
        let sport: String
        let totalGames: Int
        let gamesWithoutBadges: Int
        let gamesWithoutScores: Int
        let gamesWithoutTimestamps: Int
        let completeness: Double
    }

    struct GapSummary: Content {
        let totalLeagues: Int
        let totalGames: Int
        let overallCompleteness: Double
        let leaguesWithIssues: Int
    }

    func dataGaps(req: Request) async throws -> DataGapsResponse {
        let isDebug = req.application.environment == .development

        // Get the latest schedule
        let schedule = try await req.application.redis.get(
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: isDebug),
            asJSON: LiveScore.self
        )

        var leagueAnalyses: [LeagueAnalysis] = []
        var totalGames = 0

        // Analyze each sport
        if let nba = schedule?.nba {
            let analysis = analyzeLeague(events: nba.events, league: .nba)
            leagueAnalyses.append(analysis)
            totalGames += nba.events.count
        }

        if let nfl = schedule?.nfl {
            let analysis = analyzeLeague(events: nfl.events, league: .nfl)
            leagueAnalyses.append(analysis)
            totalGames += nfl.events.count
        }

        if let nhl = schedule?.nhl {
            let analysis = analyzeLeague(events: nhl.events, league: .nhl)
            leagueAnalyses.append(analysis)
            totalGames += nhl.events.count
        }

        if let mlb = schedule?.mlb {
            let analysis = analyzeLeague(events: mlb.events, league: .mlb)
            leagueAnalyses.append(analysis)
            totalGames += mlb.events.count
        }

        // Analyze soccer leagues
        if let soccer = schedule?.soccer {
            let soccerLeagues = Dictionary(grouping: soccer.events) { game -> Leagues? in
                guard let idLeague = game.idLeague,
                      let leagueID = Int(idLeague),
                      let league = Leagues(rawValue: leagueID) else {
                    return nil
                }
                return league
            }

            for (league, games) in soccerLeagues {
                guard let league = league else { continue }
                let analysis = analyzeLeague(events: games, league: league)
                leagueAnalyses.append(analysis)
                totalGames += games.count
            }
        }

        if let golf = schedule?.golf {
            let analysis = analyzeLeague(events: golf.events, league: .pga)
            leagueAnalyses.append(analysis)
            totalGames += golf.events.count
        }

        // Analyze tennis leagues
        if let tennis = schedule?.tennis {
            let tennisLeagues = Dictionary(grouping: tennis.events) { game -> Leagues? in
                guard let idLeague = game.idLeague,
                      let leagueID = Int(idLeague),
                      let league = Leagues(rawValue: leagueID) else {
                    return nil
                }
                return league
            }

            for (league, games) in tennisLeagues {
                guard let league = league else { continue }
                let analysis = analyzeLeague(events: games, league: league)
                leagueAnalyses.append(analysis)
                totalGames += games.count
            }
        }

        if let racing = schedule?.racing {
            for series in Leagues.allCases where series.isRacing {
                let games = racing.events.filter { $0.racingSeries == series }
                guard !games.isEmpty else { continue }
                leagueAnalyses.append(analyzeLeague(events: games, league: series))
                totalGames += games.count
            }
        }

        if let cricket = schedule?.cricket {
            for league in Leagues.allCases where league.isCricket {
                let games = cricket.events.filter { $0.idLeague == "\(league.rawValue)" }
                guard !games.isEmpty else { continue }
                leagueAnalyses.append(analyzeLeague(events: games, league: league))
                totalGames += games.count
            }
        }

        // Calculate summary
        let totalCompleteness = leagueAnalyses.isEmpty ? 0.0 :
            leagueAnalyses.map { $0.completeness }.reduce(0, +) / Double(leagueAnalyses.count)
        let leaguesWithIssues = leagueAnalyses.filter { $0.completeness < 1.0 }.count

        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return DataGapsResponse(
            leagues: leagueAnalyses,
            summary: GapSummary(
                totalLeagues: leagueAnalyses.count,
                totalGames: totalGames,
                overallCompleteness: totalCompleteness,
                leaguesWithIssues: leaguesWithIssues
            ),
            timestamp: dateFormatter.string(from: Date())
        )
    }

    private func analyzeLeague(events: [Game], league: Leagues) -> LeagueAnalysis {
        let totalGames = events.count
        let gamesWithoutBadges = events.filter {
            $0.strHomeTeamBadge == nil || $0.strAwayTeamBadge == nil
        }.count
        let gamesWithoutScores = events.filter {
            $0.intHomeScore == nil || $0.intAwayScore == nil
        }.count
        let gamesWithoutTimestamps = events.filter {
            $0.strTimestamp == nil
        }.count

        let issues = gamesWithoutBadges + gamesWithoutScores + gamesWithoutTimestamps
        let maxIssues = totalGames * 3 // 3 potential issues per game
        let completeness = maxIssues > 0 ? Double(maxIssues - issues) / Double(maxIssues) : 1.0

        return LeagueAnalysis(
            league: league.leagueName,
            leagueId: league.rawValue,
            sport: league.sport,
            totalGames: totalGames,
            gamesWithoutBadges: gamesWithoutBadges,
            gamesWithoutScores: gamesWithoutScores,
            gamesWithoutTimestamps: gamesWithoutTimestamps,
            completeness: completeness
        )
    }

    // MARK: - League Stats Endpoint

    struct LeagueStatsResponse: Content {
        let league: String
        let leagueId: Int
        let sport: String
        let totalGames: Int
        let liveGames: Int
        let completedGames: Int
        let upcomingGames: Int
        let teams: [String]
    }

    func leagueStats(req: Request) async throws -> LeagueStatsResponse {
        guard let leagueParam = req.parameters.get("league"),
              let leagueId = Int(leagueParam),
              let league = Leagues(rawValue: leagueId) else {
            throw Abort(.badRequest, reason: "Invalid league ID")
        }

        let isDebug = req.application.environment == .development

        // Get the latest schedule
        let schedule = try await req.application.redis.get(
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: isDebug),
            asJSON: LiveScore.self
        )

        var games: [Game] = []

        // Get games for the sport
        if league == .nba, let nba = schedule?.nba {
            games = nba.events
        } else if league == .nfl, let nfl = schedule?.nfl {
            games = nfl.events
        } else if league == .nhl, let nhl = schedule?.nhl {
            games = nhl.events
        } else if league == .mlb, let mlb = schedule?.mlb {
            games = mlb.events
        } else if league.isGolf, let golf = schedule?.golf {
            games = golf.events
        } else if league.isTennis, let tennis = schedule?.tennis {
            games = tennis.events.filter { game in
                guard let idLeague = game.idLeague,
                      let gameLeagueId = Int(idLeague) else {
                    return false
                }
                return gameLeagueId == leagueId
            }
        } else if league.isRacing, let racing = schedule?.racing {
            games = racing.events.filter { $0.racingSeries == league }
        } else if league.isCricket {
            games = (schedule?.cricket?.events ?? []).filter { $0.idLeague == "\(league.rawValue)" }
        } else if let soccer = schedule?.soccer {
            games = soccer.events.filter { game in
                guard let idLeague = game.idLeague,
                      let gameLeagueId = Int(idLeague) else {
                    return false
                }
                return gameLeagueId == leagueId
            }
        }

        // Calculate stats
        let liveGames = games.filter { game in
            !["NS", "FT", "AOT", "pre", "Final", "Final/OT", "AP", "post"].contains(game.strStatus ?? "")
        }.count

        let completedGames = games.filter { game in
            ["FT", "AOT", "Final", "Final/OT", "post"].contains(game.strStatus ?? "")
        }.count

        let upcomingGames = games.filter { game in
            ["NS", "pre"].contains(game.strStatus ?? "")
        }.count

        // Extract unique teams
        var teamSet = Set<String>()
        for game in games {
            teamSet.insert(game.strHomeTeam)
            teamSet.insert(game.strAwayTeam)
        }

        return LeagueStatsResponse(
            league: league.leagueName,
            leagueId: league.rawValue,
            sport: league.sport,
            totalGames: games.count,
            liveGames: liveGames,
            completedGames: completedGames,
            upcomingGames: upcomingGames,
            teams: Array(teamSet).sorted()
        )
    }

    // MARK: - Push-to-Start Registrations

    struct PushToStartRegistrationInfo: Content {
        let tokenPrefix: String
        let favorites: [String]
        let eventIDs: [String]
    }

    struct PushToStartRegistrationsResponse: Content {
        let registrations: [PushToStartRegistrationInfo]
        let totalTokens: Int
    }

    func pushToStartRegistrations(req: Request) async throws -> PushToStartRegistrationsResponse {
        let isDebug = req.application.environment == .development
        let keyPattern = isDebug ? "debug-PushToStartByInstall-*" : "PushToStartByInstall-*"

        guard let installKeys = try? await req.kv.scanKeys(matching: keyPattern) else {
            return PushToStartRegistrationsResponse(registrations: [], totalTokens: 0)
        }

        var infos: [PushToStartRegistrationInfo] = []
        for installKey in installKeys {
            guard let install = try? await req.kv.getJSON(installKey, as: PushToStartInstall.self) else { continue }
            infos.append(PushToStartRegistrationInfo(
                tokenPrefix: String(install.token.prefix(16)) + "...",
                favorites: install.favorites,
                eventIDs: install.eventIDs
            ))
        }

        return PushToStartRegistrationsResponse(registrations: infos, totalTokens: infos.count)
    }

    // MARK: - Push-to-Start Diagnostics

    struct PipelineStep: Content {
        let name: String
        let status: String // "green", "yellow", "red"
        let detail: String
    }

    struct TokenPipeline: Content {
        let tokenPrefix: String
        let steps: [PipelineStep]
    }

    struct SystemCheck: Content {
        let name: String
        let ok: Bool
        let detail: String
    }

    struct PushToStartDiagnosticsResponse: Content {
        let system: [SystemCheck]
        let tokens: [TokenPipeline]
    }

    func pushToStartDiagnostics(req: Request) async throws -> PushToStartDiagnosticsResponse {
        let isDebug = req.application.environment == .development
        let sentKeyPrefix = isDebug ? "debug-SentPushToStart-" : "SentPushToStart-"

        // System checks
        var redisConnected = false
        do {
            let pong = try await req.redis.send(command: "PING").get()
            redisConnected = (pong.string == "PONG")
        } catch {}

        let apnsConfigured = req.application.storage[APNSConfiguredKey.self] ?? false

        // Count installs (= devices)
        let keyPattern = isDebug ? "debug-PushToStartByInstall-*" : "PushToStartByInstall-*"
        let installKeys: [String] = (try? await req.kv.scanKeys(matching: keyPattern)) ?? []

        let systemChecks = [
            SystemCheck(name: "Redis Connected", ok: redisConnected, detail: redisConnected ? "PONG" : "Connection failed"),
            SystemCheck(name: "APNS Configured", ok: apnsConfigured, detail: apnsConfigured ? "Auth key loaded" : "Missing APNSkeyID or TeamID"),
            SystemCheck(name: "Registered Installs", ok: !installKeys.isEmpty, detail: "\(installKeys.count) install(s)")
        ]

        // Per-install pipeline
        var tokenPipelines: [TokenPipeline] = []
        for installKey in installKeys {
            guard let install = try? await req.kv.getJSON(installKey, as: PushToStartInstall.self) else { continue }
            let shortToken = String(install.token.prefix(16)) + "..."

            var steps: [PipelineStep] = []
            steps.append(PipelineStep(name: "Install Registered", status: "green", detail: "Key exists"))

            if !install.eventIDs.isEmpty {
                steps.append(PipelineStep(name: "Events Stored", status: "green", detail: "\(install.eventIDs.count) event(s)"))
            } else {
                steps.append(PipelineStep(name: "Events Stored", status: "yellow", detail: "No event IDs"))
            }

            steps.append(PipelineStep(name: "APNS Configured", status: apnsConfigured ? "green" : "red", detail: apnsConfigured ? "Ready" : "Not configured"))

            let sentPattern = "\(sentKeyPrefix)\(install.token)-*"
            let sentKeys = (try? await req.kv.scanKeys(matching: sentPattern)) ?? []
            if !sentKeys.isEmpty {
                steps.append(PipelineStep(name: "Notification Sent", status: "green", detail: "\(sentKeys.count) sent"))
            } else {
                steps.append(PipelineStep(name: "Notification Sent", status: "yellow", detail: "None sent yet"))
            }

            steps.append(PipelineStep(name: "Token Valid", status: "green", detail: "Presumed valid (in Redis)"))

            tokenPipelines.append(TokenPipeline(tokenPrefix: shortToken, steps: steps))
        }

        return PushToStartDiagnosticsResponse(system: systemChecks, tokens: tokenPipelines)
    }

    // MARK: - Push-to-Start Device Status

    struct DeviceStatusResponse: Content {
        let registered: Bool
        let favorites: [String]
        let eventIDs: [String]
        let sentNotifications: [String]
        let apnsConfigured: Bool
        /// Event IDs that currently have a per-activity *update* token registered
        /// (`debug-APNS-{token}` / `APNS-{token}`). This is a different keyspace from
        /// the push-to-start install above: push-to-start *starts* an activity, but
        /// these tokens are what `APNSJob` pushes live *updates* to. The client
        /// checklist cross-checks its running activities' event IDs against this so a
        /// missing update-token registration (frozen Lock Screen) is actually visible.
        let activityUpdateEventIDs: [String]
    }

    func pushToStartDeviceStatus(req: Request) async throws -> DeviceStatusResponse {
        guard let tokenPrefix = req.query[String.self, at: "tokenPrefix"], tokenPrefix.count >= 16 else {
            throw Abort(.badRequest, reason: "tokenPrefix query parameter required (at least 16 chars)")
        }

        let isDebug = req.application.environment == .development
        let sentKeyPrefix = isDebug ? "debug-SentPushToStart-" : "SentPushToStart-"
        let keyPattern = isDebug ? "debug-PushToStartByInstall-*" : "PushToStartByInstall-*"

        let apnsConfigured = req.application.storage[APNSConfiguredKey.self] ?? false

        // Per-activity update-token registrations — independent of the push-to-start
        // install, so collect them regardless of whether the install below matches.
        let apnsKeyPattern = isDebug ? "debug-APNS-*" : "APNS-*"
        let apnsKeys = (try? await req.kv.scanKeys(matching: apnsKeyPattern)) ?? []
        var activityUpdateEventIDs: [String] = []
        for key in apnsKeys {
            if let reg = try? await req.kv.getJSON(key, as: APNSRegistration.self) {
                activityUpdateEventIDs.append(reg.eventID)
            }
        }

        let allInstallKeys = (try? await req.kv.scanKeys(matching: keyPattern)) ?? []

        // Find the install whose token starts with the supplied prefix.
        var matched: PushToStartInstall? = nil
        for key in allInstallKeys {
            guard let install = try? await req.kv.getJSON(key, as: PushToStartInstall.self) else { continue }
            if install.token.hasPrefix(tokenPrefix) {
                matched = install
                break
            }
        }

        guard let install = matched else {
            return DeviceStatusResponse(registered: false, favorites: [], eventIDs: [], sentNotifications: [], apnsConfigured: apnsConfigured, activityUpdateEventIDs: activityUpdateEventIDs)
        }

        let sentPattern = "\(sentKeyPrefix)\(install.token)-*"
        let sentKeys = ((try? await req.kv.scanKeys(matching: sentPattern)) ?? [])
            .map({ String($0.dropFirst("\(sentKeyPrefix)\(install.token)-".count)) })

        return DeviceStatusResponse(registered: true, favorites: install.favorites, eventIDs: install.eventIDs, sentNotifications: sentKeys, apnsConfigured: apnsConfigured, activityUpdateEventIDs: activityUpdateEventIDs)
    }

    // MARK: - Write Endpoints

    struct InvalidateResponse: Content {
        let success: Bool
        let message: String
    }

    func invalidateKey(req: Request) async throws -> InvalidateResponse {
        guard let key = req.parameters.get("key") else {
            throw Abort(.badRequest, reason: "Key parameter is required")
        }

        let deleted = try await req.redis.delete([RedisKey(key)]).get()

        return InvalidateResponse(
            success: deleted > 0,
            message: deleted > 0 ? "Key '\(key)' invalidated successfully" : "Key '\(key)' not found"
        )
    }

    struct RefreshResponse: Content {
        let success: Bool
        let message: String
        let keysRefreshed: [String]
    }

    func refreshSchedules(req: Request) async throws -> RefreshResponse {
        let isDebug = req.application.environment == .development

        // Delete main schedule keys to force refresh. The structured tennis cache is
        // sticky by design (re-injected into every rebuild), so an admin refresh must
        // clear it too or stale tennis events survive the "refresh".
        let keysToDelete = [
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.scheduleCalendarVersions.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.latestLiveInfo.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.latestFullLiveInfo.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.latestSoccerScoreboards.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.latestTennisScoreboards.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.tennisSchedule.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.tennisScheduleLastUpdate.getValue(isDebug: isDebug),
            // The cricket sweep's cache stays (the rebuild re-seeds `cricket` from it);
            // dropping the marker makes ESPNCricketJob re-sweep at its next hourly run.
            RedisEndpoint.ESPN.cricketScheduleLastUpdate.getValue(isDebug: isDebug)
        ]

        var deletedKeys: [String] = []

        for key in keysToDelete {
            let deleted = try await req.redis.delete([key]).get()
            if deleted > 0 {
                deletedKeys.append(String(key.rawValue))
            }
        }

        return RefreshResponse(
            success: true,
            message: "Schedule cache cleared. Data will refresh on next job run.",
            keysRefreshed: deletedKeys
        )
    }

    struct ForceRefreshResponse: Content {
        let success: Bool
        let message: String
        let keysCleared: [String]
        let gamesLoaded: [String: Int]
    }

    func forceRefresh(req: Request) async throws -> ForceRefreshResponse {
        let isDebug = req.application.environment == .development

        // Step 1: Clear schedule cache keys to bypass freshness check
        let keysToDelete = [
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.scheduleCalendarVersions.getValue(isDebug: isDebug),
            RedisEndpoint.ESPN.scheduleLastUpdate.getValue(isDebug: isDebug)
        ]

        var deletedKeys: [String] = []
        for key in keysToDelete {
            let deleted = try await req.redis.delete([key]).get()
            if deleted > 0 {
                deletedKeys.append(String(key.rawValue))
            }
        }

        // Step 2: Run ScheduleUpdateJob immediately
        let context = QueueContext(
            queueName: .default,
            configuration: .init(),
            application: req.application,
            logger: req.logger,
            on: req.eventLoop
        )

        let job = ScheduleUpdateJob()
        try await job.run(context: context)

        // Step 3: Read back the new schedule to report game counts
        let schedule = try await req.application.redis.get(
            RedisEndpoint.ESPN.latestSchedule.getValue(isDebug: isDebug),
            asJSON: LiveScore.self
        )

        var gamesLoaded: [String: Int] = [:]
        gamesLoaded["nba"] = schedule?.nba?.events.count ?? 0
        gamesLoaded["nfl"] = schedule?.nfl?.events.count ?? 0
        gamesLoaded["nhl"] = schedule?.nhl?.events.count ?? 0
        gamesLoaded["mlb"] = schedule?.mlb?.events.count ?? 0
        gamesLoaded["soccer"] = schedule?.soccer?.events.count ?? 0
        gamesLoaded["golf"] = schedule?.golf?.events.count ?? 0
        gamesLoaded["tennis"] = schedule?.tennis?.events.count ?? 0
        gamesLoaded["racing"] = schedule?.racing?.events.count ?? 0
        gamesLoaded["cricket"] = schedule?.cricket?.events.count ?? 0

        let totalGames = gamesLoaded.values.reduce(0, +)

        return ForceRefreshResponse(
            success: true,
            message: "Force refresh complete. Loaded \(totalGames) games across all sports.",
            keysCleared: deletedKeys,
            gamesLoaded: gamesLoaded
        )
    }

    struct TriggerJobResponse: Content {
        let success: Bool
        let message: String
        let jobName: String
    }

    func triggerJob(req: Request) async throws -> TriggerJobResponse {
        guard let jobName = req.parameters.get("jobName") else {
            throw Abort(.badRequest, reason: "Job name parameter is required")
        }

        // Manual job triggering
        switch jobName {
        case "ESPNTeamFetchJob":
            // Create a QueueContext to run the job
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            // Run the job
            let job = ESPNTeamFetchJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "ESPNTeamFetchJob executed successfully. Team logos updated from ESPN.",
                jobName: jobName
            )
        case "ScheduleUpdateJob":
            // Create a QueueContext to run the job
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            // Run the job
            let job = ScheduleUpdateJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "ScheduleUpdateJob executed successfully. Schedules refreshed.",
                jobName: jobName
            )
        case "ESPNFetchJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            let job = ESPNFetchJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "ESPNFetchJob executed successfully. Live scores updated with translated team IDs.",
                jobName: jobName
            )
        case "GolfEnrichmentJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            let job = GolfEnrichmentJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "GolfEnrichmentJob executed successfully. Golf course info and round details enriched.",
                jobName: jobName
            )
        case "F1EnrichmentJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            let isDebug = req.application.environment == .development
            let lastUpdateKey = RedisEndpoint.ESPN.f1EnrichmentLastUpdate.getValue(isDebug: isDebug)
            _ = try? await req.redis.delete(lastUpdateKey)

            let job = F1EnrichmentJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "F1EnrichmentJob executed successfully. Standings, circuits, and race timing refreshed.",
                jobName: jobName
            )
        case "F1SessionDetailJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )
            try await F1SessionDetailJob().run(context: context)
            return TriggerJobResponse(
                success: true,
                message: "F1SessionDetailJob executed. Up to \(F1SessionDetailJob.perRun) finished sessions backfilled.",
                jobName: jobName
            )
        case "InjuriesEnrichmentJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            // Clear the staleness key so the job actually runs when triggered manually
            let isDebug = req.application.environment == .development
            let lastUpdateKey = RedisEndpoint.ESPN.injuriesLastUpdate.getValue(isDebug: isDebug)
            _ = try? await req.redis.delete(lastUpdateKey)

            let job = InjuriesEnrichmentJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "InjuriesEnrichmentJob executed successfully. Injury reports fetched from ESPN and attached to schedule.",
                jobName: jobName
            )
        case "WorldCupEnrichmentJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )

            // Clear the staleness key so the job actually runs when triggered manually
            let isDebug = req.application.environment == .development
            let lastUpdateKey = RedisEndpoint.ESPN.worldCupEnrichmentLastUpdate.getValue(isDebug: isDebug)
            _ = try? await req.redis.delete(lastUpdateKey)

            let job = WorldCupEnrichmentJob()
            try await job.run(context: context)

            return TriggerJobResponse(
                success: true,
                message: "WorldCupEnrichmentJob executed successfully. Bracket and Golden Boot refreshed and attached to schedule.",
                jobName: jobName
            )
        case "ESPNCricketJob":
            let context = QueueContext(
                queueName: .default,
                configuration: .init(),
                application: req.application,
                logger: req.logger,
                on: req.eventLoop
            )
            // Clear the staleness marker so the sweep actually runs.
            let isDebug = req.application.environment == .development
            _ = try? await req.redis.delete(RedisEndpoint.ESPN.cricketScheduleLastUpdate.getValue(isDebug: isDebug))
            try await ESPNCricketJob().run(context: context)
            return TriggerJobResponse(
                success: true,
                message: "ESPNCricketJob executed successfully. Cricket schedule swept (−\(ESPNCricketJob.daysBack)…+\(ESPNCricketJob.daysAhead) days) and merged into the schedule.",
                jobName: jobName
            )
        default:
            return TriggerJobResponse(
                success: false,
                message: "Job '\(jobName)' not recognized. Available jobs: ESPNTeamFetchJob, ScheduleUpdateJob, ESPNFetchJob, GolfEnrichmentJob, F1EnrichmentJob, F1SessionDetailJob, InjuriesEnrichmentJob, WorldCupEnrichmentJob, ESPNCricketJob",
                jobName: jobName
            )
        }
    }

    func clearAllCache(req: Request) async throws -> InvalidateResponse {
        // Cursor SCAN (not a blocking `KEYS *`), then delete in batches of 500.
        let allKeys = try await req.kv.scanKeys(matching: "*")

        var deletedCount = 0
        for start in stride(from: 0, to: allKeys.count, by: 500) {
            let batch = Array(allKeys[start..<min(start + 500, allKeys.count)])
            deletedCount += try await req.kv.delete(batch)
        }

        return InvalidateResponse(
            success: true,
            message: "Cleared \(deletedCount) cache keys"
        )
    }

    // MARK: - Live TSDB Endpoint
    // Returns live games from TheSportsDB (which actually has current live data)
    func liveTSDB(req: Request) async throws -> String {
        let isDebug = req.application.environment == .development
        let liveScore = try await req.redis.get(
            RedisEndpoint.SportsDB.latestFullLiveInfo.getValue(isDebug: isDebug),
            asJSON: LiveScore.self
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let resultData = try? encoder.encode(liveScore) else {
            return "{}"
        }
        return String(data: resultData, encoding: .utf8) ?? "{}"
    }

    // MARK: - Live ESPN Endpoint
    // Fetches live games directly from ESPN API (bypasses cache)
    func liveESPN(req: Request) async throws -> String {
        // Fetch scoreboards for all major sports
        var result = LiveScore(nba: nil, mlb: nil, soccer: nil, nfl: nil, nhl: nil, golf: nil, tennis: nil, racing: nil)

        // Fetch NBA scoreboard
        if let nbaScoreboard = try? await Integrator.getESPNScoreboard(for: .nba, req.application.client) {
            result.nba = LiveEvent(events: nbaScoreboard, league: .nba)
        }

        // Fetch NCAA Tournament scoreboard and merge into basketball
        if let ncaaScoreboard = try? await Integrator.getESPNScoreboard(for: .ncaaMBBTournament, req.application.client),
           let ncaaLiveEvent = LiveEvent(events: ncaaScoreboard, league: .ncaaMBBTournament) {
            if result.nba == nil {
                result.nba = ncaaLiveEvent
            } else {
                result.nba = LiveEvent(events: (result.nba?.events ?? []) + ncaaLiveEvent.events)
            }
        }

        // Fetch NHL scoreboard
        if let nhlScoreboard = try? await Integrator.getESPNScoreboard(for: .nhl, req.application.client) {
            result.nhl = LiveEvent(events: nhlScoreboard, league: .nhl)
        }

        // Fetch MLB scoreboard
        if let mlbScoreboard = try? await Integrator.getESPNScoreboard(for: .mlb, req.application.client) {
            result.mlb = LiveEvent(events: mlbScoreboard, league: .mlb)
        }

        // Fetch NFL scoreboard
        if let nflScoreboard = try? await Integrator.getESPNScoreboard(for: .nfl, req.application.client) {
            result.nfl = LiveEvent(events: nflScoreboard, league: .nfl)
        }

        // Fetch PGA Golf scoreboard
        if let golfScoreboard = try? await Integrator.getESPNScoreboard(for: .pga, req.application.client) {
            result.golf = LiveEvent(events: golfScoreboard, league: .pga)
        }

        // Fetch Tennis scoreboards (ATP + WTA)
        var tennisGames: [Game] = []
        for tennisLeague in Leagues.allCases.filter({ $0.isTennis }) {
            if let scoreboard = try? await Integrator.getESPNScoreboard(for: tennisLeague, req.application.client),
               let liveEvent = LiveEvent(events: scoreboard, league: tennisLeague) {
                tennisGames.append(contentsOf: liveEvent.events)
            }
        }
        if !tennisGames.isEmpty {
            result.tennis = LiveEvent(events: tennisGames)
        }

        // Fetch F1 Racing scoreboard
        if let racingScoreboard = try? await Integrator.getESPNScoreboard(for: .formula1, req.application.client) {
            result.racing = LiveEvent(events: racingScoreboard, league: .formula1)
        }

        // Cricket: ESPN's all-cricket score panel (today + live)
        if let cricket = await ESPNCricketJob.liveGames(client: req.application.client), !cricket.isEmpty {
            result.cricket = LiveEvent(events: cricket)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let resultData = try? encoder.encode(result) else {
            return "{}"
        }
        return String(data: resultData, encoding: .utf8) ?? "{}"
    }

    // MARK: - Push Metrics

    /// Live in-process counters for push / live-activity delivery health.
    /// Not persisted — reset on server restart. Proper long-term telemetry
    /// should go through swift-metrics if we ever need historical graphs.
    func pushMetrics(req: Request) async throws -> PushMetrics.Snapshot {
        await req.application.pushMetrics.snapshot()
    }

    // MARK: - Telemetry (persisted)

    struct TelemetryResponse: Content {
        /// Legacy key shape `telemetry:{event}:{day}`: server events plus client
        /// events recorded before channel tagging. `event` → (`epochDay` → count).
        /// Persisted in Redis, so unlike `pushMetrics` these survive restarts.
        var counters: [String: [String: Int]]
        /// Channel-tagged client counters: `channel` → `event` → `epochDay` → count.
        var channels: [String: [String: [String: Int]]]
        /// Allow-listed breakouts: `channel` → `event` → `field=value` → `epochDay` → count.
        var dimensions: [String: [String: [String: [String: Int]]]]
        /// `channel` (plus the synthetic `all`) → DAU/WAU/MAU from the app_active HLLs.
        var activeUsers: [String: ActiveUsers]
        /// `channel` (plus `all`) → `event` → unique installs over the trailing
        /// `windowDays`. Includes a synthetic `client.purchase_or_trial` (union).
        var uniqueInstalls: [String: [String: Int]]
        /// `channel` (plus `all`) → weekly retention cohorts, newest first.
        var retention: [String: [RetentionWeek]]
        /// `channel` (plus `all`; never `unknown`, whose builds predate `seg`) →
        /// the same weeks split by `TeamSegment` (follows a team / leagues only).
        var segmentRetention: [String: [SegmentRetentionWeek]]
        /// `channel` (plus `all`) → `seg` → app_active depth for that segment.
        var segmentActivity: [String: [String: SegmentActivity]]
        /// `TeamSegment.allowed`, in display order.
        var segments: [String]
        /// Event names of the install-once activation funnel, in funnel order
        /// (their counts are in `uniqueInstalls`, as `client.<event>`). The
        /// funnel's top is `uniqueInstalls[channel]["cohort.installs"]`.
        var activationFunnel: [String]
        /// `epochDay` → top rate-limit offenders that day (days with none omitted).
        var rateLimitOffenders: [String: [RateLimitOffenders.Offender]]
        /// `channel` (plus `all`) → `feature` → unique installs that opened it in
        /// the trailing 7 and 30 days (fixed windows, independent of `days`).
        var featureReach: [String: [String: FeatureReach]]
        /// `feature_opened` features in display order.
        var reachFeatures: [String]
        var windowDays: Int
        var today: Int
    }

    /// One install week (Monday-aligned UTC epoch days) of the retention table.
    struct RetentionWeek: Content {
        /// Epoch day of the Monday that starts the week.
        var weekStart: Int
        /// Installs first seen that week.
        var installs: Int
        /// `d1`/`d7`/`d14`/`d30` → installs from this week active exactly N days
        /// after their install day.
        var retained: [String: Int]
        /// `dN` → whether every install day in the week has passed day N (so the
        /// number is final). Absent / false rows are still filling in; a mark no
        /// install day has reached yet is omitted from `retained` altogether.
        var complete: [String: Bool]
    }

    /// One install week of the retention table, split by `seg` at ping time.
    struct SegmentRetentionWeek: Content {
        var weekStart: Int
        /// `team` / `league` → that segment's cohort and day-N counts. An install
        /// is in a segment's cohort if any of its pings carried that `seg`.
        var segments: [String: RetentionWeek]
        /// Installs in at least one segment cohort (PFCOUNT union). The week's
        /// unsplit `installs` minus this is installs that never sent `seg`: they
        /// left during onboarding, or ran a build before 3.9.
        var segmented: Int
        /// Installs in both segment cohorts (they changed segment, usually by
        /// following a team after day 0): team + league − union, floored at 0.
        var both: Int
    }

    /// How much one segment uses the app: installs that sent app_active with
    /// that `seg` and the install-days they were active, over the last 7 and 28
    /// complete UTC days. `activeDays / installs` is active days per install.
    struct SegmentActivity: Content {
        /// `epochDay` → DAU with this `seg` over the trailing `windowDays`.
        var daily: [String: Int]
        var week: ActiveDays
        var month: ActiveDays
    }

    struct ActiveDays: Content {
        /// Unique installs active at least once in the window (PFCOUNT union).
        var installs: Int
        /// Sum of the daily unique counts: install-days of use.
        var activeDays: Int
    }

    struct FeatureReach: Content {
        /// Unique installs, trailing 7 days including today.
        var d7: Int
        /// Unique installs, trailing 30 days including today.
        var d30: Int
    }

    struct ActiveUserCounts: Content {
        /// Today (UTC epoch day, partial).
        var dau: Int
        /// Trailing 7 days including today.
        var wau: Int
        /// Trailing 30 days including today.
        var mau: Int
    }

    struct ActiveUsers: Content {
        /// App users: every platform but the watch (`ClientTelemetryEvent.appPlatforms`).
        /// A watch has its own install ID, so adding it would count a phone + watch user twice.
        var total: ActiveUserCounts
        /// Every platform, the watch (`watchos`) included.
        var byPlatform: [String: ActiveUserCounts]
        /// `epochDay` → app DAU over the trailing `windowDays`.
        var daily: [String: Int]
        /// `epochDay` → Apple Watch DAU over the trailing `windowDays`.
        var watchDaily: [String: Int]
    }

    /// Reads the per-day telemetry counters written by `RedisTelemetry` /
    /// `ClientTelemetryCounters` (shapes in `TelemetryKeys`) plus the HLL-derived
    /// active-user and unique-install counts. `?days=N` (1–90, default 14) sets
    /// the window for `uniqueInstalls` and the daily DAU series. The dashboard
    /// graphs delivery health and the monetization funnel from this.
    func telemetryCounters(req: Request) async throws -> TelemetryResponse {
        let windowDays = min(max(req.query[Int.self, at: "days"] ?? 14, 1), 90)
        let today = TelemetryKeys.epochDay(req.appClock.now)

        // HLL keys are binary strings — skip them; they're read via PFCOUNT below.
        let keys = try await req.kv.scanKeys(matching: "telemetry:*").filter { !TelemetryKeys.isHLL($0) }
        var values: [String: Int] = [:]
        for batch in stride(from: 0, to: keys.count, by: 500).map({ Array(keys[$0..<min($0 + 500, keys.count)]) }) {
            let raws = try await req.kv.mget(batch)
            for (key, raw) in zip(batch, raws) {
                if let raw, let value = Int(raw) { values[key] = value }
            }
        }

        var counters: [String: [String: Int]] = [:]
        var channels: [String: [String: [String: Int]]] = [:]
        var dimensions: [String: [String: [String: [String: Int]]]] = [:]
        for (key, value) in values {
            // Event names may contain dots ("apns.tick") but never colons, so
            // the component count identifies the shape (see `TelemetryKeys`).
            let parts = key.dropFirst("telemetry:".count).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            switch parts.count {
            case 2:
                counters[parts[0], default: [:]][parts[1]] = value
            case 3:
                channels[parts[1], default: [:]][parts[0], default: [:]][parts[2]] = value
            case 4:
                dimensions[parts[1], default: [:]][parts[0], default: [:]][parts[2], default: [:]][parts[3]] = value
            default:
                continue
            }
        }

        let channelNames = ClientTelemetryEvent.allowedChannels.sorted() + ["unknown"]
        let platforms = ClientTelemetryEvent.allowedPlatforms.sorted() + ["unknown"]
        let appPlatforms = ClientTelemetryEvent.appPlatforms
        let watchPlatforms = [ClientTelemetryEvent.watchPlatform]
        let kv = req.kv

        func dauKeys(_ channels: [String], _ platforms: [String], days: ClosedRange<Int>) -> [String] {
            days.flatMap { day in
                channels.flatMap { channel in
                    platforms.map { TelemetryKeys.dau(channel: channel, platform: $0, day: day) }
                }
            }
        }
        func counts(_ channels: [String], _ platforms: [String]) async throws -> ActiveUserCounts {
            ActiveUserCounts(
                dau: try await kv.hllCount(dauKeys(channels, platforms, days: today...today)),
                wau: try await kv.hllCount(dauKeys(channels, platforms, days: (today - 6)...today)),
                mau: try await kv.hllCount(dauKeys(channels, platforms, days: (today - 29)...today))
            )
        }

        var activeUsers: [String: ActiveUsers] = [:]
        var uniqueInstalls: [String: [String: Int]] = [:]
        var retention: [String: [RetentionWeek]] = [:]
        var featureReach: [String: [String: FeatureReach]] = [:]
        var segmentRetention: [String: [SegmentRetentionWeek]] = [:]
        var segmentActivity: [String: [String: SegmentActivity]] = [:]
        let retentionWeekCount = min(max(req.query[Int.self, at: "weeks"] ?? 8, 1), 26)
        let window = (today - windowDays + 1)...today
        let uniqueEvents = ClientTelemetryEvent.uniqueEvents.map { "client.\($0)" }
        for (label, group) in channelNames.map({ ($0, [$0]) }) + [("all", channelNames)] {
            var byPlatform: [String: ActiveUserCounts] = [:]
            for platform in platforms {
                byPlatform[platform] = try await counts(group, [platform])
            }
            var daily: [String: Int] = [:]
            var watchDaily: [String: Int] = [:]
            for day in window {
                daily[String(day)] = try await kv.hllCount(dauKeys(group, appPlatforms, days: day...day))
                watchDaily[String(day)] = try await kv.hllCount(dauKeys(group, watchPlatforms, days: day...day))
            }
            activeUsers[label] = ActiveUsers(
                total: try await counts(group, appPlatforms),
                byPlatform: byPlatform,
                daily: daily,
                watchDaily: watchDaily
            )

            func uniqueKeys(_ events: [String]) -> [String] {
                window.flatMap { day in
                    events.flatMap { event in group.map { TelemetryKeys.unique(event, channel: $0, day: day) } }
                }
            }
            var perEvent: [String: Int] = [:]
            for event in uniqueEvents {
                perEvent[event] = try await kv.hllCount(uniqueKeys([event]))
            }
            // Union, so a trialer who later converts counts once.
            perEvent["client.purchase_or_trial"] = try await kv.hllCount(
                uniqueKeys(["client.purchase_completed", "client.trial_started"])
            )
            // Top of the activation funnel: installs whose install day is in the window.
            let cohortKeys: [String] = window.flatMap { day in
                group.map { TelemetryKeys.cohort(channel: $0, installDay: day) }
            }
            perEvent["cohort.installs"] = try await kv.hllCount(cohortKeys)
            uniqueInstalls[label] = perEvent
            retention[label] = try await retentionWeeks(kv: kv, channels: group, weeks: retentionWeekCount, today: today)
            featureReach[label] = try await featureReachCounts(kv: kv, channels: group, today: today)
            // Builds that send `seg` always tag a channel, so `unknown` has none.
            let segmentChannels = group.filter { $0 != "unknown" }
            guard !segmentChannels.isEmpty else { continue }
            segmentRetention[label] = try await segmentRetentionWeeks(
                kv: kv, channels: segmentChannels, weeks: retentionWeekCount, today: today
            )
            segmentActivity[label] = try await segmentActivityCounts(
                kv: kv, channels: segmentChannels, window: window, today: today
            )
        }

        var rateLimitOffenders: [String: [RateLimitOffenders.Offender]] = [:]
        for day in window {
            let top = await RateLimitOffenders.top(day: day, limit: 20, redis: req.redis)
            if !top.isEmpty { rateLimitOffenders[String(day)] = top }
        }

        return TelemetryResponse(
            counters: counters,
            channels: channels,
            dimensions: dimensions,
            activeUsers: activeUsers,
            uniqueInstalls: uniqueInstalls,
            retention: retention,
            segmentRetention: segmentRetention,
            segmentActivity: segmentActivity,
            segments: TeamSegment.allowed,
            activationFunnel: ClientTelemetryEvent.activationFunnel,
            rateLimitOffenders: rateLimitOffenders,
            featureReach: featureReach,
            reachFeatures: ClientTelemetryEvent.reachFeatures,
            windowDays: windowDays,
            today: today
        )
    }

    /// Per-feature 7/30-day reach for `channels` (unioned): two PFCOUNTs per
    /// feature over its `client.feature_opened.<feature>` HLLs.
    func featureReachCounts(kv: KeyValueStore, channels: [String], today: Int) async throws -> [String: FeatureReach] {
        func keys(_ feature: String, days: Int) -> [String] {
            let event = ClientTelemetryEvent.reachEvent(feature)
            var result: [String] = []
            for day in (today - days + 1)...today {
                for channel in channels {
                    result.append(TelemetryKeys.unique(event, channel: channel, day: day))
                }
            }
            return result
        }
        var reach: [String: FeatureReach] = [:]
        for feature in ClientTelemetryEvent.reachFeatures {
            let week = try await kv.hllCount(keys(feature, days: 7))
            let month = try await kv.hllCount(keys(feature, days: 30))
            reach[feature] = FeatureReach(d7: week, d30: month)
        }
        return reach
    }

    /// The `weeks` most recent install weeks for `channels` (unioned), newest
    /// first. Five PFCOUNTs per week, each over at most 7 × channels keys.
    /// `segment` reads the `TeamSegment` split of the same table instead.
    func retentionWeeks(
        kv: KeyValueStore, channels: [String], weeks: Int, today: Int, segment: String? = nil
    ) async throws -> [RetentionWeek] {
        let thisWeek = RetentionCohorts.weekStart(today)
        var rows: [RetentionWeek] = []
        for index in 0..<weeks {
            let start = thisWeek - 7 * index
            let days = Array(start...(start + 6))
            let installs = try await kv.hllCount(Self.cohortKeys(channels: channels, days: days, segment: segment))
            var retained: [String: Int] = [:]
            var complete: [String: Bool] = [:]
            for age in RetentionCohorts.ages {
                // Skip marks no install day in this week has reached yet.
                guard start + age <= today else { continue }
                var keys: [String] = []
                for day in days {
                    for channel in channels {
                        if let segment {
                            keys.append(TelemetryKeys.retention(channel: channel, segment: segment, installDay: day, age: age))
                        } else {
                            keys.append(TelemetryKeys.retention(channel: channel, installDay: day, age: age))
                        }
                    }
                }
                let mark = "d\(age)"
                retained[mark] = try await kv.hllCount(keys)
                complete[mark] = start + 6 + age < today
            }
            rows.append(RetentionWeek(weekStart: start, installs: installs, retained: retained, complete: complete))
        }
        return rows
    }

    static func cohortKeys(channels: [String], days: [Int], segment: String?) -> [String] {
        var keys: [String] = []
        for day in days {
            for channel in channels {
                if let segment {
                    keys.append(TelemetryKeys.cohort(channel: channel, segment: segment, installDay: day))
                } else {
                    keys.append(TelemetryKeys.cohort(channel: channel, installDay: day))
                }
            }
        }
        return keys
    }

    /// `retentionWeeks` once per `TeamSegment`, zipped by week, plus the union
    /// and overlap of the segment cohorts (one more PFCOUNT per week).
    func segmentRetentionWeeks(kv: KeyValueStore, channels: [String], weeks: Int, today: Int) async throws -> [SegmentRetentionWeek] {
        var perSegment: [String: [RetentionWeek]] = [:]
        for segment in TeamSegment.allowed {
            perSegment[segment] = try await retentionWeeks(
                kv: kv, channels: channels, weeks: weeks, today: today, segment: segment
            )
        }
        let thisWeek = RetentionCohorts.weekStart(today)
        var rows: [SegmentRetentionWeek] = []
        for index in 0..<weeks {
            let start = thisWeek - 7 * index
            let days = Array(start...(start + 6))
            var segments: [String: RetentionWeek] = [:]
            var unionKeys: [String] = []
            var sum = 0
            for segment in TeamSegment.allowed {
                guard let row = perSegment[segment]?[index] else { continue }
                segments[segment] = row
                sum += row.installs
                unionKeys += Self.cohortKeys(channels: channels, days: days, segment: segment)
            }
            let union = try await kv.hllCount(unionKeys)
            rows.append(SegmentRetentionWeek(weekStart: start, segments: segments, segmented: union, both: max(sum - union, 0)))
        }
        return rows
    }

    /// Per-segment DAU over `window` plus 7/28-day installs and install-days,
    /// both over complete days only (today is partial).
    func segmentActivityCounts(
        kv: KeyValueStore, channels: [String], window: ClosedRange<Int>, today: Int
    ) async throws -> [String: SegmentActivity] {
        func keys(_ segment: String, _ days: ClosedRange<Int>) -> [String] {
            var result: [String] = []
            for day in days {
                for channel in channels {
                    result.append(TelemetryKeys.segmentDAU(channel: channel, segment: segment, day: day))
                }
            }
            return result
        }
        let oldest = min(window.lowerBound, today - 28)
        var activity: [String: SegmentActivity] = [:]
        for segment in TeamSegment.allowed {
            var perDay: [Int: Int] = [:]
            for day in oldest...today {
                perDay[day] = try await kv.hllCount(keys(segment, day...day))
            }
            func activeDays(_ length: Int) async throws -> ActiveDays {
                let days = (today - length)...(today - 1)
                var total = 0
                for day in days { total += perDay[day] ?? 0 }
                return ActiveDays(installs: try await kv.hllCount(keys(segment, days)), activeDays: total)
            }
            var daily: [String: Int] = [:]
            for day in window { daily[String(day)] = perDay[day] ?? 0 }
            activity[segment] = SegmentActivity(
                daily: daily,
                week: try await activeDays(7),
                month: try await activeDays(28)
            )
        }
        return activity
    }
}
