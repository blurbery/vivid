import Foundation
import Observation

extension Notification.Name {
    /// Asks a visible Home to fetch its rows again.
    static let homeSectionsShouldRefresh = Notification.Name("homeSectionsShouldRefresh")
}

/// Which Home rows show, in what order, and whether Continue Watching and
/// Next Up merge, kept per server and profile in the app-group defaults.
@Observable @MainActor
final class HomeSectionPreferences {
    static let shared = HomeSectionPreferences()
    static let maximumVisibleRows = 12

    private(set) var orderedSectionIds: [String] = []
    private(set) var hiddenSectionIds: Set<String> = []
    private(set) var layoutRevision = 0
    private(set) var combineEmbyNextUp = false
    private(set) var combineJellyfinNextUp = false
    private(set) var combineSiloNextUp = false

    /// The server's own Continue Watching row ID, from the rows Home last
    /// received, which can include an empty one Home doesn't show.
    var serverResumeRowID: String? {
        rememberedRows.first { $0.sectionType == "continue_watching" }?.id
    }

    /// Whether Vivid merges Continue Watching and Next Up into one row for
    /// `provider`. Silo's own merge, when it's on, is the server's.
    func combinesNextUp(for provider: MediaServerProvider) -> Bool {
        switch provider {
        case .emby: combineEmbyNextUp
        case .jellyfin: combineJellyfinNextUp
        case .silo: combineSiloNextUp
        }
    }

    private let defaults: SharedDefaults
    private let storageKey: @MainActor () -> String?
    @ObservationIgnored private var loadedKey: String?
    @ObservationIgnored private var knownBytes: Data?
    @ObservationIgnored private var rememberedRows: [ResolvedSection] = []
    @ObservationIgnored private var seenSectionIds: Set<String> = []
    @ObservationIgnored private var owesSave = false

    init(
        defaults: SharedDefaults = .shared,
        storageKey: @escaping @MainActor () -> String? = {
            guard let profile = AuthService.shared.profileId, !profile.isEmpty else { return nil }
            let server = ServerRegistry.shared.activeServerId ?? "default"
            return "tvos.homeSections.v2.\(server).\(profile)"
        }
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        refresh()
    }

    // Smart rows share the layout's profile key and sync transaction. Only
    // definitions persist. Results never enter Spotlight or the server cache.
    @ObservationIgnored private var sync = HomeLayoutSync()
    private(set) var smartRows: [SmartHomeRow] = []
    private var smartItems: [String: [SectionItem]] = [:]
    private var smartMessages: [String: String] = [:]
    @ObservationIgnored private var smartFetch: Task<Void, Never>?

    var smartLayoutKey: String? {
        refresh()
        return loadedKey
    }

    func smartStatus(_ id: String) -> String? { smartMessages[id] }

    /// Whether a shown saved library row is still waiting for its first
    /// results.
    var awaitsSmartRows: Bool {
        tvHomeAwaitsSavedRows(
            shown: Array(smartRows.map(\.id).filter(isVisible).prefix(Self.maximumVisibleRows)),
            withResults: Set(smartItems.keys),
            withMessages: Set(smartMessages.keys)
        )
    }

    private var smartSections: [ResolvedSection] {
        smartRows.map { row in
            let items = smartItems[row.id] ?? []
            return ResolvedSection(
                id: row.id, sectionType: "smart", title: row.name, featured: false,
                itemLimit: nil, totalCount: items.count, isCustom: true, customized: true, items: items
            )
        }
    }

    func editorSections(_ sections: [ResolvedSection]) -> [ResolvedSection] {
        arrangedSections(sections + smartSections, includingHidden: true)
    }

    func feedSections(_ sections: [ResolvedSection]) -> [ResolvedSection] {
        arrangedSections(sections + smartSections)
    }

    func smartRevision(_ id: String) -> HomeLayoutSync.Edit? { sync.edits[id] }

