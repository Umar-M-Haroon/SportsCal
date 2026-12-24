//
//  AppAccent.swift
//  SportsCal
//
//  The Themes (Pro) accent palette, plus the one shared reader every target
//  uses to find the accent the user is actually entitled to.
//
//  Compiled into the iOS/Mac app, SportsWidgetExtension, the Watch app and the
//  Watch widgets, so it must stay free of app-only types (no SubscriptionManager,
//  no design tokens). The app owns the selection (`ThemeStore`) and publishes the
//  *effective* accent — already resolved for Pro status and the team/custom
//  source — as one integer in shared defaults. Everything else only reads it.
//

import SwiftUI

/// A selectable accent. `systemBlue` is the default look and the fallback when
/// Pro lapses; `team` and `custom` resolve to a stored color.
enum AppAccent: String, CaseIterable, Identifiable, Sendable {
    case systemBlue
    case pitchGreen
    case gridironOrange
    case ice
    case crimson
    case gold
    case purple
    case teal
    case pink
    case graphite
    case mint
    case team
    case custom

    var id: String { rawValue }

    /// The fixed swatches, in picker order (`team` and `custom` have their own rows).
    static let curated: [AppAccent] = [
        .systemBlue, .pitchGreen, .gridironOrange, .ice, .crimson, .gold,
        .purple, .teal, .pink, .graphite, .mint,
    ]

    var displayName: String {
        switch self {
        case .systemBlue:     return String(localized: "System Blue")
        case .pitchGreen:     return String(localized: "Pitch Green")
        case .gridironOrange: return String(localized: "Gridiron Orange")
        case .ice:            return String(localized: "Ice")
        case .crimson:        return String(localized: "Crimson")
        case .gold:           return String(localized: "Gold")
        case .purple:         return String(localized: "Purple")
        case .teal:           return String(localized: "Teal")
        case .pink:           return String(localized: "Pink")
        case .graphite:       return String(localized: "Graphite")
        case .mint:           return String(localized: "Mint")
        case .team:           return String(localized: "Team Colors")
        case .custom:         return String(localized: "Custom")
        }
    }

    /// sRGB hex for a curated accent. Nil for `systemBlue` (the asset-catalog
    /// accent, which adapts to dark mode) and for `team` / `custom`.
    var curatedHex: Int? {
        switch self {
        case .systemBlue:     return nil
        case .pitchGreen:     return 0x1F9D55
        case .gridironOrange: return 0xE8731A
        case .ice:            return 0x4FB3D9
        case .crimson:        return 0xD0263E
        case .gold:           return 0xD4A017
        case .purple:         return 0x8A4FD8
        case .teal:           return 0x14A3A3
        case .pink:           return 0xE84393
        case .graphite:       return 0x6B7280
        case .mint:           return 0x3CCFAA
        case .team, .custom:  return nil
        }
    }

    /// Swatch color for a curated accent (`systemBlue` renders as the app accent).
    var swatch: Color {
        curatedHex.map(Color.init(accentHex:)) ?? .accentColor
    }
}

/// Keys and the shared read path for the published accent.
enum AppAccentReader {
    /// App-group suite shared by the app and its widget extension. The Watch has
    /// no app group; it mirrors the value into its standard defaults via
    /// WatchConnectivity, so on watchOS the reader looks there instead.
    static let suiteName = "group.Komodo.SportsCal"

    /// The effective accent as 0xRRGGBB, or absent for the default (system blue).
    /// Written only by the app (`ThemeStore`), after applying the Pro gate.
    static let effectiveHexKey = "theme.effectiveAccentHex"

    static var sharedDefaults: UserDefaults? {
        #if os(watchOS)
        return .standard
        #else
        return UserDefaults(suiteName: suiteName)
        #endif
    }

    /// The published accent hex, or nil for the default look.
    static func effectiveHex(in defaults: UserDefaults? = sharedDefaults) -> Int? {
        guard let defaults, defaults.object(forKey: effectiveHexKey) != nil else { return nil }
        let value = defaults.integer(forKey: effectiveHexKey)
        return value >= 0 ? value : nil
    }

    /// The effective Live Activity style (`LiveActivityStyle.rawValue`), absent for the
    /// standard card. Written only by the app (`ThemeStore`), after the Pro gate.
    static let effectiveLiveActivityStyleKey = "theme.effectiveLiveActivityStyle"

    /// The published Live Activity style; `.standard` when none is (free, or unset).
    static func liveActivityStyle(in defaults: UserDefaults? = sharedDefaults) -> LiveActivityStyle {
        defaults?.string(forKey: effectiveLiveActivityStyleKey).flatMap(LiveActivityStyle.init(rawValue:)) ?? .standard
    }

    /// The published accent, or nil for the default (callers fall back to
    /// `Color.accentColor`, which keeps the untouched default look).
    static func effectiveColor(in defaults: UserDefaults? = sharedDefaults) -> Color? {
        effectiveHex(in: defaults).map(Color.init(accentHex:))
    }
}

extension Color {
    /// 0xRRGGBB → sRGB color.
    nonisolated init(accentHex hex: Int) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// How the Lock Screen Live Activity card is drawn (Pro, alongside Themes). A per-device
/// preference the widget reads from app-group defaults, never part of the activity's
/// state, so server pushes and running activities don't change. The Watch/CarPlay card
/// keeps its own layout in every style; Momentum also restyles StandBy and the island.
/// Races, golf and tennis keep their own cards in every style.
enum LiveActivityStyle: String, CaseIterable, Identifiable, Sendable {
    /// The free card: logos, names, team-colour wash.
    case standard
    /// Broadcast score strip: team-colour slabs, clock chip, ticker line.
    case scorebug
    /// Codes and scores only, a hairline in the leader's colour.
    case minimal
    /// The game so far as a sparkline: win probability, else the score margin.
    case momentum
    /// The whole card split between the two teams' colours.
    case teamColours

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .scorebug: return String(localized: "Scorebug")
        case .minimal: return String(localized: "Minimal")
        case .momentum: return String(localized: "Momentum")
        case .teamColours: return String(localized: "Team Colours")
        }
    }

    var blurb: String {
        switch self {
        case .standard: return String(localized: "Logos, names and a team-colour wash.")
        case .scorebug: return String(localized: "A TV-style score strip in team colours.")
        case .minimal: return String(localized: "Just codes and scores, calm next to notifications.")
        case .momentum: return String(localized: "How the game has swung, as win probability or the lead over time.")
        case .teamColours: return String(localized: "The whole card in both teams' colours.")
        }
    }
}
