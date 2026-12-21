import SwiftUI

struct AccountWebmailSettingsView: View {
    @ObservedObject var appState: AppState
    let accountState: AccountRuntimeState
    let browsers: [BrowserCandidate]
    let chromeProfiles: [ChromeProfileCandidate]

    private var selectedBrowserBinding: Binding<String> {
        Binding(
            get: { selectedBrowserCandidate.id },
            set: { newBrowserID in
                let preference = Self.preference(
                    selectingBrowser: newBrowserID,
                    current: accountState.account.webmailOpenPreference,
                    browsers: browsers
                )
                appState.updateWebmailPreference(accountID: accountState.account.id, preference: preference)
            }
        )
    }

    private var selectedChromeProfileBinding: Binding<String> {
        Binding(
            get: { accountState.account.webmailOpenPreference?.chromeProfileDirectory ?? "" },
            set: { newDirectory in
                let preference = Self.preference(
                    selectingChromeProfile: newDirectory,
                    current: accountState.account.webmailOpenPreference,
                    browsers: browsers
                )
                appState.updateWebmailPreference(accountID: accountState.account.id, preference: preference)
            }
        )
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            SettingsFieldRow("Open with") {
                Picker("Open with", selection: selectedBrowserBinding) {
                    ForEach(browserOptions) { browser in
                        Text(browserLabel(for: browser)).tag(browser.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 260, alignment: .leading)
            }

            if selectedBrowserCandidate.supportsChromeProfiles {
                SettingsFieldRow("Chrome profile") {
                    Picker("Chrome profile", selection: selectedChromeProfileBinding) {
                        ForEach(chromeProfileOptions) { option in
                            Text(option.label).tag(option.directory)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 360, alignment: .leading)
                }
            }

            if let warning = missingSelectionWarning {
                GridRow {
                    Color.clear
                        .frame(width: SettingsFormMetrics.labelWidth)
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let error = accountState.webmailOpenError {
                GridRow {
                    Color.clear
                        .frame(width: SettingsFormMetrics.labelWidth)
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.leading, 34)
    }

    private var browserOptions: [BrowserCandidate] {
        BrowserRegistry.browserOptions(
            matching: accountState.account.webmailOpenPreference,
            browsers: browsers
        )
    }

    private var selectedBrowserCandidate: BrowserCandidate {
        BrowserRegistry.candidate(
            matching: accountState.account.webmailOpenPreference,
            browsers: browsers
        )
    }

    private var missingSelectedBrowserID: String? {
        guard !browsers.contains(where: { $0.id == selectedBrowserCandidate.id }) else { return nil }
        guard accountState.account.webmailOpenPreference != nil else { return nil }
        return selectedBrowserCandidate.id
    }

    private var chromeProfileOptions: [ChromeProfilePickerOption] {
        Self.chromeProfileOptions(
            savedDirectory: accountState.account.webmailOpenPreference?.chromeProfileDirectory,
            profiles: chromeProfiles
        )
    }

    private var missingChromeProfileDirectory: String? {
        Self.missingChromeProfileDirectory(
            savedDirectory: accountState.account.webmailOpenPreference?.chromeProfileDirectory,
            profiles: chromeProfiles
        )
    }

    private var missingSelectionWarning: String? {
        if let browserID = missingSelectedBrowserID,
           let browser = browserOptions.first(where: { $0.id == browserID }) {
            return "Selected browser is not currently detected: \(browser.displayName)."
        }
        if selectedBrowserCandidate.supportsChromeProfiles, let missingChromeProfileDirectory {
            return "Selected Chrome profile is not currently detected: \(missingChromeProfileDirectory)."
        }
        return nil
    }

    private func browserLabel(for browser: BrowserCandidate) -> String {
        if browser.id == missingSelectedBrowserID {
            return "\(browser.displayName) (missing)"
        }
        return browser.displayName
    }

    nonisolated static func preference(
        selectingBrowser browserID: String,
        current: WebmailOpenPreference?,
        browsers: [BrowserCandidate]
    ) -> WebmailOpenPreference? {
        let candidate = BrowserRegistry.browserOptions(matching: current, browsers: browsers)
            .first(where: { $0.id == browserID }) ?? .systemDefault
        return BrowserRegistry.preference(
            for: candidate,
            chromeProfileDirectory: current?.chromeProfileDirectory
        )
    }

    nonisolated static func preference(
        selectingChromeProfile directory: String,
        current: WebmailOpenPreference?,
        browsers: [BrowserCandidate]
    ) -> WebmailOpenPreference? {
        BrowserRegistry.preference(
            for: BrowserRegistry.candidate(matching: current, browsers: browsers),
            chromeProfileDirectory: directory.isEmpty ? nil : directory
        )
    }

    nonisolated static func chromeProfileOptions(
        savedDirectory: String?,
        profiles: [ChromeProfileCandidate]
    ) -> [ChromeProfilePickerOption] {
        var options = [
            ChromeProfilePickerOption(directory: "", label: "Default (no explicit profile)")
        ]
        options += profiles.map { profile in
            ChromeProfilePickerOption(directory: profile.directory, label: profile.pickerLabel)
        }
        if let missingDirectory = missingChromeProfileDirectory(
            savedDirectory: savedDirectory,
            profiles: profiles
        ) {
            options.append(
                ChromeProfilePickerOption(directory: missingDirectory, label: "\(missingDirectory) (missing)")
            )
        }
        return options
    }

    nonisolated static func missingChromeProfileDirectory(
        savedDirectory: String?,
        profiles: [ChromeProfileCandidate]
    ) -> String? {
        guard let savedDirectory, !savedDirectory.isEmpty else { return nil }
        guard !profiles.contains(where: { $0.directory == savedDirectory }) else { return nil }
        return savedDirectory
    }
}

struct ChromeProfilePickerOption: Identifiable, Equatable {
    let directory: String
    let label: String

    var id: String { directory }
}
