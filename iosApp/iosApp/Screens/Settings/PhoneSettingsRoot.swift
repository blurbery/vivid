import SwiftUI

/// Settings on iPhone and iPad: profiles, then a row for each settings
/// page. Apple TV uses `TVSettingsView`, so this draws nothing there.
struct SettingsView: View {
    #if os(iOS)
    // Not private: the iPhone overview in PhoneSettingsOverview.swift uses them.
    @State var model = SettingsViewModel()
    @State var unsentReports = 0
    @State var editor: PhoneSavedProfilesScreen.EditorTarget?
    var miniature: SettingsMiniatureModel { .shared }
    @State var overviewScroll = SettingsOverviewScroll()
    @State var searchText = ""
    @FocusState var searchFocused: Bool
    /// The page open in the iPad's own stack; see `SettingsFirstPage`.
    @State var splitPath: [SettingsSplitSelection] = []
    /// Counts choices in the iPad sidebar, so choosing the open page again resets it.
    @State var splitChoice = 0
    @Environment(\.settingsClose) var settingsClose
    @Environment(\.duoSideStrip) var duoSideStrip
    /// The page open in the stack around Settings, or nil on iPad, where
    /// Settings has its own stack.
    private var path: Binding<[SettingsSplitSelection]>?
    var onFirstPageVisible: (Bool) -> Void = { _ in }

    init(path: Binding<[SettingsSplitSelection]>, onFirstPageVisible: @escaping (Bool) -> Void) {
        self.path = path
        self.onFirstPageVisible = onFirstPageVisible
    }
    #endif

    init() {}

    var body: some View {
        #if os(iOS)
        // iPad has the sidebar; iPhone and the iPhone Duo have the stage.
        if UIDevice.current.userInterfaceIdiom == .pad {
            splitOverview
        } else {
            stagedOverview
        }
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
extension SettingsView {
    private var overview: some View {
        List {
            Text("Settings")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .modifier(CentredOnPad())
                .settingsPageHeaderRow()
            // Beside the Duo's side strip only the Profiles row shows, and
            // only when there's more than one profile to switch or arrange.
            if duoSideStrip == nil || TVSavedAccountStore.shared.accounts.count > 1 {
                Section {
                    PhoneSettingsProfileRows(openEditor: openEditor, profilesOnly: duoSideStrip != nil)
                } header: { PhoneSettingsSectionHeader("Profiles") }
            }
            // General and Home, what plays, where it comes from, then the
            // app itself. Only the first group carries the heading.
            Section {
                OverviewRow(title: "General", icon: .symbol("gearshape")) { GeneralPage() }
                OverviewRow(title: "Home", icon: .symbol("house")) { HomePage() }
            } header: { PhoneSettingsSectionHeader("Settings") }
            Section {
                OverviewRow(title: "Playback", icon: .symbol("play.rectangle")) { PlaybackPage(model: model) }
                OverviewRow(title: "Subtitles", icon: .symbol("captions.bubble")) { SubtitlesPage(model: model) }
                OverviewRow(title: "Downloads", icon: .symbol("arrow.down.circle")) { DownloadsSettingsView() }
            }
            Section {
                OverviewRow(title: "Servers", icon: .symbol("server.rack")) { ServersPage(model: model) }
                OverviewRow(title: "Requests", icon: .symbol("tray.and.arrow.down")) { RequestsPage() }
                OverviewRow(title: "Plugins", icon: .symbol("puzzlepiece.extension")) { PluginsSettingsView() }
            }
            Section {
                OverviewRow(title: "Diagnostics", value: unsentReports == 0 ? nil : Text("\(unsentReports) new"),
                            icon: .symbol("stethoscope")) {
                    DiagnosticsSettingsView()
                }
                OverviewRow(title: "About", icon: .asset("AboutInfoIcon")) { AboutSettingsView() }
            }
            VividCopyrightFooter()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .settingsListChrome()
        .navigationTitle("")
        .environment(\.colorScheme, .dark)
        .overlay { duoProfileStrip }
        .modifier(PhoneSavedProfilesSync(isActive: duoSideStrip == nil))
        .navigationDestination(item: $editor) { target in
            PhoneSavedProfilesScreen.AccountEditor(accountID: target.accountID)
        }
        .task { await model.load() }
        .task { await countUnsentReports() }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            Task { await countUnsentReports() }
        }
    }

    /// Beside the Duo's side status bar, the profiles sit in a glass strip
    /// there instead of in the list.
    @ViewBuilder
    var duoProfileStrip: some View {
        if let strip = duoSideStrip {
            PhoneSavedProfilesScreen.AccountCards(layout: .strip, openEditor: openEditor)
                .frame(width: 2 * PhoneDuo.ControlCorner.centreFromEdge)
                .padding(.top, strip.controlsTop + PhoneDuo.stripControlWidth + 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: strip.edge == .trailing ? .topTrailing : .topLeading)
                .ignoresSafeArea()
        }
    }

    func openEditor(_ accountID: String?) {
        (path ?? $splitPath).wrappedValue = [accountID.map(SettingsSplitSelection.account) ?? .addProfile]
    }

    func countUnsentReports() async {
        unsentReports = await Task.detached(priority: .utility) {
            AppHealthSendState.unsent(in: AppHealthStore.shared.reports()).count
        }.value
    }
}

/// On iPad, centres the overview's heading and Profiles label in the
/// settings column. iPhone keeps them at the leading edge.
private struct CentredOnPad: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}

/// One overview row: an icon tile and the page name on one line, with a
/// value at the trailing edge when the page has something to report.
private struct OverviewRow<Destination: View>: View {
    enum Icon {
        case symbol(String)
        case asset(String)
    }

