//
//  SportsCalWatchApp.swift
//  SportsCalWatch Watch App
//
//  Entry point for the Watch app.
//  Activates WatchConnectivity, injects WatchViewModel into environment.
//

import SwiftUI
import SportsCalModel

@main
struct SportsCalWatchApp: App {
    @State private var viewModel = WatchViewModel.shared
    @Environment(\.scenePhase) private var scenePhase
    /// Themes accent mirrored from the phone (see WatchSyncService); -1 = default.
    @AppStorage(AppAccentReader.effectiveHexKey) private var accentHex: Int = -1
    @AppStorage(WatchProStatus.isProKey, store: WatchProStatus.defaults) private var isPro = false

    /// The Themes accent, only while Pro (`WatchProGate.appliesAccent`); the system
    /// tint otherwise. Lists, toggles, buttons and the live screen all inherit it.
    private var accent: Color? {
        let hex = accentHex >= 0 ? accentHex : nil
        guard WatchProGate.appliesAccent(isPro: isPro || WatchProStatus.isPro(), accentHex: hex), let hex else { return nil }
        return Color(accentHex: hex)
    }

    init() {
        WatchSyncService.shared.activate()
        WatchSyncService.shared.onPreferencesUpdated = { [viewModel] in
            viewModel.loadPreferencesFromLocal()
            Task { await viewModel.fetchSchedule(force: true) }
        }
        CloudSyncManager.shared.startSync()
        CloudSyncManager.shared.onRemoteUpdate = { [viewModel] in
            viewModel.loadPreferencesFromLocal()
            Task { await viewModel.fetchSchedule(force: true) }
        }
    }

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environment(viewModel)
                .tint(accent)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                WatchTelemetry.appOpened()
                WatchScoreAlertNotifier.requestAuthorizationIfUseful()
            case .background:
                // Keep a background refresh pending for the complications and alerts.
                viewModel.scheduleNextRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(WatchBackgroundRefresh.taskID)) {
            await WatchViewModel.shared.backgroundRefresh()
        }
    }
}
