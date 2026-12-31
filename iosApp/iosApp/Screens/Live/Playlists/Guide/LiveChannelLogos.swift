import UIKit

/// The logos of the playlist channels on screen. They're read a few at a time
/// through the cache posters use, made ready away from the main actor
/// (`LiveLogoArt`) and kept at the size they're drawn, so a row that comes
/// back has its logo at once.
///
/// Each guide has its own, so it can say which logos it still wants. What
/// they've made ready is shared, within the server, account and profile it
/// was read for: the scope the artwork cache itself keeps (`VividCacheScope`),
/// so another profile never sees a picture this one was allowed.
@MainActor
final class LiveChannelLogos {
    enum Look {
        /// There's none, or it couldn't be read: Live's symbol stands in.
        case none
        /// Not read yet. Its place stays empty, so the symbol isn't seen
        /// turning into it.
        case waiting
        case ready(UIImage)
    }

    /// How many are read at once.
    static let atOnce = 4
    /// How long one that couldn't be read is left.
    static let retryAfter: TimeInterval = 2 * 60

    private static let ready: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static var failures = LiveArtworkFailures()

    private let read: @Sendable (URL) async throws -> Data
    /// Whose artwork this is now. A test can stand in its own.
    private let scope: @MainActor () -> String
    /// How bright what the logos are drawn on is, out of 100: black, or a
    /// guide's tiles.
    private let ground: Int
    private var queue: [String] = []
    private var running: [String: Task<Void, Never>] = [:]
    private var room = CGSize.zero
    private var scale: CGFloat = 1
    /// A logo is ready, or turned out not to be one.
    var onArrival: ((_ address: String) -> Void)?

    init(ground: Int = 0, read: @escaping @Sendable (URL) async throws -> Data = { try await LiveChannelLogos.readThroughCache($0) },
         scope: @escaping @MainActor () -> String = { VividCacheScope.artwork }) {
        self.ground = ground
        self.scope = scope
        self.read = read
    }

    nonisolated static func readThroughCache(_ url: URL) async throws -> Data {
        try await VividImagePipeline.shared.data(for: VividImageRequest(url: url, priority: .low))
    }

    private func key(_ address: String, _ room: CGSize, _ scale: CGFloat) -> String {
        // A logo made ready for a tile isn't the one made ready for black,
        // and one read for another profile isn't this one's.
        "\(scope())|\(Int(room.width * scale))x\(Int(room.height * scale))\(ground > 0 ? "g\(ground)" : "")|\(address)"
    }

    /// What to draw for a logo now. Never reads anything.
    func look(_ address: String?, room: CGSize, scale: CGFloat) -> Look {
        guard let address, !address.isEmpty else { return .none }
        let key = key(address, room, scale)
        if let image = Self.ready.object(forKey: key as NSString) { return .ready(image) }
        return Self.hasFailed(key) ? .none : .waiting
    }

    private static func hasFailed(_ key: String) -> Bool { failures.has(key, lasting: retryAfter) }

    /// Reads these, the first ones first, in place of any asked for before
    /// and not here yet. While the guide moves, `LiveLogoReach` says which.
    func want(_ addresses: [String], room: CGSize, scale: CGFloat) {
        if room != self.room || scale != self.scale { stop() }
        self.room = room
        self.scale = scale
        var seen = Set<String>()
        let wanted = addresses.filter { address in
            guard seen.insert(address).inserted, case .waiting = look(address, room: room, scale: scale) else { return false }
            return true
        }
        let stillWanted = Set(wanted)
        for (address, task) in running where !stillWanted.contains(address) {
            task.cancel()
            running[address] = nil
        }
        queue = wanted.filter { running[$0] == nil }
        startNext()
    }

    /// Nothing more is read. What's ready is kept.
    func stop() {
        queue = []
        for task in running.values { task.cancel() }
        running = [:]
    }

    private func startNext() {
        while running.count < Self.atOnce, !queue.isEmpty {
            let address = queue.removeFirst(), room = room, scale = scale
            running[address] = Task { [weak self] in
                guard let self else { return }
                _ = await image(address, room: room, scale: scale)
                guard !Task.isCancelled else { return }
                running[address] = nil
                onArrival?(address)
                startNext()
            }
        }
    }