    let title: LocalizedStringKey
    var value: Text?
    let icon: Icon
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                tile
                Text(title).font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    value.foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 16))
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Group {
            switch icon {
            case .symbol(let name):
                Image(systemName: name).font(.body.weight(.medium))
            case .asset(let name):
                Image(name).renderingMode(.template).resizable().scaledToFit().padding(9)
            }
        }
        .frame(width: 42, height: 42)
        .background(.white.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

// MARK: - Servers

extension SettingsView {
    /// The connected server for this profile, which can be renamed for the
    /// profile, and the way to the full server list.
    struct ServersPage: View {
        let model: SettingsViewModel
        @State private var accounts = TVSavedAccountStore.shared
        @State private var renaming = false
        @State private var nameDraft = ""
        @State private var renameFailed = false

        private var account: TVSavedAccount? { accounts.activeAccount }

        private var serverName: String {
            if let name = account?.serverName, !name.isEmpty { return name }
            return model.serverDisplayName
        }

        /// What shows when no name is set.
        private var defaultName: String { account?.defaultServerLabel ?? model.serverDisplayName }

        private var hasCustomName: Bool { !(account?.serverName ?? "").isEmpty }

        private var nameFooter: String {
            HomeSettingsCopy.footer(
                renameFailed ? String(localized: "Couldn’t rename the server. Try again.") : nil,
                account.map { String(localized: "Only \($0.displayName) sees this server name.") }
            )
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "Servers", subtitle: "The media server this device is connected to.",
                                                            systemImage: "server.rack")) {
                HomeSettingsGroup(footer: nameFooter) {
                    Button(action: startRename) {
                        SettingsPanelRow(title: Text("Server"), value: Text(serverName), separatorInset: nil) { EmptyView() }
                    }
                    .disabled(account == nil)
                    .opacity(account == nil ? 0.45 : 1)
                    .accessibilityHint("Rename this server for this profile")
                }
                HomeSettingsGroup {
                    NavigationLink { ServerAddressesPage() } label: {
                        HStack(spacing: 12) {
                            LabeledContent("Addresses", value: model.serverAddress)
                                .lineLimit(1)
                                .foregroundStyle(SettingsStagePalette.ink, SettingsStagePalette.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(SettingsStagePalette.chevron)
                                .accessibilityHidden(true)
                        }
                        .homeSettingsRow()
                    }
                    .disabled(account == nil)
                    .opacity(account == nil ? 0.45 : 1)
                    NavigationLink { ServerListView() } label: {
                        SettingsPanelRow(title: Text("Manage Servers"), separatorInset: 16) { EmptyView() }
                    }
                }
            }
            .buttonStyle(SettingsPanelRowStyle())
            .alert("Rename Server", isPresented: $renaming) {
                TextField(defaultName, text: $nameDraft)
                Button("Save") { rename(to: nameDraft) }
                if hasCustomName {
                    Button("Use Server Name") { rename(to: nil) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }

        private func startRename() {
            renameFailed = false
            nameDraft = account?.serverName ?? ""
            renaming = true
        }

        private func rename(to name: String?) {
            guard let account, accounts.renameServer(for: account.id, to: name) else {
                renameFailed = true
                return
            }
        }
    }
}
#endif
