#if os(iOS)
import SwiftUI

/// Settings > General > Downloads: Wi-Fi only, monitoring defaults (every
/// server type), cleanup and storage.
struct DownloadsSettingsView: View {
    @State private var showsRemoveAll = false
    /// The server and profile whose downloads the confirmation was shown for.
    @State private var removeAllScope: DownloadScope?
    @AppStorage(SharedStorage.profileIdKey, store: SharedDefaults.shared.suite) private var profileID: String?

    init() {}

    private var manager: DownloadManager { .shared }

    var body: some View {
        @Bindable var settings = DownloadSettings.shared
        Form {
            SettingsPageHeader(
                title: "Downloads",
                subtitle: "Wi-Fi, cleanup, and storage preferences.",
                systemImage: "arrow.down.circle.fill"
            )
            .settingsPageHeaderRow()
            Section {
                Toggle("Download over Wi-Fi only", isOn: $settings.wifiOnlyTransfers)
                    .tint(Color.vividAccent)
            } header: {
                Text("Downloads")
            } footer: {
                Text("You choose the version and quality each time you download.")
            }
            // These defaults feed the monitoring sheet. Emby and Jellyfin keep
            // a number of unwatched episodes, which Silo's rules don't use.
            Section {
                if MediaServerProvider.active.monitorsSeriesOnDevice {
                    Picker("Episodes to Keep", selection: $settings.monitoringKeepUnwatchedByDefault) {
                        ForEach(
                            DownloadEngine.DeviceMonitoring.keepChoices(including: settings.monitoringKeepUnwatchedByDefault),
                            id: \.self
                        ) { count in
                            Text("Next \(count) Unwatched").tag(count)
                        }
                    }
                }
                Toggle("Delete watched episodes", isOn: $settings.monitoringDeletesWatchedByDefault)
                    .tint(Color.vividAccent)
                Stepper(value: $settings.monitoringLimitGBByDefault, in: 0...1000, step: 5) {
                    if settings.monitoringLimitGBByDefault == 0 {
                        Text("Storage limit: Unlimited")
                    } else {
                        Text("Storage limit: \(settings.monitoringLimitGBByDefault) GB")
                    }
                }
            } header: {
                Text("Series Monitoring Defaults")
            }
            Section {
                Toggle("Keep watched downloads", isOn: $settings.keepsWatchedDownloads)
                    .tint(Color.vividAccent)
            } header: {
                Text("Cleanup")
            } footer: {
                Text("When off, the Downloads tab suggests freeing up space by removing items you've finished watching.")
            }
            Section {
                HStack {
                    Text("Used")
                    Spacer()
                    Text(verbatim: DownloadScreens.byteText(manager.bytesOnDisk))
                        .foregroundStyle(Color.vividSecondaryText)
                }
                // Offered only once this profile's own downloads are loaded.
                if let scope = manager.loadedScope, !manager.records.isEmpty {
                    Button("Remove All Downloads", role: .destructive) {
                        removeAllScope = scope
                        showsRemoveAll = true
                    }
                }
            } header: {
                Text("Storage")
            }
        }
        .settingsListChrome()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .vividToolbarColorSchemeDark()
        .confirmationDialog("Remove all downloaded files?", isPresented: $showsRemoveAll, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) {
                guard let scope = removeAllScope else { return }
                Task { await manager.removeAllDownloads(confirmedFor: scope) }
            }
            Button("Cancel", role: .cancel) {}
        }
        // This page can open before the Downloads tab has loaded the
        // profile's downloads, and the profile can change while it is open.
        .task(id: profileID) {
            await manager.activateScopeIfNeeded()
        }
    }
}
#endif
