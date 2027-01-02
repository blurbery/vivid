import SwiftUI

/// Signs in to Simkl with a device code (a QR code on Apple TV) and shows
/// the sync's progress.
struct SimklSettingsView: View {
    @State private var store = SimklSyncStore.shared
    @State private var message: String?

    var body: some View {
        #if os(tvOS)
        TVPluginPage(title: "Simkl") {
            let footer = store.isServerManaged || store.connectsOnServer ? PluginServerCopy.footer : String(localized: "The sign-in stays in this device’s Keychain for the matching server account and profile and isn’t synced through iCloud. Sync shares media identifiers, watched dates and watchlist changes, never server login details. Disconnecting keeps your Simkl history and lists. Sign in separately on each device.")
            TVSettingsGroup {
                TVSettingsInfoRow(title: "Status", value: connectionStatus, showsConnectedDot: store.isConnected)
            }
            TVSettingsGroup {
                if let prompt = store.signIn {
                    signInCode(prompt).padding(30)
                    Button(action: store.cancelSignIn) { TVSettingsRowLabel(title: "Cancel") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                } else if !store.isConnected {
                    Button { store.beginSignIn() } label: { TVSettingsRowLabel(title: "Sign in with Simkl") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                } else {
                    TVPluginSyncRows(status: store.status, syncing: store.isSyncing,
                                     sync: store.isServerManaged ? nil : { store.syncNow() }) {
                        syncProgress
                    }
                }
            }
            .padding(.top, 22)
            if showsDisconnect {
                TVPluginDisconnectGroup(action: disconnect)
            }
            TVSettingsFooter(TVSettingsScope.footer(message ?? store.signInMessage, footer))
        }
        .task { await store.refreshServer() }
        .modifier(SignInPageHold(isSigningIn: store.signIn != nil))
        #else
        HomeSettingsContent(header: SettingsPageHeader(title: "Simkl", subtitle: "Connect your Simkl account.", systemImage: "puzzlepiece.extension")) {
            let footer = store.isServerManaged || store.connectsOnServer ? PluginServerCopy.footer : String(localized: "The sign-in stays in this device’s Keychain for the matching server account and profile and isn’t synced through iCloud. Sync shares media identifiers, watched dates and watchlist changes, never server login details. Disconnecting keeps your Simkl history and lists. Sign in separately on each device.")
            HomeSettingsGroup {
                PluginStatusRow(status: connectionStatus, connected: store.isConnected)
            }
            HomeSettingsGroup(footer: showsDisconnect ? nil : footer) {
                if let prompt = store.signIn {
                    signInCode(prompt).padding(.vertical, 6).homeSettingsRow()
                    Link(destination: prompt.approvalURL) {
                        SettingsExternalAction(title: "Open Simkl")
                    }
                    .buttonStyle(SettingsActionRowStyle(divided: true))
                    Button("Cancel", role: .cancel) { store.cancelSignIn() }
                        .buttonStyle(SettingsActionRowStyle(divided: true))
                } else if !store.isConnected {
                    Button("Sign in with Simkl") { store.beginSignIn() }
                } else {
                    // A connection the server keeps follows the server's schedule.
                    if !store.isServerManaged {
                        Button("Sync now") { store.syncNow() }.disabled(store.isSyncing)
                    }
                    if store.isSyncing { syncProgress.homeSettingsRow(divided: true) }
                    Text(store.status).font(.subheadline).foregroundStyle(SettingsStagePalette.secondary)
                        .homeSettingsRow(divided: !store.isServerManaged)
                }
                if let notice = message ?? store.signInMessage {
                    Text(notice).font(.footnote).foregroundStyle(.secondary).homeSettingsRow(divided: true)
                }
            }
            if showsDisconnect {
                HomeSettingsGroup(footer: footer) { PluginDisconnectRow(action: disconnect) }
            }
        }
        .buttonStyle(SettingsActionRowStyle())
        .task { await store.refreshServer() }
        .modifier(SignInPageHold(isSigningIn: store.signIn != nil))
        #endif
    }

    @ViewBuilder
    private var syncProgress: some View {
        if let progress = store.syncProgress {
            VStack(alignment: .leading, spacing: 8) {
                Text(progress.description).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .tint(.green)
                    .accessibilityLabel(progress.description)
            }
        }
    }

    private func signInCode(_ prompt: SimklSyncStore.SignInPrompt) -> some View {
        #if os(tvOS)
        HStack(alignment: .center, spacing: TVSettingsLayout.scaled(32)) {
            QRCodeView(content: prompt.approvalURL.absoluteString, size: TVSettingsLayout.scaled(220))
                .padding(TVSettingsLayout.scaled(12))
                .background(.white, in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(12)) {
                Text("Scan the code with your phone, or go to \(prompt.verificationURL.host ?? "simkl.com")\(prompt.verificationURL.path) and enter:")
                    .font(.tvSettings(26))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: prompt.userCode)
                    .font(.tvSettings(56, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .speechSpellsOutCharacters()
                Text("Vivid connects once you approve it on Simkl.")
                    .font(.tvSettings(24))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #else
        SettingsApprovalCode(instruction: "Enter this code at Simkl", code: prompt.userCode)
        #endif
    }

    private var connectionStatus: String {
        if store.isConnected { return String(localized: "Connected") }
        if store.signIn != nil { return String(localized: "Waiting for approval") }
        return String(localized: "Not connected")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "Simkl")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("Connect your Simkl account.")
                #if os(tvOS)
                .font(.tvSettings(40, weight: .bold, design: .rounded))
                #else
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                #endif
                .fixedSize(horizontal: false, vertical: true)
            Text("Send completed watches to Simkl and keep its Plan to Watch list in step with your watchlist. Watchlist matches include titles on your active server.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("Current watches and resume points stay untouched.", systemImage: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var privacy: String { String(localized: "Each device signs in to Simkl separately. The sign-in stays in this device’s Keychain for the matching server account and profile and isn’t synced through iCloud. Sync shares media identifiers, watched dates and watchlist changes, never server login details. Disconnecting keeps your Simkl history and lists.") }

    /// Also after Simkl ends the sign-in, to clear the watches waiting for it.
    private var showsDisconnect: Bool { store.isConnected || (store.waitsForSignIn && store.signIn == nil) }

    private func disconnect() {
        Task { @MainActor in
            do { try await store.disconnect(); message = nil }
            catch { message = error.localizedDescription }
        }
    }
}
