//
//  BoardGameCard.swift
//  SportsCal (iOS)
//

import SwiftUI
import SportsCalModel

extension EnvironmentValues {
    /// The board game shown in the Mac inspector; its card draws the selection ring.
    @Entry var boardSelectedGameID: String?
}

/// Inset of a board card's content. Applied by the content (the board row's button
/// label) rather than by `BoardGameCard`, so the card's margin is part of what you
/// can click.
enum BoardCardMetrics {
    static let contentPadding = CGSize(width: 12, height: 8)
}

struct BoardGameCard<Content: View>: View {
    var gameID: String? = nil
    let isFavorite: Bool
    let isLive: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.boardSelectedGameID) private var selectedGameID

    private var isSelected: Bool { gameID != nil && gameID == selectedGameID }

    var body: some View {
        content()
            // The shadow belongs to the (opaque) card shape, not to the whole card:
            // a shadow on the content renders every card offscreen to find its
            // alpha, on every scroll frame. It looks the same.
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.background)
                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            }
            // Selection only: live games already show a red clock and favorites a
            // star, so neither draws a border that reads as a selection.
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.appAccent, lineWidth: 2)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .padding(4)
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Whether a board scroll view (the live strip, the columns, the sideways board) is
/// moving. A plain static rather than observed state, so flipping it re-renders
/// nothing: hover handlers read it when they fire.
@MainActor
enum BoardScrollActivity {
    private static var scrolling: Set<UUID> = []

    static var isScrolling: Bool { !scrolling.isEmpty }

    fileprivate static func set(_ id: UUID, scrolling isScrolling: Bool) {
        if isScrolling {
            scrolling.insert(id)
        } else {
            scrolling.remove(id)
        }
    }
}

extension View {
    /// Reports this scroll view's motion to `BoardScrollActivity`.
    func tracksBoardScrolling() -> some View {
        modifier(BoardScrollTracking())
    }
}

private struct BoardScrollTracking: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                BoardScrollActivity.set(id, scrolling: phase.isScrolling)
            }
            .onDisappear { BoardScrollActivity.set(id, scrolling: false) }
    }
}
