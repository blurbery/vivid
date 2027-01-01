import Foundation

/// Keeps several pictures from being more than the device can do. It only ever
/// closes a small one, the last one added first, and never the large one.
///
/// Plain values in and out. `LiveMultiview` looks at the pictures every few
/// seconds while there's more than one, and does what this says.
struct LiveMultiviewGuard: Sendable {
    struct Picture: Equatable, Sendable {
        var id: String
        /// Zero until it's known.
        var height = 0
        /// The pictures a second it's shown at, nil until that's known.
        var rate: Double?
        /// Nil until the engine says.
        var isDecodedInSoftware: Bool?
        /// Counts up for as long as its stream is open.
        var dropped: Int?
        /// It has been playing since the last look.
        var isPlaying = true
    }

    enum Trouble: Equatable, Sendable { case software, drops, heat, memory }

    struct Order: Equatable, Sendable {
        var close: String
        var why: Trouble
        /// The device has shown how many it can manage.
        var isLasting: Bool { why != .heat }
    }

    static let glance: TimeInterval = 5
    /// How long one is new for. What goes wrong then is its doing.
    static let trial: TimeInterval = 10
    /// More than this much of the pictures dropped.
    static let tooMany = 0.02
    /// How long the device may be seriously hot before one goes.
    static let hotFor: TimeInterval = 30

    private struct Count: Sendable {
        var at: TimeInterval
        var dropped: Int
    }

    private var counts: [String: Count] = [:]
    /// How many looks in a row one has dropped too many.
    private var bad: [String: Int] = [:]
    private var began: [String: TimeInterval] = [:]
    private var hotSince: TimeInterval?

    /// A picture that's 4K takes the room of more than one: one of them, and
    /// one other at most, whichever is large.
    static func isFourK(width: Int, height: Int) -> Bool { width > 2_600 || height > 1_500 }

    /// Before it has opened there's only its name to go by.
    static func saysFourK(_ name: String) -> Bool {
        let words = name.uppercased().split { !$0.isLetter && !$0.isNumber }
        return words.contains { ["4K", "UHD", "2160P", "8K"].contains($0) }
    }

    /// How many pictures may be on once one of them is 4K.
    static func mostWithFourK(deviceShows most: Int) -> Int { most > 2 ? 2 : 1 }

    /// What was counted before a swap, a reload or a time away says nothing now.
    mutating func startAgain() {
        counts = [:]
        bad = [:]
        hotSince = nil
    }

    /// `pictures` with the large one first, and `newest` the small ones, the
    /// last one added first.
    mutating func look(_ pictures: [Picture], newest: [String], heat: ProcessInfo.ThermalState, at now: TimeInterval) -> Order? {
        let ids = Set(pictures.map(\.id))
        counts = counts.filter { ids.contains($0.key) }
        bad = bad.filter { ids.contains($0.key) }
        began = began.filter { ids.contains($0.key) }
        for picture in pictures where picture.isPlaying && began[picture.id] == nil { began[picture.id] = now }
        let struggling = pictures.filter { isStruggling($0, at: now) }
        guard let last = newest.first else { return nil }
        if heat == .critical { return Order(close: last, why: .heat) }
        if heat == .serious {
            let since = hotSince ?? now
            hotSince = since
            if now - since >= Self.hotFor {
                // The next one has as long again to make a difference.
                hotSince = now
                return Order(close: last, why: .heat)
            }
        } else {
            hotSince = nil
        }
        if let began = began[last], now - began <= Self.trial,
           pictures.contains(where: { $0.id == last && $0.height >= 720 && $0.isDecodedInSoftware == true }) {
            return Order(close: last, why: .software)
        }
        guard !struggling.isEmpty else { return nil }
        let isNew = began[last].map { now - $0 <= Self.trial + Self.glance } ?? false
        guard isNew || struggling.contains(where: { bad[$0.id, default: 0] >= 2 }) else { return nil }
        startAgain()
        return Order(close: last, why: .drops)
    }

    private mutating func isStruggling(_ picture: Picture, at now: TimeInterval) -> Bool {
        guard picture.isPlaying, let dropped = picture.dropped else {
            counts[picture.id] = nil
            return false
        }
        defer { counts[picture.id] = Count(at: now, dropped: dropped) }
        guard let before = counts[picture.id], now > before.at, dropped >= before.dropped else { return false }
        let shown = (picture.rate ?? 50) * (now - before.at)
        let isBad = shown > 0 && Double(dropped - before.dropped) / shown > Self.tooMany
        bad[picture.id] = isBad ? bad[picture.id, default: 0] + 1 : 0
        return isBad
    }
}
