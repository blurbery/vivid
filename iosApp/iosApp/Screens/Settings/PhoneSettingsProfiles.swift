#if os(iOS)
import SwiftUI

/// The top of Settings on iPhone and iPad: the signed-in profile as a large
/// row that opens its account page, then Profiles, which opens the list of
/// saved profiles with the others' pictures stacked beside it, then Add
/// Profile. Placed in one List section.
struct PhoneSettingsProfileRows: View {
    let openEditor: (String?) -> Void
    /// Only the Profiles row, beside the iPhone Duo's side strip, which
    /// already shows the profiles' pictures and Add Profile.
    var profilesOnly = false
    @State private var store = TVSavedAccountStore.shared

    var body: some View {
        if profilesOnly {
            if store.accounts.count > 1 {
                NavigationLink { PhoneSettingsProfilesPage() } label: { allProfilesRow }
                    .disabled(store.busy)
            }
        } else {
            rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let current = store.accounts.first(where: store.isCurrent) {
            Button { openEditor(current.id) } label: { currentCard(current) }
                .disabled(store.busy)
        }
        if !store.otherAccounts.isEmpty {
            NavigationLink { PhoneSettingsProfilesPage() } label: { profilesRow }
                .disabled(store.busy)
        }
        if store.canAddAccount {
            Button { openEditor(nil) } label: {
                PhoneAddProfileRowLabel(iconColumn: Self.iconColumn, spacing: Self.iconSpacing)
            }
            .disabled(store.busy)
        }
    }

    /// Every row's picture sits in a column as wide as the signed-in
    /// profile's, so the text in all three starts on one line.
    static let iconColumn: CGFloat = 64
    static let iconSpacing: CGFloat = 16

    private func currentCard(_ account: TVSavedAccount) -> some View {
        HStack(spacing: Self.iconSpacing) {
            SavedAccountAvatar(account: account, size: Self.iconColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .lineLimit(1)
                Text(account.roleAndServerLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Text(Self.accountPageSummary(for: account))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Every profile, for the Duo layout, where no signed-in row sits above.
    private var allProfilesRow: some View {
        HStack(spacing: Self.iconSpacing) {
            SavedAccountAvatarStack(accounts: store.accounts, size: 28)
                .frame(width: Self.iconColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("Profiles").font(.body.weight(.medium))
                Text("Switch, sign in or arrange them")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var profilesRow: some View {
        HStack(spacing: Self.iconSpacing) {
            SavedAccountAvatarStack(accounts: store.otherAccounts, size: 28)
                .frame(width: Self.iconColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("Profiles").font(.body.weight(.medium))
                Text(TVSavedAccount.namesSummary(store.otherAccounts))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// What the signed-in profile's page holds.
    static func accountPageSummary(for account: TVSavedAccount) -> String {
        MediaServerProvider.forServerID(account.serverID) == .silo
            ? String(localized: "PIN, household and sign out")
            : String(localized: "PIN and sign out")
    }
}

/// Add Profile as a Settings row: a plus in the icon tile.
struct PhoneAddProfileRowLabel: View {
    /// The width of the picture column in the rows around it, so the text
    /// lines up with theirs.
    var iconColumn: CGFloat = 44
    var spacing: CGFloat = 14

    var body: some View {
        HStack(spacing: spacing) {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            // The same tile and symbol size as the Settings category icons.
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .frame(width: 42, height: 42)
                .background(.white.opacity(0.06), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .frame(width: iconColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add Profile").font(.body.weight(.medium))
                Text("Sign in to another server")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Keeps the saved profiles current while Settings shows them: the signed-in
/// profile's details (its role included) once, and other devices' changes
/// through iCloud every ten seconds.
struct PhoneSavedProfilesSync: ViewModifier {
    /// Off where another view already keeps the profiles current, such as the
    /// iPhone Duo's side strip.
    var isActive = true
    @State private var store = TVSavedAccountStore.shared
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: isActive) {
                guard isActive else { return }
                await CurrentProfileStore.shared.refresh(force: true)
                await store.captureCurrent()
            }
            .task(id: isActive && scenePhase == .active) {
                guard isActive, scenePhase == .active else { return }
                while !Task.isCancelled {
                    if !store.isArrangingProfiles {
                        await VividCloudAccountSync.shared.synchronize(router: router)
                    }
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                }
            }
    }
}

/// Native lists retain swipe actions, reordering and field editing. Match
/// the panel insets and dividers used by the other Settings pages.
extension View {
    func settingsFormRows() -> some View {
        listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(SettingsStagePalette.panel)
            .listRowSeparatorTint(.white.opacity(0.08))
    }

    func settingsFormChrome() -> some View {
        settingsListSideMargins()
            .settingsListChrome()
            .listSectionSpacing(24)
            .scrollIndicators(.hidden)
            .contentMargins(.bottom, 48, for: .scrollContent)
            .navigationTitle("")
    }

    /// For a settings `List` (apply before `settingsListChrome()`): keeps
    /// its panels 20 points inside the safe area, beside the iPhone Duo's
    /// side strip and Settings sidebar too.
    func settingsListSideMargins() -> some View {
        modifier(SettingsFormSideMargins())
    }
}

/// Keeps a settings list's panels 20 points inside the safe area, as the
/// scrolling pages have them.
///
/// A list's side margins don't add to the safe area: the larger of the two
/// wins. Beside the iPhone Duo's side strip or its Settings sidebar, the
/// inset is wider than 20 points, so the panels lost their margin and
/// rounded ends and ran under the strip. Adding the measured inset keeps
/// the 20 points wherever the list sits.
private struct SettingsFormSideMargins: ViewModifier {
    @State private var safeLeading: CGFloat = 0
    @State private var safeTrailing: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.leading, 20 + safeLeading, for: .scrollContent)
            .contentMargins(.trailing, 20 + safeTrailing, for: .scrollContent)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
                safeLeading = insets.leading
                safeTrailing = insets.trailing
            }
    }
}

/// Every saved profile as a row, the signed-in one ticked. Tapping another
/// switches to it (after its PIN, if it has one); the signed-in profile and
/// signed-out ones open their account page. Edit rearranges them.
struct PhoneSettingsProfilesPage: View {
    @State private var store = TVSavedAccountStore.shared
    @State private var editor: PhoneSavedProfilesScreen.EditorTarget?
    @State private var pinAccount: TVSavedAccount?
    @State private var editing = false
    @State private var otherProfileSearch = OtherProfileSearchSettings.shared
    @Environment(AppRouter.self) private var router

    var body: some View {
        List {
            HStack(spacing: 12) {
                SettingsPageHeader(title: "Profiles",
                                   subtitle: "Switch between the profiles saved on this device, or tap Edit to arrange them.",
                                   systemImage: "person.2.fill")
                if store.accounts.count > 1 || editing {
                    Button(editing ? "Done" : "Edit") { editing.toggle() }
                        .font(.body.weight(.medium))
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                }
            }
            .settingsPageHeaderRow()
            Section {
                ForEach(store.accounts) { account in
                    if editing {
                        HStack(spacing: 12) {
                            profileLabel(account)
                            moveButtons(account)
                        }
                        .disabled(store.busy)
                    } else {
                        Button { open(account) } label: { row(account) }
                            .disabled(store.busy)
                    }
                }
                .onMove(perform: move)
                .moveDisabled(!editing || store.busy)
                if store.canAddAccount {
                    Button { editor = .init(accountID: nil) } label: {
                        HStack {
                            Text("Add Profile")
                            Spacer()
                            chevron
                        }
                    }
                    .disabled(store.busy || editing)
                }
            }
            .settingsFormRows()
            // Both only matter with another profile saved.
            if store.accounts.count > 1 {
                Section {
                    Toggle(isOn: $store.alwaysAsks) {
                        Text("Always Ask Who’s Watching",
                             comment: "Settings switch: Who's watching shows every time Vivid is opened")
                    }
                } footer: {
                    Text(HomeSettingsCopy.footer(
                        String(localized: "Vivid asks every time you open it. When this is off, it asks when Vivid starts and after 15 minutes away.",
                               comment: "Settings footer under the Always Ask Who’s Watching switch"),
                        HomeSettingsCopy.everyone
                    ))
                }
                .settingsFormRows()
                Section {
                    Toggle(isOn: $otherProfileSearch.isEnabled) {
                        Text("Search All Profiles",
                             comment: "Settings switch: Search also shows matches from the other saved profiles")
                    }
                } header: {
                    PhoneSettingsSectionHeader("Search")
                } footer: {
                    Text(HomeSettingsCopy.footer(
                        String(localized: "Search also shows matches from the other profiles saved on this \(HomeSettingsCopy.device). Opening one switches to that profile. Profiles with a PIN aren’t searched."),
                        HomeSettingsCopy.everyone
                    ))
                }
                .settingsFormRows()
            }
        }
        .settingsFormChrome()
        // Pause cloud refresh during both arrow moves and native drags.
        .modifier(PhoneSavedProfilesSync(isActive: !editing))
        .onChange(of: editing) { _, editing in store.isArrangingProfiles = editing }
        .onDisappear { store.isArrangingProfiles = false }
        .navigationDestination(item: $editor) { target in
            PhoneSavedProfilesScreen.AccountEditor(accountID: target.accountID)
        }
        .alert("Profile", isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.error = nil } }
        )) {
            Button("OK", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .sheet(item: $pinAccount) { account in
            SavedAccountPINEntry(account: account) { pinAccount = nil }
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(SettingsStagePalette.chevron)
            .accessibilityHidden(true)
    }

    private func profileLabel(_ account: TVSavedAccount) -> some View {
        HStack(spacing: 12) {
            SavedAccountAvatar(account: account, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName).lineLimit(1)
                Text(account.requiresLogin
                     ? String(localized: "Signed out · \(account.serverLabel)")
                     : account.roleAndServerLabel)
                    .font(.caption)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ account: TVSavedAccount) -> some View {
        HStack(spacing: 12) {
            profileLabel(account)
            if store.isCurrent(account) {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 18)
                    .accessibilityLabel("Current profile")
                chevron
            } else {
                Color.clear.frame(width: 18, height: 1).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func moveButtons(_ account: TVSavedAccount) -> some View {
        HStack(spacing: 2) {
            Button { move(account, up: true) } label: {
                Image(systemName: "chevron.up").frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Move \(account.displayName) up")
            .disabled(store.accounts.first?.id == account.id)
            Button { move(account, up: false) } label: {
                Image(systemName: "chevron.down").frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Move \(account.displayName) down")
            .disabled(store.accounts.last?.id == account.id)
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.plain)
        .padding(.trailing, -8)
    }

    private func move(_ account: TVSavedAccount, up: Bool) {
        guard let index = store.accounts.firstIndex(where: { $0.id == account.id }),
              store.accounts.indices.contains(index + (up ? -1 : 1)) else { return }
        move(from: IndexSet(integer: index), to: up ? index - 1 : index + 2)
    }

    private func open(_ account: TVSavedAccount) {
        // Rows only move while arranging.
        guard !store.busy, !editing else { return }
        if store.needsLogin(account) || store.isCurrent(account) {
            editor = .init(accountID: account.id)
        } else if store.hasPIN(account.id) {
            pinAccount = account
        } else {
            Task { await store.select(account, router: router) }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard editing, !store.busy else { return }
        var ids = store.accounts.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        _ = store.saveAccountOrder(ids)
    }
}
#endif
