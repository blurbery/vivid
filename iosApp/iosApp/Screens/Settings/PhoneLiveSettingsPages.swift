#if os(iOS)
import SwiftUI
import UIKit

extension SettingsView {
    /// Settings > Live: the switch for Vivid's own Live, then the playlists
    /// that add live TV channels to it.
    ///
    /// The switch is the setting Customise Tab Bar used to hold, so anyone
    /// with Live on keeps it. The playlists are a group of their own, and
    /// nothing of them is read until Live is on and this page is open.
    struct LivePage: View {
        @AppStorage private var showsLive: Bool

        init() {
            _showsLive = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: Text(verbatim: LiveSettingsCopy.title), subtitle: Text("Channels and playlists"),
                                                            systemImage: LiveSettingsCopy.symbol)) {
                HomeSettingsGroup(footer: HomeSettingsCopy.footer(LiveSettingsCopy.liveSwitch, HomeSettingsCopy.synced)) {
                    Toggle(isOn: $showsLive) { Text(verbatim: LiveSettingsCopy.title) }
                        .homeSettingsRow()
                }
                if showsLive { LivePlaylistsGroup() }
            }
            .settingsLiveStage(.channels)
        }
    }
}

/// The playlists on this device, and the way to add one.
private struct LivePlaylistsGroup: View {
    @State private var store = LivePlaylistStore.shared
    @State private var addsPlaylist = false

