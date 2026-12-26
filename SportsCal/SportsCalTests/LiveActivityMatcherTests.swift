#if canImport(ActivityKit) && os(iOS)
import XCTest
import ActivityKit
import SportsCalModel
@testable import Scoreline

/// Pins the WebSocket → LiveActivity matching logic. A regression here means
/// the user's iPhone Lock Screen quietly stops mirroring the score even though
/// the server-side push pipeline is still working — silent and confusing. So
/// pin both the eventID-first precedence and the team-name fallback.
final class LiveActivityMatcherTests: XCTestCase {

    private func game(
        eventID: String? = nil,
        home: String,
        away: String,
        homeScore: Int = 0,
        awayScore: Int = 0,
        status: String = "in",
        progress: String? = nil
    ) -> Game {
        Game(
            idLiveScore: nil,
            idEvent: eventID,
            strSport: nil,
            idLeague: nil,
            strLeague: nil,
            idHomeTeam: nil,
            idAwayTeam: nil,
            strHomeTeam: home,
            strAwayTeam: away,
            strHomeTeamBadge: nil,
            strAwayTeamBadge: nil,
            intHomeScore: String(homeScore),
            intAwayScore: String(awayScore),
            strPlayer: nil,
            idPlayer: nil,
            intEventScore: nil,
            intEventScoreTotal: nil,
            strStatus: status,
            strProgress: progress,
            strEventTime: nil,
            dateEvent: nil,
            updated: nil,
            strTimestamp: nil,
            lastPlay: nil,
            homeLinescores: nil,
            awayLinescores: nil,
            homeLeaders: nil,
            awayLeaders: nil,
            isCompleted: false,
            isoDate: Date(),
            leaderboardEntries: nil,
            sessions: nil,
            venueName: nil,
            homeTeamColor: nil,
            awayTeamColor: nil,
            homeRecord: nil,
            awayRecord: nil,
            circuitInfo: nil,
            golfCourseInfo: nil,
            legDisplay: nil,
            aggregateScore: nil,
            homeSeed: nil,
            awaySeed: nil,
            tournamentName: nil,
            homeInjuries: nil,
            awayInjuries: nil,
            raceTiming: nil,
            playoff: nil,
            lastPlayScoreboardID: nil
        )
    }

    // MARK: - buildLookup

    func test_buildLookup_indexesBothByEventIDAndTeams() {
        let lookup = LiveActivityMatcher.buildLookup(from: [
            game(eventID: "e1", home: "Lakers", away: "Warriors", homeScore: 14)
        ])
        XCTAssertEqual(lookup.byEventID["e1"]?.homeScore, 14)
        XCTAssertEqual(lookup.byTeams["lakers|warriors"]?.homeScore, 14)
    }

    func test_buildLookup_skipsEventIDIndex_whenNil_butKeepsTeamIndex() {
        // TheSportsDB sometimes returns events without IDs. The team-name
        // fallback must still work in that case.
        let lookup = LiveActivityMatcher.buildLookup(from: [
            game(eventID: nil, home: "Lakers", away: "Warriors", homeScore: 7)
        ])
        XCTAssertTrue(lookup.byEventID.isEmpty)
        XCTAssertEqual(lookup.byTeams["lakers|warriors"]?.homeScore, 7)
    }

    func test_buildLookup_lowercasesTeamKeys() {
        let lookup = LiveActivityMatcher.buildLookup(from: [
            game(eventID: "e1", home: "LAKERS", away: "Warriors")
        ])
        XCTAssertNotNil(lookup.byTeams["lakers|warriors"])
        XCTAssertNil(lookup.byTeams["LAKERS|Warriors"])
    }

    // MARK: - matchedState

