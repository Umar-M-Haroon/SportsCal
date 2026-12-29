//
//  LiveBasketball.swift
//
//
//  Created by Umar Haroon on 10/21/22.
//

import Foundation
// MARK: - LiveEvent
public struct LiveEvent: Codable, Equatable, Hashable {
    public init(events: [Game]) {
        self.events = events
    }

    /// Combines two optional LiveEvents, concatenating their events arrays
    public static func merging(_ lhs: LiveEvent?, _ rhs: LiveEvent?) -> LiveEvent? {
        switch (lhs, rhs) {
        case (.some(let l), .some(let r)):
            return LiveEvent(events: l.events + r.events)
        case (.some(let l), .none):
            return l
        case (.none, .some(let r)):
            return r
        case (.none, .none):
            return nil
        }
    }

    /// Players kept on a golf board built for the schedule and the live feed. The
    /// tournament page asks `/golf/tournament` for the whole field (`golfFieldLimit: nil`).
    public static let golfFieldLimit = 30

    /// `raceLaps`: F1 race distance in laps by ESPN event id (from its circuit), so a
    /// live race reads "Lap 23/57"; ESPN's scoreboard only carries the lap count so far.
    public init?(events: Scoreboard, league: Leagues, constructorMap: [String: String] = [:], timingMap: [String: [String: String]] = [:], raceLaps: [String: Int] = [:], golfFieldLimit: Int? = LiveEvent.golfFieldLimit) {
        guard let slug = events.leagues.first?.slug,
              let league = Leagues(slug: slug) else { return nil }
        let sportType = SportType(league: league)
        let leagueID = "\(league.rawValue)"

        self.events = events.events.flatMap({ event -> [Game] in
            // 1) Team sports: competitions → competitors with homeAway + team
            if let competition = event.competitions?.first,
               let home = competition.competitors?.first(where: { $0.homeAway == "home" }),
               let away = competition.competitors?.first(where: { $0.homeAway == "away" }),
               let homeTeam = home.team,
               let awayTeam = away.team {
                let hLinescores = home.linescores?.compactMap { $0.value }
                let aLinescores = away.linescores?.compactMap { $0.value }

                let hLeaders = home.leaders?.compactMap { leader -> GameLeader? in
                    guard let top = leader.leaders.first,
                          let name = top.athlete?.displayName ?? top.athlete?.shortName else { return nil }
                    return GameLeader(category: leader.name, categoryDisplay: leader.displayName,
                                      playerName: name, displayValue: top.displayValue, headshot: top.athlete?.headshot)
                }
                let aLeaders = away.leaders?.compactMap { leader -> GameLeader? in
                    guard let top = leader.leaders.first,
                          let name = top.athlete?.displayName ?? top.athlete?.shortName else { return nil }
                    return GameLeader(category: leader.name, categoryDisplay: leader.displayName,
                                      playerName: name, displayValue: top.displayValue, headshot: top.athlete?.headshot)
                }

                // Playoff detection: season.type == 3 is ESPN's authoritative postseason flag.
                // Fall back to series presence, and to event/notes text matching, so playoff
                // context still populates when any one signal is missing.
                let playoffEligibleTeamLeagues: Set<Leagues> = [.nba, .wnba, .nhl, .mlb, .nfl, .ncaaMBBTournament]
                let namedAsPostseason: Bool = {
                    let short = event.shortName ?? ""
                    let nameHaystack = (event.name + " " + short).lowercased()
                    let noteHaystack = (competition.notes ?? [])
                        .compactMap { ($0.headline ?? "") + " " + ($0.text ?? "") }
                        .joined(separator: " ")
                        .lowercased()
                    let haystack = nameHaystack + " " + noteHaystack
                    let markers = [
                        "playoff", "postseason", "wild card", "wild-card", "divisional",
                        "conference final", "conference semifinal", "conference quarterfinal",
                        "nba finals", "wnba finals", "stanley cup", "world series", "alcs", "nlcs",
                        "division series", "championship series", "super bowl"
                    ]
                    return markers.contains(where: { haystack.contains($0) })
                }()
                let isPlayoff = (event.season?.type == 3)
                    || (competition.series != nil && playoffEligibleTeamLeagues.contains(league))
                    || (namedAsPostseason && playoffEligibleTeamLeagues.contains(league))

                // `curatedRank.current` is a real bracket seed (1–16) for NCAA tournament
                // competitors, and the AP Top 25 rank for college football. For pro-league
                // games ESPN returns 99 as an "unranked" sentinel, which would surface as
                // "(99)". Pro-league playoff seeds live on the standings endpoint and need
                // separate wiring — leave seeds nil here for now.
                let ranksCompetitors = league == .ncaaMBBTournament || league == .ncaaf
                let homeSeed = ranksCompetitors ? home.curatedRank?.current.flatMap(Game.sanitizedSeed) : nil
                let awaySeed = ranksCompetitors ? away.curatedRank?.current.flatMap(Game.sanitizedSeed) : nil
                let homeColor = homeTeam.color
                let awayColor = awayTeam.color
                let homeRec = home.records?.first(where: { $0.type == "total" })?.summary
                let awayRec = away.records?.first(where: { $0.type == "total" })?.summary

                // ESPN overloads SeriesCompetitor.aggregateScore: series wins for NBA/NHL/MLB
                // versus aggregate goals for soccer knockout rounds. Keep the soccer string rendering,
                // use the integer wins rendering for the playoff context. WNBA playoff rounds
                // are series too, so they read "Leads 2-1", not "Agg: 2-1".
                let winsFormatLeagues: Set<Leagues> = [.nba, .wnba, .nhl, .mlb]

                // Soccer aggregate rendering (unchanged behaviour for UCL etc.)
                var aggregateScore: String?
                if !winsFormatLeagues.contains(league),
                   let seriesCompetitors = competition.series?.competitors,
                   seriesCompetitors.count == 2 {
                    let homeAgg = seriesCompetitors.first(where: { $0.id == homeTeam.id })?.aggregateScore
                    let awayAgg = seriesCompetitors.first(where: { $0.id == awayTeam.id })?.aggregateScore
                    if let h = homeAgg, let a = awayAgg {
                        aggregateScore = "Agg: \(Int(a))-\(Int(h))"
                    }
                }

                var playoff: PlayoffContext? = nil
                if isPlayoff {
                    // ESPN populates `competitors[].wins` for NBA/NHL/MLB playoff series.
                    // `aggregateScore` is a different field used by soccer knockouts.
                    var homeWins: Int? = nil
                    var awayWins: Int? = nil
                    if winsFormatLeagues.contains(league),
                       let sc = competition.series?.competitors, sc.count == 2 {
                        homeWins = sc.first(where: { $0.id == homeTeam.id })?.wins
                        awayWins = sc.first(where: { $0.id == awayTeam.id })?.wins
                    }
                    // Prefer ESPN's own "Game N" labeling (notes headline, status detail).
                    // Avoid wins-sum inference — it lags the scoreboard by a cycle.
                    let gameNumberTextSources: [String?] = (competition.notes ?? [])
                        .flatMap { [$0.headline, $0.text] }
                        + [
                            event.shortName, event.name,
                            event.status?.type.detail, event.status?.type.shortDetail,
                            competition.status?.type.detail, competition.status?.type.shortDetail
                        ]
                    let gameNumber: Int? = winsFormatLeagues.contains(league)
                        ? gameNumberTextSources.lazy.compactMap { Self.parseGameNumber(from: $0) }.first
                        : nil

                    // Round label preference: notes headline (e.g. "East 1st Round - Game 2")
                    // beats series.title which is usually just "Playoff Series". Strip any
                    // trailing "- Game N" so it doesn't duplicate the game number display.
                    let rawSeriesTitle = competition.notes?.first(where: { $0.headline?.isEmpty == false })?.headline
                        ?? competition.series?.title
                        ?? competition.notes?.first(where: { $0.text?.isEmpty == false })?.text
                        ?? event.shortName
                        ?? event.name
                    let seriesTitle = Self.stripGameSuffix(from: rawSeriesTitle)

                    playoff = PlayoffContext(
                        seriesTitle: seriesTitle,
                        gameNumber: gameNumber,
                        bestOf: competition.series?.totalCompetitions,
                        homeWins: homeWins,
                        awayWins: awayWins,
                        seriesCompleted: competition.series?.completed,
                        isNeutralSite: competition.neutralSite
                    )
                }

                // ESPN's shortDetail for pre-game is a hardcoded "M/d - h:mm a TZ" in
                // Eastern Time — useless on-device since we format standardDate locally.
                let eventState = event.status?.type.state
                let progressDetail = eventState == "pre" ? nil : event.status?.type.shortDetail
                return [Game(
                    idLiveScore: event.id, idEvent: event.id, strSport: sportType.rawValue,
                    idLeague: leagueID, idHomeTeam: league.teamID(espnID: homeTeam.id), idAwayTeam: league.teamID(espnID: awayTeam.id),
                    strHomeTeam: homeTeam.displayName, strAwayTeam: awayTeam.displayName,
                    strHomeTeamBadge: homeTeam.logo, strAwayTeamBadge: awayTeam.logo,
                    intHomeScore: home.score, intAwayScore: away.score,
                    strStatus: eventState, strProgress: progressDetail,
                    strTimestamp: event.date,
                    lastPlay: competition.situation?.lastPlay?.text,
                    homeLinescores: hLinescores?.isEmpty == true ? nil : hLinescores,
                    awayLinescores: aLinescores?.isEmpty == true ? nil : aLinescores,
                    homeLeaders: hLeaders?.isEmpty == true ? nil : hLeaders,
                    awayLeaders: aLeaders?.isEmpty == true ? nil : aLeaders,
                    isCompleted: event.status?.type.completed, isoDate: nil,
                    homeTeamColor: homeColor, awayTeamColor: awayColor,
                    homeRecord: homeRec, awayRecord: awayRec,
                    legDisplay: competition.leg?.displayValue,
                    aggregateScore: aggregateScore,
                    homeSeed: homeSeed,
                    awaySeed: awaySeed,
                    homeConference: league == .ncaaf ? homeTeam.conferenceId.flatMap(CollegeConference.init(espnID:))?.rawValue : nil,
                    awayConference: league == .ncaaf ? awayTeam.conferenceId.flatMap(CollegeConference.init(espnID:))?.rawValue : nil,
                    // Safety net: tennis matches normally arrive via the groupings path (#2)
                    // which sets the tournament from `event.name`. If a tennis match ever comes
                    // through this standard path (flat `event.competitions`), keep it tagged so
                    // it doesn't collapse into the `strLeague` ("ATP Tour"/"WTA Tour") bucket.
                    tournamentName: league.isTennis ? event.name : nil,
                    playoff: playoff,
                    lastPlayScoreboardID: competition.situation?.lastPlay?.id,
                    season: league.hasSeasonPhases ? event.season?.year.flatMap(league.seasonLabel(espnYear:)) : nil,
                    seasonPhase: league.hasSeasonPhases
                        ? (event.season?.type.flatMap(SeasonPhase.init(espnSeasonType:)) ?? (isPlayoff ? .postseason : nil))
                        : nil,
                    // Football's regular-season week, in TheSportsDB's `intRound` slot so
                    // ESPN-built rows group by week like the TheSportsDB schedule does.
                    sportsDBRound: league.isFootball && event.season?.type == 2 ? event.week?.number : nil,
                    situation: GameSituation(
                        espn: competition.situation,
                        status: competition.status ?? event.status,
                        sport: sportType,
                        homeTeamID: homeTeam.id,
                        awayTeamID: awayTeam.id
                    ),
                    scoreboardExtras: ScoreboardExtras(
                        competition: competition,
                        status: competition.status ?? event.status,
                        home: home, away: away,
                        homeTeamID: homeTeam.id,
                        sport: sportType
                    ),
                    homeAbbreviation: league.shipsTeamAbbreviations ? homeTeam.abbreviation : nil,
                    awayAbbreviation: league.shipsTeamAbbreviations ? awayTeam.abbreviation : nil,
                    timeTBD: competition.timeValid == false && eventState == "pre"
                )]
            }

            // 2) Tennis: matches nested under groupings → competitions → competitors with athlete
            if let groupings = event.groupings ?? (league.isTennis ? [] : nil) {
                let matches = groupings.flatMap { grouping -> [Game] in
                    // The tour comes from the draw, never from the board this was fetched
                    // on. ESPN serves a combined slam's entire draw — men's and women's —
                    // on both the `atp` and the `wta` scoreboard, so trusting the board
                    // filed every US Open women's match under ATP and, because both boards
                    // were then concatenated, emitted every match twice.
                    let draw = TennisDraw(slug: grouping.grouping?.slug)
                    let drawLeagueID = draw.map { "\($0.idLeague.rawValue)" } ?? leagueID
                    return (grouping.competitions ?? []).compactMap { competition -> Game? in
                        guard let home = competition.competitors?.first(where: { $0.homeAway == "home" }),
                              let away = competition.competitors?.first(where: { $0.homeAway == "away" })
                        else { return nil }
                        // Doubles pairs carry their names on `roster`, not athlete/team.
                        func participantName(_ competitor: Competitor) -> String {
                            competitor.athlete?.displayName
                                ?? competitor.roster?.shortDisplayName
                                ?? competitor.roster?.displayName
                                ?? competitor.team?.displayName
                                ?? "TBD"
                        }
                        let homeName = participantName(home)
                        let awayName = participantName(away)
                        // ESPN pre-creates the whole draw as literal "TBD vs TBD" slots
                        // (placeholder athlete ids -3/-4). A match with no participants
                        // is pure scaffolding — drop it; it reappears once the draw
                        // fills in. One-sided TBDs (opponent pending) stay.
                        if homeName == "TBD", awayName == "TBD" { return nil }
                        let hLinescores = home.linescores?.compactMap { $0.value }
                        let aLinescores = away.linescores?.compactMap { $0.value }
                        let tennisState = competition.status?.type.state ?? event.status?.type.state
                        let tennisProgress = tennisState == "pre"
                            ? nil
                            : (competition.status?.type.shortDetail ?? event.status?.type.shortDetail)
                        return Game(
                            idLiveScore: competition.id, idEvent: competition.id, strSport: sportType.rawValue,
                            idLeague: drawLeagueID, idHomeTeam: home.id, idAwayTeam: away.id,
                            strHomeTeam: homeName, strAwayTeam: awayName,
                            strHomeTeamBadge: home.athlete?.headshot, strAwayTeamBadge: away.athlete?.headshot,
                            intHomeScore: home.score, intAwayScore: away.score,
                            strStatus: tennisState,
                            strProgress: tennisProgress,
                            strTimestamp: competition.date,
                            homeLinescores: hLinescores?.isEmpty == true ? nil : hLinescores,
                            awayLinescores: aLinescores?.isEmpty == true ? nil : aLinescores,
                            isCompleted: competition.status?.type.completed ?? event.status?.type.completed, isoDate: nil,
                            tournamentName: event.name,
                            round: competition.round?.displayName,
                            drawSlug: grouping.grouping?.slug,
                            // ESPN's winner is the only reliable one for a retirement
                            // or walkover, where the sets don't say who went through.
                            scoreboardExtras: Self.tennisExtras(competition: competition, home: home, away: away)
                        )
                    }
                }
                if !matches.isEmpty || !league.isTennis { return matches }
                // No draw published yet — every slot was TBD vs TBD, or there are no groupings.
                // Keep the tournament as one entry (no team ids, so `isTennisMatch` is false) so
                // Browse can list it under Coming Up; real matches replace it once the draw fills.
                let name = event.name
                return [Game(
                    idLiveScore: event.id, idEvent: event.id, strSport: sportType.rawValue,
                    idLeague: leagueID,
                    strHomeTeam: name, strAwayTeam: "TBD",
                    strStatus: event.status?.type.state,
                    strTimestamp: event.date,
                    isCompleted: event.status?.type.completed, isoDate: nil,
                    tournamentName: name,
                    endDate: event.endDate
                )]
            }

            // 3) Racing: create ONE game per event (Grand Prix weekend) with all sessions
            if league.isRacing, let competitions = event.competitions, !competitions.isEmpty {
                // Build EventSession array from all competitions
                let eventSessions: [EventSession] = competitions.map { competition in
                    let sessionType = competition.type?.abbreviation ?? ""
                    // ESPN sends sprint weekends as bare "SS"/"SR" codes; the shared
                    // session table names them (and every other code) properly.
                    let sessionName = sessionType.isEmpty
                        ? "Session"
                        : EventSession(sessionType: sessionType, sessionName: sessionType).displayName
                    let competitionTiming = timingMap[competition.id]
                    let sessionLeaderboard: [LeaderboardEntry] = (competition.competitors ?? []).map { competitor in
                        let name = competitor.athlete?.displayName ?? "TBD"
                        let score = competitor.score ?? "P\(competitor.order ?? 0)"
                        let constructorName = constructorMap[competitor.id] ?? competitor.team?.displayName ?? ""
                        // Gap priority: timing map (core API) → scoreboard statistics → scoreboard score
                        var gap = competitionTiming?[competitor.id] ?? ""
                        if gap.isEmpty, let stats = competitor.statistics {
                            // ESPN scoreboard includes gap stats on competitors during live/completed races
                            for stat in stats {
                                let name = stat.name.lowercased()
                                if (name.contains("behind") || name.contains("gap") || name == "status" || name == "lapsdown"),
                                   !stat.displayValue.isEmpty, stat.displayValue != "--",
                                   stat.displayValue != "0", stat.displayValue != "Running" {
                                    gap = stat.displayValue
                                    break
                                }
                            }
                        }
                        return LeaderboardEntry(
                            name: name, score: score, position: competitor.order ?? 0,
                            headshot: competitor.athlete?.headshot,
                            constructor: constructorName.isEmpty ? nil : constructorName,
                            gap: gap.isEmpty ? nil : gap
                        )
                    }
                    let sessionState = competition.status?.type.state
                    let probe = EventSession(sessionType: sessionType, sessionName: sessionName)
                    // ESPN's status.period is laps completed. For a race or sprint, keep it
                    // as a RaceState (with the distance for the Grand Prix) so the detail
                    // header and Live Activity can say "Lap 23/57".
                    let lapsRun = competition.status?.period ?? 0
                    let hasRun = sessionState == "in" || sessionState == "post"
                    var raceState: RaceState?
                    if hasRun, !probe.isTimedLapSession, lapsRun > 0 {
                        let distance = probe.importance == 6 ? (raceLaps[event.id] ?? 0) : 0
                        let flag: RaceState.Flag = sessionState == "post" ? .checkered : .none
                        raceState = RaceState(lap: lapsRun, totalLaps: distance, flag: flag)
                    }
                    var progress = sessionState == "pre" ? nil : competition.status?.type.shortDetail
                    if sessionState == "in", let raceState, progress?.lowercased().contains("lap") != true {
                        progress = raceState.totalLaps > 0 ? raceState.lapLabel : "Lap \(raceState.lap)"
                    }
                    return EventSession(
                        sessionType: sessionType, sessionName: sessionName,
                        status: sessionState,
                        progress: progress,
                        date: competition.date,
                        leaderboard: sessionLeaderboard,
                        raceState: raceState
                    )
                }

                // Pick primary session: latest in-progress, else highest-priority completed, else latest
                let primarySession: EventSession
                if let liveSession = eventSessions.first(where: { $0.status == "in" }) {
                    primarySession = liveSession
                } else {
                    let completedSessions = eventSessions.filter { $0.status == "post" }
                    if !completedSessions.isEmpty {
                        // Rank by EventSession.importance so a sprint weekend's
                        // "SR"/"SS" outrank FP1 (they were missing from a local table).
                        primarySession = completedSessions.max(by: { $0.importance < $1.importance })
                            ?? eventSessions.last!
                    } else {
                        primarySession = eventSessions.last!
                    }
                }

                let leader = primarySession.leaderboard.first
                let leaderName = leader?.name ?? "TBD"
                let leaderScore = leader?.score

                // Build backward-compatible lastPlay string
                let lastPlayStr = primarySession.leaderboard.map { entry in
                    let gap = entry.gap ?? ""
                    let constructor = entry.constructor ?? ""
                    return "\(entry.name)|\(entry.score)|\(gap)|\(constructor)"
                }.joined(separator: "\n")

                let venueName = competitions.first?.venue?.fullName

                // For F1, use the primary session status (not event-level) because ESPN
                // marks the entire event as "post"/"completed" after each practice session.
                // A race weekend is only truly "in progress" or "complete" based on sessions.
                let raceSession = eventSessions.first(where: { $0.sessionType == "Race" })
                let raceCompleted = raceSession?.status == "post"
                let anySessionLive = eventSessions.contains(where: { $0.status == "in" })
                let primaryStatus: String?
                if anySessionLive {
                    primaryStatus = "in"
                } else if raceCompleted {
                    primaryStatus = "post"
                } else {
                    // Sessions have happened but race hasn't — show as upcoming
                    primaryStatus = "pre"
                }
                let progress = primaryStatus == "pre"
                    ? nil
                    : (primarySession.progress ?? event.status?.type.shortDetail)

                return [Game(
                    idLiveScore: event.id, idEvent: event.id, strSport: sportType.rawValue,
                    idLeague: leagueID,
                    strHomeTeam: event.name, strAwayTeam: leaderName,
                    intHomeScore: nil, intAwayScore: leaderScore,
                    strStatus: primaryStatus,
                    strProgress: progress,
                    strTimestamp: event.date,
                    lastPlay: lastPlayStr,
                    isCompleted: raceCompleted, isoDate: nil,
                    leaderboardEntries: primarySession.leaderboard,
                    sessions: eventSessions,
                    venueName: venueName
                )]
            }

            // 4) Golf/individual: one game per event (tournament)
            if let competition = event.competitions?.first {
                let leader = competition.competitors?.first
                let leaderName = leader?.athlete?.displayName ?? "TBD"
                let leaderScore = leader?.score
                let golfState = competition.status?.type.state ?? event.status?.type.state
                let progress = golfState == "pre"
                    ? nil
                    : (competition.status?.type.shortDetail ?? event.status?.type.shortDetail)
                let allCompetitors = competition.competitors ?? []
                let competitors = golfFieldLimit.map { Array(allCompetitors.prefix($0)) } ?? allCompetitors
                let currentPeriod = competition.status?.period ?? event.status?.period ?? 0
                let eventCompleted = (competition.status?.type.completed ?? event.status?.type.completed) == true

                // Extract course hole pars from the first competitor's first round hole data
                let holePars: [Int]? = {
                    guard let firstCompetitor = (competition.competitors ?? []).first,
                          let firstRound = firstCompetitor.linescores?.first,
                          let holes = firstRound.linescores, !holes.isEmpty else { return nil }
                    // Derive par from scoreType: if score=4 and scoreType="E", par=4; if score=3 and scoreType="-1", par=4
                    return holes.sorted(by: { ($0.period ?? 0) < ($1.period ?? 0) }).map { hole in
                        let score = Int(hole.value ?? 0)
                        if let st = hole.scoreType?.displayValue {
                            if st == "E" { return score }
                            if let diff = Int(st.replacingOccurrences(of: "+", with: "")) {
                                return score - diff
                            }
                        }
                        return 4 // fallback
                    }
                }()
                // Par from completed rounds' strokes vs. to-par (every tour's board carries
                // these). The hole sum is only a fallback, and only for a full 18: summed over
                // a round still in progress it's the par of the holes played so far.
                // A suspended round reads "post" without being complete; only ESPN's
                // `completed` says the last round is in.
                let completedRounds = eventCompleted ? currentPeriod : currentPeriod - 1
                let roundPar = GolfPar.inferred(fromRounds: (competition.competitors ?? []).flatMap { competitor in
                    (competitor.linescores ?? [])
                        .filter { ($0.period ?? .max) <= completedRounds }
                        .map { (strokes: $0.value, toPar: $0.displayValue) }
                })
                // Range-checked like the inferred par: on a Stableford board (Barracuda) a hole's
                // `value` is points, so the "par" summed from it lands near 12.
                let derivedCoursePar = roundPar ?? holePars.flatMap { pars -> Int? in
                    guard pars.count == 18 else { return nil }
                    let sum = pars.reduce(0, +)
                    return GolfPar.plausiblePar.contains(sum) ? sum : nil
                }

                // Build course info if we have hole data
                let courseInfo: GolfCourseInfo? = {
                    guard let par = derivedCoursePar else { return nil }
                    let courseName = competition.venue?.fullName ?? event.name
                    return GolfCourseInfo(courseName: courseName, par: par, holePars: holePars)
                }()

                // Build structured leaderboard entries with headshots, thru-hole, golf stats, and round details
                let entries: [LeaderboardEntry] = competitors.enumerated().map { index, competitor in
                    let name = competitor.athlete?.displayName ?? "TBD"
                    let score = competitor.score ?? "--"
                    let headshot = competitor.athlete?.headshot
                    // Finished rounds only: a round in progress is `today` + `thruHole`.
                    let reading = GolfRoundReading(linescores: competitor.linescores ?? [],
                                                   currentPeriod: currentPeriod, eventCompleted: eventCompleted)
                    let thruHole = competitor.statistics?.first(where: { $0.name == "thruHole" })?.displayValue ?? reading.thru
                    let rounds = reading.completed.compactMap { ls -> String? in
                        guard let v = ls.value else { return nil }
                        return v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : "\(v)"
                    }

                    // Movement indicator (position change)
                    let movementStr = competitor.statistics?.first(where: { $0.name == "movement" })?.displayValue
                    let movement = movementStr.flatMap { Int($0) }

                    // Cut status
                    let isCut = score.lowercased() == "cut"

                    // Tee time for upcoming round
                    let teeTime = competitor.statistics?.first(where: { $0.name == "teeTime" })?.displayValue
                        ?? reading.teeTime?.displayString

                    // Country flag
                    let flagURL = competitor.athlete?.flag?.href
                    let flagAlt = competitor.athlete?.flag?.alt

                    // Per-round details with hole-by-hole scores and stats
                    let roundDetails: [GolfRoundDetail]? = {
                        let allLinescores = competitor.linescores ?? []
                        let details = allLinescores.compactMap { roundLS -> GolfRoundDetail? in
                            guard let roundNum = roundLS.period else { return nil }

                            let totalScore = roundLS.value.map { Int($0) }

                            // Hole-by-hole scores
                            let holeScores: [GolfHoleScore]? = roundLS.linescores?.compactMap { holeLS -> GolfHoleScore? in
                                guard let holeNum = holeLS.period, holeNum >= 1, holeNum <= 18 else { return nil }
                                let holeScore = holeLS.value.map { Int($0) }
                                let holePar = holePars != nil && holeNum <= holePars!.count ? holePars![holeNum - 1] : 4
                                return GolfHoleScore(hole: holeNum, par: holePar, score: holeScore)
                            }

                            // Round stats from nested statistics
                            let stats: GolfRoundStats? = {
                                guard let categories = roundLS.statistics?.categories,
                                      let statEntries = categories.first?.stats,
                                      statEntries.count >= 6 else { return nil }
                                // ESPN golf stats order: [birdiesOrBetter, bogeys, ?, ?, ?, pars, teeTime]
                                let birdies = statEntries.count > 0 ? statEntries[0].value.map { Int($0) } : nil
                                let bogeys = statEntries.count > 1 ? statEntries[1].value.map { Int($0) } : nil
                                let parCount = statEntries.count > 5 ? statEntries[5].value.map { Int($0) } : nil

                                // Count eagles from hole scores (birdiesOrBetter includes eagles)
                                var eagles = 0
                                var actualBirdies = birdies ?? 0
                                if let holes = holeScores {
                                    for hole in holes {
                                        if let s = hole.score, s <= hole.par - 2 { eagles += 1 }
                                    }
                                    if eagles > 0 { actualBirdies = max(0, actualBirdies - eagles) }
                                }

                                // Derive putts from total score if not directly available
                                return GolfRoundStats(
                                    birdies: actualBirdies > 0 ? actualBirdies : birdies,
                                    bogeys: bogeys,
                                    eagles: eagles > 0 ? eagles : nil,
                                    pars: parCount
                                )
                            }()

                            return GolfRoundDetail(
                                roundNumber: roundNum,
                                totalScore: totalScore,
                                stats: stats,
                                holeScores: holeScores
                            )
                        }
                        return details.isEmpty ? nil : details
                    }()

                    return LeaderboardEntry(
                        name: name, score: score, position: competitor.order ?? 0,
                        headshot: headshot, thruHole: thruHole, rounds: rounds,
                        isCut: isCut ? true : nil,
                        movement: movement,
                        flagURL: flagURL, flagAlt: flagAlt,
                        teeTime: teeTime,
                        roundDetails: roundDetails,
                        today: reading.today,
                        teeTimeDate: reading.teeTime?.isoString
                    )
                }

                // Backward-compatible lastPlay string
                let leaderboard = competitors.map { competitor in
                    let name = competitor.athlete?.displayName ?? "TBD"
                    let score = competitor.score ?? "--"
                    let reading = GolfRoundReading(linescores: competitor.linescores ?? [],
                                                   currentPeriod: currentPeriod, eventCompleted: eventCompleted)
                    let rounds = reading.completed.compactMap { ls -> String? in
                        guard let v = ls.value else { return nil }
                        return v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : "\(v)"
                    }.joined(separator: ",")
                    return rounds.isEmpty ? "\(name)|\(score)" : "\(name)|\(score)|\(rounds)"
                }.joined(separator: "\n")

                let venueName = competition.venue?.fullName

                return [Game(
                    idLiveScore: event.id, idEvent: event.id, strSport: sportType.rawValue,
                    idLeague: leagueID,
                    strHomeTeam: event.name, strAwayTeam: leaderName,
                    intHomeScore: nil, intAwayScore: leaderScore,
                    strStatus: event.status?.type.state, strProgress: progress,
                    strTimestamp: event.date,
                    lastPlay: leaderboard,
                    isCompleted: event.status?.type.completed, isoDate: nil,
                    leaderboardEntries: entries,
                    venueName: venueName,
                    golfCourseInfo: courseInfo,
                    endDate: event.endDate
                )]
            }

            return []
        })
    }
    