    var body: some View {
        let playlists = store.playlists
        let footer = HomeSettingsCopy.footer(LiveSettingsCopy.playlists, HomeSettingsCopy.synced)
        HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Playlists"), footer: footer) {
            ForEach(Array(playlists.enumerated()), id: \.element.id) { index, playlist in
                NavigationLink { LivePlaylistPage(playlistID: playlist.id) } label: {
                    SettingsPanelRow(title: Text(verbatim: playlist.name), value: value(for: playlist),
                                     separatorInset: index == 0 ? nil : 16) { EmptyView() }
                }
            }
            Button { addsPlaylist = true } label: {
                SettingsPanelRow(title: Text("Add Playlist"), separatorInset: playlists.isEmpty ? nil : 16) { EmptyView() }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .navigationDestination(isPresented: $addsPlaylist) {
            LiveAddPlaylistPage { _ in addsPlaylist = false }
        }
        // The saved lists, for their counts. One that's a day old is read
        // again, as Live's own sidebar would.
        .task(id: playlists.map(\.id)) {
            for playlist in playlists { store.open(playlist.id) }
        }
    }

    private func value(for playlist: LivePlaylist) -> Text? {
        if let summary = store.summary(of: playlist.id) { return Text(verbatim: LiveSettingsCopy.channels(summary.channelCount)) }
        if case .failed(.wrongLogin) = store.status(of: playlist.id) { return Text("Needs sign-in") }
        return nil
    }
}

// MARK: - One playlist

/// A playlist's own settings: its name and account, refresh, its external
/// guide, what's hidden from it and removing it.
struct LivePlaylistPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    /// Refresh EPG was pressed and hasn't finished: it reads the channels
    /// first, and its own row says so from the press.
    @State private var guideAsked = false
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var signsIn = false
    @State private var asksToRemove = false
    @State private var asksToReset = false
    @State private var guideHost: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = store.playlist(playlistID)?.name ?? ""
        let guide = store.externalGuide(of: playlistID)
        let refresh = store.refreshState(of: playlistID)
        let isBusy = refresh?.running != nil || guideAsked
        HomeSettingsContent(header: SettingsPageHeader(title: Text(verbatim: name), subtitle: Text(verbatim: ""),
                                                        systemImage: LiveSettingsCopy.symbol)) {
            accountGroup(name: name)
            HomeSettingsGroup(footer: refreshFooter) {
                // Each row says how its own refresh is going.
                Button { Task { await store.refresh(playlistID) } } label: {
                    LiveSettingsValueRow(title: Text("Refresh Playlist"), value: refreshValue(refresh),
                                         hasProblem: refresh?.running != .channels && refresh?.channelsProblem != nil)
                }
                .disabled(isBusy)
                Button(action: refreshGuide) {
                    LiveSettingsValueRow(title: Text("Refresh EPG"), value: guideRefreshValue(refresh),
                                         hasProblem: !guideIsRefreshing(refresh) && refresh?.guideProblem != nil, divided: true)
                }
                .disabled(isBusy)
                LabeledContent {
                    Picker("Auto Refresh", selection: Binding(get: { store.refreshInterval(of: playlistID) },
                                                                set: { store.setRefreshInterval($0, of: playlistID) })) {
                        ForEach(LiveRefreshInterval.allCases, id: \.self) { Text(verbatim: LiveSettingsCopy.title($0)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(SettingsStagePalette.secondary)
                } label: {
                    Text("Auto Refresh").font(.system(size: 17, weight: .medium))
                }
                .homeSettingsRow(divided: true)
                NavigationLink { LiveExternalGuidePage(playlistID: playlistID) } label: {
                    SettingsPanelRow(title: Text("External EPG"), value: guideValue(guide), separatorInset: 16) { EmptyView() }
                }
            }
            if store.offersRecording(playlistID) {
                HomeSettingsGroup(footer: LiveSettingsCopy.recordingRow) {
                    NavigationLink { LiveRecordingPage(playlistID: playlistID) } label: {
                        SettingsPanelRow(title: recordingTitle, value: Text(verbatim: LiveSettingsCopy.recordingValue(store.recordingLink(of: playlistID))), separatorInset: nil) { EmptyView() }
                    }
                }
            }
            sidebarGroup(name: name)
            HomeSettingsGroup {
                Button(role: .destructive) { asksToRemove = true } label: {
                    Text("Remove Playlist")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .homeSettingsRow()
                }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .navigationDestination(isPresented: $signsIn) {
            LiveAddPlaylistPage(purpose: .signIn(playlistID: playlistID)) { _ in signsIn = false }
        }
        .alert("Name", isPresented: $renaming) {
            TextField("Name", text: $nameDraft)
            Button("Save") { store.rename(playlistID, to: nameDraft) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove Playlist?", isPresented: $asksToRemove, titleVisibility: .visible) {
            Button("Remove Playlist", role: .destructive) {
                LiveExternalGuideHosts.forget(playlistID)
                store.remove(playlistID)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: LiveSettingsCopy.removal(of: name))
        }
        .settingsLiveStage(.playlist(id: playlistID))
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

    /// What's hidden from this playlist's lists, and the way back to how it
    /// came. Categories are shown again in Live, in Edit Sidebar.
    private func sidebarGroup(name: String) -> some View {
        let hidden = store.hiddenChannelCount(in: playlistID), isChanged = store.isSidebarChanged(playlistID)
        return HomeSettingsGroup(footer: LiveSettingsCopy.reset) {
            NavigationLink { LiveHiddenChannelsPage(playlistID: playlistID) } label: {
                SettingsPanelRow(title: Text("Hidden Channels", comment: "Settings > Live: the channels hidden from a playlist"),
                                 value: hidden == 0 ? Text("None") : Text(verbatim: hidden.formatted()), separatorInset: nil) { EmptyView() }
            }
            Button { asksToReset = true } label: {
                Text("Reset Sidebar", comment: "Settings > Live: shows everything on a playlist again, in the playlist's own order")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(SettingsStagePalette.ink)
                    .homeSettingsRow(divided: true)
            }
            .disabled(!isChanged)
            .opacity(isChanged ? 1 : 0.45)
            // On the row itself, so where the question opens from a button
            // it points at this one.
            .confirmationDialog("Reset Sidebar?", isPresented: $asksToReset, titleVisibility: .visible) {
                Button("Reset Sidebar", role: .destructive) { store.resetSidebar(playlistID) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: LiveSettingsCopy.resetQuestion(of: name))
            }
        }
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
        if refresh?.channelsProblem != nil { return Text(verbatim: LiveSettingsCopy.refreshFailed) }
        return refresh?.channelsReadAt.map { Text(verbatim: LiveSettingsCopy.when($0)) }
    }

    private func guideIsRefreshing(_ refresh: LivePlaylistRefresh?) -> Bool { guideAsked || refresh?.running == .guide }

    private func guideRefreshValue(_ refresh: LivePlaylistRefresh?) -> Text? {
        if guideIsRefreshing(refresh) { return Text(verbatim: LiveSettingsCopy.refreshingNow) }
        if refresh?.guideProblem != nil { return Text(verbatim: LiveSettingsCopy.refreshFailed) }
        return refresh?.guideReadAt.map { Text(verbatim: LiveSettingsCopy.when($0)) }
    }

    /// What automatic refreshes do, then why either row's last one failed.
    private var refreshFooter: String {
        let refresh = store.refreshState(of: playlistID)
        let channels = refresh?.running == .channels ? nil : refresh?.channelsProblem
        let guide = guideIsRefreshing(refresh) ? nil : refresh?.guideProblem
        // One from another device that hasn't been read here has nothing
        // from before to fall back on.
        let hasExternal = store.externalGuide(of: playlistID).map { $0.readAt != .distantPast } ?? false
        return HomeSettingsCopy.footer(LiveSettingsCopy.autoRefresh, channels.map(LiveSettingsCopy.refreshFailure),
                                       guide.map { LiveSettingsCopy.guideRefreshFailure($0, hasExternal: hasExternal) })
    }

    /// What the playlist is called, when its account ends, how many streams it
    /// plays and its login. The two in the middle are as of the last refresh.
    /// Before the list has been read there's only an account that has ended to
    /// tell of. An end that isn't known has no row.
    private func accountGroup(name: String) -> some View {
        let summary = store.summary(of: playlistID), problem = store.problem(with: playlistID)
        let end = LiveAccountEnd(expires: summary?.expires, isUnknown: summary?.isEndUnknown ?? true, problem: problem)
        let streams = summary?.maxConnections.flatMap { $0 > 0 ? $0 : nil }
        return HomeSettingsGroup {
            Button {
                nameDraft = name
                renaming = true
            } label: {
                SettingsPanelRow(title: Text("Name"), value: Text(verbatim: name), separatorInset: nil) { EmptyView() }
            }
            if let end {
                LabeledContent("Account Ends") {
                    HStack(spacing: 6) {
                        // A problem, as Requests marks one.
                        if end.isExpired {
                            Circle().fill(Color.red).frame(width: 8, height: 8).accessibilityHidden(true)
                        }
                        Text(verbatim: LiveSettingsCopy.accountEnds(end))
                    }
                    .foregroundStyle(SettingsStagePalette.secondary)
                }
                .homeSettingsRow(divided: true)
            }
            if let streams {
                LabeledContent("Streams at Once") {
                    Text(verbatim: streams.formatted()).foregroundStyle(SettingsStagePalette.secondary)
                }
                .homeSettingsRow(divided: true)
            }
            Button { signsIn = true } label: {
                SettingsPanelRow(title: Text("Sign In Again"), separatorInset: 16) { EmptyView() }
            }
        }
    }

    /// The guide's host and nothing more of its address.
    private func guideValue(_ guide: LiveExternalGuide?) -> Text {
        guard guide != nil else { return Text("None") }
        if let guideHost { return Text(verbatim: guideHost) }
        return Text("On")
    }
}

// MARK: - Hidden Channels

/// The channels hidden one by one from a playlist. A press on one shows it
/// again, and it stays listed with its eye open until the page is left, so a
/// press by mistake is put right by another.
private struct LiveHiddenChannelsPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var listed: [LiveBroadcast] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hidden = store.hiddenChannels(in: playlistID)
        let rows = LiveHiddenRows.current(listed, hidden: hidden, in: store.listed)
        let categories = Dictionary(store.categories(in: playlistID, withPinned: true).map { ($0.id, $0.name) }) { first, _ in first }
        HomeSettingsContent(header: SettingsPageHeader(title: Text("Hidden Channels", comment: "Settings > Live: the channels hidden from a playlist"),
                                                        subtitle: Text(verbatim: ""), systemImage: LiveSettingsCopy.symbol)) {
            if !rows.isEmpty {
                HomeSettingsGroup(footer: HomeSettingsCopy.footer(LiveSettingsCopy.hiddenChannels(of: store.playlist(playlistID)?.name ?? ""),
                                                                  LiveSettingsCopy.hiddenCategories)) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, channel in
                            row(channel, category: channel.groupID.flatMap { categories[$0] }, divided: index > 0)
                        }
                    }
                }
            }
            HomeSettingsGroup(footer: footer(hasRows: !rows.isEmpty)) {
                Button { store.showAllChannels(in: playlistID) } label: {
                    Text("Show All", comment: "Live: shows every hidden category or channel of a playlist again")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(SettingsStagePalette.ink)
                        .homeSettingsRow()
                }
                // Known before the list has been read.
                .disabled(store.hiddenChannelCount(in: playlistID) == 0)
                .opacity(store.hiddenChannelCount(in: playlistID) == 0 ? 0.45 : 1)
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .onAppear {
            store.open(playlistID)
            LivePlaylistCloudSync.shared.look()
        }
        // One that's hidden on another device meanwhile joins them.
        .onChange(of: rows, initial: true) { _, rows in listed = rows }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    /// Under Show All: why those hidden aren't listed yet, or how to hide one.
    private func footer(hasRows: Bool) -> String? {
        if store.hiddenChannelCount(in: playlistID) > 0 { return LiveSettingsCopy.hiddenWaits(store.status(of: playlistID)) }
        return hasRows ? nil : HomeSettingsCopy.footer(LiveSettingsCopy.howToHide, LiveSettingsCopy.hiddenCategories)
    }

    private func row(_ channel: LiveBroadcast, category: String?, divided: Bool) -> some View {
        let isHidden = store.isHidden(channel.id)
        return Button {
            if isHidden {
                store.showChannel(channel.id)
            } else if store.hideChannel(channel.id) == nil, !store.canHideChannels {
                LiveToast.show(LiveSidebarModel.tooManyHidden, low: true)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 20))
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: store.name(of: channel)).font(.system(size: 17, weight: .medium))
                    if let category {
                        Text(verbatim: category).font(.system(size: 13)).foregroundStyle(SettingsStagePalette.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(SettingsStagePalette.ink)
            .homeSettingsRow(divided: divided)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: LiveTouchSidebarWords.state(isHidden: isHidden)))
    }
}

/// A row with a value and no chevron, for a row that acts where it is.
private struct LiveSettingsValueRow: View {
    let title: Text
    var value: Text?
    /// Marks the value as a problem, as Requests marks one.
    var hasProblem = false
    var divided = false

    var body: some View {
        HStack(spacing: 12) {
            title
                .font(.system(size: 17, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasProblem {
                Circle().fill(Color.red).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            if let value {
                value.font(.system(size: 17)).foregroundStyle(SettingsStagePalette.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(SettingsStagePalette.ink)
        .homeSettingsRow(divided: divided)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - External EPG

/// External EPG for one playlist: an XMLTV address the viewer adds, which is
/// never read for any other playlist and never shown again once saved.
struct LiveExternalGuidePage: View {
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
        HomeSettingsContent(header: SettingsPageHeader(title: "External EPG", subtitle: "", systemImage: LiveSettingsCopy.symbol)) {
            HomeSettingsGroup(footer: HomeSettingsCopy.footer(LiveSettingsCopy.externalGuide(for: name),
                                                              guide.map(LiveSettingsCopy.status))) {
                LabeledContent("Address") {
                    TextField("Address", text: $model.address, prompt: Text(verbatim: "https://"))
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .multilineTextAlignment(.trailing)
                        .onSubmit { model.save() }
                }
                .homeSettingsRow()
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(model.isReading)
            HomeSettingsGroup(footer: saveFooter) {
                Button { model.save() } label: {
                    (model.isReading ? Text("Reading Guide…") : Text("Save"))
                        .foregroundStyle(.white)
                        .homeSettingsRow()
                }
                .disabled(!model.canSave)
                .opacity(model.canSave || model.isReading ? 1 : 0.45)
            }
            if guide != nil {
                HomeSettingsGroup {
                    Button(role: .destructive) { asksToRemove = true } label: {
                        Text("Remove External EPG")
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                            .homeSettingsRow()
                    }
                }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .confirmationDialog("Remove External EPG?", isPresented: $asksToRemove, titleVisibility: .visible) {
            Button("Remove External EPG", role: .destructive) {
                model.remove()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(name) goes back to its own guide.")
        }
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
private struct LiveRecordingPage: View {
    let playlistID: String
    @State private var store = LivePlaylistStore.shared
    @State private var model: LiveRecordingModel
    @Environment(\.dismiss) private var dismiss

    init(playlistID: String) {
        self.playlistID = playlistID
        _model = State(initialValue: LiveRecordingModel(playlistID: playlistID))
    }

    var body: some View {
        let link = store.recordingLink(of: playlistID)
        HomeSettingsContent(header: SettingsPageHeader(title: Text("live.settings.recording", comment: "Settings > Live > a playlist: recording on the viewer's own server, and its page's title"),
                                                        subtitle: Text(verbatim: ""), systemImage: LiveSettingsCopy.symbol)) {
            if let link, !link.needsSignIn { connected(link) } else {
                form
                if link != nil { disconnect }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .onDisappear { model.leave() }
        .onChange(of: store.playlist(playlistID)) { model.follow() }
        .modifier(SignInPageHold(isSigningIn: link.map(\.needsSignIn) ?? true))
        .task { await model.look() }
        .liveSettingsOwner(of: playlistID) { dismiss() }
    }

    @ViewBuilder
    private func connected(_ link: LiveRecordingLink) -> some View {
        HomeSettingsGroup(footer: LiveSettingsCopy.recordingNotes(link)) {
            LabeledContent { Text(verbatim: link.user) } label: { Text("Connected As", comment: "Settings > Live > a playlist > Recording: the user on the server") }
                .homeSettingsRow()
            if link.access != .none {
                LabeledContent { Text(verbatim: link.access == .record ? LiveSettingsCopy.recordAndWatch : LiveSettingsCopy.watchOnly) } label: {
                    Text("live.recording.can", comment: "Settings > Live > a playlist > Recording: what this user can do, before Record and Watch or Watch Only")
                }
                .homeSettingsRow(divided: true)
            }
        }
        disconnect
    }

    private var disconnect: some View {
        HomeSettingsGroup(footer: LiveSettingsCopy.recordingStays) {
            Button(role: .destructive) { model.disconnect() } label: {
                Text("Disconnect")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .homeSettingsRow()
            }
        }
    }

    @ViewBuilder
    private var form: some View {
        @Bindable var model = model
        HomeSettingsGroup {
            if model.usesKey {
                LabeledContent { SecureField("API Key", text: $model.key).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit { model.connect() } } label: {
                    Text("API Key", comment: "Settings > Live > a playlist > Recording: a key from the viewer's own server")
                }
                .homeSettingsRow()
            } else {
                LabeledContent("Username") { TextField("Username", text: $model.username).multilineTextAlignment(.trailing).textContentType(.username).submitLabel(.next) }
                    .homeSettingsRow()
                LabeledContent("Password") {
                    SecureField("Password", text: $model.password, prompt: Text("For Dispatcharr’s web page", comment: "Settings > Live > a playlist > Recording: in the empty Password box"))
                        .multilineTextAlignment(.trailing).textContentType(.password).submitLabel(.done).onSubmit { model.connect() }
                }
                .homeSettingsRow(divided: true)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(model.isConnecting)
        HomeSettingsGroup(footer: model.failure ?? LiveSettingsCopy.recordingHelp(usesKey: model.usesKey, isPlain: model.isPlain)) {
            Button { model.connect() } label: {
                (model.isConnecting ? Text("Connecting…") : Text("Connect"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SettingsStagePalette.ink)
                    .frame(maxWidth: .infinity)
                    .homeSettingsRow()
            }
            .disabled(!model.canConnect)
            .opacity(model.canConnect || model.isConnecting ? 1 : 0.45)
        }
        HomeSettingsGroup {
            Button { model.usesKey.toggle() } label: {
                Group {
                    if model.usesKey { Text("Use a Password Instead", comment: "Settings > Live > a playlist > Recording") } else { Text("Use an API Key Instead", comment: "Settings > Live > a playlist > Recording") }
                }
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(SettingsStagePalette.ink)
                .homeSettingsRow()
            }
            .disabled(model.isConnecting)
        }
    }
}

// MARK: - Add Playlist

/// Add Playlist, and Sign In Again for a playlist that's already here: the
/// server, username and password, or a pasted link that fills all three.
///
/// It says that only live channels are added before anyone signs in, and
/// again beside what was found. `onDone` closes it: with the new playlist, or
/// nil when another profile took over.
struct LiveAddPlaylistPage: View {
    private enum Field: Hashable {
        case server, username, password
    }

    private let onDone: (LivePlaylist?) -> Void
    @State private var model: LiveAddPlaylistModel
    @FocusState private var field: Field?

    init(purpose: LiveAddPlaylistModel.Purpose = .add, onDone: @escaping (LivePlaylist?) -> Void) {
        self.onDone = onDone
        _model = State(initialValue: LiveAddPlaylistModel(purpose: purpose))
    }

    private var title: Text { model.purpose == .add ? Text("Add Playlist") : Text("Sign In Again") }

    var body: some View {
        @Bindable var model = model
        let checking = model.phase == .checking
        HomeSettingsContent(header: SettingsPageHeader(title: title, subtitle: Text(verbatim: ""), systemImage: LiveSettingsCopy.symbol)) {
            HomeSettingsGroup(footer: HomeSettingsCopy.footer(LiveSettingsCopy.m3uLink, LiveSettingsCopy.onlyLive)) {
                LabeledContent("Server") {
                    TextField("Server", text: $model.form.address, prompt: Text("Address or M3U link"))
                        .keyboardType(.URL)
                        .submitLabel(.next)
                        .multilineTextAlignment(.trailing)
                        .focused($field, equals: .server)
                        .onSubmit {
                            model.addressSubmitted()
                            field = .username
                        }
                }
                .homeSettingsRow()
                LabeledContent("Username") {
                    TextField("Username", text: $model.form.username, prompt: Text("Required"))
                        // Marked with the password, or iOS still sees a login.
                        .textContentType(.oneTimeCode)
                        .submitLabel(.next)
                        .multilineTextAlignment(.trailing)
                        .focused($field, equals: .username)
                        .onSubmit { field = .password }
                }
                .homeSettingsRow(divided: true)
                LabeledContent("Password") {
                    SecureField("Password", text: $model.form.password, prompt: Text("Required"))
                        // Not a login for Passwords to keep: iOS would offer
                        // to save it to iCloud beside the media server's own.
                        .textContentType(.oneTimeCode)
                        .submitLabel(.go)
                        .multilineTextAlignment(.trailing)
                        .focused($field, equals: .password)
                        .onSubmit { model.signIn() }
                }
                .homeSettingsRow(divided: true)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(checking)
            HomeSettingsGroup(footer: model.failure ?? (model.isSlow ? LiveSettingsCopy.slowLogin : nil)) {
                Button(action: pasteLink) {
                    Text("Paste Link").foregroundStyle(.white).homeSettingsRow()
                }
                .disabled(checking)
                Button { model.signIn() } label: {
                    (checking ? Text("Signing In…") : Text("Sign In"))
                        .foregroundStyle(.white)
                        .homeSettingsRow(divided: true)
                }
                .disabled(!model.canSignIn)
                .opacity(model.canSignIn || checking ? 1 : 0.45)
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .navigationDestination(isPresented: showsFound) { LiveFoundPlaylistPage(model: model, onDone: onDone) }
        .onChange(of: model.form.address) { old, new in model.addressChanged(from: old, to: new) }
        // A link typed a letter at a time is read once Server is left.
        .onChange(of: field) { old, _ in
            if old == .server { model.addressSubmitted() }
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

    /// Only ever read when Paste Link is pressed, and only for a link.
    private func pasteLink() {
        let text = UIPasteboard.general.string ?? ""
        if !model.takeLink(text) { model.refuseLink(text) }
    }
}

/// What a login turned out to hold, before it's added.
private struct LiveFoundPlaylistPage: View {
    let model: LiveAddPlaylistModel
    let onDone: (LivePlaylist?) -> Void
    /// Kept on show while the page slides away after adding.
    @State private var shown: LivePlaylistSummary?

    var body: some View {
        @Bindable var model = model
        let summary = model.summary ?? shown
        let adding = model.phase == .adding
        HomeSettingsContent(header: SettingsPageHeader(title: "Add Playlist", subtitle: "", systemImage: LiveSettingsCopy.symbol)) {
            HomeSettingsGroup {
                LabeledContent("Name") {
                    // The name it gets if nothing is typed, so it reads as a value.
                    TextField("Name", text: $model.name,
                              prompt: Text(verbatim: model.suggestedName).foregroundStyle(SettingsStagePalette.secondary))
                        .submitLabel(.done)
                        .multilineTextAlignment(.trailing)
                }
                .homeSettingsRow()
            }
            .disabled(adding)
            if let summary {
                HomeSettingsGroup(footer: LiveSettingsCopy.onlyLive) {
                    fact("Live Channels", summary.channelCount.formatted())
                    fact("Categories", summary.groupCount.formatted(), divided: true)
                    if let end = LiveAccountEnd(expires: summary.expires, isUnknown: summary.isEndUnknown) {
                        fact("Account Ends", LiveSettingsCopy.accountEnds(end), divided: true)
                    }
                    if let streams = summary.maxConnections, streams > 0 {
                        fact("Streams at Once", streams.formatted(), divided: true)
                    }
                }
            }
            HomeSettingsGroup(footer: model.failure) {
                Button { model.add() } label: {
                    (adding ? Text("Adding…") : Text("Add to Live"))
                        .foregroundStyle(.white)
                        .homeSettingsRow()
                }
                .disabled(model.summary == nil)
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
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

    private func fact(_ title: LocalizedStringKey, _ value: String, divided: Bool = false) -> some View {
        LabeledContent(title) {
            Text(verbatim: value).foregroundStyle(SettingsStagePalette.secondary)
        }
        .homeSettingsRow(divided: divided)
    }
}

// MARK: - From Live's sidebar

extension View {
    /// Opens Add Playlist over this page: the one way in for Live's sidebar,
    /// with the same form Settings > Live opens. `onAdded` gets the playlist
    /// once it's been added; closing without adding calls nothing.
    func liveAddPlaylist(isPresented: Binding<Bool>, onAdded: @escaping (LivePlaylist) -> Void = { _ in }) -> some View {
        sheet(isPresented: isPresented) {
            NavigationStack {
                LiveAddPlaylistPage { playlist in
                    isPresented.wrappedValue = false
                    if let playlist { onAdded(playlist) }
                }
                .toolbar { LiveAddPlaylistClose { isPresented.wrappedValue = false } }
            }
            .environment(\.colorScheme, .dark)
            .tint(.white)
        }
    }
}

/// Settings' own Close button, which has glass of its own, so iOS 26 adds
/// none behind it.
private struct LiveAddPlaylistClose: ToolbarContent {
    let action: () -> Void

    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: action) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .vividGlass(in: Circle(), interactive: true)
            }
            .accessibilityLabel("Close")
        }
    }
}
#endif
