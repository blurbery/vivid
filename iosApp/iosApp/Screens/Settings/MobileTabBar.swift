#if os(iOS)
import SwiftUI

/// The iPhone and iPad tab bar: the tabs on a glass capsule between the
/// Search and Profile buttons. The app shows the compact bar, across the
/// bottom trailing corner or down the Duo's side strip; Settings previews
/// the full-width one.
struct MobileGlassNavigationBar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        var icon: String = "house"
        var selectedIcon: String? = nil
    }

    let items: [Item]
    let selectedID: String?
    let onSelect: (String) -> Void
    let onSearch: () -> Void
    let onProfile: () -> Void
    /// Switches to a saved profile chosen from the avatar's menu. Nil leaves
    /// the avatar without one, as in Settings' preview of the bar.
    let onChooseAccount: ((TVSavedAccount) -> Void)?
    let isVertical: Bool
    /// The app's own bar: only as long as what it shows, with a round
    /// highlight on the selected tab. The full-width bar stretches its tabs
    /// to fill the width it's given.
    let isCompact: Bool
    /// The compact bar minimised: only Search and the selected tab's symbol
    /// show, and tapping the symbol opens the bar.
    let isCollapsed: Bool
    let onExpand: () -> Void

    /// The compact bar's tab rows and its round highlight.
    private static let compactRowHeight: CGFloat = 44
    private static let compactHighlightSize: CGFloat = 36

    @AppStorage private var swapsUtilities: Bool
    @State private var currentProfile = CurrentProfileStore.shared
    @State private var accounts = TVSavedAccountStore.shared

    init(items: [Item], selectedID: String?, onSelect: @escaping (String) -> Void,
         onSearch: @escaping () -> Void = {}, onProfile: @escaping () -> Void = {},
         onChooseAccount: ((TVSavedAccount) -> Void)? = nil, isVertical: Bool = false,
         isCompact: Bool = false, isCollapsed: Bool = false, onExpand: @escaping () -> Void = {}) {
        self.items = items
        self.selectedID = selectedID
        self.onSelect = onSelect
        self.onSearch = onSearch
        self.onProfile = onProfile
        self.onChooseAccount = onChooseAccount
        self.isVertical = isVertical
        self.isCompact = isCompact
        self.isCollapsed = isCollapsed
        self.onExpand = onExpand
        _swapsUtilities = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities"))
    }

    /// How long the compact bar is when open with this many tabs: its end
    /// padding, Search, the tabs and the profile, with their dividers and
    /// 4-point gaps. Beside the Duo's side strip, page tabs are capped to
    /// the same length.
    static func compactLength(tabCount: Int) -> CGFloat {
        let tabs = CGFloat(max(tabCount, 1))
        let contents = 2 * 44 + 2 * 1 + tabs * compactRowHeight
        let gaps = 4 * (4 + (tabs - 1))
        return 2 * 7 + contents + gaps
    }

    private var compactAxis: AnyLayout {
        isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    }

    var body: some View {
        if isCompact {
            compactAxis { compactArrangement(spacing: 4) }
                .buttonStyle(.plain)
                .padding(isVertical ? .vertical : .horizontal, 7)
                .frame(width: isVertical ? 50 : nil, height: isVertical ? nil : 50)
                .vividGlass(in: Capsule())
                // The platter glass has no rim.
                .overlay(Capsule().strokeBorder(.white.opacity(PhoneDuo.usesPlatterGlass ? 0 : 0.22), lineWidth: 1).allowsHitTesting(false))
        } else {
            ViewThatFits(in: .horizontal) {
                horizontalArrangement(spacing: 4)
                horizontalArrangement(spacing: 2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 7)
            .frame(height: 50)
            .vividGlass(in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1).allowsHitTesting(false))
            .frame(maxWidth: 420)
        }
    }

    private func horizontalArrangement(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            leadingUtility
            divider(width: 1, height: 24)
            HStack(spacing: spacing) {
                ForEach(items) { item in
                    itemButton(item)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            divider(width: 1, height: 24)
            trailingUtility
        }
    }

    /// The divider between the compact bar's groups, across its axis.
    private var compactDivider: some View {
        divider(width: isVertical ? 24 : 1, height: isVertical ? 1 : 24)
    }

    /// The compact bar, across the bottom trailing corner or down the Duo's
    /// side strip, in the usual order:
    /// Search, the tabs, then the profile. Minimised, only Search and the selected tab show. The
    /// same views stay on screen as the bar opens, so they slide to their
    /// places rather than swap. Swapping the utilities puts Search last.
    @ViewBuilder
    private func compactArrangement(spacing: CGFloat) -> some View {
        // Minimised, the selected tab shows. If the selection isn't one of
        // the tabs, as when a hidden tab is selected, the first tab stands
        // in without the highlight, so there is always something to tap to
        // open the bar.
        let current = items.first { $0.id == selectedID } ?? items.first
        let shown = isCollapsed ? [current].compactMap { $0 } : items
        // Search shows minimised too; the profile only when the bar is open.
        if !swapsUtilities {
            searchButton
            compactDivider
        } else if !isCollapsed {
            profileButton.transition(.opacity)
            compactDivider
        }
        compactAxis {
            ForEach(shown) { item in
                compactItemButton(item)
                    .transition(.opacity)
            }
        }
        .frame(width: isVertical ? 44 : nil, height: isVertical ? nil : 44)
        if swapsUtilities {
            compactDivider
            searchButton
        } else if !isCollapsed {
            compactDivider
            profileButton.transition(.opacity)
        }
    }

    private func divider(width: CGFloat, height: CGFloat) -> some View {
        Rectangle()
            .fill(.white.opacity(0.2))
            .frame(width: width, height: height)
    }

    private func itemButton(_ item: Item) -> some View {
        let isSelected = item.id == selectedID
        let icon = isSelected ? (item.selectedIcon ?? item.icon) : item.icon
        return Button { onSelect(item.id) } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.7))
                .background(isSelected ? Color.white : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // The tabs are symbols only, so at the larger text sizes a touch and
        // hold shows the tab's name, as the system tab bar does.
        .accessibilityShowsLargeContentViewer { Label(item.title, systemImage: icon) }
    }

    /// A row up to 44 points long, shrinking if the bar is short of room,
    /// with the selected tab in a circle.
    private func compactItemButton(_ item: Item) -> some View {
        let isSelected = item.id == selectedID
        let icon = isSelected ? (item.selectedIcon ?? item.icon) : item.icon
        let highlight = Self.compactHighlightSize
        // Minimised, the one tab showing opens the bar.
        return Button { isCollapsed ? onExpand() : onSelect(item.id) } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.7))
                .frame(width: highlight, height: highlight)
                .background(isSelected ? Color.white : Color.clear, in: Circle())
                .frame(maxWidth: isVertical ? .infinity : Self.compactRowHeight,
                       maxHeight: isVertical ? Self.compactRowHeight : .infinity)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // The tabs are symbols only, so at the larger text sizes a touch and
        // hold shows the tab's name, as the system tab bar does.
        .accessibilityShowsLargeContentViewer { Label(item.title, systemImage: icon) }
        .accessibilityHint(isCollapsed ? Text("Shows all tabs and your profile") : Text(verbatim: ""))
    }

    @ViewBuilder
    private var leadingUtility: some View {
        if swapsUtilities { profileButton } else { searchButton }
    }

    @ViewBuilder
    private var trailingUtility: some View {
        if swapsUtilities { searchButton } else { profileButton }
    }

    private var searchButton: some View {
        Button(action: onSearch) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Search")
        .accessibilityShowsLargeContentViewer { Label("Search", systemImage: "magnifyingglass") }
    }

    /// A tap opens Settings. With more than one saved profile, a touch and
    /// hold lists them to switch to. That menu takes the place of the Large
    /// Content Viewer, which also opens on a hold; its own text is large at
    /// those sizes.
    @ViewBuilder
    private var profileButton: some View {
        if let onChooseAccount, accounts.accounts.count > 1 {
            Menu {
                ForEach(accounts.accounts) { account in
                    Toggle(isOn: Binding(
                        get: { accounts.isCurrent(account) },
                        set: { _ in onChooseAccount(account) }
                    )) {
                        Text(verbatim: menuName(account))
                    }
                }
            } label: {
                avatar
            } primaryAction: {
                onProfile()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .menuOrder(.fixed)
            .accessibilityLabel("Profile settings")
            .accessibilityActions {
                ForEach(accounts.otherAccounts) { account in
                    Button("Switch to \(menuName(account))") { onChooseAccount(account) }
                }
            }
        } else {
            Button(action: onProfile) { avatar }
                .accessibilityLabel("Profile settings")
                .accessibilityShowsLargeContentViewer { Label("Profile settings", systemImage: "person.crop.circle") }
        }
    }

    private var avatar: some View {
        let profile = currentProfile.profile ?? accounts.activeAccount?.profile
        return ProfileAvatarView(avatar: profile?.avatarEmoji, imageUrl: profile?.avatarImageUrl,
                                 name: profile?.name ?? "", size: 32)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    /// Profiles sharing a name are told apart by their server, as in Settings.
    /// Two Emby or Jellyfin servers can share a label too ("Emby"), so then
    /// it's the server's own name when it has one, never its address.
    private func menuName(_ account: TVSavedAccount) -> String {
        let name = account.displayName
        let namesakes = accounts.accounts.filter { $0.id != account.id && $0.displayName == name }
        guard !namesakes.isEmpty else { return name }
        let entry = ServerRegistry.shared.entry(with: account.serverID)
        var server = account.serverLabel
        // A Silo server that hasn't given its name has its address there.
        if server == entry?.url { server = MediaServerProvider.forServerID(account.serverID).name }
        if namesakes.contains(where: { $0.serverLabel == server }),
           let ownName = entry?.fetchedName, !ownName.isEmpty {
            server = ownName
        }
        return String(localized: "\(name) (\(server))",
                      comment: "A saved profile's name with its server, when two profiles share a name")
    }
}
#endif
