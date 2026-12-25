import SwiftUI

/// The saved servers on this device: switch between them, add one, or
/// remove one with its profiles.
struct ServerListView: View {
    @Environment(AppRouter.self) private var router
    @State private var registry = ServerRegistry.shared
    @State private var pendingRemoval: ServerEntry?
    @State private var removalError: String?
    /// The saved profile a chosen server would open, while its PIN is asked.
    @State private var pinAccount: TVSavedAccount?

    #if os(tvOS)
    private enum FocusTarget: Hashable {
        case server(String)
        case remove(String)
        case addServer
    }

    @FocusState private var focus: FocusTarget?
    @State private var removalIndex = 0
    @State private var lastFocus: FocusTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    init() {}

    private var entries: [ServerEntry] { registry.sortedEntries }

    private func isActive(_ entry: ServerEntry) -> Bool {
        entry.id == registry.activeServerId
    }

    // MARK: Actions

    private func switchTo(_ entry: ServerEntry) {
        if isActive(entry) {
            #if os(iOS)
            refreshSignInState()
            #endif
            return
        }
        Task {
            let store = TVSavedAccountStore.shared
            // Decided before anything changes, so cancelling the PIN leaves
            // the server and profile in use as they were.
            switch store.serverSwitch(to: entry.id) {
            case .switchServer:
                break
            case .enterPIN(let account):
                pinAccount = account
                return
            case .chooseProfile:
                store.showsSelector = true
                return
            }
            // The profile being left keeps its latest session, as in any other
            // switch, so coming back through its PIN doesn't restore an older one.
            await store.captureCurrent(refreshMetadata: false)
            guard await ServerRegistry.shared.switchTo(serverId: entry.id, resolveDestinationProfile: true) else { return }
            await MainActor.run {
                store.noteServerSwitch(viewingProfileID: AuthService.shared.profileId)
                store.noteChosenServer()
                refreshSignInState()
            }
        }
    }

    /// Sends the app to whatever the new server still needs: setup, sign
    /// in, a profile, or nothing.
    private func refreshSignInState() {
        router.popToRoot()
        PlayerIdentityBoundary.endEngagedVideoPictureInPicture()
        let auth = AuthService.shared
        if !auth.hasServer {
            router.authState = .needsServerSetup
        } else if !auth.isLoggedIn {
            router.authState = .needsLogin
        } else if !auth.hasProfile {
            router.authState = .needsProfile
        } else {
            router.authState = .authenticated
        }
    }

    private func remove(_ entry: ServerEntry) {
        removalError = nil
        Task {
            let store = TVSavedAccountStore.shared
            if !(await store.deleteServer(entry.id, router: router)) {
                removalError = store.error ?? String(localized: "Couldn’t remove the saved server. Try again.")
            }
            pendingRemoval = nil
        }
    }

    #if os(iOS)
    // MARK: iPhone and iPad

