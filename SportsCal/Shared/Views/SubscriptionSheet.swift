//
//  SubscriptionSheet.swift
//  SportsCal (iOS)
//
//  Created by Umar Haroon on 11/20/22.
//

import SwiftUI
import RevenueCat

struct SubscriptionSheet: View {
    @Binding var subscriptionPresented: Bool
    /// A Live Activity style the host is previewing (Themes). The paywall's style
    /// picker edits it, so the host and the paywall agree on what Pro applies.
    var liveActivityStyle: Binding<LiveActivityStyle?>? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // Our own paywall on every platform. RevenueCatUI's can't render the
        // dashboard (legacy) paywall on macOS at all, and on iOS its template only
        // said "Get the ultimate experience" without saying what Pro includes.
        ProPaywallView(onFinish: close, styleSelection: liveActivityStyle)
    }

    /// Hosts drive this sheet either with this binding or with an enum
    /// (`sheetType`), where the binding is a stand-in; dismiss covers both.
    private func close() {
        subscriptionPresented = false
        dismiss()
    }
}

// MARK: - Paywall

/// Scoreline Pro paywall: what Pro includes, then plans from the current
/// RevenueCat offering. Two panes on the Mac, one scrolling column on iPhone and
/// iPad. Purchases go through RevenueCat, so entitlements and receipts are the same
/// as with RevenueCatUI.
struct ProPaywallView: View {
    var onFinish: () -> Void
    /// The host's style selection, if it has one (else the paywall keeps its own).
    var styleSelection: Binding<LiveActivityStyle?>? = nil

    @State private var packages: [Package] = []
    @State private var selectedID: String?
    /// Packages whose free trial this Apple Account can still take. Apple gives one
    /// introductory offer per subscription group, so a returning subscriber who was
    /// shown "Start Free Trial" got charged full price at the sheet instead.
    @State private var trialEligibleIDs: Set<String> = []
    @State private var loadFailed = false
    @State private var isLoading = true
    @State private var isPurchasing = false
    @State private var isRestoring = false
    @State private var message: String?
    /// Why this paywall opened (taken from `UpsellCoordinator` on appear).
    @State private var trigger: UpsellTrigger = .direct
    @State private var didAppear = false
    @State private var purchased = false
    /// A Lock Screen style picked in the showcase, applied once Pro is unlocked.
    @State private var chosenLiveActivityStyle: LiveActivityStyle?
    #if os(macOS)
    /// The window (sheet) the paywall is in. StoreKit's purchase sheet is anchored
    /// to it: left to guess, StoreKit picked the menu bar panel or no window when
    /// the paywall came from the menu bar, and the purchase came back cancelled.
    @State private var hostWindow: NSWindow?
    #endif

    private static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    private static let privacyURL = URL(string: "https://sportscal.app/privacy")!

    private var selected: Package? {
        packages.first { $0.identifier == selectedID } ?? packages.first
    }

    var body: some View {
        content
            .task { await loadOffering() }
            .onAppear {
                guard !didAppear else { return }
                didAppear = true
                trigger = UpsellCoordinator.shared.takePendingTrigger()
                MonetizationTelemetry.paywallShown(trigger: trigger.rawValue,
                                                   featured: featured?.rawValue ?? "none")
                RatingsManager.shared.noteInterruption()
            }
            .onDisappear {
                MonetizationTelemetry.paywallDismissed(trigger: trigger.rawValue, purchased: purchased)
                // No rating prompt right after a paywall.
                RatingsManager.shared.noteInterruption()
            }
    }

