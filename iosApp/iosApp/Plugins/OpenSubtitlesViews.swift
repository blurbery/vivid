#if os(iOS) || os(tvOS)
import SwiftUI

/// Saves or removes the OpenSubtitles API key.
struct OpenSubtitlesSettingsView: View {
    @State private var store = OpenSubtitlesStore.shared
    @State private var key = ""
    @State private var busy = false
    @State private var message: String?

    #if os(tvOS)
    var inSettings = false

    private var settingsPage: some View {
        TVPluginPage(title: "OpenSubtitles") {
            TVSettingsGroup {
                TVSettingsInfoRow(title: "Status", value: status, showsConnectedDot: store.isConnected && !busy)
                TVSettingsInlineField(title: "Personal API key", detail: "Get your key at opensubtitles.com/en/consumers.") {
                    SecureField(store.isConnected ? String(localized: "Saved") : String(localized: "Required"), text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .tvSettingsEnabled(!busy)
                Button(action: connect) {
                    TVSettingsRowLabel(title: busy ? Text("Connecting…") : Text("Save Connection"), detail: nil)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .tvSettingsEnabled(!busy && !key.isEmpty)
            }
            TVSettingsFooter(TVSettingsScope.footer(message,
                String(localized: "Get your key at opensubtitles.com/en/consumers."), footer, TVSettingsScope.synced))
            if store.isConnected {
                TVPluginDisconnectGroup(action: disconnect)
            }
        }
        .task { store.reload() }
        .modifier(SignInPageHold(isSigningIn: !store.isConnected || !key.isEmpty))
    }

    /// Keep the connection sheet opened from subtitle search independent of Settings.
    private var connectionSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(16)) {
                Text("OpenSubtitles").font(.tvSettings(40, weight: .bold, design: .rounded))
                TVSettingsFooter("Find and download subtitles from the detail page or player.")
                TVSettingsGroup {
                    TVSettingsInfoRow(title: "Status", value: status, showsConnectedDot: store.isConnected && !busy)
                    TVSettingsFieldRow(title: "Personal API key", detail: "Get your key at opensubtitles.com/en/consumers.") { keyField }
                    Button(action: connect) { TVSettingsRowLabel(title: busy ? "Connecting…" : "Save Connection") }
                        .buttonStyle(TVSettingsPaneRowStyle()).disabled(busy || key.isEmpty)
                    if store.isConnected {
                        Button(action: disconnect) { TVSettingsRowLabel(title: "Disconnect") }.buttonStyle(TVSettingsPaneRowStyle())
                    }
                }
                if let message { TVSettingsFooter(message) }
                TVSettingsFooter(footer)
            }
            .frame(maxWidth: TVSettingsLayout.contentWidth, alignment: .leading)
            .padding(TVSettingsLayout.scaled(48))
            .frame(maxWidth: .infinity)
        }
        .background(SettingsBackdrop())
        .task { store.reload() }
        .modifier(SignInPageHold(isSigningIn: !store.isConnected || !key.isEmpty))
    }
    #endif

