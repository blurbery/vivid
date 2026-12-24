#if os(tvOS) || os(iOS)
import Foundation
import CryptoKit
import CoreGraphics
#if os(tvOS)
import SwiftUI
#endif

/// Home's rows, spotlight slides and library list, saved on the device for
/// each server, account and profile, so Home paints at once on the next
/// launch. Only enabled rows are kept, and the artwork they show is warmed
/// into the disk cache. It's a disposable cache: clearing it removes nothing
/// from the server.
@Observable
@MainActor
final class TVHomeMetadataCache {
    static let shared = TVHomeMetadataCache()

    struct Row: Codable {
        let section: ResolvedSection
        let updatedAt: Date
    }

    /// The saved file. Field names and the version are the on-disk format.
    struct Snapshot: Codable {
        var version = 1
        /// The language Vivid showed when this was saved, nil for English:
        /// the row titles Vivid names itself are in it.
        var language = VividAppLanguage.tmdbLanguage
        var rows: [Row] = []
        var spotlight: [TVHomeSpotlightSlide] = []
        var spotlightUpdatedAt: Date?
        /// The Spotlight choice the slides were made for. They can come from
        /// other rows while the chosen ones have nothing to show. Optional,
        /// so snapshots saved before it existed still load.
        var spotlightChoice: [String]?
        var details: [String: ItemDetail] = [:]
        var libraries: LibrariesResponse?
        /// Optional, so snapshots saved before it existed still load.
        var spotlightPreparation: [String: SpotlightPreparation]?
    }

    /// The crop and tint worked out for one spotlight artwork URL.
    struct SpotlightPreparation: Codable, Equatable {
        var cropVersion = 1
        var subject: CGRect?
        var cropPrepared = false
        var tint: [Double]?
        /// Missing on tints saved before the main-colour sampling (an
        /// average), which are worked out again.
        var tintVersion: Int?
    }

    /// One entry on the Metadata settings page.
    struct Status: Identifiable {
        let id: String
        let title: String
        let count: Int
        let updatedAt: Date?
    }

    static let spotlightID = "vivid.cache.spotlight"
    nonisolated private static let maximumSnapshotBytes = 8 * 1024 * 1024
    nonisolated private static let currentCropVersion = 1
    nonisolated private static let currentTintVersion = 2

    private(set) var snapshot = Snapshot()
    private(set) var storageError: String?

    /// Spotlight crop and tint records, keyed by artwork URL.
    @ObservationIgnored private var preparedSpotlight: [String: SpotlightPreparation] = [:]
    #if os(tvOS)
    @ObservationIgnored private var cropTasks: [String: Task<CGRect?, Never>] = [:]
    @ObservationIgnored private var tintTasks: [String: Task<Color?, Never>] = [:]
    #endif
    @ObservationIgnored private var loadedScope: String?
    /// Bumped whenever loaded state is replaced or cleared, so work started
    /// before then can tell it's stale.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var enrichmentTask: Task<Void, Never>?
    @ObservationIgnored private var warmedURLs = Set<URL>()
    /// Bumped each time the artwork warm is worked out again, so an earlier
    /// off-main check can't start a stale warm.
    @ObservationIgnored private var artworkWarmGeneration = 0
    @ObservationIgnored private var artworkCheck: Task<Set<URL>, Never>?
    @ObservationIgnored private var pendingRemovals = Set<URL>()
    @ObservationIgnored private let writer: HomeMetadataWriter
    @ObservationIgnored private let snapshotDirectory: URL?
    @ObservationIgnored private let currentScope: () -> String?
    @ObservationIgnored private let homePreferences: @MainActor () -> HomeSectionPreferences
    @ObservationIgnored private let spotlightPreferences: @MainActor () -> TVHomeSpotlightPreferences
    /// The rows Home holds in memory, hidden ones included.
    @ObservationIgnored private let heldSections: @MainActor () -> [ResolvedSection]?
    /// Bumped on every save, so only the latest save reports its outcome.
    @ObservationIgnored private var saveRevision: UInt64 = 0
    @ObservationIgnored private var preparedSnapshot: (scope: String, value: Snapshot?)?
    @ObservationIgnored private var preparation: (scope: String, task: Task<Snapshot?, Never>)?
    @ObservationIgnored private let prefetcher = VividImagePrefetcher(
        pipeline: VividImagePipeline.shared, destination: .diskCache, maxConcurrentRequestCount: 2
    )

