#if os(iOS)
import SwiftUI

/// A Settings page a row or a search result opens.
enum SettingsDestination: String, CaseIterable, Identifiable {
    case general, home, playback, subtitles, subtitleAppearance, downloads, servers, requests, plugins, diagnostics, about

    var id: String { rawValue }

    /// The overview's groups, top to bottom.
    static let groups: [[SettingsDestination]] = [
        [.general, .home],
        [.playback, .subtitles, .downloads],
        [.servers, .requests, .plugins],
        [.diagnostics, .about],
    ]

    var title: LocalizedStringResource {
        switch self {
        case .general: "General"
        case .home: "Home"
        case .playback: "Playback"
        case .subtitles: "Subtitles"
        case .subtitleAppearance: "Appearance"
        case .downloads: "Downloads"
        case .servers: "Servers"
        case .requests: "Requests"
        case .plugins: "Plugins"
        case .diagnostics: "Diagnostics"
        case .about: "About"
        }
    }

    /// An SF Symbol, or nil for About, which draws Vivid's own mark.
    var symbol: String? {
        switch self {
        case .general: "gearshape"
        case .home: "house"
        case .playback: "play.rectangle"
        case .subtitles, .subtitleAppearance: "captions.bubble"
        case .downloads: "arrow.down.circle"
        case .servers: "server.rack"
        case .requests: "tray.and.arrow.down"
        case .plugins: "puzzlepiece.extension"
        case .diagnostics: "stethoscope"
        case .about: nil
        }
    }
}

@MainActor @Observable
final class SettingsOverviewScroll {
    var offset: CGFloat = 0
    var showsTitle = false
}

private struct SettingsOverviewTitle: View {
    let scroll: SettingsOverviewScroll

    var body: some View {
        Text("Settings")
            .font(.headline)
            .foregroundStyle(SettingsStagePalette.ink)
            .opacity(scroll.showsTitle ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: scroll.showsTitle)
            .accessibilityHidden(true)
    }
}

