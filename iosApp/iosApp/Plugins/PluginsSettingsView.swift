import SwiftUI

/// Settings > Plugins: TMDb and OpenSubtitles, then the watchlist trackers.
/// Simkl and Trakt are listed only when this build has their app registrations.
struct PluginsSettingsView: View {
    #if os(tvOS)
    @FocusState private var focusedPlugin: String?
    @State private var lastPlugin = "TMDb"

    private func plugin<Destination: View>(
        _ title: LocalizedStringResource, connected: Bool,
        disconnected: LocalizedStringResource = "Not connected",
        detail: LocalizedStringResource? = nil,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            TVSettingsValueLabel(title: Text(title), value: connected ? Text("Connected") : Text(disconnected), link: true)
                .tvSettingsControl(title, detail: detail)
        }
        .buttonStyle(TVSettingsPaneRowStyle())
        .focused($focusedPlugin, equals: title.key)
    }
    #endif

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
            TVSettingsGroup {
                plugin("TMDb", connected: TVTMDbStore.shared.isConfigured, disconnected: "Not available",
                       detail: "Artwork and details from The Movie Database.") {
                    TVTMDbSettingsView()
                }
                plugin("OpenSubtitles", connected: OpenSubtitlesStore.shared.isConnected,
                       detail: "Download subtitles a title doesn’t include.") {
                    OpenSubtitlesSettingsView(inSettings: true)
                }
            }
            TVSettingsSectionHeader("WATCHLISTS", topInset: 19)
            TVSettingsGroup {
                plugin("MDBList", connected: MDBListSyncStore.shared.isConnected) { MDBListSettingsView() }
                if SimklApp.isAvailable {
                    plugin("Simkl", connected: SimklSyncStore.shared.isConnected) { SimklSettingsView() }
                }
                if TraktApp.isAvailable {
                    plugin("Trakt", connected: TraktSyncStore.shared.isConnected) { TraktSettingsView() }
                }
            }
        }
        .defaultFocus($focusedPlugin, lastPlugin)
        .onChange(of: focusedPlugin) { _, plugin in
            if let plugin { lastPlugin = plugin }
        }
        .task {
            TVTMDbStore.shared.reloadForCurrentProfile()
            OpenSubtitlesStore.shared.reload()
            await Self.refreshTrackers()
        }
        #else
        HomeSettingsContent(header: SettingsPageHeader(title: "Plugins", subtitle: "Trailers, subtitles, watch history and watchlists.",
                                                        systemImage: "puzzlepiece.extension")) {
            HomeSettingsGroup {
                NavigationLink { PhoneTMDbSettingsView() } label: {
                    SettingsPanelRow(title: Text("TMDb"),
                                     value: TVTMDbStore.shared.isConfigured ? Text("Connected") : Text("Not available"),
                                     separatorInset: nil) { EmptyView() }
                }
                NavigationLink { OpenSubtitlesSettingsView() } label: {
                    SettingsPanelRow(title: Text("OpenSubtitles"),
                                     value: OpenSubtitlesStore.shared.isConnected ? Text("Connected") : Text("Not connected"),
                                     separatorInset: 16) { EmptyView() }
                }
            }
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Watchlists")) {
                NavigationLink { MDBListSettingsView() } label: {
                    SettingsPanelRow(title: Text("MDBList"),
                                     value: MDBListSyncStore.shared.isConnected ? Text("Connected") : Text("Not connected"),
                                     separatorInset: nil) { EmptyView() }
                }
                if SimklApp.isAvailable {
                    NavigationLink { SimklSettingsView() } label: {
                        SettingsPanelRow(title: Text("Simkl"),
                                         value: SimklSyncStore.shared.isConnected ? Text("Connected") : Text("Not connected"),
                                         separatorInset: 16) { EmptyView() }
                    }
                }
                if TraktApp.isAvailable {
                    NavigationLink { TraktSettingsView() } label: {
                        SettingsPanelRow(title: Text("Trakt"),
                                         value: TraktSyncStore.shared.isConnected ? Text("Connected") : Text("Not connected"),
                                         separatorInset: 16) { EmptyView() }
                    }
                }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .task {
            OpenSubtitlesStore.shared.reload()
            await Self.refreshTrackers()
        }
        #endif
    }

    /// A Silo server that already syncs a tracker for the profile shows as
    /// connected straight away.
    private static func refreshTrackers() async {
        await MDBListSyncStore.shared.refreshServer()
        if SimklApp.isAvailable { await SimklSyncStore.shared.refreshServer() }
        if TraktApp.isAvailable { await TraktSyncStore.shared.refreshServer() }
    }
}