    func saveSmartRow(_ row: SmartHomeRow, expectedKey: String, original: SmartHomeRow? = nil,
                      revision: HomeLayoutSync.Edit? = nil) -> String? {
        refresh()
        pickUpOutsideChanges()
        guard loadedKey == expectedKey, sync.edits[row.id] == revision,
              !sync.removed.contains(row.id), smartRows.first(where: { $0.id == row.id }) == original,
              row.id.hasPrefix("smart:"),
              !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return String(localized: "Couldn't save. Try again")
        }
        guard SmartHomeQuery.supports(row, provider: .active) else {
            return String(localized: "This server can’t use these filters or sort order.")
        }
        if let duplicate = smartRows.first(where: {
            $0.id != row.id && $0.libraryId == row.libraryId &&
            $0.filters.cacheKeyFragment == row.filters.cacheKeyFragment
        }) {
            return String(localized: "Already saved as “\(duplicate.name)” in Home Sections.")
        }
        if let index = smartRows.firstIndex(where: { $0.id == row.id }) {
            if smartRows[index].filters != row.filters {
                smartItems[row.id] = nil
                smartMessages[row.id] = nil
            }
            smartRows[index] = row
        } else {
            guard hasServerList || !seenSectionIds.isEmpty else {
                return String(localized: "Open Home first, then try again.")
            }
            guard visibleRowCount < Self.maximumVisibleRows else {
                return String(localized: "Home is full. Hide a row in Home Sections first.")
            }
            if hasServerList {
                let current = editorSections(rememberedRows).map(\.id)
                let listed = Set(current)
                orderedSectionIds = current + orderedSectionIds.filter { !listed.contains($0) }
            }
            orderedSectionIds.append(row.id)
            smartRows.append(row)
            seenSectionIds.insert(row.id)
        }
        sync.recordEdit(row.id, creating: original == nil, writer: VividCloudPreferences.shared.writer)
        smartRowsChanged()
        return nil
    }

    func removeSmartRow(_ row: SmartHomeRow, expectedKey: String, revision: HomeLayoutSync.Edit?) -> Bool {
        refresh()
        pickUpOutsideChanges()
        guard loadedKey == expectedKey, sync.edits[row.id] == revision, smartRows.contains(row) else { return false }
        smartRows.removeAll { $0.id == row.id }
        orderedSectionIds.removeAll { $0 == row.id }
        seenSectionIds.remove(row.id)
        hiddenSectionIds.remove(row.id)
        smartItems[row.id] = nil
        smartMessages[row.id] = nil
        sync.recordRemoval(row.id)
        smartRowsChanged()
        return true
    }

    private func smartRowsChanged() {
        smartFetch?.cancel()
        layoutRevision &+= 1
        save()
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
    }

    /// One library list and one serial batch per Home refresh. Publish once
    /// so the focus graph doesn't change after every catalogue response.
    func refreshSmartRows() {
        smartFetch?.cancel()
        let rows = smartRows.filter { isVisible($0.id) }.prefix(Self.maximumVisibleRows)
        guard !rows.isEmpty, let key = loadedKey else { return }
        let provider = MediaServerProvider.active
        smartFetch = Task { [weak self] in
            guard !Task.isCancelled, self?.storageKey() == key else { return }
            let libraries = try? await StartupContentPrefetcher.fetchUserLibraries()
            var items = self?.smartItems ?? [:]
            var messages: [String: String] = [:]
            for row in rows {
                guard !Task.isCancelled, self?.storageKey() == key else { return }
                do {
                    guard let libraries else { throw URLError(.badServerResponse) }
                    let results = try await SmartHomeQuery.load(row, provider: provider, libraries: libraries)
                    items[row.id] = results
                    if results.isEmpty { messages[row.id] = String(localized: "No results") }
                } catch SmartHomeQuery.Failure.unavailable {
                    items[row.id] = nil
                    messages[row.id] = String(localized: "Library unavailable")
                } catch SmartHomeQuery.Failure.unsupported {
                    items[row.id] = nil
                    messages[row.id] = String(localized: "This server can’t use these filters or sort order.")
                } catch {
                    messages[row.id] = String(localized: "Couldn’t refresh this row.")
                }
            }
            guard let self, !Task.isCancelled, storageKey() == key, loadedKey == key else { return }
            if smartItems != items { smartItems = items }
            smartMessages = messages
        }
    }

    @ObservationIgnored private var hasServerList = false

    // MARK: Reading

    var visibleRowCount: Int {
        // Imported definitions may not have gone through limit enforcement yet.
        guard hasServerList else {
            return seenSectionIds.union(smartRows.map(\.id)).subtracting(hiddenSectionIds).count
        }
        return editorSections(rememberedRows)
            .filter { !hiddenSectionIds.contains($0.id) }
            .count
    }

    func isVisible(_ sectionId: String) -> Bool {
        !hiddenSectionIds.contains(sectionId)
    }

    func refresh(force: Bool = false) {
        let key = storageKey()
        guard force || key != loadedKey else { return }
        smartFetch?.cancel()
        // A forced reload may only reflect an unrelated cloud preference.
        // apply clears cached results when the definitions themselves change.
        if key != loadedKey {
            smartItems = [:]
            smartMessages = [:]
        }
        hasServerList = false
        loadedKey = key
        rememberedRows = []
        let saved = key.flatMap { defaults.data(forKey: $0) }
        if saved == nil, let key, let legacy = Self.legacyLayout(for: key, defaults: defaults) {
            // Six-row clients persist overflow as hidden. Import once, then
            // write only the new key so their refreshes cannot hide our rows.
            apply(legacy)
            knownBytes = nil
            owesSave = true
        } else {
            apply(saved)
        }
    }

    /// Reloads a layout iCloud may have changed. Returns the rows it turned
    /// back on for the profile already loaded, none after a profile change.
    func reloadAfterSync() -> [String] {
        refresh()
        let hidden = hiddenSectionIds
        refresh(force: true)
        return hidden.subtracting(hiddenSectionIds).sorted()
    }

    func arrangedSections(_ sections: [ResolvedSection], includingHidden: Bool = false) -> [ResolvedSection] {
        let provider = MediaServerProvider.active
        let combines = combinesNextUp(for: provider)
        // Home drops empty rows before this and the editor doesn't, so the
        // merged row takes the server's own Continue Watching ID in both.
        let resumeID = serverResumeRowID
        let kept = Self.combinedSections(sections, enabled: combines, provider: provider, resumeID: resumeID).filter { section in
            guard includingHidden || !section.items.isEmpty else { return false }
            guard provider == .emby, section.sectionType != "smart" else { return true }
            return !EmbyAdapter.excludesHomeRow(id: section.id, type: section.sectionType, title: section.title)
        }

        var position: [String: Int] = [:]
        for (index, id) in orderedSectionIds.enumerated() where position[id] == nil {
            position[id] = index
        }
        let placed = kept.enumerated()
            .compactMap { offset, section in position[section.id].map { (rank: $0, offset: offset, section: section) } }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.section)
        let arranged = placed + kept.filter { position[$0.id] == nil }

        guard !includingHidden else { return arranged }
        return Array(arranged.filter { !hiddenSectionIds.contains($0.id) }.prefix(Self.maximumVisibleRows))
    }

    // MARK: The 12-row limit

    func enforceVisibleRowLimit(in sections: [ResolvedSection], provider: MediaServerProvider = .active) {
        refresh()
        pickUpOutsideChanges()
        rememberedRows = sections
        hasServerList = true

        let arranged = editorSections(sections)
        var hidden = hiddenSectionIds
        // Keep existing rows ahead of new or returning ones. A synced layout
        // can already be over capacity, even before any new rows arrive.
        let visible = arranged.filter { !hidden.contains($0.id) }
        let existing = visible.filter { seenSectionIds.contains($0.id) }
        let incoming = visible.filter { !seenSectionIds.contains($0.id) }
        for section in (existing + incoming).dropFirst(Self.maximumVisibleRows) {
            hidden.insert(section.id)
        }
        let hidRows = hidden != hiddenSectionIds

        var order = orderedSectionIds
        var orderGrew = false
        if provider == .silo {
            var ordered = Set(order)
            for section in arranged where ordered.insert(section.id).inserted {
                order.append(section.id)
                orderGrew = true
            }
        }

        let seen = seenSectionIds.union(arranged.map(\.id))
        let sawNewRows = seen.count != seenSectionIds.count
        let wasOwed = owesSave
        seenSectionIds = seen
        owesSave = false
        if hidRows {
            hiddenSectionIds = hidden
            layoutRevision &+= 1
        }
        if orderGrew {
            orderedSectionIds = order
            layoutRevision &+= 1
        }
        if sawNewRows || hidRows || orderGrew || wasOwed {
            save()
        }
    }

    // MARK: Editing

    func setVisible(_ visible: Bool, sectionId: String) {
        let isHidden = hiddenSectionIds.contains(sectionId)
        if visible, isHidden, visibleRowCount >= Self.maximumVisibleRows { return }
        guard isHidden == visible else { return }
        if visible {
            hiddenSectionIds.remove(sectionId)
        } else {
            hiddenSectionIds.insert(sectionId)
        }
        layoutRevision &+= 1
        save(layoutEdited: true)
        smartFetch?.cancel()
        if !visible {
            TVHomeMetadataCache.shared.clear(sectionId)
        }
        TVHomeMetadataCache.shared.reconcilePreferences(turnedOn: visible ? [sectionId] : [])
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
    }

    /// The hidden rows Home's Show Home Sections button turns back on: rows
    /// with titles to show, in Home's order, as many as fit under the
    /// 12-row limit. Home passes only rows with titles, so the rows already
    /// shown are also counted from the server's whole list, empty rows
    /// included, the same count the limit and the Home Sections editor use.
    /// Until that list is known again, such as after a reload from iCloud,
    /// count the enabled rows retained from the last known layout.
    func hiddenRowsToShow(in sections: [ResolvedSection]) -> [String] {
        let arranged = arrangedSections(sections, includingHidden: true)
        let known = visibleRowCount
        let shown = max(arranged.filter { !hiddenSectionIds.contains($0.id) }.count, known)
        let room = max(0, Self.maximumVisibleRows - shown)
        return Array(
            arranged
                .filter { hiddenSectionIds.contains($0.id) && !$0.items.isEmpty }
                .map(\.id)
                .prefix(room)
        )
    }

    /// Shows `hiddenRowsToShow(in:)` in one change.
    func showHiddenRows(in sections: [ResolvedSection]) {
        let ids = hiddenRowsToShow(in: sections)
        guard !ids.isEmpty else { return }
        hiddenSectionIds.subtract(ids)
        layoutRevision &+= 1
        save(layoutEdited: true)
        TVHomeMetadataCache.shared.reconcilePreferences(turnedOn: ids)
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
    }

    func setOrder(_ sectionIds: [String]) {
        var listed = Set<String>()
        let leading = sectionIds.filter { listed.insert($0).inserted }
        let order = leading + orderedSectionIds.filter { !listed.contains($0) }
        guard order != orderedSectionIds else { return }
        orderedSectionIds = order
        sync.mergedAdditions = nil
        layoutRevision &+= 1
        save(layoutEdited: true)
    }

    func setCombineEmbyNextUp(_ enabled: Bool) {
        setCombined(enabled, for: .emby)
    }

    func setCombineJellyfinNextUp(_ enabled: Bool) {
        setCombined(enabled, for: .jellyfin)
    }

    func setCombineNextUp(_ enabled: Bool, for provider: MediaServerProvider) {
        setCombined(enabled, for: provider)
    }

    private func setCombined(_ enabled: Bool, for provider: MediaServerProvider) {
        guard MediaServerProvider.active == provider else { return }
        refresh()
        guard combinesNextUp(for: provider) != enabled else { return }
        switch provider {
        case .jellyfin: combineJellyfinNextUp = enabled
        case .silo: combineSiloNextUp = enabled
        case .emby: combineEmbyNextUp = enabled
        }

        if hasServerList { enforceVisibleRowLimit(in: rememberedRows) }
        // Only visible rows count towards the limit; rows already hidden stay as they are.
        var hidden = hiddenSectionIds
        var visibleCount = 0
        for section in editorSections(rememberedRows)
        where !hiddenSectionIds.contains(section.id) {
            if visibleCount >= Self.maximumVisibleRows {
                hidden.insert(section.id)
            } else {
                visibleCount += 1
            }
        }
        if hidden != hiddenSectionIds {
            hiddenSectionIds = hidden
        }
        layoutRevision &+= 1
        save(layoutEdited: true)
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
    }

    // MARK: Reads for other servers and profiles

    static func hiddenSections(server: String, profile: String) -> Set<String> {
        guard let layout = storedLayout(server: server, profile: profile), layout.seenSectionIds != nil else { return [] }
        return Set(layout.hiddenSectionIds ?? [])
    }

    static func combinesEmbyNextUp(server: String, profile: String) -> Bool {
        storedLayout(server: server, profile: profile)?.combineEmbyNextUp ?? false
    }

    private static func storedLayout(server: String, profile: String) -> StoredLayout? {
        let key = "tvos.homeSections.v2.\(server).\(profile)"
        let data = SharedDefaults.shared.data(forKey: key) ?? legacyLayout(for: key, defaults: .shared)
        return data.flatMap(StoredLayout.decode)
    }

    private static func legacyLayout(for key: String, defaults: SharedDefaults) -> Data? {
        let prefix = "tvos.homeSections.v2."
        guard key.hasPrefix(prefix) else { return nil }
        return defaults.data(forKey: "tvos.homeSections.v1." + key.dropFirst(prefix.count))
    }

    // MARK: Merging Continue Watching and Next Up

    nonisolated static func combinedSections(
        _ sections: [ResolvedSection],
        enabled: Bool,
        provider: MediaServerProvider,
        resumeID: String? = nil
    ) -> [ResolvedSection] {
        guard enabled else { return sections }
        var firstResume: Int?
        var firstNextUp: Int?
        for (index, section) in sections.enumerated() {
            if section.sectionType == "continue_watching", firstResume == nil { firstResume = index }
            if section.sectionType == "next_up", firstNextUp == nil { firstNextUp = index }
        }
        // Without a Next Up row there is nothing to merge: the server already
        // folds it into Continue Watching, or the profile has none.
        guard let nextUpIndex = firstNextUp, let anchorIndex = firstResume ?? firstNextUp else { return sections }

        var seen = Set<String>()
        var items: [SectionItem] = []
        for kind in ["continue_watching", "next_up"] {
            for section in sections where section.sectionType == kind {
                for item in section.items where seen.insert(item.contentId).inserted {
                    items.append(item)
                }
            }
        }

        let anchor = sections[anchorIndex]
        var merged = ResolvedSection(
            id: firstResume.map { sections[$0].id } ?? resumeID ?? "continue_watching",
            sectionType: "continue_watching",
            title: String(localized: "Continue Watching"),
            featured: false,
            itemLimit: nil,
            totalCount: items.count,
            isCustom: anchor.isCustom,
            customized: anchor.customized,
            items: items
        )
        let parts = [firstResume, firstNextUp].compactMap { $0 }.map { sections[$0] }
        merged.mergedFrom = MergedRowParts(
            resume: firstResume.map { sections[$0].id },
            nextUp: sections[nextUpIndex].id,
            cutOff: parts.contains { HomeRowPageRequest.isCutOff($0, provider: provider) }
        )

        var result: [ResolvedSection] = []
        result.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() {
            if index == anchorIndex {
                result.append(merged)
            } else if section.sectionType != "continue_watching", section.sectionType != "next_up" {
                result.append(section)
            }
        }
        return result
    }

    // MARK: Storage

    private var layoutValues: LayoutValues {
        LayoutValues(
            smartRows: smartRows,
            order: orderedSectionIds,
            hidden: hiddenSectionIds,
            seen: seenSectionIds,
            combinesEmby: combineEmbyNextUp,
            combinesJellyfin: combineJellyfinNextUp,
            combinesSilo: combineSiloNextUp
        )
    }

    /// Applies a value stored elsewhere since it was last read or written.
    /// A value that changes nothing doesn't count as a revision.
    private func pickUpOutsideChanges() {
        guard let key = loadedKey else { return }
        let stored = defaults.data(forKey: key)
        guard stored != knownBytes else { return }
        let before = layoutValues
        let revision = layoutRevision
        apply(stored)
        if layoutValues == before {
            layoutRevision = revision
        }
    }

    private func apply(_ data: Data?) {
        let decoded = data.flatMap(StoredLayout.decode)
        sync = decoded?.sync ?? HomeLayoutSync()
        var ids = Set<String>()
        let definitions = (decoded?.smartRows ?? []).filter { $0.id.hasPrefix("smart:") && ids.insert($0.id).inserted }
        if definitions != smartRows {
            smartFetch?.cancel()
            smartItems = [:]
            smartMessages = [:]
            smartRows = definitions
        }
        if let layout = decoded,
           let order = layout.orderedSectionIds,
           let hidden = layout.hiddenSectionIds {
            var listed = Set<String>()
            orderedSectionIds = order.filter { listed.insert($0).inserted }
            combineEmbyNextUp = layout.combineEmbyNextUp ?? false
            combineJellyfinNextUp = layout.combineJellyfinNextUp ?? false
            combineSiloNextUp = layout.combineSiloNextUp ?? false
            if let seen = layout.seenSectionIds {
                hiddenSectionIds = Set(hidden)
                seenSectionIds = Set(seen)
                owesSave = false
            } else {
                // Saved before rows were tracked as seen: its hidden rows
                // can't be trusted, so start over and save the new form.
                hiddenSectionIds = []
                seenSectionIds = []
                owesSave = true
            }
        } else {
            orderedSectionIds = []
            hiddenSectionIds = []
            seenSectionIds = []
            combineEmbyNextUp = false
            combineJellyfinNextUp = false
            combineSiloNextUp = false
            owesSave = false
        }
        knownBytes = data
        layoutRevision &+= 1
    }

    private func save(layoutEdited: Bool = false) {
        guard let key = storageKey(), key == loadedKey else { return }
        loadedKey = key
        // If a missing server row's place was filled, it must compete for
        // capacity when it returns, even after a relaunch. Keep its order.
        if hasServerList, visibleRowCount >= Self.maximumVisibleRows {
            seenSectionIds.formIntersection(editorSections(rememberedRows).map(\.id))
        }
        if layoutEdited { sync.layout = HomeLayoutSync.Edit(after: sync.layout) }
        let layout = SavedLayout(
            sync: sync == HomeLayoutSync() ? nil : sync,
            smartRows: smartRows.isEmpty ? nil : smartRows,
            orderedSectionIds: orderedSectionIds,
            hiddenSectionIds: hiddenSectionIds.sorted(),
            combineEmbyNextUp: combineEmbyNextUp,
            combineJellyfinNextUp: combineJellyfinNextUp,
            combineSiloNextUp: combineSiloNextUp,
            seenSectionIds: seenSectionIds.sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(layout) else { return }
        owesSave = false
        knownBytes = data
        // Identical bytes are never rewritten, so iCloud sync stays quiet.
        if defaults.data(forKey: key) != data {
            defaults.set(data, forKey: key)
        }
    }
}