extension SettingsView {
    /// Settings on iPhone: a miniature iPhone running this profile's Home
    /// behind the title, then the profiles and the pages in panels.
    var stagedOverview: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            SettingsOverviewStage(model: miniature, scroll: overviewScroll, metrics: overviewMetrics)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Settings")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(SettingsStagePalette.ink)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 12)
                    SettingsSearchField(text: $searchText, focus: $searchFocused)
                        .padding(.bottom, 22)
                    if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        profilePanel
                        ForEach(SettingsDestination.groups, id: \.self) { group in
                            SettingsPanel {
                                ForEach(Array(group.enumerated()), id: \.element) { index, page in
                                    NavigationLink { destination(page) } label: {
                                        SettingsPanelRow(title: Text(page.title), value: value(for: page),
                                                         separatorInset: index == 0 ? nil : 70) {
                                            SettingsRowTile(symbol: page.symbol, asset: page == .about ? "AboutInfoIcon" : nil)
                                        }
                                    }
                                    .buttonStyle(SettingsPanelRowStyle())
                                }
                            }
                            .padding(.bottom, 24)
                        }
                        VividCopyrightFooter()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 4)
                    } else {
                        searchResults
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 48)
                // The title sits over the foot of the stage: 242 points
                // from the top of the screen on iPhone.
                .padding(.top, overviewMetrics.height - 30)
                // The iPhone Duo keeps the list in a 560-point column.
                .frame(maxWidth: PhoneDuo.isDuo ? 560 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .dismissesSearchKeyboard($searchFocused)
            .ignoresSafeArea(edges: .top)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) {
                min(210, max(0, $0.contentOffset.y + $0.contentInsets.top))
            } action: { _, offset in
                overviewScroll.offset = offset
                if (offset > 200) != overviewScroll.showsTitle {
                    overviewScroll.showsTitle = offset > 200
                }
            }
        }
        // Pinned to the top: with the keyboard up, a long column runs under
        // it rather than being centred up over the strip's X.
        .overlay(alignment: .top) { duoProfileStrip }
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .principal) {
                SettingsOverviewTitle(scroll: overviewScroll)
            }
        }
        .vividNavigationTitleDisplayMode(.inline)
        .vividNavigationBarBackgroundHidden()
        .vividToolbarColorSchemeDark()
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .modifier(PhoneSavedProfilesSync(isActive: duoSideStrip == nil))
        .navigationDestination(item: $editor) { target in
            PhoneSavedProfilesScreen.AccountEditor(accountID: target.accountID)
        }
        .task { await model.load() }
        .task { await countUnsentReports() }
        .onAppear { miniature.start() }
        .onDisappear { miniature.release() }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            Task { await countUnsentReports() }
        }
    }

    /// The stage for this device and, on the iPhone Duo, this posture.
    var overviewMetrics: SettingsOverviewStage.Metrics {
        if UIDevice.current.userInterfaceIdiom == .pad { return .padCompact }
        guard PhoneDuo.isDuo else { return .phone }
        if let strip = duoSideStrip { return .duoCover(stripLeads: strip.edge != .trailing) }
        return .duoInner
    }

    @ViewBuilder
    func destination(_ page: SettingsDestination) -> some View {
        switch page {
        case .general: GeneralPage()
        case .home: HomePage()
        case .playback: PlaybackPage(model: model)
        case .subtitles: SubtitlesPage(model: model)
        case .subtitleAppearance: SubtitleAppearancePage(model: model)
        case .downloads: DownloadsSettingsView()
        case .servers: ServersPage(model: model)
        case .requests: RequestsPage()
        case .plugins: PluginsSettingsView()
        case .diagnostics: DiagnosticsSettingsView()
        case .about: AboutSettingsView()
        }
    }

    private func value(for page: SettingsDestination) -> Text? {
        page == .diagnostics && unsentReports > 0 ? Text("\(unsentReports) new") : nil
    }

    // MARK: Profiles

    @ViewBuilder
    private var profilePanel: some View {
        let store = TVSavedAccountStore.shared
        let beside = duoSideStrip != nil
        if !beside || store.accounts.count > 1 {
        SettingsPanel {
            if !beside, let current = store.accounts.first(where: store.isCurrent) {
                Button { openEditor(current.id) } label: {
                    SettingsPanelRow(title: Text(verbatim: current.displayName),
                                     detail: Text(verbatim: current.roleAndServerLabel), separatorInset: nil) {
                        SavedAccountAvatar(account: current, size: 42)
                    }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .disabled(store.busy)
            }
            if !store.otherAccounts.isEmpty {
                NavigationLink { PhoneSettingsProfilesPage() } label: {
                    SettingsPanelRow(title: Text("Profiles"), separatorInset: beside ? nil : 16,
                                     accessory: { SavedAccountAvatarStack(accounts: store.otherAccounts, size: 26) }) {
                        SettingsRowTile(symbol: "person.2", asset: nil)
                    }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .disabled(store.busy)
            }
            if !beside, store.canAddAccount {
                Button { openEditor(nil) } label: {
                    SettingsPanelRow(title: Text("Add Profile"), separatorInset: store.otherAccounts.isEmpty ? 16 : 70) {
                        SettingsRowTile(symbol: "plus", asset: nil)
                    }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .disabled(store.busy)
            }
        }
        .padding(.bottom, 24)
        }
    }

    // MARK: Search

    /// The pages whose name, or one of whose rows, matches what was typed.
    @ViewBuilder
    private var searchResults: some View {
        let hits = SettingsSearchIndex.matches(searchText)
        if hits.isEmpty {
            VStack(spacing: 4) {
                Text("No Results").font(.headline)
                Text("Check the spelling or try a new search.")
                    .font(.subheadline)
                    .foregroundStyle(SettingsStagePalette.secondary)
            }
            .foregroundStyle(SettingsStagePalette.ink)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else {
            SettingsPanel {
                ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                    NavigationLink { destination(hit.page) } label: {
                        SettingsPanelRow(title: Text(verbatim: hit.title),
                                         detail: hit.isPage ? nil : Text(hit.page.title),
                                         separatorInset: index == 0 ? nil : 16) { EmptyView() }
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                }
            }
        }
    }
}

// MARK: - The stage

/// The top of the overview: the miniature iPhone on the softened colour of
/// the Spotlight slide it is showing. It drifts up at half the list's speed
/// and is gone after 210 points of scroll, the way Home's spotlight moves.
struct SettingsOverviewStage: View {
    /// The stage's size and its miniature, per device and posture.
    struct Metrics {
        let height: CGFloat
        let deviceTop: CGFloat
        let deviceScale: CGFloat
        let kind: SettingsHomeMiniature.Kind
        var stripLeads = false

        static let phone = Metrics(height: 272, deviceTop: 58, deviceScale: 0.8, kind: .phone)
        /// iPad folded below 700 points.
        static let padCompact = Metrics(height: 250, deviceTop: 24, deviceScale: 0.78, kind: .phone)
        static func duoCover(stripLeads: Bool) -> Metrics {
            Metrics(height: 216, deviceTop: 14, deviceScale: 0.74, kind: .duoCover, stripLeads: stripLeads)
        }
        static let duoInner = Metrics(height: 296, deviceTop: 22, deviceScale: 0.66, kind: .duoInner)
    }

    let model: SettingsMiniatureModel
    let scroll: SettingsOverviewScroll
    var metrics = Metrics.phone

    var body: some View {
        ZStack(alignment: .top) {
            // The colour runs to every edge, under the iPhone Duo's side
            // strip too. The miniature stays centred over the list.
            Color.black
                .frame(height: metrics.height)
                .overlay(alignment: .top) { SettingsStageGlow(model: model).frame(height: metrics.height) }
                .clipped()
                .modifier(SettingsStageBackground())
            Color.clear
                .frame(height: metrics.height)
                // Larger than the stage on purpose: only its top shows.
                .overlay(alignment: .top) {
                    SettingsMiniatureDevice(model: model, kind: metrics.kind, stripLeads: metrics.stripLeads)
                        .scaleEffect(metrics.deviceScale, anchor: .top)
                        .padding(.top, metrics.deviceTop)
                        .fixedSize()
                }
                .clipped()
                .ignoresSafeArea(edges: .top)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 130)
                .frame(height: metrics.height, alignment: .bottom)
                .modifier(SettingsStageBackground())
        }
        .offset(y: -scroll.offset * 0.5)
        .opacity(max(0.0, 1.0 - Double(scroll.offset) / 210.0))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Panels and rows

/// A group of rows on one rounded panel.
struct SettingsPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 0) { content }
            .background(SettingsStagePalette.panel, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.045), lineWidth: 1))
            .clipShape(shape)
    }
}

