import os
import UIKit

/// Request shapes, warming and decoded-memory budgets for artwork. The request
/// and warming helpers can be called from any thread; `install()` runs once at
/// launch, on main, before any artwork loads.
enum PosterImageCache {
    /// The main screen's scale, never below 1. UIKit only gives the scale out
    /// on the main actor, so `install()` copies it at launch and this reads
    /// the copy from any thread.
    static var displayScale: CGFloat {
        if let recorded = recordedDisplayScale.withLock({ $0 }) { return recorded }
        // Nothing asks before `install()`, but if something did, this reads
        // UIKit on main and waits.
        if Thread.isMainThread { return MainActor.assumeIsolated { readDisplayScale() } }
        return DispatchQueue.main.sync { MainActor.assumeIsolated { readDisplayScale() } }
    }

    private static let recordedDisplayScale = OSAllocatedUnfairLock<CGFloat?>(initialState: nil)

    /// Bumped by every account switch. A warm worked out off the main thread
    /// queues its requests under this lock only if no switch came in
    /// meanwhile, and a switch bumps it before stopping the prefetcher, so a
    /// warm from the previous account is either stopped or never queued.
    private static let accountGeneration = OSAllocatedUnfairLock(initialState: 0)

    /// Reads the scale once; later calls keep the first value.
    @MainActor
    private static func readDisplayScale() -> CGFloat {
        let scale = max(1, UIScreen.main.scale)
        return recordedDisplayScale.withLock { recorded in
            if let recorded { return recorded }
            recorded = scale
            return scale
        }
    }

    private static let mebibyte = 1_048_576

    /// Card decodes are bounded by this longest edge in pixels.
    private static var cardEdge: Float { Float(320 * displayScale) }

    private static var hasConstrainedMemory: Bool {
        ProcessInfo.processInfo.physicalMemory <= 3_500_000_000
    }

    private static var decodedBudget: (cost: Int, count: Int) {
        #if os(tvOS)
        hasConstrainedMemory ? (96 * mebibyte, 180) : (160 * mebibyte, 280)
        #else
        (256 * mebibyte, 400)
        #endif
    }

    private static let prefetcher: VividImagePrefetcher = {
        let prefetcher = VividImagePrefetcher(
            pipeline: VividImagePipeline.shared,
            destination: .memoryCache,
            maxConcurrentRequestCount: 2
        )
        prefetcher.priority = .normal
        return prefetcher
    }()

