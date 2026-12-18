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
struct SmartHomeDraft: Identifiable {
    let row: SmartHomeRow
    let key: String
    let revision: HomeLayoutSync.Edit?
    let editing: Bool
    let skippedLetter: Bool
    let empty: Bool
    var id: String { row.id }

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
    @State private var facets: CatalogFacets?
    @State private var failed = false
    @State private var checkingSort = false
    @State private var attempt = 0
    @State private var confirmingRemoval = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(_ draft: SmartHomeDraft) {
        self.draft = draft
        _row = State(initialValue: draft.row)
    }

    private var title: Text { draft.editing ? Text("Home Sections") : Text("Save to Home") }

    var body: some View {
        content
            .disabled(checkingSort)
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
            .task(id: attempt) {
                guard draft.key == HomeSectionPreferences.shared.smartLayoutKey else { return }
                do {
                    let options = try await FacetLoader.shared.facets(libraryId: row.libraryId)
                    guard !Task.isCancelled else { return }
                    facets = options
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
            .alert("Remove from Home?", isPresented: $confirmingRemoval) {
                Button("Remove", role: .destructive) {
                    if HomeSectionPreferences.shared.removeSmartRow(draft.row, expectedKey: draft.key, revision: draft.revision) {
                        dismiss()
                    } else {
                        error = String(localized: "Couldn’t Update Item")
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your library and watch history won’t change.")
            }
            .alert("Home Sections", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: error ?? "")
            }
    }

    private var content: some View {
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
                        removal
                            .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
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
                removal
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

    private var saveButton: some View {
        Button("Save") {
            row.name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if MediaServerProvider.active == .emby, row.filters.sort == .lastEpisodeReleased {
                checkingSort = true
            } else {
                save()
            }
        }
        .disabled(checkingSort || row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func save() {
        error = HomeSectionPreferences.shared.saveSmartRow(
            row, expectedKey: draft.key, original: draft.editing ? draft.row : nil, revision: draft.revision
        )
        if error == nil { dismiss() }
    }

    @ViewBuilder private var removal: some View {
        if draft.editing {
            Button("Remove", role: .destructive) { confirmingRemoval = true }
        }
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
                        Label(key.label, systemImage: filters.effectiveOrder == .asc ? "arrow.up" : "arrow.down")
                    } else {
                        Text(verbatim: key.label)
                    }
                }
            }
        } label: {
            let sort = Text(verbatim: filters.sort.label + " · " + filters.sort.directionLabel(for: filters.effectiveOrder))
            #if os(tvOS)
            TVSettingsView.PickerRowLabel(title: "Sort", value: sort)
            #else
            Label { sort } icon: { Image(systemName: "arrow.up.arrow.down") }
            #endif
        }
        if let facets {
            Menu {
                ForEach(CatalogFacet.available(for: row.mediaType), id: \.self) { facet in
                    let options = facets.optionPairs(for: facet, hasProfile: AuthService.shared.hasProfile)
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
        } else if failed {
            Text("Couldn’t load filter options")
            Button("Retry") {
                failed = false
                attempt += 1
            }
        } else {
            ProgressView("Loading filter options…")
        }
        if !MediaServerProvider.active.usesNativeUser {
            #if os(tvOS)
            TVSettingsToggleRow(title: "Match all filters", isOn: filters.matchAll) {
                row.filters.matchAll.toggle()
            }
            #else
            Toggle("Match all filters", isOn: $row.filters.matchAll)
                .tint(Color.vividAccent)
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
        if draft.editing, let status = HomeSectionPreferences.shared.smartStatus(row.id), filters == draft.row.filters {
            Text(verbatim: status)
        }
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