/// One row: a picture or tile, a title with an optional line under it, an
/// optional value or accessory, and a chevron.
struct SettingsPanelRow<Leading: View, Accessory: View>: View {
    let title: Text
    var detail: Text?
    var value: Text?
    /// How far the hairline above the row starts from the leading edge, or
    /// nil for the first row of a panel.
    let separatorInset: CGFloat?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder let leading: Leading

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                title.font(.system(size: 17, weight: .medium))
                if let detail {
                    detail.font(.system(size: 13)).foregroundStyle(SettingsStagePalette.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
            if let value {
                value.font(.system(size: 17)).foregroundStyle(SettingsStagePalette.secondary).lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(SettingsStagePalette.chevron)
        }
        .foregroundStyle(SettingsStagePalette.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .overlay(alignment: .top) {
            if let separatorInset {
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.leading, separatorInset)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension SettingsPanelRow where Accessory == EmptyView {
    init(title: Text, detail: Text? = nil, value: Text? = nil, separatorInset: CGFloat?, @ViewBuilder leading: () -> Leading) {
        self.init(title: title, detail: detail, value: value, separatorInset: separatorInset,
                  accessory: { EmptyView() }, leading: leading)
    }
}

/// A row lightens while it is pressed.
struct SettingsPanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(.white.opacity(configuration.isPressed ? 0.07 : 0))
    }
}

/// The 42-point icon tile at the start of a row.
struct SettingsRowTile: View {
    let symbol: String?
    let asset: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Group {
            if let asset {
                Image(asset).renderingMode(.template).resizable().scaledToFit().padding(10)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 18, weight: .regular))
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .frame(width: 42, height: 42)
        .background(.white.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// The search field under the title.
struct SettingsSearchField: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    @State private var reportRevision = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SettingsStagePalette.secondary)
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(SettingsStagePalette.secondary))
                .focused(focus)
                .font(.system(size: 17))
                .foregroundStyle(SettingsStagePalette.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(SettingsStagePalette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255).opacity(0.24), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { focus.wrappedValue = true }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in reportRevision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: PlaybackSessionRecorder.didChange)) { _ in reportRevision += 1 }
        .task(id: text.isEmpty ? nil : reportRevision) {
            if !text.isEmpty { await SettingsReportAvailability.shared.refresh() }
        }
    }
}

