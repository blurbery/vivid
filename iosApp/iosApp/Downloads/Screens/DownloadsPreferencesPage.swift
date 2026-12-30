#if os(iOS)
import SwiftUI

/// Settings > Downloads for the active profile and server.
struct DownloadsSettingsView: View {
    @State private var showsRemoveAll = false
    /// The server and profile whose downloads the confirmation was shown for.
    @State private var removeAllScope: DownloadScope?
    @AppStorage(SharedStorage.profileIdKey, store: SharedDefaults.shared.suite) private var profileID: String?

    init() {}

    private var manager: DownloadManager { .shared }
    private var profile: String {
        HomeSettingsCopy.profile ?? String(localized: "Profile")
    }
    private var server: String {
        TVSavedAccountStore.shared.activeAccount?.serverLabel
            ?? ServerRegistry.shared.activeServer?.displayName ?? String(localized: "Media server")
    }

    var body: some View {
        @Bindable var settings = DownloadSettings.shared
        let scope = HomeSettingsCopy.local
        HomeSettingsContent(header: SettingsPageHeader(title: "Downloads", subtitle: "Wi-Fi, cleanup, and storage preferences.",
                                                       systemImage: "arrow.down.circle.fill")) {
            HomeSettingsGroup(footer: HomeSettingsCopy.footer(
                String(localized: "With this on, downloads also wait on a Personal Hotspot and on Wi-Fi in Low Data Mode."),
                String(localized: "You choose the version and quality each time you download."), scope
            )) {
                Toggle("Download over Wi-Fi Only", isOn: $settings.wifiOnlyTransfers)
                    .homeSettingsRow()
                    .onChange(of: settings.wifiOnlyTransfers) { _, isOn in
                        if !isOn { manager.followWiFiOnlyTurnedOff() }
                    }
            }
            seriesSection(scope: scope)
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Clean-Up"), footer: HomeSettingsCopy.footer(
                String(localized: "When off, the Downloads tab suggests freeing up space by removing items you’ve finished watching."),
                scope
            )) {
                Toggle("Keep Watched Downloads", isOn: $settings.keepsWatchedDownloads)
                    .homeSettingsRow()
            }
            storageSection
        }
    }

    private func seriesSection(scope: String?) -> some View {
        @Bindable var settings = DownloadSettings.shared
        let monitors = MediaServerProvider.active.monitorsSeriesOnDevice
        let keep = settings.monitoringKeepUnwatchedByDefault
        let limit = settings.monitoringLimitGBByDefault
        let limitLabel = limit == 0 ? String(localized: "Unlimited") : String(localized: "\(limit) GB")
        return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("New Series Downloads"), footer: HomeSettingsCopy.footer(
            String(localized: "For series you start downloading from now on."), scope
        )) {
            if monitors {
                PlaybackSettingsMenu(title: "Episodes to Keep", value: String(localized: "Next \(keep) Unwatched"),
                                     selection: $settings.monitoringKeepUnwatchedByDefault, divided: false) {
                    ForEach(DownloadEngine.DeviceMonitoring.keepChoices(including: keep), id: \.self) { count in
                        Text("Next \(count) Unwatched").tag(count)
                    }
                }
            }
            Toggle("Delete Watched Episodes", isOn: $settings.monitoringDeletesWatchedByDefault)
                .homeSettingsRow(divided: monitors)
            Stepper(value: $settings.monitoringLimitGBByDefault, in: 0...1000, step: 5) {
                LabeledContent("Storage Limit") {
                    Text(verbatim: limitLabel).foregroundStyle(SettingsStagePalette.secondary)
                }
            }
            .accessibilityLabel("Storage Limit")
            .accessibilityValue(Text(verbatim: limitLabel))
            .homeSettingsRow(divided: true)
        }
    }

    private var storageSection: some View {
        let device = HomeSettingsCopy.device
        let footer = String(localized: "Downloaded files are stored on this \(device). Used counts \(profile)’s downloads from \(server) only.")
        return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Storage"), footer: footer) {
            LabeledContent("Used") {
                Text(verbatim: DownloadScreens.byteText(manager.bytesOnDisk)).foregroundStyle(SettingsStagePalette.secondary)
            }
            .homeSettingsRow()
            // Offered only once this profile's own downloads are loaded.
            if let loaded = manager.loadedScope, !manager.records.isEmpty {
                Button(role: .destructive) {
                    removeAllScope = loaded
                    showsRemoveAll = true
                } label: {
                    Text("Remove All Downloads")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .homeSettingsRow(divided: true)
                }
                .buttonStyle(SettingsPanelRowStyle())
                .confirmationDialog("Remove all downloaded files?", isPresented: $showsRemoveAll, titleVisibility: .visible) {
                    Button("Remove All", role: .destructive) {
                        guard let scope = removeAllScope else { return }
                        Task { await manager.removeAllDownloads(confirmedFor: scope) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes \(profile)’s downloads from this \(device).")
                }
            }
        }
        .onChange(of: manager.currentScope) { showsRemoveAll = false }
        // This page can open before the Downloads tab has loaded the
        // profile's downloads, and the profile can change while it is open.
        .task(id: profileID) {
            await manager.activateScopeIfNeeded()
        }
    }
}
#endif
