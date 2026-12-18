//
//  AppLink.swift
//  SportsCalModel
//
//  The app's links: the `scoreline://` scheme (widgets, Live Activities, App Store
//  in-app events), the older `sportscal://` one, and universal links on the web host.
//  Pure, so the widget extension can build them and tests can parse them.
//

import Foundation

/// Where a link opens.
public enum AppLinkRoute: Equatable, Sendable {
    /// A game's detail. `fixture` finds it when `id` is one the app doesn't hold (a live
    /// game's ESPN id once it has left the live feed, or the other way round).
    case game(id: String, fixture: GameLinkFixture?)
    /// Browse › Fantasy (the Fantasy sidebar item on the Mac).
    case fantasy
    case worldCupBracket
    /// A league's playoff bracket (`Leagues` raw value: the NFL, the College Football
    /// Playoff), from the Playoff Picture widget.
    case playoffBracket(league: Int)
}

/// The teams (and, when known, league and start) of a linked game.
public struct GameLinkFixture: Equatable, Sendable {
    public var home: String
    public var away: String
    public var league: String?
    public var kickoff: Date?

    public init(home: String, away: String, league: String? = nil, kickoff: Date? = nil) {
        self.home = home
        self.away = away
        self.league = league
        self.kickoff = kickoff
    }

    public init(_ game: Game) {
        self.init(home: game.strHomeTeam, away: game.strAwayTeam, league: game.idLeague,
                  kickoff: game.isoDate ?? game.strTimestamp.flatMap(DateParsers.parse))
    }

    /// Notification payload keys, beside `eventID` (the server's `AlertPayload` and the
    /// app's local reminders write them). `kickoff` is Unix seconds.
    public enum PayloadKey {
        public static let home = "home"
        public static let away = "away"
        public static let league = "league"
        public static let kickoff = "kickoff"
    }

    /// The fixture a notification carries, if it has both teams. Pushes from a server that
    /// predates these keys have none.
    public init?(payload: [AnyHashable: Any]) {
        func string(_ key: String) -> String? {
            (payload[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let home = string(PayloadKey.home), let away = string(PayloadKey.away) else { return nil }
        let seconds = (payload[PayloadKey.kickoff] as? NSNumber)?.doubleValue
            ?? (payload[PayloadKey.kickoff] as? String).flatMap(Double.init)
        self.init(home: home, away: away, league: string(PayloadKey.league),
                  kickoff: seconds.map(Date.init(timeIntervalSince1970:)))
    }

    /// The keys to put in a notification's `userInfo`.
    public var payload: [String: Any] {
        var payload: [String: Any] = [PayloadKey.home: home, PayloadKey.away: away]
        if let league, !league.isEmpty { payload[PayloadKey.league] = league }
        if let kickoff { payload[PayloadKey.kickoff] = Int(kickoff.timeIntervalSince1970) }
        return payload
    }

    func matches(_ game: Game) -> Bool {
        if let league, !league.isEmpty, let other = game.idLeague, !other.isEmpty, league != other { return false }
        return game.strHomeTeam.caseInsensitiveCompare(home) == .orderedSame
            && game.strAwayTeam.caseInsensitiveCompare(away) == .orderedSame
    }
}

public enum AppLink {
    /// The scheme the app registers (Info.plist `CFBundleURLTypes`) and builds links with.
    public static let scheme = "scoreline"
    /// Schemes the app opens: `sportscal://` is what widgets built before 3.6 still carry.
    public static let schemes: Set<String> = ["scoreline", "sportscal"]
    /// The universal-link host (`applinks:` entitlement).
    public static let webHost = "sportscal.app"

    public static let fantasyURL = URL(string: "\(scheme)://fantasy")!

    /// `scoreline://bracket/<leagueID>`: a league's playoff bracket.
    public static func bracketURL(league: Int) -> URL {
        URL(string: "\(scheme)://bracket/\(league)")!
    }

    /// `scoreline://game/<id>?home=…&away=…&league=…&t=<unix>`: the id, plus the fixture
    /// so the app can find the game under its other id.
    public static func gameURL(id: String, fixture: GameLinkFixture? = nil) -> URL? {
        guard !id.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "game"
        components.path = "/" + id
        if let fixture {
            var items = [URLQueryItem(name: "home", value: fixture.home),
                         URLQueryItem(name: "away", value: fixture.away)]
            if let league = fixture.league, !league.isEmpty { items.append(URLQueryItem(name: "league", value: league)) }
            if let kickoff = fixture.kickoff { items.append(URLQueryItem(name: "t", value: String(Int(kickoff.timeIntervalSince1970)))) }
            components.queryItems = items
        }
        return components.url
    }

    /// A game's link, carrying its fixture. Nil for a game without an id.
    public static func gameURL(for game: Game) -> URL? {
        guard let id = game.idEvent else { return nil }
        return gameURL(id: id, fixture: GameLinkFixture(game))
    }

    /// The route for a link, or nil if it isn't one of ours. The host of a universal link
    /// isn't checked: the system only delivers links for our associated domain.
    public static func parse(_ url: URL) -> AppLinkRoute? {
        let scheme = url.scheme?.lowercased() ?? ""
        var parts = url.pathComponents.filter { $0 != "/" }
        if schemes.contains(scheme) {
            // scoreline://game/123 has host "game" and path "/123".
            if let host = url.host, !host.isEmpty { parts.insert(host, at: 0) }
        } else if scheme != "https" && scheme != "http" {
            return nil
        }
        guard let first = parts.first?.lowercased() else { return nil }
        switch first {
        case "g", "game":
            guard parts.count >= 2, !parts[1].isEmpty else { return nil }
            return .game(id: parts[1], fixture: fixture(from: url))
        case "wc":
            guard parts.count >= 2, parts[1] == "bracket" else { return nil }
            return .worldCupBracket
        case "fantasy":
            return .fantasy
        case "bracket":
            guard parts.count >= 2, let league = Int(parts[1]) else { return nil }
            return .playoffBracket(league: league)
        default:
            return nil
        }
    }

    private static func fixture(from url: URL) -> GameLinkFixture? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let home = value("home"), let away = value("away") else { return nil }
        let kickoff = value("t").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        return GameLinkFixture(home: home, away: away, league: value("league"), kickoff: kickoff)
    }
}

/// Finds the game a link, notification or Live Activity names. The live feed carries ESPN
/// ids and the schedule TheSportsDB ids, so an id alone misses a live game's schedule row
/// once it has finished (and a schedule id misses the live copy): the fixture finds it.
public enum GameLinkResolver {
    /// How far from the expected start a same-teams row still counts as this game.
    static let window: TimeInterval = 6 * 60 * 60

    public static func game(id: String, fixture: GameLinkFixture?, live: [Game], schedule: [Game],
                            now: Date = Date()) -> Game? {
        if let match = live.first(where: { $0.id == id }) ?? schedule.first(where: { $0.idEvent == id }) {
            return match
        }
        guard let fixture else { return nil }
        // A live copy of the same teams is the game (the live feed holds each fixture once).
        if let match = live.first(where: fixture.matches) { return match }
        // Otherwise the schedule row nearest the expected start (else now: an activity or
        // a live alert is about a game being played).
        let target = fixture.kickoff ?? now
        return schedule
            .filter(fixture.matches)
            .compactMap { game -> (game: Game, gap: TimeInterval)? in
                guard let kickoff = game.isoDate ?? game.strTimestamp.flatMap(DateParsers.parse) else { return nil }
                return (game, abs(kickoff.timeIntervalSince(target)))
            }
            .filter { $0.gap <= window }
            .min { $0.gap < $1.gap }?
            .game
    }
}
