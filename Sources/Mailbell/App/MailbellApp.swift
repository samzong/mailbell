import AppKit
import SwiftUI

@main
struct MailbellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(appState: appState)
        } label: {
            HStack(spacing: 4) {
                Image(nsImage: MenuBarIcon.image(for: appState.status))
                if let badgeText = appState.menuBarBadgeText {
                    Text(badgeText)
                        .monospacedDigit()
                }
            }
        }

        Settings {
            SettingsView(appState: appState)
        }
    }
}

/// Keeps the app out of the Dock and app switcher (accessory style).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

struct MenuContent: View {
    @ObservedObject var appState: AppState

    var body: some View {
        let menuAccounts = appState.accounts.sorted {
            $0.account.email.localizedCaseInsensitiveCompare($1.account.email) == .orderedAscending
        }
        Text(Self.accountSummary(for: menuAccounts, status: appState.status))
        if appState.muteNotifications {
            Text("Notifications muted")
        }

        Divider()

        if appState.accounts.isEmpty {
            Button("Add Google Account") { appState.addGoogleAccount() }
        } else {
            ForEach(menuAccounts) { state in
                Button {
                    appState.openGmail(accountID: state.account.id)
                } label: {
                    let icon = state.status == .connecting ? "arrow.triangle.2.circlepath" : state.status.systemImage
                    Label(Self.accountRowTitle(for: state), systemImage: icon)
                        .labelStyle(.titleAndIcon)
                }
            }

            Divider()

            Button("Refresh Now") { appState.reconnectAll() }
                .disabled(!appState.accounts.contains(where: \.account.isEnabled))
        }

        Divider()

        if #available(macOS 14.0, *) {
            OpenSettingsButton()
        } else {
            Button("Settings…") { Self.openSettingsLegacy() }
        }

        Button("Quit Mailbell") { appState.quit() }
    }

    static func accountRowTitle(for state: AccountRuntimeState) -> String {
        let email = state.account.email
        guard state.account.isEnabled else { return "\(email) · Disabled" }
        let title = state.visibleInboxCount.map { "\(email) (\($0))" } ?? email
        if state.status == .connected || state.status == .connecting { return title }
        return "\(title) · \(state.status.menuLabel)"
    }

    static func bringSettingsWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows
                where window.level == .normal && window.canBecomeKey && (window.isVisible || window.isMiniaturized) {
                if window.isMiniaturized {
                    window.deminiaturize(nil)
                }
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
        }
    }

    /// Fallback for macOS 13, where `openSettings` environment action is unavailable.
    private static func openSettingsLegacy() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        bringSettingsWindowToFront()
    }

    private static func accountSummary(for states: [AccountRuntimeState], status: MonitorStatus) -> String {
        guard !states.isEmpty else { return "No accounts" }
        let enabled = states.filter(\.account.isEnabled)
        guard !enabled.isEmpty else { return "All accounts disabled" }

        let connected = enabled.filter { $0.status == .connected }.count
        let count = "\(connected) of \(enabled.count) connected"
        if status == .reauthRequired || status == .error {
            return "\(count) · \(status.menuLabel)"
        }
        if connected == enabled.count {
            return connected == 1 ? "1 account connected" : "\(connected) accounts connected"
        }
        if enabled.contains(where: { $0.status == .reconnecting }) { return "\(count) · Reconnecting…" }
        if connected > 0 || enabled.contains(where: { $0.status == .connecting }) { return count }
        return enabled.count == 1 ? "1 account disconnected" : "\(enabled.count) accounts disconnected"
    }
}

