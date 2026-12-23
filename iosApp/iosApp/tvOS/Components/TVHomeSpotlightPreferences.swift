#if os(tvOS) || os(iOS)
import Foundation

/// Which Home rows feed the spotlight, up to three, saved for each server
/// and profile. Separate from which rows Home shows.
@Observable
@MainActor
final class TVHomeSpotlightPreferences {
    static let shared = TVHomeSpotlightPreferences()

    private static let maximumRows = 3
    private static let maximumSlides = 10
    /// What `HomeSectionPreferences.combinedSections` calls the combined row
    /// while the server's own Continue Watching row isn't known.
    private static let unnamedResumeRowID = "continue_watching"
    /// The type `TVHomeMetadataCache.hydrate()` gives a hidden row it rebuilds
    /// from its saved slides.
    nonisolated static let rebuiltRowType = "spotlight"

    /// nil until a choice is saved; Home then uses its first three rows.
    private(set) var selectedRowIDs: [String]?
    private var loadedKey: String?
    /// The server's own Continue Watching row ID, kept on this device. Silo
    /// leaves the row out while it's empty, and the row Vivid merges with
    /// Next Up still needs its name for a saved choice to match.
    @ObservationIgnored private var resumeRowID: String?
    private let defaults: SharedDefaults
    private let home: @MainActor () -> HomeSectionPreferences
    private let provider: @MainActor () -> MediaServerProvider
    private let currentKey: @MainActor () -> String?

    init(
        defaults: SharedDefaults = .shared,
        home: @escaping @MainActor () -> HomeSectionPreferences = { HomeSectionPreferences.shared },
        provider: @escaping @MainActor () -> MediaServerProvider = { MediaServerProvider.active },
        storageKey: @escaping @MainActor () -> String? = {
            guard let profile = AuthService.shared.profileId, !profile.isEmpty,
                  let server = ServerRegistry.shared.activeServerId else { return nil }
            return TVHomeSpotlightPreferences.storageKey(server: server, profile: profile)
        }
    ) {
        self.defaults = defaults
        self.home = home
        self.provider = provider
        currentKey = storageKey
        refresh()
    }

    func refresh(force: Bool = false) {
        let key = storageKey
        guard force || key != loadedKey else { return }
        loadedKey = key
        selectedRowIDs = key.flatMap { Self.savedRowIDs(forKey: $0, in: defaults) }
        resumeRowID = key.flatMap { defaults.string(forKey: Self.resumeRowKey($0)) }
    }

    static func savedRowIDs(server: String, profile: String) -> [String]? {
        savedRowIDs(forKey: storageKey(server: server, profile: profile), in: .shared)
    }

    /// The rows the spotlight can draw from, with Continue Watching and Next
    /// Up combined when Home combines them, regardless of which rows Home
    /// shows or its row limit.
    func sourceSections(from sections: [ResolvedSection]) -> [ResolvedSection] {
        let home = self.home()
        home.refresh()
        let provider = self.provider()
        let combined = home.combinesNextUp(for: provider)
        // The same merged row ID as Home, so a saved Spotlight source still
        // matches when Continue Watching comes back empty.
        let sources = Self.projectedSources(sections, combined: combined, provider: provider,
                                            resumeID: home.serverResumeRowID ?? resumeRowID)
        // The saved Home can hold a hidden merged row beside its Next Up half.
        // The row rebuilt from the slides is the whole one.
        let rebuilt = Set(sources.filter { $0.sectionType == Self.rebuiltRowType }.map(\.id))
        return sources.filter { $0.sectionType == Self.rebuiltRowType || !rebuilt.contains($0.id) }
    }

    /// Home's combined rows. When Vivid merges the rows, the combined
    /// Continue Watching row takes turns between resume and next-up items,
    /// so a full resume row can't crowd every next episode out of the ten
    /// slides.
    nonisolated static func projectedSources(_ sections: [ResolvedSection], combined: Bool,
                                             provider: MediaServerProvider, resumeID: String? = nil) -> [ResolvedSection] {
        let projected = HomeSectionPreferences.combinedSections(sections, enabled: combined, provider: provider,
                                                                resumeID: resumeID)
        guard combined else { return projected }
        let sources = sections.filter { $0.sectionType == "continue_watching" }
            + sections.filter { $0.sectionType == "next_up" }
        var seen = Set<String>()
        let items = interleaved(sources).filter { seen.insert($0.item.contentId).inserted }.map(\.item)
        return projected.map { row in
            guard row.sectionType == "continue_watching" else { return row }
            return ResolvedSection(id: row.id, sectionType: row.sectionType, title: row.title,
                featured: row.featured, itemLimit: row.itemLimit, totalCount: items.count,
                isCustom: row.isCustom, customized: row.customized, items: items)
        }
    }

