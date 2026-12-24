//
//  BracketTreeView.swift
//  SportsCal
//
//  The shared bracket drawing used by the World Cup knockout bracket and the NFL / CFP
//  playoff brackets: one column per round, each column's cells spread evenly over the
//  same height, with elbow connectors from a cell to the cell it feeds in the next
//  column. A column with half as many cells sits each cell between its two feeders; a
//  column with as many cells (the CFP's first round → quarterfinals) gets straight
//  lines. The connector geometry is analytic, so no GeometryReader is needed.
//
//  `BracketMatchCell` is the card both brackets draw in each slot.
//

import SwiftUI
import SportsCalModel

/// A bracket column: its round's name, dates, and how many cells it holds.
struct BracketColumn {
    var title: String
    /// A second header line: the round's dates.
    var subtitle: String? = nil
    var count: Int
}

/// One connector: display row `from` in a column to display row `to` in the next.
struct BracketLink: Hashable {
    var from: Int
    var to: Int
}

struct BracketTreeView<Cell: View>: View {
    typealias Column = BracketColumn
    typealias Link = BracketLink

    let columns: [Column]
    /// `links[c]` joins column `c` to column `c + 1`.
    let links: [[Link]]
    var cardWidth: CGFloat = 196
    /// Height of one slot in the tallest column.
    var unitSlot: CGFloat = 132
    var connectorWidth: CGFloat = 52
    var accent: Color
    /// False: no round titles above the columns (the share card's lower half, under
    /// the same columns already titled above it).
    var showsHeaders: Bool = true
    /// Rounds run right to left (the right half of a full tournament bracket).
    var mirrored: Bool = false
    @ViewBuilder let cell: (_ column: Int, _ row: Int) -> Cell

    private var headerHeight: CGFloat { showsHeaders ? 30 : 0 }
    private var headerGap: CGFloat { showsHeaders ? 12 : 0 }

    private var headerBlock: CGFloat {
        guard showsHeaders else { return 0 }
        return columns.contains { $0.subtitle != nil } ? headerHeight + 16 : headerHeight
    }

    /// How far below the tree's top its first slot starts (headers and their gap), so
    /// views beside the tree can line up with its rows.
    static func slotsTop(columns: [Column], showsHeaders: Bool = true) -> CGFloat {
        guard showsHeaders else { return 0 }
        return (columns.contains { $0.subtitle != nil } ? 46 : 30) + 12
    }

