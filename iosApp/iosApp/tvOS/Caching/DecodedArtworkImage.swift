import SwiftUI

/// What an artwork view shows before its image arrives, and after a failure.
enum ImagePlaceholderStyle {
    /// The thumbhash (or the surface colour), with a film mark on failure.
    case surface
    /// Nothing at all.
    case clear

    var showsErrorIcon: Bool { self == .surface }
}

#if os(tvOS)
extension EnvironmentValues {
    /// When false, artwork views start no new loads and keep what they hold.
    @Entry var tvArtworkLoadingEnabled: Bool = true
}
#endif

/// Server artwork decoded at the size it is drawn, through the shared
/// pipeline. A card-size decode warmed earlier stands in until the exact
/// size is ready. On iPhone and iPad, Emby and Jellyfin artwork is asked for
/// at a width that fits the box (``PosterImageCache/displayArtwork``), and
/// artwork already shown stays up while a new size of it loads.
struct CachedAsyncImage: View {
    let url: String
    var targetSize: CGSize?
    var thumbhash: String?
    var contentMode: ContentMode
    var alignment: Alignment
    var placeholderStyle: ImagePlaceholderStyle
    var onImageLoaded: (() -> Void)?
    var cacheScope: String?
    /// Decodes at this size instead of `targetSize`, for a small softened
    /// copy in a Home row, where `targetSize` is also the drawn size.
    var decodeSize: CGSize?
    var softening: Float?
    var isArtworkResident: Bool
    /// For profile pictures only (``VividImageRequest/keepsLastCopy``).
    var keepsLastCopy: Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when a decoded image turns out wider than its kind suggested,
    /// so the box asks again for a width that covers it.
    @State private var aspectRevision = 0
    /// Bumped when a check for a wider saved copy finishes, so the box
    /// loads with its answer (``ServerArtworkSavedCopies``).
    @State private var savedCopyRevision = 0
    #if os(tvOS)
    @Environment(\.tvHomeStableRows) private var inStableRows
    @Environment(\.tvHomeRowArtworkGate) private var rowGate
    @Environment(\.tvArtworkLoadingEnabled) private var loadingEnabled
    #endif

    init(
        url: String,
        targetSize: CGSize? = nil,
        thumbhash: String? = nil,
        contentMode: ContentMode = .fill,
        alignment: Alignment = .center,
        placeholderStyle: ImagePlaceholderStyle = .surface,
        onImageLoaded: (() -> Void)? = nil,
        cacheScope: String? = nil,
        decodeSize: CGSize? = nil,
        softening: Float? = nil,
        isArtworkResident: Bool = true,
        keepsLastCopy: Bool = false
    ) {
        self.url = url
        self.targetSize = targetSize
        self.thumbhash = thumbhash
        self.contentMode = contentMode
        self.alignment = alignment
        self.placeholderStyle = placeholderStyle
        self.onImageLoaded = onImageLoaded
        self.cacheScope = cacheScope
        self.decodeSize = decodeSize
        self.softening = softening
        self.isArtworkResident = isArtworkResident
        self.keepsLastCopy = keepsLastCopy
    }

    /// Everything that doesn't depend on the drawn size, worked out once
    /// per body so gate and server changes are observed here.
    private struct Source {
        let url: URL?
        let scope: String
        let mayLoad: Bool
        let inHomeRow: Bool
    }

    var body: some View {
        let _ = VividImageDiagnostics.shared.count("leaf.CachedAsyncImage.body")
        let source = makeSource()
        #if os(tvOS)
        if inStableRows, let targetSize {
            artwork(source, drawSize: targetSize)
                .frame(width: targetSize.width, height: targetSize.height)
        } else {
            GeometryReader { proxy in artwork(source, drawSize: proxy.size) }
        }
        #else
        GeometryReader { proxy in artwork(source, drawSize: proxy.size) }
        #endif
    }

    private func makeSource() -> Source {
        #if os(tvOS)
        let inHomeRow = rowGate != nil
        let allowed = isArtworkResident && (rowGate?.enabled ?? true)
        let loadingSwitch = loadingEnabled
        #else
        let inHomeRow = false
        let allowed = isArtworkResident
        let loadingSwitch = true
        #endif
        return Source(
            url: allowed ? resolvedURL : nil,
            scope: cacheScope ?? VividCacheScope.artwork,
            mayLoad: allowed && loadingSwitch,
            inHomeRow: inHomeRow
        )
    }

    private var resolvedURL: URL? {
        let base = MediaServerProvider.active == .silo
            ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        return SiloAPICompatibility.artworkURL(url, relativeTo: base)
    }

