//
//  WhatsNewSheet.swift
//  SportsCal
//
//  Post-update "What's New" sheet. Content and CTAs live in `WhatsNew.swift`.
//

import SwiftUI
import UserNotifications
import SportsCalModel

struct WhatsNewSheet: View {
    let release: WhatsNewRelease
    /// Goes to a screen for `.open` actions after the sheet closes. Without it (the
    /// copy in Settings), those buttons are hidden.
    var onOpen: ((WhatsNewDestination) -> Void)? = nil

    @Environment(UserDefaultStorage.self) private var storage
    @Environment(GameViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showSportPicker = false
    @State private var lastApplied: WhatsNewAction?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    ForEach(release.features) { feature in
                        featureRow(feature)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 32)
                .padding(.bottom, 16)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dismiss()
                } label: {
                    Text("Continue")
                        .font(.headline)
                        .frame(maxWidth: 480)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .sensoryFeedback(.success, trigger: lastApplied)
            .sheet(isPresented: $showSportPicker) {
                SportPickerSheet()
                    .environment(storage)
                    .environment(viewModel)
            }
        }
        // A floor for the Mac sheet only. On iPhone the sheet already fills the
        // screen, and the iPhone Duo's outer display is 466pt tall in landscape.
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 500)
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What's New")
                .font(.largeTitle.bold())
            Text("Scoreline \(release.version)")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func featureRow(_ feature: WhatsNewFeature) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: feature.systemImage)
                .font(.title)
                .foregroundStyle(feature.tint)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(feature.title)
                    .font(.headline)
                Text(feature.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = feature.action {
                    actionButton(action, tint: feature.tint)
                        .padding(.top, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: WhatsNewAction, tint: Color) -> some View {
        if case .open = action, onOpen == nil {
            EmptyView()
        } else if action.isSatisfied(in: storage) {
            Label(action.doneTitle, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.vertical, 6)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
        } else {
            Button {
                perform(action)
            } label: {
                Text(action.title)
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(tint)
            .transition(.opacity)
        }
    }

    private func perform(_ action: WhatsNewAction) {
        MonetizationTelemetry.whatsNewAction(action.telemetryName, version: release.version)
        if case .manageSports = action {
            showSportPicker = true
            return
        }
        if case .open(let destination, _) = action {
            dismiss()
            onOpen?(destination)
            return
        }
        withAnimation(.snappy) {
            action.apply(storage: storage, viewModel: viewModel)
        }
        lastApplied = action
    }
}

#Preview {
    @Previewable @State var storage = UserDefaultStorage()
    @Previewable @State var viewModel = GameViewModel(appStorage: UserDefaultStorage(), favorites: Favorites())

    Color.clear
        .sheet(isPresented: .constant(true)) {
            WhatsNewSheet(release: WhatsNewRelease.all[0])
                .environment(storage)
                .environment(viewModel)
        }
}

// MARK: - Notification primer

/// Explains notifications before the system prompt, for users who finished
/// onboarding without deciding. Shown on its own, never over another sheet.
enum NotificationPrimer {
    private static let lastShownKey = "notificationPrimerLastShown"
    /// "Not Now" holds it back this long.
    static let snooze: TimeInterval = 14 * 24 * 60 * 60

    /// True when the user hasn't decided and wasn't asked recently.
    static func shouldOffer(defaults: UserDefaults = .standard) async -> Bool {
        #if DEBUG
        if defaults.bool(forKey: "NotificationPrimerForce") { return true }
        #endif
        if let last = defaults.object(forKey: lastShownKey) as? Date,
           Date().timeIntervalSince(last) < snooze { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .notDetermined
    }

    static func markShown(defaults: UserDefaults = .standard) {
        defaults.set(Date(), forKey: lastShownKey)
    }
}

struct NotificationPrimerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 28) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 64))
                        .symbolRenderingMode(.multicolor)
                        .padding(.top, 48)
                        .accessibilityHidden(true)
                    VStack(spacing: 8) {
                        Text("Never Miss a Game")
                            .font(.largeTitle.bold())
                        Text("Scoreline can let you know when it matters. You pick which teams and games.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 20) {
                        reason("clock.fill", .orange, "Game time",
                               "A heads-up before your teams play.")
                        reason("sportscourt.fill", .green, "Big moments",
                               "Goals, close finishes and final scores as they happen.")
                        reason("slider.horizontal.3", .blue, "Your call",
                               "Turn alerts off for any team or game, anytime.")
                    }
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 8) {
                Button {
                    turnOn()
                } label: {
                    Text("Turn On Notifications")
                        .font(.headline)
                        .frame(maxWidth: 480)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                Button("Not Now") { dismiss() }
                    .padding(.vertical, 6)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 500)
        #endif
    }

    private func reason(_ symbol: String, _ tint: Color, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func turnOn() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
            if granted {
                MonetizationTelemetry.activationNotificationsEnabled()
                NotificationManager.registerForRemoteNotificationsAfterGrant()
            }
            MonetizationTelemetry.notificationsResolved(granted: granted)
            DispatchQueue.main.async { dismiss() }
        }
    }
}

#Preview("Notification primer") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            NotificationPrimerSheet()
        }
}
