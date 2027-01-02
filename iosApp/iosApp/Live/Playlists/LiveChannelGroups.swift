import Foundation

/// A group of channels the viewer has made, as the sidebar lists it. It can
/// have channels from any of their playlists, and Vivid's own.
struct LiveChannelGroup: Identifiable, Hashable, Sendable {
    let id: String
    let name: String

    /// Over a server and profile. Apple TV ends an app whose settings pass
    /// 1 MB, and each channel takes some 300 bytes of them.
    static let limit = 30, channelLimit = 1_000
}

/// How a new group is asked for and made.
enum LiveGroupResult: Equatable, Sendable {
    case done
    /// As many channels in groups as Vivid keeps, or as many groups.
    case tooMany, tooManyGroups
    /// What it was for has gone, or there's nothing in the name.
    case nothing
}

extension LivePlaylistDocument {
    /// A group as this device has it. Its channels are kept as favourites are,
    /// in the order they were added.
    struct Group: Codable, Equatable {
        /// The same on every device.
        let id: String
        var name: String
        var channels: [Favourite] = []
        /// When it was made, which its place goes by until the viewer moves
        /// one.
        var madeAt: Int64?
        var nameEditedAt: Int64?
        /// Channels taken out, by shared ID, and when.
        var removed: [String: Int64]?
    }

    /// In the viewer's order.
    var channelGroups: [Group] {
        get { groups ?? [] }
        set { groups = newValue.isEmpty ? nil : newValue }
    }

    // MARK: Changes made here

    mutating func addGroup(_ id: String, name: String, now: Date) {
        let at = stamp(after: nil, now: now)
        channelGroups.append(Group(id: id, name: name, madeAt: at, nameEditedAt: at))
        if shared?.groupOrderEditedAt != nil { groupOrderEdited(now: now) }
    }

    mutating func renameGroup(_ id: String, to name: String, now: Date) {
        guard let place = channelGroups.firstIndex(where: { $0.id == id }), channelGroups[place].name != name else { return }
        channelGroups[place].nameEditedAt = stamp(after: channelGroups[place].nameEditedAt, now: now)
        channelGroups[place].name = name
    }

    mutating func removeGroup(_ id: String, now: Date) {
        guard let group = channelGroups.first(where: { $0.id == id }) else { return }
        var shared = shared ?? Shared()
        shared.removedGroups = (shared.removedGroups ?? [:]).merging([id: stamp(after: group.nameEditedAt, group.channels.compactMap(\.editedAt).max(), now: now)]) { max($0, $1) }
        self.shared = shared
        channelGroups.removeAll { $0.id == id }
    }

    mutating func groupOrderEdited(now: Date) {
        var shared = shared ?? Shared()
        shared.groupOrderEditedAt = stamp(after: shared.groupOrderEditedAt, now: now)
        self.shared = shared
    }

    mutating func add(_ id: String, _ broadcast: LiveBroadcast?, toGroup groupID: String, now: Date) {
        guard let place = channelGroups.firstIndex(where: { $0.id == groupID }), !channelGroups[place].channels.contains(where: { $0.id == id }) else { return }
        let name = sharedFavourite(id) ?? id, playlist = LiveBroadcast.parts(of: name)?.playlistID
        let at = stamp(after: channelGroups[place].removed?[name], playlist.flatMap { shared?.removed[$0] }, now: now)
        channelGroups[place].channels.append(Favourite(id: id, broadcast: broadcast, addedAt: now, editedAt: at))
        channelGroups[place].removed?[name] = nil
    }

    mutating func remove(_ id: String, fromGroup groupID: String, now: Date) {
        guard let place = channelGroups.firstIndex(where: { $0.id == groupID }),
              let old = channelGroups[place].channels.first(where: { $0.id == id }) else { return }
        let name = sharedFavourite(id) ?? id
        channelGroups[place].removed = (channelGroups[place].removed ?? [:]).merging([name: stamp(after: old.editedAt, now: now)]) { max($0, $1) }
        channelGroups[place].channels.removeAll { $0.id == id }
    }

    // MARK: For the other devices

    /// The groups as the other devices see them. `record` is what they have
    /// now: a channel of the same time is the same one.
    mutating func syncedGroups(with record: SyncedPlaylists?) -> (groups: [String: SyncedPlaylists.Group], order: SyncedPlaylists.Dated<[String]>?) {
        var synced: [String: SyncedPlaylists.Group] = [:]
        for place in channelGroups.indices {
            let group = channelGroups[place], theirs = record?.groups[group.id]
            var mine = SyncedPlaylists.Group(name: .init(value: group.name, at: group.nameEditedAt ?? SyncedPlaylists.undated), madeAt: group.madeAt)
            for (id, at) in group.removed ?? [:] { mine.channels[id] = .init(value: nil, at: at) }
            for channel in group.channels {
                guard let id = sharedFavourite(channel.id) else { continue }
                let at = channel.editedAt ?? SyncedPlaylists.undated
                if let known = theirs?.channels[record?.home(ofFavourite: id) ?? id], known.at == at, known.value != nil {
                    mine.channels[id] = known
                } else {
                    mine.channels[id] = .init(value: .init(name: channel.broadcast?.name, addedAt: channel.addedAt.map(SyncedPlaylists.milliseconds)), at: at)
                }
            }
            synced[group.id] = mine
        }
        for (id, at) in shared?.removedGroups ?? [:] { synced[id] = .init(name: .init(value: nil, at: at)) }
        let order = shared?.groupOrderEditedAt.map { SyncedPlaylists.Dated(value: channelGroups.map(\.id), at: $0) }
        // One made elsewhere can be missing from it here without it being
        // another order.
        if let order, let known = record?.groupOrder, known.at == order.at, Self.isSame(known.value ?? [], order.value ?? []) { return (synced, known) }
        return (synced, order)
    }

