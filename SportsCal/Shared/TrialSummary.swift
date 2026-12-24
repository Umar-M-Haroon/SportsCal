//
//  TrialSummary.swift
//  SportsCal
//
//  "Here's what Pro did for you": shown once, a few days before a free trial
//  ends, with what this device counted during the trial (alerts delivered,
//  reminders set, Live Activities, themes tried) and, plainly, the date the
//  trial ends and the price it renews at. Dismissible, never blocking, and it
//  links straight to the system's subscription management so cancelling is as
//  easy as keeping it.
//
//  Everything here is local: the counts live in UserDefaults on this device and
//  are never sent anywhere.
//

import SwiftUI
import RevenueCat
import UserNotifications
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

// MARK: - Local usage ledger

/// On-device tally of Pro-ish moments, kept as `id → first-seen time` per kind so
/// the same notification or activity seen twice counts once. Pruned to the last
/// `retention` and capped, so it never grows unbounded.
enum ProUsageLedger {
    enum Kind: String, CaseIterable {
        case alert
        case reminder
        case liveActivity
        case theme
    }

    static let retention: TimeInterval = 60 * 86_400
    static let cap = 500

    private static func key(_ kind: Kind) -> String { "proUsage.\(kind.rawValue)" }

    static func note(_ kind: Kind, id: String, at date: Date = .now, defaults: UserDefaults = .standard) {
        var entries = defaults.dictionary(forKey: key(kind)) as? [String: Double] ?? [:]
        guard entries[id] == nil else { return }
        let cutoff = date.timeIntervalSince1970 - retention
        entries = entries.filter { $0.value >= cutoff }
        if entries.count >= cap, let oldest = entries.min(by: { $0.value < $1.value })?.key {
            entries.removeValue(forKey: oldest)
        }
        entries[id] = date.timeIntervalSince1970
        defaults.set(entries, forKey: key(kind))
    }

    static func count(_ kind: Kind, since start: Date, defaults: UserDefaults = .standard) -> Int {
        let entries = defaults.dictionary(forKey: key(kind)) as? [String: Double] ?? [:]
        let from = start.timeIntervalSince1970
        return entries.values.filter { $0 >= from }.count
    }

    /// A notification the app saw: presented in the foreground, tapped, or still
    /// sitting in Notification Center at a foreground.
    static func noteAlert(_ notification: UNNotification) {
        note(.alert, id: notification.request.identifier, at: notification.date)
    }

    /// Picks up what happened while the app was in the background: notifications
    /// still in Notification Center (ones swiped away before the next launch are
    /// missed, so the count is a floor) and Live Activities on screen.
    static func observeForeground() {
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            DispatchQueue.main.async {
                for notification in delivered { noteAlert(notification) }
            }
        }
        #if canImport(ActivityKit) && os(iOS)
        for activity in Activity<LiveSportActivityAttributes>.activities {
            note(.liveActivity, id: activity.id)
        }
        #endif
    }
}

// MARK: - Trial state

/// The Pro entitlement while it is in a free trial, from RevenueCat's CustomerInfo.
struct TrialStatus: Equatable, Sendable {
    var startDate: Date
    var endDate: Date
    var willRenew: Bool
    var productIdentifier: String

    init?(_ entitlement: EntitlementInfo?) {
        guard let entitlement, entitlement.isActive, entitlement.periodType == .trial,
              let end = entitlement.expirationDate,
              let start = entitlement.latestPurchaseDate ?? entitlement.originalPurchaseDate else { return nil }
        self.init(startDate: start, endDate: end, willRenew: entitlement.willRenew,
                  productIdentifier: entitlement.productIdentifier)
    }

    init(startDate: Date, endDate: Date, willRenew: Bool, productIdentifier: String) {
        self.startDate = startDate
        self.endDate = endDate
        self.willRenew = willRenew
        self.productIdentifier = productIdentifier
    }
}

/// What the sheet shows. Built just before presenting.
struct TrialSummary: Equatable, Identifiable {
    var trial: TrialStatus
    var alerts: Int
    var reminders: Int
    var liveActivities: Int
    var themes: Int
    /// "$9.99/year", or nil when the product couldn't be loaded.
    var renewalPrice: String?

    var id: Date { trial.endDate }
    var isEmpty: Bool { alerts + reminders + liveActivities + themes == 0 }

    static func counted(for trial: TrialStatus, renewalPrice: String?, defaults: UserDefaults = .standard) -> TrialSummary {
        let since = trial.startDate
        return TrialSummary(
            trial: trial,
            alerts: ProUsageLedger.count(.alert, since: since, defaults: defaults),
            reminders: ProUsageLedger.count(.reminder, since: since, defaults: defaults),
            liveActivities: ProUsageLedger.count(.liveActivity, since: since, defaults: defaults),
            themes: ProUsageLedger.count(.theme, since: since, defaults: defaults),
            renewalPrice: renewalPrice
        )
    }
}

/// When to offer the summary. Pure, so tests can pin it.
enum TrialSummaryPolicy {
    static let shownKey = "trialSummary.shownForTrialEnd"

    /// The last stretch of the trial: the final 4 days of a 2-week trial (day 10
    /// on), scaled down for shorter trials, never for trials under 3 days.
    static func isInWindow(_ trial: TrialStatus, now: Date) -> Bool {
        let length = trial.endDate.timeIntervalSince(trial.startDate)
        let remaining = trial.endDate.timeIntervalSince(now)
        guard length >= 3 * 86_400, remaining > 0 else { return false }
        let lead = min(4 * 86_400, length * 0.3)
        return remaining <= lead
    }

