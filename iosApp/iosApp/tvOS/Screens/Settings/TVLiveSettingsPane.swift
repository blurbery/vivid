#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// Settings > Live on Apple TV: the switch for Vivid's own Live, then the
    /// playlists that add live TV channels to it.
    ///
    /// The switch is the setting Customise Tab Bar used to hold, so anyone
    /// with Live on keeps it. Nothing of the playlists is read until Live is
    /// on and this page is open.
    struct LivePane: View {
        let focus: FocusState<Focus?>.Binding
        @AppStorage private var showsLive: Bool

        init(focus: FocusState<Focus?>.Binding) {
            self.focus = focus
            _showsLive = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
        }

        var body: some View {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsGroup {
                    TVSettingsToggleRow(
                        title: LocalizedStringResource("tab.live", defaultValue: "Live",
                                                       comment: "Title of the Live tab: the viewer's own channels, like live TV. Not the verb"),
                        isOn: showsLive,
                        detail: "Live plays your collections, series, studios and people as channels that are always on. Turning it off keeps your channels."
                    ) {
                        showsLive.toggle()
                    }
                    .focused(focus, equals: .top)
                }
                TVSettingsFooter(TVSettingsScope.synced)
                if showsLive { TVLivePlaylistsGroup(focus: focus) }
            }
        }
    }
}

/// The playlists on this Apple TV, and the way to add one.
private struct TVLivePlaylistsGroup: View {
    /// The page goes back to the row that was opened.
    let focus: FocusState<TVSettingsView.Focus?>.Binding
    @State private var store = LivePlaylistStore.shared
    @State private var opened: String?
    @State private var addsPlaylist = false

    var body: some View {
        let playlists = store.playlists
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
            TVSettingsSectionHeader("PLAYLISTS")
            TVSettingsGroup {
                ForEach(playlists) { playlist in
                    let summary = store.summary(of: playlist.id)
                    Button { opened = playlist.id } label: {
                        TVSettingsValueLabel(title: Text(verbatim: playlist.name), value: value(for: playlist, summary), link: true)
                            .tvLiveSettingsInfo(info(for: playlist))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .playlist(playlist.id))
                }
                Button { addsPlaylist = true } label: {
                    TVSettingsValueLabel(title: Text("Add Playlist"), link: true)
                        .tvSettingsControl("Add Playlist", detail: "Optional. Adds the live TV channels from an Xtream playlist alongside your own. Its films and series aren’t added.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .focused(focus, equals: .addPlaylist)
            }
            TVSettingsFooter(TVSettingsScope.synced)
        }
        .navigationDestination(item: $opened) { TVLivePlaylistPage(playlistID: $0) }
        // As its page starts to close, before its row has focus again. The
        // pane would show Vivid's own channels in between.
        .onChange(of: opened) { closed, opened in
            guard opened == nil, let playlist = playlists.first(where: { $0.id == closed }) else { return }
            TVSettingsPaneModel.shared.show(info(for: playlist))
        }
        .navigationDestination(isPresented: $addsPlaylist) {
            TVLiveAddPlaylistPage { _ in addsPlaylist = false }
        }
        // The saved lists, for their counts. One that's a day old is read
        // again, as Live's own sidebar would.
        .task(id: playlists.map(\.id)) {
            for playlist in playlists { store.open(playlist.id) }
        }
    }

    private func info(for playlist: LivePlaylist) -> TVSettingsRowInfo {
        // The count comes a moment after the row does, and a name can change.
        let contents = store.summary(of: playlist.id).map(LiveSettingsCopy.contents)
        return TVSettingsRowInfo(key: TVSettingsPanePictureKind.playlistKey + playlist.id, title: Text(verbatim: playlist.name),
                                 detail: contents.map { Text(verbatim: $0) }, revision: playlist.name + "\n" + (contents ?? ""))
    }

    private func value(for playlist: LivePlaylist, _ summary: LivePlaylistSummary?) -> Text? {
        if let summary { return Text(verbatim: LiveSettingsCopy.channels(summary.channelCount)) }
        if case .failed(.wrongLogin) = store.status(of: playlist.id) { return Text("Needs sign-in") }
        return nil
    }
}

extension View {
    /// What the pane says for a row whose words aren't fixed, such as one
    /// named after a playlist.
    fileprivate func tvLiveSettingsInfo(_ row: TVSettingsRowInfo) -> some View {
        transformPreference(TVSettingsRowInfoKey.self) { info in info = row }
            .accessibilityHint(row.detail ?? Text(verbatim: ""))
    }
}

// MARK: - Page layouts

/// A page pushed from Settings > Live that keeps the pane beside its list,
/// laid out as Settings' own pages are.
private struct TVLiveSettingsPanePage<Content: View>: View {
    let title: Text
    /// The pane's picture for every row on the page.
    let picture: TVSettingsPanePictureKind
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            SettingsBackdrop()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    TVSettingsPageHeader(title: title)
                    VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) { content }
                        .padding(.top, TVSettingsLayout.scaled(18))
                }
                .frame(maxWidth: TVSettingsLayout.contentWidth, alignment: .leading)
                .padding(.bottom, TVSettingsLayout.scaled(64))
            }
            .contentMargins(.horizontal, TVSettingsLayout.scaled(24), for: .scrollContent)
            .scrollClipDisabled()
            .frame(maxWidth: TVSettingsLayout.pageWidth, maxHeight: .infinity, alignment: .topLeading)
            .safeAreaPadding(.top, 48)
            .safeAreaPadding(.bottom, 44)
            .toolbar(.hidden, for: .navigationBar)
            .focusSection()
            // The list: 1,015 points wide, its trailing edge 88 points in.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, 88 - TVSettingsLayout.scaled(24))
            .ignoresSafeArea(edges: .horizontal)
            .environment(\.tvSettingsHasPane, true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvSettingsPaneHost(override: .init(picture: picture))
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .onAppear {
            let pane = TVSettingsPaneModel.shared
            pane.page = TVSettingsCategory.live.rawValue
            pane.pageSymbol = LiveSettingsCopy.symbol
            pane.pageAsset = nil
        }
    }
}