    public var events: [Game]
    enum CodingKeys: String, CodingKey {
        case events
    }

    /// Winner plus set tiebreaks/winners, serve, court and seeds for a tennis match.
    static func tennisExtras(competition: Competition, home: Competitor, away: Competitor) -> ScoreboardExtras? {
        let extras = ScoreboardExtras(
            homeWinner: home.winner, awayWinner: away.winner,
            tennis: TennisMatchExtras(competition: competition, home: home, away: away)
        )
        return extras.isEmpty ? nil : extras
    }

    /// `events` is required, but decodes game by game: a malformed game is skipped and
    /// recorded (see `ModelDecodeDiagnostics`) rather than failing every other game.
    /// Encoding stays synthesized.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var events = try container.nestedUnkeyedContainer(forKey: .events)
        self.events = try events.decodeLossyElements(Game.self)
    }

    /// Extracts a `Game N` number from free-form ESPN strings (event names, notes).
    /// Matches "Game 3", "Game 3:", "- Game 3", "game3", etc.
    static func parseGameNumber(from source: String?) -> Int? {
        guard let source = source?.lowercased(), source.contains("game") else { return nil }
        // Tokenize on non-alphanumeric separators, scan for "game" followed by an integer.
        let tokens = source.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for (i, token) in tokens.enumerated() {
            if token == "game", i + 1 < tokens.count, let n = Int(tokens[i + 1]), (1...7).contains(n) {
                return n
            }
        }
        // Also catch the glued form, e.g. "game3"
        if let range = source.range(of: #"game\s*(\d+)"#, options: .regularExpression) {
            let digits = source[range].filter { $0.isNumber }
            if let n = Int(digits), (1...7).contains(n) { return n }
        }
        return nil
    }

    /// Strips a trailing `"- Game N"` (or `" Game N"`) so that round labels like
    /// `"East 1st Round - Game 2"` become just `"East 1st Round"` for display.
    static func stripGameSuffix(from source: String) -> String {
        guard let range = source.range(of: #"\s*[-–—]?\s*[Gg]ame\s+\d+\s*$"#, options: .regularExpression) else {
            return source
        }
        return String(source[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - GameLeader
public struct GameLeader: Codable, Equatable, Hashable {
    public let category: String
    public let categoryDisplay: String
    public let playerName: String
    public let displayValue: String
    public let headshot: String?

    public init(category: String, categoryDisplay: String, playerName: String, displayValue: String, headshot: String? = nil) {
        self.category = category
        self.categoryDisplay = categoryDisplay
        self.playerName = playerName
        self.displayValue = displayValue
        self.headshot = headshot
    }
}

// MARK: - PlayoffContext
/// Captures playoff/postseason series metadata when a game is part of a playoff bracket.
/// Populated during ESPN → Game translation when `season.type == 3` or a CompetitionSeries
/// is present on a playoff-eligible league (NBA/NHL/MLB/NFL/NCAA MBB).
public struct PlayoffContext: Codable, Equatable, Hashable {
    /// e.g. "NBA Finals", "Eastern Conf. Finals", "Wild Card"
    public var seriesTitle: String?
    /// Current game's number in the series (1-indexed). Nil for single-elim (NFL).
    public var gameNumber: Int?
    /// Series format length (e.g. 7 for best-of-7). Nil for single-elim.
    public var bestOf: Int?
    /// Wins so far for the home team in this series. Nil for single-elim.
    public var homeWins: Int?
    /// Wins so far for the away team in this series. Nil for single-elim.
    public var awayWins: Int?
    /// True once the series has been decided.
    public var seriesCompleted: Bool?
    /// True for games played on a neutral site (e.g. Super Bowl, Final Four).
    public var isNeutralSite: Bool?

    public init(seriesTitle: String? = nil, gameNumber: Int? = nil, bestOf: Int? = nil,
                homeWins: Int? = nil, awayWins: Int? = nil,
                seriesCompleted: Bool? = nil, isNeutralSite: Bool? = nil) {
        self.seriesTitle = seriesTitle
        self.gameNumber = gameNumber
        self.bestOf = bestOf
        self.homeWins = homeWins
        self.awayWins = awayWins
        self.seriesCompleted = seriesCompleted
        self.isNeutralSite = isNeutralSite
    }
}

// Shared, lazily-initialized timestamp parsers. Decoding ~1000 games per /schedules
// response used to allocate fresh formatters per game (>30 ms of work); hoisting them
// here means each format is created once for the process lifetime.
// `nonisolated(unsafe)` because Foundation's date formatters are documented as safe
// for concurrent reads on iOS 7+ once configured, but the compiler can't prove it.
/// The timestamp formats the upstream feeds actually emit, each backed by one
/// formatter that is configured once and never mutated afterwards.
///
/// Reassigning `dateFormat` on a `DateFormatter` tears down and rebuilds the
/// underlying `CFDateFormatter`, so a shared formatter whose format is set per call
/// pays that on every call — and races when two threads do it at once. This is the
/// pattern the rest of the codebase should route through.
public enum DateParsers {
    nonisolated(unsafe) static let iso8601 = ISO8601DateFormatter()

    /// Fixed-format parsing must not follow the user's locale: a device set to a
    /// non-Gregorian calendar (Buddhist, Japanese, Islamic) resolves "yyyy" against
    /// *that* calendar's era, so an ISO timestamp either fails to parse or lands
    /// centuries away. `en_US_POSIX` pins Gregorian + Arabic numerals regardless.
    private static let posix = Locale(identifier: "en_US_POSIX")

    static let dashedSeconds: DateFormatter = {
        let df = DateFormatter()
        df.locale = posix
        df.timeZone = .init(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return df
    }()
    static let dashedNoSeconds: DateFormatter = {
        let df = DateFormatter()
        df.locale = posix
        df.timeZone = .init(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return df
    }()
    static let dashedZ: DateFormatter = {
        let df = DateFormatter()
        df.locale = posix
        df.timeZone = .init(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return df
    }()

    public static func parse(_ timestamp: String) -> Date? {
        if let d = iso8601.date(from: timestamp) { return d }
        if let d = parseFractional(timestamp) { return d }
        if let d = dashedSeconds.date(from: timestamp) { return d }
        if let d = dashedNoSeconds.date(from: timestamp) { return d }
        return dashedZ.date(from: timestamp)
    }

    /// OpenF1 sends microsecond fractions ("…T10:07:06.143000+00:00"). Strip the
    /// fraction, parse the rest, add it back: avoids depending on how a given
    /// Foundation (Darwin vs Linux) treats more than three fractional digits.
    static func parseFractional(_ timestamp: String) -> Date? {
        guard let dot = timestamp.firstIndex(of: ".") else { return nil }
        let afterDot = timestamp[timestamp.index(after: dot)...]
        let digits = afterDot.prefix { $0.isNumber }
        guard !digits.isEmpty, let fraction = Double("0." + digits) else { return nil }
        let rest = afterDot.dropFirst(digits.count)
        guard let base = iso8601.date(from: String(timestamp[..<dot]) + rest) else { return nil }
        return base.addingTimeInterval(fraction)
    }
}

// MARK: - Event
/// A fixture. Copy-on-write: the fields live in one shared `Storage` box (see below),
/// so a `Game` is pointer-sized and the many `[Game]` copies the app keeps share one
/// payload per game. Writes through a `var` clone the box first if it's shared.
public struct Game: Identifiable, Equatable, Hashable {
    private var _storage: Storage

    /// The box, cloned first if another `Game` shares it, ready to write.
    @inline(__always)
    private mutating func _uniqueStorage() -> Storage {
        if !isKnownUniquelyReferenced(&_storage) {
            _storage = _storage.copy()
        }
        return _storage
    }

    public init(idLiveScore: String? = nil, idEvent: String? = nil, strSport: String? = nil, idLeague: String? = nil, strLeague: String? = nil, idHomeTeam: String? = nil, idAwayTeam: String? = nil, strHomeTeam: String, strAwayTeam: String, strHomeTeamBadge: String? = nil, strAwayTeamBadge: String? = nil, intHomeScore: String? = nil, intAwayScore: String? = nil, strPlayer: String?? = nil, idPlayer: String?? = nil, intEventScore: String?? = nil, intEventScoreTotal: String?? = nil, strStatus: String? = nil, strProgress: String? = nil, strEventTime: String? = nil, dateEvent: String? = nil, updated: String? = nil, strTimestamp: String? = nil, lastPlay: String? = nil, homeLinescores: [Double]? = nil, awayLinescores: [Double]? = nil, homeLeaders: [GameLeader]? = nil, awayLeaders: [GameLeader]? = nil, isCompleted: Bool? = false, isoDate: Date?, leaderboardEntries: [LeaderboardEntry]? = nil, sessions: [EventSession]? = nil, venueName: String? = nil, homeTeamColor: String? = nil, awayTeamColor: String? = nil, homeRecord: String? = nil, awayRecord: String? = nil, circuitInfo: F1CircuitInfo? = nil, golfCourseInfo: GolfCourseInfo? = nil, legDisplay: String? = nil, aggregateScore: String? = nil, homeSeed: Int? = nil, awaySeed: Int? = nil, homeConference: String? = nil, awayConference: String? = nil, tournamentName: String? = nil, round: String? = nil, drawSlug: String? = nil, homeInjuries: [InjuryReport]? = nil, awayInjuries: [InjuryReport]? = nil, raceTiming: F1RaceTiming? = nil, playoff: PlayoffContext? = nil, lastPlayScoreboardID: String? = nil, endDate: String? = nil, season: String? = nil, seasonPhase: SeasonPhase? = nil, sportsDBRound: Int? = nil, situation: GameSituation? = nil, excitement: Int? = nil, scoreboardExtras: ScoreboardExtras? = nil, homeAbbreviation: String? = nil, awayAbbreviation: String? = nil, timeTBD: Bool? = nil) {
        self._storage = Storage()
        self.idLiveScore = idLiveScore
        self.idEvent = idEvent
        self._strSport = strSport
        self.idLeague = idLeague
        self._strLeague = strLeague
        self.idHomeTeam = idHomeTeam
        self.idAwayTeam = idAwayTeam
        self.strHomeTeam = strHomeTeam
        self.strAwayTeam = strAwayTeam
        self.strHomeTeamBadge = strHomeTeamBadge
        self.strAwayTeamBadge = strAwayTeamBadge
        // ESPN reports "0"–"0" for a game that hasn't kicked off; a not-started game
        // has no score, so drop it here and every row shows the start time instead.
        let scores = Game.scoresIfStarted(home: intHomeScore, away: intAwayScore, status: strStatus)
        self.intHomeScore = scores.home
        self.intAwayScore = scores.away
        self.strStatus = strStatus
        self.strProgress = strProgress
        self.strTimestamp = strTimestamp
        self.lastPlay = lastPlay
        self.homeLinescores = homeLinescores
        self.awayLinescores = awayLinescores
        self.homeLeaders = homeLeaders
        self.awayLeaders = awayLeaders
        self.isCompleted = isCompleted
        self.leaderboardEntries = leaderboardEntries
        self.sessions = sessions
        self.venueName = venueName
        self.homeTeamColor = homeTeamColor
        self.awayTeamColor = awayTeamColor
        self.homeRecord = homeRecord
        self.awayRecord = awayRecord
        self.circuitInfo = circuitInfo
        self.golfCourseInfo = golfCourseInfo
        self.endDate = endDate
        self.legDisplay = legDisplay
        self.aggregateScore = aggregateScore
        self.homeSeed = homeSeed
        self.awaySeed = awaySeed
        self.homeConference = homeConference
        self.awayConference = awayConference
        self.tournamentName = tournamentName
        self.round = round
        self.drawSlug = drawSlug
        self.homeInjuries = homeInjuries
        self.awayInjuries = awayInjuries
        self.raceTiming = raceTiming
        self.playoff = playoff
        self.lastPlayScoreboardID = lastPlayScoreboardID
        self.season = season
        self.seasonPhase = seasonPhase
        self.sportsDBRound = sportsDBRound
        self.situation = situation
        self.excitement = excitement
        self.scoreboardExtras = scoreboardExtras
        self.homeAbbreviation = homeAbbreviation
        self.awayAbbreviation = awayAbbreviation
        self.timeTBD = timeTBD == true ? true : nil
        // Pre-compute date from strTimestamp if isoDate not provided
        if let isoDate {
            self.isoDate = isoDate
        } else if let strTimestamp {
            self.isoDate = DateParsers.parse(strTimestamp)
        } else {
            self.isoDate = nil
        }
    }

    /// Stable identity for the fixture.
    ///
    /// This used to fall back to `UUID().uuidString`, which handed the same game a new
    /// identity on *every read* — a getter, so nothing memoized it. Three things broke
    /// quietly as a result: `GameViewModel`'s `GameWithTeams` cache could never hit for
    /// such a game while inserting a fresh entry per call (unbounded growth), SwiftUI
    /// `ForEach` tore rows down and rebuilt them instead of updating them, and any
    /// `Set(games.map(\.id))` membership test silently failed to match.
    ///
    /// The fallback below is derived from the fields that identify the fixture, so it is
    /// stable across reads and across separate decodes of the same payload.
    public var id: String {
        if let idEvent, !idEvent.isEmpty { return idEvent }
        let when = strTimestamp ?? isoDate.map { String($0.timeIntervalSince1970) } ?? "?"
        return "syn:\(idLeague ?? "?")|\(strHomeTeam)|\(strAwayTeam)|\(when)"
    }
    public internal(set) var idLiveScore: String? {
        get { _storage.idLiveScore }
        set { _uniqueStorage().idLiveScore = newValue }
    }
    public internal(set) var idEvent: String? {
        get { _storage.idEvent }
        set { _uniqueStorage().idEvent = newValue }
    }
    public internal(set) var idLeague: String? {
        get { _storage.idLeague }
        set { _uniqueStorage().idLeague = newValue }
    }
    public internal(set) var idHomeTeam: String? {
        get { _storage.idHomeTeam }
        set { _uniqueStorage().idHomeTeam = newValue }
    }
    public internal(set) var idAwayTeam: String? {
        get { _storage.idAwayTeam }
        set { _uniqueStorage().idAwayTeam = newValue }
    }
    public internal(set) var strHomeTeam: String {
        get { _storage.strHomeTeam }
        set { _uniqueStorage().strHomeTeam = newValue }
    }
    public internal(set) var strAwayTeam: String {
        get { _storage.strAwayTeam }
        set { _uniqueStorage().strAwayTeam = newValue }
    }
    public internal(set) var strHomeTeamBadge: String? {
        get { _storage.strHomeTeamBadge }
        set { _uniqueStorage().strHomeTeamBadge = newValue }
    }
    public internal(set) var strAwayTeamBadge: String? {
        get { _storage.strAwayTeamBadge }
        set { _uniqueStorage().strAwayTeamBadge = newValue }
    }
    public internal(set) var intHomeScore: String? {
        get { _storage.intHomeScore }
        set { _uniqueStorage().intHomeScore = newValue }
    }
    public internal(set) var intAwayScore: String? {
        get { _storage.intAwayScore }
        set { _uniqueStorage().intAwayScore = newValue }
    }
    public internal(set) var strStatus: String? {
        get { _storage.strStatus }
        set { _uniqueStorage().strStatus = newValue }
    }
    public internal(set) var strProgress: String? {
        get { _storage.strProgress }
        set { _uniqueStorage().strProgress = newValue }
    }
    public internal(set) var strTimestamp: String? {
        get { _storage.strTimestamp }
        set { _uniqueStorage().strTimestamp = newValue }
    }
    public internal(set) var lastPlay: String? {
        get { _storage.lastPlay }
        set { _uniqueStorage().lastPlay = newValue }
    }
    public internal(set) var homeLinescores: [Double]? {
        get { _storage.homeLinescores }
        set { _uniqueStorage().homeLinescores = newValue }
    }
    public internal(set) var awayLinescores: [Double]? {
        get { _storage.awayLinescores }
        set { _uniqueStorage().awayLinescores = newValue }
    }
    public internal(set) var homeLeaders: [GameLeader]? {
        get { _storage.homeLeaders }
        set { _uniqueStorage().homeLeaders = newValue }
    }
    public internal(set) var awayLeaders: [GameLeader]? {
        get { _storage.awayLeaders }
        set { _uniqueStorage().awayLeaders = newValue }
    }
    public var isCompleted: Bool? {
        get { _storage.isCompleted }
        set { _uniqueStorage().isCompleted = newValue }
        _modify { yield &_uniqueStorage().isCompleted }
    }
    public var isoDate: Date? {
        get { _storage.isoDate }
        set { _uniqueStorage().isoDate = newValue }
        _modify { yield &_uniqueStorage().isoDate }
    }
    public var leaderboardEntries: [LeaderboardEntry]? {
        get { _storage.leaderboardEntries }
        set { _uniqueStorage().leaderboardEntries = newValue }
        _modify { yield &_uniqueStorage().leaderboardEntries }
    }
    public internal(set) var sessions: [EventSession]? {
        get { _storage.sessions }
        set { _uniqueStorage().sessions = newValue }
    }
    public internal(set) var venueName: String? {
        get { _storage.venueName }
        set { _uniqueStorage().venueName = newValue }
    }
    public internal(set) var homeTeamColor: String? {
        get { _storage.homeTeamColor }
        set { _uniqueStorage().homeTeamColor = newValue }
    }
    public internal(set) var awayTeamColor: String? {
        get { _storage.awayTeamColor }
        set { _uniqueStorage().awayTeamColor = newValue }
    }
    public internal(set) var homeRecord: String? {
        get { _storage.homeRecord }
        set { _uniqueStorage().homeRecord = newValue }
    }
    public internal(set) var awayRecord: String? {
        get { _storage.awayRecord }
        set { _uniqueStorage().awayRecord = newValue }
    }
    public internal(set) var circuitInfo: F1CircuitInfo? {
        get { _storage.circuitInfo }
        set { _uniqueStorage().circuitInfo = newValue }
        _modify { yield &_uniqueStorage().circuitInfo }
    }
    public var golfCourseInfo: GolfCourseInfo? {
        get { _storage.golfCourseInfo }
        set { _uniqueStorage().golfCourseInfo = newValue }
        _modify { yield &_uniqueStorage().golfCourseInfo }
    }
    /// Last day of a multi-day event — a golf tournament's Sunday. Nil for single-day games.
    /// `strTimestamp` stays the start, so an event spans `strTimestamp...endDate`.
    public internal(set) var endDate: String? {
        get { _storage.endDate }
        set { _uniqueStorage().endDate = newValue }
    }
    public internal(set) var legDisplay: String? {
        get { _storage.legDisplay }
        set { _uniqueStorage().legDisplay = newValue }
    }
    public internal(set) var aggregateScore: String? {
        get { _storage.aggregateScore }
        set { _uniqueStorage().aggregateScore = newValue }
    }
    public internal(set) var homeSeed: Int? {
        get { _storage.homeSeed }
        set { _uniqueStorage().homeSeed = newValue }
    }
    public internal(set) var awaySeed: Int? {
        get { _storage.awaySeed }
        set { _uniqueStorage().awaySeed = newValue }
    }
    /// College football: each team's conference as a `CollegeConference` raw value ("sec", "bigTen"; "fcs" for
    /// a lower-division opponent). Nil for every other league. Drives the conference
    /// picks and sections — read `collegeConferences` for the typed values.
    public var homeConference: String? {
        get { _storage.homeConference }
        set { _uniqueStorage().homeConference = newValue }
        _modify { yield &_uniqueStorage().homeConference }
    }
    public var awayConference: String? {
        get { _storage.awayConference }
        set { _uniqueStorage().awayConference = newValue }
        _modify { yield &_uniqueStorage().awayConference }
    }
    /// Tennis: ESPN tournament grouping ("Wimbledon"). Mutable so the server can
    /// suffix past-season editions ("Wimbledon 2025") and keep them browsable
    /// without merging into the current edition of the same name.
    public var tournamentName: String? {
        get { _storage.tournamentName }
        set { _uniqueStorage().tournamentName = newValue }
        _modify { yield &_uniqueStorage().tournamentName }
    }
    /// Tennis: round name (e.g. "Quarterfinal", "Round of 16"). Nil for non-tennis.
    public internal(set) var round: String? {
        get { _storage.round }
        set { _uniqueStorage().round = newValue }
    }
    /// Tennis: which draw this match belongs to — ESPN's grouping slug, e.g.
    /// `mens-singles`, `womens-doubles`, `mixed-doubles`. Nil for non-tennis.
    ///
    /// This is the authority on a match's tour — see ``tennisTours``. `idLeague` is derived
    /// from it at ingest, but the two can drift: the schedule merge keeps the schedule's
    /// league while taking the draw from ESPN. The draw is also what lets mixed doubles
    /// belong to *both* tours, which a single `idLeague` cannot express.
    public internal(set) var drawSlug: String? {
        get { _storage.drawSlug }
        set { _uniqueStorage().drawSlug = newValue }
    }
    public internal(set) var homeInjuries: [InjuryReport]? {
        get { _storage.homeInjuries }
        set { _uniqueStorage().homeInjuries = newValue }
    }
    public internal(set) var awayInjuries: [InjuryReport]? {
        get { _storage.awayInjuries }
        set { _uniqueStorage().awayInjuries = newValue }
    }
    public internal(set) var raceTiming: F1RaceTiming? {
        get { _storage.raceTiming }
        set { _uniqueStorage().raceTiming = newValue }
    }
    public internal(set) var playoff: PlayoffContext? {
        get { _storage.playoff }
        set { _uniqueStorage().playoff = newValue }
        _modify { yield &_uniqueStorage().playoff }
    }

    /// Transient scoreboard play ID (`competition.situation.lastPlay.id`) used server-side to
    /// decide when to re-fetch play-by-play from ESPN's summary endpoint. Not persisted to Redis
    /// or sent to clients — absent from Codable keys on purpose.
    public internal(set) var lastPlayScoreboardID: String? {
        get { _storage.lastPlayScoreboardID }
        set { _uniqueStorage().lastPlayScoreboardID = newValue }
    }

    /// The season this game belongs to, in TheSportsDB's label format: "2025-2026", or
    /// "2025" for single-year leagues. Sent as `strSeason`, TheSportsDB's own key, so
    /// schedule rows carry it straight through. Read ``resolvedSeason`` for display.
    public var season: String? {
        get { _storage.season }
        set { _uniqueStorage().season = newValue }
        _modify { yield &_uniqueStorage().season }
    }
    /// Preseason / regular season / play-in / playoffs, for leagues that have them.
    /// `.regular` is omitted on the wire — read ``resolvedSeasonPhase``.
    public var seasonPhase: SeasonPhase? {
        get { _storage.seasonPhase }
        set { _uniqueStorage().seasonPhase = newValue }
        _modify { yield &_uniqueStorage().seasonPhase }
    }
    /// TheSportsDB `intRound`, decoded on ingest so ``SeasonPhase/assignPhases(_:league:)``
    /// can derive `seasonPhase`. ESPN-built football rows put the regular-season week
    /// here too. Encoded for football (the week, read ``footballWeek``) and soccer (the
    /// matchday) only.
    public internal(set) var sportsDBRound: Int? {
        get { _storage.sportsDBRound }
        set { _uniqueStorage().sportsDBRound = newValue }
    }

    /// Live state beyond the score — count and runners, down and distance, win
    /// probability. Only meaningful while `strStatus == "in"`, and only encoded then,
    /// so a final game never carries a stale situation on the wire.
    public var situation: GameSituation? {
        get { _storage.situation }
        set { _uniqueStorage().situation = newValue }
        _modify { yield &_uniqueStorage().situation }
    }
    /// "Worth watching" score, 0...100, for a finished game whose league publishes win
    /// probability. Spoiler-free by design: it says how tense the game was, not who won.
    public var excitement: Int? {
        get { _storage.excitement }
        set { _uniqueStorage().excitement = newValue }
        _modify { yield &_uniqueStorage().excitement }
    }
    /// ESPN scoreboard extras: winner, shootout goals, R/H/E and pitchers, goals and
    /// cards, TV. Read through the forwarding properties (`homeWinner`, `soccerDetails`,
    /// …). Every `Game(...)` rebuild must carry it, like `season`/`seasonPhase`; a merge
    /// takes a fresh ESPN copy whole. See ``ScoreboardExtras``.
    public var scoreboardExtras: ScoreboardExtras? {
        get { _storage.scoreboardExtras }
        set { _uniqueStorage().scoreboardExtras = newValue }
        _modify { yield &_uniqueStorage().scoreboardExtras }
    }
    /// The source's own team abbreviation ("BYU", "UCLA", "BC"). Only sent for leagues
    /// whose teams aren't in the `/teams` directory (college football), where the app
    /// would otherwise have to guess a code from the name.
    public var homeAbbreviation: String? {
        get { _storage.homeAbbreviation }
        set { _uniqueStorage().homeAbbreviation = newValue }
        _modify { yield &_uniqueStorage().homeAbbreviation }
    }
    public var awayAbbreviation: String? {
        get { _storage.awayAbbreviation }
        set { _uniqueStorage().awayAbbreviation = newValue }
        _modify { yield &_uniqueStorage().awayAbbreviation }
    }
    /// The date is set but the kickoff time isn't (ESPN `timeValid == false`; it parks
    /// the game at midnight Eastern). Read ``isTimeTBD``, which also covers old servers.
    public var timeTBD: Bool? {
        get { _storage.timeTBD }
        set { _uniqueStorage().timeTBD = newValue }
        _modify { yield &_uniqueStorage().timeTBD }
    }

    // MARK: - Computed Properties (derived from idLeague)
    // Private storage for backward compatibility when decoding old data
    private var _strSport: String? {
        get { _storage._strSport }
        set { _uniqueStorage()._strSport = newValue }
    }
    private var _strLeague: String? {
        get { _storage._strLeague }
        set { _uniqueStorage()._strLeague = newValue }
    }

    /// Sport type, computed from idLeague when possible
    public var strSport: String? {
        if let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) {
            return league.sport
        }
        return _strSport
    }

    /// League name, computed from idLeague when possible
    public var strLeague: String? {
        if let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) {
            return league.leagueName
        }
        return _strLeague
    }
}


// MARK: - Storage

extension Game {
    /// The fields of a `Game`, held out of line so every copy of a game (the
    /// schedule, per-sport buckets, filtered/sorted/day caches...) shares one payload
    /// and a `Game` is a single pointer wide. Copy-on-write: a write through a
    /// shared `Game` first clones the box (`_uniqueStorage()`), so value semantics hold.
    ///
    /// `@unchecked Sendable`: the box is only mutated while uniquely referenced by one
    /// `Game` value, the same exclusivity a stored struct field has.
    /// Rarely-set payloads (`situation`, `scoreboardExtras`, …) stay `@Indirect`
    /// in here too, so each box is ~0.8 KB rather than ~2 KB and a clone shares them.
    final class Storage: @unchecked Sendable {
        var idLiveScore: String? = nil
        var idEvent: String? = nil
        var idLeague: String? = nil
        var idHomeTeam: String? = nil
        var idAwayTeam: String? = nil
        var strHomeTeam: String = ""
        var strAwayTeam: String = ""
        var strHomeTeamBadge: String? = nil
        var strAwayTeamBadge: String? = nil
        var intHomeScore: String? = nil
        var intAwayScore: String? = nil
        var strStatus: String? = nil
        var strProgress: String? = nil
        var strTimestamp: String? = nil
        var lastPlay: String? = nil
        var homeLinescores: [Double]? = nil
        var awayLinescores: [Double]? = nil
        var homeLeaders: [GameLeader]? = nil
        var awayLeaders: [GameLeader]? = nil
        var isCompleted: Bool? = false
        var isoDate: Date? = nil
        var leaderboardEntries: [LeaderboardEntry]? = nil
        var sessions: [EventSession]? = nil
        var venueName: String? = nil
        var homeTeamColor: String? = nil
        var awayTeamColor: String? = nil
        var homeRecord: String? = nil
        var awayRecord: String? = nil
        @Indirect var circuitInfo: F1CircuitInfo?
        @Indirect var golfCourseInfo: GolfCourseInfo?
        var endDate: String? = nil
        var legDisplay: String? = nil
        var aggregateScore: String? = nil
        var homeSeed: Int? = nil
        var awaySeed: Int? = nil
        var homeConference: String? = nil
        var awayConference: String? = nil
        var tournamentName: String? = nil
        var round: String? = nil
        var drawSlug: String? = nil
        var homeInjuries: [InjuryReport]? = nil
        var awayInjuries: [InjuryReport]? = nil
        var raceTiming: F1RaceTiming? = nil
        @Indirect var playoff: PlayoffContext?
        var lastPlayScoreboardID: String? = nil
        var season: String? = nil
        var seasonPhase: SeasonPhase? = nil
        var sportsDBRound: Int? = nil
        @Indirect var situation: GameSituation?
        var excitement: Int? = nil
        @Indirect var scoreboardExtras: ScoreboardExtras?
        var homeAbbreviation: String? = nil
        var awayAbbreviation: String? = nil
        var timeTBD: Bool? = nil
        var _strSport: String? = nil
        var _strLeague: String? = nil

        init() {}

        func copy() -> Storage {
            let c = Storage()
            c.idLiveScore = idLiveScore
            c.idEvent = idEvent
            c.idLeague = idLeague
            c.idHomeTeam = idHomeTeam
            c.idAwayTeam = idAwayTeam
            c.strHomeTeam = strHomeTeam
            c.strAwayTeam = strAwayTeam
            c.strHomeTeamBadge = strHomeTeamBadge
            c.strAwayTeamBadge = strAwayTeamBadge
            c.intHomeScore = intHomeScore
            c.intAwayScore = intAwayScore
            c.strStatus = strStatus
            c.strProgress = strProgress
            c.strTimestamp = strTimestamp
            c.lastPlay = lastPlay
            c.homeLinescores = homeLinescores
            c.awayLinescores = awayLinescores
            c.homeLeaders = homeLeaders
            c.awayLeaders = awayLeaders
            c.isCompleted = isCompleted
            c.isoDate = isoDate
            c.leaderboardEntries = leaderboardEntries
            c.sessions = sessions
            c.venueName = venueName
            c.homeTeamColor = homeTeamColor
            c.awayTeamColor = awayTeamColor
            c.homeRecord = homeRecord
            c.awayRecord = awayRecord
            c._circuitInfo = _circuitInfo   // shares the box
            c._golfCourseInfo = _golfCourseInfo   // shares the box
            c.endDate = endDate
            c.legDisplay = legDisplay
            c.aggregateScore = aggregateScore
            c.homeSeed = homeSeed
            c.awaySeed = awaySeed
            c.homeConference = homeConference
            c.awayConference = awayConference
            c.tournamentName = tournamentName
            c.round = round
            c.drawSlug = drawSlug
            c.homeInjuries = homeInjuries
            c.awayInjuries = awayInjuries
            c.raceTiming = raceTiming
            c._playoff = _playoff   // shares the box
            c.lastPlayScoreboardID = lastPlayScoreboardID
            c.season = season
            c.seasonPhase = seasonPhase
            c.sportsDBRound = sportsDBRound
            c._situation = _situation   // shares the box
            c.excitement = excitement
            c._scoreboardExtras = _scoreboardExtras   // shares the box
            c.homeAbbreviation = homeAbbreviation
            c.awayAbbreviation = awayAbbreviation
            c.timeTBD = timeTBD
            c._strSport = _strSport
            c._strLeague = _strLeague
            return c
        }

        /// Field-by-field equality, one comparison per statement to keep the type
        /// checker fast (Linux has choked on long `&&` chains).
        func isEqual(to o: Storage) -> Bool {
            guard idLiveScore == o.idLiveScore else { return false }
            guard idEvent == o.idEvent else { return false }
            guard idLeague == o.idLeague else { return false }
            guard idHomeTeam == o.idHomeTeam else { return false }
            guard idAwayTeam == o.idAwayTeam else { return false }
            guard strHomeTeam == o.strHomeTeam else { return false }
            guard strAwayTeam == o.strAwayTeam else { return false }
            guard strHomeTeamBadge == o.strHomeTeamBadge else { return false }
            guard strAwayTeamBadge == o.strAwayTeamBadge else { return false }
            guard intHomeScore == o.intHomeScore else { return false }
            guard intAwayScore == o.intAwayScore else { return false }
            guard strStatus == o.strStatus else { return false }
            guard strProgress == o.strProgress else { return false }
            guard strTimestamp == o.strTimestamp else { return false }
            guard lastPlay == o.lastPlay else { return false }
            guard homeLinescores == o.homeLinescores else { return false }
            guard awayLinescores == o.awayLinescores else { return false }
            guard homeLeaders == o.homeLeaders else { return false }
            guard awayLeaders == o.awayLeaders else { return false }
            guard isCompleted == o.isCompleted else { return false }
            guard isoDate == o.isoDate else { return false }
            guard leaderboardEntries == o.leaderboardEntries else { return false }
            guard sessions == o.sessions else { return false }
            guard venueName == o.venueName else { return false }
            guard homeTeamColor == o.homeTeamColor else { return false }
            guard awayTeamColor == o.awayTeamColor else { return false }
            guard homeRecord == o.homeRecord else { return false }
            guard awayRecord == o.awayRecord else { return false }
            guard circuitInfo == o.circuitInfo else { return false }
            guard golfCourseInfo == o.golfCourseInfo else { return false }
            guard endDate == o.endDate else { return false }
            guard legDisplay == o.legDisplay else { return false }
            guard aggregateScore == o.aggregateScore else { return false }
            guard homeSeed == o.homeSeed else { return false }
            guard awaySeed == o.awaySeed else { return false }
            guard homeConference == o.homeConference else { return false }
            guard awayConference == o.awayConference else { return false }
            guard tournamentName == o.tournamentName else { return false }
            guard round == o.round else { return false }
            guard drawSlug == o.drawSlug else { return false }
            guard homeInjuries == o.homeInjuries else { return false }
            guard awayInjuries == o.awayInjuries else { return false }
            guard raceTiming == o.raceTiming else { return false }
            guard playoff == o.playoff else { return false }
            guard lastPlayScoreboardID == o.lastPlayScoreboardID else { return false }
            guard season == o.season else { return false }
            guard seasonPhase == o.seasonPhase else { return false }
            guard sportsDBRound == o.sportsDBRound else { return false }
            guard situation == o.situation else { return false }
            guard excitement == o.excitement else { return false }
            guard scoreboardExtras == o.scoreboardExtras else { return false }
            guard homeAbbreviation == o.homeAbbreviation else { return false }
            guard awayAbbreviation == o.awayAbbreviation else { return false }
            guard timeTBD == o.timeTBD else { return false }
            guard _strSport == o._strSport else { return false }
            guard _strLeague == o._strLeague else { return false }
            return true
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(idLiveScore)
            hasher.combine(idEvent)
            hasher.combine(idLeague)
            hasher.combine(idHomeTeam)
            hasher.combine(idAwayTeam)
            hasher.combine(strHomeTeam)
            hasher.combine(strAwayTeam)
            hasher.combine(strHomeTeamBadge)
            hasher.combine(strAwayTeamBadge)
            hasher.combine(intHomeScore)
            hasher.combine(intAwayScore)
            hasher.combine(strStatus)
            hasher.combine(strProgress)
            hasher.combine(strTimestamp)
            hasher.combine(lastPlay)
            hasher.combine(homeLinescores)
            hasher.combine(awayLinescores)
            hasher.combine(homeLeaders)
            hasher.combine(awayLeaders)
            hasher.combine(isCompleted)
            hasher.combine(isoDate)
            hasher.combine(leaderboardEntries)
            hasher.combine(sessions)
            hasher.combine(venueName)
            hasher.combine(homeTeamColor)
            hasher.combine(awayTeamColor)
            hasher.combine(homeRecord)
            hasher.combine(awayRecord)
            hasher.combine(circuitInfo)
            hasher.combine(golfCourseInfo)
            hasher.combine(endDate)
            hasher.combine(legDisplay)
            hasher.combine(aggregateScore)
            hasher.combine(homeSeed)
            hasher.combine(awaySeed)
            hasher.combine(homeConference)
            hasher.combine(awayConference)
            hasher.combine(tournamentName)
            hasher.combine(round)
            hasher.combine(drawSlug)
            hasher.combine(homeInjuries)
            hasher.combine(awayInjuries)
            hasher.combine(raceTiming)
            hasher.combine(playoff)
            hasher.combine(lastPlayScoreboardID)
            hasher.combine(season)
            hasher.combine(seasonPhase)
            hasher.combine(sportsDBRound)
            hasher.combine(situation)
            hasher.combine(excitement)
            hasher.combine(scoreboardExtras)
            hasher.combine(homeAbbreviation)
            hasher.combine(awayAbbreviation)
            hasher.combine(timeTBD)
            hasher.combine(_strSport)
            hasher.combine(_strLeague)
        }
    }
}

extension Game: Sendable {}

extension Game {
    /// Equal when every field is equal; two copies of one game share a box, so the
    /// common case is a pointer compare.
    public static func == (lhs: Game, rhs: Game) -> Bool {
        if lhs._storage === rhs._storage { return true }
        return lhs._storage.isEqual(to: rhs._storage)
    }

    public func hash(into hasher: inout Hasher) {
        _storage.hash(into: &hasher)
    }
}

// MARK: - Codable
extension Game: Codable {
    enum CodingKeys: String, CodingKey {
        case idLiveScore, idEvent, idLeague, idHomeTeam, idAwayTeam
        case strHomeTeam, strAwayTeam, strHomeTeamBadge, strAwayTeamBadge
        case intHomeScore, intAwayScore
        case strStatus, strProgress, strTimestamp
        case lastPlay, homeLinescores, awayLinescores, homeLeaders, awayLeaders
        case isCompleted, isoDate
        case leaderboardEntries, sessions, venueName
        case homeTeamColor, awayTeamColor, homeRecord, awayRecord
        case circuitInfo, golfCourseInfo, legDisplay, aggregateScore, endDate
        case homeSeed, awaySeed, homeConference, awayConference, tournamentName, round, drawSlug
        case homeInjuries, awayInjuries
        case raceTiming
        case playoff
        case strSeason, seasonPhase
        case situation, excitement
        case scoreboardExtras = "extras"
        case homeAbbreviation, awayAbbreviation, timeTBD
        // TheSportsDB schedule round — decoded on ingest, encoded for football (the
        // week) and soccer (the competition hub's matchdays) only
        case intRound
        // Computed properties - decoded for backward compatibility, not encoded
        case strSport, strLeague
        // Individual sport fallback (golf/tennis have null strHomeTeam/strAwayTeam)
        case strEvent
        // Deprecated fields - kept for decode compatibility only
        case strPlayer, idPlayer, intEventScore, intEventScoreTotal
        case strEventTime, dateEvent, updated
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _storage = Storage()
        idLiveScore = try container.decodeIfPresent(String.self, forKey: .idLiveScore)
        idEvent = try container.decodeIfPresent(String.self, forKey: .idEvent)
        idLeague = try container.decodeIfPresent(String.self, forKey: .idLeague)
        idHomeTeam = try container.decodeIfPresent(String.self, forKey: .idHomeTeam)
        idAwayTeam = try container.decodeIfPresent(String.self, forKey: .idAwayTeam)
        let eventName = try container.decodeIfPresent(String.self, forKey: .strEvent)
        strHomeTeam = try container.decodeIfPresent(String.self, forKey: .strHomeTeam) ?? eventName ?? "TBD"
        strAwayTeam = try container.decodeIfPresent(String.self, forKey: .strAwayTeam) ?? "TBD"
        strHomeTeamBadge = try container.decodeIfPresent(String.self, forKey: .strHomeTeamBadge)
        strAwayTeamBadge = try container.decodeIfPresent(String.self, forKey: .strAwayTeamBadge)
        let status = try container.decodeIfPresent(String.self, forKey: .strStatus)
        let scores = Game.scoresIfStarted(home: try container.decodeIfPresent(String.self, forKey: .intHomeScore),
                                          away: try container.decodeIfPresent(String.self, forKey: .intAwayScore),
                                          status: status)
        intHomeScore = scores.home
        intAwayScore = scores.away
        strStatus = status
        strProgress = try container.decodeIfPresent(String.self, forKey: .strProgress)
        strTimestamp = try container.decodeIfPresent(String.self, forKey: .strTimestamp)
        lastPlay = try container.decodeIfPresent(String.self, forKey: .lastPlay)
        // Lenient: linescores, leaders, leaderboards, sessions, injuries and the
        // enrichment blobs below are extras — a malformed one reads as nil (and is
        // recorded) instead of dropping the whole game. Identity, teams, scores, status
        // and dates stay strict: a game without them is skipped by `LiveEvent`.
        homeLinescores = container.decodeLenient([Double].self, forKey: .homeLinescores)
        awayLinescores = container.decodeLenient([Double].self, forKey: .awayLinescores)
        homeLeaders = container.decodeLenient([GameLeader].self, forKey: .homeLeaders)
        awayLeaders = container.decodeLenient([GameLeader].self, forKey: .awayLeaders)
        isCompleted = try container.decodeIfPresent(Bool.self, forKey: .isCompleted)
        isoDate = try container.decodeIfPresent(Date.self, forKey: .isoDate)
        leaderboardEntries = container.decodeLenient([LeaderboardEntry].self, forKey: .leaderboardEntries)
        sessions = container.decodeLenient([EventSession].self, forKey: .sessions)
        venueName = try container.decodeIfPresent(String.self, forKey: .venueName)
        homeTeamColor = try container.decodeIfPresent(String.self, forKey: .homeTeamColor)
        awayTeamColor = try container.decodeIfPresent(String.self, forKey: .awayTeamColor)
        homeRecord = try container.decodeIfPresent(String.self, forKey: .homeRecord)
        awayRecord = try container.decodeIfPresent(String.self, forKey: .awayRecord)
        circuitInfo = container.decodeLenient(F1CircuitInfo.self, forKey: .circuitInfo)
        golfCourseInfo = container.decodeLenient(GolfCourseInfo.self, forKey: .golfCourseInfo)
        endDate = try container.decodeIfPresent(String.self, forKey: .endDate)
        legDisplay = try container.decodeIfPresent(String.self, forKey: .legDisplay)
        aggregateScore = try container.decodeIfPresent(String.self, forKey: .aggregateScore)
        // Sanitize seed values on decode — ESPN returns `99` as a "no rank" sentinel for
        // pro-league competitors, and older cached responses may still carry it.
        homeSeed = try container.decodeIfPresent(Int.self, forKey: .homeSeed).flatMap(Game.sanitizedSeed)
        awaySeed = try container.decodeIfPresent(Int.self, forKey: .awaySeed).flatMap(Game.sanitizedSeed)
        homeConference = try container.decodeIfPresent(String.self, forKey: .homeConference)
        awayConference = try container.decodeIfPresent(String.self, forKey: .awayConference)
        tournamentName = try container.decodeIfPresent(String.self, forKey: .tournamentName)
        round = try container.decodeIfPresent(String.self, forKey: .round)
        drawSlug = try container.decodeIfPresent(String.self, forKey: .drawSlug)
        homeInjuries = container.decodeLenient([InjuryReport].self, forKey: .homeInjuries)
        awayInjuries = container.decodeLenient([InjuryReport].self, forKey: .awayInjuries)
        raceTiming = container.decodeLenient(F1RaceTiming.self, forKey: .raceTiming)
        playoff = container.decodeLenient(PlayoffContext.self, forKey: .playoff)
        season = try container.decodeIfPresent(String.self, forKey: .strSeason)
        // Lenient: an unknown phase from a newer server must not fail the whole game.
        seasonPhase = (try? container.decodeIfPresent(String.self, forKey: .seasonPhase))
            .flatMap { $0.flatMap(SeasonPhase.init(rawValue:)) }
        // TheSportsDB sends intRound as a string ("500"); accept a number too.
        if let round = try? container.decodeIfPresent(Int.self, forKey: .intRound) {
            sportsDBRound = round
        } else {
            sportsDBRound = (try? container.decodeIfPresent(String.self, forKey: .intRound))
                .flatMap { $0.flatMap { Int($0) } }
        }
        // Lenient: these are display extras; an unexpected shape must not fail the game.
        situation = (try? container.decodeIfPresent(GameSituation.self, forKey: .situation)) ?? nil
        excitement = (try? container.decodeIfPresent(Int.self, forKey: .excitement)) ?? nil
        scoreboardExtras = container.decodeLenient(ScoreboardExtras.self, forKey: .scoreboardExtras)
        homeAbbreviation = (try? container.decodeIfPresent(String.self, forKey: .homeAbbreviation)) ?? nil
        awayAbbreviation = (try? container.decodeIfPresent(String.self, forKey: .awayAbbreviation)) ?? nil
        timeTBD = ((try? container.decodeIfPresent(Bool.self, forKey: .timeTBD)) ?? nil) == true ? true : nil
        // Transient server-side field, not persisted
        lastPlayScoreboardID = nil
        // Decode for backward compatibility with old cached data
        _strSport = try container.decodeIfPresent(String.self, forKey: .strSport)
        _strLeague = try container.decodeIfPresent(String.self, forKey: .strLeague)
        // Deprecated fields are ignored during decode

        // Pre-compute date from strTimestamp so standardDate never calls getDate() at runtime
        if isoDate == nil, let timestamp = strTimestamp {
            isoDate = DateParsers.parse(timestamp)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(idLiveScore, forKey: .idLiveScore)
        try container.encodeIfPresent(idEvent, forKey: .idEvent)
        try container.encodeIfPresent(idLeague, forKey: .idLeague)
        try container.encodeIfPresent(idHomeTeam, forKey: .idHomeTeam)
        try container.encodeIfPresent(idAwayTeam, forKey: .idAwayTeam)
        try container.encode(strHomeTeam, forKey: .strHomeTeam)
        try container.encode(strAwayTeam, forKey: .strAwayTeam)
        try container.encodeIfPresent(strHomeTeamBadge, forKey: .strHomeTeamBadge)
        try container.encodeIfPresent(strAwayTeamBadge, forKey: .strAwayTeamBadge)
        try container.encodeIfPresent(intHomeScore, forKey: .intHomeScore)
        try container.encodeIfPresent(intAwayScore, forKey: .intAwayScore)
        try container.encodeIfPresent(strStatus, forKey: .strStatus)
        try container.encodeIfPresent(strProgress, forKey: .strProgress)
        try container.encodeIfPresent(strTimestamp, forKey: .strTimestamp)
        try container.encodeIfPresent(lastPlay, forKey: .lastPlay)
        try container.encodeIfPresent(homeLinescores, forKey: .homeLinescores)
        try container.encodeIfPresent(awayLinescores, forKey: .awayLinescores)
        try container.encodeIfPresent(homeLeaders, forKey: .homeLeaders)
        try container.encodeIfPresent(awayLeaders, forKey: .awayLeaders)
        try container.encodeIfPresent(isCompleted, forKey: .isCompleted)
        try container.encodeIfPresent(isoDate, forKey: .isoDate)
        try container.encodeIfPresent(leaderboardEntries, forKey: .leaderboardEntries)
        try container.encodeIfPresent(sessions, forKey: .sessions)
        try container.encodeIfPresent(venueName, forKey: .venueName)
        try container.encodeIfPresent(homeTeamColor, forKey: .homeTeamColor)
        try container.encodeIfPresent(awayTeamColor, forKey: .awayTeamColor)
        try container.encodeIfPresent(homeRecord, forKey: .homeRecord)
        try container.encodeIfPresent(awayRecord, forKey: .awayRecord)
        try container.encodeIfPresent(circuitInfo, forKey: .circuitInfo)
        try container.encodeIfPresent(golfCourseInfo, forKey: .golfCourseInfo)
        try container.encodeIfPresent(endDate, forKey: .endDate)
        try container.encodeIfPresent(legDisplay, forKey: .legDisplay)
        try container.encodeIfPresent(aggregateScore, forKey: .aggregateScore)
        try container.encodeIfPresent(homeSeed, forKey: .homeSeed)
        try container.encodeIfPresent(awaySeed, forKey: .awaySeed)
        try container.encodeIfPresent(homeConference, forKey: .homeConference)
        try container.encodeIfPresent(awayConference, forKey: .awayConference)
        try container.encodeIfPresent(tournamentName, forKey: .tournamentName)
        try container.encodeIfPresent(round, forKey: .round)
        try container.encodeIfPresent(drawSlug, forKey: .drawSlug)
        try container.encodeIfPresent(homeInjuries, forKey: .homeInjuries)
        try container.encodeIfPresent(awayInjuries, forKey: .awayInjuries)
        try container.encodeIfPresent(raceTiming, forKey: .raceTiming)
        try container.encodeIfPresent(playoff, forKey: .playoff)
        try container.encodeIfPresent(season, forKey: .strSeason)
        // `.regular` is the default reading of a missing phase — skip it to keep the
        // schedule payload small.
        if let seasonPhase, seasonPhase != .regular {
            try container.encode(seasonPhase.rawValue, forKey: .seasonPhase)
        }
        if strStatus == "in" {
            try container.encodeIfPresent(situation, forKey: .situation)
        }
        try container.encodeIfPresent(excitement, forKey: .excitement)
        // Football's round is its week, soccer's its matchday. Other leagues' rounds only
        // feed `seasonPhase` and stay off the wire to keep the schedule small.
        if let sportsDBRound, isFootballLeague || sportType == .soccer {
            try container.encode(sportsDBRound, forKey: .intRound)
        }
        if let scoreboardExtras, !scoreboardExtras.isEmpty {
            try container.encode(scoreboardExtras, forKey: .scoreboardExtras)
        }
        try container.encodeIfPresent(homeAbbreviation, forKey: .homeAbbreviation)
        try container.encodeIfPresent(awayAbbreviation, forKey: .awayAbbreviation)
        // Only a not-started game's time can be unset; a kicked-off game has a real time.
        if timeTBD == true, Game.isNotStarted(status: strStatus) {
            try container.encode(true, forKey: .timeTBD)
        }
        // Note: strSport and strLeague are not encoded - they're computed from idLeague
        // Deprecated fields are not encoded: strPlayer, idPlayer, intEventScore,
        // intEventScoreTotal, strEventTime, dateEvent, updated
    }
}

/// Which tour a tennis draw belongs to.
///
/// ESPN publishes a combined slam's whole draw on *both* the `atp` and the `wta`
/// scoreboard — identical match IDs, women's matches included — so the board a match was
/// fetched from carries no information about its tour. The draw slug does, and it is the
/// only thing that does.
public enum TennisDraw {
    /// `mens-singles`, `womens-doubles`, … → the one tour that owns the draw.
    case tour(Leagues)
    /// `mixed-doubles` — genuinely both tours; no single `idLeague` can express it.
    case mixed

    /// Parses ESPN's grouping slug. Returns nil for a slug we don't recognise, so callers
    /// can fall back to the board's league rather than guess a tour.
    /// Matched on substrings rather than prefixes so qualifier-prefixed draws
    /// (`wheelchair-womens-singles`, `boys-singles`) resolve too. ESPN's live boards
    /// currently emit only the five plain slugs, but an unmatched draw is no longer
    /// harmless: it falls back to the board's league, and the ingest now keeps just one
    /// copy per match, so it would silently become ATP-only.
    ///
    /// Order matters — "womens" contains "mens".
    public init?(slug: String?) {
        // Fast path for the slugs ESPN actually sends: this runs for every tennis match
        // on every filter pass (26k+), and the lowercase + substring searches below were
        // over half of that pass.
        switch slug {
        case "mens-singles", "mens-doubles": self = .tour(.atp); return
        case "womens-singles", "womens-doubles": self = .tour(.wta); return
        case "mixed-doubles": self = .mixed; return
        default: break
        }
        guard let slug = slug?.lowercased() else { return nil }
        if slug.contains("mixed") { self = .mixed }
        else if slug.contains("women") || slug.contains("girls") { self = .tour(.wta) }
        else if slug.contains("men") || slug.contains("boys") { self = .tour(.atp) }
        else { return nil }
    }

    /// The league to stamp on the game. Mixed doubles is filed under ATP so it has one
    /// stable identity; ``Game/isMixedDoubles`` is what puts it in both tours' views.
    public var idLeague: Leagues {
        switch self {
        case .tour(let league): return league
        case .mixed:            return .atp
        }
    }
}

extension Game {
    /// A mixed-doubles match, which belongs to both tours at once.
    ///
    /// Tour filters must admit it under ATP *and* WTA. It can't be modelled by emitting
    /// two rows: they would share an `idEvent`, which is the collision that made every
    /// live delta carry the whole draw.
    public var isMixedDoubles: Bool {
        if case .mixed? = TennisDraw(slug: drawSlug) { return true }
        return false
    }

    /// Which tour views this match belongs to.
    ///
    /// The draw wins over `idLeague` whenever there is one, because the two can legitimately
    /// disagree: the schedule merge keeps the *schedule's* `idLeague` while taking `drawSlug`
    /// from the ESPN side, so a row cached before draws existed carries a stale league next to
    /// a correct draw. Trusting `idLeague` there would leave every already-cached women's match
    /// under ATP — which is the bug this whole change exists to fix, surviving the fix.
    ///
    /// Falls back to `idLeague` for a game with no draw (a non-ESPN source, or a payload
    /// cached before this field existed) so nothing vanishes from both tabs.
    public var tennisTours: Set<Leagues> {
        switch TennisDraw(slug: drawSlug) {
        case .mixed:            return [.atp, .wta]
        case .tour(let league): return [league]
        case nil:
            guard let raw = idLeague, let value = Int(raw),
                  let league = Leagues(rawValue: value), league.isTennis else { return [] }
            return [league]
        }
    }

    /// Whether this match should appear under `tour`'s view.
    public func belongsToTennisTour(_ tour: Leagues) -> Bool {
        tennisTours.contains(tour)
    }

    /// Whether this is a tennis match (head-to-head) as opposed to a tournament overview
    /// Tennis matches from Path #2 have idHomeTeam/idAwayTeam set; tournament entries from Path #3 don't.
    public var isTennisMatch: Bool {
        guard let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) else { return false }
        return league.isTennis && idHomeTeam != nil && idAwayTeam != nil
    }

    /// The one-row stand-in for a tennis tournament whose draw isn't out yet
    /// ("Tournament vs TBD", no participant ids). It belongs in the schedule, never on
    /// the live scoreboard.
    public var isTennisDrawPlaceholder: Bool {
        guard let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) else { return false }
        return league.isTennis && idHomeTeam == nil && idAwayTeam == nil && strAwayTeam == "TBD"
    }

    /// Whether this game represents an individual sport (golf/tennis/racing tournament) rather than a team head-to-head
    public var isIndividualSport: Bool {
        if let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) {
            return league.isGolf || league.isTennis || league.isRacing
        }
        return strSport == "golf" || strSport == "tennis" || strSport == "racing"
    }

    /// Whether this is a race weekend from any racing series (F1, NASCAR, …).
    public var isRace: Bool {
        if let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) {
            return league.isRacing
        }
        return strSport == "racing"
    }

    /// Live Activities show a leaderboard (`LiveActivityRace`) instead of a score: race
    /// weekends and golf tournaments.
    public var usesLeaderboardActivity: Bool {
        isRace || golfTour != nil
    }

    /// The racing series this game belongs to, or nil when it isn't a race.
    public var racingSeries: Leagues? {
        guard let league = idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:)), league.isRacing else {
            return nil
        }
        return league
    }

    /// A NASCAR race weekend: stages, cautions, lap notes and the Chase.
    public var isNASCAR: Bool {
        racingSeries == .nascarCup
    }

    /// An endurance race weekend (IMSA, WEC): several classes race at once, each car
    /// has a crew of drivers, and races run to a clock rather than a lap count.
    public var isEnduranceRacing: Bool {
        racingSeries == .imsa || racingSeries == .wec
    }

    /// A non-F1 racing series (see `Leagues.isMotorsportSeries`).
    public var isMotorsportSeries: Bool {
        racingSeries?.isMotorsportSeries ?? false
    }

    /// Best-effort playoff marker when structured `playoff` data isn't available
    /// (e.g. stale cached responses, or data paths that bypass ESPN scoreboard parsing).
    /// Checks league + team-name text + date window to surface a round label.
    public var fallbackPostseasonTitle: String? {
        guard let leagueID = idLeague.flatMap(Int.init).flatMap(Leagues.init(rawValue:)) else {
            return nil
        }
        let eligible: Set<Leagues> = [.nba, .nhl, .mlb, .nfl]
        guard eligible.contains(leagueID) else { return nil }

        let combined = (strHomeTeam + " " + strAwayTeam).lowercased()
        let markers = [
            "playoff", "postseason", "wild card", "wild-card", "divisional",
            "conference final", "conference semifinal",
            "nba finals", "stanley cup", "world series",
            "alcs", "nlcs", "alds", "nlds",
            "division series", "championship series", "super bowl"
        ]
        if let match = markers.first(where: { combined.contains($0) }) {
            return match.capitalized
        }

        // Date-window fallback for each league's typical postseason.
        if let date = isoDate {
            let month = Calendar(identifier: .gregorian).component(.month, from: date)
            switch leagueID {
            case .nba:  if (4...6).contains(month)  { return "NBA Postseason" }
            case .nhl:  if (4...6).contains(month)  { return "NHL Postseason" }
            case .mlb:  if month == 10 || month == 11 { return "MLB Postseason" }
            case .nfl:  if month == 1 || month == 2 { return "NFL Postseason" }
            default: break
            }
        }
        return nil
    }

    /// Structured leaderboard with headshots and thru-hole data.
    /// Falls back to parsing `lastPlay` when `leaderboardEntries` is not available (backward compat).
    public var resolvedLeaderboard: [LeaderboardEntry] {
        if let entries = leaderboardEntries, !entries.isEmpty { return entries }
        // Fallback for racing: parse raceLeaderboard
        if isRace {
            return raceLeaderboard.enumerated().map { index, entry in
                LeaderboardEntry(name: entry.name, score: entry.position, position: index + 1,
                                 constructor: entry.constructor.isEmpty ? nil : entry.constructor,
                                 gap: entry.gap.isEmpty ? nil : entry.gap)
            }
        }
        // Fallback for golf/tennis: parse leaderboard
        return leaderboard.enumerated().map { index, entry in
            LeaderboardEntry(name: entry.name, score: entry.score, position: index + 1, rounds: entry.rounds)
        }
    }

    /// `endDate` as a `Date` — a multi-day event's final day marker.
    public var endDateParsed: Date? {
        endDate.flatMap { DateParsers.parse($0) }
    }

    /// Parses race leaderboard from `lastPlay` for F1 data
    /// Format: "DriverName|Position|Gap|ConstructorName" per line
    public var raceLeaderboard: [(name: String, position: String, gap: String, constructor: String)] {
        guard let lastPlay else { return [] }
        return lastPlay.components(separatedBy: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|")
            guard parts.count >= 2 else { return nil }
            let name = parts[0]
            let position = parts[1]
            let gap = parts.count >= 3 ? parts[2] : ""
            let constructor = parts.count >= 4 ? parts[3] : ""
            return (name: name, position: position, gap: gap, constructor: constructor)
        }
    }

    /// Parses the leaderboard from `lastPlay`
    /// Supports both old format ("Name|Score") and new format ("Name|Score|R1,R2,R3")
    public var leaderboard: [(name: String, score: String, rounds: [String])] {
        guard let lastPlay else { return [] }
        return lastPlay.components(separatedBy: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|")
            guard parts.count >= 2 else { return nil }
            let rounds = parts.count >= 3 ? parts[2].components(separatedBy: ",") : []
            return (name: parts[0], score: parts[1], rounds: rounds)
        }
    }

    /// Whether this is a golf major or a tennis Grand Slam. See `EventTier`.
    public var isMajor: Bool {
        eventTier == .major
    }

    /// Course par: from the feed (ESPN's course summary, or inferred from completed rounds —
    /// see `GolfPar.inferred`) when we have it, else the Masters' fixed par. Nil otherwise:
    /// the views that use it fall back to raw strokes rather than guess at a to-par.
    public var coursePar: Int? {
        if let par = golfCourseInfo?.par { return par }
        if let sport = sportType, sport != .golf { return nil }
        return GolfPar.fixedVenuePar(eventName: strHomeTeam, tour: golfTour)
    }

    public var sportType: SportType? {
        guard let id = idLeague, let leagueID = Int(id), let league = Leagues(rawValue: leagueID) else { return nil }
        return SportType(league: league)
    }

    public var hasDoneStatus: Bool {
        let invalidStrings = ["NS", "FT", "AOT", "pre", "Final", "Final/OT", "AP", "post"]
        if let isCompleted {
            return invalidStrings.contains(where: {$0 == strStatus}) || invalidStrings.contains(where: {$0 == strProgress}) || isCompleted
        } else {
            return invalidStrings.contains(where: {$0 == strStatus}) || invalidStrings.contains(where: {$0 == strProgress})
        }
    }
    public func getDate(dateFormatter: DateFormatter, isoFormatter: ISO8601DateFormatter) -> Date? {
        dateFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        dateFormatter.timeZone = .init(secondsFromGMT: 0)
        guard let timestamp = strTimestamp else { return nil }
        if let date = isoFormatter.date(from: timestamp) {
            return date
        }
        if let date = dateFormatter.date(from: timestamp) {
            return date
        }
        dateFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let date = dateFormatter.date(from: timestamp) {
            return date
        }
        dateFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        if let date = dateFormatter.date(from: timestamp) {
            return date
        }
        return nil
    }

}