    func test_matchedState_eventIDTakesPrecedence() {
        // If both indexes match, eventID wins — even when the team-key entry
        // points at a different game (which can happen mid-update if two games
        // share team names like NFL/MLB Giants).
        let preferred = LiveSportActivityAttributes.ContentState(homeScore: 99, awayScore: 1, status: "in", progress: nil, lastPlay: nil)
        let other = LiveSportActivityAttributes.ContentState(homeScore: 0, awayScore: 0, status: "pre", progress: nil, lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(
            byEventID: ["e1": preferred],
            byTeams: ["lakers|warriors": other]
        )
        let resolved = LiveActivityMatcher.matchedState(eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors", in: lookup)
        XCTAssertEqual(resolved, preferred)
    }

    func test_matchedState_fallsBackToTeamKey_whenEventIDMissing() {
        let teamState = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 3, status: "in", progress: nil, lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(
            byEventID: [:],
            byTeams: ["lakers|warriors": teamState]
        )
        let resolved = LiveActivityMatcher.matchedState(eventID: "missing-id", homeTeam: "Lakers", awayTeam: "Warriors", in: lookup)
        XCTAssertEqual(resolved, teamState)
    }

    func test_matchedState_caseInsensitiveTeams() {
        let teamState = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 3, status: "in", progress: nil, lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(byEventID: [:], byTeams: ["lakers|warriors": teamState])
        let resolved = LiveActivityMatcher.matchedState(eventID: "x", homeTeam: "LAKERS", awayTeam: "warriors", in: lookup)
        XCTAssertEqual(resolved, teamState)
    }

    func test_matchedState_homeAwayOrderMatters() {
        // A "Lakers @ Warriors" activity must NOT match a "Warriors @ Lakers" game.
        let lookup = LiveActivityMatcher.StateLookup(byEventID: [:], byTeams: ["warriors|lakers": .init(homeScore: 1, awayScore: 0, status: "in", progress: nil, lastPlay: nil)])
        XCTAssertNil(LiveActivityMatcher.matchedState(eventID: "x", homeTeam: "Lakers", awayTeam: "Warriors", in: lookup))
    }

    func test_matchedState_returnsNil_whenNeitherIndexMatches() {
        let lookup = LiveActivityMatcher.StateLookup(byEventID: [:], byTeams: [:])
        XCTAssertNil(LiveActivityMatcher.matchedState(eventID: "x", homeTeam: "Lakers", awayTeam: "Warriors", in: lookup))
    }

    // MARK: - resolveUpdate (the actual decision point)

    func test_resolveUpdate_returnsNil_whenStateIsUnchanged() {
        let same = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 3, status: "in", progress: "1Q", lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(byEventID: ["e1": same], byTeams: [:])
        let result = LiveActivityMatcher.resolveUpdate(
            eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors",
            currentState: same, in: lookup
        )
        XCTAssertNil(result, "Identical state must not trigger a redundant update")
    }

    func test_resolveUpdate_returnsNewState_whenScoreChanged() {
        let current = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 3, status: "in", progress: "1Q", lastPlay: nil)
        let updated = LiveSportActivityAttributes.ContentState(homeScore: 10, awayScore: 3, status: "in", progress: "1Q", lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(byEventID: ["e1": updated], byTeams: [:])
        let result = LiveActivityMatcher.resolveUpdate(
            eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors",
            currentState: current, in: lookup
        )
        var expected = updated
        expected.momentum = LiveActivityMomentum(margin: [7])
        XCTAssertEqual(result, expected)
    }

    func test_resolveUpdate_carriesTheMomentumHistoryOver() {
        var current = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 3, status: "in", progress: "1Q", lastPlay: nil)
        current.momentum = LiveActivityMomentum(margin: [0, 4])
        let updated = LiveSportActivityAttributes.ContentState(homeScore: 7, awayScore: 6, status: "in", progress: "1Q", lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(byEventID: ["e1": updated], byTeams: [:])
        let result = LiveActivityMatcher.resolveUpdate(eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors",
                                                       currentState: current, in: lookup)
        XCTAssertEqual(result?.momentum?.margin, [0, 4, 1], "a foreground update extends the pushed line, never wipes it")

        // Same score, same history: still no redundant update.
        XCTAssertNil(LiveActivityMatcher.resolveUpdate(eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors",
                                                       currentState: result!, in: lookup))
    }

    func test_resolveUpdate_returnsNil_whenNoMatch() {
        let current = LiveSportActivityAttributes.ContentState(homeScore: 0, awayScore: 0, status: "pre", progress: nil, lastPlay: nil)
        let lookup = LiveActivityMatcher.StateLookup(byEventID: [:], byTeams: [:])
        XCTAssertNil(LiveActivityMatcher.resolveUpdate(
            eventID: "missing", homeTeam: "Knicks", awayTeam: "Celtics",
            currentState: current, in: lookup
        ))
    }

    // MARK: - End-to-end through buildLookup + resolveUpdate

    func test_endToEnd_eventIDDivergence_teamNameFallbackStillUpdates() {
        // Activity was created with TheSportsDB event ID "tsdb-1", but the live
        // WebSocket data uses ESPN event ID "espn-99" for the same game.
        // Without team-name fallback, the activity would never get updates.
        let lookup = LiveActivityMatcher.buildLookup(from: [
            game(eventID: "espn-99", home: "Lakers", away: "Warriors", homeScore: 14, awayScore: 7, status: "in")
        ])
        let current = LiveSportActivityAttributes.ContentState(homeScore: 0, awayScore: 0, status: "pre", progress: nil, lastPlay: nil)
        let result = LiveActivityMatcher.resolveUpdate(
            eventID: "tsdb-1", homeTeam: "Lakers", awayTeam: "Warriors",
            currentState: current, in: lookup
        )
        XCTAssertEqual(result?.homeScore, 14)
    }

    // MARK: - F1

    func test_race_matchesByEventIDOnly_neverByLeaderName() {
        let race = Game(idEvent: "f1", idLeague: "4370", strHomeTeam: "Singapore Grand Prix", strAwayTeam: "Oscar Piastri",
                        strStatus: "in", strProgress: "Lap 23/62", isoDate: nil,
                        sessions: [EventSession(sessionType: "Race", sessionName: "Race", status: "in",
                                                leaderboard: [LeaderboardEntry(name: "Oscar Piastri", score: "", position: 1)])])
        let lookup = LiveActivityMatcher.buildLookup(from: [race])
        XCTAssertEqual(lookup.byEventID["f1"]?.race?.leaders.first?.code, "PIA")
        XCTAssertTrue(lookup.byTeams.isEmpty, "a race's away team is the current leader; keying on it mismatches once the lead changes")
    }

    // MARK: - Never go backwards

    private typealias State = LiveSportActivityAttributes.ContentState

    private func state(_ home: Int, _ away: Int, _ status: String = "in", _ progress: String?) -> State {
        State(homeScore: home, awayScore: away, status: status, progress: progress, lastPlay: nil)
    }

    private func resolve(current: State, incoming: State) -> State? {
        LiveActivityMatcher.resolveUpdate(
            eventID: "e1", homeTeam: "Lakers", awayTeam: "Warriors", currentState: current,
            in: LiveActivityMatcher.StateLookup(byEventID: ["e1": incoming], byTeams: [:])
        )
    }

    /// The reported bug: the activity is in the 4th (pushed while the app was away) and
    /// opening the app offers its stale 3rd-quarter snapshot.
    func test_resolveUpdate_neverRewindsToAnEarlierPeriod() {
        let pushed = state(98, 95, "in", "5:32 - 4th")
        XCTAssertNil(resolve(current: pushed, incoming: state(80, 78, "in", "2:10 - 3rd")))
        XCTAssertNil(resolve(current: pushed, incoming: state(80, 78, "in", "End of 3rd")))
        XCTAssertNil(resolve(current: pushed, incoming: state(80, 78, "in", "Q3")))
        XCTAssertNil(resolve(current: pushed, incoming: state(55, 50, "in", "Halftime")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(100, 95, "in", "4:50 - 4th")))
    }

    func test_resolveUpdate_neverRewindsTheClockWithinAPeriod() {
        let pushed = state(98, 95, "in", "1:05 - 4th")
        XCTAssertNil(resolve(current: pushed, incoming: state(98, 95, "in", "3:40 - 4th")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(98, 95, "in", "45.2 - 4th")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(98, 95, "in", "End of 4th")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(98, 98, "in", "5:00 - OT")))
        XCTAssertNil(resolve(current: state(101, 101, "in", "1:00 - OT"), incoming: pushed))
    }

    func test_resolveUpdate_neverRewindsStatus() {
        let final = state(110, 104, "post", "Final")
        XCTAssertNil(resolve(current: final, incoming: state(104, 104, "in", "0:30 - 4th")))
        XCTAssertNil(resolve(current: state(3, 1, "in", "Q1"), incoming: state(0, 0, "pre", "7:30 PM")))
        XCTAssertNotNil(resolve(current: state(108, 104, "in", "0:05 - 4th"), incoming: final))
        // A stat correction after the final still lands.
        XCTAssertNotNil(resolve(current: final, incoming: state(110, 103, "post", "Final")))
    }

    func test_resolveUpdate_laterGameTimeWinsEvenWithALowerScore() {
        // An overturned basket or goal: the clock moved on, so it's a correction.
        XCTAssertNotNil(resolve(current: state(98, 95, "in", "1:05 - 4th"), incoming: state(96, 95, "in", "0:50 - 4th")))
        XCTAssertNotNil(resolve(current: state(2, 1, "in", "67'"), incoming: state(1, 1, "in", "70'")))
    }

    func test_resolveUpdate_sameMomentLowerScoreIsStale() {
        XCTAssertNil(resolve(current: state(98, 95, "in", "Q4"), incoming: state(96, 95, "in", "5:00 - 4th")))
        XCTAssertNil(resolve(current: state(3, 2, "in", nil), incoming: state(2, 2, "in", nil)))
        // A score that moved the other way is a different moment, not a stale one.
        XCTAssertNotNil(resolve(current: state(3, 2, "in", nil), incoming: state(2, 3, "in", nil)))
    }

    func test_resolveUpdate_soccerMinutes() {
        let pushed = state(1, 0, "in", "45'+2'")
        XCTAssertNil(resolve(current: pushed, incoming: state(0, 0, "in", "38'")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(1, 0, "in", "HT")))
        XCTAssertNil(resolve(current: state(1, 0, "in", "HT"), incoming: pushed))
        XCTAssertNotNil(resolve(current: state(1, 0, "in", "HT"), incoming: state(1, 0, "in", "46'")))
    }

    func test_resolveUpdate_baseballHalfInnings() {
        let pushed = state(4, 3, "in", "Bot 7th")
        XCTAssertNil(resolve(current: pushed, incoming: state(4, 3, "in", "Top 7th")))
        XCTAssertNil(resolve(current: pushed, incoming: state(2, 3, "in", "End 6th")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(4, 3, "in", "End 7th")))
        XCTAssertNotNil(resolve(current: pushed, incoming: state(4, 3, "in", "Top 8th")))
    }

    func test_gameClockParsing() {
        typealias Clock = LiveActivityMatcher.GameClock
        XCTAssertEqual(Clock("5:32 - 4th"), Clock(kind: .periods, major: 4, minor: -332))
        XCTAssertEqual(Clock("12:34 - 2nd Half"), Clock(kind: .periods, major: 2, minor: -754))
        XCTAssertEqual(Clock("End of 2nd"), Clock(kind: .periods, major: 2, minor: 0))
        XCTAssertEqual(Clock("Q3"), Clock(kind: .periods, major: 3))
        XCTAssertEqual(Clock("1Q"), Clock(kind: .periods, major: 1))
        XCTAssertEqual(Clock("1:02 - 2OT"), Clock(kind: .periods, major: 102, minor: -62))
        XCTAssertEqual(Clock("SO"), Clock(kind: .periods, major: 200))
        XCTAssertEqual(Clock("Mid 3rd"), Clock(kind: .innings, major: 3, minor: 1))
        XCTAssertEqual(Clock("90'+4'"), Clock(kind: .minutes, major: 90, minor: 4))
        XCTAssertNil(Clock("Delayed"))
        XCTAssertNil(Clock(nil))
    }

    func test_isRegression_leavesRacesAndTennisAlone() {
        var current = state(2, 0, "in", "Lap 40/62")
        current.tennis = LiveActivityTennis(sets: [.init(home: 6, away: 4), .init(home: 3, away: 2)])
        var incoming = state(1, 0, "in", "Lap 20/62")
        incoming.tennis = current.tennis
        XCTAssertFalse(LiveActivityMatcher.isRegression(from: current, to: incoming))
    }
}
#endif
