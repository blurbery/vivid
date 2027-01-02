#if os(tvOS)
import SwiftUI

/// The top of Settings: the signed-in profile as a large card that opens its
/// account page, then Profiles, which opens the list of saved profiles with
/// the others' pictures stacked beside it, then Add Profile.
struct TVSettingsProfileSection: View {
    @State private var store = TVSavedAccountStore.shared
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Row?

    private enum Row: Hashable {
        case account, profiles, add
    }

    var body: some View {
        TVSettingsGroup {
            if let current = store.accounts.first(where: store.isCurrent) {
                NavigationLink(value: TVAccountRoute.editor(current.id)) { currentCard(current) }
                    .buttonStyle(TVSettingsView.RailRowStyle())
                    .focused($focused, equals: .account)
            }
            if !store.otherAccounts.isEmpty {
                NavigationLink(value: TVAccountRoute.profiles) { profilesRow }
                    .buttonStyle(TVSettingsView.RailRowStyle())
                    .focused($focused, equals: .profiles)
            }
            if store.canAddAccount {
                NavigationLink(value: TVAccountRoute.editor(nil)) {
                    TVAddProfileRowLabel(spacing: 24, showsDetail: false)
                }
                .buttonStyle(TVSettingsView.RailRowStyle())
                .focused($focused, equals: .add)
            }
        }
        // The pane says what each row opens, so the rows stay one line.
        .onChange(of: focused) { _, row in
            guard let row else { return }
            let pane = TVSettingsPaneModel.shared
            switch row {
            case .account:
                let silo = store.accounts.first(where: store.isCurrent)
                    .map { MediaServerProvider.forServerID($0.serverID) == .silo } ?? false
                pane.show(symbol: "person.crop.circle", asset: nil, title: Text("Account"),
                          detail: silo ? Text("PIN, household and sign out.") : Text("PIN and sign out."),
                          key: Self.accountPaneKey)
            case .profiles:
                pane.show(symbol: "person.2", asset: nil, title: Text("Profiles"),
                          detail: Text("Switch profiles or arrange them."), key: "overview.profiles")
            case .add:
                pane.show(symbol: "plus", asset: nil, title: Text("Add Profile"),
                          detail: Text("Sign in to another server."), key: "overview.addProfile")
            }
        }
        // Refreshes the signed-in profile's saved details, its role
        // included, as the profile cards did.
        .task {
            await CurrentProfileStore.shared.refresh(force: true)
            await store.captureCurrent()
        }
        // Picks up profiles added or changed on another device while
        // Settings is open, as the profile cards did.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                if !store.isArrangingProfiles {
                    await VividCloudAccountSync.shared.synchronize(router: router)
                }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }

    /// The pane shows the signed-in profile's picture for this row.
    static let accountPaneKey = "overview.account"

    private func currentCard(_ account: TVSavedAccount) -> some View {
        HStack(spacing: 24) {
            SavedAccountAvatar(account: account, size: 60)
            VStack(alignment: .leading, spacing: 0) {
                Text(account.displayName)
                    .font(.system(size: 33, weight: .medium))
                    .lineLimit(1)
                Text(account.roleAndServerLabel)
                    .font(.system(size: 24))
                    .opacity(0.6)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 22, weight: .semibold))
                .opacity(0.5)
        }
        .accessibilityElement(children: .combine)
    }

    private var profilesRow: some View {
        HStack(spacing: 24) {
            TVSettingsIconTile(symbol: "person.2")
            Text("Profiles")
                .font(.system(size: 33, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 22, weight: .semibold))
                .opacity(0.5)
        }
        .accessibilityElement(children: .combine)
    }

}

/// The 60 point tile that holds a Settings row's symbol.
struct TVSettingsIconTile: View {
    let symbol: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: 28, weight: .medium))
            .frame(width: 60, height: 60)
            .background(TVSettingsPalette.iconFill, in: shape)
            .overlay(shape.strokeBorder(TVSettingsPalette.separator, lineWidth: 1))
    }
}

/// Add Profile as a Settings row: a plus in the icon tile.
struct TVAddProfileRowLabel: View {
    /// The width of the picture column in the rows around it, so the text
    /// lines up with theirs.
    var iconColumn = TVSettingsLayout.scaled(48)
    var spacing = TVSettingsLayout.scaled(16)
    /// Off beside the pane, which says what the row does.
    var showsDetail = true

