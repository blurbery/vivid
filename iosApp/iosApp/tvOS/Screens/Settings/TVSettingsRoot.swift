#if os(tvOS)
import SwiftUI

/// The Apple TV settings pages.
enum TVSettingsCategory: String, CaseIterable, Identifiable {
    case general
    case home
    /// The Live tab's switch, and the playlists that add channels to it.
    case live
    case playback
    case subtitles
    case server
    /// Requests: My Requests and the Seerr connection.
    case seerr
    case plugins
    /// Home Cache, which opens from Home and isn't on the rail.
    case metadata
    case diagnostics
    case about

    var id: String { rawValue }

    /// The rail, top to bottom: General, Home and Live, what plays, where
    /// it comes from, then the app itself.
    static let railGroups: [[TVSettingsCategory]] = [
        [.general, .home, .live],
        [.playback, .subtitles],
        [.server, .seerr, .plugins],
        [.diagnostics, .about],
    ]
}

extension TVSettingsCategory {
    fileprivate var title: String {
        switch self {
        case .general: String(localized: "General")
        case .home: String(localized: "Home")
        case .live: AppTab.live.title
        case .playback: String(localized: "Playback")
        case .subtitles: String(localized: "Subtitles")
        case .server: String(localized: "Servers")
        case .plugins: String(localized: "Plugins")
        case .seerr: String(localized: "Requests")
        case .metadata: String(localized: "Home Cache")
        case .diagnostics: String(localized: "Diagnostics")
        case .about: String(localized: "About")
        }
    }

    fileprivate var railDescription: String {
        switch self {
        case .general: String(localized: "App and navigation")
        case .home: String(localized: "Spotlight, Home sections, studios and collections.")
        case .live: String(localized: "Channels and playlists")
        case .playback: String(localized: "Quality, audio and episodes")
        case .subtitles: String(localized: "Language and appearance")
        case .server: String(localized: "Connection and version")
        case .plugins: String(localized: "Trailers and watched history")
        case .seerr: String(localized: "Media requests")
        case .metadata: String(localized: "Home cache and storage")
        case .diagnostics: String(localized: "Crash and hang reports")
        case .about: String(localized: "App details and contact")
        }
    }

    /// What the pane beside the list says while this page's row has focus.
    fileprivate var paneDescription: String {
        switch self {
        case .general: String(localized: "Language, appearance, posters and the tab bar.")
        case .home: String(localized: "Spotlight, Home sections, studios and collections.")
        case .live: String(localized: "Channels from your own library, and playlists if you add one.")
        case .playback: String(localized: "Quality, audio, theme music and episodes.")
        case .subtitles: String(localized: "Subtitle language and how subtitles look.")
        case .server: String(localized: "Server name, addresses and saved servers.")
        case .seerr: String(localized: "Your requests, and the Seerr connection.")
        case .plugins: String(localized: "TMDb, OpenSubtitles and watchlist services.")
        case .metadata: String(localized: "Home rows saved on this device so Home opens quickly.")
        case .diagnostics: String(localized: "Playback reports, kept on this device for up to 14 days.")
        case .about: String(localized: "Version, licences and privacy.")
        }
    }

    fileprivate var pageDescription: String {
        switch self {
        case .general: String(localized: "App-level options for this Apple TV.")
        case .home: String(localized: "Spotlight, Home sections, studios and collections.")
        case .live: String(localized: "Channels from your own library, and playlists if you add one.")
        case .playback: String(localized: "Streaming quality, audio and episode behavior for this Apple TV.")
        case .subtitles: String(localized: "Language, behavior, and on-screen appearance.")
        case .server: String(localized: "The media server this Apple TV is connected to.")
        case .plugins: String(localized: "Trailers and watched-history connections.")
        case .seerr: String(localized: "Connect Seerr to find and request movies and series.")
        case .metadata: String(localized: "Manage Home content saved on this Apple TV.")
        case .diagnostics: String(localized: "Crash and problem reports kept on this Apple TV.")
        case .about: String(localized: "Vivid for your Apple devices.")
        }
    }

    /// An asset for categories drawn with Vivid's own icon, else nil.
    fileprivate var assetIcon: String? {
        switch self {
        case .about: "AboutInfoIcon"
        default: nil
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .general: "gearshape"
        case .home: "house"
        case .live: AppTab.live.icon
        case .playback: "play.rectangle"
        case .subtitles: "captions.bubble"
        case .server: "server.rack"
        case .seerr: "tray.and.arrow.down"
        case .plugins: "puzzlepiece.extension"
        case .metadata: "internaldrive"
        case .diagnostics: "stethoscope"
        case .about: ""
        }
    }
}