    init(writer: HomeMetadataWriter = HomeMetadataWriter(), snapshotDirectory: URL? = nil,
         currentScope: @escaping () -> String? = { VividCacheScope.current },
         homePreferences: @escaping @MainActor () -> HomeSectionPreferences = { HomeSectionPreferences.shared },
         spotlightPreferences: @escaping @MainActor () -> TVHomeSpotlightPreferences = { TVHomeSpotlightPreferences.shared },
         heldSections: @escaping @MainActor () -> [ResolvedSection]? = {
             ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?.sections
         }) {
        self.writer = writer
        self.snapshotDirectory = snapshotDirectory
        self.currentScope = currentScope
        self.homePreferences = homePreferences
        self.spotlightPreferences = spotlightPreferences
        self.heldSections = heldSections
    }

    private var activeScope: String? { currentScope() }

    private func fileURL(for scope: String) -> URL {
        let directory = snapshotDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Vivid/HomeMetadata/v2", isDirectory: true)
        return directory.appendingPathComponent(scope + ".json")
    }

    // MARK: Loading

    /// Reads the current scope's snapshot on the writer queue, so launch and
    /// profile changes wait only for local I/O. Home can then hydrate from
    /// memory before its first render. Callers preparing the same scope share
    /// one read.
    func prepare() async {
        guard let scope = activeScope, scope != loadedScope else { return }
        let expectedGeneration = generation
        let task: Task<Snapshot?, Never>
        if let existing = preparation, existing.scope == scope {
            task = existing.task
        } else {
            preparation?.task.cancel()
            let url = fileURL(for: scope)
            task = Task { [writer] in
                await writer.read { @Sendable in Self.readSnapshot(at: url) }
            }
            preparation = (scope, task)
        }
        let saved = await task.value
        guard !Task.isCancelled, !task.isCancelled,
              generation == expectedGeneration, activeScope == scope,
              loadedScope != scope else { return }
        // Activate without another await, so no save or clear can slip in
        // between checking this read and applying it.
        preparedSnapshot = (scope, saved)
        activate()
    }