    /// Takes the groups there are between the person's devices. `local` are
    /// this device's IDs for the playlists. A channel whose playlist isn't here
    /// yet is still the others'.
    mutating func takeGroups(_ synced: SyncedPlaylists, _ local: [String: String]) {
        let before = Dictionary(channelGroups.map { ($0.id, $0) }) { first, _ in first }
        // Two devices can have made more between them than one may. The newest
        // wait in the record, which keeps them all, until there's room.
        let kept = synced.groupsWithinLimits
        channelGroups = synced.orderedGroups.filter { kept.groups.contains($0.id) }.map { id, name, group in
            let here = before[id], known = Dictionary((here?.channels ?? []).map { ($0.id, $0) }) { first, _ in first }
            let listed = group.channels.compactMap { channel, entry in entry.value.map { (id: channel, channel: $0, at: entry.at) } }
                .filter { !kept.waiting.contains(.init(group: id, channel: $0.id)) }
                .sorted { ($0.channel.addedAt ?? 0, $0.id) < ($1.channel.addedAt ?? 0, $1.id) }
            let removed = group.channels.filter { $0.value.value == nil }.mapValues(\.at)
            return Group(id: id, name: name.value ?? "", channels: listed.compactMap { taken($0.id, $0.channel, at: $0.at, known, local) },
                         madeAt: group.madeAt, nameEditedAt: name.at, removed: removed.isEmpty ? nil : removed)
        }
    }

    /// Dates the groups after anything that would take them away.
    mutating func outliveGroups(_ record: SyncedPlaylists?) {
        shared?.removedGroups = nil
        for place in channelGroups.indices {
            channelGroups[place].removed = nil
            guard let record else { continue }
            let theirs = record.groups[channelGroups[place].id], reset = record.resetAt ?? 0
            let gone = max(theirs?.name?.value == nil ? theirs?.name?.at ?? 0 : 0, reset)
            if gone > 0, channelGroups[place].nameEditedAt ?? SyncedPlaylists.undated <= gone { channelGroups[place].nameEditedAt = gone + 1 }
            for row in channelGroups[place].channels.indices {
                guard let id = sharedFavourite(channelGroups[place].channels[row].id) else { continue }
                let entry = theirs?.channels[record.home(ofFavourite: id)]
                let removed = max(entry?.value == nil ? entry?.at ?? 0 : 0, reset,
                                  LiveBroadcast.parts(of: id).flatMap { record.playlists[record.home(of: $0.playlistID)]?.removedAt } ?? 0)
                if removed > 0, channelGroups[place].channels[row].editedAt ?? SyncedPlaylists.undated <= removed {
                    channelGroups[place].channels[row].editedAt = removed + 1
                }
            }
        }
        if let at = shared?.groupOrderEditedAt, let reset = record?.resetAt, at <= reset { shared?.groupOrderEditedAt = reset + 1 }
    }
}

// MARK: Between the person's devices

extension SyncedPlaylists {
    struct Group: Codable, Equatable, Sendable {
        /// Without a value it was deleted, and lists no channels.
        var name: Dated<String>?
        /// By channel ID, with the playlist's shared ID in it, as favourites.
        var channels: [String: Dated<Favourite>] = [:]
        /// When it was made, whatever has changed in it since.
        var madeAt: Int64?

        private enum CodingKeys: String, CodingKey { case name = "n", channels = "c", madeAt = "m" }

        init(name: Dated<String>? = nil, channels: [String: Dated<Favourite>] = [:], madeAt: Int64? = nil) {
            self.name = name
            self.channels = channels
            self.madeAt = madeAt
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(Dated<String>.self, forKey: .name)
            channels = try values.decodeIfPresent([String: Dated<Favourite>].self, forKey: .channels) ?? [:]
            madeAt = try values.decodeIfPresent(Int64.self, forKey: .madeAt)
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encodeIfPresent(name, forKey: .name)
            if !channels.isEmpty { try values.encode(channels, forKey: .channels) }
            try values.encodeIfPresent(madeAt, forKey: .madeAt)
        }
    }

    /// A channel's place in a group.
    struct Membership: Hashable {
        let group: String, channel: String
    }

