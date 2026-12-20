#if os(iOS)
import SwiftUI

extension SettingsView {
    /// Settings > General: language, posters, the tab bar, alerts and the
    /// device's own search.
    struct GeneralPage: View {
        @State private var language = VividAppLanguage.saved
        @State private var reopenLanguage: VividAppLanguage?
        @State private var showsReopen = false
        @State private var cards = TVHomeCardPreferences.shared
        @State private var episodeAlerts = EpisodeAirNotifications.shared
        @State private var librarySpotlight = LibrarySpotlightPreferences.shared
        @Environment(\.openURL) private var openURL
        @Environment(\.scenePhase) private var scenePhase

        /// Apple's search on the device's Home Screen, outside Vivid, named
        /// after the device so nobody mistakes it for Home's spotlight.
        private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

        private var librarySearchSection: some View {
            Section {
                Toggle(isOn: Binding(get: { librarySpotlight.isEnabled },
                                     set: { LibrarySpotlightIndexer.shared.setEnabled($0) })) {
                    if isPad {
                        Text("Show Library in iPad Search",
                             comment: "Settings switch on iPad: lets the iPad’s built-in search (Spotlight, on the Home Screen, outside Vivid) find titles from the active profile’s library")
                    } else {
                        Text("Show Library in iPhone Search",
                             comment: "Settings switch on iPhone: lets the iPhone’s built-in search (Spotlight, on the Home Screen, outside Vivid) find titles from the active profile’s library")
                    }
                }
            } header: {
                if isPad {
                    PhoneSettingsSectionHeader(String(localized: "iPad Search",
                                                      comment: "Settings section header on iPad for the iPad’s built-in search (Spotlight) on the Home Screen, outside Vivid"))
                } else {
                    PhoneSettingsSectionHeader(String(localized: "iPhone Search",
                                                      comment: "Settings section header on iPhone for the iPhone’s built-in search (Spotlight) on the Home Screen, outside Vivid"))
                }
            } footer: {
                if isPad {
                    Text("Lets your iPad’s built-in search find titles from this profile’s library. Swipe down on your Home Screen, type a title and tap it to open it in Vivid. This search is outside the app. Vivid adds titles only for a profile without a PIN that it always opens without asking who’s watching, and removes them when that changes.",
                         comment: "Settings footer under the Show Library in iPad Search switch on iPad")
                } else {
                    Text("Lets your iPhone’s built-in search find titles from this profile’s library. Swipe down on your Home Screen, type a title and tap it to open it in Vivid. This search is outside the app. Vivid adds titles only for a profile without a PIN that it always opens without asking who’s watching, and removes them when that changes.",
                         comment: "Settings footer under the Show Library in iPhone Search switch on iPhone")
                }
            }
        }