public extension Game {
    /// Returns a copy of this game with the provided fields overridden; any argument left at
    /// its default (`nil`) keeps the current value. Centralizes the field-by-field copy that
    /// the server's merge/translate paths previously open-coded as ~40-parameter `Game(...)`
    /// calls, and is the building block the reconcile engine uses to overlay reconciled dynamic
    /// fields onto a schedule-sourced identity skeleton.
    ///
    /// Semantics note: a `nil` argument means "keep the existing value" — this helper cannot
    /// clear an optional field back to `nil`. `strSport`/`strLeague` are intentionally not
    /// parameters: they are computed from `idLeague`. `isoDate` is preserved as-is (no recompute
    /// from `strTimestamp`).
    func updated(
        idLiveScore: String? = nil,
        idEvent: String? = nil,
        idLeague: String? = nil,
        idHomeTeam: String? = nil,
        idAwayTeam: String? = nil,
        strHomeTeam: String? = nil,
        strAwayTeam: String? = nil,
        strHomeTeamBadge: String? = nil,
        strAwayTeamBadge: String? = nil,
        intHomeScore: String? = nil,
        intAwayScore: String? = nil,
        strStatus: String? = nil,
        strProgress: String? = nil,
        strTimestamp: String? = nil,
        lastPlay: String? = nil,
        homeLinescores: [Double]? = nil,
        awayLinescores: [Double]? = nil,
        homeLeaders: [GameLeader]? = nil,
        awayLeaders: [GameLeader]? = nil,
        isCompleted: Bool? = nil,
        isoDate: Date? = nil,
        leaderboardEntries: [LeaderboardEntry]? = nil,
        sessions: [EventSession]? = nil,
        venueName: String? = nil,
        homeTeamColor: String? = nil,
        awayTeamColor: String? = nil,
        homeRecord: String? = nil,
        awayRecord: String? = nil,
        circuitInfo: F1CircuitInfo? = nil,
        golfCourseInfo: GolfCourseInfo? = nil,
        legDisplay: String? = nil,
        aggregateScore: String? = nil,
        homeSeed: Int? = nil,
        awaySeed: Int? = nil,
        tournamentName: String? = nil,
        round: String? = nil,
        homeInjuries: [InjuryReport]? = nil,
        awayInjuries: [InjuryReport]? = nil,
        raceTiming: F1RaceTiming? = nil,
        playoff: PlayoffContext? = nil,
        lastPlayScoreboardID: String? = nil,
        endDate: String? = nil,
        situation: GameSituation? = nil,
        excitement: Int? = nil,
        scoreboardExtras: ScoreboardExtras? = nil
    ) -> Game {
        Game(
            idLiveScore: idLiveScore ?? self.idLiveScore,
            idEvent: idEvent ?? self.idEvent,
            strSport: nil,
            idLeague: idLeague ?? self.idLeague,
            strLeague: nil,
            idHomeTeam: idHomeTeam ?? self.idHomeTeam,
            idAwayTeam: idAwayTeam ?? self.idAwayTeam,
            strHomeTeam: strHomeTeam ?? self.strHomeTeam,
            strAwayTeam: strAwayTeam ?? self.strAwayTeam,
            strHomeTeamBadge: strHomeTeamBadge ?? self.strHomeTeamBadge,
            strAwayTeamBadge: strAwayTeamBadge ?? self.strAwayTeamBadge,
            intHomeScore: intHomeScore ?? self.intHomeScore,
            intAwayScore: intAwayScore ?? self.intAwayScore,
            strStatus: strStatus ?? self.strStatus,
            strProgress: strProgress ?? self.strProgress,
            strTimestamp: strTimestamp ?? self.strTimestamp,
            lastPlay: lastPlay ?? self.lastPlay,
            homeLinescores: homeLinescores ?? self.homeLinescores,
            awayLinescores: awayLinescores ?? self.awayLinescores,
            homeLeaders: homeLeaders ?? self.homeLeaders,
            awayLeaders: awayLeaders ?? self.awayLeaders,
            isCompleted: isCompleted ?? self.isCompleted,
            isoDate: isoDate ?? self.isoDate,
            leaderboardEntries: leaderboardEntries ?? self.leaderboardEntries,
            sessions: sessions ?? self.sessions,
            venueName: venueName ?? self.venueName,
            homeTeamColor: homeTeamColor ?? self.homeTeamColor,
            awayTeamColor: awayTeamColor ?? self.awayTeamColor,
            homeRecord: homeRecord ?? self.homeRecord,
            awayRecord: awayRecord ?? self.awayRecord,
            circuitInfo: circuitInfo ?? self.circuitInfo,
            golfCourseInfo: golfCourseInfo ?? self.golfCourseInfo,
            legDisplay: legDisplay ?? self.legDisplay,
            aggregateScore: aggregateScore ?? self.aggregateScore,
            homeSeed: homeSeed ?? self.homeSeed,
            awaySeed: awaySeed ?? self.awaySeed,
            homeConference: self.homeConference,
            awayConference: self.awayConference,
            tournamentName: tournamentName ?? self.tournamentName,
            round: round ?? self.round,
            drawSlug: self.drawSlug,
            homeInjuries: homeInjuries ?? self.homeInjuries,
            awayInjuries: awayInjuries ?? self.awayInjuries,
            raceTiming: raceTiming ?? self.raceTiming,
            playoff: playoff ?? self.playoff,
            lastPlayScoreboardID: lastPlayScoreboardID ?? self.lastPlayScoreboardID,
            endDate: endDate ?? self.endDate,
            season: self.season,
            seasonPhase: self.seasonPhase,
            sportsDBRound: self.sportsDBRound,
            situation: situation ?? self.situation,
            excitement: excitement ?? self.excitement,
            scoreboardExtras: scoreboardExtras ?? self.scoreboardExtras,
            homeAbbreviation: self.homeAbbreviation,
            awayAbbreviation: self.awayAbbreviation,
            timeTBD: self.timeTBD
        )
    }
}

public extension Game {
    /// A copy with a fresher score or status detail laid over this one — the watch's game
    /// screen takes them from the play-by-play when it runs ahead of the scoreboard.
    /// Nil arguments keep what's there.
    func withLiveState(homeScore: String? = nil, awayScore: String? = nil, progress: String? = nil) -> Game {
        var copy = self
        if let homeScore { copy.intHomeScore = homeScore }
        if let awayScore { copy.intAwayScore = awayScore }
        if let progress { copy.strProgress = progress }
        return copy
    }
}
