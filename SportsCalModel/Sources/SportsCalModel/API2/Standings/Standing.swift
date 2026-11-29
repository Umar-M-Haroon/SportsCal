//
//  File.swift
//  
//
//  Created by Umar Haroon on 3/15/24.
//

import Foundation
public struct Standing: Codable {
    public init(id: Leagues, standings: StandingsResponse) {
        self.id = id
        self.standings = standings
    }
    
    public var id: Leagues
    public var standings: StandingsResponse

    /// No table: for leagues without a standings source.
    public static func empty(_ league: Leagues) -> Standing {
        Standing(id: league, standings: StandingsResponse(
            uid: nil, id: nil, name: league.leagueName, abbreviation: nil, children: [], seasons: []))
    }
}