    var body: some View {
        #if os(tvOS)
        if inSettings {
            settingsPage
        } else {
            connectionSheet
        }
        #else
        HomeSettingsContent(header: SettingsPageHeader(title: "OpenSubtitles", subtitle: "Find and download subtitles from the detail page or player.",
                                                        systemImage: "captions.bubble")) {
            HomeSettingsGroup(footer: HomeSettingsCopy.footer(footer, HomeSettingsCopy.synced)) {
                PluginStatusRow(status: status, connected: store.isConnected && !busy)
                LabeledContent("OpenSubtitles API key") {
                    SecureField("OpenSubtitles API key", text: $key, prompt: store.isConnected ? Text("Saved") : Text("Required"))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(busy)
                }
                .homeSettingsRow(divided: true)
                Button(busy ? "Connecting…" : "Save Connection", action: connect)
                    .disabled(busy || key.isEmpty)
                Link(destination: URL(string: "https://www.opensubtitles.com/en/consumers")!) {
                    SettingsExternalAction(title: "Get your API key")
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).homeSettingsRow(divided: true)
                }
            }
            .buttonStyle(SettingsActionRowStyle(divided: true))
            if store.isConnected {
                HomeSettingsGroup { PluginDisconnectRow(action: disconnect) }
                    .buttonStyle(SettingsActionRowStyle())
            }
        }
        .task { store.reload() }
        .modifier(SignInPageHold(isSigningIn: !store.isConnected || !key.isEmpty))
        #endif
    }

    private var status: String {
        busy ? String(localized: "Connecting…") : store.isConnected ? String(localized: "Connected") : String(localized: "Not connected")
    }
    private var footer: String { String(localized: "Your key is stored in Keychain and syncs through Vivid’s encrypted iCloud vault for the matching server account and profile. Downloads use OpenSubtitles’ quota. The subtitle you choose stays on this device for that title (your 40 most recent), so it comes back when you resume, until you choose another subtitle, Off or Auto, disconnect OpenSubtitles or delete the saved profile. Apple TV may clear it to free space. Nothing is uploaded to your media server.") }
    private var keyField: some View {
        SecureField("OpenSubtitles API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
    }
    private func connect() {
        busy = true; message = nil
        let candidate = key
        Task { @MainActor in
            defer { busy = false }
            do { try await store.connect(candidate); key = "" }
            catch { message = error.localizedDescription }
        }
    }
    private func disconnect() {
        do { try store.disconnect(); key = ""; message = nil }
        catch { message = error.localizedDescription }
    }
}

/// Searches OpenSubtitles by title and language, and downloads the chosen
/// file for the playing item or the detail page's file. A result belongs to
/// the item and connection it was found for, so a change in between asks for
/// a new search.
struct OpenSubtitlesSearchView: View {
    @State private var store = OpenSubtitlesStore.shared
    private let currentContext: () -> OpenSubtitlePlaybackContext?
    /// The player's `subtitlePickCount`; the detail page has none.
    private let pickCount: () -> Int
    private let useSubtitle: (OpenSubtitleResult, Data, OpenSubtitlePlaybackContext, Int) throws -> Void

    init(viewModel: PlayerViewModel) {
        currentContext = { viewModel.openSubtitleContext }
        pickCount = { viewModel.subtitlePickCount }
        useSubtitle = { try viewModel.useOpenSubtitle($0, data: $1, expected: $2, pickCount: $3) }
    }

    init(context: @escaping () -> OpenSubtitlePlaybackContext?,
         onUse: @escaping (OpenSubtitleResult, Data, OpenSubtitlePlaybackContext) throws -> Void) {
        currentContext = context
        pickCount = { 0 }
        useSubtitle = { result, data, expected, _ in try onUse(result, data, expected) }
    }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var language = "en"
    @State private var results: [OpenSubtitleResult] = []
    @State private var message: String?
    @State private var busy = false
    @State private var context: OpenSubtitlePlaybackContext?
    @State private var connectionRevision: UUID?
    @State private var successfulParameters: [String: String]?
    @State private var operation: Task<Void, Never>?
    @FocusState private var focusedField: SearchField?
    private enum SearchField: Hashable { case title, language }