private struct LayoutValues: Equatable {
    let smartRows: [SmartHomeRow]
    let order: [String]
    let hidden: Set<String>
    let seen: Set<String>
    let combinesEmby: Bool
    let combinesJellyfin: Bool
    let combinesSilo: Bool
}

/// The stored layout as read: every key may be missing.
private struct StoredLayout: Decodable {
    let sync: HomeLayoutSync?
    let smartRows: [SmartHomeRow]?
    let orderedSectionIds: [String]?
    let hiddenSectionIds: [String]?
    let combineEmbyNextUp: Bool?
    let combineJellyfinNextUp: Bool?
    let combineSiloNextUp: Bool?
    let seenSectionIds: [String]?

    static func decode(_ data: Data) -> StoredLayout? {
        guard let layout = try? JSONDecoder().decode(StoredLayout.self, from: data),
              layout.orderedSectionIds != nil, layout.hiddenSectionIds != nil else { return nil }
        return layout
    }
}

/// The stored layout as written: older layouts omit smart rows.
private struct SavedLayout: Encodable {
    let sync: HomeLayoutSync?
    let smartRows: [SmartHomeRow]?
    let orderedSectionIds: [String]
    let hiddenSectionIds: [String]
    let combineEmbyNextUp: Bool
    let combineJellyfinNextUp: Bool
    let combineSiloNextUp: Bool
    let seenSectionIds: [String]
}