    #if os(macOS)
    private var content: some View {
        HStack(spacing: 0) {
            benefitsPane
                .frame(width: 330)
            plansPane
                .frame(maxWidth: .infinity)
        }
        .frame(width: 760, height: 540)
        .background(HostWindowReader { hostWindow = $0 })
        .overlay(alignment: .topTrailing) {
            Button(action: onFinish) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(.quaternary, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .padding(14)
        }
    }
    #else
    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
                benefitsPane
                planChoices
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                purchaseButton
                footer
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .background(.bar)
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onFinish) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.black.opacity(0.25), in: Circle())
            }
            .accessibilityLabel("Close")
            .padding(16)
        }
    }
    #endif

    // MARK: Benefits

    private var benefitsPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            appIcon
                .frame(width: 64, height: 64)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                .padding(.bottom, 14)

            Text("Scoreline Pro")
                .font(.system(size: 26, weight: .bold))
            Text(headline)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.top, 2)
            #else
            // iPhone: icon beside the title and one line per benefit, so every plan
            // sits above the purchase button without scrolling.
            HStack(spacing: 14) {
                appIcon
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scoreline Pro")
                        .font(.system(size: 26, weight: .bold))
                    Text(headline)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(.trailing, 36) // clear of the close button

            // Lead with what a Live Activity can look like: the moment free users
            // are most excited is when one is on their Lock Screen.
            if featured == nil || featured == .liveActivityStyles {
                LiveActivityStyleShowcase(selection: styleBinding)
                    .padding(.horizontal, -20)
                    .padding(.top, 16)
            }
            #endif

            VStack(alignment: .leading, spacing: Self.benefitSpacing) {
                ForEach(orderedFeatures, id: \.self) { feature in
                    benefit(feature, isFeatured: feature == featured)
                }
            }
            .padding(.top, Self.benefitSpacing + 8)

            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        #if os(macOS)
        .padding(28)
        .padding(.top, 8)
        #else
        .padding(20)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            LinearGradient(
                colors: [Color.accentColor, Color.accentColor.mix(with: .black, by: 0.55)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        #if os(macOS)
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
        #else
        AppIconThumbnail(icon: .standard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        #endif
    }

    /// The feature this paywall leads with, from its trigger (a theme tap → Themes).
    private var featured: PaywallFeature? {
        trigger.featured.flatMap { PaywallFeature.forPlatform.contains($0) ? $0 : nil }
    }

    /// The line under "Scoreline Pro": the moment's own words, else the featured pitch.
    private var headline: String {
        trigger.headline ?? featured?.pitch ?? String(localized: "More from every game you follow.")
    }

    /// This platform's benefits, the featured one first.
    private var orderedFeatures: [PaywallFeature] {
        let all = PaywallFeature.forPlatform
        guard let featured else { return all }
        return [featured] + all.filter { $0 != featured }
    }

    private func benefit(_ feature: PaywallFeature, isFeatured: Bool) -> some View {
        benefit(feature.symbol, feature.title, feature.detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, isFeatured ? 6 : 0)
            .padding(.horizontal, isFeatured ? 8 : 0)
            .background {
                if isFeatured {
                    RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.16))
                }
            }
            .padding(.horizontal, isFeatured ? -8 : 0)
    }

    private func benefit(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                #if os(macOS)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                #endif
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(detail)
    }

    #if os(macOS)
    private static var benefitSpacing: CGFloat { 14 }
    #else
    private static var benefitSpacing: CGFloat { 10 }
    #endif

    // MARK: Plans

    /// "Choose your plan" and the plan rows, shared by both layouts.
    private var planChoices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose your plan")
                .font(.title3.weight(.semibold))
                .padding(.bottom, 14)

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if loadFailed || packages.isEmpty {
                loadErrorView
            } else {
                VStack(spacing: 10) {
                    ForEach(packages, id: \.identifier) { package in
                        planRow(package)
                    }
                }
            }
        }
    }

    #if os(macOS)
    private var plansPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            planChoices
                .frame(maxHeight: .infinity, alignment: .top)

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.bottom, 8)
            }

            purchaseButton

            footer
                .padding(.top, 12)
        }
        .padding(28)
        .padding(.top, 8)
    }
    #endif

    private var loadErrorView: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Couldn't load plans")
                .font(.headline)
            Text("Check your connection and try again.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Try Again") { Task { await loadOffering() } }
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    private func planRow(_ package: Package) -> some View {
        let isSelected = package.identifier == selected?.identifier
        let badge = badgeText(for: package)
        return Button {
            guard package.identifier != selectedID else { return }
            selectedID = package.identifier
            MonetizationTelemetry.paywallPlanSelected(plan: Self.planKey(package))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title(for: package))
                            .font(.headline)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor, in: Capsule())
                        }
                    }
                    Text(subtitle(for: package))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(package.storeProduct.localizedPriceString)
                        .font(.headline)
                        .monospacedDigit()
                    Text(freeTrialText(for: package) == nil
                         ? periodLabel(for: package)
                         : String(localized: "\(periodLabel(for: package)) after trial"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.10),
                                  lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var purchaseButton: some View {
        Button {
            Task { await purchase() }
        } label: {
            ZStack {
                Text(ctaTitle).opacity(isPurchasing ? 0 : 1)
                if isPurchasing { ProgressView().controlSize(.small) }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        // No Return-key shortcut: on the Mac a stray Return (the paywall opens
        // over whatever the user was typing or pressing) went straight to Apple's
        // purchase sheet, which they then cancelled. Buying takes a click.
        .disabled(selected == nil || isPurchasing || isRestoring)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(renewalDisclosure)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Button(isRestoring ? String(localized: "Restoring…") : String(localized: "Restore Purchases")) {
                    Task { await restore() }
                }
                .disabled(isRestoring || isPurchasing)
                Link("Terms of Use", destination: Self.termsURL)
                Link("Privacy Policy", destination: Self.privacyURL)
            }
            #if os(macOS)
            .buttonStyle(.link)
            #else
            .buttonStyle(.borderless)
            #endif
            .font(.caption)
        }
    }

    // MARK: Copy

    private func title(for package: Package) -> String {
        switch package.packageType {
        case .lifetime: return String(localized: "Lifetime")
        case .annual: return String(localized: "Yearly")
        case .sixMonth: return String(localized: "6 Months")
        case .threeMonth: return String(localized: "3 Months")
        case .twoMonth: return String(localized: "2 Months")
        case .monthly: return String(localized: "Monthly")
        case .weekly: return String(localized: "Weekly")
        default: return package.storeProduct.localizedTitle
        }
    }

    private func periodLabel(for package: Package) -> String {
        switch package.packageType {
        case .lifetime: return String(localized: "once")
        case .annual: return String(localized: "per year")
        case .monthly: return String(localized: "per month")
        case .weekly: return String(localized: "per week")
        default: return package.storeProduct.subscriptionPeriod.map(Self.everyLabel) ?? ""
        }
    }

    /// "per 3 months" for plans without a named period. One plural-aware key per
    /// unit, so no language has English unit words assembled into it.
    private static func everyLabel(_ period: SubscriptionPeriod) -> String {
        let n = period.value
        switch period.unit {
        case .day: return String(localized: "per \(n) days")
        case .week: return String(localized: "per \(n) weeks")
        case .month: return String(localized: "per \(n) months")
        case .year: return String(localized: "per \(n) years")
        @unknown default: return ""
        }
    }

    private func subtitle(for package: Package) -> String {
        if let trial = freeTrialText(for: package) {
            return String(localized: "\(trial), then \(package.storeProduct.localizedPriceString) \(periodLabel(for: package))")
        }
        switch package.packageType {
        case .lifetime: return String(localized: "Pay once, keep Pro forever")
        case .annual:
            // Billed once a year: say so beside the monthly equivalent, so the
            // smaller number isn't read as the charge.
            if let monthly = package.storeProduct.localizedPricePerMonth {
                return String(localized: "\(monthly)/month, billed yearly")
            }
            return String(localized: "Billed yearly")
        case .monthly: return String(localized: "Cancel anytime")
        default: return String(localized: "Auto-renews")
        }
    }

    private func badgeText(for package: Package) -> String? {
        guard package.packageType == .annual,
              let monthly = packages.first(where: { $0.packageType == .monthly }) else { return nil }
        let yearAtMonthly = monthly.storeProduct.price * 12
        guard yearAtMonthly > 0 else { return nil }
        let saving = (1 - package.storeProduct.price / yearAtMonthly) * 100
        // Via Double: NSDecimalNumber.intValue misreads long-mantissa decimals.
        let percent = Int(NSDecimalNumber(decimal: saving).doubleValue.rounded(.down))
        return percent >= 10 ? String(localized: "SAVE \(percent)%") : String(localized: "BEST VALUE")
    }

    private func freeTrialText(for package: Package) -> String? {
        guard trialEligibleIDs.contains(package.identifier),
              let intro = package.storeProduct.introductoryDiscount,
              intro.paymentMode == .freeTrial else { return nil }
        let n = intro.subscriptionPeriod.value
        switch intro.subscriptionPeriod.unit {
        case .day: return String(localized: "\(n) days free")
        case .week: return String(localized: "\(n) weeks free")
        case .month: return String(localized: "\(n) months free")
        case .year: return String(localized: "\(n) years free")
        @unknown default: return nil
        }
    }

    /// When a free trial started now would end (and the first charge land).
    private func trialEndDate(for package: Package) -> Date? {
        guard let period = package.storeProduct.introductoryDiscount?.subscriptionPeriod else { return nil }
        let component: Calendar.Component
        switch period.unit {
        case .day: component = .day
        case .week: component = .weekOfYear
        case .month: component = .month
        case .year: component = .year
        @unknown default: return nil
        }
        return Calendar.current.date(byAdding: component, value: period.value, to: .now)
    }

    private var ctaTitle: String {
        guard let selected else { return String(localized: "Continue") }
        if freeTrialText(for: selected) != nil { return String(localized: "Start Free Trial") }
        return selected.packageType == .lifetime ? String(localized: "Unlock Pro Forever") : String(localized: "Subscribe")
    }

    private var renewalDisclosure: String {
        if selected?.packageType == .lifetime {
            return String(localized: "One-time purchase. No subscription.")
        }
        if let selected, let trial = freeTrialText(for: selected),
           let firstCharge = trialEndDate(for: selected) {
            let date = firstCharge.formatted(.dateTime.month(.wide).day().year())
            return String(localized: "\(trial.capitalizedFirst). Then \(selected.storeProduct.localizedPriceString) \(periodLabel(for: selected)), first charged on \(date) to your Apple Account unless you cancel at least 24 hours before the trial ends. Renews automatically until cancelled in App Store settings.")
        }
        return String(localized: "Payment is charged to your Apple Account. Subscriptions renew automatically unless cancelled at least 24 hours before the end of the period. Manage them in App Store settings.")
    }

    // MARK: Actions

    /// Telemetry key for a package: monthly / annual / lifetime (anything else: other).
    private static func planKey(_ package: Package) -> String {
        switch package.packageType {
        case .monthly: return "monthly"
        case .annual: return "annual"
        case .lifetime: return "lifetime"
        default: return "other"
        }
    }

    private func loadOffering() async {
        isLoading = true
        loadFailed = false
        defer { isLoading = false }
        do {
            let offering = try await SubscriptionManager.shared.purchases.offerings().current
            let order: [PackageType] = [.monthly, .annual, .lifetime]
            packages = (offering?.availablePackages ?? []).sorted {
                (order.firstIndex(of: $0.packageType) ?? order.count)
                    < (order.firstIndex(of: $1.packageType) ?? order.count)
            }
            // Lead with the yearly plan: the best deal for anyone staying past a few months.
            selectedID = (packages.first { $0.packageType == .annual } ?? packages.first)?.identifier
            let eligibility = await SubscriptionManager.shared.purchases
                .checkTrialOrIntroDiscountEligibility(packages: packages)
            trialEligibleIDs = Set(eligibility.filter { $0.value.status == .eligible }.map(\.key.identifier))
        } catch {
            AppLogger.general.error("Mac paywall: offerings failed: \(error.localizedDescription)")
            loadFailed = true
        }
    }

    private func purchase() async {
        guard let package = selected else { return }
        let plan = Self.planKey(package)
        message = nil
        isPurchasing = true
        defer { isPurchasing = false }
        MonetizationTelemetry.paywallPurchaseStarted(plan: plan, trigger: trigger.rawValue)
        do {
            #if os(macOS)
            let params = PurchaseParams.Builder(package: package)
            if let window = hostWindow ?? NSApp.keyWindow {
                // Bring the paywall's window to the front and make it key first, so
                // the purchase sheet appears over it rather than behind the app.
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                _ = params.with(confirmInWindow: window)
            }
            let result = try await SubscriptionManager.shared.purchases.purchase(params.build())
            #else
            let result = try await SubscriptionManager.shared.purchases.purchase(package: package)
            #endif
            if result.userCancelled {
                MonetizationTelemetry.paywallPurchaseEnded(plan: plan, cancelled: true)
                return
            }
            // Sends purchase_completed / trial_started (with plan + trigger) on the
            // false→true flip.
            SubscriptionManager.shared.updateProStatus(from: result.customerInfo)
            if SubscriptionManager.shared.isPro {
                purchased = true
                applyChosenStyle()
                onFinish()
            }
        } catch let error as ErrorCode where error == .purchaseCancelledError {
            MonetizationTelemetry.paywallPurchaseEnded(plan: plan, cancelled: true)
        } catch {
            MonetizationTelemetry.paywallPurchaseEnded(plan: plan, cancelled: false)
            message = error.localizedDescription
        }
    }

    /// Puts the style picked in the showcase on the Lock Screen; running activities
    /// switch at their next update.
    private var styleBinding: Binding<LiveActivityStyle?> {
        styleSelection ?? $chosenLiveActivityStyle
    }

    private func applyChosenStyle() {
        guard let style = styleBinding.wrappedValue, SubscriptionManager.shared.canUse(.themes) else { return }
        ThemeStore.shared.liveActivityStyle = style
        ThemeStore.shared.publish(isPro: true)
    }

    private func restore() async {
        message = nil
        isRestoring = true
        defer { isRestoring = false }
        let restored = await SubscriptionManager.shared.restorePurchases()
        MonetizationTelemetry.paywallRestore(restored: restored)
        if restored {
            applyChosenStyle()
            onFinish()
        } else {
            message = String(localized: "No active Scoreline Pro purchase was found for this Apple Account.")
        }
    }
}