    static func shouldOffer(_ trial: TrialStatus?, now: Date = .now, defaults: UserDefaults = .standard) -> Bool {
        guard let trial, isInWindow(trial, now: now) else { return false }
        return defaults.double(forKey: shownKey) != trial.endDate.timeIntervalSince1970
    }

    static func markShown(_ trial: TrialStatus, defaults: UserDefaults = .standard) {
        defaults.set(trial.endDate.timeIntervalSince1970, forKey: shownKey)
    }

    /// "$9.99/year" from the trial's product.
    @MainActor
    static func renewalPrice(for productIdentifier: String) async -> String? {
        let products = await SubscriptionManager.shared.purchases.products([productIdentifier])
        guard let product = products.first else { return nil }
        guard let period = product.subscriptionPeriod else { return product.localizedPriceString }
        let price = product.localizedPriceString
        let count = period.value
        switch period.unit {
        case .day: return count == 1 ? String(localized: "\(price)/day") : String(localized: "\(price) every \(count) days")
        case .week: return count == 1 ? String(localized: "\(price)/week") : String(localized: "\(price) every \(count) weeks")
        case .month: return count == 1 ? String(localized: "\(price)/month") : String(localized: "\(price) every \(count) months")
        case .year: return count == 1 ? String(localized: "\(price)/year") : String(localized: "\(price) every \(count) years")
        @unknown default: return price
        }
    }
}

// MARK: - Presentation

/// Offers the summary at launch and each foreground, once no other sheet is up.
/// A separate modifier keeps ContentView's body within the type checker's budget.
struct TrialSummaryTriggers: ViewModifier {
    let canPresent: () -> Bool
    let present: (TrialSummary) -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { consider(after: .seconds(3)) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { consider(after: .seconds(1.5)) }
            }
            .onChange(of: SubscriptionManager.shared.trial) { _, _ in consider(after: .seconds(1)) }
    }

    private func consider(after delay: Duration) {
        ProUsageLedger.observeForeground()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "TrialSummaryForce") {
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                guard canPresent() else { return }
                present(.preview)
            }
            return
        }
        #endif
        guard TrialSummaryPolicy.shouldOffer(SubscriptionManager.shared.trial) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard let trial = SubscriptionManager.shared.trial,
                  TrialSummaryPolicy.shouldOffer(trial),
                  canPresent() else { return }
            let price = await TrialSummaryPolicy.renewalPrice(for: trial.productIdentifier)
            guard canPresent() else { return }
            TrialSummaryPolicy.markShown(trial)
            present(.counted(for: trial, renewalPrice: price))
        }
    }
}

extension TrialSummary {
    /// `-TrialSummaryForce YES` (debug builds) shows this instead of waiting for a trial.
    static var preview: TrialSummary {
        let end = Date.now.addingTimeInterval(3 * 86_400)
        return TrialSummary(
            trial: TrialStatus(startDate: end.addingTimeInterval(-14 * 86_400), endDate: end,
                               willRenew: true, productIdentifier: "preview"),
            alerts: 23, reminders: 6, liveActivities: 4, themes: 2, renewalPrice: "$9.99/year"
        )
    }
}

struct TrialSummarySheet: View {
    let summary: TrialSummary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @State private var showsManage = false
    #endif

    private static let subscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.isEmpty ? "Your Pro trial" : "Here's what Pro did for you")
                    .font(.title2.weight(.bold))
                Text("Since your trial started \(summary.trial.startDate.formatted(.dateTime.month(.abbreviated).day())).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if summary.isEmpty {
                Text("You haven't used much of Pro yet, so there's nothing to show here.")
                    .font(.body)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    row("bell.badge", summary.alerts, "**\(summary.alerts)** alerts delivered")
                    row("alarm", summary.reminders, "**\(summary.reminders)** game reminders set")
                    #if os(iOS)
                    row("platter.filled.top.iphone", summary.liveActivities,
                        "**\(summary.liveActivities)** Live Activities on your Lock Screen")
                    #endif
                    row("paintpalette", summary.themes, "**\(summary.themes)** themes tried")
                }
                Text("Counted on this device only. Alerts cleared before you next opened Scoreline aren't included.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(renewalText)
                .font(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 12) {
                Button("Manage Subscription", action: manage)
                    .buttonStyle(.bordered)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 440)
        #else
        .presentationDetents([.medium, .large])
        .manageSubscriptionsSheet(isPresented: $showsManage)
        #endif
    }

    private var renewalText: String {
        let end = summary.trial.endDate.formatted(.dateTime.weekday(.wide).month(.wide).day())
        guard summary.trial.willRenew else {
            return String(localized: "Your free trial ends on \(end). Renewal is off, so you won't be charged.")
        }
        if let price = summary.renewalPrice {
            return String(localized: "Your free trial ends on \(end). Unless you cancel before then, Pro renews at \(price), charged to your Apple Account.")
        }
        return String(localized: "Your free trial ends on \(end). Unless you cancel before then, Pro renews at your plan's price, charged to your Apple Account.")
    }

    @ViewBuilder
    private func row(_ symbol: String, _ count: Int, _ text: LocalizedStringKey) -> some View {
        if count > 0 {
            Label {
                Text(text)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
            }
            .font(.body)
        }
    }

    private func manage() {
        #if os(iOS)
        showsManage = true
        #else
        openURL(Self.subscriptionsURL)
        #endif
    }
}

#Preview {
    TrialSummarySheet(summary: .preview)
}