/// Settings on Apple TV. Without a category it's the rail of settings
/// pages beside the profiles; with one, it's that page.
struct TVSettingsView: View {
    private let category: TVSettingsCategory?

    @State private var model = TVSettingsViewModel()
    @State private var unsentReports = 0
    @State private var selectedCategory: TVSettingsCategory = .general
    /// The row this page returns focus to.
    @State private var preferredFocus: Focus = .top
    @FocusState private var focus: Focus?
    @Namespace private var pageScope
    @Namespace private var railScope
    @Namespace private var paneScope
    @Environment(AppRouter.self) private var router
    @Environment(\.resetFocus) private var resetFocus

    init(category: TVSettingsCategory? = nil) {
        self.category = category
    }

    var body: some View {
        ZStack {
            SettingsBackdrop()
            // The pane beside the list is the shell's shared one, so it
            // stays put while pages open and close.
            Group {
                if let category {
                    categoryPage(category)
                } else {
                    railPage
                }
            }
            // The list: 1,015 points wide, its trailing edge 88 points in.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, 88 - TVSettingsLayout.scaled(24))
            .ignoresSafeArea(edges: .horizontal)
            .environment(\.tvSettingsHasPane, true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvSettingsPaneHost()
        .onChange(of: focus) { _, newFocus in
            if case .rail(let page) = newFocus { showInPane(page) }
        }
        .onAppear {
            let page = category ?? selectedCategory
            TVSettingsPaneModel.shared.pageSymbol = page.assetIcon == nil ? page.symbol : nil
            TVSettingsPaneModel.shared.pageAsset = page.assetIcon
            TVSettingsPaneModel.shared.page = category?.rawValue
            // Back from a playlist, the pane is on its row already.
            if !preferredFocus.isPlaylistRow { showInPane(page) }
        }
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .focusScope(pageScope)
        .onChange(of: focus) { _, newFocus in
            if let newFocus, !newFocus.isRail { preferredFocus = newFocus }
        }
        .task { await model.load() }
        .task {
            unsentReports = await Task.detached(priority: .utility) {
                AppHealthSendState.unsent(in: AppHealthStore.shared.reports()).count
            }.value
        }
    }

    // MARK: Rail

    private var railPage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(6)) {
                railOverview
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.bottom, TVSettingsLayout.scaled(24))
            .padding(TVSettingsLayout.scaled(24))
        }
        .frame(maxWidth: TVSettingsLayout.pageWidth)
        .safeAreaPadding(.vertical, 44)
        .toolbar(.hidden, for: .navigationBar)
        .focusSection()
        .focusScope(railScope)
        .defaultFocus($focus, .rail(selectedCategory), priority: .userInitiated)
        .onAppear {
            focus = .rail(selectedCategory)
            Task { @MainActor in
                resetFocus(in: railScope)
                focus = .rail(selectedCategory)
            }
        }
        .onExitCommand { router.switchTab(to: .home) }
    }

    /// Puts a page's symbol, name and summary in the pane.
    private func showInPane(_ page: TVSettingsCategory) {
        TVSettingsPaneModel.shared.show(symbol: page.assetIcon == nil ? page.symbol : nil, asset: page.assetIcon,
                                        title: Text(verbatim: page.title), detail: Text(verbatim: page.paneDescription),
                                        key: "page." + page.rawValue)
    }

    private var railOverview: some View {
        VStack(alignment: .leading, spacing: 0) {
            TVSettingsPageHeader(title: "Settings")
                .padding(.bottom, 22)
            // The profiles, then the pages in four panels. No headings.
            TVSettingsProfileSection()
                .padding(.bottom, 30)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(TVSettingsCategory.railGroups, id: \.self) { group in
                        TVSettingsGroup {
                            ForEach(group) { categoryRow($0) }
                        }
                    }
                }
            }
        }
    }

    private func categoryRow(_ category: TVSettingsCategory) -> some View {
        Button { open(category) } label: {
            HStack(spacing: 24) {
                categoryIcon(category)
                Text(category.title)
                    .font(.system(size: 33, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if category == .diagnostics, unsentReports > 0 {
                    Text("\(unsentReports) new")
                        .font(.system(size: 30))
                        .opacity(0.68)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 22, weight: .semibold))
                    .opacity(0.5)
            }
        }
        .buttonStyle(RailRowStyle())
        .focused($focus, equals: .rail(category))
    }

    private func categoryIcon(_ category: TVSettingsCategory) -> some View {
        Group {
            if let asset = category.assetIcon {
                Image(asset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: TVSettingsLayout.scaled(28), height: TVSettingsLayout.scaled(28))
            } else {
                Image(systemName: category.symbol)
            }
        }
        .font(.tvSettings(22, weight: .medium))
        .frame(width: TVSettingsLayout.scaled(48), height: TVSettingsLayout.scaled(48))
        .background(TVSettingsPalette.iconFill,
                    in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12))
            .strokeBorder(TVSettingsPalette.separator, lineWidth: 1))
    }

    private func open(_ category: TVSettingsCategory) {
        selectedCategory = category
        preferredFocus = Self.initialFocus(for: category, followsDevice: model.followsDeviceCaptions)
        focus = nil
        router.path.append(category)
    }

    // MARK: Category page

    private func categoryPage(_ category: TVSettingsCategory) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsPageHeader(title: category.title)
                pane(category)
                    .padding(.top, TVSettingsLayout.scaled(18))
            }
            .frame(maxWidth: TVSettingsLayout.contentWidth, alignment: .leading)
            .padding(.bottom, TVSettingsLayout.scaled(64))
        }
        .contentMargins(.horizontal, TVSettingsLayout.scaled(24), for: .scrollContent)
        .scrollClipDisabled()
        .id(category)
        .transition(.opacity)
        .frame(maxWidth: TVSettingsLayout.pageWidth, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaPadding(.top, 48)
        .safeAreaPadding(.bottom, 44)
        .toolbar(.hidden, for: .navigationBar)
        .focusSection()
        .focusScope(paneScope)
        .defaultFocus($focus, preferredFocus, priority: .userInitiated)
        .onAppear {
            if preferredFocus == .top {
                preferredFocus = Self.initialFocus(for: category, followsDevice: model.followsDeviceCaptions)
            }
            focus = preferredFocus
        }
        .onExitCommand {
            focus = nil
            router.goBack()
        }
    }

    @ViewBuilder
    private func pane(_ category: TVSettingsCategory) -> some View {
        switch category {
        case .general: GeneralPane(focus: $focus)
        case .home: HomePane(focus: $focus)
        case .live: LivePane(focus: $focus)
        case .playback: PlaybackPane(model: model, focus: $focus)
        case .subtitles: SubtitlesPane(model: model, focus: $focus)
        case .server: ServersPane(model: model, focus: $focus)
        case .seerr: TVSeerrSettingsPane()
        case .plugins: PluginsSettingsView()
        case .metadata: TVHomeMetadataSettingsPane()
        case .diagnostics: TVDiagnosticsSettingsPane()
        case .about: EmptyView()
        }
    }

    private static func initialFocus(for category: TVSettingsCategory, followsDevice: Bool) -> Focus {
        switch category {
        case .general: .generalLanguage
        case .home: .spotlight
        case .subtitles where followsDevice: .useDeviceSettings
        default: .top
        }
    }
}