// MARK: - Benefits

/// A Pro benefit as the paywall lists it. Raw values are the `featured` telemetry
/// field (matching `ProFeature` where one exists), so keep them stable.
enum PaywallFeature: String, CaseIterable {
    case scoreAlerts = "goalAlerts"
    case adFree
    case menuBar
    case customAlerts
    case reminders = "preGameReminders"
    case themes
    case fantasy = "fantasyLeagues"
    case proSettings
    /// The Pro Lock Screen styles (Scorebug, Minimal, Momentum, Team Colours). Gated
    /// with Themes (`ProFeature.themes`); listed on their own because a Live
    /// Activity is the moment free users are most excited.
    case liveActivityStyles

    /// What this platform's paywall lists, in order. The Mac has no ads and no
    /// score alerts (no Live Activities), but has the menu bar. iOS leads with the
    /// Live Activity styles.
    static var forPlatform: [PaywallFeature] {
        #if os(macOS)
        return [.menuBar, .customAlerts, .fantasy, .reminders, .themes, .proSettings]
        #else
        return [.liveActivityStyles, .scoreAlerts, .adFree, .customAlerts, .fantasy, .reminders, .themes, .proSettings]
        #endif
    }

    var symbol: String {
        switch self {
        case .scoreAlerts: return "bell.and.waves.left.and.right"
        case .adFree: return "nosign"
        case .menuBar: return "menubar.rectangle"
        case .customAlerts: return "bell.badge.waveform"
        case .reminders: return "alarm"
        case .themes: return "paintpalette"
        case .fantasy: return "football"
        case .proSettings: return "slider.horizontal.3"
        case .liveActivityStyles: return "platter.filled.bottom.iphone"
        }
    }

