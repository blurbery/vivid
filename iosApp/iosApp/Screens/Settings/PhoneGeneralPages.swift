#if os(iOS)
import SwiftUI

/// Scope text belongs to the current profile, even in a compact iPad window.
@MainActor
enum HomeSettingsCopy {
    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    static var profile: String? {
        let accounts = TVSavedAccountStore.shared
        return accounts.accounts.first(where: accounts.isCurrent)?.displayName ?? CurrentProfileStore.shared.profile?.name
    }

    static var synced: String? {
        profile.map { String(localized: "Applies to \($0) and syncs through iCloud.") }
    }

    static var local: String? {
        profile.map { String(localized: "Applies to \($0) on this \(device).") }
    }

    static var everyone: String {
        String(localized: "Applies to every profile on this \(device).")
    }

    static func footer(_ sentences: String?...) -> String {
        sentences.compactMap { $0 }.joined(separator: " ")
    }
}

/// The detail pages use the same panels and navigation chrome as the overview.
struct HomeSettingsContent<Content: View>: View {
    let header: SettingsPageHeader
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.horizontal, 4).padding(.bottom, 18)
                content
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 48)
            .frame(maxWidth: PhoneDuo.isDuo ? 560 : 760)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(SettingsStagePalette.ink)
        .settingsListChrome()
        .navigationTitle("")
    }
}

struct HomeSettingsGroup<Content: View>: View {
    var heading: PhoneSettingsSectionHeader?
    var footer: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let heading { heading.padding(.horizontal, 16) }
            SettingsPanel { content }
            if let footer, !footer.isEmpty {
                Text(verbatim: footer)
                    .font(.footnote)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 24)
    }
}

extension View {
    func homeSettingsRow(divided: Bool = false) -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .overlay(alignment: .top) {
                if divided {
                    Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.leading, 16)
                }
            }
            .contentShape(Rectangle())
    }
}

