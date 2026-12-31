import Foundation

/// The order a playlist's categories are listed in.
enum LiveGroupSort: String, Codable, CaseIterable, Sendable {
    /// As the playlist has them.
    case playlist
    /// A to Z by the device's own language.
    case name
}

extension LiveBroadcast {
    /// "##### SPORT #####": a heading some playlists put among their
    /// channels. It's listed where it was, but there's nothing to play.
    var isHeading: Bool { XtreamReply.isHeading(name) }
}

/// A playlist's live channels as last read, in the playlist's own order and
/// with its own names. Made away from the main actor, then only handed over.
struct LivePlaylistContents: Sendable {
    let groups: [LivePlaylistGroup]
    let channels: [LiveBroadcast]
    /// Every category's channels, by its ID.
    let byGroup: [String: [LiveBroadcast]]
    /// Channels that can play, which leaves out headings.
    let count: Int
    let readAt: Date
    /// Tells this reading of the list from any other.
    let id = UUID()
    /// Channels the service says it has no guide for, so none is asked for.
    let guideless: Set<Int>
    /// What a guide file calls each channel, for those that have an ID. Nil
    /// for a list saved before these were kept, until it's read again.
    let guideIDs: [Int: String]?
    /// Where each channel is in the whole list, and in its category.
    private let places: [Int: Int]
    private let groupPlaces: [Int: Int]

    func channel(_ streamID: Int) -> LiveBroadcast? { places[streamID].map { channels[$0] } }

    /// Where a channel is in the list, or in a category, without looking
    /// through either.
    func place(of streamID: Int, in groupID: String?) -> Int? {
        guard let place = places[streamID] else { return nil }
        guard let groupID else { return place }
        return channels[place].groupID == groupID ? groupPlaces[streamID] : nil
    }

    /// Whether another reading found the very same list.
    func isSame(as other: LivePlaylistContents) -> Bool {
        groups == other.groups && guideless == other.guideless && guideIDs == other.guideIDs && channels == other.channels
    }

    /// Made the first time someone searches.
    func makeNames() -> LiveNameIndex { LiveNameIndex(channels.map(\.name)) }