    var title: String {
        switch self {
        case .scoreAlerts: return ProFeature.goalAlerts.displayName
        case .adFree: return String(localized: "No Ads")
        case .menuBar: return String(localized: "Live scores in the menu bar")
        case .customAlerts: return ProFeature.customAlerts.displayName
        case .reminders: return ProFeature.preGameReminders.displayName
        case .themes: return ProFeature.themes.displayName
        case .fantasy: return String(localized: "Fantasy Leagues")
        case .proSettings: return ProFeature.proSettings.displayName
        case .liveActivityStyles: return String(localized: "Live Activity Styles")
        }
    }

    var detail: String {
        switch self {
        case .scoreAlerts: return String(localized: "Your phone buzzes the moment your team scores.")
        case .adFree: return String(localized: "Scores and schedules without ads.")
        case .menuBar: return String(localized: "Every game you follow, one glance away.")
        case .customAlerts: return ProFeature.customAlerts.blurb
        case .reminders: return String(localized: "Reminders before kickoff, for every team you follow.")
        case .themes: return String(localized: "Accent colors, team colors and app icons.")
        case .fantasy: return String(localized: "Your Sleeper or ESPN league's scoring and roster, live.")
        case .proSettings: return ProFeature.proSettings.blurb
        case .liveActivityStyles: return String(localized: "Scorebug, Momentum, Team Colours and Minimal on your Lock Screen.")
        }
    }