    /// Registered once, the first time `install()` runs. Notification Center
    /// keeps the observer until it's removed, and it never is, so the token
    /// isn't kept.
    private static let memoryWarningObserver: Void = {
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            VividImageDiagnostics.shared.count("memory.warning")
            PosterImageCache.trimDecodedMemory()
        }
    }()

    @MainActor
    static func install() {
        _ = readDisplayScale()
        let budget = decodedBudget
        VividImagePipeline.shared = VividImagePipeline(costLimit: budget.cost, countLimit: budget.count)
        VividImageRequest.rebasedURL = { ServerRegistry.rebasedOntoRoute($0) }
        VividImageRequest.addressVariants = { ServerRegistry.addressVariants(of: $0) }
        _ = memoryWarningObserver
    }

    static func displayRequest(
        url: URL,
        pixelSize: CGSize,
        priority: VividImageRequest.Priority = .normal,
        cacheScope: String = VividCacheScope.artwork,
        softening: Float? = nil
    ) -> VividImageRequest {
        var request = VividImageRequest(url: url, priority: priority, cacheScope: cacheScope)
        request.thumbnail = .init(size: pixelSize, unit: .pixels, contentMode: .aspectFill)
        request.softening = softening
        return request
    }

    /// What artwork drawn `pixelSize` big loads, and a warmed card decode to
    /// show until it's ready.
    ///
    /// Emby and Jellyfin artwork asks for a width that fits the box on iPhone
    /// and iPad (``ServerArtworkSizing``). A card warmed at a width that's big
    /// enough is loaded at that width rather than fetched again at a smaller
    /// one, and one warmed smaller stands in while the right width loads
    /// (`standsIn`). Nothing loads for an empty box: it waits for layout, so a
    /// first pass can't fetch a width it then throws away. Other links load
    /// as given.
    static func displayArtwork(
        for url: URL,
        pixelSize: CGSize,
        fills: Bool,
        cacheScope: String,
        sizesArtwork: Bool = ServerArtworkSizing.platformSizesArtwork
    ) -> (url: URL?, warmed: PlatformImage?, standsIn: Bool) {
        guard sizesArtwork, let artwork = ServerArtworkSizing.artwork(in: url) else {
            return (url, warmedCardImage(for: url, cacheScope: cacheScope), false)
        }
        let aspect = ServerArtworkAspects.shared.aspect(of: artwork)
        guard let needed = artwork.width(pixelSize: pixelSize, fills: fills, aspect: aspect) else { return (nil, nil, false) }
        let sized = artwork.url(width: needed)
        if let warmed = warmedCardImage(for: sized, cacheScope: cacheScope) { return (sized, warmed, false) }
        let others = artwork.availableWidths.filter { $0 != needed }
        for width in others where width > needed {
            let larger = artwork.url(width: width)
            if let warmed = warmedCardImage(for: larger, cacheScope: cacheScope) { return (larger, warmed, false) }
        }
        for width in others.reversed() where width < needed {
            if let warmed = warmedCardImage(for: artwork.url(width: width), cacheScope: cacheScope) {
                return (sized, warmed, true)
            }
        }
        return (sized, nil, false)
    }

    /// What a box should load instead of `drawn`, from what's saved on disk.
    enum SavedCopy: Equatable {
        /// Not an Emby or Jellyfin link below its full width, or `drawn` is
        /// already decoded in memory: load it as it is.
        case notNeeded
        /// Not checked yet: hold the load until the check finishes.
        case pending
        /// Checked: nothing wider is saved, so load `drawn`.
        case none
        /// Checked: this wider copy is saved, so load it instead.
        case wider(URL)
    }

    /// Whether `drawn` should load as it is, wait for a disk check, or load a
    /// wider copy saved earlier. Reads only memory, so it's cheap in a body;
    /// the disk check itself is ``cachedWiderURL(for:wanted:cacheScope:)``,
    /// and its answer is kept for the session in ``ServerArtworkSavedCopies``.
    static func savedCopy(
        for drawn: VividImageRequest?,
        original: URL?,
        sizesArtwork: Bool = ServerArtworkSizing.platformSizesArtwork
    ) -> SavedCopy {
        guard sizesArtwork, let drawn, let original,
              let ceiling = ServerArtworkSizing.artwork(in: original)?.maxWidth,
              let width = ServerArtworkSizing.artwork(in: drawn.url)?.maxWidth,
              width < ceiling,
              VividImagePipeline.shared.cache[drawn] == nil
        else { return .notNeeded }
        switch ServerArtworkSavedCopies.shared.answer(for: drawn.url, cacheScope: drawn.cacheScope) {
        case nil: return .pending
        case .some(nil): return .none
        case .some(.some(let wider)): return .wider(wider)
        }
    }

    /// Keeps the answer of a disk check for `drawn`, under the same link and
    /// scope ``savedCopy(for:original:sizesArtwork:)`` reads.
    static func recordSavedCopy(_ wider: URL?, for drawn: VividImageRequest) {
        ServerArtworkSavedCopies.shared.record(wider, for: drawn.url, cacheScope: drawn.cacheScope)
    }

    /// A wider copy of `original`'s artwork already saved on disk, when the
    /// width `wanted` asks for isn't: loading it costs no download and still
    /// works offline, such as after an update when the disk holds only the
    /// widths an earlier build asked for. Reads saved responses from the disk
    /// cache, so call it off the main thread, once per artwork and width.
    static func cachedWiderURL(for original: URL, wanted: URL, cacheScope: String) -> URL? {
        let cache = VividImagePipeline.shared.cache
        return cachedWiderURL(for: original, wanted: wanted) { url in
            cache.containsData(for: VividImageRequest(url: url, cacheScope: cacheScope))
        }
    }

    /// What a warm should load for `url`: `url` itself, or a wider copy of
    /// the same artwork already saved on disk when `url` isn't, so a warm
    /// never downloads a width the disk can already cover (as after an
    /// update, when the disk holds the full widths an earlier build saved).
    /// The answer is kept in ``ServerArtworkSavedCopies`` for the card that
    /// draws it. Reads saved responses from disk, so call it off the main
    /// thread, or only for links not already on disk.
    static func warmURL(
        for url: URL,
        cacheScope: String = VividCacheScope.artwork,
        sizesArtwork: Bool = ServerArtworkSizing.platformSizesArtwork
    ) -> URL {
        guard sizesArtwork, let artwork = ServerArtworkSizing.artwork(in: url) else { return url }
        let cache = VividImagePipeline.shared.cache
        let chosen = warmURL(for: artwork) { cache.containsData(for: VividImageRequest(url: $0, cacheScope: cacheScope)) }
        // Kept under the link as the card's request will hold it.
        let drawn = VividImageRequest(url: url, cacheScope: cacheScope)
        recordSavedCopy(chosen == url ? nil : chosen, for: drawn)
        return chosen
    }

    /// ``warmURL(for:cacheScope:sizesArtwork:)`` with the disk check passed
    /// in. Any of Vivid's widths above the link's own counts, since the warm
    /// doesn't know the width the server core first asked for.
    static func warmURL(for artwork: ServerArtworkSizing.Artwork, isOnDisk: (URL) -> Bool) -> URL {
        guard !isOnDisk(artwork.url) else { return artwork.url }
        for width in ServerArtworkSizing.widths where width > artwork.maxWidth {
            let wider = artwork.url(width: width)
            if isOnDisk(wider) { return wider }
        }
        return artwork.url
    }

    /// ``cachedWiderURL(for:wanted:cacheScope:)`` with the disk check passed
    /// in. Nil when `wanted` is on disk, isn't a width of `original`, or no
    /// wider width is.
    static func cachedWiderURL(for original: URL, wanted: URL, isOnDisk: (URL) -> Bool) -> URL? {
        guard let artwork = ServerArtworkSizing.artwork(in: original),
              let wantedWidth = ServerArtworkSizing.artwork(in: wanted)?.maxWidth,
              artwork.identity == ServerArtworkSizing.identity(of: wanted),
              wantedWidth < artwork.maxWidth,
              !isOnDisk(wanted)
        else { return nil }
        for width in artwork.availableWidths where width > wantedWidth {
            let wider = artwork.url(width: width)
            if isOnDisk(wider) { return wider }
        }
        return nil
    }

    #if os(iOS)
    /// The link a warm loads so the card that draws it finds it: Emby and
    /// Jellyfin artwork sized for a card `width` points wide, a 16:9 still
    /// when `isStill` and a 2:3 poster otherwise.
    static func cardWarmURL(for url: URL, width: CGFloat, isStill: Bool) -> URL {
        let height = isStill ? width * 9 / 16 : width * 3 / 2
        return ServerArtworkSizing.sizedURL(
            url,
            pixelSize: CGSize(width: width * displayScale, height: height * displayScale),
            fills: true,
            aspect: ServerArtworkAspects.shared.aspect(of: url)
        )
    }

    /// The link a Home card loads for its artwork: Home's poster or still
    /// width at the chosen card size, so warms and the card share it.
    @MainActor
    static func homeCardURL(for url: URL, isStill: Bool) -> URL {
        let scale = TVHomeCardPreferences.shared.presentation.posterSize.scale
        let width = isStill ? HomeFeedMetrics.stillWidth : HomeFeedMetrics.posterWidth
        return cardWarmURL(for: url, width: width * scale, isStill: isStill)
    }
    #endif

    static func cardWarmRequest(for url: URL) -> VividImageRequest {
        cardRequest(for: url, cacheScope: VividCacheScope.artwork)
    }

    /// The card-size decode of `url` in a given scope.
    static func cardRequest(for url: URL, cacheScope: String) -> VividImageRequest {
        var request = VividImageRequest(url: url, cacheScope: cacheScope)
        request.thumbnail = .init(maxPixelSize: cardEdge)
        return request
    }

    static func paletteSampleRequest(for url: URL) -> VividImageRequest {
        var request = VividImageRequest(url: url, priority: .low)
        request.thumbnail = .init(maxPixelSize: 64)
        return request
    }

    /// The card-size decode if it is already in memory. Never loads.
    static func warmedCardImage(for url: URL, cacheScope: String = VividCacheScope.artwork) -> PlatformImage? {
        VividImagePipeline.shared.cache[cardRequest(for: url, cacheScope: cacheScope)]?.image
    }

    static func prefetchCardArtwork(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        prefetcher.startPrefetching(with: urls.map(cardWarmRequest(for:)))
    }

    /// ``prefetchCardArtwork(_:)`` after swapping each Emby or Jellyfin link
    /// for a wider copy already saved on disk (``warmURL(for:cacheScope:sizesArtwork:)``),
    /// worked out off the main thread. The work stays in the account it
    /// started in: nothing is queued if the account changed meanwhile.
    /// Apple TV warms the links as given.
    static func prefetchCardArtworkReusingSavedCopies(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard ServerArtworkSizing.platformSizesArtwork else { return prefetchCardArtwork(urls) }
        let scope = VividCacheScope.artwork
        let generation = accountGeneration.withLock { $0 }
        Task.detached(priority: .utility) {
            let requests = urls.map { cardRequest(for: warmURL(for: $0, cacheScope: scope), cacheScope: scope) }
            accountGeneration.withLock { current in
                guard current == generation, VividCacheScope.artwork == scope else { return }
                prefetcher.startPrefetching(with: requests)
            }
        }
    }

    static func stopPrefetchingCardArtwork(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        prefetcher.stopPrefetching(with: urls.map(cardWarmRequest(for:)))
    }

    /// Warms the full-size decode of each URL.
    static func prefetchOriginalArtwork(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        prefetcher.startPrefetching(with: urls)
    }

    /// Drops every decoded image from memory; disk copies stay.
    static func trimDecodedMemory() {
        VividImagePipeline.shared.cache.removeAll(caches: .memory)
    }

    static func resetForAccountSwitch() async {
        accountGeneration.withLock { $0 &+= 1 }
        prefetcher.stopPrefetching()
        ServerArtworkAspects.shared.removeAll()
        ServerArtworkSavedCopies.shared.removeAll()
        await VividImagePipeline.shared.cancelForAccountSwitch()
    }
}

#if os(tvOS)
extension PosterImageCache {
    /// Home holds more decoded artwork while it is browsed.
    static func setHomeBrowsingMemoryBudget(_ enabled: Bool) {
        let cache = VividImagePipeline.shared.cache
        if enabled {
            cache.setMemoryLimits(cost: (hasConstrainedMemory ? 192 : 320) * mebibyte, count: 600)
        } else {
            let budget = decodedBudget
            cache.setMemoryLimits(cost: budget.cost, count: budget.count)
        }
    }

    /// Warms the first eight distinct cast photos of a movie.
    static func prefetchVisibleMovieCast(for detail: ItemDetail) {
        guard detail.type == "movie", let cast = detail.cast else { return }
        var collected: [URL] = []
        var seen = Set<String>()
        for member in cast {
            if collected.count == 8 { break }
            guard let text = member.photoUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty,
                  let url = URL(string: text),
                  seen.insert(url.absoluteString).inserted else { continue }
            collected.append(url)
        }
        prefetchCardArtwork(collected)
    }
}
#endif