    private func artwork(_ source: Source, drawSize: CGSize) -> some View {
        let decodeSize = decodeSize ?? targetSize ?? drawSize
        let pixelSize = CGSize(width: decodeSize.width * displayScale, height: decodeSize.height * displayScale)
        let _ = aspectRevision
        let display = source.url.map {
            PosterImageCache.displayArtwork(
                for: $0,
                pixelSize: pixelSize,
                fills: contentMode == .fill,
                cacheScope: source.scope
            )
        }
        let cardImage = softening == nil ? display?.warmed : nil
        let _ = savedCopyRevision
        let drawn = display?.url.map { url in
            var request = PosterImageCache.displayRequest(
                url: url,
                pixelSize: pixelSize,
                cacheScope: source.scope,
                softening: softening
            )
            request.keepsLastCopy = keepsLastCopy
            return request
        }
        // A wider copy saved on disk loads instead of the drawn width. The
        // drawn width waits for that check, once per artwork and width.
        let savedCopy = display?.warmed == nil || display?.standsIn == true
            ? PosterImageCache.savedCopy(for: drawn, original: source.url)
            : .notNeeded
        let request: VividImageRequest? = switch savedCopy {
        case .wider(let url): drawn?.replacingURL(VividImageRequest(url: url).url)
        case .notNeeded, .none, .pending: drawn
        }
        let animates = !source.inHomeRow && !reduceMotion && cardImage == nil
        var transaction = Transaction(animation: animates ? .easeOut(duration: VividTheme.slowDuration) : nil)
        if source.inHomeRow { transaction.disablesAnimations = true }
        // Every device keeps the picture when only its signed link is
        // renewed. iPhone and iPad keep it when its size changes too; Apple
        // TV doesn't, to stay inside its row memory budget.
        #if os(tvOS)
        let keepsImageAcrossSizes = false
        #else
        let keepsImageAcrossSizes = true
        #endif
        return VividLazyImage(
            request: request,
            transaction: transaction,
            isLoadingEnabled: source.mayLoad && savedCopy != .pending,
            keepsImageAcrossSizes: keepsImageAcrossSizes
        ) { state in
            Group {
            if let image = state.image ?? cardImage.map({ Image(platformImage: $0) }) {
                image
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: drawSize.width, height: drawSize.height, alignment: alignment)
                    .clipped()
                    .transition(.opacity)
                    .onAppear {
                        onImageLoaded?()
                        noteDecodedShape(state.pixelSize ?? cardImage.map(Self.pixelSize(of:)), of: source.url, shown: request, boxPixels: pixelSize)
                    }
                    .onChange(of: state.pixelSize) { _, shape in
                        noteDecodedShape(shape, of: source.url, shown: request, boxPixels: pixelSize)
                    }
            } else {
                placeholder
                    .frame(width: drawSize.width, height: drawSize.height)
                    .overlay {
                        if state.error != nil, source.mayLoad, placeholderStyle.showsErrorIcon {
                            Image(systemName: "film")
                                .foregroundStyle(Color.vividOnSurface.opacity(0.3))
                        }
                    }
            }
            }
            .onChange(of: state.error != nil) { _, failed in
                // A saved copy that has since gone (evicted, or the disk
                // cleared) falls back to the drawn width.
                guard failed, case .wider = savedCopy, let drawn else { return }
                PosterImageCache.recordSavedCopy(nil, for: drawn)
                savedCopyRevision &+= 1
            }
        }
        #if !os(tvOS)
        .task(id: savedCopy == .pending ? display?.url : nil) {
            // Off the main thread: it reads saved responses from disk.
            guard savedCopy == .pending, let drawn, let wanted = display?.url, let original = source.url else { return }
            let scope = source.scope
            let wider = await Task.detached(priority: .userInitiated) {
                PosterImageCache.cachedWiderURL(for: original, wanted: wanted, cacheScope: scope)
            }.value
            // Kept under the drawn request's own link, the one `savedCopy`
            // reads, which may have moved onto the server's current address.
            PosterImageCache.recordSavedCopy(wider, for: drawn)
            if !Task.isCancelled { savedCopyRevision &+= 1 }
        }
        #endif
        #if os(tvOS)
        .onChange(of: request) { previous, _ in
            // Home rows let go of decodes they no longer show, so browsing
            // stays inside the row budget. Disk copies stay.
            guard rowGate != nil, let previous else { return }
            let cache = VividImagePipeline.shared.cache
            cache.removeCachedImage(for: previous, caches: .memory)
            cache.removeCachedImage(
                for: PosterImageCache.cardRequest(for: previous.url, cacheScope: previous.cacheScope),
                caches: .memory
            )
        }
        #endif
    }

    private static func pixelSize(of image: PlatformImage) -> CGSize {
        CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    /// Remembers the shape of a decoded Emby or Jellyfin image. When it's
    /// wider than its kind suggested (an Emby episode's 16:9 still in a
    /// poster box) and the link in use is too narrow to cover the box, asks
    /// again; the shown image stays up meanwhile.
    private func noteDecodedShape(_ shape: CGSize?, of url: URL?, shown request: VividImageRequest?, boxPixels: CGSize) {
        guard let shape, let url, let request, ServerArtworkSizing.platformSizesArtwork else { return }
        ServerArtworkAspects.shared.record(shape, for: url)
        guard contentMode == .fill,
              let current = ServerArtworkSizing.artwork(in: request.url)?.maxWidth,
              let corrected = ServerArtworkSizing.artwork(in: ServerArtworkSizing.sizedURL(
                  url,
                  pixelSize: boxPixels,
                  fills: true,
                  aspect: shape.width / shape.height
              ))?.maxWidth,
              corrected > current
        else { return }
        aspectRevision &+= 1
    }

    @ViewBuilder
    private var placeholder: some View {
        switch placeholderStyle {
        case .surface: ThumbhashImage(thumbhash: thumbhash)
        case .clear: Color.clear
        }
    }
}
