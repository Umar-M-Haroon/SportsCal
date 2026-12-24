//
//  AppTheme.swift
//  SportsCal
//

import Foundation

enum AppTheme: String, CaseIterable, Identifiable {
    case classic
    case ambient
    case efRemix

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return String(localized: "Classic")
        case .ambient: return String(localized: "Ambient")
        case .efRemix: return String(localized: "Modern")
        }
    }
}
