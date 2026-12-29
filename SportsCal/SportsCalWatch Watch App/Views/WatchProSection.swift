//
//  WatchProSection.swift
//  SportsCalWatch Watch App
//
//  Settings' Pro section: the live-screen layout picker (Scorebug for everyone,
//  Minimal and Team Colours with Pro) and, for free users, a light "Get Pro on
//  iPhone" row. Nothing is sold on the watch; the row asks the phone to show its
//  paywall next time Scoreline opens there.
//

import SwiftUI

struct WatchProSection: View {
    @AppStorage(WatchProStatus.isProKey, store: WatchProStatus.defaults) private var isPro = false
    @AppStorage(WatchLiveLayout.storageKey) private var storedLayout = WatchLiveLayout.scorebug.rawValue
    @State private var requestedPaywall = false
    /// The layout icons' column: one width, so the labels line up.
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22

    /// Previews / snapshots pass a fixed status; the app reads the synced one.
    var proOverride: Bool? = nil

    private var hasPro: Bool { proOverride ?? (isPro || WatchProStatus.isPro()) }
    private var effective: WatchLiveLayout { WatchLiveLayout.effective(stored: storedLayout, isPro: hasPro) }

    var body: some View {
        Section {
            ForEach(WatchLiveLayout.allCases) { layout in
                let allowed = WatchProGate.canUse(layout, isPro: hasPro)
                Button {
                    guard allowed else { return }
                    storedLayout = layout.rawValue
                } label: {
                    HStack {
                        Label {
                            Text(layout.displayName)
                        } icon: {
                            // Fitted to one square: a wide symbol ran into its label
                            // ("123Minimal").
                            Image(systemName: layout.systemImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: iconSize, height: iconSize)
                        }
                        .font(.system(.body, design: .rounded))
                        Spacer(minLength: 4)
                        if effective == layout {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        } else if !allowed {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(WatchTokens.inkFaint)
                        }
                    }
                }
                .foregroundStyle(allowed ? WatchTokens.ink : WatchTokens.inkSoft)
                .accessibilityHint(allowed ? Text("") : Text("Requires Scoreline Pro"))
            }

            if WatchProGate.showsUpsell(isPro: hasPro) {
                Button {
                    WatchSyncService.shared.requestPaywallOnPhone()
                    requestedPaywall = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Get Pro on iPhone", systemImage: "iphone.gen3")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                        Text(requestedPaywall
                             ? "Open Scoreline on your iPhone to finish."
                             : "Unlocks live layouts and your app accent here.")
                            .font(.system(.caption2, design: .rounded))
                            .foregroundStyle(WatchTokens.inkSoft)
                    }
                }
                .disabled(requestedPaywall)
            } else {
                Label("Scoreline Pro", systemImage: "checkmark.seal.fill")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.tint)
            }
        } header: {
            Text("Live Screen")
        }
    }
}

#Preview("Free") {
    List { WatchProSection(proOverride: false) }
}

#Preview("Pro") {
    List { WatchProSection(proOverride: true) }
}
