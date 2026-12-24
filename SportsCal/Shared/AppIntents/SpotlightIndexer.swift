//
//  SpotlightIndexer.swift
//  SportsCal
//
//  Indexes games and favorite teams in CoreSpotlight for system-wide search.
//

import CoreSpotlight
import SportsCalModel
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import os

enum SpotlightIndexer {
    private static let domainGames = "com.sportscal.games"
    private static let domainTeams = "com.sportscal.teams"
    private static let domainDates = "com.sportscal.dates"
    private static let domainInjuries = "com.sportscal.injuries"
    private static let injuryPrefix = "injury-"

    #if canImport(UIKit)
    private static var thumbnailCache: [SportType: Data] = [:]

    private static func thumbnail(for sport: SportType) -> Data? {
        if let cached = thumbnailCache[sport] { return cached }

        let size = CGSize(width: 60, height: 60)
        let renderer = UIGraphicsImageRenderer(size: size)
        let data = renderer.pngData { context in
            // Draw filled circle with sport color
            let uiColor = UIColor(sport.color)
            uiColor.setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))

            // Draw SF Symbol centered in white
            let config = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
            if let symbol = UIImage(systemName: sport.systemImage, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let symbolSize = symbol.size
                let origin = CGPoint(
                    x: (size.width - symbolSize.width) / 2,
                    y: (size.height - symbolSize.height) / 2
                )
                symbol.draw(at: origin)
            }
        }
        thumbnailCache[sport] = data
        return data
    }
    #endif

    /// Indexes upcoming games in CoreSpotlight.
    /// Call after schedule data refreshes or sport filters change.
    static func indexGames(_ games: [Game], favorites: Set<String> = [], suggestedTeams: Set<String> = []) {
        let items: [CSSearchableItem] = games.compactMap { game in
            guard let eventID = game.idEvent else { return nil }

            let attributes = CSSearchableItemAttributeSet(contentType: .content)

            // Use tournament/event name for individual sports
            if game.isIndividualSport {
                attributes.title = game.strHomeTeam
            } else {
                attributes.title = String(localized: "\(game.strAwayTeam) at \(game.strHomeTeam)")
            }

            // Build description with date and sport info
            var descParts: [String] = []
            if let date = game.standardDate {
                descParts.append(date.formatted(.dateTime.month().day().hour().minute()))
            }

            var sport: SportType?
            if let leagueStr = game.idLeague,
               let intLeague = Int(leagueStr),
               let league = Leagues(rawValue: intLeague) {
                sport = SportType(league: league)
                descParts.append(sport!.capitalized)
            }

            // Add leaderboard info for individual sports
            if game.isRace {
                let leaders = game.resolvedLeaderboard.prefix(3)
                if !leaders.isEmpty {
                    // `score` reads "P1" for races.
                    let leaderStr = leaders.map { "\($0.name) \($0.score)" }.joined(separator: ", ")
                    descParts.append(leaderStr)
                }
            } else if game.isIndividualSport {
                let leaders = game.leaderboard.prefix(3)
                if !leaders.isEmpty {
                    let leaderStr = leaders.map { "\($0.name) \($0.score)" }.joined(separator: ", ")
                    descParts.append("Leader: \(leaderStr)")
                }
            }

            attributes.contentDescription = descParts.joined(separator: " • ")

            // Keywords for better search matching
            var keywords = [
                game.strHomeTeam,
                game.strAwayTeam,
                game.strLeague ?? ""
            ].filter { !$0.isEmpty }

            if let sport {
                keywords.append(sport.displayName)
                keywords.append(sport.capitalized)
            }
            attributes.keywords = keywords

            // Boost favorites in ranking
            if favorites.contains(game.strHomeTeam) || favorites.contains(game.strAwayTeam) {
                attributes.rankingHint = NSNumber(value: 1)
            } else if suggestedTeams.contains(game.strHomeTeam) || suggestedTeams.contains(game.strAwayTeam) {
                attributes.rankingHint = NSNumber(value: 0.75)
            }

            #if canImport(UIKit)
            if let sport {
                attributes.thumbnailData = thumbnail(for: sport)
            }
            #endif

            return CSSearchableItem(
                uniqueIdentifier: "game-\(eventID)",
                domainIdentifier: domainGames,
                attributeSet: attributes
            )
        }

        // Index date-based items for the next 7 days
        let dateItems = buildDateItems(from: games)

        let allItems = items + dateItems

        // Index in batches to avoid overwhelming Spotlight
        let batchSize = 100
        for startIndex in stride(from: 0, to: allItems.count, by: batchSize) {
            let endIndex = min(startIndex + batchSize, allItems.count)
            let batch = Array(allItems[startIndex..<endIndex])
            CSSearchableIndex.default().indexSearchableItems(batch) { error in
                if let error {
                    AppLogger.general.error("Spotlight indexing failed: \(error.localizedDescription)")
                }
            }
        }

        AppLogger.general.info("Spotlight: indexed \(items.count) games, \(dateItems.count) date items")
    }

    /// Builds date-aggregated Spotlight items for the next 7 days.
    private static func buildDateItems(from games: [Game]) -> [CSSearchableItem] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let weekFromNow = calendar.date(byAdding: .day, value: 7, to: today) else { return [] }

        // Group games by date
        var gamesByDate: [Date: [Game]] = [:]
        for game in games {
            guard let gameDate = game.standardDate else { continue }
            let dayStart = calendar.startOfDay(for: gameDate)
            guard dayStart >= today && dayStart < weekFromNow else { continue }
            gamesByDate[dayStart, default: []].append(game)
        }

        let dateFormatter = DateFormatter()
        dateFormatter.setLocalizedDateFormatFromTemplate("EEEEMMMd")
        let idFormatter = DateFormatter()
        idFormatter.dateFormat = "yyyy-MM-dd"
        // Hoisted out of the per-day loop: building a DateFormatter is expensive.
        let weekdaySymbols = dateFormatter.weekdaySymbols ?? DateFormatter().weekdaySymbols ?? []

        return gamesByDate.compactMap { (date, dayGames) -> CSSearchableItem? in
            guard !dayGames.isEmpty else { return nil }

            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            let count = dayGames.count
            let formattedDate = dateFormatter.string(from: date)
            attributes.title = String(localized: "\(count) games on \(formattedDate)")

            // Sport breakdown
            var sportCounts: [SportType: Int] = [:]
            for game in dayGames {
                guard let leagueStr = game.idLeague,
                      let intLeague = Int(leagueStr),
                      let league = Leagues(rawValue: intLeague) else { continue }
                let sport = SportType(league: league)
                sportCounts[sport, default: 0] += 1
            }
            let breakdown = sportCounts
                .sorted { $0.value > $1.value }
                .map { "\($0.value) \($0.key.displayName)" }
                .joined(separator: ", ")
            attributes.contentDescription = breakdown

            // Keywords
            let dayName = weekdaySymbols[calendar.component(.weekday, from: date) - 1]
            attributes.keywords = [dayName, formattedDate, "games", "schedule"]

            let dateID = idFormatter.string(from: date)
            return CSSearchableItem(
                uniqueIdentifier: "date-\(dateID)",
                domainIdentifier: domainDates,
                attributeSet: attributes
            )
        }
    }

    /// Indexes every known team in CoreSpotlight, boosting favorites in ranking.
    ///
    /// This is the single source of truth for the `domainTeams` index: it deletes and
    /// fully rebuilds it, so a favorites change reindexes the whole set (with updated
    /// boosts) rather than wiping non-favorites. Item identifiers stay `team-<name>`
    /// so `ContentView.handleSpotlightActivity` can resolve the tap back to a `Team`.
    static func indexAllTeams(_ teams: [Team], favorites: Set<String>) {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainTeams]) { _ in
            let items: [CSSearchableItem] = teams.compactMap { team in
                guard let name = team.strTeam, !name.isEmpty else { return nil }
                let isFavorite = favorites.contains(name)

                let attributes = CSSearchableItemAttributeSet(contentType: .content)
                attributes.title = name
                attributes.contentDescription = isFavorite ? String(localized: "Favorite team in Scoreline") : String(localized: "Team in Scoreline")

                var keywords = [name]
                if let short = team.strTeamShort, !short.isEmpty { keywords.append(short) }
                if let alternate = team.strAlternate {
                    keywords.append(contentsOf: alternate.components(separatedBy: ", ")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty })
                }
                attributes.keywords = keywords
                attributes.rankingHint = NSNumber(value: isFavorite ? 2 : 1)

                return CSSearchableItem(
                    uniqueIdentifier: "team-\(name)",
                    domainIdentifier: domainTeams,
                    attributeSet: attributes
                )
            }

            let batchSize = 100
            for startIndex in stride(from: 0, to: items.count, by: batchSize) {
                let endIndex = min(startIndex + batchSize, items.count)
                let batch = Array(items[startIndex..<endIndex])
                CSSearchableIndex.default().indexSearchableItems(batch) { error in
                    if let error {
                        AppLogger.general.error("Spotlight team indexing failed: \(error.localizedDescription)")
                    }
                }
            }
            AppLogger.general.info("Spotlight: indexed \(items.count) teams")
        }
    }

    /// Indexes everyone on the injury report, so searching "Jock Landale" in Spotlight
    /// shows "Out · Right ankle sprain · Back Sun, Dec 6". The user's teams rank first.
    @MainActor
    static func indexInjuries(_ injuries: [PlayerInjury], isFollowed: (PlayerInjury) -> Bool) {
        let items: [CSSearchableItem] = injuries.map { injury in
            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            attributes.title = injury.playerName
            attributes.contentDescription = [
                injury.teamName,
                InjuryText.status(injury),
                InjuryText.headline(injury),
                InjuryText.returnLine(injury)
            ].filter { !$0.isEmpty }.joined(separator: " · ")
            var keywords = [injury.playerName, injury.teamName, "injury", "injured", "injury report"]
            if let abbreviation = injury.teamAbbreviation { keywords.append(abbreviation) }
            if let bodyPart = injury.bodyPart { keywords.append(bodyPart) }
            keywords.append(InjuryText.leagueName(injury.league))
            attributes.keywords = keywords
            attributes.rankingHint = NSNumber(value: isFollowed(injury) ? 1 : 0.5)
            #if canImport(UIKit)
            attributes.thumbnailData = thumbnail(for: InjuryText.sport(injury))
            #endif
            let item = CSSearchableItem(
                uniqueIdentifier: injuryPrefix + injury.id + "|" + injury.playerName,
                domainIdentifier: domainInjuries,
                attributeSet: attributes
            )
            // Re-indexed on every feed refresh; anyone not refreshed in two days is off the report.
            item.expirationDate = Date().addingTimeInterval(2 * 24 * 3600)
            return item
        }
        // No delete-then-add: that completion handler doesn't always fire, which left
        // the domain empty. Same IDs overwrite in place, and players who come off the
        // report expire on their own.
        let index = CSSearchableIndex.default()
        for start in stride(from: 0, to: items.count, by: 100) {
            let batch = Array(items[start..<min(start + 100, items.count)])
            index.indexSearchableItems(batch) { error in
                if let error {
                    AppLogger.general.error("Spotlight injury indexing failed: \(error.localizedDescription)")
                }
            }
        }
        AppLogger.general.info("Spotlight: indexed \(items.count) injuries")
    }

    /// The injury id and player name from a tapped Spotlight item, if it is one.
    static func injury(fromIdentifier identifier: String) -> (id: String, name: String)? {
        guard identifier.hasPrefix(injuryPrefix) else { return nil }
        let rest = identifier.dropFirst(injuryPrefix.count)
        guard let bar = rest.firstIndex(of: "|") else { return (String(rest), "") }
        return (String(rest[..<bar]), String(rest[rest.index(after: bar)...]))
    }

    /// Removes all SportsCal items from the Spotlight index.
    static func deleteAll() {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainGames, domainTeams, domainDates, domainInjuries]) { error in
            if let error {
                AppLogger.general.error("Spotlight delete failed: \(error.localizedDescription)")
            }
        }
    }
}