    nonisolated private static func readSnapshot(at url: URL) -> Snapshot? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maximumSnapshotBytes,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
              saved.version == 1,
              saved.language == VividAppLanguage.tmdbLanguage else { return nil }
        return saved
    }

    /// Loads the current scope's snapshot, from a prepared read when there
    /// is one, otherwise by reading it now.
    func activate() {
        let scope = activeScope
        guard loadedScope != scope else { return }
        let prepared = preparedSnapshot
        deactivate()
        loadedScope = scope
        guard let scope else { return }
        let saved: Snapshot?
        if let prepared, prepared.scope == scope {
            saved = prepared.value
        } else {
            // Keeps first paint for direct callers. Startup and profile
            // selection prepare on the writer queue instead.
            let url = fileURL(for: scope)
            saved = writer.sync { @Sendable in Self.readSnapshot(at: url) }
        }
        guard let saved else { return }
        snapshot = saved
        #if os(tvOS)
        // Older snapshots kept detail pages. Apple TV's Home doesn't use them.
        snapshot.details.removeAll()
        #endif
        preparedSpotlight = saved.spotlightPreparation ?? [:]
        if MediaServerProvider.active == .emby {
            snapshot.rows.removeAll {
                EmbyAdapter.excludesHomeRow(id: $0.section.id, type: $0.section.sectionType, title: $0.section.title)
            }
            snapshot.spotlight.removeAll { EmbyAdapter.excludesHomeRow(id: $0.rowID, type: "", title: $0.rowTitle) }
        }
        reconcilePreferences()
    }

    /// Forgets the loaded scope and stops everything working for it.
    func deactivate() {
        generation += 1
        preparation?.task.cancel()
        preparation = nil
        preparedSnapshot = nil
        cancelSpotlightWork()
        prefetcher.stopPrefetching()
        warmedURLs.removeAll()
        artworkWarmGeneration &+= 1
        artworkCheck?.cancel()
        artworkCheck = nil
        pendingRemovals.removeAll()
        loadedScope = nil
        snapshot = Snapshot()
        preparedSpotlight.removeAll()
        storageError = nil
    }

    /// Fills the response cache from the snapshot where it has nothing yet,
    /// so Home paints before the network answers.
    func hydrate() {
        activate()
        let responses = ResponseCache.shared
        if responses.get(CacheKey.homeSections, as: SectionsResponse.self) == nil,
           !snapshot.rows.isEmpty || snapshot.spotlightUpdatedAt != nil {
            let home = homePreferences()
            home.refresh()
            let sections = Self.rebuildingHiddenRows(from: snapshot.spotlight, into: snapshot.rows.map(\.section), home: home)
            responses.set(SectionsResponse(sections: sections), for: CacheKey.homeSections)
        }
        if let libraries = snapshot.libraries,
           responses.get(CacheKey.userLibraries, as: LibrariesResponse.self) == nil {
            responses.set(libraries, for: CacheKey.userLibraries)
        }
        #if os(iOS)
        for (id, detail) in snapshot.details {
            responses.set(detail, for: CacheKey.itemDetail(id))
        }
        #endif
    }

    /// The spotlight can come from rows Home hides, which aren't in the
    /// snapshot. This rebuilds those rows from their slides, so the spotlight
    /// paints too. They stay hidden on Home.
    static func rebuildingHiddenRows(from slides: [TVHomeSpotlightSlide], into rows: [ResolvedSection],
                                     home: HomeSectionPreferences) -> [ResolvedSection] {
        var sections = rows
        // Hiding the combined row leaves its Next Up half in the snapshot. Give
        // back only the Continue Watching half: merging the two again makes
        // one row, with the slides in their saved order.
        let combinedID = home.arrangedSections(rows, includingHidden: true)
            .first { $0.mergedFrom != nil && $0.mergedFrom?.resume == nil }?.id
        let nextUp = Set(rows.filter { $0.sectionType == "next_up" }.flatMap(\.items).map(\.contentId))
        var present = Set(rows.map(\.id))
        for slide in slides where !home.isVisible(slide.rowID) && present.insert(slide.rowID).inserted {
            let isCombined = slide.rowID == combinedID
            sections.append(ResolvedSection(
                id: slide.rowID, sectionType: isCombined ? "continue_watching" : TVHomeSpotlightPreferences.rebuiltRowType,
                title: slide.rowTitle, featured: false, itemLimit: 20, totalCount: nil,
                isCustom: nil, customized: nil,
                items: slides.filter { $0.rowID == slide.rowID && !(isCombined && nextUp.contains($0.id)) }.map(\.item)
            ))
        }
        return sections
    }

    // MARK: Updates

    /// Every row cut to its first 20 items.
    static func capped(_ response: SectionsResponse) -> SectionsResponse {
        SectionsResponse(sections: response.sections.map { section in
            ResolvedSection(
                id: section.id, sectionType: section.sectionType, title: section.title,
                featured: section.featured, itemLimit: min(section.itemLimit ?? 20, 20),
                totalCount: section.totalCount, isCustom: section.isCustom,
                customized: section.customized, items: Array(section.items.prefix(20))
            )
        })
    }

    /// Saves a fresh Home response: the enabled rows and the spotlight they
    /// feed. An unchanged response only retries artwork and preparation.
    func store(_ response: SectionsResponse) {
        activate()
        guard let loadedScope else { return }
        let previousArtwork = artworkURLs(in: snapshot)
        let now = Date()
        let limited = Self.capped(response)
        let home = homePreferences()
        let spotlight = spotlightPreferences()
        home.refresh()
        spotlight.initializeIfNeeded(from: limited.sections)
        let rows = limited.sections.filter { home.isVisible($0.id) }
        // Only the rows this profile shows on Home feed Who's watching.
        TVPosterWallStore.capture(rows, scope: loadedScope)
        let slides = spotlight.slides(from: limited.sections)
        #if os(iOS)
        // A slide whose item changed needs its details read again.
        let outdated = Self.outdatedDetailIDs(from: snapshot.spotlight, to: slides, now: now) {
            ResponseCache.shared.get(CacheKey.itemDetail($0)) ?? snapshot.details[$0]
        }
        for id in outdated {
            snapshot.details.removeValue(forKey: id)
            ResponseCache.shared.remove(CacheKey.itemDetail(id))
        }
        #else
        let outdated: [String] = []
        #endif
        if outdated.isEmpty, snapshot.rows.map(\.section) == rows, snapshot.spotlight == slides,
           snapshot.spotlightChoice == spotlight.selectedRowIDs,
           snapshot.spotlightUpdatedAt != nil, storageError == nil {
            // Failed or evicted artwork and missing details stay retryable
            // without rewriting an unchanged snapshot on every refresh.
            replaceArtwork(previous: previousArtwork)
            enrichSpotlight()
            return
        }
        snapshot.rows = rows.map { Row(section: $0, updatedAt: now) }
        snapshot.spotlight = slides
        snapshot.spotlightChoice = spotlight.selectedRowIDs
        snapshot.spotlightUpdatedAt = now
        #if os(iOS)
        let slideIDs = spotlightDetailIDs
        snapshot.details = snapshot.details.filter { slideIDs.contains($0.key) }
        for id in slideIDs {
            if let detail: ItemDetail = ResponseCache.shared.get(CacheKey.itemDetail(id)) {
                snapshot.details[id] = detail
            }
        }
        #endif
        replaceArtwork(previous: previousArtwork)
        save()
        enrichSpotlight()
    }

    func storeLibraries(_ libraries: LibrariesResponse) {
        activate()
        guard loadedScope != nil else { return }
        snapshot.libraries = libraries
        save()
    }

    /// Drops rows the person has hidden and, once the Spotlight choice has
    /// changed, slides from rows it no longer uses. Rows just turned back on
    /// are saved as Home holds them, so they and a Spotlight they feed are
    /// there on the next launch even without the server. `held` is for a
    /// caller that has just dropped those rows from memory.
    func reconcilePreferences(turnedOn: [String] = [], held: [ResolvedSection]? = nil) {
        guard loadedScope != nil else { return }
        let home = homePreferences()
        let spotlight = spotlightPreferences()
        home.refresh()
        spotlight.refresh()
        let previousArtwork = artworkURLs(in: snapshot)
        // The response cache is emptied with this scope on every account,
        // profile and server change.
        if !turnedOn.isEmpty, loadedScope == activeScope, let held = held ?? heldSections() {
            snapshot.rows = Self.adding(turnedOn, from: held, to: snapshot.rows,
                                        updatedAt: snapshot.spotlightUpdatedAt ?? Date())
        }
        snapshot.rows.removeAll { !home.isVisible($0.section.id) }
        if let ids = spotlight.selectedRowIDs, ids != snapshot.spotlightChoice {
            snapshot.spotlight.removeAll { !ids.contains($0.rowID) }
        }
        let slideIDs = spotlightDetailIDs
        snapshot.details = snapshot.details.filter { slideIDs.contains($0.key) }
        replaceArtwork(previous: previousArtwork)
        save()
    }

    /// `rows` with the turned-on ones it lacks, each after the rows it
    /// follows in `held`.
    private static func adding(_ turnedOn: [String], from held: [ResolvedSection], to rows: [Row],
                               updatedAt: Date) -> [Row] {
        var rows = rows
        var earlier = Set<String>()
        for section in held {
            if turnedOn.contains(section.id), !rows.contains(where: { $0.section.id == section.id }) {
                let position = rows.lastIndex { earlier.contains($0.section.id) }.map { $0 + 1 } ?? 0
                rows.insert(Row(section: section, updatedAt: updatedAt), at: position)
            }
            earlier.insert(section.id)
        }
        return rows
    }

    // MARK: Settings

    /// Spotlight first, then the enabled rows in Home's order.
    var statuses: [Status] {
        let home = homePreferences()
        var statuses = [Status(id: Self.spotlightID, title: String(localized: "Spotlight"),
                               count: snapshot.spotlight.count, updatedAt: snapshot.spotlightUpdatedAt)]
        let sourceRows = heldSections() ?? snapshot.rows.map(\.section)
        let sections = home.arrangedSections(sourceRows)
            + sourceRows.filter { $0.items.isEmpty && home.isVisible($0.id) }
        for section in sections {
            let saved = snapshot.rows.first { $0.section.id == section.id }
            statuses.append(Status(id: section.id, title: section.title,
                                   count: saved?.section.items.count ?? 0, updatedAt: saved?.updatedAt))
        }
        for saved in snapshot.rows where home.isVisible(saved.section.id)
            && !statuses.contains(where: { $0.id == saved.section.id }) {
            statuses.append(Status(id: saved.section.id, title: saved.section.title,
                                   count: saved.section.items.count, updatedAt: saved.updatedAt))
        }
        return statuses
    }

    /// Clears one entry on the Metadata settings page: the spotlight, or one row.
    func clear(_ id: String) {
        activate()
        StartupContentPrefetcher.invalidateHomeSectionsInFlight()
        generation += 1
        cancelSpotlightWork()
        let previousArtwork = artworkURLs(in: snapshot)
        if id == Self.spotlightID {
            preparedSpotlight.removeAll()
            snapshot.spotlight.removeAll()
            snapshot.spotlightUpdatedAt = nil
            for key in snapshot.details.keys { ResponseCache.shared.remove(CacheKey.itemDetail(key)) }
            snapshot.details.removeAll()
        } else {
            snapshot.rows.removeAll { $0.section.id == id }
        }
        replaceArtwork(previous: previousArtwork)
        save()
    }

    // MARK: Account removal

    func deleteAccountCache(_ account: TVSavedAccount) async throws {
        guard let profileID = account.profile?.id else { return }
        let scope = VividCacheScope.key(serverID: account.serverID, accountID: account.userID, profileID: profileID)
        if loadedScope == scope || preparation?.scope == scope { deactivate() }
        let url = fileURL(for: scope)
        let artwork: Set<URL> = try await withCheckedThrowingContinuation { continuation in
            writer.async { @Sendable in
                continuation.resume(with: Result { try Self.deleteSnapshot(at: url) })
            }
        }
        PosterImageCache.stopPrefetchingCardArtwork(Array(artwork))
        await VividImagePipeline.shared.removeCachedArtwork(for: artwork, scope: scope)
        // The profile's whole scope too, which also covers artwork fetched
        // through an address removed before this launch.
        await VividImagePipeline.shared.removeAllArtwork(inScope: scope)
    }

    /// Deletes a snapshot file and returns every web URL it named, so their
    /// artwork can go too. A file that isn't valid JSON is still deleted.
    nonisolated static func deleteSnapshot(at url: URL) throws -> Set<URL> {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let urls = (try? JSONSerialization.jsonObject(with: data)).map(webURLs(in:)) ?? []
        try FileManager.default.removeItem(at: url)
        return urls
    }

    nonisolated private static func webURLs(in value: Any) -> Set<URL> {
        if let string = value as? String, let url = URL(string: string),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return [url] }
        if let values = value as? [Any] { return values.reduce(into: []) { $0.formUnion(webURLs(in: $1)) } }
        if let values = value as? [String: Any] { return values.values.reduce(into: []) { $0.formUnion(webURLs(in: $1)) } }
        return []
    }

    // MARK: Artwork

    /// The base for Silo's relative artwork paths.
    private var artworkBase: URL? {
        MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
    }

    /// The artwork the saved rows and slides show, series backgrounds included.
    /// On iPhone and iPad, row artwork is warmed at the width Home's cards
    /// ask for (``PosterImageCache/homeCardURL(for:isStill:)``), so the cards
    /// find it on disk rather than downloading it again.
    private func artworkURLs(in value: Snapshot) -> Set<URL> {
        let backdrops = HomeSeriesBackdrops.shared
        let base = artworkBase
        var rowURLs: Set<URL> = []
        for row in value.rows {
            let strings: [String]
            if HomeSeriesBackdrops.applies(toSectionType: row.section.sectionType) {
                strings = row.section.items.map { backdrops.art(for: $0).url }
            } else {
                strings = row.section.items.compactMap(\.posterUrl)
            }
            #if os(iOS)
            let isStill = HomeFeedMeta.usesStills(row.section)
            #endif
            for raw in strings {
                guard let url = Self.webArtworkURL(raw, base: base) else { continue }
                #if os(iOS)
                rowURLs.insert(PosterImageCache.homeCardURL(for: url, isStill: isStill))
                #else
                rowURLs.insert(url)
                #endif
            }
        }
        var strings: [String] = []
        for slide in value.spotlight {
            strings += [backdrops.art(for: slide.item).url, slide.item.logoUrl]
                .compactMap { $0 }.filter { !$0.isEmpty }
            #if os(iOS)
            strings += [value.details[slide.id]?.backdropUrl].compactMap { $0 }
            // The iPhone and iPad spotlight draws no poster; this one is
            // usually a row's too, so it's warmed at the row's width.
            if let poster = slide.item.posterUrl, let url = Self.webArtworkURL(poster, base: base) {
                rowURLs.insert(PosterImageCache.homeCardURL(for: url, isStill: false))
            }
            #else
            strings += [slide.item.posterUrl].compactMap { $0 }.filter { !$0.isEmpty }
            #endif
        }
        return rowURLs.union(strings.compactMap { Self.webArtworkURL($0, base: base) })
    }

    private static func webArtworkURL(_ raw: String, base: URL?) -> URL? {
        guard let url = SiloAPICompatibility.artworkURL(raw, relativeTo: base),
              ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Disk entries follow storage URLs, so a replacement with a new
    /// signature keeps the old bytes. Decoded images follow the full link.
    nonisolated static func evictArtwork(
        _ removed: Set<URL>,
        keeping desired: Set<URL>,
        from cache: VividImageCache,
        cacheScope: String = VividCacheScope.artwork
    ) -> Set<URL> {
        let kept = Set(desired.map { VividImageRequest(url: $0, cacheScope: cacheScope).storageURL })
        for url in removed {
            guard !Task.isCancelled else { return [] }
            let request = VividImageRequest(url: url, cacheScope: cacheScope)
            if !kept.contains(request.storageURL) {
                cache.removeCachedData(for: request, unlessCancelled: true)
            }
        }
        var missing = Set<URL>()
        for url in desired {
            guard !Task.isCancelled else { return [] }
            if !cache.containsData(for: VividImageRequest(url: url, cacheScope: cacheScope)) {
                missing.insert(url)
            }
        }
        return missing
    }

    /// Evicts artwork the snapshot no longer shows and warms what it does,
    /// including anything a failed download or the system evicted.
    private func replaceArtwork(previous: Set<URL>) {
        let previousCheck = artworkCheck
        previousCheck?.cancel()
        artworkWarmGeneration &+= 1
        let turn = artworkWarmGeneration
        let scope = VividCacheScope.artwork
        let owner = loadedScope
        let cache = VividImagePipeline.shared.cache
        let desired = artworkURLs(in: snapshot)
        let removed = previous.subtracting(desired)
        let retained = Set(desired.map(\.absoluteString))
        preparedSpotlight = preparedSpotlight.filter { retained.contains($0.key) }
        prefetcher.stopPrefetching(with: Array(warmedURLs.subtracting(desired)))
        PosterImageCache.stopPrefetchingCardArtwork(Array(removed))
        for url in removed {
            cache.removeCachedImage(for: VividImageRequest(url: url, cacheScope: scope), caches: .memory)
            cache.removeCachedImage(for: PosterImageCache.cardRequest(for: url, cacheScope: scope), caches: .memory)
        }
        warmedURLs = desired

        // Carry unfinished removals forward, but reconsider them against the
        // newest links. Wait out any disk operation already in progress before
        // deciding which bytes the new snapshot still needs.
        pendingRemovals.formUnion(removed)
        pendingRemovals.subtract(desired)
        let removals = pendingRemovals
        let check = Task.detached(priority: .utility) {
            _ = await previousCheck?.value
            guard !Task.isCancelled, VividCacheScope.artwork == scope else { return Set<URL>() }
            let missing = Self.evictArtwork(removals, keeping: desired, from: cache, cacheScope: scope)
            #if os(iOS)
            return missing.filter { !Task.isCancelled && PosterImageCache.warmURL(for: $0, cacheScope: scope) == $0 }
            #else
            return missing
            #endif
        }
        artworkCheck = check
        Task { @MainActor [weak self] in
            let missing = await check.value
            guard let self, self.artworkWarmGeneration == turn, self.activeScope == owner,
                  VividCacheScope.artwork == scope else { return }
            self.artworkCheck = nil
            self.pendingRemovals.removeAll()
            self.prefetcher.priority = .low
            self.prefetcher.startPrefetching(with: missing.map { VividImageRequest(url: $0, priority: .low, cacheScope: scope) })
        }
    }

    // MARK: Spotlight details

    /// iOS episode slides show their series' year and ratings, so the
    /// series' details are saved alongside the episode's.
    static func detailContentIDs(for item: SectionItem) -> [String] {
        #if os(iOS)
        if MediaServerProvider.active.usesNativeUser, item.type == "episode",
           let seriesID = item.seriesId, seriesID != item.contentId {
            return [item.contentId, seriesID]
        }
        #endif
        return [item.contentId]
    }

    #if os(iOS)
    /// The details to read again for slides whose item changed. Silo signs
    /// the links to the same artwork again every so often, so when only the
    /// signatures changed the `saved` details stay until one of their own
    /// links has under an hour left. That is checked on every save: the slides
    /// can keep the same links for days after a renewal.
    static func outdatedDetailIDs(from previous: [TVHomeSpotlightSlide], to current: [TVHomeSpotlightSlide],
                                  now: Date, saved: (String) -> ItemDetail?) -> [String] {
        let items = Dictionary(previous.map { ($0.id, $0.item) }, uniquingKeysWith: { first, _ in first })
        return current.flatMap { slide -> [String] in
            guard let item = items[slide.id] else { return [] }
            let ids = detailContentIDs(for: slide.item)
            if item != slide.item, withoutSignatures(item) != withoutSignatures(slide.item) { return ids }
            return ids.filter { id in
                saved(id).map {
                    (item != slide.item || wasSigned($0, before: slide.item)) && expires($0, by: now.addingTimeInterval(60 * 60))
                } ?? false
            }
        }
    }

    /// Whether the slide's artwork links were renewed after the details were
    /// read. Details with no signed artwork to compare go by their photos.
    private static func wasSigned(_ detail: ItemDetail, before item: SectionItem) -> Bool {
        func expiry(_ link: String?) -> Date? { link.flatMap(SiloAPICompatibility.artworkExpiry) }
        let slide = [item.posterUrl, item.backdropUrl, item.logoUrl].map(expiry)
        let own = [detail.posterUrl, detail.backdropUrl, detail.logoUrl].map(expiry)
        let pairs = zip(own, slide).compactMap { old, new in old.flatMap { old in new.map { (old, $0) } } }
        if !pairs.isEmpty { return pairs.contains { $0.0 < $0.1 } }
        guard let earliest = links(of: detail).compactMap(expiry).min(), let latest = slide.compactMap({ $0 }).max() else { return false }
        return earliest < latest
    }

    private static func expires(_ detail: ItemDetail, by date: Date) -> Bool {
        hasLink(links(of: detail), expiringBy: date)
    }

    /// The links the title page draws from these details. People's photos
    /// can expire on their own.
    private static func links(of detail: ItemDetail) -> [String?] {
        [detail.posterUrl, detail.backdropUrl, detail.logoUrl]
            + (detail.cast ?? []).map(\.photoUrl) + (detail.crew ?? []).map(\.photoUrl)
    }

    private static func hasLink(_ links: [String?], expiringBy date: Date) -> Bool {
        links.contains { link in
            link.flatMap(SiloAPICompatibility.artworkExpiry).map { $0 <= date } ?? false
        }
    }

    private static func withoutSignatures(_ item: SectionItem) -> SectionItem {
        func unsigned(_ link: String?) -> String? {
            link.map { URL(string: $0).map { VividSignedArtwork.storageURL(for: $0).absoluteString } ?? $0 }
        }
        var item = item
        item.posterUrl = unsigned(item.posterUrl)
        item.backdropUrl = unsigned(item.backdropUrl)
        item.logoUrl = unsigned(item.logoUrl)
        item.seriesBackdropUrl = unsigned(item.seriesBackdropUrl)
        return item
    }
    #endif

    func spotlightMetadata(for item: SectionItem) -> ItemDetail? {
        guard MediaServerProvider.active.usesNativeUser,
              let id = Self.detailContentIDs(for: item).last else { return nil }
        return snapshot.details[id]
    }

    private var spotlightDetailIDs: Set<String> {
        Set(snapshot.spotlight.flatMap { Self.detailContentIDs(for: $0.item) })
    }

    /// iOS reads the details its spotlight labels use. Apple TV labels come
    /// from the Home items, so it only prepares each slide's crop and tint.
    private func enrichSpotlight() {
        enrichmentTask?.cancel()
        let expectedGeneration = generation
        let scope = loadedScope
        enrichmentTask = Task { @MainActor in
            let stillCurrent = { self.isCurrent(generation: expectedGeneration, scope: scope) }
            #if os(iOS)
            var seen = Set<String>()
            let ids = snapshot.spotlight.flatMap { Self.detailContentIDs(for: $0.item) }
                .filter { seen.insert($0).inserted }
            for id in ids where snapshot.details[id] == nil {
                guard stillCurrent() else { return }
                let detail: ItemDetail
                if let cached: ItemDetail = ResponseCache.shared.get(CacheKey.itemDetail(id)) {
                    detail = cached
                } else if let fetched = try? await MetadataRequestPool.shared.itemDetail(contentId: id) {
                    detail = fetched
                } else {
                    continue
                }
                guard stillCurrent(),
                      snapshot.spotlight.contains(where: { Self.detailContentIDs(for: $0.item).contains(id) })
                else { return }
                let previousArtwork = artworkURLs(in: snapshot)
                snapshot.details[id] = detail
                ResponseCache.shared.set(detail, for: CacheKey.itemDetail(id))
                replaceArtwork(previous: previousArtwork)
                save()
            }
            #endif
            #if os(tvOS)
            // One at a time, with the same analysis and records the visible
            // carousel uses.
            var prepared = Set<String>()
            let base = artworkBase
            for slide in snapshot.spotlight {
                guard let raw = slide.content.backdropUrl, prepared.insert(raw).inserted else { continue }
                guard stillCurrent() else { return }
                guard let url = SiloAPICompatibility.artworkURL(raw, relativeTo: base) else { continue }
                let record = preparedSpotlight[raw]
                if record?.cropPrepared != true || record?.cropVersion != Self.currentCropVersion {
                    let request = PosterImageCache.displayRequest(url: url, pixelSize: CGSize(width: 768, height: 768), priority: .low)
                    if let image = try? await VividImagePipeline.shared.image(for: request) {
                        guard stillCurrent() else { return }
                        _ = await preparedSpotlightSubject(in: image, url: raw)
                    }
                }
                guard stillCurrent() else { return }
                _ = await preparedSpotlightTint(for: url)
            }
            #endif
        }
    }

    /// Whether enrichment started for this generation and scope may go on.
    private func isCurrent(generation expectedGeneration: Int, scope: String?) -> Bool {
        !Task.isCancelled && expectedGeneration == generation && scope == activeScope
    }

    private func cancelSpotlightWork() {
        #if os(tvOS)
        cropTasks.values.forEach { $0.cancel() }
        tintTasks.values.forEach { $0.cancel() }
        cropTasks.removeAll()
        tintTasks.removeAll()
        #endif
        enrichmentTask?.cancel()
        enrichmentTask = nil
    }

    // MARK: Spotlight crop and tint

    #if os(tvOS)
    /// A tint worked out earlier. Starts no work.
    func cachedSpotlightTint(for url: URL) -> Color? {
        guard let record = preparedSpotlight[url.absoluteString], record.tintVersion == Self.currentTintVersion,
              let rgb = record.tint, rgb.count == 3 else { return nil }
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    /// Where the subject sits in an artwork image, from the saved record or
    /// worked out now. A slide that disappears doesn't cancel the shared
    /// work another slide or the cache may be waiting on; account changes do.
    func preparedSpotlightSubject(in image: UIImage, url: String) async -> CGRect? {
        if let record = preparedSpotlight[url], record.cropPrepared, record.cropVersion == Self.currentCropVersion {
            return record.subject
        }
        let expectedGeneration = generation
        let scope = loadedScope
        let task: Task<CGRect?, Never>
        if let existing = cropTasks[url] {
            task = existing
        } else {
            let key = (scope ?? VividCacheScope.artwork) + "|" + url
            task = Task.detached(priority: .utility) { await TVSpotlightCrop.prepareSubject(in: image, key: key) }
            cropTasks[url] = task
        }
        let subject = await task.value
        if expectedGeneration == generation { cropTasks.removeValue(forKey: url) }
        guard !Task.isCancelled, expectedGeneration == generation, scope == loadedScope else { return subject }
        updateSpotlightPreparation(url: url) {
            $0.cropVersion = Self.currentCropVersion
            $0.cropPrepared = true
            $0.subject = subject
        }
        return subject
    }

    /// The artwork's tint, from the saved record or worked out now.
    func preparedSpotlightTint(for url: URL) async -> Color? {
        if let tint = cachedSpotlightTint(for: url) { return tint }
        let expectedGeneration = generation
        let scope = loadedScope
        let key = url.absoluteString
        let task: Task<Color?, Never>
        if let existing = tintTasks[key] {
            task = existing
        } else {
            task = Task { await HeroBackdropPalette.spotlightTintColor(for: url) }
            tintTasks[key] = task
        }
        let result = await task.value
        if expectedGeneration == generation { tintTasks.removeValue(forKey: key) }
        guard let tint = result,
              !Task.isCancelled, expectedGeneration == generation, scope == loadedScope else { return nil }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if UIColor(tint).getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            updateSpotlightPreparation(url: key) {
                $0.tint = [Double(red), Double(green), Double(blue)]
                $0.tintVersion = Self.currentTintVersion
            }
        }
        return tint
    }

    /// Saves a record only for artwork the snapshot still shows, and only
    /// when it changed.
    private func updateSpotlightPreparation(url: String, update: (inout SpotlightPreparation) -> Void) {
        guard loadedScope != nil, artworkURLs(in: snapshot).contains(where: { $0.absoluteString == url }) else { return }
        var record = preparedSpotlight[url] ?? SpotlightPreparation()
        update(&record)
        guard preparedSpotlight[url] != record else { return }
        preparedSpotlight[url] = record
        save()
    }
    #endif

    // MARK: Saving

    /// Queues a save of the snapshot. Only the latest save for the same
    /// loaded state updates `storageError`.
    private func save() {
        guard let scope = loadedScope else { return }
        saveRevision &+= 1
        let revision = saveRevision
        let expectedGeneration = generation
        var value = snapshot
        value.spotlightPreparation = preparedSpotlight.isEmpty ? nil : preparedSpotlight
        let url = fileURL(for: scope)
        writer.write(scope: scope) { @Sendable [weak self, value] in
            let failure: String?
            do {
                let data = try JSONEncoder().encode(value)
                guard data.count <= Self.maximumSnapshotBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                failure = nil
            } catch {
                failure = String(localized: "Couldn’t save the Home cache. It will retry on the next refresh.")
            }
            Task { @MainActor [weak self] in
                guard let self, self.loadedScope == scope,
                      self.generation == expectedGeneration,
                      self.saveRevision == revision else { return }
                self.storageError = failure
            }
        }
    }
}
#endif