    /// `sort` never touches the stored order.
    func groups(by sort: LiveGroupSort) -> [LivePlaylistGroup] {
        guard sort == .name else { return groups }
        return groups.enumerated().sorted { lhs, rhs in
            switch lhs.element.name.localizedStandardCompare(rhs.element.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// What the service sent, for this playlist. A logo's address is left out
    /// when it has the login in it.
    init(groups: [XtreamGroup], channels: [XtreamChannel], playlistID: String, login: LivePlaylistLogin, readAt: Date) {
        var seen = Set<Int>()
        // Listed twice under one ID, a channel is still one stream.
        let channels = channels.filter { seen.insert($0.id).inserted }
        self.init(groups: groups.map { ($0.id, $0.name) }, channels: channels.map { channel in
            let logo = channel.logoURL.flatMap { Self.isSafe($0, login) ? $0 : nil }
            return LiveBroadcast(playlistID: playlistID, streamID: channel.id, name: channel.name, groupID: channel.groupID, logoURL: logo,
                                 catchUpDays: channel.catchUpDays)
        }, guideless: Set(channels.lazy.filter { !$0.hasGuide }.map(\.id)),
           guideIDs: Dictionary(uniqueKeysWithValues: channels.compactMap { channel in channel.guideID.map { (channel.id, $0) } }), readAt: readAt)
    }

    private init(groups: [(id: String, name: String)], channels: [LiveBroadcast], guideless: Set<Int>, guideIDs: [Int: String]?,
                 readAt: Date) {
        var seen = Set<String>()
        let groups = groups.filter { seen.insert($0.id).inserted }
        // One whose category isn't in the list is still in the playlist.
        let channels = channels.map { channel in
            guard let group = channel.groupID, !seen.contains(group) else { return channel }
            var channel = channel
            channel.groupID = nil
            return channel
        }
        var byGroup: [String: [LiveBroadcast]] = [:], counts: [String: Int] = [:], places: [Int: Int] = [:], count = 0
        var groupPlaces: [Int: Int] = [:]
        places.reserveCapacity(channels.count)
        groupPlaces.reserveCapacity(channels.count)
        for (place, channel) in channels.enumerated() {
            places[channel.streamID] = place
            let isPlayable = !channel.isHeading
            if isPlayable { count += 1 }
            guard let group = channel.groupID else { continue }
            groupPlaces[channel.streamID] = byGroup[group]?.count ?? 0
            byGroup[group, default: []].append(channel)
            if isPlayable { counts[group, default: 0] += 1 }
        }
        self.groups = groups.map { LivePlaylistGroup(id: $0.id, name: $0.name, count: counts[$0.id] ?? 0) }
        self.channels = channels
        self.byGroup = byGroup
        self.places = places
        self.groupPlaces = groupPlaces
        self.count = count
        self.guideless = guideless
        self.guideIDs = guideIDs
        self.readAt = readAt
    }

    /// Only web addresses, and none with a user name, or the password as part
    /// of its path or query. Those would put the login in the saved list.
    static func isSafe(_ address: String, _ login: LivePlaylistLogin) -> Bool {
        guard let mark = address.range(of: "://"), ["http", "https"].contains(address[..<mark.lowerBound].lowercased()) else { return false }
        guard address.contains("@") || address.contains(login.password) || address.contains("%") else { return true }
        guard let parts = URLComponents(string: address), parts.user == nil else { return false }
        return !parts.percentEncodedPath.split(separator: "/").contains { ($0.removingPercentEncoding ?? String($0)) == login.password }
            && parts.queryItems?.contains { $0.value == login.password } != true
    }

    // MARK: Saving

    /// The list on disk: names, IDs and logos in columns, which take a third
    /// of the space and time that a record for each channel does.
    struct Saved: Codable, Sendable {
        var readAt: Date
        var groupIDs: [String]
        var groupNames: [String]
        var ids: [Int]
        var names: [String]
        /// Each channel's category, by its place above. -1 for none.
        var groups: [Int]
        var logos: [String]
        var guideless: [Int]
        /// Each channel's guide ID, or "". These two came later, so a list
        /// saved without them still opens.
        var guideIDs: [String]?
        /// Days of catch-up. -1 for none.
        var catchUp: [Int]?
    }

    var saved: Saved {
        let places = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($0.element.id, $0.offset) })
        return Saved(readAt: readAt, groupIDs: groups.map(\.id), groupNames: groups.map(\.name), ids: channels.map(\.streamID),
                     names: channels.map(\.name), groups: channels.map { $0.groupID.flatMap { places[$0] } ?? -1 },
                     logos: channels.map { $0.logoURL ?? "" }, guideless: guideless.sorted(),
                     guideIDs: guideIDs.map { ids in channels.map { ids[$0.streamID] ?? "" } }, catchUp: channels.map { $0.catchUpDays ?? -1 })
    }

    init?(_ saved: Saved, playlistID: String) {
        let count = saved.ids.count
        guard saved.names.count == count, saved.groups.count == count, saved.logos.count == count,
              saved.groupIDs.count == saved.groupNames.count, Set(saved.ids).count == count else { return nil }
        let catchUp = saved.catchUp.flatMap { $0.count == count ? $0 : nil }
        let guideIDs = saved.guideIDs.flatMap { $0.count == count ? $0 : nil }
        let channels = (0..<count).map { place in
            let group = saved.groups[place], logo = saved.logos[place]
            return LiveBroadcast(playlistID: playlistID, streamID: saved.ids[place], name: saved.names[place],
                                 groupID: saved.groupIDs.indices.contains(group) ? saved.groupIDs[group] : nil, logoURL: logo.isEmpty ? nil : logo,
                                 catchUpDays: catchUp.flatMap { $0[place] >= 0 ? $0[place] : nil })
        }
        self.init(groups: Array(zip(saved.groupIDs, saved.groupNames)).map { (id: $0.0, name: $0.1) }, channels: channels,
                  guideless: Set(saved.guideless),
                  guideIDs: guideIDs.map { Dictionary(uniqueKeysWithValues: zip(saved.ids, $0).filter { !$0.1.isEmpty }) }, readAt: saved.readAt)
    }
}

/// Every channel's name, folded for search and laid end to end, so looking
/// through 50,000 takes a few milliseconds.
struct LiveNameIndex: Sendable {
    private let bytes: [UInt8]
    private let ends: [Int]