    var body: some View {
        HStack(spacing: spacing) {
            let shape = RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12), style: .continuous)
            // The same tile and symbol size as the Settings category icons.
            Image(systemName: "plus")
                .font(.tvSettings(22, weight: .medium))
                .frame(width: TVSettingsLayout.scaled(48), height: TVSettingsLayout.scaled(48))
                .background(TVSettingsPalette.iconFill, in: shape)
                .overlay(shape.strokeBorder(TVSettingsPalette.separator, lineWidth: 1))
                .frame(width: iconColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(2)) {
                Text("Add Profile")
                    .font(showsDetail ? .tvSettings(25, weight: .medium) : .system(size: 33, weight: .medium))
                if showsDetail {
                    Text("Sign in to another server")
                        .font(.tvSettings(19))
                        .opacity(0.7)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(showsDetail ? .tvSettings(17, weight: .semibold) : .system(size: 22, weight: .semibold))
                .opacity(0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every saved profile as a row, the signed-in one ticked. Selecting another
/// switches to it (after its PIN, if it has one); the signed-in profile and
/// signed-out ones open their account page. Press and hold to arrange.
struct TVSettingsProfilesPage: View {
    /// Opened from Settings: the list sits beside the shared pane. From
    /// Who's watching it keeps its centred column.
    var besidePane = false
    @State private var store = TVSavedAccountStore.shared
    @State private var pinAccount: TVSavedAccount?
    @State private var movingID: String?
    @State private var draftOrder: [String] = []
    @State private var otherProfileSearch = OtherProfileSearchSettings.shared
    @FocusState private var focused: String?
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            SettingsBackdrop()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    TVSettingsPageHeader(title: "Profiles")
                    TVSettingsGroup {
                        ForEach(displayedAccounts) { account in
                            row(account)
                        }
                        if store.canAddAccount {
                            NavigationLink(value: TVAccountRoute.editor(nil)) {
                                TVSettingsValueLabel(title: Text("Add Profile"), link: true)
                            }
                                .buttonStyle(TVSettingsView.RailRowStyle())
                                .disabled(movingID != nil)
                        }
                    }
                    .padding(.top, TVSettingsLayout.scaled(18))
                    TVSettingsFooter("Press and hold a profile to arrange them.")
                    // Both only matter with another profile saved.
                    if store.accounts.count > 1 {
                        askGroup
                        searchGroup
                    }
                }
                .frame(maxWidth: besidePane ? TVSettingsLayout.contentWidth : 1200, alignment: .leading)
                .padding(.bottom, TVSettingsLayout.scaled(64))
            }
            .contentMargins(.horizontal, TVSettingsLayout.scaled(24), for: .scrollContent)
            .scrollClipDisabled()
            .frame(maxWidth: besidePane ? TVSettingsLayout.pageWidth : 1260, maxHeight: .infinity, alignment: .top)
            .safeAreaPadding(.top, 48)
            .safeAreaPadding(.bottom, 44)
            .modifier(TVSettingsProfilesPane(isActive: besidePane))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .alert("Profile", isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.error = nil } }
        )) {
            Button("OK", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .fullScreenCover(item: $pinAccount) { account in
            SavedAccountPINEntry(account: account) { pinAccount = nil }
        }
        .onDisappear { cancelArrangement() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelArrangement() }
        }
        .onChange(of: movingID) { _, id in store.isArrangingProfiles = id != nil }
        // Picks up profiles changed on another device while this page is
        // open, except while one is being moved.
        .task(id: scenePhase == .active && movingID == nil) {
            guard scenePhase == .active, movingID == nil else { return }
            while !Task.isCancelled {
                await VividCloudAccountSync.shared.synchronize(router: router)
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }

    @ViewBuilder
    private var askGroup: some View {
        TVSettingsGroup {
            TVSettingsToggleRow(
                title: LocalizedStringResource("Always Ask Who’s Watching",
                                               comment: "Settings switch: Who's watching shows every time Vivid is opened"),
                isOn: store.alwaysAsks
            ) {
                store.alwaysAsks.toggle()
            }
            // Like Add Profile, out of reach while a profile is being moved.
            .disabled(movingID != nil)
        }
        .padding(.top, TVSettingsLayout.scaled(18))
        TVSettingsFooter(TVSettingsScope.footer(String(localized: "Vivid asks every time you open it. When this is off, it asks when Vivid starts and after 15 minutes away.",
                                comment: "Settings footer under the Always Ask Who’s Watching switch"), TVSettingsScope.device))
    }

    @ViewBuilder
    private var searchGroup: some View {
        TVSettingsSectionHeader("SEARCH")
        TVSettingsGroup {
            TVSettingsToggleRow(
                title: LocalizedStringResource("Search All Profiles",
                                               comment: "Settings switch: Search also shows matches from the other saved profiles"),
                isOn: otherProfileSearch.isEnabled
            ) {
                otherProfileSearch.isEnabled.toggle()
            }
            // Like Add Profile, out of reach while a profile is being moved.
            .disabled(movingID != nil)
        }
        TVSettingsFooter(TVSettingsScope.footer(String(localized: "Search also shows matches from the other profiles saved on this Apple TV. Opening one switches to that profile. Profiles with a PIN aren’t searched.",
                                comment: "Settings footer under the Search All Profiles switch on Apple TV"), TVSettingsScope.device))
    }

    @ViewBuilder
    private func row(_ account: TVSavedAccount) -> some View {
        if account.id == movingID {
            // The one focus target while arranging: Up and Down move it,
            // Select drops it and saves the order, and Menu puts it back.
            Button { finishArrangement() } label: { rowLabel(account, isMoving: true) }
                .buttonStyle(TVSettingsView.RailRowStyle())
                .focused($focused, equals: account.id)
                .onAppear { focused = account.id }
                .onMoveCommand { direction in
                    switch direction {
                    case .up: moveDraft(account.id, by: -1)
                    case .down: moveDraft(account.id, by: 1)
                    default: break
                    }
                }
                .onExitCommand { cancelArrangement() }
                .accessibilityLabel("Move \(account.displayName). Move up or down, then press centre to drop and save.")
        } else {
            Button { open(account) } label: { rowLabel(account, isMoving: false) }
                .buttonStyle(TVSettingsView.RailRowStyle())
                .focused($focused, equals: account.id)
                .disabled(movingID != nil)
                .highPriorityGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in beginArrangement(account.id) })
                .accessibilityAction(named: "Arrange Profiles") { beginArrangement(account.id) }
        }
    }

    private func rowLabel(_ account: TVSavedAccount, isMoving: Bool) -> some View {
        HStack(spacing: 24) {
            SavedAccountAvatar(account: account, size: 56)
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(2)) {
                Text(account.displayName)
                    .font(.tvSettings(26, weight: .medium))
                    .lineLimit(1)
                Text(account.requiresLogin
                     ? String(localized: "Signed out · \(account.serverLabel)")
                     : account.roleAndServerLabel)
                    .font(.tvSettings(19))
                    .opacity(0.6)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isMoving {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.tvSettings(20, weight: .semibold))
            } else if store.isCurrent(account) {
                Image(systemName: "checkmark")
                    .font(.tvSettings(24, weight: .bold))
                    .accessibilityLabel("Current profile")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func open(_ account: TVSavedAccount) {
        guard !store.busy else { return }
        if store.needsLogin(account) || store.isCurrent(account) {
            router.path.append(TVAccountRoute.editor(account.id))
        } else if store.hasPIN(account.id) {
            pinAccount = account
        } else {
            Task { await store.select(account, router: router) }
        }
    }

    // MARK: Arranging

    private var displayedAccounts: [TVSavedAccount] {
        guard movingID != nil else { return store.accounts }
        let ids = VividCloudPreferencePolicy.ordered(store.accounts.map(\.id), preferred: draftOrder)
        let byID = Dictionary(uniqueKeysWithValues: store.accounts.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    private func beginArrangement(_ id: String) {
        guard !store.busy, store.accounts.count > 1 else { return }
        draftOrder = store.accounts.map(\.id)
        movingID = id
    }

    private func finishArrangement() {
        _ = store.saveAccountOrder(draftOrder)
        cancelArrangement()
    }

    private func cancelArrangement() {
        let returnID = movingID
        // Cleared here as well as on change, since a page that is closing
        // may not see the change.
        store.isArrangingProfiles = false
        movingID = nil
        draftOrder = []
        if let returnID { focused = returnID }
    }

    private func moveDraft(_ id: String, by offset: Int) {
        withAnimation(.easeInOut(duration: 0.18)) {
            draftOrder = VividCloudPreferencePolicy.moving(draftOrder, id: id, by: offset)
        }
    }
}

/// The Profiles page beside the shared pane, which says what the Profiles
/// row on the Settings list says.
private struct TVSettingsProfilesPane: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content.tvSettingsBesidePane(page: "profiles", key: "overview.profiles", symbol: "person.2", title: Text("Profiles"),
                                         detail: Text("Switch profiles or arrange them."))
        } else {
            content
        }
    }
}

#endif