#if os(iOS)
/// Full-width actions inside Settings panels, including centred destructive rows.
struct SettingsActionRowStyle: ButtonStyle {
    var divided = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.white)
            .homeSettingsRow(divided: divided)
            .background(.white.opacity(configuration.isPressed ? 0.07 : 0))
            .opacity(enabled ? 1 : 0.45)
    }
}

struct PluginStatusRow: View {
    let status: String
    let connected: Bool

    var body: some View {
        LabeledContent("Status") {
            HStack(spacing: 6) {
                if connected {
                    Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true)
                }
                Text(status)
            }
            .foregroundStyle(SettingsStagePalette.secondary)
        }
        .homeSettingsRow()
    }
}

struct SettingsExternalAction: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.callout)
                .foregroundStyle(SettingsStagePalette.chevron)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

struct SettingsApprovalCode: View {
    let instruction: LocalizedStringKey
    let code: String

    var body: some View {
        VStack(spacing: 6) {
            Text(instruction).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
            Text(verbatim: code)
                .vividFont(size: 30, weight: .semibold, relativeTo: .title)
                .monospacedDigit()
                .tracking(2.4)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
                .speechSpellsOutCharacters()
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

struct PluginDisconnectRow: View {
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text("Disconnect").frame(maxWidth: .infinity)
        }
    }
}

#endif

#if os(tvOS)
/// Plugin forms and the TMDb reader share the wide Settings column.
struct TVPluginPage<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                TVSettingsPageHeader(title: Text(title))
                content
            }
            .frame(width: 1200, alignment: .leading)
            .padding(.bottom, 260)
        }
        .padding(.top, 150)
        .ignoresSafeArea()
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}

struct TVPluginDisconnectGroup: View {
    let action: () -> Void