    var body: some View {
        NavigationStack {
            List {
                if !store.isConnected {
                    NavigationLink("Connect OpenSubtitles") { OpenSubtitlesSettingsView() }
                }
                Section {
                    TextField("Movie or series title", text: $query).focused($focusedField, equals: .title)
                    TextField("Language code, e.g. en", text: $language).focused($focusedField, equals: .language).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(busy ? "Working…" : "Search", action: search).disabled(busy || !store.isConnected || query.isEmpty || language.isEmpty)
                } footer: { Text("Choose a matching release. Each download uses your OpenSubtitles quota.") }
                if let message { Text(message).foregroundStyle(.secondary) }
                Section {
                    ForEach(results) { result in
                        Button { download(result) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.name).lineLimit(2)
                                Text(result.hearingImpaired
                                     ? String(localized: "\(result.language) · Hearing impaired · Download & use")
                                     : String(localized: "\(result.language) · Download & use"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(busy)
                    }
                }
            }
            .vividScrollContentBackgroundHidden()
            .background(Color.clear)
            .navigationTitle("OpenSubtitles")
            .toolbar { VividSheetCloseItem { focusedField = nil; dismiss() } }
            .task { query = currentContext()?.query.title ?? ""; OpenSubtitlesStore.shared.reload() }
            .onAppear { store.reload() }
            .onDisappear { focusedField = nil; operation?.cancel() }
            #if os(tvOS)
            .onExitCommand { dismiss() }
            #endif
        }
    }

    private func search() {
        focusedField = nil
        store.reload()
        guard store.isConnected else { message = OpenSubtitlesError.notConfigured.localizedDescription; return }
        guard let current = currentContext() else { message = OpenSubtitlesError.context.localizedDescription; return }
        let requested = OpenSubtitleQuery(title: query, type: current.query.type, season: current.query.season, episode: current.query.episode)
        let requestedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parameters = requested.parameters(language: requestedLanguage)
        if context != current || connectionRevision != store.revision || successfulParameters != parameters {
            results = []; context = nil; successfulParameters = nil
        }
        busy = true; message = nil
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                let found = try await OpenSubtitlesStore.shared.search(requested, language: requestedLanguage)
                try Task.checkCancellation()
                guard current == currentContext() else { throw OpenSubtitlesError.context }
                results = found; context = current; connectionRevision = OpenSubtitlesStore.shared.revision
                successfulParameters = parameters
                if found.isEmpty { message = String(localized: "No subtitles found. Try another title or language.") }
            } catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
    }

    private func download(_ result: OpenSubtitleResult) {
        guard let context, let connectionRevision, context == currentContext() else {
            message = OpenSubtitlesError.context.localizedDescription; return
        }
        busy = true; message = nil
        let picks = pickCount()
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                let data = try await OpenSubtitlesStore.shared.download(result, expectedRevision: connectionRevision)
                try Task.checkCancellation()
                store.reload()
                guard store.revision == connectionRevision else { throw OpenSubtitlesError.context }
                try useSubtitle(result, data, context, picks)
                dismiss()
            } catch is CancellationError { }
            catch { message = error.localizedDescription }
        }
    }
}

/// The detail page's item, for its Subtitles menu.
private struct OpenSubtitleDetailContextKey: EnvironmentKey {
    static let defaultValue: OpenSubtitlePlaybackContext? = nil
}

extension EnvironmentValues {
    var openSubtitleDetailContext: OpenSubtitlePlaybackContext? {
        get { self[OpenSubtitleDetailContextKey.self] }
        set { self[OpenSubtitleDetailContextKey.self] = newValue }
    }
}

/// Presents the detail page's Subtitles menu for the selected file.
private struct OpenSubtitleDetailSearch: ViewModifier {
    @Environment(\.openSubtitleDetailContext) private var detailContext
    let fileID: Int?
    let serverSubtitles: [SubtitleTrack]?
    let automaticSubtitle: String?
    @Binding var isPresented: Bool
    private var context: OpenSubtitlePlaybackContext? {
        guard var context = detailContext, let fileID else { return nil }
        context.fileID = fileID
        return context
    }
    func body(content: Content) -> some View {
        // Nothing else may have loaded the store since launch, and the
        // remembered file's label and row read it.
        content.task { OpenSubtitlesStore.shared.reload() }
        .sheet(isPresented: $isPresented) {
            LucidDetailSubtitleMenu(context: context,
                                    serverRows: ServerSubtitleSidecars.detailRows(serverSubtitles, fileID: fileID),
                                    storedSubtitleID: { [serverSubtitles, fileID] in
                                        ServerSubtitleSidecars.detailStoredSubtitleID($0, catalog: serverSubtitles, fileID: fileID)
                                    },
                                    automaticSubtitle: automaticSubtitle)
                .vividGlassSheet(startsTall: true)
        }
    }
}

