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

    /// The address or username isn't the saved one.
    private var hasUnsavedLogin: Bool {
        guard let configuration = store.configuration else { return !(url + username).isEmpty }
        return configuration.url != (try? TVSeerrClient.validatedURL(url).absoluteString)
            || configuration.username != username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var passwordDetail: LocalizedStringResource {
        if store.isConfigured { return "Leave blank to keep the saved password." }
        return "Saved securely in this Apple TV’s Keychain."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
            // Also shown for a Silo account whose server handles requests
            // itself, with no Seerr connection.
            let silo = SettingsRowValues.siloRequestsStatus(
                availability: requests.availability,
                isSilo: MediaServerProvider.forServerID(registry.activeServerId) == .silo
            )
            if silo != nil || MediaRequestsSource.isAvailable {
                TVSettingsGroup {
                    if let silo {
                        TVSettingsInfoRow(title: "Silo Requests", value: silo.label,
                                          dot: !silo.showsLight ? nil : silo == .configured ? .green : .red)
                    }
                    if MediaRequestsSource.isAvailable {
                        Button { router.navigate(to: .myRequests) } label: {
                            TVSettingsValueLabel(title: Text("My Requests"), link: true)
                                .tvSettingsControl("My Requests", detail: "See what you’ve requested and cancel a pending request.")
                        }
                        .buttonStyle(TVSettingsPaneRowStyle())
                    }
                }
            }
            TVSettingsSectionHeader("SEERR" as String)
            TVSettingsGroup {
                TVSettingsInlineField(title: "Seerr URL", detail: "Your Seerr address, including https:// or http://.") {
                    TextField("https://seerr.example.com" as String, text: $url)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TVSettingsInlineField(title: "Username", detail: "Use your email for a local Seerr account, or your imported Jellyfin or Emby username.") {
                    TextField("Required", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TVSettingsInlineField(title: "Password", detail: passwordDetail) {
                    SecureField(store.isConfigured ? String(localized: "Saved") : String(localized: "Required"), text: $password)
                }
                Button(action: save) {
                    TVSettingsRowLabel(title: busy ? Text("Connecting…") : Text("Save Connection"), detail: nil)
                        .tvSettingsControl("Save Connection", detail: "Check the details and connect.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
            }
            .disabled(busy)
            TVSettingsFooter(TVSettingsScope.footer(message, seerrNote, TVSettingsScope.synced))
            if store.isConfigured {
                TVSettingsGroup {
                    Button(action: disconnect) {
                        Text("Disconnect").font(.tvSettings(26, weight: .medium)).frame(maxWidth: .infinity)
                            .tvSettingsControl("Disconnect", detail: "Forget the Seerr connection for this profile.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                }
                .padding(.top, 20)
                .disabled(busy)
            }
        }
        .modifier(SignInPageHold(isSigningIn: !password.isEmpty || hasUnsavedLogin))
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