// MARK: - Search index

/// Check availability once when search opens and when reports change.
/// Keep disk reads out of matching and report contents out of the index.
@MainActor @Observable
private final class SettingsReportAvailability {
    static let shared = SettingsReportAvailability()
    private(set) var hasReports = false
    private(set) var hasPlayback = false

    func refresh() async {
        let available = await Task.detached(priority: .utility) {
            !AppHealthStore.shared.reports().isEmpty
        }.value
        guard !Task.isCancelled else { return }
        hasReports = available
        hasPlayback = PlaybackSessionRecorder.shared.latest() != nil
    }
}

/// Only localised titles and fixed search terms. A hit opens a page,
/// including when its control is disabled. It never performs the action.
@MainActor
enum SettingsSearchIndex {
    struct Hit: Identifiable, Hashable {
        let title: String
        let page: SettingsDestination
        let isPage: Bool
        var id: String { page.rawValue + "|" + title }
    }

    static func matches(_ query: String) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        func matchesWords(_ text: String) -> Bool {
            words.allSatisfy { text.localizedStandardContains($0) }
        }

        var hits: [Hit] = []
        for page in SettingsDestination.allCases {
            let name = String(localized: page.title)
            if matchesWords(name) { hits.append(Hit(title: name, page: page, isPage: true)) }
        }
        for page in SettingsDestination.allCases {
            for row in rows(on: page) where matchesWords(row.title + " " + row.keywords) {
                hits.append(Hit(title: row.title, page: page, isPage: false))
            }
        }
        return Array(hits.prefix(14))
    }

    private struct Row {
        let title: String
        let keywords: String

        init(_ title: String, _ keywords: String = "") {
            self.title = title
            self.keywords = keywords
        }
    }

    /// Use the same gates as the containing pages. A disabled row still
    /// exists, so Boost Level and Volume are always searchable.
    private static func rows(on page: SettingsDestination) -> [Row] {
        switch page {
        case .general:
            let search = UIDevice.current.userInterfaceIdiom == .pad
                ? String(localized: "Show Library in iPad Search")
                : String(localized: "Show Library in iPhone Search")
            return [
                Row(String(localized: "Language"), "app language"),
                Row(String(localized: "Captions"), "poster text titles"),
                Row(String(localized: "Use Profile Default")),
                Row(String(localized: "Customise Tab Bar"), "tabs"),
                Row(String(localized: "New Episode Alerts"), "notifications calendar"),
                Row(String(localized: "Request Alerts"), "notifications"),
                Row(search)
            ] + (SiloAdvisoryAgeSetting.shared.isOffered
                ? [Row(String(localized: "Show Advisory Age"), "common sense rating parental kids")] : [])
        case .home:
            var rows = [
                Row(String(localized: "Spotlight"), "home screen discovery"),
                Row(String(localized: "Home Sections"), "rows order"),
                Row(String(localized: "Studios & Networks")),
                Row(String(localized: "Collections"))
            ]
            // Every server has it now, locked on when the server merges the rows.
            rows.append(Row(String(localized: "Combine Next Up with Continue Watching")))
            rows.append(Row(String(localized: "Home Cache"), "metadata clear"))
            return rows
        case .playback:
            let streaming = String(localized: "buffering buffer ahead streaming")
            let autoSkip = String(localized: "autoskip auto skip")
            var rows = [
                Row(String(localized: "Quality"), "resolution bitrate " + streaming),
                Row(String(localized: "Background Playback"), "picture in picture")
            ]
            if CinemaIntroPolicy.isOffered { rows.append(Row(String(localized: "Cinema Intros"))) }
            if SiloDirectFeature.isOffered { rows.append(Row(String(localized: "Direct Connections"), "silo")) }
            rows += [
                Row(String(localized: "Audio Language")),
                Row(String(localized: "Volume Boost"), "louder"),
                Row(String(localized: "Boost Level")),
                Row(String(localized: "Enhanced Dialogue"), "voices speech")
            ]
            if PlayerSettings.shared.nightModeAvailable { rows.append(Row(String(localized: "Night Mode"))) }
            rows += [
                Row(String(localized: "Play Theme Music")),
                Row(String(localized: "Volume"), String(localized: "Theme Music")),
                Row(String(localized: "Auto-Play Next Episode"), String(localized: "autoplay auto play")),
                Row(String(localized: "Show Next Up"), "timing"),
                Row(String(localized: "Auto-Skip Intros & Recaps"), autoSkip),
                Row(String(localized: "Auto-Skip Credits"), autoSkip),
                Row(String(localized: "Hide Episode Spoilers")),
                Row(String(localized: "Intro & Credit Skipper"), "skip markers"),
                Row(String(localized: "Reset Playback Settings"))
            ]
            return rows
        case .subtitles:
            return [
                Row(String(localized: "Use Device Settings"), "accessibility captions"),
                Row(String(localized: "Language"), String(localized: "Subtitles")),
                Row(String(localized: "Backup Language")),
                Row(String(localized: "Show Subtitles"), "captions behaviour behavior"),
                Row(String(localized: "Show Forced Subtitles")),
                Row(String(localized: "Show Subtitles on Skip Back"))
            ]
        case .subtitleAppearance:
            let text = String(localized: "Text")
            let background = String(localized: "Background")
            let colour = String(localized: "Colour")
            // Both result lists use the title and page. Include the group
            // for the two identical labels so each is clear and has its own ID.
            return [
                Row(String(localized: "Custom Appearance")),
                Row(String(localized: "Size"), "\(text) font subtitle"),
                Row(String(localized: "\(colour) · \(text)"), "color font subtitle"),
                Row(String(localized: "Style"), background),
                Row(String(localized: "Opacity"), background),
                Row(String(localized: "\(colour) · \(background)"), "color subtitle"),
                Row(String(localized: "Position"), "subtitle"),
                Row(String(localized: "SDR Brightness"), "subtitle oled dim white"),
                Row(String(localized: "HDR Brightness"), "subtitle oled dim white"),
                Row(String(localized: "Dolby Vision Brightness"), "subtitle oled dim white dv")
            ]
        case .downloads:
            var rows = [Row(String(localized: "Download over Wi-Fi Only"), "wifi cellular mobile data")]
            if MediaServerProvider.active.monitorsSeriesOnDevice {
                rows.append(Row(String(localized: "Episodes to Keep")))
            }
            rows += [
                Row(String(localized: "Delete Watched Episodes")),
                Row(String(localized: "Storage Limit"), "space"),
                Row(String(localized: "Keep Watched Downloads"))
            ]
            if !DownloadManager.shared.records.isEmpty {
                rows.append(Row(String(localized: "Remove All Downloads")))
            }
            return rows
        case .servers:
            return [
                Row(String(localized: "Server"), "rename name"),
                Row(String(localized: "Addresses"), "url network"),
                Row(String(localized: "Manage Servers"))
            ]
        case .requests:
            var rows: [Row] = []
            if MediaRequestsSource.isAvailable { rows.append(Row(String(localized: "My Requests"))) }
            rows.append(Row(String(localized: "Save Connection"), "Seerr"))
            if TVSeerrConnectionStore.shared.isConfigured {
                rows.append(Row(String(localized: "Disconnect"), "Seerr"))
            }
            return rows
        case .plugins:
            var rows = [Row("TMDb"), Row("OpenSubtitles"), Row("MDBList")]
            if SimklApp.isAvailable { rows.append(Row("Simkl")) }
            if TraktApp.isAvailable { rows.append(Row("Trakt")) }
            return rows
        case .diagnostics:
            var rows: [Row] = []
            let reports = SettingsReportAvailability.shared
            if reports.hasPlayback { rows.append(Row(String(localized: "Send Latest Playback"))) }
            if reports.hasReports { rows.append(Row(String(localized: "Delete All Reports"))) }
            return rows
        case .about:
            return [
                Row(String(localized: "Open Source Licences")),
                Row(String(localized: "Acknowledgements")),
                Row(String(localized: "Privacy Policy")),
                Row(String(localized: "Contact")),
                Row(String(localized: "Website"))
            ]
        }
    }
}
#endif
