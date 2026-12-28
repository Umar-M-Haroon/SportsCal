//
//  WatchContentView.swift
//  SportsCalWatch
//
//  Main tab navigation for the Watch app.
//

import SwiftUI
import SportsCalModel

struct WatchContentView: View {
    @Environment(WatchViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showOnboarding = !UserDefaults.standard.bool(forKey: WatchViewModel.onboardingCompleteKey)
    @State private var tab: WatchTab = .liveNow

    var body: some View {
        Group {
            // Screenshot runs pick the starting page; everyone else gets the pager's
            // default (the top page) exactly as before.
            if WatchScreenshotMode.initialTab != nil {
                TabView(selection: $tab) { pages }
                    .task {
                        // Starting the pager on a lower page draws it blank; move once loaded.
                        try? await Task.sleep(for: .seconds(3))
                        if let wanted = WatchScreenshotMode.initialTab { withAnimation { tab = wanted } }
                    }
            } else {
                TabView { pages }
            }
        }
        .tabViewStyle(.verticalPage)
        .overlay(alignment: .bottom) {
            WatchUpdateStatusView(
                failed: viewModel.lastFetchFailed,
                stale: viewModel.isStale,
                lastUpdated: viewModel.lastUpdated
            )
        }
        // One loop per active period: the first activation does the initial load (cache,
        // then one schedule fetch), later ones a throttled refresh. Leaving `.active`
        // cancels the loop, so nothing polls while the wrist is down or the app is
        // backgrounded.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await viewModel.becameActive()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(viewModel.pollInterval))
                guard !Task.isCancelled else { break }
                await viewModel.poll()
            }
        }
        .watchDeepLinks()
        .sheet(isPresented: $showOnboarding) {
            WatchOnboardingView(isPresented: $showOnboarding)
                .environment(viewModel)
        }
    }
}

private extension WatchContentView {
    @ViewBuilder var pages: some View {
        if viewModel.hasLiveGames {
            LiveNowView()
                .tag(WatchTab.liveNow)
        }
        TodayView()
            .tag(WatchTab.today)
        FavoritesView()
            .tag(WatchTab.favorites)
        WatchSettingsView()
            .tag(WatchTab.settings)
    }
}

/// Small "Couldn't update" / "Updated 3h ago" caption shown over the last good data.
private struct WatchUpdateStatusView: View {
    let failed: Bool
    let stale: Bool
    let lastUpdated: Date?

    var body: some View {
        if failed || stale {
            Label {
                Text(message)
            } icon: {
                Image(systemName: failed ? "exclamationmark.icloud" : "clock.arrow.circlepath")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
        }
    }

    private var message: String {
        let ago = lastUpdated.map { $0.formatted(.relative(presentation: .named)) }
        if failed {
            return ago.map { String(localized: "Offline · \($0)") } ?? String(localized: "Couldn't update")
        }
        return ago.map { String(localized: "Updated \($0)") } ?? String(localized: "Not updated")
    }
}

enum WatchTab {
    case liveNow, today, favorites, settings
}