    var body: some View {
        TVSettingsGroup {
            Button(role: .destructive, action: action) {
                Text("Disconnect").font(.tvSettings(26, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
        }
        .padding(.top, 22)
    }
}

/// Updates from a running sync stay in the group without adding focus stops.
struct TVPluginSyncRows<Progress: View>: View {
    let status: String
    let syncing: Bool
    /// Nil for a connection the server keeps, which syncs on its own schedule.
    let sync: (() -> Void)?
    @ViewBuilder let progress: Progress

    var body: some View {
        if let sync {
            Button { if !syncing { sync() } } label: { TVSettingsRowLabel(title: "Sync now") }
                .buttonStyle(TVSettingsPaneRowStyle())
                // Dimmed but not disabled while syncing: a disabled control
                // can't hold focus on tvOS, so focus would jump to Disconnect,
                // which the next press would choose.
                .opacity(syncing ? 0.45 : 1)
        }
        VStack(alignment: .leading, spacing: 12) {
            if syncing { progress }
            Text(verbatim: status)
                .font(.tvSettings(26, weight: .medium))
                .opacity(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 21)
    }
}
#endif

/// Connects MDBList with a personal API key and shows the sync's progress.
struct MDBListSettingsView: View {
    @State private var store = MDBListSyncStore.shared
    @State private var key = ""
    @State private var connecting = false
    @State private var message: String?

    var body: some View {
        #if os(tvOS)
        TVPluginPage(title: "MDBList") {
            TVSettingsGroup {
                TVSettingsInfoRow(title: "Status", value: connectionStatus, showsConnectedDot: store.isConnected)
            }
            TVSettingsGroup {
                if store.isConnected {
                    TVPluginSyncRows(status: store.status, syncing: store.isSyncing,
                                     sync: store.isServerManaged ? nil : { store.syncNow() }) {
                        syncProgress
                    }
                } else {
                    TVSettingsInlineField(title: "Personal API key", detail: "Get your free key at mdblist.com/preferences.") {
                        SecureField("Required", text: $key)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    .tvSettingsEnabled(!connecting)
                    Button(action: connect) {
                        TVSettingsRowLabel(title: connecting ? Text("Connecting…") : Text("Connect"), detail: nil)
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .tvSettingsEnabled(!connecting && !key.isEmpty)
                }
            }
            .padding(.top, 22)
            if store.isConnected {
                TVPluginDisconnectGroup(action: disconnect)
            }
            if onServer {
                TVSettingsFooter(TVSettingsScope.footer(message,
                    store.isConnected ? nil : String(localized: "Get your free key at mdblist.com/preferences."),
                    PluginServerCopy.footer))
            } else {
                TVSettingsFooter(TVSettingsScope.footer(message,
                    store.isConnected ? nil : String(localized: "Get your free key at mdblist.com/preferences."),
                    privacy, TVSettingsScope.synced))
            }
        }
        .task { await store.refreshServer() }
        .modifier(SignInPageHold(isSigningIn: !store.isConnected || !key.isEmpty))
        #else
        HomeSettingsContent(header: SettingsPageHeader(title: "MDBList", subtitle: "Connect your MDBList account.", systemImage: "puzzlepiece.extension")) {
            let footer = onServer ? PluginServerCopy.footer : HomeSettingsCopy.footer(privacy, HomeSettingsCopy.synced)
            HomeSettingsGroup {
                PluginStatusRow(status: connectionStatus, connected: store.isConnected)
            }
            HomeSettingsGroup(footer: store.isConnected ? nil : footer) {
                if store.isConnected {
                    // A connection the server keeps follows the server's schedule.
                    if !store.isServerManaged {
                        Button("Sync now") { store.syncNow() }.disabled(store.isSyncing)
                    }
                    if store.isSyncing { syncProgress.homeSettingsRow(divided: true) }
                    Text(store.status).font(.subheadline).foregroundStyle(SettingsStagePalette.secondary)
                        .homeSettingsRow(divided: !store.isServerManaged)
                } else {
                    LabeledContent("MDBList API key") {
                        SecureField("MDBList API key", text: $key, prompt: Text("Required"))
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(connecting)
                    }
                    .homeSettingsRow()
                    Button(connecting ? "Connecting…" : "Connect", action: connect)
                        .buttonStyle(SettingsActionRowStyle(divided: true))
                        .disabled(connecting || key.isEmpty)
                    Link(destination: URL(string: "https://mdblist.com/preferences/")!) {
                        SettingsExternalAction(title: "Get your free API key")
                    }
                    .buttonStyle(SettingsActionRowStyle(divided: true))
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).homeSettingsRow(divided: true)
                }
            }
            if store.isConnected {
                HomeSettingsGroup(footer: footer) { PluginDisconnectRow(action: disconnect) }
            }
        }
        .buttonStyle(SettingsActionRowStyle())
        .task { await store.refreshServer() }
        .modifier(SignInPageHold(isSigningIn: !store.isConnected || !key.isEmpty))
        #endif
    }

    /// The profile's Silo server keeps this connection, or will once
    /// Connect is pressed.
    private var onServer: Bool { store.isServerManaged || store.connectsOnServer }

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

    private var connectionStatus: String {
        connecting ? String(localized: "Connecting…") : store.isConnected ? String(localized: "Connected") : String(localized: "Not connected")
    }

    private var credentialField: some View {
        SecureField("MDBList API key", text: $key)
            .autocorrectionDisabled()
            #if os(iOS) || os(tvOS)
            .textInputAutocapitalization(.never)
            #endif
            .disabled(connecting)
    }

    private var historyHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MDBList")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("Connect your MDBList account.")
                #if os(tvOS)
                .font(.tvSettings(40, weight: .bold, design: .rounded))
                #else
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                #endif
                .fixedSize(horizontal: false, vertical: true)
            Text("Send completed watches to MDBList and sync watchlists both ways. Watchlist matches include titles on your active server.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            integrationLogos
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
            Label("Current watches and resume points stay untouched.", systemImage: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var integrationLogos: some View {
        let logos = [("Jellyfin", "MDBListJellyfin"), ("Emby", "MDBListEmby")]
        #if os(tvOS)
        let size: CGFloat = TVSettingsLayout.scaled(48)
        let spacing: CGFloat = TVSettingsLayout.scaled(16)
        #else
        let size: CGFloat = 32
        let spacing: CGFloat = 8
        #endif
        return HStack(spacing: spacing) {
            ForEach(logos, id: \.0) { name, asset in
                Image(asset)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.22)
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.1)))
                    .accessibilityLabel(name)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apps available through MDBList: Jellyfin and Emby")
    }

    private var privacy: String { String(localized: "Your key is stored in Keychain and syncs through Vivid’s encrypted iCloud vault for the matching server account and profile. Sync shares media identifiers, watched dates and watchlist changes, never server login details. Disconnecting keeps existing history and watchlists.") }

    private func connect() {
        let candidate = key
        connecting = true
        message = nil
        Task { @MainActor in
            defer { connecting = false }
            do {
                try await store.connect(candidate)
                key = ""
                store.syncNow()
            } catch {
                message = error.localizedDescription
                // The server took the key but not every choice.
                if store.isConnected { key = "" }
            }
        }
    }

    private func disconnect() {
        Task { @MainActor in
            do { try await store.disconnect(); key = ""; message = nil }
            catch { message = error.localizedDescription }
        }
    }
}

/// Plugin footers for a tracker the profile's Silo server syncs.
enum PluginServerCopy {
    static var footer: String {
        String(localized: "Your server keeps this connection for the profile and syncs it for every app that uses the server. Disconnecting removes it from the server and keeps your history and lists.")
    }
}