/// A page with a form on it, which stands by itself in the middle of the
/// screen as Rename Server does.
private struct TVLiveSettingsFormPage<Content: View>: View {
    let title: Text
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsPageHeader(title: title)
                content
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.horizontal, TVSettingsLayout.scaled(24))
            .padding(.vertical, TVSettingsLayout.scaled(48))
            .frame(maxWidth: .infinity)
        }
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}

// MARK: - One playlist

/// A playlist's own settings: its name and account, refresh, its external
/// guide, what's hidden from it and removing it.
struct TVLivePlaylistPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    /// Refresh EPG was pressed and hasn't finished: it reads the channels
    /// first, and its own row says so from the press.
    @State private var guideAsked = false
    @State private var showsGuide = false
    @State private var renames = false
    @State private var signsIn = false
    @State private var asksToRemove = false
    @State private var showsHidden = false
    @State private var showsRecording = false
    @State private var asksToReset = false
    @State private var guideHost: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = store.playlist(playlistID)?.name ?? ""
        let guide = store.externalGuide(of: playlistID)
        let refresh = store.refreshState(of: playlistID)
        let isBusy = refresh?.running != nil || guideAsked
        TVLiveSettingsPanePage(title: Text(verbatim: name), picture: .live(.playlist(id: playlistID))) {
            accountGroup(name: name)
            TVSettingsGroup {
                // Each row says how its own refresh is going.
                Button { Task { await store.refresh(playlistID) } } label: {
                    TVSettingsValueLabel(title: Text("Refresh Playlist"), value: refreshValue(refresh))
                        .tvSettingsControl("Refresh Playlist", detail: "Reads this playlist’s channels again.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .disabled(isBusy)
                Button(action: refreshGuide) {
                    TVSettingsValueLabel(title: Text("Refresh EPG"), value: guideRefreshValue(refresh))
                        .tvSettingsControl("Refresh EPG", detail: "Refreshes the playlist, then its EPG, so new and renamed channels come with it.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .disabled(isBusy)
                TVSettingsView.ChoiceRow(
                    title: "Auto Refresh", detail: "How often this playlist and its EPG refresh by themselves.",
                    value: LiveSettingsCopy.title(store.refreshInterval(of: playlistID)),
                    options: LiveRefreshInterval.allCases.map { TVSettingsView.MenuOption(id: String($0.rawValue), label: LiveSettingsCopy.title($0)) },
                    selection: String(store.refreshInterval(of: playlistID).rawValue)
                ) { id in
                    if let hours = Int(id), let interval = LiveRefreshInterval(rawValue: hours) {
                        store.setRefreshInterval(interval, of: playlistID)
                    }
                }
                Button { showsGuide = true } label: {
                    TVSettingsValueLabel(title: Text("External EPG"), value: guideValue(guide), link: true)
                        .tvSettingsControl("External EPG", detail: "An XMLTV address you add to this playlist. It fills in channels and times the playlist’s own guide leaves out.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
            }
            TVSettingsFooter(refreshFooter)
            if store.offersRecording(playlistID) {
                TVSettingsGroup {
                    Button { showsRecording = true } label: {
                        TVSettingsValueLabel(title: recordingTitle, value: Text(verbatim: LiveSettingsCopy.recordingValue(store.recordingLink(of: playlistID))), link: true)
                            .tvLiveSettingsInfo(TVSettingsRowInfo(key: "Recording", title: recordingTitle, detail: Text(verbatim: LiveSettingsCopy.recordingRow)))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
                .padding(.top, 20)
            }
            sidebarGroup
            TVSettingsGroup {
                Button { asksToRemove = true } label: {
                    TVSettingsRowLabel(title: "Remove Playlist")
                        .tvSettingsControl("Remove Playlist", detail: "Takes this playlist, its channels and its favourites off all your Vivid devices through iCloud.")
                }
                .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
            }
            .padding(.top, 20)
        }
        .navigationDestination(isPresented: $showsGuide) { TVLiveExternalGuidePage(playlistID: playlistID) }
        .navigationDestination(isPresented: $showsHidden) { TVLiveHiddenChannelsPage(playlistID: playlistID) }
        .navigationDestination(isPresented: $showsRecording) { TVLiveRecordingPage(playlistID: playlistID) }
        .navigationDestination(isPresented: $renames) { TVLiveRenamePlaylistPage(playlistID: playlistID) }
        .navigationDestination(isPresented: $signsIn) {
            TVLiveAddPlaylistPage(purpose: .signIn(playlistID: playlistID)) { _ in signsIn = false }
        }
        .tvSystemAlert(verbatim: String(localized: "Remove Playlist?"), isPresented: $asksToRemove,
                       message: LiveSettingsCopy.removal(of: name),
                       buttons: [
                           .destructive("Remove Playlist") {
                               LiveExternalGuideHosts.forget(playlistID)
                               store.remove(playlistID)
                               dismiss()
                           },
                           .cancel("Cancel"),
                       ])
        .tvSystemAlert("Reset Sidebar?", isPresented: $asksToReset,
                       message: "Every hidden category and channel in \(name) shows again. Its pins, your names for categories and channels, and your own order are removed. Sort goes back to Playlist Order for your other playlists too, unless one has an order of its own.",
                       buttons: [
                           .destructive("Reset Sidebar") { store.resetSidebar(playlistID) },
                           .cancel("Cancel"),
                       ])
        .onExitCommand { dismiss() }
        .onAppear {
            store.open(playlistID)
            LivePlaylistCloudSync.shared.look()
        }
        // Looked up once the guide is known, and again after External EPG
        // or another device has changed it.
        .onChange(of: guide?.source, initial: true) {
            guideHost = guide == nil ? nil : LiveExternalGuideHosts.host(of: playlistID)
        }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    private var recordingTitle: Text { Text("live.settings.recording", comment: "Settings > Live > a playlist: recording on the viewer's own server, and its page's title") }

    /// What the viewer has hidden from Live's sidebar, and the way back to how
    /// it came. A row with nothing to do dims and ignores a press, and keeps
    /// its focus: a disabled one would lose it as the last channel is shown.
    private var sidebarGroup: some View {
        let count = store.hiddenChannelCount(in: playlistID), isChanged = store.isSidebarChanged(playlistID)
        return TVSettingsGroup {
            Button { showsHidden = true } label: {
                TVSettingsValueLabel(title: Text("Hidden Channels"), value: count > 0 ? Text(verbatim: count.formatted()) : Text("None"), link: true)
                    .tvSettingsControl("Hidden Channels", detail: "Channels you’ve hidden from this playlist. Open the list to show them again.")
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            Button { if isChanged { asksToReset = true } } label: {
                TVSettingsValueLabel(title: Text("Reset Sidebar"))
                    .opacity(isChanged ? 1 : 0.45)
                    .tvLiveSettingsInfo(TVSettingsRowInfo(key: "Reset Sidebar", title: Text("Reset Sidebar"),
                                                          detail: Text(verbatim: LiveSettingsCopy.reset)))
            }
            .buttonStyle(TVSettingsPaneRowStyle())
        }
        .padding(.top, 20)
    }

    private func refreshGuide() {
        guideAsked = true
        Task {
            await store.refreshGuide(playlistID)
            guideAsked = false
        }
    }

    private func refreshValue(_ refresh: LivePlaylistRefresh?) -> Text? {
        if refresh?.running == .channels { return Text(verbatim: LiveSettingsCopy.refreshingNow) }
        if refresh?.channelsProblem != nil { return problemValue }
        return refresh?.channelsReadAt.map { Text(verbatim: LiveSettingsCopy.when($0)) }
    }

    private func guideIsRefreshing(_ refresh: LivePlaylistRefresh?) -> Bool { guideAsked || refresh?.running == .guide }

    private func guideRefreshValue(_ refresh: LivePlaylistRefresh?) -> Text? {
        if guideIsRefreshing(refresh) { return Text(verbatim: LiveSettingsCopy.refreshingNow) }
        if refresh?.guideProblem != nil { return problemValue }
        return refresh?.guideReadAt.map { Text(verbatim: LiveSettingsCopy.when($0)) }
    }

    /// A refresh that didn't work, marked as a problem. Why is said under
    /// the rows.
    private var problemValue: Text {
        var mark = AttributedString("● ")
        mark.swiftUI.foregroundColor = .red
        return Text(mark + AttributedString(LiveSettingsCopy.refreshFailed))
    }

    /// What automatic refreshes do, then why either row's last one failed.
    private var refreshFooter: String {
        let refresh = store.refreshState(of: playlistID)
        let channels = refresh?.running == .channels ? nil : refresh?.channelsProblem
        let guide = guideIsRefreshing(refresh) ? nil : refresh?.guideProblem
        // One from another device that hasn't been read here has nothing
        // from before to fall back on.
        let hasExternal = store.externalGuide(of: playlistID).map { $0.readAt != .distantPast } ?? false
        return TVSettingsScope.footer(LiveSettingsCopy.autoRefresh, channels.map(LiveSettingsCopy.refreshFailure),
                                      guide.map { LiveSettingsCopy.guideRefreshFailure($0, hasExternal: hasExternal) })
    }

    /// What the playlist is called, when its account ends, how many streams it
    /// plays and its login. The two in the middle are as of the last refresh,
    /// and only inform, so they never take focus. Before the list has been read
    /// there's only an account that has ended to tell of, and an end that isn't
    /// known has no row.
    private func accountGroup(name: String) -> some View {
        let summary = store.summary(of: playlistID), problem = store.problem(with: playlistID)
        let end = LiveAccountEnd(expires: summary?.expires, isUnknown: summary?.isEndUnknown ?? true, problem: problem)
        let streams = summary?.maxConnections.flatMap { $0 > 0 ? $0 : nil }
        return TVSettingsGroup {
            Button { renames = true } label: {
                TVSettingsValueLabel(title: Text("Name"), value: Text(verbatim: name), link: true)
                    .tvSettingsControl("Name", detail: "What this playlist is called in Live.")
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            if let end {
                TVSettingsInfoRow(title: "Account Ends", value: LiveSettingsCopy.accountEnds(end), dot: end.isExpired ? .red : nil)
            }
            if let streams {
                TVSettingsInfoRow(title: "Streams at Once", value: streams.formatted())
            }
            Button { signsIn = true } label: {
                TVSettingsValueLabel(title: Text("Sign In Again"), link: true)
                    .tvSettingsControl("Sign In Again", detail: "Use another password or address for this playlist. Its favourites stay.")
            }
            .buttonStyle(TVSettingsPaneRowStyle())
        }
        .padding(.bottom, 12)
    }

    /// The guide's host and nothing more of its address.
    private func guideValue(_ guide: LiveExternalGuide?) -> Text {
        guard guide != nil else { return Text("None") }
        if let guideHost { return Text(verbatim: guideHost) }
        return Text("On")
    }
}

// MARK: - Hidden Channels

/// The channels hidden from a playlist one by one. A press shows one again,
/// and its row stays with an open eye until the page closes, so a press by
/// mistake is put right by another.
private struct TVLiveHiddenChannelsPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var listed: [LiveBroadcast] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = store.playlist(playlistID)?.name ?? ""
        let hidden = store.hiddenChannels(in: playlistID), count = store.hiddenChannelCount(in: playlistID)
        let rows = LiveHiddenRows.current(listed, hidden: hidden, in: store.listed)
        let categories = Dictionary(store.categories(in: playlistID, withPinned: true).map { ($0.id, $0) }) { first, _ in first }
        TVLiveSettingsPanePage(title: Text("Hidden Channels"), picture: .live(.playlist(id: playlistID))) {
            if !rows.isEmpty {
                TVSettingsGroup {
                    // Someone can hide a thousand: only the ones on screen
                    // are made.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { channel in
                            row(channel, category: channel.groupID.flatMap { categories[$0] }, playlist: name)
                        }
                    }
                }
                TVSettingsFooter(TVSettingsScope.footer(LiveSettingsCopy.hiddenChannels(of: name), LiveSettingsCopy.hiddenCategories))
            }
            TVSettingsGroup {
                // Dims with nothing left to show, and then a press does nothing.
                // It isn't disabled, which would take its focus away under the
                // press. How many there are is known before the list is read.
                Button { if count > 0 { store.showAllChannels(in: playlistID) } } label: {
                    TVSettingsValueLabel(title: Text(verbatim: TVLiveSidebarEditing.allTitle(showsAll: true)))
                        .opacity(count == 0 ? 0.45 : 1)
                        .tvLiveSettingsInfo(info("all", detail: Text("Shows every hidden channel again.")))
                }
                .buttonStyle(TVSettingsPaneRowStyle())
            }
            .padding(.top, 20)
            if count > 0 {
                if let words = LiveSettingsCopy.hiddenWaits(store.status(of: playlistID)) { TVSettingsFooter(words) }
            } else if rows.isEmpty {
                TVSettingsFooter(TVSettingsScope.footer(LiveSettingsCopy.howToHide, LiveSettingsCopy.hiddenCategories))
            }
        }
        .onExitCommand { dismiss() }
        .onAppear {
            store.open(playlistID)
            LivePlaylistCloudSync.shared.look()
        }
        // Its list may still be on the way, and another device can hide one.
        .onChange(of: rows, initial: true) { _, rows in listed = rows }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    private func row(_ channel: LiveBroadcast, category: LiveSidebarCategory?, playlist: String) -> some View {
        let isHidden = store.isHidden(channel.id)
        return Button {
            if isHidden {
                store.showChannel(channel.id)
            } else if store.hideChannel(channel.id) == nil, !store.canHideChannels {
                LiveToast.show(LiveSidebarModel.tooManyHidden)
            }
        } label: {
            HStack(spacing: 24) {
                TVSettingsValueLabel(title: Text(verbatim: store.name(of: channel)), subtitle: category.map { Text(verbatim: $0.name) })
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 30, weight: .medium))
                    .accessibilityHidden(true)
            }
            .tvLiveSettingsInfo(info(isHidden ? "hidden" : "shown.\(category?.isHidden == true).\(category?.name ?? "").\(playlist)", detail: detail(isHidden, category, playlist)))
        }
        .buttonStyle(TVSettingsPaneRowStyle())
        .accessibilityLabel(Text(verbatim: store.name(of: channel)))
        .accessibilityValue(Text(verbatim: TVLiveSidebarEditing.state(isHidden: isHidden)))
    }

    /// What a press does, then where the channel is again. One whose category
    /// is hidden too still isn't in the lists, so nothing is said of it.
    private func detail(_ isHidden: Bool, _ category: LiveSidebarCategory?, _ playlist: String) -> Text? {
        if isHidden { return Text("Press to show this channel again.") }
        guard let category, !category.isHidden else { return nil }
        return Text("Shown again in \(playlist) and in \(category.name).",
                    comment: "Settings > Live > a playlist > Hidden Channels. A playlist's name, then a category's")
    }

    /// The same title for every row, so only the words under it change.
    private func info(_ words: String, detail: Text?) -> TVSettingsRowInfo {
        TVSettingsRowInfo(key: "Hidden Channels", title: Text("Hidden Channels"), detail: detail, revision: words)
    }
}

/// Names a playlist.
private struct TVLiveRenamePlaylistPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = store.playlist(playlistID)?.name ?? ""
        TVLiveSettingsFormPage(title: Text("Name")) {
            TVSettingsGroup {
                TVSettingsInlineField(title: "Name") {
                    TextField(current, text: $name)
                        .textFieldStyle(.plain)
                }
            }
            TVSettingsGroup {
                Button {
                    store.rename(playlistID, to: name)
                    dismiss()
                } label: {
                    TVSettingsRowLabel(title: "Save")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                // A blank name would be ignored, and the page close as if it
                // had been taken.
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 20)
        }
        .onAppear { if name.isEmpty { name = current } }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }
}

// MARK: - External EPG

/// External EPG for one playlist: an XMLTV address the viewer adds, which is
/// never read for any other playlist and never shown again once saved.
private struct TVLiveExternalGuidePage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var model: LiveExternalGuideModel
    @State private var asksToRemove = false
    @Environment(\.dismiss) private var dismiss

    init(playlistID: String) {
        self.playlistID = playlistID
        _model = State(initialValue: LiveExternalGuideModel(playlistID: playlistID))
    }

    var body: some View {
        @Bindable var model = model
        let name = store.playlist(playlistID)?.name ?? ""
        let guide = store.externalGuide(of: playlistID)
        TVLiveSettingsFormPage(title: Text("External EPG")) {
            TVSettingsGroup {
                TVSettingsInlineField(title: "Address") {
                    TextField("https://" as String, text: $model.address)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .disabled(model.isReading)
            TVSettingsFooter(TVSettingsScope.footer(LiveSettingsCopy.externalGuide(for: name), guide.map(LiveSettingsCopy.status)))
            TVSettingsGroup {
                Button { model.save() } label: {
                    TVSettingsRowLabel(title: model.isReading ? Text("Reading Guide…") : Text("Save"), detail: nil)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .tvSettingsEnabled(model.canSave)
            }
            .padding(.top, 20)
            if let saveFooter { TVSettingsFooter(saveFooter) }
            if guide != nil {
                TVSettingsGroup {
                    Button { asksToRemove = true } label: {
                        TVSettingsRowLabel(title: "Remove External EPG")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                }
                .padding(.top, 20)
            }
        }
        .tvSystemAlert(verbatim: String(localized: "Remove External EPG?"), isPresented: $asksToRemove,
                       message: String(localized: "\(name) goes back to its own guide."),
                       buttons: [
                           .destructive("Remove External EPG") {
                               model.remove()
                               dismiss()
                           },
                           .cancel("Cancel"),
                       ])
        .onChange(of: model.isSaved) { _, saved in
            if saved { dismiss() }
        }
        .onDisappear { model.leave() }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    private var saveFooter: String? {
        if let failure = model.failure { return failure }
        return model.isReading ? String(localized: "Reading the guide. A large one can take a few minutes.") : nil
    }
}

// MARK: - Recording

/// Connects the playlist to its own Dispatcharr server to record there, or
/// says who it's connected as.
private struct TVLiveRecordingPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var model: LiveRecordingModel
    /// The username is filled in already, so the password is next.
    @FocusState private var secretFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(playlistID: String) {
        self.playlistID = playlistID
        _model = State(initialValue: LiveRecordingModel(playlistID: playlistID))
    }

    var body: some View {
        let link = store.recordingLink(of: playlistID)
        TVLiveSettingsFormPage(title: Text("live.settings.recording", comment: "Settings > Live > a playlist: recording on the viewer's own server, and its page's title")) {
            if let link, !link.needsSignIn { connected(link) } else {
                form
                if link != nil { disconnect }
            }
        }
        .defaultFocus($secretFocused, true)
        .onDisappear { model.leave() }
        .onChange(of: store.playlist(playlistID)) { model.follow() }
        .modifier(SignInPageHold(isSigningIn: link.map(\.needsSignIn) ?? true))
        .task { await model.look() }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    @ViewBuilder
    private func connected(_ link: LiveRecordingLink) -> some View {
        TVSettingsGroup {
            TVSettingsInfoRow(title: "Connected As", value: link.user)
            if link.access != .none {
                TVSettingsInfoRow(title: "live.recording.can", value: link.access == .record ? LiveSettingsCopy.recordAndWatch : LiveSettingsCopy.watchOnly)
            }
        }
        TVSettingsFooter(LiveSettingsCopy.recordingNotes(link))
        disconnect
    }

    @ViewBuilder
    private var disconnect: some View {
        TVSettingsGroup {
            Button { model.disconnect() } label: { TVSettingsRowLabel(title: "Disconnect") }
                .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
        }
        .padding(.top, 20)
        TVSettingsFooter(LiveSettingsCopy.recordingStays)
    }

    @ViewBuilder
    private var form: some View {
        @Bindable var model = model
        TVSettingsGroup {
            if model.usesKey {
                TVSettingsInlineField(title: "API Key") { SecureField("", text: $model.key).textFieldStyle(.plain).focused($secretFocused) }
            } else {
                TVSettingsInlineField(title: "Username") {
                    TextField("", text: $model.username).textFieldStyle(.plain).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TVSettingsInlineField(title: "Password") {
                    SecureField("", text: $model.password, prompt: Text("For Dispatcharr’s web page", comment: "Settings > Live > a playlist > Recording: in the empty Password box"))
                        .textFieldStyle(.plain)
                        .focused($secretFocused)
                }
            }
        }
        .disabled(model.isConnecting)
        TVSettingsGroup {
            Button { model.connect() } label: {
                TVSettingsRowLabel(title: model.isConnecting ? Text("Connecting…") : Text("Connect"), detail: nil)
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .tvSettingsEnabled(model.canConnect)
            Button { model.usesKey.toggle() } label: {
                TVSettingsRowLabel(title: model.usesKey ? Text("Use a Password Instead", comment: "Settings > Live > a playlist > Recording")
                                       : Text("Use an API Key Instead", comment: "Settings > Live > a playlist > Recording"), detail: nil)
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .tvSettingsEnabled(!model.isConnecting)
        }
        .padding(.top, 20)
        TVSettingsFooter(model.failure ?? LiveSettingsCopy.recordingHelp(usesKey: model.usesKey, isPlain: model.isPlain))
    }
}

// MARK: - Add Playlist

/// Add Playlist, and Sign In Again for a playlist that's already here: the
/// server, username and password, or a link in Server that fills all three.
///
/// It says that only live channels are added before anyone signs in, and
/// again beside what was found. `onDone` closes it: with the new playlist, or
/// nil when another profile took over.
struct TVLiveAddPlaylistPage: View {
    private let onDone: (LivePlaylist?) -> Void
    @State private var model: LiveAddPlaylistModel
    /// A link typed a letter at a time is only read once Server is left, so
    /// its password doesn't stay on show in the address.
    @FocusState private var serverFocused: Bool

    init(purpose: LiveAddPlaylistModel.Purpose = .add, onDone: @escaping (LivePlaylist?) -> Void) {
        self.onDone = onDone
        _model = State(initialValue: LiveAddPlaylistModel(purpose: purpose))
    }

    var body: some View {
        @Bindable var model = model
        let checking = model.phase == .checking
        TVLiveSettingsFormPage(title: model.purpose == .add ? Text("Add Playlist") : Text("Sign In Again")) {
            TVSettingsGroup {
                TVSettingsInlineField(title: "Server") {
                    TextField("Address or M3U link", text: $model.form.address)
                        .textFieldStyle(.plain)
                        .keyboardType(.URL)
                        .focused($serverFocused)
                        .onSubmit { model.addressSubmitted() }
                }
                TVSettingsInlineField(title: "Username") {
                    TextField("Required", text: $model.form.username)
                        .textFieldStyle(.plain)
                }
                TVSettingsInlineField(title: "Password") {
                    SecureField("Required", text: $model.form.password)
                        .textFieldStyle(.plain)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(checking)
            TVSettingsFooter(TVSettingsScope.footer(LiveSettingsCopy.m3uLink, LiveSettingsCopy.onlyLive))
            TVSettingsGroup {
                Button { model.signIn() } label: {
                    TVSettingsRowLabel(title: checking ? Text("Signing In…") : Text("Sign In"), detail: nil)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .tvSettingsEnabled(model.canSignIn)
            }
            .padding(.top, 20)
            if let note = model.failure ?? (model.isSlow ? LiveSettingsCopy.slowLogin : nil) {
                TVSettingsFooter(note)
            }
        }
        .navigationDestination(isPresented: showsFound) { TVLiveFoundPlaylistPage(model: model, onDone: onDone) }
        .onChange(of: model.form.address) { old, new in model.addressChanged(from: old, to: new) }
        // The keyboard closed without Done, and the row was then left.
        .onChange(of: serverFocused) { _, isFocused in
            if !isFocused { model.addressSubmitted() }
        }
        // Sign In Again ends here. A new playlist ends on what was found,
        // which is the page on show by then.
        .onChange(of: model.phase) { _, phase in
            if phase == .done, model.purpose != .add { onDone(nil) }
        }
        .modifier(SignInPageHold())
        .onDisappear { model.formDisappeared() }
        .liveSettingsOwner {
            model.scopeChanged()
            onDone(nil)
        }
    }

    /// What was found stays up while it's added. Once it has been, it goes
    /// in the same step as this page: a page under one that's still up
    /// can't close.
    private var showsFound: Binding<Bool> {
        Binding(get: { model.purpose == .add && (model.summary != nil || model.phase == .adding) },
                set: { if !$0 { model.foundDisappeared() } })
    }
}

/// What a login turned out to hold, before it's added.
private struct TVLiveFoundPlaylistPage: View {
    let model: LiveAddPlaylistModel
    let onDone: (LivePlaylist?) -> Void
    /// Kept on show while the page goes after adding.
    @State private var shown: LivePlaylistSummary?
    @FocusState private var addFocused: Bool

    var body: some View {
        @Bindable var model = model
        let summary = model.summary ?? shown
        let adding = model.phase == .adding
        TVLiveSettingsFormPage(title: Text("Add Playlist")) {
            TVSettingsGroup {
                TVSettingsInlineField(title: "Name") {
                    TextField(model.suggestedName, text: $model.name)
                        .textFieldStyle(.plain)
                }
            }
            .disabled(adding)
            if let summary {
                TVSettingsGroup {
                    TVSettingsInfoRow(title: "Live Channels", value: summary.channelCount.formatted())
                    TVSettingsInfoRow(title: "Categories", value: summary.groupCount.formatted())
                    if let end = LiveAccountEnd(expires: summary.expires, isUnknown: summary.isEndUnknown) {
                        TVSettingsInfoRow(title: "Account Ends", value: LiveSettingsCopy.accountEnds(end))
                    }
                    if let streams = summary.maxConnections, streams > 0 {
                        TVSettingsInfoRow(title: "Streams at Once", value: streams.formatted())
                    }
                }
                .padding(.top, 20)
                TVSettingsFooter(LiveSettingsCopy.onlyLive)
            }
            TVSettingsGroup {
                Button { model.add() } label: {
                    TVSettingsRowLabel(title: adding ? Text("Adding…") : Text("Add to Live"), detail: nil)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .focused($addFocused)
                .disabled(model.summary == nil)
            }
            .padding(.top, 20)
            if let failure = model.failure { TVSettingsFooter(failure) }
        }
        .defaultFocus($addFocused, true)
        .onChange(of: model.summary, initial: true) { _, summary in
            if let summary { shown = summary }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .done { onDone(model.added) }
        }
        .liveSettingsOwner {
            model.scopeChanged()
            onDone(nil)
        }
    }
}

// MARK: - From Live's sidebar

extension View {
    /// Opens Add Playlist over this page: the one way in for Live's sidebar,
    /// with the same form Settings > Live opens. `onAdded` gets the playlist
    /// once it's been added; closing without adding calls nothing.
    func liveAddPlaylist(isPresented: Binding<Bool>, onAdded: @escaping (LivePlaylist) -> Void = { _ in }) -> some View {
        fullScreenCover(isPresented: isPresented) {
            NavigationStack {
                TVLiveAddPlaylistPage { playlist in
                    isPresented.wrappedValue = false
                    if let playlist { onAdded(playlist) }
                }
            }
        }
    }
}
#endif
