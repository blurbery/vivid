#if os(iOS)
import SwiftUI

extension SettingsView {
    /// Settings > General > Customise Tab Bar.
    struct TabBarEditor: View {
        @State private var preferences = UICustomizationPreferences.shared
        @AppStorage private var swapsUtilities: Bool
        @AppStorage private var showsDownloads: Bool
        @AppStorage private var showsCalendar: Bool
        @AppStorage private var showsLive: Bool
        @Environment(\.scenePhase) private var scenePhase

        init() {
            _swapsUtilities = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities"))
            _showsDownloads = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showDownloadsTab"))
            _showsCalendar = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab"))
            _showsLive = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
        }

        /// Home and the saved tab that places Library, in bar order. The
        /// saved Movies, Series and For You tabs stay in the menu.
        private var visibleItems: [PrimaryMenuItem] {
            let saved = preferences.resolvedPrimaryMenuItems()
            let anchor = tvTabBarLibraryAnchor(in: saved)
            return saved.filter { $0.isHome || $0 == anchor }
        }

        private var previewItems: [MainTabDestination] {
            var destinations = libraryMainTabDestinations(menuItems: preferences.resolvedPrimaryMenuItems())
            if showsLive { destinations.append(.app(.live)) }
            if showsCalendar { destinations.append(.app(.calendar)) }
            if showsDownloads { destinations.append(.app(.downloads)) }
            return destinations
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "Customise Tab Bar", subtitle: "Reorder tabs. Changes save automatically.",
                                                            systemImage: "rectangle.3.group")) {
                previewSection
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Downloads & Calendar"), footer: HomeSettingsCopy.footer(
                    String(localized: "Calendar sits just before Downloads in the tab bar."), HomeSettingsCopy.synced
                )) {
                    tabSwitch(isOn: $showsDownloads, title: "Downloads",
                              label: showsDownloads ? Text("Hide Downloads tab") : Text("Show Downloads tab"))
                    tabSwitch(isOn: $showsCalendar, title: "Calendar", divided: true,
                              label: showsCalendar ? Text("Hide Calendar tab") : Text("Show Calendar tab"))
                }
                HomeSettingsGroup(footer: HomeSettingsCopy.footer(
                    String(localized: "Live plays your collections, series, studios and people as channels that are always on. Turning it off keeps your channels."), HomeSettingsCopy.synced
                )) {
                    tabSwitch(isOn: $showsLive, title: "Live",
                              label: showsLive ? Text("Hide Live tab") : Text("Show Live tab"))
                }
                if let message = preferences.capabilityMessage {
                    HomeSettingsGroup { notice(message) }
                }
                if preferences.hasDeviceOverrides {
                    HomeSettingsGroup(footer: String(localized: "Clearing the device override makes the controls below apply to all like-family devices on this profile.")) {
                        notice(String(localized: "This device has older device-specific interface settings that override family sync."))
                        let disabled = preferences.isSaving || !preferences.allowsEditing
                        Button { preferences.useFamilySettings() } label: {
                            Text(useSyncedTitle).foregroundStyle(.white).homeSettingsRow(divided: true)
                        }
                        .buttonStyle(SettingsPanelRowStyle())
                        .disabled(disabled)
                        .opacity(disabled ? 0.45 : 1)
                    }
                }
                menuSection
                if let error = preferences.syncErrorMessage, error != preferences.capabilityMessage {
                    HomeSettingsGroup { notice(error) }
                }
            }
            .settingsHomeStage(zoom: 1.75, openTabs: previewItems)
            .task { await preferences.refresh() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await preferences.refresh() }
            }
        }

        private func notice(_ message: String) -> some View {
            Text(verbatim: message)
                .font(.subheadline)
                .foregroundStyle(SettingsStagePalette.ink.opacity(0.7))
                .homeSettingsRow()
        }

        private var previewSection: some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Tab Bar Preview"),
                              footer: String(localized: "Search and Profile stay separate from your tabs and can only swap places.")) {
                Button { swapsUtilities.toggle() } label: {
                    Text("Swap Search and Profile")
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255).opacity(0.3), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityValue(swapsUtilities ? Text("Profile on the left, Search on the right")
                                                   : Text("Search on the left, Profile on the right"))
                .accessibilityHint("Swaps the Search and Profile buttons at the ends of the tab bar")
                .frame(maxWidth: .infinity)
                .homeSettingsRow()
            }
        }

        private func tabSwitch(isOn: Binding<Bool>, title: LocalizedStringKey, divided: Bool = false, label: Text) -> some View {
            HStack(spacing: 12) {
                HomeVisibilityButton(visible: isOn.wrappedValue, label: label) { isOn.wrappedValue.toggle() }
                Text(title).opacity(isOn.wrappedValue ? 1 : 0.42)
            }
            .homeSettingsRow(divided: divided)
        }

        private var useSyncedTitle: LocalizedStringKey {
            switch AppleDeviceIdentity.current.clientFamily {
            case "mobile": "Use Synced Mobile Settings"
            case "tablet": "Use Synced Tablet Settings"
            case "desktop": "Use Synced Desktop Settings"
            default: "Use Synced Family Settings"
            }
        }

        private var menuSection: some View {
            let visible = visibleItems
            let disabled = !preferences.allowsEditing || preferences.primaryMenuUsesDeviceOverride
            let footer = HomeSettingsCopy.footer(
                String(localized: "Home and Library stay visible. Use the arrows to reorder them. Downloads, Calendar and Live have their own switches above."),
                HomeSettingsCopy.synced,
                String(localized: "An older setting saved on this \(HomeSettingsCopy.device) takes its place until you clear it.")
            )
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Primary Menu"), footer: footer) {
                ForEach(visible) { item in
                    let title = item.isHome ? item.title : MainTabDestination.library.title
                    HStack(spacing: 12) {
                        Text(verbatim: title)
                        Spacer(minLength: 0)
                        if !item.isHome {
                            HomeMoveButtons(title: title, canMoveUp: canMove(item, by: -1, in: visible),
                                            canMoveDown: canMove(item, by: 1, in: visible)) { offset in
                                move(item, by: offset, in: visible)
                            }
                        }
                    }
                    .homeSettingsRow(divided: item != visible.first)
                    .disabled(disabled)
                    .opacity(disabled ? 0.45 : 1)
                }
            }
        }

        private func canMove(_ item: PrimaryMenuItem, by offset: Int, in visible: [PrimaryMenuItem]) -> Bool {
            guard let index = visible.firstIndex(of: item) else { return false }
            return !item.isHome && visible.indices.contains(index + offset)
        }

        private func move(_ item: PrimaryMenuItem, by offset: Int, in visible: [PrimaryMenuItem]) {
            guard canMove(item, by: offset, in: visible) else { return }
            // Home goes after or before every other saved tab, so Movies,
            // Series and For You keep their own order.
            let saved = preferences.resolvedPrimaryMenuItems()
            preferences.setPrimaryMenuItems(tabBarMenu(saved, libraryLeads: offset < 0))
        }
    }

    /// Settings > Home > Home Sections: which Home rows show, and their
    /// order.
    struct HomeSectionsEditor: View {
        @State private var preferences = HomeSectionPreferences.shared
        @State private var smartDraft: SmartHomeDraft?
        @State private var sections: [ResolvedSection] = []
        @State private var isLoading = false
        @State private var failed = false
        @State private var editing = false
        @State private var previewRow: SettingsHomeRowTarget = .first

        private var rows: [ResolvedSection] { preferences.editorSections(sections) }

        var body: some View {
            let arranged = rows
            List {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        SettingsPageHeader(title: "Home Sections", subtitle: "", systemImage: "rectangle.3.group")
                        Button { editing.toggle() } label: {
                            Text(editing ? "Done" : "Edit")
                                .font(.body.weight(.medium))
                                .padding(.horizontal, 6)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    Text("Choose up to 12 Home rows. Spotlight has its own slot, even when hidden.")
                        .font(.footnote)
                        .foregroundStyle(SettingsStagePalette.secondary)
                        .padding(.horizontal, 16)
                }
                .settingsPageHeaderRow()
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                if isLoading && arranged.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else if arranged.isEmpty {
                    ContentUnavailableView {
                        Label("No Home Sections", systemImage: failed ? "wifi.exclamationmark" : "rectangle.3.group")
                    } description: {
                        Text(failed
                             ? "Vivid couldn’t refresh the Home rows. Try again when the server is reachable."
                             : "Home has no populated rows to arrange yet.")
                    }
                } else {
                    Section {
                        ForEach(Array(arranged.enumerated()), id: \.element.id) { index, section in
                            row(section, at: index, in: arranged)
                                .homeSettingsRow(divided: index > 0)
                                .listRowBackground(SettingsStagePalette.panel)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets())
                        }
                        .onMove { from, to in
                            reorder(arranged, from: from, to: to)
                        }
                    } footer: {
                        Text(verbatim: HomeSettingsCopy.footer(
                            String(localized: "\(preferences.visibleRowCount) of 12 rows enabled. Hide a row before showing another when all 12 are enabled."),
                            HomeSettingsCopy.synced
                        ))
                        .font(.footnote)
                        .foregroundStyle(SettingsStagePalette.secondary)
                        .padding(.top, 16)
                    }
                }
            }
            .listSectionSpacing(0)
            .settingsListSideMargins()
            .settingsListChrome()
            .settingsHomeStage(rowsAt: previewRow)
            .navigationTitle("")
            // No `duoRefreshLayout()`: beside the Duo's strip it set the
            // list's margin to the strip's width, which left the panels
            // touching the strip. The list keeps its own margins, as the
            // Settings list does.
            .refreshable { await load() }
            .navigationDestination(item: $smartDraft) { SmartHomeEditor($0) }
            .task { await load() }
        }

        private func reorder(_ arranged: [ResolvedSection], from: IndexSet, to: Int) {
            if let index = from.first { previewRow = .section(arranged[index].id) }
            var ids = arranged.map(\.id)
            ids.move(fromOffsets: from, toOffset: to)
            preferences.setOrder(ids)
        }

        private func row(_ section: ResolvedSection, at index: Int, in arranged: [ResolvedSection]) -> some View {
            let visible = preferences.isVisible(section.id)
            let custom = preferences.smartRows.first { $0.id == section.id }
            return HStack(spacing: 12) {
                HomeVisibilityButton(visible: visible, label: visible ? Text("Hide \(section.title)") : Text("Show \(section.title)"),
                                     disabled: !visible && preferences.visibleRowCount >= HomeSectionPreferences.maximumVisibleRows) {
                    if visible {
                        let preceding = arranged.prefix(index).last { preferences.isVisible($0.id) && !$0.items.isEmpty }
                        previewRow = preceding.map { .section($0.id) } ?? .first
                    } else {
                        previewRow = .section(section.id)
                    }
                    preferences.setVisible(!visible, sectionId: section.id)
                    if !visible { Task { await refreshFromServer() } }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: section.title)
                    Group {
                        if let custom {
                            Text(verbatim: preferences.smartStatus(section.id) ?? custom.libraryName)
                        } else {
                            Text("\(section.items.count) items")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(SettingsStagePalette.secondary)
                }
                .opacity(visible ? 1 : 0.42)
                Spacer(minLength: 0)
                if editing {
                    HomeMoveButtons(title: section.title, canMoveUp: index > 0, canMoveDown: index + 1 < arranged.count) { offset in
                        reorder(arranged, from: IndexSet(integer: index), to: offset < 0 ? index - 1 : index + 2)
                    }
                } else if let custom {
                    Button {
                        smartDraft = SmartHomeDraft(editing: custom)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 20))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding([.vertical, .trailing], -8)
                    .accessibilityLabel("Edit \(custom.name)")
                }
            }
            .foregroundStyle(SettingsStagePalette.ink)
        }

        private func load() async {
            preferences.refresh()
            if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                preferences.enforceVisibleRowLimit(in: cached.sections)
                sections = cached.sections
            }
            await refreshFromServer()
        }

        private func refreshFromServer() async {
            isLoading = sections.isEmpty
            failed = false
            defer { isLoading = false }
            do {
                let response = try await StartupContentPrefetcher.fetchHomeSections()
                guard !Task.isCancelled else { return }
                preferences.enforceVisibleRowLimit(in: response.sections)
                sections = response.sections
                SettingsMiniatureModel.shared.load()
            } catch {
                if !Task.isCancelled && sections.isEmpty { failed = true }
            }
        }
    }
}

private struct HomeVisibilityButton: View {
    let visible: Bool
    let label: Text
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: visible ? "eye" : "eye.slash")
                .font(.system(size: 22))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.28 : 1)
        .padding(.leading, -10)
        .padding(.vertical, -8)
        .accessibilityLabel(label)
    }
}

private struct HomeMoveButtons: View {
    let title: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            arrow(-1, enabled: canMoveUp)
            arrow(1, enabled: canMoveDown)
        }
        .buttonStyle(.plain)
        .padding([.vertical, .trailing], -8)
    }

    private func arrow(_ offset: Int, enabled: Bool) -> some View {
        Button { move(offset) } label: {
            Image(systemName: offset < 0 ? "arrow.up" : "arrow.down")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.28)
        .accessibilityLabel(offset < 0 ? Text("Move \(title) up") : Text("Move \(title) down"))
    }
}
#endif