    init(_ names: [String]) {
        var bytes: [UInt8] = [], ends: [Int] = []
        ends.reserveCapacity(names.count)
        for name in names {
            bytes.append(contentsOf: Self.folded(name).utf8)
            ends.append(bytes.count)
        }
        self.bytes = bytes
        self.ends = ends
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The places of the names with every word in them: those that begin with
    /// what was typed, then those with words that do, then the rest, each in
    /// the list's order. Stops early, with nothing, once its task is cancelled.
    func matches(_ text: String, limit: Int) -> [Int] {
        let words = Self.folded(text).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard let first = words.first else { return [] }
        var ranks: [[Int]] = [[], [], []]
        bytes.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            for (place, end) in ends.enumerated() {
                if place % 4096 == 0, Task.isCancelled {
                    ranks = [[], [], []]
                    return
                }
                let name = UnsafeRawBufferPointer(start: base + start, count: end - start)
                start = end
                var isAll = true, isAtStarts = true
                for word in words {
                    switch Self.find(word, in: name) {
                    case .none: isAll = false
                    case .some(let isAtStart): isAtStarts = isAtStarts && isAtStart
                    }
                    if !isAll { break }
                }
                guard isAll else { continue }
                ranks[name.starts(with: first) ? 0 : isAtStarts ? 1 : 2].append(place)
            }
        }
        return Array(ranks.joined().prefix(limit))
    }

    /// Whether the word is there, and whether any of its places starts a word.
    private static func find(_ word: [UInt8], in name: UnsafeRawBufferPointer) -> Bool? {
        guard let base = name.baseAddress else { return nil }
        var from = 0, isFound = false
        while from < name.count, let hit = memmem(base + from, name.count - from, word, word.count) {
            let place = base.distance(to: UnsafeRawPointer(hit))
            isFound = true
            guard place > 0 else { return true }
            let before = name[place - 1]
            let isInWord = before >= 0x80 || (before >= 0x30 && before <= 0x39) || (before >= 0x61 && before <= 0x7A)
            if !isInWord { return true }
            from = place + 1
        }
        return isFound ? false : nil
    }
}

/// Playlists' saved lists, compressed in Caches, which the system can clear.
/// They hold IDs, names and logos, and never the login.
struct LivePlaylistDiskCache: Sendable {
    /// Nil keeps nothing.
    let folder: URL?

    static let shared = LivePlaylistDiskCache(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("LivePlaylists", isDirectory: true))

    /// In order, so a save under way can't put back what was just removed.
    private static let queue = DispatchQueue(label: "vivid.live.playlists", qos: .userInitiated)

    private func folder(_ scope: LiveScope) -> URL? {
        folder?.appendingPathComponent(String(LiveHash.of("\(scope.server)|\(scope.profile)"), radix: 16), isDirectory: true)
    }

    private func file(_ playlistID: String, _ scope: LiveScope) -> URL? {
        folder(scope)?.appendingPathComponent("channels-v1-" + String(LiveHash.of(playlistID), radix: 16))
    }

    /// Where a whole guide's programmes are kept, in with the lists. Under
    /// the fixture nothing else is, so it goes with the temporary files.
    func guideFile(_ playlistID: String, _ scope: LiveScope, _ kind: LiveGuideKind) -> URL {
        (folder(scope) ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent((kind == .own ? "whole-guide-v1-" : "guide-v2-") + String(LiveHash.of(playlistID), radix: 16))
    }

    func read(_ playlistID: String, _ scope: LiveScope) async -> LivePlaylistContents? {
        guard let file = file(playlistID, scope) else { return nil }
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                let saved = (try? Data(contentsOf: file)).flatMap { try? LiveDiskCache.unpack(LivePlaylistContents.Saved.self, $0) }
                continuation.resume(returning: saved.flatMap { LivePlaylistContents($0, playlistID: playlistID) })
            }
        }
    }

    func write(_ contents: LivePlaylistContents, _ playlistID: String, _ scope: LiveScope) {
        guard let file = file(playlistID, scope) else { return }
        Self.queue.async(qos: .utility) {
            guard let data = try? LiveDiskCache.pack(contents.saved) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    func remove(_ playlistID: String, _ scope: LiveScope) {
        guard let file = file(playlistID, scope) else { return }
        let guides = LiveGuideKind.allCases.map { guideFile(playlistID, scope, $0) }
        Self.queue.async { for file in guides + [file] { try? FileManager.default.removeItem(at: file) } }
    }

    func removeGuide(_ playlistID: String, _ scope: LiveScope, _ kind: LiveGuideKind) {
        try? FileManager.default.removeItem(at: guideFile(playlistID, scope, kind))
    }

    func removeAll(_ scope: LiveScope) {
        guard let folder = folder(scope) else { return }
        Self.queue.async { try? FileManager.default.removeItem(at: folder) }
    }
}