    /// Saves a first choice of the first three rows with items. A saved Next
    /// Up row that Home has merged into Continue Watching becomes the
    /// combined row.
    ///
    /// A saved choice is replaced only when the server's whole list shows
    /// that none of its rows exists any more. `isServerList` says `sections`
    /// is the list the active server has just returned, untouched. Even then
    /// only Jellyfin's proves a row is gone: Silo leaves out every row that
    /// has nothing to show, and Emby lists the rows for one kind of device, so
    /// one chosen on iPhone can be missing on Apple TV. Until a missing row
    /// comes back, `slides(from:)` fills in for it without saving anything.
    func initializeIfNeeded(from sections: [ResolvedSection], isServerList: Bool = false) {
        refresh()
        // Only from the server itself: rows still on screen can belong to the
        // profile or server just left.
        if isServerList { rememberResumeRow(in: sections) }
        let sources = sourceSections(from: sections)
        renameMergedRows(in: sections, sources: sources, isServerList: isServerList)
        let candidates = Self.firstRows(of: sources)
        guard !candidates.isEmpty, storageKey != nil else { return }
        guard let selectedRowIDs else {
            save(candidates.map(\.id))
            return
        }
        guard isServerList, provider() == .jellyfin, !selectedRowIDs.isEmpty else { return }
        let available = Set(sources.map(\.id))
        // A row saved in Vivid is never in the server's list.
        if selectedRowIDs.allSatisfy({ !available.contains($0) && !$0.hasPrefix("smart:") }) {
            save(candidates.map(\.id))
        }
    }

    private func rememberResumeRow(in sections: [ResolvedSection]) {
        guard let key = loadedKey,
              let id = sections.first(where: { $0.sectionType == "continue_watching" })?.id,
              id != resumeRowID else { return }
        resumeRowID = id
        defaults.set(id, forKey: Self.resumeRowKey(key))
    }

    /// Saves the combined row in place of a chosen row merged into it, or of
    /// the stand-in name it had until the server sent its own row.
    private func renameMergedRows(in sections: [ResolvedSection], sources: [ResolvedSection], isServerList: Bool) {
        guard let selectedRowIDs,
              let combined = sources.first(where: { $0.sectionType == "continue_watching" }) else { return }
        // The stand-in name is only kept when the server has no Continue
        // Watching row at all, which a list without its empty rows can't show.
        let isNamed = combined.id != Self.unnamedResumeRowID
            || sections.contains { $0.id == combined.id }
            || (isServerList && provider().usesNativeUser)
        guard isNamed else { return }
        var renamed: Set<String> = isServerList ? [Self.unnamedResumeRowID] : []
        if Self.mergesNextUp(sections, into: sources) {
            renamed.formUnion(sections
                .filter { $0.sectionType == "continue_watching" || $0.sectionType == "next_up" }
                .map(\.id))
        }
        var seen = Set<String>()
        let normalised = selectedRowIDs.map { renamed.contains($0) ? combined.id : $0 }
            .filter { seen.insert($0).inserted }
        if normalised != selectedRowIDs { save(normalised) }
    }

    /// Adds or removes a row. A fourth row is ignored.
    func toggle(_ rowID: String) {
        refresh()
        var ids = selectedRowIDs ?? []
        if ids.contains(rowID) {
            ids.removeAll { $0 == rowID }
        } else if ids.count < Self.maximumRows {
            ids.append(rowID)
        } else {
            return
        }
        save(ids)
        TVHomeMetadataCache.shared.reconcilePreferences()
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
    }

    /// Up to ten slides, taking turns between the chosen rows and skipping
    /// items already shown. While none of the chosen rows has anything to
    /// show, the first Home rows fill in. They are never saved, so the chosen
    /// rows return with their items. Turning every row off still hides the
    /// spotlight.
    func slides(from sections: [ResolvedSection]) -> [TVHomeSpotlightSlide] {
        let projected = sourceSections(from: sections)
        var sources = Array(projected.prefix(Self.maximumRows))
        if let selectedRowIDs {
            sources = Self.chosenRows(selectedRowIDs, sections: sections, sources: projected)
            if !selectedRowIDs.isEmpty, sources.allSatisfy(\.items.isEmpty) {
                sources = Self.firstRows(of: projected)
            }
        }
        var seen = Set<String>()
        return Array(Self.interleaved(sources)
            .filter { seen.insert($0.item.contentId).inserted }
            .prefix(Self.maximumSlides)
            .map { TVHomeSpotlightSlide(item: $0.item, rowID: $0.row.id, rowTitle: $0.row.title) })
    }

