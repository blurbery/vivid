#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// Closes Settings. Set by the page that presents it, for layouts that
    /// draw their own Close button.
    @Entry var settingsClose: (() -> Void)? = nil
    /// The page the iPhone Duo's landscape sidebar has selected, or nil
    /// when Settings shows its own overview.
    @Entry var settingsDuoSelection: SettingsSplitSelection? = nil
}

/// What the Settings sidebar has selected.
/// The detail stack's identity: a new choice in the sidebar, even of the
/// page already open, starts that page again from its first screen.
struct SettingsSplitStackID: Hashable {
    let selection: SettingsSplitSelection?
    let choice: Int
}

enum SettingsSplitSelection: Hashable {
    case page(SettingsDestination)
    case account(String)
    case profiles
    case addProfile
}

extension SettingsView {
    /// Settings on iPad in a wide window: the selected page fills the
    /// window and a glass sidebar floats over its leading edge. Below 700
    /// points it folds to the iPhone overview.
    var splitOverview: some View {
        GeometryReader { proxy in
            if proxy.size.width < 700 {
                // Folded: the iPhone overview, with Close where iPhone has it.
                NavigationStack {
                    stagedOverview
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { settingsClose?() } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 44, height: 44)
                                        .vividGlass(in: Circle(), interactive: true)
                                }
                                .accessibilityLabel("Close settings")
                            }
                        }
                }
            } else {
                let sidebarWidth: CGFloat = proxy.size.width >= 1000 ? 320 : 280
                ZStack(alignment: .topLeading) {
                    Color.black.ignoresSafeArea()
                    NavigationStack {
                        splitDetail
                    }
                    .id(SettingsSplitStackID(selection: splitSelection, choice: splitChoice))
                    .transition(.opacity)
                    // The page sits beside the sidebar; its stage reaches
                    // back under it by this much.
                    .environment(\.settingsSidebarInset, sidebarWidth + 10)
                    .padding(.leading, sidebarWidth + 10)
                    SettingsSidebarUnderlay(inset: sidebarWidth + 10)
                    SettingsSidebar(selection: $splitSelection, searchText: $searchText, unsentReports: unsentReports,
                                    close: settingsClose, onChoose: { splitChoice += 1 })
                        .frame(width: sidebarWidth)
                        .padding(.leading, 10)
                        .padding(.vertical, 10)
                }
                .environment(\.colorScheme, .dark)
                .tint(.white)
                .modifier(PhoneSavedProfilesSync(isActive: true))
                .task { await model.load() }
                .task { await countUnsentReports() }
                .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
                    Task { await countUnsentReports() }
                }
            }
        }
    }

    private var splitDetail: some View { detail(for: splitSelection) }

    /// The first screen of what a sidebar has selected.
    @ViewBuilder
    func detail(for selection: SettingsSplitSelection) -> some View {
        switch selection {
        case .page(let page): destination(page)
        case .account(let id): PhoneSavedProfilesScreen.AccountEditor(accountID: id)
        case .profiles: PhoneSettingsProfilesPage()
        case .addProfile: PhoneSavedProfilesScreen.AccountEditor(accountID: nil)
        }
    }
}

/// The floating sidebar: the title, search, the profiles and the pages.
struct SettingsSidebar: View {
    @Binding var selection: SettingsSplitSelection
    @Binding var searchText: String
    let unsentReports: Int
    let close: (() -> Void)?
    /// Beside the iPhone Duo's side strip, which already shows the profiles.
    var profilesOnly = false
    /// Called on every choice, including the one already selected, so the
    /// page beside the sidebar can go back to its first screen.
    var onChoose: () -> Void = {}

    @State private var store = TVSavedAccountStore.shared
    @FocusState private var searchFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 6)
                    .padding(.bottom, 12)
                SettingsSearchField(text: $searchText, focus: $searchFocused)
                    .padding(.bottom, 18)
                if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    profileGroup
                    ForEach(SettingsDestination.groups, id: \.self) { group in
                        VStack(spacing: 0) {
                            ForEach(group) { page in
                                row(.page(page), title: Text(page.title),
                                    value: page == .diagnostics && unsentReports > 0 ? Text("\(unsentReports) new") : nil) {
                                    SettingsSidebarTile(symbol: page.symbol, asset: page == .about ? "AboutInfoIcon" : nil)
                                }
                            }
                        }
                        .padding(.bottom, 18)
                    }
                } else {
                    results
                }
            }
            .foregroundStyle(SettingsStagePalette.ink)
            .padding(.horizontal, 14)
            .padding(.top, close == nil ? 22 : 78)
            .padding(.bottom, 30)
        }
        .dismissesSearchKeyboard($searchFocused)
        .scrollIndicators(.hidden)
        .clipShape(shape)
        .vividGlass(in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.09), lineWidth: 1))
        .shadow(color: .black.opacity(0.36), radius: 20, y: 12)
        .overlay(alignment: .topLeading) {
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .vividGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close settings")
                .padding(.top, 17)
                .padding(.leading, 14)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var profileGroup: some View {
        VStack(spacing: 0) {
            if !profilesOnly, let current = store.accounts.first(where: store.isCurrent) {
                row(.account(current.id), title: Text(verbatim: current.displayName), value: nil) {
                    SavedAccountAvatar(account: current, size: 30)
                }
            }
            if store.accounts.count > 1 {
                row(.profiles, title: Text("Profiles"), value: nil) { SettingsSidebarTile(symbol: "person.2", asset: nil) }
            }
            if !profilesOnly, store.canAddAccount {
                row(.addProfile, title: Text("Add Profile"), value: nil) { SettingsSidebarTile(symbol: "plus", asset: nil) }
            }
        }
        .disabled(store.busy)
        .padding(.bottom, 18)
    }

    private func row(_ target: SettingsSplitSelection, title: Text, value: Text?,
                     @ViewBuilder leading: () -> some View) -> some View {
        Button { selection = target; onChoose() } label: {
            HStack(spacing: 12) {
                leading()
                title.font(.system(size: 17)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    value.font(.system(size: 17)).foregroundStyle(SettingsStagePalette.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(.white.opacity(selection == target ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == target ? .isSelected : [])
    }

    @ViewBuilder
    private var results: some View {
        let hits = SettingsSearchIndex.matches(searchText)
        if hits.isEmpty {
            VStack(spacing: 4) {
                Text("No Results").font(.headline)
                Text("Check the spelling or try a new search.")
                    .font(.subheadline)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        } else {
            ForEach(hits) { hit in
                Button { selection = .page(hit.page); onChoose() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: hit.title).font(.system(size: 17))
                        if !hit.isPage {
                            Text(hit.page.title).font(.system(size: 13)).foregroundStyle(SettingsStagePalette.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The 30-point icon tile at the start of a sidebar row.
struct SettingsSidebarTile: View {
    let symbol: String?
    let asset: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if let asset {
                Image(asset).renderingMode(.template).resizable().scaledToFit().padding(7)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 14, weight: .regular))
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .frame(width: 30, height: 30)
        .background(.white.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .accessibilityHidden(true)
    }
}
#endif
