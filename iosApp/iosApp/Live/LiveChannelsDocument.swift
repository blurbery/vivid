import Foundation

/// A profile's Live channels as they're saved and synced: one document per
/// server and profile, merged channel by channel, so channels added on two
/// devices at once both survive.
struct LiveChannelsDocument: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// Nil once it's removed.
        var channel: LiveChannel?
        /// When the viewer last changed it, in milliseconds since 1970.
        var editedAt: Int64
        /// When its place was last worked out again after its titles changed.
        /// Kept apart, so that can't undo a new name given on another device.
        var movedAt: Int64 = 0
    }

    /// By channel ID, with the removed ones kept so another device's copy
    /// can't bring them back.
    var channels: [String: Entry] = [:]
    var order: [String] = []
    var orderEditedAt: Int64 = 0
    /// When the profile was last removed, in milliseconds since 1970. It
    /// stays with the lists that follow once someone signs in again, so a
    /// device that was away can't bring back what went with the profile.
    var resetAt: Int64?

    /// What a removed profile's list becomes.
    static func cleared(at date: Date) -> Self {
        Self(resetAt: Int64((date.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    /// How long a removal is remembered.
    static let removalLifetime: Int64 = 365 * 24 * 3600 * 1000

    /// The channels in the viewer's order. One another device added while
    /// this order was being changed follows the rest. More than the page
    /// shows are all kept.
    var ordered: [LiveChannel] {
        var seen = Set<String>()
        let placed = order.filter { seen.insert($0).inserted }.compactMap { channels[$0]?.channel }
        let others = channels.filter { !seen.contains($0.key) && $0.value.channel != nil }
            .sorted { ($0.value.editedAt, $0.key) < ($1.value.editedAt, $1.key) }
        return placed + others.compactMap(\.value.channel)
    }

    // MARK: Changes

    /// Later than anything already here, or removed with the profile, so an
    /// edit made on a device whose clock is behind still counts.
    private func stamp(after previous: Int64?, _ now: Date) -> Int64 {
        max(Int64((now.timeIntervalSince1970 * 1000).rounded(.down)), max(previous ?? 0, resetAt ?? 0) + 1)
    }

    mutating func set(_ channel: LiveChannel, now: Date = Date()) {
        let isNew = channels[channel.id]?.channel == nil
        let before = channels[channel.id]
        let isMoved = before?.channel.map { !$0.isInSamePlace(as: channel) } ?? true
        channels[channel.id] = Entry(channel: channel, editedAt: stamp(after: before?.editedAt, now),
                                     movedAt: isMoved ? stamp(after: before?.movedAt, now) : before?.movedAt ?? 0)
        if isNew { setOrder(ordered.map(\.id).filter { $0 != channel.id } + [channel.id], now: now) }
    }

    /// The same channel carrying on from a new place.
    mutating func move(_ channel: LiveChannel, now: Date = Date()) {
        guard let entry = channels[channel.id], entry.channel != nil else { return }
        channels[channel.id] = Entry(channel: channel, editedAt: entry.editedAt, movedAt: stamp(after: entry.movedAt, now))
    }

    mutating func remove(_ id: String, now: Date = Date()) {
        guard let entry = channels[id], entry.channel != nil else { return }
        channels[id] = Entry(channel: nil, editedAt: stamp(after: entry.editedAt, now))
    }

    mutating func setOrder(_ ids: [String], now: Date = Date()) {
        order = ids
        orderEditedAt = stamp(after: orderEditedAt, now)
    }

    // MARK: Merging

    /// Both devices' changes. Each channel follows its later edit, and a
    /// removal wins a tie. The same two documents merge the same way round
    /// or the other, and again and again.
    static func merged(_ lhs: Self, _ rhs: Self, now: Date = Date()) -> Self {
        var result = lhs
        for (id, entry) in rhs.channels {
            result.channels[id] = result.channels[id].map { later($0, entry) } ?? entry
        }
        if (rhs.orderEditedAt, rhs.order.joined(separator: "\n")) > (lhs.orderEditedAt, lhs.order.joined(separator: "\n")) {
            result.order = rhs.order
            result.orderEditedAt = rhs.orderEditedAt
        }
        if let resetAt = [lhs.resetAt, rhs.resetAt].compactMap({ $0 }).max() {
            result.resetAt = resetAt
            result.channels = result.channels.filter { $0.value.editedAt > resetAt }
            if result.orderEditedAt <= resetAt {
                result.order = []
                result.orderEditedAt = 0
            }
        }
        return result.withoutOldRemovals(now: now)
    }

    private static func later(_ lhs: Entry, _ rhs: Entry) -> Entry {
        guard let left = lhs.channel, let right = rhs.channel else {
            if lhs.editedAt != rhs.editedAt { return lhs.editedAt > rhs.editedAt ? lhs : rhs }
            return lhs.channel == nil ? lhs : rhs
        }
        // The same moment on two devices: either will do, as long as both
        // devices choose the same one.
        let isLeft = lhs.editedAt != rhs.editedAt ? lhs.editedAt > rhs.editedAt : sortKey(left) >= sortKey(right)
        var latest = isLeft ? lhs : rhs
        let other = isLeft ? rhs : lhs
        // Its place follows the later move, unless the edit shuffled it anew.
        guard let mine = latest.channel, let theirs = other.channel, mine.hasSameOrder(as: theirs), !mine.isInSamePlace(as: theirs),
              (other.movedAt, sortKey(theirs)) > (latest.movedAt, sortKey(mine)) else {
            if let mine = latest.channel, let theirs = other.channel, mine.isInSamePlace(as: theirs) {
                latest.movedAt = max(latest.movedAt, other.movedAt)
            }
            return latest
        }
        latest.channel?.anchor = theirs.anchor
        latest.channel?.rotation = theirs.rotation
        latest.channel?.positions = theirs.positions
        latest.channel?.handover = theirs.handover
        latest.movedAt = other.movedAt
        return latest
    }

    private static func sortKey(_ channel: LiveChannel) -> String {
        (try? encoder.encode(channel)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func withoutOldRemovals(now: Date) -> Self {
        let oldest = Int64(now.timeIntervalSince1970 * 1000) - Self.removalLifetime
        var result = self
        result.channels = channels.filter { $0.value.channel != nil || $0.value.editedAt > oldest }
        // Its place in the order would still say what it was made from.
        result.order = order.filter { result.channels[$0] != nil }
        return result
    }

    // MARK: Encoding

    /// Unchanged channels encode to the same bytes, so syncing doesn't see a
    /// new value on every save.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    var encoded: Data? { try? Self.encoder.encode(self) }

    static func decoded(_ data: Data) -> Self? { try? JSONDecoder().decode(Self.self, from: data) }
}

extension LiveChannel {
    /// Whether both give their titles in the same order.
    fileprivate func hasSameOrder(as other: LiveChannel) -> Bool {
        seed == other.seed && LiveVariant(self) == LiveVariant(other)
    }

    fileprivate func isInSamePlace(as other: LiveChannel) -> Bool {
        hasSameOrder(as: other) && anchor == other.anchor && rotation == other.rotation && positions == other.positions
            && handover == other.handover
    }
}

/// The channel list's place among the synced preferences.
enum LiveChannelsSync {
    static let prefix = "vivid.liveChannels.v1."

    static func key(server: String, profile: String) -> String { "\(prefix)\(server).\(profile)" }

    /// Whether a vault entry holds a channel list.
    static func matches(_ name: String) -> Bool { name.hasPrefix("defaults|" + prefix) }

    /// How the vault wraps a default's value.
    private struct Envelope: Codable { let value: Data }

    /// Whether stored data is whole. Another version's list may not be one
    /// this can read, but damaged data isn't even JSON.
    static func isWhole(_ data: Data) -> Bool { (try? JSONSerialization.jsonObject(with: data)) != nil }

    static func document(in value: Data?) -> LiveChannelsDocument? {
        value.flatMap { try? PropertyListDecoder().decode(Envelope.self, from: $0) }
            .flatMap { LiveChannelsDocument.decoded($0.value) }
    }

    /// Wrapped as `VividCloudPreferences.encodedDefault` wraps it, or the next
    /// capture would read the same channels as a new value.
    static func value(of document: LiveChannelsDocument) -> Data? {
        document.encoded.flatMap { try? PropertyListSerialization.data(fromPropertyList: ["value": $0], format: .binary, options: 0) }
    }

    /// `latest` is the entry that would win whole. A removed profile's empty
    /// entry, or one this version can't read, still wins or loses that way.
    static func merge(_ latest: VividCloudPreference, _ other: VividCloudPreference, now: Date) -> VividCloudPreference {
        guard latest.value != other.value,
              let left = document(in: latest.value), let right = document(in: other.value) else { return latest }
        let merged = LiveChannelsDocument.merged(left, right, now: now)
        if merged == left { return latest }
        guard let value = value(of: merged) else { return latest }
        return VividCloudPreference(value: value, modifiedAt: latest.modifiedAt, writer: latest.writer)
    }
}