    /// The header line when the paywall leads with this feature.
    var pitch: String {
        switch self {
        case .scoreAlerts: return String(localized: "Feel every goal, even with your phone locked.")
        case .adFree: return String(localized: "Keep the scores, lose the ads.")
        case .menuBar: return String(localized: "Live scores, right in your menu bar.")
        case .customAlerts: return String(localized: "Alerts for every player and moment you care about.")
        case .reminders: return String(localized: "Never miss kickoff for any team you follow.")
        case .themes: return String(localized: "Make Scoreline yours.")
        case .fantasy: return String(localized: "Your fantasy league, scored live.")
        case .proSettings: return String(localized: "Shape the schedule the way you like it.")
        case .liveActivityStyles: return String(localized: "Your games, styled on your Lock Screen.")
        }
    }
}

#if os(iOS)
// MARK: - Live Activity style showcase

/// The Pro Lock Screen styles as small sample cards, at the top of the iOS paywall.
/// Tapping one picks it, and buying Pro from here puts it on the Lock Screen (else a
/// purchase at a Live Activity moment would change nothing they can see). Drawn
/// here: the real cards live in the widget extension, which the app can't render.
/// Shapes follow `LiveSportActivityWidget`'s styles.
struct LiveActivityStyleShowcase: View {
    @Binding var selection: LiveActivityStyle?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(LiveActivityStyle.proStyles) { sample($0) }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
            Text(selection.map { String(localized: "\($0.displayName) goes on your Lock Screen with Pro.") }
                 ?? String(localized: "Tap a style to use it with Pro."))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 20)
                .contentTransition(.opacity)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func sample(_ style: LiveActivityStyle) -> some View {
        let isSelected = selection == style
        return Button {
            selection = isSelected ? nil : style
        } label: {
            VStack(spacing: 6) {
                LiveActivityStyleCard(style: style)
                    .frame(width: 168, height: 72)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(isSelected ? 1 : 0.15), lineWidth: isSelected ? 2 : 0.5)
                    )
                HStack(spacing: 3) {
                    if isSelected { Image(systemName: "checkmark.circle.fill") }
                    Text(style.displayName)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(isSelected ? 1 : 0.85))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.displayName) Live Activity style")
        .accessibilityHint(style.blurb)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension LiveActivityStyle {
    /// The Pro styles, in the order the pickers show them.
    static let proStyles: [LiveActivityStyle] = [.scorebug, .momentum, .teamColours, .minimal]
}

