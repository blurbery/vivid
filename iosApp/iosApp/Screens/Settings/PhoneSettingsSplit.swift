#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// Closes Settings. Set by the page that presents it, for layouts that
    /// draw their own Close button.
    @Entry var settingsClose: (() -> Void)? = nil
}

/// The pages open over the Settings overview: empty on the overview, else
/// the one page opened from it or chosen in the sidebar. Pages opened from
/// that page aren't in it.
///
/// The overview stays under the page in every layout, so folding an iPhone
/// Duo, or resizing or turning an iPad window, only shows or hides the
/// sidebar and leaves the page, and anything opened from it, as it was.
extension Binding where Value == [SettingsSplitSelection] {
    /// For the navigation stack. Beside the sidebar there's no overview to go
    /// back to, so a page that closes itself there stays, as the first page
    /// of any stack does. Tapping two rows at once opens only the first, so
    /// the sidebar always selects the page that's open.
    func stackPath(besideSidebar: Bool) -> Self {
        Binding(
            get: { wrappedValue },
            set: { if !besideSidebar || !$0.isEmpty { wrappedValue = Array($0.prefix(1)) } }
        )
    }

    /// For the sidebar, which selects the page that's open.
    var sidebarSelection: Binding<SettingsSplitSelection> {
        Binding<SettingsSplitSelection>(
            get: { wrappedValue.first ?? .page(.general) },
            set: { wrappedValue = [$0] }
        )
    }

    /// The sidebar always has a page open beside it: General, unless there
    /// is one already.
    func openFirstPage(besideSidebar: Bool) {
        guard besideSidebar, wrappedValue.isEmpty else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { wrappedValue = [.page(.general)] }
    }
}

/// A page opened from the overview, or chosen in the sidebar. Beside the
/// sidebar it stands in for the overview underneath, with no way back to it.
/// There the X is in the sidebar on iPad, and on the page on iPhone Duo.
struct SettingsFirstPage: ViewModifier {
    let model: SettingsViewModel
    /// Told when the page comes on screen and when it's covered or closed.
    let onVisible: (Bool) -> Void
    /// The iPad sidebar's width, and the iPhone Duo's.
    @Environment(\.settingsSidebarInset) private var sidebarInset
    @Environment(\.settingsContentInset) private var contentInset
    @Environment(\.settingsClose) private var close

    private var isBesideSidebar: Bool { sidebarInset > 0 || contentInset > 0 }

    func body(content: Content) -> some View {
        // The Duo's pages hide their own back button; see `duoStripBackButton()`.
        if UIDevice.current.userInterfaceIdiom == .pad {
            page(content).navigationBarBackButtonHidden(isBesideSidebar)
        } else {
            page(content)
        }
    }

    private func page(_ content: Content) -> some View {
        content
            .environment(\.duoStripBackHidden, isBesideSidebar)
            .duoStripCloseButton("Close settings", isShown: isBesideSidebar) { close?() }
            .onAppear { onVisible(true) }
            .onDisappear { onVisible(false) }
            // The overview loads this, but a choice in the sidebar opens
            // its page without the overview ever showing.
            .task { if isBesideSidebar { await model.load() } }
    }
}

/// What the Settings sidebar has selected.
enum SettingsSplitSelection: Hashable {
    case page(SettingsDestination)
    case account(String)
    case profiles
    case addProfile
}

extension SettingsView {
    /// Settings on iPad. In a wide window the open page fills the window and
    /// a glass sidebar floats over its leading edge. Below 700 points it
    /// folds to the iPhone overview.
    var splitOverview: some View {
        GeometryReader { proxy in
            let besideSidebar = proxy.size.width >= 700
            let sidebarWidth: CGFloat = proxy.size.width >= 1000 ? 320 : 280
            let sidebarInset = besideSidebar ? sidebarWidth + 10 : 0
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                NavigationStack(path: $splitPath.stackPath(besideSidebar: besideSidebar)) {
                    stagedOverview
                        // Folded: Close where iPhone has it.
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
                // Choosing a page in the sidebar starts again from its first
                // screen. Resizing keeps the stack.
                .id(splitChoice)
                .transition(.opacity)
                // The page sits beside the sidebar; its stage reaches back
                // under it by this much.
                .environment(\.settingsSidebarInset, sidebarInset)
                .padding(.leading, sidebarInset)
                if besideSidebar {
                    SettingsSidebarUnderlay(inset: sidebarInset)
                    SettingsSidebar(selection: $splitPath.sidebarSelection, searchText: $searchText, unsentReports: unsentReports,
                                    close: settingsClose, onChoose: { splitChoice += 1 })
                        .frame(width: sidebarWidth)
                        .padding(.leading, 10)
                        .padding(.vertical, 10)
                        .modifier(PhoneSavedProfilesSync(isActive: true))
                        .task { await model.load() }
                        .task { await countUnsentReports() }
                        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
                            Task { await countUnsentReports() }
                        }
                }
            }
            .environment(\.colorScheme, .dark)
            .tint(.white)
            .onChange(of: besideSidebar, initial: true) { $splitPath.openFirstPage(besideSidebar: besideSidebar) }
        }
    }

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