extension TVSettingsView {
    /// The rows a settings page remembers focus on.
    enum Focus: Hashable {
        case rail(TVSettingsCategory)
        /// The first row of a page.
        case top
        case generalLanguage, customiseTabBar
        case spotlight, homeSections, collections, homeCache
        case audioLanguage, boostLevel, themeMusicVolume, showNextUp
        case backupLanguage, behavior, useDeviceSettings
        case fontFamily, fontSize, fontColor, textOutline, textOutlineColor, backgroundStyle, backgroundOpacity, backgroundColor, position
        case sdrBrightness, hdrBrightness, dolbyVisionBrightness
        case addresses, manageServers
        /// Settings > Live, by the playlist's ID.
        case playlist(String), addPlaylist

        var isPlaylistRow: Bool {
            switch self {
            case .playlist, .addPlaylist: true
            default: false
            }
        }

        var isRail: Bool {
            if case .rail = self { return true }
            return false
        }
    }
}

// MARK: - Servers

extension TVSettingsView {
    /// The connected server for this profile, which can be renamed for the
    /// profile, and the way to the full server list.
    struct ServersPane: View {
        let model: TVSettingsViewModel
        let focus: FocusState<Focus?>.Binding
        @State private var store = TVSavedAccountStore.shared
        @State private var renaming: TVSavedAccount?
        @State private var addressesServerID: String?
        @Environment(AppRouter.self) private var router