extension View {
    func openSubtitlesDetailSearch(fileID: Int?, serverSubtitles: [SubtitleTrack]? = nil,
                                   automaticSubtitle: String? = nil, isPresented: Binding<Bool>) -> some View {
        modifier(OpenSubtitleDetailSearch(fileID: fileID, serverSubtitles: serverSubtitles,
                                          automaticSubtitle: automaticSubtitle, isPresented: isPresented))
    }
}

/// The detail page's Subtitles menu: Auto, Off, the remembered or staged
/// OpenSubtitles file, the file's embedded subtitles and the server's
/// subtitle files. The choice applies when the file next plays.
private struct LucidDetailSubtitleMenu: View {
    let context: OpenSubtitlePlaybackContext?
    /// Subtitle files beside the media, and subtitles Silo stores.
    let serverRows: [PlayerTrack]
    /// The stored subtitle a Silo row names, if it names one.
    var storedSubtitleID: @MainActor (Int64) -> Int? = { _ in nil }
    /// What Auto plays from Settings > Subtitles, such as "English (Forced)".
    var automaticSubtitle: String?
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [PlayerTrack] = []
    @State private var loading = true
    @State private var message: String?
    @State private var selectedID: Int64?
    @State private var selectionIsAutomatic = true
    private var hasStagedSelection: Bool {
        context.flatMap { OpenSubtitlesStore.shared.stagedLabel(context: $0) } != nil
    }
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Find on OpenSubtitles") {
                        OpenSubtitlesSearchView(context: { context }) { result, data, expected in
                            guard context == expected else { throw OpenSubtitlesError.context }
                            try OpenSubtitlesStore.shared.stage(result, data: data, context: expected)
                            LucidSubtitleInventory.shared.clearChoice(context: expected)
                            selectedID = nil
                            selectionIsAutomatic = false
                        }
                    }
                }
                Section("Subtitles") {
                    if loading { ProgressView("Reading subtitles…") }
                    else if let message {
                        Text(message).foregroundStyle(.secondary)
                        Button("Retry") { retry += 1 }
                        // Auto and Off don't depend on reading the file.
                        automaticAndOffRows
                        // Server files come from the catalogue, not the file read.
                        ForEach(LucidSubtitleInventory.ordered(serverRows)) { trackRow($0) }
                    } else {
                        automaticAndOffRows
                        ForEach(LucidSubtitleInventory.ordered(tracks + serverRows)) { trackRow($0) }
                        if tracks.isEmpty && serverRows.isEmpty { Text("This media file has no subtitles.").foregroundStyle(.secondary) }
                    }
                }
            }
            .vividScrollContentBackgroundHidden()
            .background(Color.clear)
            .navigationTitle("Subtitles")
            .toolbar { VividSheetCloseItem { dismiss() } }
        }
        .task(id: "\(context?.contentID ?? ""):\(context?.fileID ?? -1):\(retry)") {
            loading = true; message = nil; tracks = []
            guard let context else { loading = false; message = String(localized: "Select an episode and file first."); return }
            do {
                tracks = try await LucidSubtitleInventory.shared.read(context: context)
                if let choice = LucidSubtitleInventory.shared.choice(context: context) {
                    selectedID = choice.trackID
                    selectionIsAutomatic = false
                } else {
                    // Nothing picked for this file: Auto, which follows
                    // Settings > Subtitles (Off included).
                    selectedID = nil
                    selectionIsAutomatic = true
                }
            } catch is CancellationError { return }
            catch {
                message = String(localized: "Unable to read this file’s embedded subtitles. Try again.")
                if let choice = LucidSubtitleInventory.shared.choice(context: context) {
                    selectedID = choice.trackID
                    selectionIsAutomatic = false
                }
            }
            loading = false
        }
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }

    @ViewBuilder private var automaticAndOffRows: some View {
        TrackSelectionRow(name: String(localized: "Auto"), detail: automaticSubtitle, attributes: nil,
                          isSelected: selectionIsAutomatic && !hasStagedSelection) {
            guard let context else { return }
            LucidSubtitleInventory.shared.clearChoice(context: context)
            OpenSubtitlesStore.shared.clearStaged(context: context)
            selectionIsAutomatic = true
            dismiss()
        }
        TrackSelectionRow(name: String(localized: "Off"), attributes: nil,
                          isSelected: !selectionIsAutomatic && selectedID == nil && !hasStagedSelection) { select(nil) }
        // The OpenSubtitles file playback will use, downloaded here or
        // remembered from an earlier viewing. Choosing it keeps it.
        if let name = context.flatMap({ OpenSubtitlesStore.shared.stagedLabel(context: $0) }) {
            TrackSelectionRow(name: "OpenSubtitles · " + name, attributes: nil, isSelected: true) { dismiss() }
        }
    }

    private func trackRow(_ track: PlayerTrack) -> some View {
        TrackSelectionRow(name: track.languageFirstPrimaryLabel,
            detail: track.languageFirstDetailLabel,
            attributes: nil, pills: track.attributePillLabels(includeLanguage: track.normalizedLanguageCode == nil),
            isSelected: selectedID == track.trackId && !hasStagedSelection) {
            select(track.trackId, label: track.isExternal ? track.languageFirstPrimaryLabel : nil,
                   storedSubtitleID: storedSubtitleID(track.trackId))
        }
    }

    private func select(_ id: Int64?, label: String? = nil, storedSubtitleID: Int? = nil) {
        guard let context else { return }
        LucidSubtitleInventory.shared.choose(id, label: label, storedSubtitleID: storedSubtitleID, context: context)
        selectedID = id
        selectionIsAutomatic = false
        dismiss()
    }
}