private struct HomeSettingsLink<Destination: View>: View {
    let title: Text
    var value: Text?
    var divided = false
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink { destination() } label: {
            SettingsPanelRow(title: title, value: value, separatorInset: divided ? 16 : nil) { EmptyView() }
        }
        .buttonStyle(SettingsPanelRowStyle())
    }
}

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
        @AppStorage(TVDetailExtrasStyle.storageKey) private var extrasStyle = TVDetailExtrasStyle.defaultValue
        @Environment(\.openURL) private var openURL
        @Environment(\.scenePhase) private var scenePhase

        /// Apple's search on the device's Home Screen, outside Vivid, named
        /// after the device so nobody mistakes it for Home's spotlight.
        private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

        private var librarySearchSection: some View {
            let device = HomeSettingsCopy.device
            let explanation = String(localized: "Lets your \(device)’s built-in search find titles from this profile’s library. Vivid adds titles only for a profile without a PIN that it always opens without asking who’s watching, and removes them when that changes.")
            return HomeSettingsGroup(
                heading: PhoneSettingsSectionHeader(isPad ? String(localized: "iPad Search") : String(localized: "iPhone Search")),
                footer: HomeSettingsCopy.footer(explanation, HomeSettingsCopy.everyone)
            ) {
                Toggle(isOn: Binding(get: { librarySpotlight.isEnabled },
                                     set: { LibrarySpotlightIndexer.shared.setEnabled($0) })) {
                    if isPad {
                        Text("Show Library in iPad Search",
                             comment: "Settings switch for the iPad’s built-in search outside Vivid")
                    } else {
                        Text("Show Library in iPhone Search",
                             comment: "Settings switch for the iPhone’s built-in search outside Vivid")
                    }
                }
                .homeSettingsRow()
            }
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "General", subtitle: "App-level options for this device.",
                                                            systemImage: "gearshape")) {
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Language"),
                                  footer: HomeSettingsCopy.footer(String(localized: "Takes effect after you reopen Vivid."),
                                                                  HomeSettingsCopy.everyone)) {
                    LabeledContent("Language") {
                        Picker("Language", selection: languageSelection) {
                            Text("System").tag(VividAppLanguage.system)
                            ForEach(VividAppLanguage.allCases.filter { $0 != .system }) {
                                Text(verbatim: $0.nativeName ?? "").tag($0)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(SettingsStagePalette.secondary)
                    }
                    .homeSettingsRow()
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Posters"), footer: HomeSettingsCopy.synced) {
                    SettingsPosterPreview()
                        .padding(EdgeInsets(top: 18, leading: 12, bottom: 14, trailing: 12))
                        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
                    LabeledContent("Poster Titles") {
                        Picker("Poster Titles", selection: Binding(get: { cards.presentation.caption },
                                                              set: { cards.setCaptionStyle($0) })) {
                            ForEach(CardCaptionStyle.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(SettingsStagePalette.secondary)
                    }
                    .homeSettingsRow()
                    Button { cards.reset() } label: {
                        Text("Use Profile Default").foregroundStyle(.white).homeSettingsRow(divided: true)
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Detail Pages"),
                                  footer: HomeSettingsCopy.footer(String(localized: extrasStyle.detail),
                                                                  HomeSettingsCopy.everyone)) {
                    LabeledContent("Episodes & Extras") {
                        Picker("Episodes & Extras", selection: $extrasStyle) {
                            ForEach(TVDetailExtrasStyle.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(SettingsStagePalette.secondary)
                    }
                    .homeSettingsRow()
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Tab Bar"), footer: HomeSettingsCopy.synced) {
                    HomeSettingsLink(title: Text("Customise Tab Bar")) { TabBarEditor() }
                }
                notificationsSection
                librarySearchSection
            }
            .settingsHomeStage()
            .alert("Reopen Vivid", isPresented: $showsReopen, presenting: reopenLanguage) { _ in
                Button("OK", role: .cancel) {}
            } message: { language in
                if language == .system {
                    Text("Vivid will use your device language the next time it opens. Close Vivid in the app switcher, then open it again.")
                } else {
                    Text("Vivid will use \(language.nativeName ?? "") the next time it opens. Close Vivid in the app switcher, then open it again.")
                }
            }
        }

        private var notificationsSection: some View {
            let footer = episodeAlerts.notificationsDenied
                ? String(localized: "Notifications are off for Vivid. Turn them on in the Settings app to get alerts.")
                : HomeSettingsCopy.footer(
                    String(localized: "Air alerts cover two weeks of Calendar’s Upcoming. Vivid checks this profile’s server for available episodes and requests when you open the app. Alerts may be delayed."),
                    HomeSettingsCopy.local
                )
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Notifications"), footer: footer) {
                LabeledContent("New Episode Alerts") {
                    Picker("New Episode Alerts", selection: Binding(get: { episodeAlerts.mode }, set: { mode in
                        Task { await episodeAlerts.setMode(mode) }
                    })) {
                        Text("Off").tag(EpisodeAlertMode.off)
                        Text("When It Airs").tag(EpisodeAlertMode.air)
                        Text("When Available on My Server").tag(EpisodeAlertMode.available)
                        Text("Both").tag(EpisodeAlertMode.both)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(SettingsStagePalette.secondary)
                }
                .homeSettingsRow()
                Toggle("Request Alerts", isOn: Binding(get: { episodeAlerts.requestsEnabled }, set: { enabled in
                    Task { await episodeAlerts.setRequests(enabled) }
                }))
                .homeSettingsRow(divided: true)
                if episodeAlerts.notificationsDenied,
                   let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    Button { openURL(url) } label: {
                        Text("Open Settings").foregroundStyle(.white).homeSettingsRow(divided: true)
                    }
                    .buttonStyle(SettingsPanelRowStyle())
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
        @State private var previewRow: SettingsHomeRowTarget?
        @State private var studios = StudiosNetworksStore.shared
        @State private var collections = HomeCollectionsStore.shared
        @State private var tmdb = TVTMDbStore.shared
        @State private var registry = ServerRegistry.shared
        @State private var nextUp = ServerNextUpMode.shared

        private var provider: MediaServerProvider { MediaServerProvider.forServerID(registry.activeServerId) }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "Home", subtitle: "Spotlight, Home sections, studios and collections.",
                                                            systemImage: "house")) {
                HomeSettingsGroup(footer: HomeSettingsCopy.synced) {
                    HomeSettingsLink(title: Text("Spotlight"),
                                     value: Text(verbatim: SettingsRowValues.spotlight(selectedRowIDs: spotlight.selectedRowIDs))) {
                        SpotlightPage()
                    }
                    HomeSettingsLink(title: Text("Home Sections"),
                                     value: Text(verbatim: SettingsRowValues.homeSections(visibleRows: sections.visibleRowCount)),
                                     divided: true) {
                        HomeSectionsEditor()
                    }
                    HomeSettingsLink(title: Text("Studios & Networks"),
                                     value: !tmdb.isConfigured ? Text("Needs sign-in") : studios.isEnabled ? Text("On") : Text("Off"),
                                     divided: true) {
                        PhoneStudiosNetworksSettingsView()
                    }
                    HomeSettingsLink(title: Text("Collections"), value: collections.isEnabled ? Text("On") : Text("Off"),
                                     divided: true) {
                        PhoneHomeCollectionsSettingsView()
                    }
                    nextUpToggle
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Storage"), footer: HomeSettingsCopy.profile.map {
                    String(localized: "Home rows saved for \($0) on this \(HomeSettingsCopy.device).")
                }) {
                    HomeSettingsLink(title: Text("Home Cache")) { MetadataPage() }
                }
            }
            .settingsHomeStage(rowsAt: previewRow)
            .onAppear(perform: refreshStores)
            .onChange(of: registry.activeServerId) { refreshStores() }
            .task(id: "\(registry.activeServerId ?? "")|\(ServerNextUpMode.currentIdentity)") { await nextUp.refresh() }
        }

        /// Locked on when the server already puts Next Up inside Continue
        /// Watching; otherwise Vivid merges the two rows itself.
        @ViewBuilder
        private var nextUpToggle: some View {
            if nextUp.serverCombines == true {
                Toggle(isOn: .constant(true)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Combine Next Up with Continue Watching")
                        Text("Your server already shows Next Up in Continue Watching.")
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                    }
                }
                .disabled(true)
                .homeSettingsRow(divided: true)
            } else {
                Toggle("Combine Next Up with Continue Watching",
                       isOn: Binding(get: { sections.combinesNextUp(for: provider) }, set: {
                           sections.setCombineNextUp($0, for: provider)
                           previewRow = .continueWatching
                       }))
                    .homeSettingsRow(divided: true)
            }
        }

        private func refreshStores() {
            previewRow = nil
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
            let configuration = store.configuration
            let connected = configuration != nil
            let keepsPassword = connected && configuration?.url == (try? TVSeerrClient.validatedURL(url).absoluteString)
                && configuration?.username == username.trimmingCharacters(in: .whitespacesAndNewlines)
            HomeSettingsContent(header: SettingsPageHeader(title: "Requests", subtitle: "Media requests",
                                                            systemImage: "tray.and.arrow.down")) {
                let silo = SettingsRowValues.siloRequestsStatus(
                    availability: requests.availability,
                    isSilo: MediaServerProvider.forServerID(registry.activeServerId) == .silo
                )
                if silo != nil || MediaRequestsSource.isAvailable {
                    HomeSettingsGroup {
                        if let silo {
                            LabeledContent("Silo Requests") {
                                HStack(spacing: 6) {
                                    if silo.showsLight {
                                        Circle().fill(silo == .configured ? Color.green : Color.red)
                                            .frame(width: 8, height: 8).accessibilityHidden(true)
                                    }
                                    Text(verbatim: silo.label)
                                }
                                .foregroundStyle(SettingsStagePalette.secondary)
                            }
                            .homeSettingsRow()
                        }
                        if MediaRequestsSource.isAvailable {
                            HomeSettingsLink(title: Text("My Requests"), divided: silo != nil) { MyRequestsView().duoStripBackButton().settingsBesideSidebar() }
                        }
                    }
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Seerr" as String),
                                  footer: HomeSettingsCopy.footer(message, seerrNote, HomeSettingsCopy.synced)) {
                    connectionStatus(connected: connected, busy: busy)
                    LabeledContent("Server URL") {
                        TextField("Server URL", text: $url, prompt: Text(verbatim: "https://"))
                            .keyboardType(.URL)
                            .multilineTextAlignment(.trailing)
                    }
                    .homeSettingsRow(divided: true)
                    LabeledContent("Username or Email") {
                        TextField("Username or Email", text: $username, prompt: Text("Required"))
                            .multilineTextAlignment(.trailing)
                    }
                    .homeSettingsRow(divided: true)
                    LabeledContent("Password") {
                        SecureField("Password", text: $password, prompt: keepsPassword ? Text("Saved") : Text("Required"))
                            .multilineTextAlignment(.trailing)
                    }
                    .homeSettingsRow(divided: true)
                    Button(action: save) {
                        Text("Save Connection").foregroundStyle(.white).homeSettingsRow(divided: true)
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                    .disabled(busy)
                    .opacity(busy ? 0.45 : 1)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                if connected {
                    HomeSettingsGroup {
                        Button(role: .destructive, action: disconnect) {
                            Text("Disconnect")
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .homeSettingsRow()
                        }
                        .buttonStyle(SettingsPanelRowStyle())
                        .disabled(busy)
                        .opacity(busy ? 0.45 : 1)
                    }
                }
            }
            .modifier(SignInPageHold(isSigningIn: !password.isEmpty || (connected ? !keepsPassword : !(url + username).isEmpty)))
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

    /// Settings > Home > Spotlight.
    struct SpotlightPage: View {
        @State private var spotlight = TVHomeSpotlightPreferences.shared
        @State private var sections: [ResolvedSection] = []
        @State private var loading = true
        @State private var failed = false

        var body: some View {
            let sources = spotlight.sourceSections(from: sections)
            let selected = spotlight.selectedRowIDs ?? []
            let available = Set(sources.map(\.id))
            let unavailable = selected.filter { !available.contains($0) }
            HomeSettingsContent(header: SettingsPageHeader(title: "Spotlight", subtitle: "", systemImage: "rectangle.3.group")) {
                if loading && sources.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if failed && sources.isEmpty {
                    ContentUnavailableView {
                        Label("No Home Sections", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Vivid couldn’t refresh the Home rows. Try again when the server is reachable.")
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                } else if sources.isEmpty && unavailable.isEmpty {
                    Text("Your Home rows will appear here when your server has media to show.")
                        .font(.footnote)
                        .foregroundStyle(SettingsStagePalette.secondary)
                        .padding(.horizontal, 16)
                } else {
                    HomeSettingsGroup(footer: selectionFooter(selected.count)) {
                        ForEach(sources) { section in
                            choice(section.id, title: Text(verbatim: section.title), selected: selected.contains(section.id),
                                   divided: section.id != sources.first?.id)
                        }
                        ForEach(unavailable, id: \.self) { id in
                            choice(id, title: Text("Unavailable Home row"), selected: true,
                                   divided: !sources.isEmpty || id != unavailable.first, unavailable: true)
                        }
                    }
                }
            }
            .settingsHomeStage()
            .task { await load() }
        }

        private func choice(_ id: String, title: Text, selected: Bool, divided: Bool, unavailable: Bool = false) -> some View {
            Button { spotlight.toggle(id) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        if unavailable {
                            Text("Remove it from the Spotlight.").font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .homeSettingsRow(divided: divided)
            }
            .buttonStyle(SettingsPanelRowStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
        }

        private func selectionFooter(_ count: Int) -> String {
            let hint: String
            if count >= SettingsRowValues.spotlightRows {
                hint = String(localized: "To choose a different row, turn off one of the selected rows first.")
            } else if count == 0 {
                hint = String(localized: "The Spotlight is hidden. Choose a row to show it again.")
            } else {
                hint = String(localized: "Choose no rows to hide the Spotlight. Changes save automatically.")
            }
            return HomeSettingsCopy.footer(String(localized: "\(count) of \(SettingsRowValues.spotlightRows) selected."),
                                           hint, HomeSettingsCopy.synced)
        }

        private func load() async {
            loading = true
            failed = false
            defer { loading = false }
            TVHomeMetadataCache.shared.hydrate()
            if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                show(cached.sections)
            }
            do {
                let response = try await StartupContentPrefetcher.fetchHomeSections()
                guard !Task.isCancelled else { return }
                show(response.sections)
                SettingsMiniatureModel.shared.load()
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }

        private func show(_ rows: [ResolvedSection]) {
            sections = spotlight.candidates(from: rows).filter { $0.sectionType != "smart" }
            spotlight.initializeIfNeeded(from: sections)
        }
    }

    /// Settings > Home > Home Cache.
    struct MetadataPage: View {
        @State private var cache = TVHomeMetadataCache.shared
        @FocusState private var focusedRow: String?
        @AccessibilityFocusState private var accessibilityRow: String?

        var body: some View {
            let statuses = cache.statuses
            HomeSettingsContent(header: SettingsPageHeader(title: "Home Cache", subtitle: "Manage Home content saved on this device.",
                                                            systemImage: "internaldrive")) {
                HomeSettingsGroup(footer: String(localized: "Spotlight and your enabled Home rows are saved on this \(HomeSettingsCopy.device) for the current server and profile. Each row keeps up to 20 items; Spotlight keeps up to 10 slides. New Home data replaces stale items automatically. Clearing a section removes its saved metadata and unused artwork; it caches again when Home refreshes.")) {
                    ForEach(statuses) { status in
                        let cached = status.updatedAt != nil && status.count > 0
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: status.title)
                                caption(status).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                            }
                            Spacer(minLength: 0)
                            Button {
                                cache.clear(status.id)
                                SettingsMiniatureModel.shared.forgetCached(status.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 20))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($focusedRow, equals: status.id)
                            .accessibilityFocused($accessibilityRow, equals: status.id)
                            .disabled(!cached)
                            .opacity(cached ? 1 : 0.28)
                            .padding([.vertical, .trailing], -8)
                            .accessibilityLabel("Clear \(status.title) cache")
                        }
                        .homeSettingsRow(divided: status.id != statuses.first?.id)
                    }
                }
                if let error = cache.storageError {
                    Text(verbatim: error).foregroundStyle(SettingsStagePalette.secondary)
                }
            }
            .settingsHomeStage(rowsAt: (accessibilityRow ?? focusedRow).map(SettingsHomeRowTarget.section) ?? .first)
            .onAppear {
                cache.activate()
                cache.reconcilePreferences()
            }
        }

        private func caption(_ status: TVHomeMetadataCache.Status) -> Text {
            guard status.count > 0, let date = status.updatedAt else { return Text("Not cached") }
            let saved = String(localized: "\(status.count) items saved")
            let updated = String(localized: "Updated \(date.formatted(date: .abbreviated, time: .shortened))")
            return Text("\(saved) · \(updated)")
        }
    }
}

@MainActor
private func connectionStatus(connected: Bool, busy: Bool = false, unavailable: Text = Text("Not configured")) -> some View {
    LabeledContent("Status") {
        HStack(spacing: 6) {
            if busy {
                Text("Connecting…")
            } else if connected {
                Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true)
                Text("Connected")
            } else {
                unavailable
            }
        }
        .foregroundStyle(SettingsStagePalette.secondary)
    }
    .homeSettingsRow()
}

/// Settings > Plugins > TMDb.
struct PhoneTMDbSettingsView: View {
    @State private var store = TVTMDbStore.shared

    var body: some View {
        HomeSettingsContent(header: SettingsPageHeader(title: "TMDb", subtitle: "", systemImage: "film.stack")) {
            // The required notice stays in English. The attribution logo links to TMDb.
            let footer = HomeSettingsCopy.footer(String(localized: "Nothing to set up."),
                                                  "This product uses the TMDB API but is not endorsed or certified by TMDB.")
            HomeSettingsGroup(footer: footer) {
                connectionStatus(connected: store.isConfigured, unavailable: Text("Not available"))
            }
            Link(destination: URL(string: "https://www.themoviedb.org")!) {
                Image("TMDbAttributionLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 100)
                    .frame(minHeight: 44)
                    .accessibilityLabel("TMDB")
            }
            .padding(.horizontal, 16)
        }
    }
}
#endif