/// A layout remembers how many creations it has observed from each writer.
/// If it has seen a row's creation but no longer contains the row, removal
/// wins over stale edits. No per-removal entry is needed for new rows.
struct HomeLayoutSync: Codable, Equatable {
    struct Creation: Codable, Equatable {
        let writer: String
        let sequence: UInt64
        var createdAt: Date? = nil
    }

    struct Edit: Codable, Equatable, Comparable {
        let generation: UInt64
        let nonce: String

        let creation: Creation?

        init(after previous: Edit?, creation: Creation? = nil) {
            self.creation = creation ?? previous?.creation
            generation = (previous?.generation ?? 0) &+ 1
            nonce = UUID().uuidString
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.generation, lhs.nonce) < (rhs.generation, rhs.nonce)
        }
    }

    var layout: Edit?
    // Until a person reorders, additions learned from other devices
    // form one sorted suffix, regardless of the order the devices sync.
    var mergedAdditions: [String]?
    var edits: [String: Edit] = [:]
    // Pre-counter definitions from earlier test builds still need their IDs.
    var removed: Set<String> = []
    var observed: [String: UInt64]?

    mutating func recordEdit(_ id: String, creating: Bool, writer: String) {
        var creation: Creation?
        if creating {
            // A local Save to Home intentionally appends after the current rows.
            mergedAdditions = nil
            let current = observed?[writer] ?? 0
            let sequence = current == .max ? 1 : current + 1
            let origin = current == .max ? UUID().uuidString : writer
            if observed == nil { observed = [:] }
            observed?[origin] = sequence
            creation = Creation(writer: origin, sequence: sequence, createdAt: Date())
        }
        edits[id] = Edit(after: edits[id], creation: creation)
    }

    mutating func recordRemoval(_ id: String) {
        mergedAdditions?.removeAll { $0 == id }
        if mergedAdditions?.isEmpty == true { mergedAdditions = nil }
        if edits.removeValue(forKey: id)?.creation == nil { removed.insert(id) }
    }

    func hasRemoved(_ id: String, createdBy peer: Self) -> Bool {
        if removed.contains(id) { return true }
        guard edits[id] == nil, let creation = peer.edits[id]?.creation else { return false }
        return (observed?[creation.writer] ?? 0) >= creation.sequence
    }

    static func matches(_ name: String) -> Bool {
        name.hasPrefix("defaults|tvos.homeSections.v2.") || name.hasPrefix("defaults|tvos.homeSections.v1.")
    }

    private struct Envelope: Codable { let value: Data }

    private static func read(_ entry: VividCloudPreference) -> StoredLayout? {
        guard let data = entry.value,
              let envelope = try? PropertyListDecoder().decode(Envelope.self, from: data) else { return nil }
        return StoredLayout.decode(envelope.value)
    }

    static func merge(_ latest: VividCloudPreference, _ other: VividCloudPreference) -> VividCloudPreference {
        // A device that missed deletion must neither restore old definitions
        // nor apply its counters to the new profile, even after an offline edit.
        if latest.homeLifetime != other.homeLifetime {
            return latest.homeLifetime > other.homeLifetime ? latest : other
        }
        // Within one lifetime, empty and undecodable values follow vault policy.
        guard latest.value != other.value, let a = read(latest), let b = read(other),
              a.sync != nil || b.sync != nil else { return latest }
        let left = a.sync ?? Self()
        let right = b.sync ?? Self()
        let useOther = right.layout.map { edit in left.layout.map { $0 < edit } ?? true } ?? false
        let base = useOther ? b : a
        let secondary = useOther ? a : b
        var state = base.sync ?? Self()
        let incomingState = secondary.sync ?? Self()
        state.removed.formUnion(incomingState.removed)
        if let observed = incomingState.observed {
            state.observed = (state.observed ?? [:]).merging(observed, uniquingKeysWith: max)
        }
        var rows = [String: SmartHomeRow]()
        for row in base.smartRows ?? [] { rows[row.id] = row }
        for row in secondary.smartRows ?? [] {
            let incoming = secondary.sync?.edits[row.id]
            let wins = incoming.map { edit in state.edits[row.id].map { $0 < edit } ?? true } ?? false
            if rows[row.id] == nil || wins {
                rows[row.id] = row
                state.edits[row.id] = incoming
            }
        }
        let deleted = state.removed.union(rows.keys.filter {
            left.hasRemoved($0, createdBy: right) || right.hasRemoved($0, createdBy: left)
        })
        for id in deleted {
            rows[id] = nil
            state.edits[id] = nil
        }
        let original = (base.smartRows ?? []).map(\.id)
        let added = Set(rows.keys).subtracting(original)
        let suffix = Set(state.mergedAdditions ?? []).intersection(rows.keys).union(added)
        let sortedSuffix = suffix.sorted()
        state.mergedAdditions = sortedSuffix.isEmpty ? nil : sortedSuffix
        let definitions = (original.filter { !suffix.contains($0) } + sortedSuffix).compactMap { rows[$0] }
        if !useOther, state == left, definitions == (a.smartRows ?? []) { return latest }

        // Let Home apply its normal capacity check to newly received rows.
        // A hidden row stays hidden even if the other device never saw it.
        let hidden = Set(base.hiddenSectionIds ?? []).union(added.intersection(secondary.hiddenSectionIds ?? []))
        let order = (base.orderedSectionIds ?? []).filter { !deleted.contains($0) && !suffix.contains($0) }
        let merged = SavedLayout(
            sync: state, smartRows: definitions.isEmpty ? nil : definitions,
            orderedSectionIds: order + sortedSuffix,
            hiddenSectionIds: hidden.subtracting(deleted).sorted(),
            combineEmbyNextUp: base.combineEmbyNextUp ?? false,
            combineJellyfinNextUp: base.combineJellyfinNextUp ?? false,
            combineSiloNextUp: base.combineSiloNextUp ?? false,
            seenSectionIds: Set(base.seenSectionIds ?? []).subtracting(deleted).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(merged),
              let value = try? PropertyListEncoder().encode(Envelope(value: data)) else { return latest }
        return VividCloudPreference(value: value, modifiedAt: latest.modifiedAt, writer: latest.writer)
    }
}