/// A sample Lock Screen card in one Live Activity style, drawn with a fixed late
/// 4th-quarter game. Drawn here: the real cards live in the widget extension, which
/// the app can't render. Shapes follow `LiveSportActivityWidget`'s styles. Sized by
/// its container (the pickers use about 168×72).
struct LiveActivityStyleCard: View {
    let style: LiveActivityStyle

    fileprivate static let home = (code: "KC", name: "Chiefs", score: 24, color: Color(accentHex: 0xE31837))
    fileprivate static let away = (code: "BUF", name: "Bills", score: 21, color: Color(accentHex: 0x00338D))
    fileprivate static let clock = "Q4 2:14"

    var body: some View {
        card
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .environment(\.colorScheme, .dark)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var card: some View {
        switch style {
        case .standard: standard
        case .scorebug: scorebug
        case .momentum: momentum
        case .teamColours: teamColours
        case .minimal: minimal
        }
    }

    private typealias Side = (code: String, name: String, score: Int, color: Color)

    private var standard: some View {
        HStack(spacing: 8) {
            badge(Self.away)
            VStack(spacing: 2) {
                Text("\(Self.away.score) – \(Self.home.score)")
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                Text(Self.clock).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity)
            badge(Self.home)
        }
        .padding(.horizontal, 10)
        .background(
            LinearGradient(colors: [Self.away.color.opacity(0.45), .clear, Self.home.color.opacity(0.45)],
                           startPoint: .leading, endPoint: .trailing)
        )
    }

    private func badge(_ side: Side) -> some View {
        VStack(spacing: 2) {
            Circle().fill(side.color)
                .frame(width: 26, height: 26)
                .overlay(Text(side.code).font(.system(size: 8, weight: .heavy)))
            Text(side.name).font(.system(size: 8, weight: .medium)).foregroundStyle(.white.opacity(0.8))
        }
    }

    private var scorebug: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                slab(Self.away)
                Text(Self.clock)
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .frame(maxHeight: .infinity)
                    .background(.black)
                slab(Self.home)
            }
            .frame(height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text("3rd & 4 at the BUF 32")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
        }
        .padding(8)
    }

    private func slab(_ side: Side) -> some View {
        HStack {
            Text(side.code).font(.system(size: 11, weight: .heavy))
            Spacer(minLength: 2)
            Text("\(side.score)").font(.system(size: 16, weight: .bold).monospacedDigit())
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(side.color)
    }

    private var momentum: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(Self.away.code) \(Self.away.score)")
                Spacer()
                Text(Self.clock).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text("\(Self.home.score) \(Self.home.code)")
            }
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            MomentumSparkline(values: [0, 7, 7, 0, -3, -10, -3, 3, 3, 0, 3],
                              up: Self.home.color, down: Self.away.color)
        }
        .padding(10)
    }

    private var teamColours: some View {
        HStack(spacing: 0) {
            half(Self.away, alignment: .leading)
            half(Self.home, alignment: .trailing)
        }
        .overlay {
            Text(Self.clock)
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.45), in: Capsule())
        }
    }

    private func half(_ side: Side, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(side.code).font(.system(size: 11, weight: .heavy))
            Text("\(side.score)").font(.system(size: 26, weight: .bold).monospacedDigit())
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment == .leading ? .leading : .trailing)
        .background(side.color)
    }

    private var minimal: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text(Self.away.code).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text("\(Self.away.score)  \(Self.home.score)").font(.system(size: 22, weight: .semibold).monospacedDigit())
                Spacer()
                Text(Self.home.code).font(.system(size: 12, weight: .semibold))
            }
            Capsule().fill(Self.home.color).frame(height: 2)
            Text(Self.clock).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.7))
        }
        .padding(.horizontal, 14)
    }
}