    private static func chosenRows(_ ids: [String], sections: [ResolvedSection],
                                   sources: [ResolvedSection]) -> [ResolvedSection] {
        let nextUpMerged = mergesNextUp(sections, into: sources)
        return ids.compactMap { id in
            if let row = sources.first(where: { $0.id == id }) { return row }
            // A chosen Next Up row now lives in the combined Continue Watching
            // row, which may since have taken the server's name for it.
            guard id == unnamedResumeRowID
                || (nextUpMerged && sections.contains { $0.id == id && $0.sectionType == "next_up" }) else { return nil }
            return sources.first { $0.sectionType == "continue_watching" }
        }
    }

    /// Whether Home has merged these rows' Next Up into Continue Watching.
    private static func mergesNextUp(_ sections: [ResolvedSection], into sources: [ResolvedSection]) -> Bool {
        sections.contains { $0.sectionType == "next_up" } && !sources.contains { $0.sectionType == "next_up" }
    }

    /// The rows the spotlight starts with: the first three with items.
    private static func firstRows(of sources: [ResolvedSection]) -> [ResolvedSection] {
        Array(sources.filter { !$0.items.isEmpty }.prefix(maximumRows))
    }

    /// Each row's first item, then each row's second, and so on.
    nonisolated private static func interleaved(_ rows: [ResolvedSection]) -> [(item: SectionItem, row: ResolvedSection)] {
        let longest = rows.map(\.items.count).max() ?? 0
        return (0..<longest).flatMap { index in
            rows.compactMap { row -> (item: SectionItem, row: ResolvedSection)? in
                row.items.indices.contains(index) ? (row.items[index], row) : nil
            }
        }
    }

    private var storageKey: String? { currentKey() }

    nonisolated private static func storageKey(server: String, profile: String) -> String {
        "tvos.homeSpotlight.v1.\(server).\(profile)"
    }

    /// Beside the choice, but never synced through iCloud.
    nonisolated private static func resumeRowKey(_ key: String) -> String { key + ".resumeRow" }

    /// The saved choice without repeats, at most three rows.
    private static func savedRowIDs(forKey key: String, in defaults: SharedDefaults) -> [String]? {
        guard let data = defaults.data(forKey: key),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        let unique = NSOrderedSet(array: ids).array.compactMap { $0 as? String }
        return Array(unique.prefix(maximumRows))
    }

    private func save(_ ids: [String]) {
        guard let key = storageKey, let data = try? JSONEncoder().encode(ids) else { return }
        defaults.set(data, forKey: key)
        loadedKey = key
        selectedRowIDs = ids
    }
}

struct TVHomeSpotlightSlide: Identifiable, Codable, Equatable {
    let item: SectionItem
    let rowID: String
    let rowTitle: String
    var id: String { item.contentId }

    #if os(tvOS)
    /// The slide's text and artwork, with an episode's series background
    /// once it's known.
    @MainActor var content: TVMarqueeContent {
        TVMarqueeContent(item: item, backdropUrl: HomeSeriesBackdrops.shared.art(for: item).url,
                         rowId: rowID, rowTitle: rowTitle)
    }
    #endif
}

/// Home card captions on this device, for each server and profile. Home
/// posters are always Large; only the caption can be chosen.
@Observable
@MainActor
final class TVHomeCardPreferences {
    static let shared = TVHomeCardPreferences()

    /// Bumped on every change, so readers see it.
    private var revision = 0
    private let defaults = SharedDefaults.shared
    /// Cards read `presentation` many times per body, so it's worked out once
    /// per profile key and revision.
    @ObservationIgnored private var cachedPresentation: (key: String?, revision: Int, value: CardPresentationPreference)?

    private var captionKey: String? {
        guard let server = ServerRegistry.shared.activeServerId,
              let profile = AuthService.shared.profileId else { return nil }
        return "tvos.homeCards.v1.\(server).\(profile).captions"
    }

    /// A poster size saved by an older build, or synced from a device still
    /// running one, is ignored.
    var presentation: CardPresentationPreference {
        let revision = revision
        let key = captionKey
        if let cached = cachedPresentation, cached.key == key, cached.revision == revision {
            return cached.value
        }
        let caption = key.flatMap { defaults.string(forKey: $0) }
            .flatMap(CardCaptionStyle.init(rawValue:)) ?? .titleMetadata
        let value = CardPresentationPreference(posterSize: .large, caption: caption)
        cachedPresentation = (key, revision, value)
        return value
    }

    func cloudPreferencesChanged() { revision += 1 }

    func setCaptionStyle(_ caption: CardCaptionStyle) {
        guard let captionKey else { return }
        defaults.set(caption.rawValue, forKey: captionKey)
        revision += 1
    }

    func reset() {
        guard let captionKey else { return }
        defaults.removeObject(forKey: captionKey)
        revision += 1
    }
}
#endif