#if os(tvOS)
/// A native submenu for the current file. Account setup remains in its own form.
struct OpenSubtitlesMenu: View {
    private let currentContext: () -> OpenSubtitlePlaybackContext?
    /// The player's `subtitlePickCount`; the detail page has none.
    private let pickCount: () -> Int
    private let useSubtitle: (OpenSubtitleResult, Data, OpenSubtitlePlaybackContext, Int) throws -> Void
    @State private var store = OpenSubtitlesStore.shared
    @State private var language = "en"
    @State private var results: [OpenSubtitleResult] = []
    @State private var busy = false
    @State private var message: String?
    @State private var showConnection = false
    @State private var retry = 0
    @State private var generation = UUID()
    @State private var downloadTask: Task<Void, Never>?
    @State private var loadedKey: String?
    /// False holds the search back, for a page that shows this menu's row
    /// before anyone asks for it. Searching sends the title away.
    private let canSearch: Bool

    init(viewModel: PlayerViewModel) {
        currentContext = { viewModel.openSubtitleContext }
        pickCount = { viewModel.subtitlePickCount }
        canSearch = true
        useSubtitle = { try viewModel.useOpenSubtitle($0, data: $1, expected: $2, pickCount: $3) }
        _language = State(initialValue: Self.initialLanguage)
    }

    init(canSearch: Bool = true, context: @escaping () -> OpenSubtitlePlaybackContext?,
         onUse: @escaping (OpenSubtitleResult, Data, OpenSubtitlePlaybackContext) throws -> Void) {
        currentContext = context
        pickCount = { 0 }
        self.canSearch = canSearch
        useSubtitle = { result, data, expected, _ in try onUse(result, data, expected) }
        _language = State(initialValue: Self.initialLanguage)
    }

