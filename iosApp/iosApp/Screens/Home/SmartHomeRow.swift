import SwiftUI

/// The definition follows the Home layout, independently of Remember filters.
struct SmartHomeRow: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    let libraryId: Int
    let libraryName: String
    var filters: CatalogFilterState
    let mediaType: BrowseMediaType
}

/// Capture the profile at presentation so a delayed action can't affect another profile.
struct SmartHomeDraft: Identifiable, Hashable {
    let row: SmartHomeRow
    let key: String
    let revision: HomeLayoutSync.Edit?
    let editing: Bool
    let skippedLetter: Bool
    let empty: Bool
    var id: String { row.id }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(id)
    }

    @MainActor
    init?(editing row: SmartHomeRow) {
        guard let key = HomeSectionPreferences.shared.smartLayoutKey else { return nil }
        self.key = key
        self.row = row
        revision = HomeSectionPreferences.shared.smartRevision(row.id)
        editing = true
        skippedLetter = false
        empty = false
    }

    @MainActor
    init?(libraryId: Int, libraryName: String, mediaType: BrowseMediaType, filters: CatalogFilterState, empty: Bool) {
        guard let key = HomeSectionPreferences.shared.smartLayoutKey else { return nil }
        self.key = key
        revision = nil
        editing = false
        skippedLetter = filters.namePrefix != nil
        self.empty = empty && !skippedLetter
        var selection = filters
        selection.namePrefix = nil
        row = SmartHomeRow(
            id: "smart:" + UUID().uuidString,
            name: Self.suggestion(libraryName, selection),
            libraryId: libraryId, libraryName: libraryName, filters: selection, mediaType: mediaType
        )
    }

    static func suggestion(_ libraryName: String, _ selection: CatalogFilterState) -> String {
        var parts = selection.activeChips.prefix(3).map(\.label)
        if selection.sort == .addedAt {
            parts.append(selection.sort.directionLabel(for: selection.effectiveOrder))
        } else if selection.sort != .title || parts.isEmpty {
            parts.append(selection.sort.label)
        }
        return ([libraryName] + parts).joined(separator: " · ")
    }
}

struct SmartHomeEditor: View {
    let draft: SmartHomeDraft
    @State private var row: SmartHomeRow
    #if os(tvOS)
    @State private var formHeight = TVSettingsLayout.scaled(400)
    #endif
    @State private var rules = SiloCatalogRules.alwaysOffered(by: .active)
    @State private var checkingSort = false
    @State private var confirmingRemoval = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(_ draft: SmartHomeDraft) {
        self.draft = draft
        _row = State(initialValue: draft.row)
    }

    private var title: Text { Text("Save to Home") }