        var body: some View {
            List {
                SettingsPageHeader(title: "General", subtitle: "App-level options for this device.", systemImage: "gearshape")
                    .settingsPageHeaderRow()
                Section {
                    Picker("Language", selection: languageSelection) {
                        Text("System").tag(VividAppLanguage.system)
                        ForEach(VividAppLanguage.allCases.filter { $0 != .system }) {
                            Text(verbatim: $0.nativeName ?? "").tag($0)
                        }
                    }
                } header: {
                    PhoneSettingsSectionHeader("Language")
                } footer: {
                    Text("System follows this device’s language. A new choice takes effect after you close Vivid in the app switcher and open it again.")
                }
                Section {
                    Picker("Captions", selection: Binding(get: { cards.presentation.caption },
                                                          set: { cards.setCaptionStyle($0) })) {
                        ForEach(CardCaptionStyle.allCases) { Text(verbatim: $0.title).tag($0) }
                    }
                    Button("Use Profile Default") { cards.reset() }
                        .foregroundStyle(.white)
                } header: {
                    PhoneSettingsSectionHeader("Poster Configuration")
                } footer: {
                    Text("Captions apply across Home, Search and Library. Title & Year, Title Only and Artwork Only keep the same text size and left alignment. Episodes show episode details instead of the year.")
                }
                Section {
                    NavigationLink("Customise Tab Bar") { TabBarEditor() }
                } header: { PhoneSettingsSectionHeader("Tab Bar") }
                calendarSection
                librarySearchSection
                VividCopyrightFooter()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .settingsListChrome()
            .navigationTitle("")
            .alert("Reopen Vivid", isPresented: $showsReopen, presenting: reopenLanguage) { _ in
                Button("OK", role: .cancel) {}
            } message: { language in
                if language == .system {
                    Text("Vivid will use this device’s language the next time it opens. Close Vivid in the app switcher, then open it again.")
                } else {
                    Text("Vivid will use \(language.nativeName ?? "") the next time it opens. Close Vivid in the app switcher, then open it again.")
                }
            }
        }

        private var calendarSection: some View {
            Section {
                Picker("New Episode Alerts", selection: Binding(get: { episodeAlerts.mode }, set: { mode in
                    Task { await episodeAlerts.setMode(mode) }
                })) {
                    Text("Off").tag(EpisodeAlertMode.off)
                    Text("When It Airs").tag(EpisodeAlertMode.air)
                    Text("When Available on My Server").tag(EpisodeAlertMode.available)
                    Text("Both").tag(EpisodeAlertMode.both)
                }
                Toggle("Request Alerts", isOn: Binding(get: { episodeAlerts.requestsEnabled }, set: { enabled in
                    Task { await episodeAlerts.setRequests(enabled) }
                }))
                if episodeAlerts.notificationsDenied,
                   let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                        .foregroundStyle(.white)
                }
            } header: {
                PhoneSettingsSectionHeader("Calendar")
            } footer: {
                if episodeAlerts.notificationsDenied {
                    Text("Notifications are off for Vivid. Turn them on in the Settings app to get alerts.")
                } else {
                    Text("Air alerts cover two weeks of Calendar’s Upcoming. Vivid checks this profile’s server for available episodes and requests when you open the app. Alerts may be delayed.")
                }
            }
            .task { await episodeAlerts.refreshAuthorization() }
            // Coming back from the Settings app picks up the new permission.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await episodeAlerts.refreshAuthorization() }
            }
        }