    /// Every column fills the same height, so slots stay aligned.
    var totalHeight: CGFloat {
        CGFloat(max(columns.map(\.count).max() ?? 1, 1)) * unitSlot
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(displayOrder, id: \.self) { position in
                let index = mirrored ? columns.count - 1 - position : position
                columnView(columns[index], index: index)
                if position < columns.count - 1 {
                    Color.clear.frame(width: connectorWidth, height: headerBlock + headerGap + totalHeight)
                }
            }
        }
        // Connectors render behind the cards, so elbows never draw over card chrome.
        .background(alignment: .topLeading) { connectorCanvas }
    }

    private var displayOrder: [Int] { Array(columns.indices) }

    private func columnView(_ column: Column, index: Int) -> some View {
        let slot = totalHeight / CGFloat(max(column.count, 1))
        return VStack(spacing: headerGap) {
            if showsHeaders {
                VStack(spacing: 2) {
                    Text(column.title.uppercased())
                        .font(.appFootnote)
                        .foregroundStyle(accent)
                        // `lineLimit(1)` alone doesn't stop a long title widening the
                        // column; truncation plus the fixed width does.
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = column.subtitle {
                        Text(subtitle)
                            .font(.appCaption)
                            .foregroundStyle(Color.appInkFaint)
                            .lineLimit(1)
                    }
                }
                .frame(width: cardWidth)
                .frame(height: headerBlock, alignment: .bottom)
            }
            VStack(spacing: 0) {
                ForEach(0..<column.count, id: \.self) { row in
                    cell(index, row)
                        .frame(width: cardWidth, height: slot)   // centers the card in its slot
                }
            }
            .frame(height: totalHeight)
        }
        // Each column MUST be exactly cardWidth: the connector layer computes every
        // elbow from `cardWidth` and `connectorWidth` alone.
        .frame(width: cardWidth)
    }

    private var connectorCanvas: some View {
        let columns = self.columns
        let links = self.links
        let yOffset = headerBlock + headerGap
        let totalHeight = self.totalHeight
        let cardWidth = self.cardWidth
        let connectorWidth = self.connectorWidth
        let stroke = accent.opacity(0.4)
        let mirrored = self.mirrored
        return Canvas { ctx, _ in
            for c in links.indices where c + 1 < columns.count {
                let slotL = totalHeight / CGFloat(max(columns[c].count, 1))
                let slotR = totalHeight / CGFloat(max(columns[c + 1].count, 1))
                // Mirrored, column c sits at position n-1-c and feeds the one to its left.
                let position = mirrored ? CGFloat(columns.count - 1 - c) : CGFloat(c)
                let cardLeft = position * (cardWidth + connectorWidth)
                let cardRight = mirrored ? cardLeft : cardLeft + cardWidth
                let nextCardLeft = mirrored ? cardLeft - connectorWidth : cardRight + connectorWidth
                let midX = (cardRight + nextCardLeft) / 2
                for link in links[c] {
                    let fromY = yOffset + slotL * (CGFloat(link.from) + 0.5)
                    let toY = yOffset + slotR * (CGFloat(link.to) + 0.5)
                    var path = Path()
                    path.move(to: CGPoint(x: cardRight, y: fromY))
                    path.addLine(to: CGPoint(x: midX, y: fromY))
                    path.addLine(to: CGPoint(x: midX, y: toY))
                    path.addLine(to: CGPoint(x: nextCardLeft, y: toY))
                    ctx.stroke(path, with: .color(stroke), lineWidth: 1.5)
                }
            }
        }
        .frame(width: CGFloat(columns.count) * (cardWidth + connectorWidth),
               height: yOffset + totalHeight, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

// MARK: - Cell

/// One match in a bracket: a status line, two team lines, and an optional footer.
struct BracketMatchCell: View {
    struct Side {
        var name: String
        var badge: String?
        var score: String?
        var isWinner: Bool
        var isResolved: Bool
        var isProjected: Bool
        /// Playoff seed, shown before the name.
        var seed: Int? = nil
        /// A quiet trailing note when there's no score: the team's record.
        var detail: String? = nil
    }

    enum Status {
        case live(String)
        case final(String?)   // optional aggregate / penalties text
        case upcoming(Date)
        /// The day is known, not the kickoff time.
        case upcomingDay(Date)
        case bye
        case tbd
    }

    struct Model {
        var home: Side
        var away: Side
        var status: Status
        var venue: String?
        /// Chronological match number within its round ("Game 11") — the same number
        /// later rounds use to reference this match, so progression is traceable.
        var number: Int?
        /// A label at the right of the status line ("AFC", "Rose Bowl"); wins over `number`.
        var caption: String? = nil
    }

    let model: Model
    /// Nil: as wide as offered (list rows).
    var width: CGFloat? = 196
    var accent: Color = .app(.soccer)
    /// What a finished match says: "FULL TIME" for soccer, "FINAL" elsewhere.
    var finalLabel: String = "FULL TIME"
    /// The badge's stand-in symbol while there's no logo.
    var fallbackSymbol: String = "soccerball"

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                statusRow
                if let caption = model.caption ?? model.number.map({ "Game \($0)" }) {
                    Spacer(minLength: 4)
                    Text(caption)
                        .font(.appCaption)
                        .foregroundStyle(Color.appInkFaint)
                        .lineLimit(1)
                }
            }
            sideRow(model.home)
            if case .bye = model.status {
                Text("First-round bye")
                    .font(.appCaption)
                    .foregroundStyle(Color.appInkFaint)
                    .frame(height: 22)
            } else {
                sideRow(model.away)
            }
            if let venue = model.venue, !venue.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "mappin.and.ellipse").font(.system(size: 9))
                    Text(venue).lineLimit(1)
                }
                .font(.appCaption)
                .foregroundStyle(Color.appInkFaint)
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .appCard(fill: Color.appAlt)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusRow: some View {
        switch model.status {
        case .live(let period):
            LiveTag(period: period)
        case .final(let aggregate):
            HStack(spacing: 6) {
                Text(finalLabel).font(.appFootnote).foregroundStyle(Color.appInkFaint)
                if let aggregate, !aggregate.isEmpty {
                    Text(aggregate).font(.appCaption).foregroundStyle(accent)
                }
            }
        case .upcoming(let date):
            Text(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                .font(.appCaption)
                .lineLimit(1)
                .layoutPriority(1)
                .foregroundStyle(Color.appInkFaint)
        case .upcomingDay(let date):
            Text(date.formatted(Self.dayOnly))
                .font(.appCaption)
                .foregroundStyle(Color.appInkFaint)
        case .bye:
            Text("BYE").font(.appFootnote).foregroundStyle(Color.appInkFaint)
        case .tbd:
            Text("TBD").font(.appCaption).foregroundStyle(Color.appInkFaint)
        }
    }

    private func sideRow(_ side: Side) -> some View {
        HStack(spacing: .appSpace2) {
            WCBadge(url: side.badge, size: 22, fallbackSymbol: side.isResolved || side.isProjected ? fallbackSymbol : "questionmark.circle")
            if let seed = side.seed {
                Text("\(seed)")
                    .font(.appCaption)
                    .monospacedDigit()
                    .foregroundStyle(Color.appInkFaint)
                    .frame(minWidth: 18, alignment: .trailing)
            }
            Text(side.name)
                .font(.appCallout)
                .fontWeight(side.isWinner ? .bold : .regular)
                .italic(side.isProjected)
                .foregroundStyle(color(for: side))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let score = side.score, !score.isEmpty {
                Text(score)
                    .font(.appCallout)
                    .monospacedDigit()
                    .fontWeight(side.isWinner ? .bold : .regular)
                    .foregroundStyle(side.isWinner ? accent : Color.appInk)
            } else if let detail = side.detail, !detail.isEmpty {
                Text(detail)
                    .font(.appCaption)
                    .monospacedDigit()
                    .foregroundStyle(Color.appInkFaint)
            }
        }
    }

    /// ESPN dates a game with no kickoff time at midnight Eastern ("…T05:00Z"), so the
    /// day reads in Eastern time — local time would show the day before out west.
    static let dayOnly: Date.FormatStyle = {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return style
    }()

    private func color(for side: Side) -> Color {
        if side.isProjected { return Color.appInkSoft }
        if !side.isResolved { return Color.appInkFaint }
        return side.isWinner ? accent : Color.appInk
    }
}
