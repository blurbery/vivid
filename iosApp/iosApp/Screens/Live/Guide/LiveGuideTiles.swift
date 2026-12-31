import UIKit

/// What stands on the tile of one of Vivid's own channels: the logo of the
/// title that's on, made ready for the tile's grey exactly as a playlist's
/// logos are; for a title with no logo its backdrop, which fills the tile;
/// and Live's plain symbol when it has neither.
///
/// Both are read through the cache posters use, at the size they're drawn
/// and away from the main actor, and what's ready is kept for the server,
/// account and profile it was read for (`VividCacheScope`). A guide asks for
/// the titles that are on and the ones that follow them, so a tile changes
/// with its row's hand-over and not a moment after it.
@MainActor
final class LiveGuideTiles {
    enum Look {
        /// Neither a logo nor a backdrop.
        case symbol
        /// Not read yet. The tile stays empty, so the symbol isn't seen
        /// turning into a logo.
        case waiting
        case logo(UIImage)
        /// Fills the tile.
        case backdrop(UIImage)
    }

    typealias Backdrop = @MainActor @Sendable (_ link: String, _ size: CGSize, _ scale: CGFloat) async -> UIImage?

    /// How long a backdrop that couldn't be read is left.
    static let retryAfter: TimeInterval = 2 * 60

    private static let ready: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    private static var failures: [String: Date] = [:]

    private let logos: LiveChannelLogos
    private let backdrop: Backdrop
    /// Whose artwork this is now. A test can stand in its own.
    private let scope: @MainActor () -> String
    private var reading: [String: Task<Void, Never>] = [:]
    /// Something is ready, or turned out not to be there.
    var onArrival: (() -> Void)?

    /// The app's own readers unless a test brings others.
    init(logos: LiveChannelLogos? = nil, backdrop: Backdrop? = nil, scope: @escaping @MainActor () -> String = { VividCacheScope.artwork }) {
        self.scope = scope
        self.logos = logos ?? LiveChannelLogos(ground: LivePlaylistGuideCell.Tile.ground, scope: scope)
        self.backdrop = backdrop ?? { await LiveLineUpArtwork.image($0, size: $1, isCovered: false, scale: $2) }
        self.logos.onArrival = { [weak self] _ in self?.onArrival?() }
    }

    private static func address(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func key(_ link: String, _ size: CGSize, _ scale: CGFloat) -> String {
        "\(scope())|\(Int(size.width * scale))x\(Int(size.height * scale))|\(link)"
    }

    private static func hasFailed(_ key: String) -> Bool {
        guard let at = failures[key] else { return false }
        if Date().timeIntervalSince(at) < retryAfter { return true }
        failures[key] = nil
        return false
    }

    /// What to draw for a title now. Never reads anything.
    func look(_ title: LiveTitle?, metrics: LivePlaylistGuideMetrics, scale: CGFloat) -> Look {
        guard let title else { return .symbol }
        if let logo = Self.address(title.logoURL) {
            switch logos.look(logo, room: metrics.logoRoom, scale: scale) {
            case .ready(let image): return .logo(image)
            case .waiting: return .waiting
            case .none: break
            }
        }
        guard let link = Self.address(title.backdropURL), let tile = metrics.tile else { return .symbol }
        let key = key(link, tile, scale)
        if let image = Self.ready.object(forKey: key as NSString) { return .backdrop(image) }
        return Self.hasFailed(key) ? .symbol : .waiting
    }

    /// Reads what these titles' tiles need, the first ones first. A backdrop
    /// is only read for a title with no logo, or whose logo couldn't be read.
    func want(_ titles: [LiveTitle], metrics: LivePlaylistGuideMetrics, scale: CGFloat) {
        logos.want(titles.compactMap { Self.address($0.logoURL) }, room: metrics.logoRoom, scale: scale)
        guard let tile = metrics.tile else { return }
        for title in titles {
            if let logo = Self.address(title.logoURL) {
                if case .none = logos.look(logo, room: metrics.logoRoom, scale: scale) {} else { continue }
            }
            guard let link = Self.address(title.backdropURL) else { continue }
            let key = key(link, tile, scale), owner = scope()
            guard reading[key] == nil, Self.ready.object(forKey: key as NSString) == nil, !Self.hasFailed(key) else { continue }
            reading[key] = Task { [weak self, backdrop] in
                let image = await backdrop(link, tile, scale)
                guard let self, !Task.isCancelled else { return }
                reading[key] = nil
                // Another profile or account took over while it was read:
                // it's nobody's now.
                guard scope() == owner else { return }
                if let image {
                    Self.ready.setObject(image, forKey: key as NSString, cost: Int(tile.width * tile.height * scale * scale * 4))
                } else {
                    Self.failures[key] = Date()
                }
                onArrival?()
            }
        }
    }

    /// Nothing more is read. What's ready is kept.
    func stop() {
        logos.stop()
        for task in reading.values { task.cancel() }
        reading = [:]
    }

    /// For tests: nothing ready and nothing failed.
    static func forgetAll() {
        ready.removeAllObjects()
        failures = [:]
        LiveChannelLogos.forgetAll()
    }
}