/// The score margin over time, above the midline for one side and below for the other.
private struct MomentumSparkline: View {
    let values: [Int]
    let up: Color
    let down: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let peak = CGFloat(max(values.map { abs($0) }.max() ?? 1, 1))
            let step = size.width / CGFloat(max(values.count - 1, 1))
            let point = { (index: Int) in
                CGPoint(x: CGFloat(index) * step, y: size.height / 2 - CGFloat(values[index]) / peak * size.height / 2)
            }
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height / 2))
                    path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                }
                .stroke(.white.opacity(0.2), lineWidth: 0.5)
                Path { path in
                    path.move(to: point(0))
                    for index in values.indices.dropFirst() { path.addLine(to: point(index)) }
                }
                .stroke(
                    LinearGradient(stops: [.init(color: up, location: 0.5), .init(color: down, location: 0.5)],
                                   startPoint: .top, endPoint: .bottom),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

#Preview("Paywall style showcase") {
    @Previewable @State var selection: LiveActivityStyle? = .momentum
    LiveActivityStyleShowcase(selection: $selection)
        .foregroundStyle(.white)
        .padding(.vertical)
        .background(Color.accentColor.mix(with: .black, by: 0.55))
}

#Preview("Every style card") {
    ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(LiveActivityStyle.allCases) { style in
                VStack(alignment: .leading, spacing: 4) {
                    Text(style.displayName).font(.headline)
                    LiveActivityStyleCard(style: style).frame(width: 340, height: 120)
                    LiveActivityStyleCard(style: style).frame(width: 168, height: 72)
                }
            }
        }
        .padding()
    }
}
#endif

#Preview {
    SubscriptionSheet(subscriptionPresented: .constant(true))
}

private extension String {
    /// Uppercases the first character only.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

#if os(macOS)
/// Reports the `NSWindow` a SwiftUI view is in (nil until it is in a window).
struct HostWindowReader: NSViewRepresentable {
    var onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            DispatchQueue.main.async { [onChange] in onChange?(window) }
        }
    }
}
#endif