    /// One logo, fitted to its room in points, or nil when there's none. For
    /// a larger one than the rows', such as the channel in focus has.
    func image(_ address: String, room: CGSize, scale: CGFloat) async -> UIImage? {
        switch look(address, room: room, scale: scale) {
        case .none: return nil
        case .ready(let image): return image
        case .waiting: break
        }
        let owner = scope()
        let key = key(address, room, scale)
        guard let url = URL(string: address) else {
            Self.failures.note(key, lasting: Self.retryAfter)
            return nil
        }
        let pixels = CGSize(width: room.width * scale, height: room.height * scale)
        let art = await Self.make(url, pixels, ground, read)
        guard !Task.isCancelled else { return nil }
        // Another profile or account took over while it was read: it's
        // nobody's now, and says nothing about what this one may see.
        guard scope() == owner else { return nil }
        guard let art else {
            Self.failures.note(key, lasting: Self.retryAfter)
            return nil
        }
        let image = UIImage(cgImage: art, scale: scale, orientation: .up)
        Self.ready.setObject(image, forKey: key as NSString, cost: art.bytesPerRow * art.height)
        return image
    }

    /// Away from the main actor.
    private nonisolated static func make(_ url: URL, _ room: CGSize, _ ground: Int, _ read: @Sendable (URL) async throws -> Data) async -> CGImage? {
        guard let data = try? await read(url), !Task.isCancelled else { return nil }
        return LiveLogoArt.prepare(data, room: room, ground: ground)
    }

    /// For tests: nothing ready and nothing failed.
    static func forgetAll() {
        ready.removeAllObjects()
        failures = LiveArtworkFailures()
    }

    /// For tests.
    var load: (waiting: Int, reading: Int) { (queue.count, running.count) }
}

/// What couldn't be read a moment ago, so it isn't asked for again at once.
/// It's kept small: a long playlist with no logos to be had would otherwise
/// leave a line here for every channel scrolled past, for as long as the app
/// runs. One that's dropped early is only asked for again sooner.
struct LiveArtworkFailures {
    static let limit = 512
    private var at: [String: Date] = [:]

    var count: Int { at.count }

    /// True while `key` failed less than `lasting` ago.
    mutating func has(_ key: String, now: Date = Date(), lasting: TimeInterval) -> Bool {
        guard let failed = at[key] else { return false }
        if now.timeIntervalSince(failed) < lasting { return true }
        at[key] = nil
        return false
    }

    mutating func note(_ key: String, now: Date = Date(), lasting: TimeInterval) {
        at[key] = now
        guard at.count > Self.limit else { return }
        // Those that have run out go first, then the older half.
        at = at.filter { now.timeIntervalSince($0.value) < lasting }
        guard at.count > Self.limit else { return }
        let middle = at.values.sorted()[at.count / 2]
        at = at.filter { $0.value > middle || $0.key == key }
    }
}

/// Which rows' logos to read while a guide moves: the ones on screen, and a
/// screen or two on in the direction it's going, so a logo is there as its row
/// comes in. Rows that will have gone by before one could arrive are left out.
struct LiveLogoReach {
    /// How often it looks, however many frames go by.
    static let interval: TimeInterval = 0.08
    /// About how long a logo takes to arrive.
    static let lead: Double = 0.2
    static let screensAhead = 2

    /// The rows a fling will come to rest on, when that's known.
    var landing: Range<Int>?
    private var last: (at: TimeInterval, y: CGFloat)?

    /// The rows to read, the most wanted first. Nil when it's too soon to look
    /// again.
    mutating func rows(onScreen: Range<Int>, y: CGFloat, rowHeight: CGFloat, count: Int, at time: TimeInterval) -> [Int]? {
        guard !onScreen.isEmpty, rowHeight > 0 else { return nil }
        let before = last
        if let before, time - before.at < Self.interval { return nil }
        last = (time, y)
        let resting = Array(landing?.clamped(to: 0..<count) ?? 0..<0)
        // A pause this long isn't a speed.
        guard let before, time - before.at < 1, y != before.y else { return resting + onScreen }
        let speed = Double((y - before.y) / rowHeight) / (time - before.at), screen = onScreen.count
        let passed = Int((abs(speed) * Self.lead).rounded(.up))
        guard passed <= screen * Self.screensAhead else { return resting }
        let ahead = screen * (Self.screensAhead + 1)
        if speed > 0 {
            let first = min(count, onScreen.lowerBound + passed)
            return resting + (first..<min(count, first + ahead))
        }
        let end = max(0, onScreen.upperBound - passed)
        return resting + (max(0, end - ahead)..<end).reversed()
    }

    /// The guide has come to rest.
    mutating func stop() {
        landing = nil
        last = nil
    }
}