@available(macOS 14.0, *)
private struct OpenSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
            MenuContent.bringSettingsWindowToFront()
        }
    }
}

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @AppStorage(MessagePreview.preferenceKey) private var showMessagePreview = false
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var browsers: [BrowserCandidate] = []
    @State private var chromeProfiles: [ChromeProfileCandidate] = []

    var body: some View {
        TabView {
            accountsPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tabItem {
                    Label("Accounts", systemImage: "person.crop.circle")
                }

            behaviorPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tabItem {
                    Label("Behavior", systemImage: "gearshape")
                }
        }
        .padding(24)
        .frame(width: 640)
        .frame(minHeight: 430)
        .onAppear {
            browsers = BrowserRegistry.browsers()
            chromeProfiles = ChromeProfileStore.loadProfiles()
            // Accessory apps have no Dock icon; make sure the window comes forward.
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
    }

    private var behaviorPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsPanel("Menu bar counter") {
                Picker("Counter mode", selection: $appState.badgeMode) {
                    ForEach(MenuBarBadgeMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)

                Text("Shows the summed count across enabled accounts beside the menu bar icon, hidden at 0.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsPanel("Behavior") {
                Toggle("Mute desktop notifications", isOn: $appState.muteNotifications)
                Text(
                    "Keep the menu bar counter updating without notification banners. Mail that arrives " +
                        "while muted, or is still waiting when you mute, is not notified later."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Divider()

                Toggle("Show message preview", isOn: $showMessagePreview)
                Text("Show the start of each message in notifications. Previews can appear on the Lock Screen.")
                    .font(.caption).foregroundStyle(.secondary)

                Divider()

                Toggle("Start at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { newValue in
                        LoginItem.set(newValue)
                    }
            }
        }
    }

    private var accountsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Accounts")
                    .font(.headline)

                Spacer()

                Button("Add Google Account") {
                    appState.addGoogleAccount()
                }
                .buttonStyle(.borderedProminent)
            }

            VStack(alignment: .leading, spacing: 12) {
                if appState.accounts.isEmpty {
                    Text("No accounts connected")
                        .font(.headline)
                    Text(accountEmptyDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(
                                Array(appState.accounts.enumerated()),
                                id: \.element.id
                            ) { index, accountState in
                                if index > 0 {
                                    Divider()
                                        .padding(.vertical, 12)
                                }
                                accountRow(accountState)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }

                if let error = appState.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func accountRow(_ state: AccountRuntimeState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: state.status.systemImage)
                    .foregroundStyle(statusTint(for: state.status))
                    .frame(width: 22, height: 22, alignment: .top)

                VStack(alignment: .leading, spacing: 3) {
                    Text(state.account.email)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text("\(state.account.providerID.displayName) · \(accountDetail(for: state))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Open Gmail") {
                    appState.openGmail(accountID: state.account.id)
                }
                .buttonStyle(.bordered)
                .fixedSize()

                AccountActionsMenu(appState: appState, accountState: state)
                    .fixedSize()
            }

            AccountWebmailSettingsView(
                appState: appState,
                accountState: state,
                browsers: browsers,
                chromeProfiles: chromeProfiles
            )

            if let error = state.lastError {
                accountErrorLabel(error)
            }
        }
    }

    private func accountErrorLabel(_ message: String) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
            GridRow {
                Color.clear
                    .frame(width: SettingsFormMetrics.labelWidth)
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var accountEmptyDetail: String {
        return "Add a Google account to start watching Gmail Inbox."
    }

    private func accountDetail(for state: AccountRuntimeState) -> String {
        guard state.account.isEnabled else { return "Disabled." }
        switch state.status {
        case .signedOut:
            return "Ready to sign in."
        case .connecting:
            return "Connecting to Gmail."
        case .connected:
            return "Watching Gmail Inbox."
        case .reconnecting:
            return "Reconnecting to Gmail."
        case .reauthRequired:
            return "Sign in again to refresh access."
        case .error:
            return "Check the last error below."
        }
    }

    private func statusTint(for status: MonitorStatus) -> Color {
        switch status {
        case .connected:
            return .green
        case .connecting, .reconnecting:
            return .orange
        case .reauthRequired, .error:
            return .red
        case .signedOut:
            return .secondary
        }
    }

    private func settingsPanel<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

enum SettingsFormMetrics {
    static let labelWidth: CGFloat = 104
}

struct SettingsFieldRow<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: SettingsFormMetrics.labelWidth, alignment: .trailing)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