    var body: some View {
        Group {
            if draft.editing {
                settingsEditor
            } else {
                creationSheet
            }
        }
        .disabled(checkingSort)
        .task {
            // The settings editor's Filter page asks for itself.
            guard !draft.editing else { return }
            rules = await SiloCatalogRules.offered()
        }
        .onChange(of: row.filters) { old, new in
            guard !draft.editing, row.name == SmartHomeDraft.suggestion(row.libraryName, old) else { return }
            row.name = SmartHomeDraft.suggestion(row.libraryName, new)
        }
        .task(id: checkingSort) {
            guard checkingSort else { return }
            defer { checkingSort = false }
            do {
                let connection = try await EmbyConnection.current()
                let version = try await EmbyAdapter(connection: connection).serverVersion()
                try await connection.validate()
                guard !Task.isCancelled else { return }
                guard EmbyAdapter.sortsByLastEpisodeAired(version: version) else {
                    error = String(localized: "This server can’t use these filters or sort order.")
                    return
                }
                save()
            } catch {
                if !Task.isCancelled { self.error = String(localized: "Couldn't save. Try again") }
            }
        }
        #if os(tvOS)
        .tvSystemAlert(verbatim: String(localized: "Home Sections"), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        ), message: error, buttons: [.cancel("OK")])
        #else
        .alert("Home Sections", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: error ?? "")
        }
        #endif
    }

    private func remove() {
        if HomeSectionPreferences.shared.removeSmartRow(draft.row, expectedKey: draft.key, revision: draft.revision) {
            dismiss()
        } else {
            error = String(localized: "Couldn’t Update Item")
        }
    }

    private var settingsEditor: some View {
        #if os(tvOS)
        // Settings pushes this page, so Filter pushes from it on the same stack.
        SmartHomeSettingsPage(title: "Home Sections") {
            TVSettingsSectionHeader(row.libraryName)
            TVSettingsGroup {
                TVSettingsInlineField(title: "Name") {
                    TextField("Required", text: $row.name)
                }
            }
            TVSettingsGroup { controls }
                .menuStyle(.button)
                .buttonStyle(TVSettingsPaneRowStyle())
            if !summary.isEmpty { TVSettingsFooter(summary) }
            TVSettingsGroup {
                Button(action: submit) { TVSettingsRowLabel(title: "Save") }
                    .tvSettingsEnabled(canSave)
                Button { dismiss() } label: { TVSettingsRowLabel(title: "Cancel") }
            }
            TVSettingsGroup {
                Button(role: .destructive) { confirmingRemoval = true } label: {
                    TVSettingsRowLabel(title: "Remove")
                }
                .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
            }
        }
        .onExitCommand { dismiss() }
        .tvSystemAlert("Remove from Home?", isPresented: $confirmingRemoval,
                       message: "Your library and watch history won’t change.",
                       buttons: [.destructive("Remove", action: remove), .cancel("Cancel")])
        #else
        HomeSettingsContent(header: SettingsPageHeader(title: "Home Sections", subtitle: "", systemImage: "rectangle.3.group")) {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader(row.libraryName)) {
                LabeledContent("Name") {
                    TextField("Required", text: $row.name)
                        .foregroundStyle(SettingsStagePalette.ink)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Name")
                }
                .homeSettingsRow()
            }
            HomeSettingsGroup(footer: summary) { controls }
            HomeSettingsGroup {
                Button(action: submit) { Text("Save").homeSettingsRow() }
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.45)
                Button { dismiss() } label: { Text("Close").homeSettingsRow(divided: true) }
            }
            HomeSettingsGroup {
                Button(role: .destructive) { confirmingRemoval = true } label: {
                    Text("Remove").foregroundStyle(.red).frame(maxWidth: .infinity).homeSettingsRow()
                }
                .confirmationDialog("Remove from Home?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                    Button("Remove", role: .destructive, action: remove)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your library and watch history won’t change.")
                }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
        .settingsHomeStage(rowsAt: .section(draft.id))
        #endif
    }

    private var creationSheet: some View {
        #if os(tvOS)
        ZStack {
            Color.black.opacity(0.15).ignoresSafeArea()
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(20)) {
                TVSettingsPageHeader(title: title, subtitle: Text(verbatim: row.libraryName)) {
                    saveButton
                    Button("Cancel") { dismiss() }
                }
                .icon(.symbol("rectangle.3.group"))
                .buttonStyle(TVHomeSectionsControlButtonStyle())
                .focusSection()
                ScrollView {
                    VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(16)) {
                        TVSettingsGroup {
                            TVSettingsRowLabel(title: "Name")
                                .padding(.horizontal, TVSettingsLayout.scaled(24))
                                .padding(.top, TVSettingsLayout.scaled(18))
                            TextField("Name", text: $row.name)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, TVSettingsLayout.scaled(24))
                                .padding(.vertical, TVSettingsLayout.scaled(16))
                        }
                        TVSettingsGroup {
                            controls
                        }
                        .menuStyle(.button)
                        .buttonStyle(TVSettingsPaneRowStyle())
                        notes
                            .font(.tvSettings(19))
                            .foregroundStyle(Color.vividSecondaryText)
                            .padding(.horizontal, TVSettingsLayout.scaled(24))
                    }
                    .padding(.vertical, TVSettingsLayout.scaled(8))
                    .padding(.horizontal, TVSettingsLayout.scaled(12))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        formHeight = $0
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(formHeight, TVSettingsLayout.scaled(504)))
            }
            .frame(maxWidth: TVSettingsLayout.contentWidth)
            .padding(TVSettingsLayout.scaled(24))
            .vividGlass(in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(30), style: .continuous))
        }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.clear)
        .onExitCommand { dismiss() }
        #else
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $row.name)
                } header: {
                    Text(verbatim: row.libraryName)
                }
                Section {
                    controls
                    notes
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .vividScrollContentBackgroundHidden()
            .background(Color.clear)
            .toolbar {
                VividSheetCloseItem { dismiss() }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
        }
        .vividGlassSheet()
        #endif
    }

    private var canSave: Bool {
        !checkingSort && !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var saveButton: some View {
        Button("Save", action: submit).disabled(!canSave)
    }

    private func submit() {
        guard canSave else { return }
        row.name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if MediaServerProvider.active == .emby, row.filters.sort == .lastEpisodeReleased {
            checkingSort = true
        } else {
            save()
        }
    }

    private func save() {
        error = HomeSectionPreferences.shared.saveSmartRow(
            row, expectedKey: draft.key, original: draft.editing ? draft.row : nil, revision: draft.revision
        )
        if error == nil { dismiss() }
    }

    private var summary: String {
        var parts = [String]()
        if row.filters.hasActiveFilters {
            parts.append(row.filters.activeChips.map(\.label).joined(separator: " · "))
        }
        if !SmartHomeQuery.supports(row, provider: .active) {
            parts.append(String(localized: "This server can’t use these filters or sort order."))
        } else if row.filters == draft.row.filters, let status = HomeSectionPreferences.shared.smartStatus(row.id) {
            parts.append(status)
        }
        return parts.joined(separator: " ")
    }

    private var availableSorts: [CatalogSortKey] {
        CatalogSortKey.available(for: row.mediaType).filter {
            $0 != .resolution || !MediaServerProvider.active.usesNativeUser
        }
    }

    @ViewBuilder private var controls: some View {
        let filters = row.filters
        Menu {
            ForEach(availableSorts, id: \.self) { key in
                Button {
                    row.filters.order = filters.sort == key ? filters.effectiveOrder.flipped : nil
                    row.filters.sort = key
                } label: {
                    if filters.sort == key {
                        let direction = filters.effectiveOrder == .asc ? "arrow.up" : "arrow.down"
                        Label(key.label, systemImage: draft.editing ? "checkmark" : direction)
                    } else {
                        Text(verbatim: key.label)
                    }
                }
            }
        } label: {
            let sort = Text(verbatim: filters.sort.label + " · " + filters.sort.directionLabel(for: filters.effectiveOrder))
            #if os(tvOS)
            if draft.editing {
                HStack(spacing: 14) {
                    TVSettingsRowLabel(title: "Sort")
                    sort.font(.tvSettings(24)).opacity(0.68).layoutPriority(1)
                    Image(systemName: "chevron.up.chevron.down").font(.tvSettings(16)).opacity(0.55)
                }
            } else {
                TVSettingsView.PickerRowLabel(title: "Sort", value: sort)
            }
            #else
            if draft.editing {
                HStack(spacing: 10) {
                    Text("Sort").layoutPriority(1)
                    Spacer(minLength: 0)
                    sort.foregroundStyle(SettingsStagePalette.secondary).multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(SettingsStagePalette.chevron)
                }
                .homeSettingsRow()
            } else {
                Label { sort } icon: { Image(systemName: "arrow.up.arrow.down") }
            }
            #endif
        }
        if draft.editing {
            let count = filters.activeChips.count
            let value = count == 0 ? Text("None") : Text(verbatim: count.formatted())
            NavigationLink {
                SmartHomeFilterPage(draft: draft, filters: $row.filters)
            } label: {
                #if os(tvOS)
                TVSettingsView.PickerRowLabel(title: "Filter", value: value)
                #else
                SettingsPanelRow(title: Text("Filter"), value: value, separatorInset: 16) { EmptyView() }
                #endif
            }
        } else {
            SmartHomeFacetOptions(draft: draft) { facets in
                Menu {
                    ForEach(CatalogFacet.available(for: row.mediaType) + CatalogFacet.homeRules, id: \.self) { facet in
                        let options = facets.homeRowPairs(for: facet, offered: rules, chosen: draft.row.filters,
                                                          hasProfile: AuthService.shared.hasProfile)
                        if !options.isEmpty {
                            Menu(facet.title) {
                                ForEach(options, id: \.value) { option in
                                    Toggle(isOn: binding(for: facet, value: option.value)) {
                                        Text(verbatim: option.label)
                                    }
                                    .menuActionDismissBehavior(.disabled)
                                }
                            }
                        }
                    }
                    Button("Reset filters") { row.filters.resetFilters() }
                        .disabled(!filters.canResetFilters)
                } label: {
                    #if os(tvOS)
                    TVSettingsView.PickerRowLabel(title: "Filter", value: Text(verbatim: ""))
                    #else
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                    #endif
                }
            }
        }
        if !MediaServerProvider.active.usesNativeUser {
            #if os(tvOS)
            TVSettingsToggleRow(title: "Match all filters", isOn: filters.matchAll) {
                row.filters.matchAll.toggle()
            }
            #else
            if draft.editing {
                Toggle("Match all filters", isOn: $row.filters.matchAll)
                    .homeSettingsRow(divided: true)
            } else {
                Toggle("Match all filters", isOn: $row.filters.matchAll).tint(Color.vividAccent)
            }
            #endif
        }
    }

    @ViewBuilder private var notes: some View {
        let filters = row.filters
        if filters.hasActiveFilters {
            Text(verbatim: filters.activeChips.map(\.label).joined(separator: " · "))
                .foregroundStyle(.secondary)
        }
        if !SmartHomeQuery.supports(row, provider: .active) {
            Text("This server can’t use these filters or sort order.")
        }
        if draft.skippedLetter { Text("The A–Z jump isn’t saved.") }
        if draft.empty && filters == draft.row.filters { Text("No titles match") }
    }

    private func binding(for facet: CatalogFacet, value: String) -> Binding<Bool> {
        Binding(
            get: { row.filters.isSelected(facet, value: value) },
            set: { enabled in
                if enabled != row.filters.isSelected(facet, value: value) {
                    row.filters.toggle(facet, value: value)
                }
            }
        )
    }
}