        private var renamableAccount: TVSavedAccount? {
            model.serverDisplayName.isEmpty ? nil : store.activeAccount
        }

        var body: some View {
            let account = renamableAccount
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsGroup {
                    if let account {
                        Button { renaming = account } label: {
                            TVSettingsValueLabel(title: Text("Server"),
                                                 value: Text(verbatim: account.serverName ?? model.serverDisplayName), link: true)
                                .tvSettingsControl("Server", detail: "The name this profile sees for the server.")
                        }
                        .buttonStyle(TVSettingsPaneRowStyle())
                        .accessibilityHint("Rename this server for this profile")
                        .focused(focus, equals: .top)
                    } else {
                        TVSettingsInfoRow(title: "Server",
                                          value: model.serverDisplayName.isEmpty ? String(localized: "Not configured") : model.serverDisplayName)
                    }
                }
                if let account {
                    TVSettingsFooter("Only \(account.displayName) sees this server name.")
                }
                TVSettingsGroup {
                    if let account {
                        Button { addressesServerID = account.serverID } label: {
                            HStack(spacing: 14) {
                                TVSettingsRowLabel(title: "Addresses")
                                Text(verbatim: model.serverAddress)
                                    .font(.tvSettings(24)).lineLimit(1).minimumScaleFactor(0.7).opacity(0.68)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 26, weight: .semibold)).opacity(0.68)
                            }
                            .tvSettingsControl("Addresses", detail: "The addresses Vivid tries, and the one in use.")
                        }
                        .buttonStyle(TVSettingsPaneRowStyle())
                        .focused(focus, equals: .addresses)
                    } else if !model.serverAddress.isEmpty && model.serverAddress != model.serverDisplayName {
                        TVSettingsInfoRow(title: "Address", value: model.serverAddress)
                    }
                    Button { router.navigate(to: .serverList) } label: {
                        TVSettingsValueLabel(title: Text("Manage Servers"), link: true)
                            .tvSettingsControl("Manage Servers", detail: "Switch, add or remove servers.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: account == nil ? .top : .manageServers)
                }
                .padding(.top, 20)
            }
            .navigationDestination(item: $renaming) { RenameServerPage(account: $0) }
            .navigationDestination(item: $addressesServerID) { ServerAddressesPage(serverID: $0) }
        }
    }

    /// Names the server for one profile.
    struct RenameServerPage: View {
        let account: TVSavedAccount
        @State private var name: String
        @State private var failed = false
        @State private var store = TVSavedAccountStore.shared
        @Environment(\.dismiss) private var dismiss

        init(account: TVSavedAccount) {
            self.account = account
            _name = State(initialValue: account.serverName ?? "")
        }

        private var defaultName: String { account.defaultServerLabel }

        var body: some View {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    TVSettingsPageHeader(title: "Rename Server")
                    TVSettingsGroup {
                        TVSettingsInlineField(title: "Name") {
                            TextField(defaultName, text: $name)
                                .textFieldStyle(.plain)
                        }
                    }
                    TVSettingsGroup {
                        Button { rename(to: name) } label: { TVSettingsRowLabel(title: "Save") }
                            .buttonStyle(TVSettingsPaneRowStyle())
                        if !(account.serverName ?? "").isEmpty {
                            Button { rename(to: nil) } label: {
                                TVSettingsRowLabel(title: "Use Server Name")
                            }
                            .buttonStyle(TVSettingsPaneRowStyle())
                        }
                    }
                    .padding(.top, 20)
                    TVSettingsFooter("Only \(account.displayName) sees this name. Leave it blank to use the server’s own name.")
                    if failed {
                        TVSettingsFooter(String(localized: "Couldn’t rename the server. Try again."))
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, TVSettingsLayout.scaled(24))
                .padding(.vertical, TVSettingsLayout.scaled(48))
                .frame(maxWidth: .infinity)
            }
            .environment(\.tvSettingsHasPane, false)
            .tvSettingsPageSurface()
        }

        private func rename(to name: String?) {
            if store.renameServer(for: account.id, to: name) {
                dismiss()
            } else {
                failed = true
            }
        }
    }

}
#endif