    private static var initialLanguage: String {
        let settings = PlayerSettings.shared
        let preference = settings.subtitleMatchesSystemAppearance
            ? settings.subtitleSystemSelectionPreferences.preferredLanguages.first
            : settings.preferredSubtitleLanguage
        guard let preference, !preference.isEmpty, preference != PlaybackPrefSentinel.none,
              preference != PlaybackPrefSentinel.originalLanguage else { return "en" }
        return preference
    }

    private var languageOptions: [PlaybackLanguageOption] {
        PlaybackLanguageOption.options(for: .playbackSubtitleLanguage, currentValue: language)
            .filter { $0.code != PlaybackPrefSentinel.originalLanguage }
    }

    private var searchKey: String {
        "\(currentContext()?.contentID ?? ""):\(currentContext()?.fileID ?? -1):\(currentContext()?.generation ?? 0):\(language):\(store.revision):\(retry):\(canSearch)"
    }

    var body: some View {
        Menu("Find on OpenSubtitles") {
            if !store.isConnected {
                Button("Connect OpenSubtitles") { showConnection = true }
            } else {
                // The language list is long, so it gets its own submenu and
                // the results sit straight under it.
                let languageName = languageOptions.first { $0.code == language }?.label ?? language
                Menu(String(localized: "Language · \(languageName)")) {
                    Picker("Language", selection: $language) {
                        ForEach(languageOptions) { option in
                            Text(option.label).tag(option.code)
                        }
                    }
                }
                Divider()
                if busy { Text("Working…") }
                else if let message { Text(message) }
                else if results.isEmpty { Text("No matching subtitles") }
                ForEach(results) { result in
                    Button {
                        download(result)
                    } label: {
                        Text(result.hearingImpaired ? String(localized: "\(result.name) · SDH", comment: "SDH: subtitles for the deaf and hard of hearing") : result.name)
                    }
                    .disabled(busy || loadedKey != searchKey)
                }
                Divider()
                Button("Search Again") { retry += 1 }.disabled(busy)
            }
        }
        .onAppear { store.reload() }
        .task(id: searchKey) {
            downloadTask?.cancel()
            let token = UUID(); generation = token
            results = []; message = nil; loadedKey = nil
            guard canSearch, store.isConnected, let context = currentContext() else { busy = false; return }
            busy = true
            let key = searchKey
            defer { if generation == token { busy = false } }
            do {
                let parts = language.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
                let code = Locale(identifier: parts.first ?? "en").language.languageCode?.identifier(.alpha2) ?? language
                let apiLanguage = ([code] + parts.dropFirst()).joined(separator: "-").lowercased()
                let found = try await store.search(context.query, language: apiLanguage)
                try Task.checkCancellation()
                guard currentContext() == context, key == searchKey, generation == token else { return }
                results = found; loadedKey = key
            } catch is CancellationError { }
            catch { if generation == token { message = String(localized: "Search unavailable. Try again.") } }
        }
        .sheet(isPresented: $showConnection) { NavigationStack { OpenSubtitlesSettingsView() } }
        .onDisappear { downloadTask?.cancel() }
    }

    private func download(_ result: OpenSubtitleResult) {
        guard !busy, loadedKey == searchKey, let context = currentContext() else { return }
        let revision = store.revision
        let key = searchKey
        let token = generation
        let picks = pickCount()
        busy = true
        downloadTask = Task { @MainActor in
            defer { if generation == token { busy = false } }
            do {
                let data = try await store.download(result, expectedRevision: revision)
                try Task.checkCancellation()
                guard context == currentContext(), key == searchKey, generation == token else { return }
                try useSubtitle(result, data, context, picks)
                message = String(localized: "Subtitle selected")
            } catch is CancellationError { }
            catch { if generation == token { message = error.localizedDescription } }
        }
    }
}
#endif
#endif