    var body: some View {
        List {
            SettingsPageHeader(
                title: "Manage Servers",
                subtitle: "Manage saved media servers for this device.",
                systemImage: "server.rack",
                tint: .teal
            )
            .settingsPageHeaderRow()

            Section {
                ForEach(entries, id: \.id) { entry in
                    row(entry)
                }
            } footer: {
                if let removalError {
                    Text(verbatim: removalError)
                }
            }
            .settingsFormRows()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Saved servers"))

            Section {
                NavigationLink {
                    PhoneProviderSelectionView(router: router, addsServer: true)
                        .navigationTitle("Add Server")
                        .navigationBarTitleDisplayMode(.inline)
                        .duoStripBackButton()
                } label: {
                    Text("Add Server")
                        .foregroundStyle(Color.vividOnSurface)
                }
            } footer: {
                Text("Choosing another server switches to it and leaves Settings.")
            }
            .settingsFormRows()
        }
        .settingsFormChrome()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pinAccount) { account in
            SavedAccountPINEntry(account: account) { pinAccount = nil }
        }
        .confirmationDialog(
            "Remove this server?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { entry in
            Button("Remove", role: .destructive) { remove(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("The saved server \(entry.displayName) and all its profiles will be removed from your Vivid devices through iCloud. Accounts and media on the server are not deleted.")
        }
    }

    private func row(_ entry: ServerEntry) -> some View {
        HStack(spacing: 12) {
            Button { switchTo(entry) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.displayName).lineLimit(1)
                        Text(verbatim: entry.url)
                            .font(.caption)
                            .foregroundStyle(SettingsStagePalette.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 18)
                        .opacity(isActive(entry) ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(isActive(entry) ? .isSelected : [])
            Button { pendingRemoval = entry } label: {
                Image(systemName: "trash")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove \(entry.displayName)")
            .padding(.trailing, -8)
        }
        .foregroundStyle(SettingsStagePalette.ink)
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingRemoval = entry
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }
    #else
    // MARK: Apple TV

    var body: some View {
        ZStack {
            page
                .disabled(pendingRemoval != nil)
            if let entry = pendingRemoval {
                TVSettingsConfirmationOverlay(
                    title: String(localized: "Remove this server?"),
                    message: removalMessage(entry),
                    confirmTitle: String(localized: "Remove"),
                    cancel: { pendingRemoval = nil },
                    confirm: { remove(entry) }
                )
                .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(1)
            }
        }
        .background(SettingsBackdrop())
        .fullScreenCover(item: $pinAccount) { account in
            SavedAccountPINEntry(account: account) { pinAccount = nil }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pendingRemoval?.id)
        .onChange(of: pendingRemoval?.id) { oldID, newID in
            guard let oldID, newID == nil else { return }
            // Cancel or a failed removal returns to the same bin. After a
            // deletion, prefer the server now in that slot, then the last.
            Task { @MainActor in
                await Task.yield()
                guard pendingRemoval == nil else { return }
                if entries.contains(where: { $0.id == oldID }) {
                    focus = .remove(oldID)
                } else {
                    let neighbour = entries.indices.contains(removalIndex) ? entries[removalIndex] : entries.last
                    focus = neighbour.map { .server($0.id) } ?? .addServer
                }
            }
        }
    }

    private func removalMessage(_ entry: ServerEntry) -> String {
        String(localized: "The saved server \(entry.displayName) and all its profiles will be removed from your Vivid devices through iCloud. Accounts and media on the server are not deleted.")
    }

    private var page: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                TVSettingsPageHeader(title: "Manage Servers")
                if entries.isEmpty {
                    TVSettingsFooter("No servers have been saved on this Apple TV.")
                } else {
                    VStack(spacing: 12) {
                        ForEach(entries, id: \.id) { entry in
                            serverRow(entry)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("SAVED SERVERS")
                }
                if let removalError { TVSettingsFooter(removalError) }
                TVSettingsGroup {
                    NavigationLink {
                        TVProviderSelectionView(addingServer: true)
                    } label: {
                        HStack(spacing: 24) {
                            TVSettingsRowLabel(title: "Add Server")
                                // Use the one-line variant without the standard subtitle.
                                .environment(\.tvSettingsHasPane, true)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 26, weight: .semibold))
                                .opacity(0.68)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused($focus, equals: .addServer)
                }
                .padding(.top, 22)
                TVSettingsFooter("Choosing another server switches to it and leaves Settings.")
            }
            .frame(width: 1200, alignment: .leading)
            .padding(.bottom, 260)
        }
        .padding(.top, 150)
        .ignoresSafeArea()
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
        .defaultFocus($focus, lastFocus ?? entries.first.map { FocusTarget.server($0.id) } ?? .addServer)
        .onChange(of: focus) { _, target in
            if let target { lastFocus = target }
        }
    }

    private func serverRow(_ entry: ServerEntry) -> some View {
        let active = isActive(entry)
        return HStack(alignment: .top, spacing: 14) {
            Button { switchTo(entry) } label: {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: entry.displayName)
                            .font(.tvSettings(26, weight: .medium))
                            .lineLimit(1)
                        Text(verbatim: entry.url)
                            .font(.tvSettings(19))
                            .opacity(0.6)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if active {
                        Image(systemName: "checkmark")
                            .font(.tvSettings(24, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(ServerControlStyle())
            .focused($focus, equals: .server(entry.id))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityHint(
                active
                    ? Text("Current server. Server names are managed by the server administrator")
                    : Text("Switch to this server. Server names are managed by the server administrator")
            )

            Button {
                removalIndex = entries.firstIndex { $0.id == entry.id } ?? 0
                pendingRemoval = entry
            } label: {
                Image(systemName: "trash")
                    .font(.tvSettings(24, weight: .semibold))
                    .frame(width: 84, height: 84)
            }
            .buttonStyle(ServerControlStyle(compact: true))
            .focused($focus, equals: .remove(entry.id))
            .accessibilityLabel(Text("Remove \(entry.displayName)"))
        }
        .focusSection()
    }

    private struct ServerControlStyle: ButtonStyle {
        var compact = false
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, compact ? 0 : 30)
                .padding(.vertical, compact ? 0 : 21)
                .foregroundStyle(focused ? Color.black : TVSettingsPalette.ink)
                .background(focused ? TVSettingsPalette.ink : TVSettingsPalette.groupFill,
                            in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .focusEffectDisabled()
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: focused)
        }
    }
    #endif
}