    /// The groups and channels a device keeps, the ones made and added first,
    /// so every device keeps the same.
    var groupsWithinLimits: (groups: Set<String>, waiting: Set<Membership>) {
        let here = groups.filter { $0.value.name?.value != nil }.sorted { ($0.value.made, $0.key) < ($1.value.made, $1.key) }.prefix(LiveChannelGroup.limit)
        let channels = here.flatMap { id, group in
            group.channels.compactMap { channel, entry in entry.value.map { (at: $0.addedAt ?? 0, place: Membership(group: id, channel: channel)) } }
        }
        guard channels.count > LiveChannelGroup.channelLimit else { return (Set(here.map(\.key)), []) }
        let waiting = channels.sorted { ($0.at, $0.place.group, $0.place.channel) < ($1.at, $1.place.group, $1.place.channel) }.dropFirst(LiveChannelGroup.channelLimit)
        return (Set(here.map(\.key)), Set(waiting.map(\.place)))
    }

    /// The groups there are, in the viewer's order. One made elsewhere while
    /// that was being changed follows the rest.
    var orderedGroups: [(id: String, name: Dated<String>, group: Group)] {
        var seen = Set<String>()
        let placed = (groupOrder?.value ?? []).filter { groups[$0]?.name?.value != nil && seen.insert($0).inserted }
        let others = groups.filter { $0.value.name?.value != nil && !seen.contains($0.key) }
            .sorted { ($0.value.made, $0.key) < ($1.value.made, $1.key) }.map(\.key)
        return (placed + others).compactMap { id in groups[id].flatMap { group in group.name.map { (id, $0, group) } } }
    }

    static func merged(_ lhs: Group, _ rhs: Group) -> Group {
        Group(name: later(lhs.name, rhs.name), channels: lhs.channels.merging(rhs.channels) { later($0, $1) ?? $0 },
              madeAt: [lhs.madeAt, rhs.madeAt].compactMap { $0 }.min())
    }

    /// Their channels go by the playlists they're in now.
    mutating func moveGroupChannels() {
        for (id, group) in groups {
            var channels: [String: Dated<Favourite>] = [:]
            for (channel, entry) in group.channels {
                let home = home(ofFavourite: channel)
                if home != channel {
                    let removed = LiveBroadcast.parts(of: channel).flatMap { joined[$0.playlistID]?.removedAt } ?? 0
                    guard entry.at > removed else { continue }
                }
                channels[home] = Self.later(channels[home], entry)
            }
            groups[id]?.channels = channels
        }
    }

    /// Without what removals took, as favourites are.
    mutating func dropGroups(oldest: Int64, reset: Int64) {
        for (id, group) in groups {
            guard let name = group.name, name.at > reset, name.value != nil || name.at > oldest else {
                groups[id] = nil
                continue
            }
            // A deleted one is when it went, and what was added to it since on a
            // device that hadn't heard, in case a later change brings it back.
            groups[id]?.channels = name.value == nil ? group.channels.filter { $0.value.value != nil && $0.value.at > name.at } : group.channels.filter { id, channel in
                let playlist = LiveBroadcast.parts(of: id).flatMap { playlists[$0.playlistID] }, removed = playlist?.removedAt ?? 0
                if removed > 0, playlist?.isHere == false { return false }
                return channel.at > max(reset, removed) && (channel.value != nil || channel.at > oldest)
            }
        }
        if let at = groupOrder?.at, at <= reset { groupOrder = nil }
    }
}

private extension SyncedPlaylists.Group {
    /// When it was made, or about when: nothing in it is older.
    var made: Int64 { madeAt ?? min(name?.at ?? .max, channels.values.lazy.compactMap { $0.value?.addedAt }.min() ?? .max) }
}

/// The viewer's groups on a server and profile, in another entry of their own,
/// for the reason `SyncedNames` has one: versions before these keep an entry of
/// another format exactly as it came.
struct SyncedGroups: Equatable, Sendable {
    var groups: [String: SyncedPlaylists.Group] = [:]
    var order: SyncedPlaylists.Dated<[String]>?
}

extension SyncedGroups: Codable {
    private static let format = 4, kind = "groups"

    private enum CodingKeys: String, CodingKey { case format = "v", kind = "k", groups = "g", order = "o" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format, try values.decode(String.self, forKey: .kind) == Self.kind else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's groups")
        }
        groups = try values.decodeIfPresent([String: SyncedPlaylists.Group].self, forKey: .groups) ?? [:]
        order = try values.decodeIfPresent(SyncedPlaylists.Dated<[String]>.self, forKey: .order)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(Self.kind, forKey: .kind)
        if !groups.isEmpty { try values.encode(groups, forKey: .groups) }
        try values.encodeIfPresent(order, forKey: .order)
    }
}

extension SyncedPlaylists {
    mutating func join(_ groups: SyncedGroups) {
        self.groups = groups.groups
        groupOrder = groups.order
    }

    /// Takes them out again, to be written apart. Nil when there are none.
    mutating func splitGroups() -> SyncedGroups? {
        let all = SyncedGroups(groups: groups, order: groups.isEmpty ? nil : groupOrder)
        groups = [:]
        groupOrder = nil
        return all == SyncedGroups() ? nil : all
    }
}