        private var languageSelection: Binding<VividAppLanguage> {
            Binding(get: { language }, set: { choice in
                language = choice
                VividAppLanguage.save(choice)
                if VividAppLanguage.needsReopen(for: choice) {
                    reopenLanguage = choice
                    showsReopen = true
                } else {
                    showsReopen = false
                }
            })
        }

    }

    /// Settings > Home: the Spotlight, the rows under it, and what Home has
    /// saved on this device.
    struct HomePage: View {
        @State private var spotlight = TVHomeSpotlightPreferences.shared
        @State private var sections = HomeSectionPreferences.shared
        @State private var studios = StudiosNetworksStore.shared
        @State private var collections = HomeCollectionsStore.shared
        @State private var tmdb = TVTMDbStore.shared
        @State private var registry = ServerRegistry.shared

        private var provider: MediaServerProvider { MediaServerProvider.forServerID(registry.activeServerId) }

        var body: some View {
            List {
                SettingsPageHeader(title: "Home", subtitle: "Spotlight, Home sections, studios and collections.", systemImage: "house")
                    .settingsPageHeaderRow()
                Section {
                    NavigationLink { SpotlightPage() } label: {
                        LabeledContent("Spotlight") {
                            Text(verbatim: SettingsRowValues.spotlight(selectedRowIDs: spotlight.selectedRowIDs))
                        }
                    }
                    NavigationLink { HomeSectionsEditor() } label: {
                        LabeledContent("Home Sections") {
                            Text(verbatim: SettingsRowValues.homeSections(visibleRows: sections.visibleRowCount))
                        }
                    }
                    NavigationLink { PhoneStudiosNetworksSettingsView() } label: {
                        LabeledContent("Studios & Networks") {
                            Text(!tmdb.isConfigured ? "Needs sign-in" : studios.isEnabled ? "On" : "Off")
                        }
                    }
                    NavigationLink { PhoneHomeCollectionsSettingsView() } label: {
                        LabeledContent("Collections") {
                            Text(collections.isEnabled ? "On" : "Off")
                        }
                    }
                    if provider == .emby {
                        Toggle("Combine Next Up with Continue Watching",
                               isOn: Binding(get: { sections.combineEmbyNextUp }, set: { sections.setCombineEmbyNextUp($0) }))
                    } else if provider == .jellyfin {
                        Toggle("Combine Next Up with Continue Watching",
                               isOn: Binding(get: { sections.combineJellyfinNextUp }, set: { sections.setCombineJellyfinNextUp($0) }))
                    }
                }
                Section {
                    NavigationLink("Home Cache") { MetadataPage() }
                } header: { PhoneSettingsSectionHeader("Storage") }
            }
            .settingsListChrome()
            .navigationTitle("")
            .onAppear(perform: refreshStores)
            .onChange(of: registry.activeServerId) { refreshStores() }
        }

        private func refreshStores() {
            spotlight.refresh()
            sections.refresh()
            collections.refresh()
        }
    }

    /// Settings > Requests: what this profile has requested, and its Seerr
    /// connection.
    struct RequestsPage: View {
        @State private var store = TVSeerrConnectionStore.shared
        @State private var requests = RequestsFeatureStore.shared
        @State private var registry = ServerRegistry.shared
        @State private var accounts = TVSavedAccountStore.shared
        @State private var url = ""
        @State private var username = ""
        @State private var password = ""
        @State private var busy = false
        @State private var message: String?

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
            List {
                SettingsPageHeader(title: "Requests", subtitle: "Media requests", systemImage: "tray.and.arrow.down")
                    .settingsPageHeaderRow()
                // Also shown for a Silo account whose server handles
                // requests itself, with no Seerr connection.
                if MediaRequestsSource.isAvailable {
                    Section {
                        NavigationLink("My Requests") { MyRequestsView().duoStripBackButton() }
                    }
                }
                Section {
                    LabeledContent("Status") {
                        Text(busy ? "Connecting…" : store.isConfigured ? "Connected" : "Not configured")
                    }
                    TextField("Server URL", text: $url)
                        .keyboardType(.URL)
                    TextField("Username or email", text: $username)
                    SecureField("Password", text: $password)
                    Button("Save Connection", action: save)
                        .disabled(busy)
                    if store.isConfigured {
                        Button("Disconnect", role: .destructive, action: disconnect)
                            .disabled(busy)
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    PhoneSettingsSectionHeader("Seerr" as String)
                } footer: {
                    if let seerrNote {
                        Text(verbatim: seerrNote)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .settingsListChrome()
            .navigationTitle("")
            .onAppear {
                if let configuration = store.configuration {
                    url = configuration.url
                    username = configuration.username
                }
            }
        }

        private func save() {
            busy = true
            Task {
                do {
                    try await store.connect(url: url, username: username, password: password)
                    AvailabilityNotifications.shared.refresh(scope: EpisodeAirNotifications.activeScope(), force: true)
                    password = ""
                    message = String(localized: "Connected")
                } catch {
                    message = error.localizedDescription
                }
                busy = false
            }
        }

        private func disconnect() {
            do {
                try store.disconnect()
                AvailabilityNotifications.shared.refresh(scope: EpisodeAirNotifications.activeScope(), force: true)
                password = ""
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }

    /// Settings > Home > Spotlight: which Home rows feed the discovery
    /// spotlight.
    struct SpotlightPage: View {
        @State private var spotlight = TVHomeSpotlightPreferences.shared
        @State private var sections: [ResolvedSection] = []

        var body: some View {
            List {
                SettingsPageHeader(title: "Spotlight", subtitle: "Choose up to three rows for your discovery spotlight.",
                                   systemImage: "rectangle.3.group")
                    .settingsPageHeaderRow()
                Section {
                    ForEach(spotlight.sourceSections(from: sections)) { section in
                        Button { spotlight.toggle(section.id) } label: {
                            HStack {
                                Text(section.title)
                                Spacer()
                                if spotlight.selectedRowIDs?.contains(section.id) == true {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } header: {
                    PhoneSettingsSectionHeader("Discovery Spotlight")
                } footer: {
                    Text("Choose up to three Home sections for Discovery Spotlight.")
                }
            }
            .settingsListChrome()
            .navigationTitle("")
            .onAppear {
                TVHomeMetadataCache.shared.hydrate()
                if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                    show(cached.sections)
                }
            }
            .task {
                guard let response = try? await StartupContentPrefetcher.fetchHomeSections(), !Task.isCancelled else { return }
                show(response.sections)
            }
        }

        private func show(_ rows: [ResolvedSection]) {
            sections = rows.filter { !$0.items.isEmpty }
            spotlight.initializeIfNeeded(from: sections)
        }
    }

    /// Settings > Home > Home Cache: the Home content saved on this device.
    /// It was the Metadata page, and keeps that name in code.
    struct MetadataPage: View {
        @State private var cache = TVHomeMetadataCache.shared

        var body: some View {
            List {
                SettingsPageHeader(title: "Home Cache", subtitle: "Manage Home content saved on this device.", systemImage: "internaldrive")
                    .settingsPageHeaderRow()
                Section {
                    ForEach(cache.statuses) { status in
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(status.title)
                                Text(status.updatedAt == nil ? "Not cached" : "\(status.count) items saved")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                if let date = status.updatedAt {
                                    Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button { cache.clear(status.id) } label: {
                                Image(systemName: "trash")
                                    .frame(width: 44, height: 44)
                                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear \(status.title) cache")
                        }
                    }
                } header: {
                    PhoneSettingsSectionHeader("Home Screen")
                } footer: {
                    Text("Spotlight and your enabled Home rows are saved on this device for the current server and profile. Each row keeps up to 20 items; Spotlight keeps up to 10 slides. New Home data replaces stale items automatically. Clearing a section removes its saved metadata and unused artwork; it caches again when Home refreshes.")
                }
                if let error = cache.storageError {
                    Text(error).foregroundStyle(.secondary)
                }
            }
            .settingsListChrome()
            .navigationTitle("")
            .onAppear {
                cache.activate()
                cache.reconcilePreferences()
            }
        }
    }
}

/// Settings > Plugins > TMDb.
struct PhoneTMDbSettingsView: View {
    @State private var store = TVTMDbStore.shared

    var body: some View {
        List {
            SettingsPageHeader(title: "TMDb",
                               subtitle: "Trailers, TMDB ratings, collections, Studios & Networks, the Calendar's Trending and any air dates TVmaze doesn't have come from TMDB through Vivid. There's nothing to set up.",
                               systemImage: "film.stack")
                .settingsPageHeaderRow()
            Section {
                LabeledContent("Status") {
                    HStack(spacing: 7) {
                        if store.isConfigured {
                            Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true)
                        }
                        Text(store.isConfigured ? "Connected" : "Not available")
                    }
                }
            } header: { PhoneSettingsSectionHeader("TMDB Connection") }
            Section {
                Image("TMDbAttributionLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 100)
                // TMDB's required notice stays in English.
                Text(verbatim: "This product uses the TMDB API but is not endorsed or certified by TMDB.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Link("TMDB", destination: URL(string: "https://www.themoviedb.org")!)
            }
        }
        .settingsListChrome()
        .navigationTitle("")
    }
}
#endif
