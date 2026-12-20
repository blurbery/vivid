#if os(tvOS)
import SwiftUI

/// Settings > Requests on Apple TV: My Requests, then the Seerr address and
/// login for the active account and profile.
struct TVSeerrSettingsPane: View {
    @State private var store = TVSeerrConnectionStore.shared
    @State private var requests = RequestsFeatureStore.shared
    @State private var registry = ServerRegistry.shared
    @State private var accounts = TVSavedAccountStore.shared
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @Environment(AppRouter.self) private var router

    /// What a Silo profile is told about Seerr when its server takes
    /// requests itself, or refuses this profile.
    private var seerrNote: String? {
        let account = accounts.activeAccount
        let name = account?.serverName.flatMap { $0.isEmpty ? nil : $0 } ?? account?.defaultServerLabel ?? "Silo"
        return SettingsRowValues.seerrNote(
            availability: requests.availability,
            isSilo: MediaServerProvider.forServerID(registry.activeServerId) == .silo,
            serverName: name
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(18)) {
            // Also shown for a Silo account whose server handles requests
            // itself, with no Seerr connection.
            if MediaRequestsSource.isAvailable {
                TVSettingsGroup {
                    Button { router.navigate(to: .myRequests) } label: {
                        TVSettingsRowLabel(title: "My Requests", detail: "See what you've requested and cancel a pending request.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
            }
            TVSettingsSectionHeader("SEERR" as String)
            TVSettingsGroup {
                TVSettingsFieldRow(title: "Seerr URL", detail: "Your Seerr address, including https:// or http://.") {
                    TextField("https://seerr.example.com" as String, text: $url)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TVSettingsFieldRow(title: "Username", detail: "Use your email for a local Seerr account, or your imported Jellyfin/Emby username.") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TVSettingsFieldRow(title: "Password", detail: store.isConfigured ? "Leave blank to keep the saved password." : "Saved securely in this Apple TV's Keychain.") {
                    SecureField("Password", text: $password)
                }
                Button(action: save) {
                    TVSettingsRowLabel(title: busy ? "Connecting…" : "Save Connection", detail: "Validate this account and enable requests in Search.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                if store.isConfigured {
                    Button(action: disconnect) {
                        TVSettingsRowLabel(title: "Disconnect", detail: "Remove this Seerr connection from matching accounts and profiles across iCloud devices.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
            }
            .disabled(busy)
            if let message {
                Text(message).font(.tvSettings(20)).foregroundStyle(.secondary).padding(.horizontal, TVSettingsLayout.scaled(24))
            }
            if let seerrNote {
                TVSettingsFooter(seerrNote)
            }
        }
        .onAppear {
            if let config = store.configuration { url = config.url; username = config.username }
        }
    }

    private func save() {
        busy = true
        message = nil
        Task { @MainActor in
            do {
                try await store.connect(url: url, username: username, password: password)
                password = ""
                message = String(localized: "Connected. Available to request is now enabled in Search.")
            } catch {
                message = error.localizedDescription
            }
            busy = false
        }
    }

    private func disconnect() {
        do {
            try store.disconnect()
            password = ""
            message = String(localized: "Disconnected. Request results are hidden.")
        } catch {
            message = error.localizedDescription
        }
    }
}
#endif