/// Creation shows the catalogue in a menu. Settings loads it on the Filter
/// page, so the saved selection remains visible even if the server is offline.
private struct SmartHomeFacetOptions<Content: View>: View {
    let draft: SmartHomeDraft
    @ViewBuilder let content: (CatalogFacets) -> Content
    @State private var facets: CatalogFacets?
    @State private var failed = false

    var body: some View {
        if let facets {
            content(facets)
        } else if failed {
            Text("Couldn’t load filter options")
            Button("Retry") { failed = false }
        } else {
            ProgressView("Loading filter options…")
                .task {
                    guard draft.key == HomeSectionPreferences.shared.smartLayoutKey else {
                        failed = true
                        return
                    }
                    do {
                        let options = try await FacetLoader.shared.facets(libraryId: draft.row.libraryId)
                        try Task.checkCancellation()
                        guard draft.key == HomeSectionPreferences.shared.smartLayoutKey else {
                            failed = true
                            return
                        }
                        facets = options
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
        }
    }
}

private struct SmartHomeFilterPage: View {
    let draft: SmartHomeDraft
    @Binding var filters: CatalogFilterState
    @State private var rules = SiloCatalogRules.alwaysOffered(by: .active)

    var body: some View {
        page.task { rules = await SiloCatalogRules.offered() }
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        SmartHomeSettingsPage(title: "Filter") {
            choices
            TVSettingsGroup {
                Button { filters.resetFilters() } label: { TVSettingsRowLabel(title: "Reset filters") }
                    .tvSettingsEnabled(filters.canResetFilters)
            }
        }
        #else
        List {
            SettingsPageHeader(title: "Filter", subtitle: "", systemImage: "line.3.horizontal.decrease")
                .settingsPageHeaderRow()
            choices
            Section {
                Button { filters.resetFilters() } label: { Text("Reset filters").homeSettingsRow() }
                    .disabled(!filters.canResetFilters)
                    .opacity(filters.canResetFilters ? 1 : 0.45)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(SettingsStagePalette.panel)
            }
        }
        .settingsListSideMargins()
        .settingsListChrome()
        .settingsHomeStage(rowsAt: .section(draft.id))
        .navigationTitle("")
        #endif
    }

    private var choices: some View {
        SmartHomeFacetOptions(draft: draft) { facets in
            ForEach(CatalogFacet.available(for: draft.row.mediaType) + CatalogFacet.homeRules, id: \.self) { facet in
                let options = facets.homeRowPairs(for: facet, offered: rules, chosen: draft.row.filters,
                                                  hasProfile: AuthService.shared.hasProfile)
                if !options.isEmpty {
                    #if os(tvOS)
                    TVSettingsSectionHeader(facet.title)
                    TVSettingsGroup {
                        LazyVStack(spacing: 0) {
                            ForEach(options, id: \.value) { option in
                                choice(facet, value: option.value, label: option.label)
                            }
                        }
                    }
                    #else
                    Section {
                        ForEach(options, id: \.value) { option in
                            choice(facet, value: option.value, label: option.label)
                                .listRowBackground(SettingsStagePalette.panel)
                        }
                    } header: {
                        PhoneSettingsSectionHeader(facet.title)
                    }
                    #endif
                }
            }
        }
    }

    private func choice(_ facet: CatalogFacet, value: String, label: String) -> some View {
        let selected = filters.isSelected(facet, value: value)
        return Button { filters.toggle(facet, value: value) } label: {
            HStack {
                #if os(tvOS)
                TVSettingsRowLabel(title: Text(verbatim: label), detail: nil)
                #else
                Text(verbatim: label)
                Spacer()
                #endif
                if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if os(tvOS)
/// The same wide column as Home Sections, without a focus-following pane.
private struct SmartHomeSettingsPage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                TVSettingsPageHeader(title: title)
                content
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.bottom, 260)
        }
        .frame(width: 1200)
        .padding(.top, 45)
        .buttonStyle(TVSettingsPaneRowStyle())
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}
#endif
