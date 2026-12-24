//
//  GolfGlossaryView.swift
//  SportsCal
//
//  Created by Umar Haroon on 4/12/26.
//

import SwiftUI

/// A popover explaining common golf terms used in the scorecard and tournament views.
struct GolfGlossaryView: View {
    @Environment(\.dismiss) private var dismiss

    private let terms: [(term: String, definition: String)] = [
        (String(localized: "Par"), String(localized: "The expected number of strokes for a hole or course. A \"par 4\" means a skilled golfer should complete the hole in 4 strokes.")),
        (String(localized: "Birdie"), String(localized: "One stroke under par (e.g., 3 on a par 4). Shown in green.")),
        (String(localized: "Eagle"), String(localized: "Two strokes under par (e.g., 3 on a par 5). Shown in teal.")),
        (String(localized: "Ace / Hole-in-One"), String(localized: "Completing a hole in a single stroke. Shown in gold.")),
        (String(localized: "Bogey"), String(localized: "One stroke over par (e.g., 5 on a par 4). Shown in orange/red.")),
        (String(localized: "Double Bogey+"), String(localized: "Two or more strokes over par. Shown in dark red.")),
        (String(localized: "OUT"), String(localized: "The front nine — holes 1 through 9. Named because you're heading \"out\" from the clubhouse.")),
        (String(localized: "IN"), String(localized: "The back nine — holes 10 through 18. Named because you're heading back \"in\" to the clubhouse.")),
        (String(localized: "TOT"), String(localized: "Total strokes for the round (OUT + IN).")),
        (String(localized: "Thru"), String(localized: "How many holes a player has completed in the current round. \"F\" means finished.")),
        (String(localized: "E"), String(localized: "Even par — the player's score matches the expected score exactly.")),
        (String(localized: "Cut"), String(localized: "After round 2, only the top ~50 players advance. The rest are \"cut\" and eliminated.")),
        (String(localized: "FW (Fairways)"), String(localized: "How many fairways the player hit off the tee, shown as a fraction (e.g., 9/14).")),
        (String(localized: "GIR (Greens in Regulation)"), String(localized: "How many greens the player reached in the expected number of strokes.")),
        ("-5, +2", String(localized: "Score relative to par. Negative is good (under par), positive is bad (over par).")),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(terms, id: \.term) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.term)
                            .font(.subheadline.bold())
                        Text(item.definition)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("Golf Terms")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 480, idealHeight: 560)
        #endif
    }
}
