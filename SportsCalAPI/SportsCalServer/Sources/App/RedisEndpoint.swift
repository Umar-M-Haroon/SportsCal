//
//  File.swift
//  
//
//  Created by Umar Haroon on 3/16/23.
//

import Foundation
import Redis
enum RedisEndpoint {
    
    case eventState(String)//"EventState-\(event.id)"
    case teams
    case espn(ESPN)
    case sportsDB(SportsDB)
    case pushToStart(String) // "PushToStart-{token}"
    case pushToStartEvents(String) // "PushToStartEvents-{token}"
    case sentPushToStart(String, String) // "SentPushToStart-{token}-{eventID}"
    case pushToStartByInstall(String) // "PushToStartByInstall-{installID}"
    case pushToStartTokenIndex(String) // "PushToStartTokenIndex-{token}" → installID
    case eventStateClaim(String, String) // "EventStateClaim-{eventID}-{stateHash}"
    case jobLock(String) // "JobLock-{name}"
    case clutchAlert(String) // "ClutchAlert-{eventID}-{token}-{momentKey}"
    case clutchAlertCount(String) // "ClutchAlertCount-{eventID}-{token}"
    /// SET of live-activity registration keys (`APNS-{token}`), so APNSJob iterates an
    /// index instead of SCANning the keyspace every minute. The debug variant indexes the
    /// sandbox keyspace (`debug-APNS-{token}`). Deliberately not `APNS-…`-prefixed so the
    /// `APNS-*` SCAN fallback never matches the index itself.
    case apnsRegistrationIndex
    /// Marker (with TTL) pacing the SCAN reconcile that backfills `apnsRegistrationIndex`.
    case apnsRegistrationIndexReconciled
    enum SportsDB {
        case latestLiveInfo
        case latestFullLiveInfo
        case teams
        public var value: RedisKey {
            switch self {
            case .latestFullLiveInfo:
                return "Latest Full Live Info (TSDB)"
            case .latestLiveInfo:
                return "Latest Live Info (TSDB)"
            case .teams:
                return "TSDB Teams"
            }
        }
        public var debugValue: RedisKey {
            switch self {
            case .latestFullLiveInfo:
                return "debug-Latest Full Live Info (TSDB)"
            case .latestLiveInfo:
                return "debug-Latest Live Info (TSDB)"
            case .teams:
                return "debug-TSDB Teams"
            }
        }
        public func getValue(isDebug: Bool = false) -> RedisKey {
            if isDebug {
                return debugValue
            }
            return value
        }
    }
    enum ESPN {
        case latestLiveInfo
        case latestFullLiveInfo
        case allSoccerScoreboards
        case latestSoccerScoreboards
        case allTennisScoreboards
        case latestTennisScoreboards
        case latestSchedule
        case scheduleLastUpdate
        case teams
        case f1Standings
        case f1Circuits
        case f1CircuitImages
        case f1RaceTiming
        /// Jolpica classifications by race day ([F1RoundResults]).
        case f1RoundResults
        /// Race distance in laps by ESPN event id.
        case f1RaceLaps
        case f1EnrichmentLastUpdate
        case golfEnrichment
        case golfEnrichmentLastUpdate
        case worldCupEnrichment
        case worldCupBracket
        case worldCupScorers
        case worldCupSquads
        case worldCupEnrichmentLastUpdate
        case injuries
        case injuriesLastUpdate
        case injuryFeed
        case postseasonWindow
        case postseasonWindowLastUpdate
        case espnScheduleWindow           // "ESPN Schedule Window" — [Leagues: Scoreboard] for today + tomorrow
        case espnScheduleWindowLastUpdate // "ESPN Schedule Window Last Update"
        case tennisSchedule               // structured ESPN tennis season (tournament + round), parsed LiveEvent
        case tennisScheduleLastUpdate     // staleness marker for the heavy tennis season fetch
        case cricketSchedule              // [Game] from the last ESPN cricket score-panel sweep (ESPNCricketJob)
        case cricketScheduleLastUpdate    // staleness marker for the cricket sweep
        case playByPlay(String) // "PBP-{eventID}" — per-game ESPN play-by-play cache
        case espnEventMap       // "ESPN-Event-Map" — LEGACY JSON blob; migrated into `espnEventMapHash`
        case espnEventMapHash   // "ESPN-Event-Map-Hash" — Redis hash: TSDB eventID → ESPNEventMapping JSON
        case eventAliases(String) // "ESPN-Event-Aliases-{espnEventID}" — other IDs the live game goes by (see EventAliasStore)
        case playByPlayMiss(String) // "PBPMiss-{eventID}" — short negative cache for on-demand /plays misses
        case livePlayers(String) // "LivePlayers-{espnEventID}" — server-only LivePlayerFeed (play athletes + live stat lines)
        case espnIDMap          // "ESPN-ID-Map" — ESPN team ID → TheSportsDB team ID
        case scheduleVersion    // "Schedule Version" — bumped on every `latestSchedule` write (see ScheduleStore)
        case scheduleCalendarVersions // "Schedule Calendar Versions" — per-sport ETag versions of `latestSchedule`
        public var value: RedisKey {
            switch self {
            case .latestLiveInfo:
                return "Latest Full Live Info"
            case .latestFullLiveInfo:
                return "Latest Detailed Full Live Info"
            case .allSoccerScoreboards:
                return "All Soccer Scoreboards"
            case .latestSoccerScoreboards:
                return "Latest Soccer Scoreboards"
            case .allTennisScoreboards:
                return "All Tennis Scoreboards"
            case .latestTennisScoreboards:
                return "Latest Tennis Scoreboards"
            case .latestSchedule:
                return "Latest Schedule"
            case .scheduleLastUpdate:
                return "Schedule Last Update"
            case .teams:
                return "ESPN Teams"
            case .f1Standings:
                return "F1 Standings"
            case .f1Circuits:
                return "F1 Circuits"
            case .f1CircuitImages:
                return "F1 Circuit Images"
            case .f1RaceTiming:
                return "F1 Race Timing"
            case .f1RoundResults:
                return "F1 Round Results"
            case .f1RaceLaps:
                return "F1 Race Laps"
            case .f1EnrichmentLastUpdate:
                return "F1 Enrichment Last Update"
            case .golfEnrichment:
                return "Golf Enrichment"
            case .golfEnrichmentLastUpdate:
                return "Golf Enrichment Last Update"
            case .worldCupEnrichment:
                return "World Cup Enrichment"
            case .worldCupBracket:
                return "World Cup Bracket"
            case .worldCupScorers:
                return "World Cup Scorers"
            case .worldCupSquads:
                return "World Cup Squads"
            case .worldCupEnrichmentLastUpdate:
                return "World Cup Enrichment Last Update"
            case .injuries:
                return "Injuries"
            case .injuriesLastUpdate:
                return "Injuries Last Update"
            case .injuryFeed:
                return "Injury Feed"
            case .postseasonWindow:
                return "Postseason Window"
            case .postseasonWindowLastUpdate:
                return "Postseason Window Last Update"
            case .espnScheduleWindow:
                return "ESPN Schedule Window"
            case .espnScheduleWindowLastUpdate:
                return "ESPN Schedule Window Last Update"
            case .tennisSchedule:
                return "Tennis Schedule"
            case .tennisScheduleLastUpdate:
                return "Tennis Schedule Last Update"
            case .cricketSchedule:
                return "Cricket Schedule"
            case .cricketScheduleLastUpdate:
                return "Cricket Schedule Last Update"
            case .playByPlay(let eventID):
                return RedisKey("PBP-\(eventID)")
            case .espnEventMap:
                return "ESPN-Event-Map"
            case .espnEventMapHash:
                return "ESPN-Event-Map-Hash"
            case .eventAliases(let eventID):
                return RedisKey("ESPN-Event-Aliases-\(eventID)")
            case .playByPlayMiss(let eventID):
                return RedisKey("PBPMiss-\(eventID)")
            case .livePlayers(let eventID):
                return RedisKey("LivePlayers-\(eventID)")
            case .espnIDMap:
                return "ESPN-ID-Map"
            case .scheduleVersion:
                return "Schedule Version"
            case .scheduleCalendarVersions:
                return "Schedule Calendar Versions"
            }
        }
        public var debugValue: RedisKey {
            switch self {
            case .latestLiveInfo:
                return "debug-Latest Full Live Info"
            case .latestFullLiveInfo:
                return "debug-Latest Detailed Full Live Info"
            case .allSoccerScoreboards:
                return "debug-All Soccer Scoreboards"
            case .latestSoccerScoreboards:
                return "debug-Latest Soccer Scoreboards"
            case .allTennisScoreboards:
                return "debug-All Tennis Scoreboards"
            case .latestTennisScoreboards:
                return "debug-Latest Tennis Scoreboards"
            case .latestSchedule:
                return "debug-Latest Schedule"
            case .scheduleLastUpdate:
                return "debug-Schedule Last Update"
            case .teams:
                return "debug-ESPN Teams"
            case .f1Standings:
                return "debug-F1 Standings"
            case .f1Circuits:
                return "debug-F1 Circuits"
            case .f1CircuitImages:
                return "debug-F1 Circuit Images"
            case .f1RaceTiming:
                return "debug-F1 Race Timing"
            case .f1RoundResults:
                return "debug-F1 Round Results"
            case .f1RaceLaps:
                return "debug-F1 Race Laps"
            case .f1EnrichmentLastUpdate:
                return "debug-F1 Enrichment Last Update"
            case .golfEnrichment:
                return "debug-Golf Enrichment"
            case .golfEnrichmentLastUpdate:
                return "debug-Golf Enrichment Last Update"
            case .worldCupEnrichment:
                return "debug-World Cup Enrichment"
            case .worldCupBracket:
                return "debug-World Cup Bracket"
            case .worldCupScorers:
                return "debug-World Cup Scorers"
            case .worldCupSquads:
                return "debug-World Cup Squads"
            case .worldCupEnrichmentLastUpdate:
                return "debug-World Cup Enrichment Last Update"
            case .injuries:
                return "debug-Injuries"
            case .injuriesLastUpdate:
                return "debug-Injuries Last Update"
            case .injuryFeed:
                return "debug-Injury Feed"
            case .postseasonWindow:
                return "debug-Postseason Window"
            case .postseasonWindowLastUpdate:
                return "debug-Postseason Window Last Update"
            case .espnScheduleWindow:
                return "debug-ESPN Schedule Window"
            case .espnScheduleWindowLastUpdate:
                return "debug-ESPN Schedule Window Last Update"
            case .tennisSchedule:
                return "debug-Tennis Schedule"
            case .tennisScheduleLastUpdate:
                return "debug-Tennis Schedule Last Update"
            case .cricketSchedule:
                return "debug-Cricket Schedule"
            case .cricketScheduleLastUpdate:
                return "debug-Cricket Schedule Last Update"
            case .playByPlay(let eventID):
                return RedisKey("debug-PBP-\(eventID)")
            case .espnEventMap:
                return "debug-ESPN-Event-Map"
            case .espnEventMapHash:
                return "debug-ESPN-Event-Map-Hash"
            case .eventAliases(let eventID):
                return RedisKey("debug-ESPN-Event-Aliases-\(eventID)")
            case .playByPlayMiss(let eventID):
                return RedisKey("debug-PBPMiss-\(eventID)")
            case .livePlayers(let eventID):
                return RedisKey("debug-LivePlayers-\(eventID)")
            case .espnIDMap:
                return "debug-ESPN-ID-Map"
            case .scheduleVersion:
                return "debug-Schedule Version"
            case .scheduleCalendarVersions:
                return "debug-Schedule Calendar Versions"
            }
        }
        public func getValue(isDebug: Bool = false) -> RedisKey {
            if isDebug {
                return debugValue
            }
            return value
        }
    }
    public var value: RedisKey {
        switch self {
        case .eventState(let string):
            return "EventState-\(string)"
        case .teams:
            return "Teams"
        case .espn(let endpoint):
            return endpoint.value
        case .sportsDB(let endpoint):
            return endpoint.value
        case .pushToStart(let token):
            return "PushToStart-\(token)"
        case .pushToStartEvents(let token):
            return "PushToStartEvents-\(token)"
        case .sentPushToStart(let token, let eventID):
            return "SentPushToStart-\(token)-\(eventID)"
        case .pushToStartByInstall(let installID):
            return "PushToStartByInstall-\(installID)"
        case .pushToStartTokenIndex(let token):
            return "PushToStartTokenIndex-\(token)"
        case .eventStateClaim(let eventID, let hash):
            return "EventStateClaim-\(eventID)-\(hash)"
        case .jobLock(let name):
            return "JobLock-\(name)"
        case .clutchAlert(let key):
            return "ClutchAlert-\(key)"
        case .clutchAlertCount(let key):
            return "ClutchAlertCount-\(key)"
        case .apnsRegistrationIndex:
            return "APNSRegistrationIndex"
        case .apnsRegistrationIndexReconciled:
            return "APNSRegistrationIndexReconciled"
        }
    }
    public var debugValue: RedisKey {
        switch self {
        case .eventState(let string):
            return "debug-EventState-\(string)"
        case .teams:
            return "debug-Teams"
        case .espn(let endpoint):
            return "debug-\(endpoint.value)"
        case .sportsDB(let endpoint):
            return "debug-\(endpoint.value)"
        case .pushToStart(let token):
            return "debug-PushToStart-\(token)"
        case .pushToStartEvents(let token):
            return "debug-PushToStartEvents-\(token)"
        case .sentPushToStart(let token, let eventID):
            return "debug-SentPushToStart-\(token)-\(eventID)"
        case .pushToStartByInstall(let installID):
            return "debug-PushToStartByInstall-\(installID)"
        case .pushToStartTokenIndex(let token):
            return "debug-PushToStartTokenIndex-\(token)"
        case .eventStateClaim(let eventID, let hash):
            return "debug-EventStateClaim-\(eventID)-\(hash)"
        case .jobLock(let name):
            return "debug-JobLock-\(name)"
        case .clutchAlert(let key):
            return "debug-ClutchAlert-\(key)"
        case .clutchAlertCount(let key):
            return "debug-ClutchAlertCount-\(key)"
        case .apnsRegistrationIndex:
            return "debug-APNSRegistrationIndex"
        case .apnsRegistrationIndexReconciled:
            return "debug-APNSRegistrationIndexReconciled"
        }
    }
    public func getValue(isDebug: Bool = false) -> RedisKey {
        if isDebug {
            return debugValue
        }
        return value
    }
}
