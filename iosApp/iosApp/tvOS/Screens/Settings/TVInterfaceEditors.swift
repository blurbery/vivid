#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// The layout every pushed editor page shares.
    fileprivate struct EditorPage<Content: View>: View {
        var hasPane = false
        @ViewBuilder let content: Content

        var body: some View {
            // The pane is the shell's shared one; this page keeps its
            // place free, so opening the page doesn't move the pane.
            HStack(alignment: .top, spacing: 89) {
                if hasPane { Color.clear.frame(width: 640, height: 1) }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        content
                    }
                    .frame(maxWidth: hasPane ? TVSettingsLayout.contentWidth : 1200, alignment: .leading)
                    .padding(.bottom, 260)
                }
                .frame(width: hasPane ? TVSettingsLayout.contentWidth : 1200)
                .padding(.top, hasPane ? 150 : 45)
            }
            .environment(\.tvSettingsHasPane, hasPane)
            .ignoresSafeArea(hasPane ? .all : [], edges: .all)
            .tvSettingsPageSurface()
            .tvSettingsPaneHost(hasPane)
        }
    }

    /// Passive metadata next to the row's native action buttons.
    fileprivate struct EditorLabel: View {
        let title: Text
        let subtitle: Text
        var hidden = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                title.font(.tvSettings(26, weight: .medium))
                subtitle.font(.tvSettings(19)).opacity(0.6)
            }
            .opacity(hidden ? 0.5 : 1)
            .padding(.horizontal, 30)
            .padding(.vertical, 21)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .background(TVSettingsPalette.groupFill, in: RoundedRectangle(cornerRadius: 26))
            .accessibilityElement(children: .combine)
        }
    }

    private struct EditorButtonStyle: ButtonStyle {
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.tvSettings(24, weight: .semibold))
                .frame(width: 84, height: 84)
                .foregroundStyle(focused ? Color.black : Color.vividOnSurface)
                .background(focused ? Color.vividOnSurface : TVSettingsPalette.groupFill,
                            in: RoundedRectangle(cornerRadius: 26))
                .opacity(enabled ? 1 : 0.3)
                .focusEffectDisabled()
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }

    /// The small square arrow and eye buttons.
    fileprivate struct EditorSymbolButton: View {
        let systemName: String
        let label: Text
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Image(systemName: systemName)
            }
            .buttonStyle(EditorButtonStyle())
            .accessibilityLabel(label)
        }
    }

    // MARK: - Home Sections

    /// Home > Home Sections: which Home rows show, and their order.
    struct HomeSectionsEditorPage: View {
        private enum EditorFocus: Hashable {
            case done, edit
            case up(String), down(String), eye(String), customise(String)
        }

        @State private var preferences = HomeSectionPreferences.shared
        @State private var smartDraft: SmartHomeDraft?
        @State private var sections: [ResolvedSection] = []
        @State private var isLoading = false
        @State private var failed = false
        @State private var isEditing = false
        @State private var isClosing = false
        @FocusState private var focus: EditorFocus?
        @Namespace private var scope
        @Environment(\.dismiss) private var dismiss

        private var rows: [ResolvedSection] { preferences.editorSections(sections) }

        var body: some View {
            let arranged = rows
            EditorPage {
                TVSettingsPageHeader(title: "Home Sections")
                TVSettingsGroup {
                    Button { isEditing.toggle() } label: {
                        TVSettingsRowLabel(title: isEditing ? Text("Done Editing") : Text("Edit"), detail: nil)
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .tvSettingsEnabled(arranged.count >= 2)
                    .focused($focus, equals: .edit)
                    Button(action: close) { TVSettingsRowLabel(title: "Done") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                        .focused($focus, equals: .done)
                }
                .focusSection()
                TVSettingsFooter(isEditing ? "Move rows into your preferred order."
                                           : "Choose up to 12 Home rows. Spotlight has its own slot, even when hidden.")
                if isLoading && arranged.isEmpty {
                    ProgressView()
                        .tint(Color.vividOnSurface)
                        .frame(maxWidth: .infinity)
                        .frame(height: TVSettingsLayout.scaled(160))
                } else if arranged.isEmpty {
                    TVSettingsFooter(failed
                                     ? "Vivid couldn’t refresh the Home rows. Try again when the server is reachable."
                                     : "Home has no populated rows to arrange yet.")
                } else {
                    VStack(spacing: 12) {
                        // Editing a saved row can change its ID while its page is open.
                        ForEach(arranged.enumerated().map { (id: preferences.screenID($1.id), index: $0, section: $1) },
                                id: \.id) { item in
                            row(item.section, id: item.id, index: item.index, count: arranged.count)
                        }
                    }
                    .focusSection()
                    let note = isEditing
                        ? String(localized: "Use the arrow buttons to move rows. The new order saves immediately.")
                        : String(localized: "\(preferences.visibleRowCount) of 12 rows enabled. Hide a row before showing another when all 12 are enabled. Hidden rows keep their settings and can still supply Spotlight.")
                    TVSettingsFooter(TVSettingsScope.footer(note, TVSettingsScope.synced))
                }
            }
            .focusScope(scope)
            .defaultFocus($focus, .done)
            .onExitCommand {
                if isEditing {
                    isEditing = false
                    if case .up = focus { focus = .edit }
                    if case .down = focus { focus = .edit }
                } else {
                    close()
                }
            }
            .onDisappear { if smartDraft == nil { isClosing = true } }
            .navigationDestination(item: $smartDraft) { SmartHomeEditor($0) }
            .task { await load() }
        }

        private func row(_ section: ResolvedSection, id: String, index: Int, count: Int) -> some View {
            let visible = preferences.isVisible(section.id)
            let custom = preferences.smartRows.first { $0.id == section.id }
            let subtitle = custom.map { Text(verbatim: preferences.smartStatus(section.id) ?? $0.libraryName) }
                ?? Text("\(section.items.count) items")
            return HStack(alignment: .top, spacing: 14) {
                EditorLabel(title: Text(verbatim: section.title), subtitle: subtitle, hidden: !visible)
                if isEditing {
                    EditorSymbolButton(systemName: "arrow.up", label: Text("Move \(section.title) earlier")) {
                        move(section.id, by: -1)
                    }
                    .disabled(index == 0)
                    .focused($focus, equals: .up(id))
                    EditorSymbolButton(systemName: "arrow.down", label: Text("Move \(section.title) later")) {
                        move(section.id, by: 1)
                    }
                    .disabled(index == count - 1)
                    .focused($focus, equals: .down(id))
                }
                if let custom {
                    EditorSymbolButton(systemName: "pencil", label: Text("Edit")) {
                        smartDraft = SmartHomeDraft(editing: custom)
                    }
                    .focused($focus, equals: .customise(id))
                }
                EditorSymbolButton(systemName: visible ? "eye" : "eye.slash",
                                   label: visible ? Text("Hide \(section.title)") : Text("Show \(section.title)")) {
                    withAnimation(.easeOut(duration: 0.12)) {
                        preferences.setVisible(!visible, sectionId: section.id)
                    }
                }
                .disabled(!visible && preferences.visibleRowCount >= HomeSectionPreferences.maximumVisibleRows)
                .focused($focus, equals: .eye(id))
            }
            .focusSection()
        }

        private func move(_ id: String, by offset: Int) {
            var ids = rows.map(\.id)
            guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return }
            ids.swapAt(index, index + offset)
            let landed = index + offset
            let screenID = preferences.screenID(id)
            let target: EditorFocus? = landed == 0 ? .down(screenID) : landed == ids.count - 1 ? .up(screenID) : nil
            preferences.setOrder(ids)
            // Only a boundary move disables the button that was pressed.
            if let target { focus = target }
        }

        private func close() {
            guard !isClosing else { return }
            isClosing = true
            dismiss()
        }

        private func load() async {
            preferences.refresh()
            if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                preferences.enforceVisibleRowLimit(in: cached.sections)
                sections = cached.sections
            }
            isLoading = sections.isEmpty
            defer { isLoading = false }
            do {
                let response = try await StartupContentPrefetcher.fetchHomeSections()
                guard !Task.isCancelled else { return }
                preferences.enforceVisibleRowLimit(in: response.sections)
                sections = response.sections
            } catch {
                if !Task.isCancelled && sections.isEmpty { failed = true }
            }
        }
    }

    // MARK: - Tab bar

    /// The existing notch labels in their expanded state.
    fileprivate struct TabBarPreview: View {
        struct Tab: Hashable {
            let id: String
            let title: String
            let symbol: String
        }

        let tabs: [Tab]
        let swapsUtilities: Bool

        @Namespace private var highlight

        var body: some View {
            HStack(spacing: VividTheme.Skyline.tabSpacing) {
                utility(search: !swapsUtilities)
                TVTopMenuDivider()
                ForEach(tabs, id: \.id) { tab in
                    TVTopMenuTabLabel(symbol: tab.symbol, title: tab.title,
                                      isSelected: tab.id == tabs.first?.id,
                                      isFocused: false, barHasFocus: true, highlight: highlight)
                }
                TVTopMenuDivider()
                utility(search: swapsUtilities)
            }
            .fixedSize()
            .modifier(TVTopMenuNotchChrome())
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tab bar preview")
        }

        @ViewBuilder
        private func utility(search: Bool) -> some View {
            if search {
                TVTopMenuSearchLabel(isFocused: false, highlight: highlight)
            } else {
                TVTopMenuProfileLabel(profile: CurrentProfileStore.shared.profile, isFocused: false, highlight: highlight)
            }
        }
    }

    /// General > Customise Tab Bar on Apple TV.
    struct TabBarEditorPage: View {
        @State private var preferences = UICustomizationPreferences.shared
        @AppStorage private var swapsUtilities: Bool
        @AppStorage private var showsCalendar: Bool
        @AppStorage private var showsLive: Bool
        @Environment(\.dismiss) private var dismiss

        init() {
            _swapsUtilities = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities"))
            _showsCalendar = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab"))
            _showsLive = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
        }

        /// Home and the saved tab that places Library, in bar order.
        private var visibleItems: [PrimaryMenuItem] {
            TVSettingsView.tabBarItems(preferences.resolvedPrimaryMenuItems())
        }

        private var canEdit: Bool {
            tvCustomizationMutationIsEnabled(allowsEditing: preferences.allowsEditing,
                                             usesDeviceMenuOverride: preferences.primaryMenuUsesDeviceOverride,
                                             changesFamilyMenu: true)
        }

        var body: some View {
            EditorPage {
                TVSettingsPageHeader(title: "Customise Tab Bar")
                searchAndProfile
                visibleSection
                liveSection
                calendarSection
                TVSettingsFooter(TVSettingsScope.footer(
                    String(localized: "Changes save automatically. Home and Library stay visible; press Back to return."),
                    TVSettingsScope.synced))
            }
            .safeAreaInset(edge: .top, spacing: 0) { preview }
            .ignoresSafeArea(edges: .top)
            .onExitCommand { dismiss() }
        }

        // MARK: Preview

        private var preview: some View {
            let visible = visibleItems
            var tabs = visible.map {
                TabBarPreview.Tab(id: $0.id, title: TVSettingsView.tabBarTitle($0), symbol: TVSettingsView.tabBarSymbol($0))
            }
            if showsCalendar, let library = visible.firstIndex(where: { !$0.isHome }) {
                let calendar = TabBarPreview.Tab(id: "vivid.calendar", title: AppTab.calendar.title,
                                                 symbol: AppTab.calendar.icon)
                tabs.insert(calendar, at: library + 1)
            }
            if showsLive, let library = visible.firstIndex(where: { !$0.isHome }) {
                let live = TabBarPreview.Tab(id: "vivid.live", title: AppTab.live.title, symbol: AppTab.live.icon)
                tabs.insert(live, at: library + 1)
            }
            return TabBarPreview(tabs: tabs, swapsUtilities: swapsUtilities)
        }

        // MARK: Groups

        // Each heading, group and footer below flattens into the page's
        // own stack, so every heading sits a full page gap above its group.

        private var searchAndProfile: some View {
            Group {
                TVSettingsSectionHeader("SEARCH & PROFILE")
                TVSettingsGroup {
                    Button { swapsUtilities.toggle() } label: {
                        TVSettingsRowLabel(title: "Swap Search and Profile",
                                           detail: swapsUtilities ? "Profile on the left · Search on the right"
                                                                  : "Search on the left · Profile on the right")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
                TVSettingsFooter("Search and Profile stay at opposite ends. Only the tabs below move within the centre.")
                if let message = preferences.capabilityMessage {
                    TVSettingsFooter(message)
                }
                if preferences.primaryMenuUsesDeviceOverride {
                    TVSettingsFooter("This Apple TV has an older tab-bar override.")
                }
            }
        }

        private var visibleSection: some View {
            let visible = visibleItems
            return Group {
                TVSettingsSectionHeader("VISIBLE DESTINATIONS")
                VStack(spacing: 12) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                        let title = TVSettingsView.tabBarTitle(item)
                        HStack(alignment: .top, spacing: 14) {
                            EditorLabel(title: Text(verbatim: title),
                                        subtitle: Text("Shown in the tab bar. Use the arrows to change its position."))
                            EditorSymbolButton(systemName: "arrow.up", label: Text("Move \(title) earlier")) {
                                setLibraryLeads(item.isHome ? false : true)
                            }
                            .disabled(index == 0)
                            EditorSymbolButton(systemName: "arrow.down", label: Text("Move \(title) later")) {
                                setLibraryLeads(item.isHome ? true : false)
                            }
                            .disabled(index == visible.count - 1)
                        }
                        .focusSection()
                    }
                }
                .focusSection()
                .disabled(!canEdit)
            }
        }

        private var liveSection: some View {
            let detail: LocalizedStringResource = !showsLive ? "Hidden from the tab bar. Turning Live off keeps your channels."
                : "Your collections, series, studios and people as channels that are always on."
            return Group {
                TVSettingsSectionHeader("LIVE")
                HStack(alignment: .top, spacing: 14) {
                    EditorLabel(title: Text(verbatim: AppTab.live.title), subtitle: Text(detail), hidden: !showsLive)
                    EditorSymbolButton(systemName: showsLive ? "eye" : "eye.slash",
                                       label: showsLive ? Text("Hide Live") : Text("Show Live")) {
                        showsLive.toggle()
                    }
                }
                .focusSection()
            }
        }

        private var calendarSection: some View {
            let detail: LocalizedStringResource = !showsCalendar ? "Hidden from the tab bar."
                : showsLive ? "Shown in the tab bar, after Live." : "Shown in the tab bar, just after Library."
            return Group {
                TVSettingsSectionHeader("CALENDAR")
                HStack(alignment: .top, spacing: 14) {
                    EditorLabel(title: Text("Calendar"), subtitle: Text(detail), hidden: !showsCalendar)
                    EditorSymbolButton(systemName: showsCalendar ? "eye" : "eye.slash",
                                       label: showsCalendar ? Text("Hide Calendar") : Text("Show Calendar")) {
                        showsCalendar.toggle()
                    }
                }
                .focusSection()
            }
        }

        // MARK: Saving

        /// Puts Home after or before every other saved tab. Movies, Series
        /// and For You, which Library stands for here, keep their own order
        /// for the clients that still show them.
        private func setLibraryLeads(_ leads: Bool) {
            let saved = preferences.resolvedPrimaryMenuItems()
            let menu = tabBarMenu(saved, libraryLeads: leads)
            guard menu != saved else { return }
            preferences.setPrimaryMenuItems(menu)
        }
    }

    // MARK: - Home Screen

    /// Home > Spotlight: which Home rows feed the discovery spotlight.
    struct HomeScreenPage: View {
        @State private var spotlight = TVHomeSpotlightPreferences.shared
        @State private var sections: [ResolvedSection] = []
        @State private var isLoading = true
        @State private var failed = false
        @FocusState private var doneFocused: Bool
        @Environment(\.dismiss) private var dismiss

        private var selectedCount: Int { spotlight.selectedRowIDs?.count ?? 0 }

        var body: some View {
            let sources = spotlight.sourceSections(from: sections)
            EditorPage(hasPane: true) {
                TVSettingsPageHeader(title: "Spotlight")
                TVSettingsGroup {
                    Button { dismiss() } label: { TVSettingsRowLabel(title: "Done") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                        .focused($doneFocused)
                }
                if isLoading && sections.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if failed && sections.isEmpty {
                    TVSettingsFooter("Couldn’t load your Home rows.")
                    Button("Try Again") { Task { await load() } }
                } else {
                    TVSettingsGroup {
                        ForEach(sources) { section in
                            spotlightRow(id: section.id, title: section.title)
                        }
                        ForEach(missingIDs(sources), id: \.self) { id in
                            spotlightRow(id: id, title: String(localized: "Unavailable Home row"), unavailable: true)
                        }
                    }
                    .padding(.top, 18)
                    if sources.isEmpty && selectedCount == 0 {
                        TVSettingsFooter("Your Home rows will appear here when your server has media to show.")
                    } else {
                        TVSettingsFooter(spotlightFooter)
                    }
                }
            }
            .defaultFocus($doneFocused, true)
            .onExitCommand { dismiss() }
            .task { await load() }
        }

        private var spotlightFooter: String {
            let note: String
            if selectedCount >= 3 {
                note = String(localized: "To choose a different row, turn off one of the selected rows first.")
            } else if selectedCount == 0 {
                note = String(localized: "The Spotlight is hidden. Choose a row to show it again.")
            } else {
                note = String(localized: "Choose no rows to hide the Spotlight. Changes save automatically.")
            }
            return TVSettingsScope.footer(String(localized: "\(selectedCount) of 3 selected."), note, TVSettingsScope.synced)
        }

        private func missingIDs(_ sources: [ResolvedSection]) -> [String] {
            (spotlight.selectedRowIDs ?? []).filter { id in !sources.contains { $0.id == id } }
        }

        private func spotlightRow(id: String, title: String, unavailable: Bool = false) -> some View {
            let selected = spotlight.selectedRowIDs?.contains(id) == true
            return Button { spotlight.toggle(id) } label: {
                HStack(spacing: TVSettingsLayout.scaled(18)) {
                    TVSettingsValueLabel(title: Text(verbatim: title), subtitle: unavailable ? Text("Remove it from the Spotlight.") : nil)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 34))
                    }
                .font(.tvSettings(26))
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .accessibilityValue(selected ? Text("Selected") : Text("Not selected"))
            .accessibilityHint(!selected && selectedCount >= 3
                               ? Text("Three rows are selected. Turn one off to select this row.")
                               : Text("Toggle spotlight source"))
        }

        private func load() async {
            spotlight.refresh()
            if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                sections = spotlight.candidates(from: cached.sections)
                spotlight.initializeIfNeeded(from: sections)
            }
            isLoading = sections.isEmpty
            failed = false
            defer { isLoading = false }
            do {
                let response = try await StartupContentPrefetcher.fetchHomeSections()
                guard !Task.isCancelled else { return }
                sections = spotlight.candidates(from: response.sections)
                spotlight.initializeIfNeeded(from: sections)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
#endif