extension ResolvedSection {
    var isContinueWatchingSection: Bool {
        let type = sectionType.lowercased()
        return type == "continue_watching" || type == "in_progress"
    }

    #if os(tvOS)
    var tvHomeUsesLandscapeArtwork: Bool {
        if isContinueWatchingSection || sectionType.lowercased().contains("next") { return true }
        return MediaServerProvider.active != .jellyfin
            && items.contains { $0.type.lowercased() == "episode" }
    }
    #endif
}

extension HomeLayoutSync {
    /// A local sign-in can precede the first sync that sees a remote deletion.
    /// Keep only this installation's creations since sign-in. An edited old
    /// row or an offline change on another device is not a new creation.
    static func afterSignIn(_ previous: VividCloudPreference, reset: VividCloudPreference,
                            signIn: Date, writer: String) -> VividCloudPreference? {
        guard reset.homeLifetime > previous.homeLifetime,
              VividCloudPreference.homeDeletion(at: signIn, writer: writer).homeLifetime > reset.homeLifetime,
              let layout = read(previous), let state = layout.sync else { return nil }
        let rows = (layout.smartRows ?? []).filter { row in
            guard let creation = state.edits[row.id]?.creation, creation.writer == writer,
                  let date = creation.createdAt else { return false }
            return date >= signIn
        }
        guard !rows.isEmpty else { return nil }
        let ids = Set(rows.map(\.id))
        var sync = HomeLayoutSync()
        for row in rows { sync.recordEdit(row.id, creating: true, writer: writer) }
        let fresh = SavedLayout(
            sync: sync, smartRows: rows, orderedSectionIds: (layout.orderedSectionIds ?? []).filter(ids.contains),
            hiddenSectionIds: (layout.hiddenSectionIds ?? []).filter(ids.contains),
            combineEmbyNextUp: false, combineJellyfinNextUp: false, combineSiloNextUp: false, seenSectionIds: []
        )
        guard let data = try? JSONEncoder().encode(fresh),
              let value = try? PropertyListEncoder().encode(Envelope(value: data)) else { return nil }
        return reset.replacingHomeValue(value, writer: writer)
    }
}
