import Foundation

/// The order a playlist's categories are listed in, as it's saved. A version
/// before the viewer's own order can't open what's saved if there's another
/// word here, so that one is kept beside it: see `LiveSidebarSort`.
enum LiveGroupSort: String, Codable, CaseIterable, Sendable {
    /// As the playlist has them.
    case playlist
    /// A to Z by the device's own language.
    case name
}

/// The orders there are to choose from.
enum LiveSidebarSort: Hashable, Sendable {
    /// As the playlist has them.
    case playlist
    /// A to Z by the device's own language.
    case name
    /// The viewer's own. A category that's new since goes last.
    case custom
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
    /// When a channel's name was first read, for the few that say a time and
    /// no day, where that was before this list.
    private let heldSince: [Int: Date]
    /// The playlist's own categories, without Vivid's for the channels in none.
    var ownGroupCount: Int { groups.last?.id == LivePlaylistGroup.otherID ? groups.count - 1 : groups.count }
    /// Where each channel is in the whole list, and in its category.
    private let places: [Int: Int]
    private let groupPlaces: [Int: Int]

    func channel(_ streamID: Int) -> LiveBroadcast? { places[streamID].map { channels[$0] } }

    /// When the channel was first listed with the name it has.
    func namedAt(_ streamID: Int) -> Date { heldSince[streamID] ?? readAt }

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

    /// `sort` never touches the stored order. `called` is what each goes by.
    func groups(by sort: LiveGroupSort, called: (LivePlaylistGroup) -> String = { $0.name }) -> [LivePlaylistGroup] {
        guard sort == .name else { return groups }
        return groups.enumerated().map { (offset: $0.offset, element: $0.element, name: called($0.element)) }.sorted { lhs, rhs in
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// In the viewer's order, and then the ones that aren't in it.
    func groups(in order: [String]) -> [LivePlaylistGroup] {
        let known = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var seen = Set<String>()
        let placed = order.compactMap { id in known[id].flatMap { seen.insert(id).inserted ? $0 : nil } }
        return placed + groups.filter { !seen.contains($0.id) }
    }

    /// The whole list without some of its categories and channels.
    func shown(withoutGroups groups: Set<String>, streams: Set<Int>) -> LivePlaylistShown {
        var hidden = streams.compactMap { places[$0] }
        for group in groups { hidden += (byGroup[group] ?? []).compactMap { places[$0.streamID] } }
        return LivePlaylistShown(channels, without: hidden)
    }

    /// A category without some of its channels.
    func shown(in groupID: String, withoutStreams streams: Set<Int>) -> LivePlaylistShown {
        LivePlaylistShown(byGroup[groupID] ?? [], without: streams.compactMap { place(of: $0, in: groupID) })
    }

    /// What the service sent, for this playlist. A logo's address is left out
    /// when it has the login in it. `before` is the list this one replaces.
    init(groups: [XtreamGroup], channels: [XtreamChannel], playlistID: String, login: LivePlaylistLogin, readAt: Date, after before: Self? = nil) {
        var seen = Set<Int>()
        // Listed twice under one ID, a channel is still one stream.
        let channels = channels.filter { seen.insert($0.id).inserted }
        let traces = LiveLoginTraces(login)
        self.init(groups: groups.map { ($0.id, $0.name) }, channels: channels.map { channel in
            let logo = channel.logoURL.flatMap { traces.isSafe($0) ? $0 : nil }
            return LiveBroadcast(playlistID: playlistID, streamID: channel.id, name: channel.name, groupID: channel.groupID, logoURL: logo,
                                 catchUpDays: channel.catchUpDays)
        }, guideless: Set(channels.lazy.filter { !$0.hasGuide }.map(\.id)),
           guideIDs: Dictionary(uniqueKeysWithValues: channels.compactMap { channel in channel.guideID.map { (channel.id, $0) } }), readAt: readAt,
           heldSince: before.map { before in
               Dictionary(uniqueKeysWithValues: channels.compactMap { channel in
                   guard LiveEventReader.mayHaveNoDay(channel.name), before.channel(channel.id)?.name == channel.name else { return nil }
                   return (channel.id, before.namedAt(channel.id))
               })
           } ?? [:])
    }

    private init(groups: [(id: String, name: String)], channels: [LiveBroadcast], guideless: Set<Int>, guideIDs: [Int: String]?,
                 readAt: Date, heldSince: [Int: Date]) {
        var seen = Set<String>()
        var groups = groups.filter { seen.insert($0.id).inserted && $0.id != LivePlaylistGroup.otherID }
        // One whose category isn't in the list, or that has none, is still in
        // the playlist. Those come last, under a category of Vivid's own.
        seen.remove(LivePlaylistGroup.otherID)
        func isLoose(_ channel: LiveBroadcast) -> Bool { channel.groupID.map { !seen.contains($0) } ?? true }
        let hasOther = channels.contains { isLoose($0) && !$0.isHeading }
        let channels = channels.map { channel in
            guard isLoose(channel) else { return channel }
            var channel = channel
            channel.groupID = hasOther ? LivePlaylistGroup.otherID : nil
            return channel
        }
        if hasOther { groups.append((id: LivePlaylistGroup.otherID, name: LivePlaylistGroup.otherName)) }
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
        self.heldSince = heldSince
    }

    /// Only web addresses, and none with any of the login in it: see
    /// `LiveLoginTraces`. Those would put the login in the saved list.
    static func isSafe(_ address: String, _ login: LivePlaylistLogin) -> Bool { LiveLoginTraces(login).isSafe(address) }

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
        /// `heldSince`, by the channel's ID.
        var heldSince: [Int: Date]?
    }

    /// Without Vivid's own category, which is worked out again as it's opened.
    var saved: Saved {
        let groups = groups.filter { $0.id != LivePlaylistGroup.otherID }
        let places = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($0.element.id, $0.offset) })
        return Saved(readAt: readAt, groupIDs: groups.map(\.id), groupNames: groups.map(\.name), ids: channels.map(\.streamID),
                     names: channels.map(\.name), groups: channels.map { $0.groupID.flatMap { places[$0] } ?? -1 },
                     logos: channels.map { $0.logoURL ?? "" }, guideless: guideless.sorted(),
                     guideIDs: guideIDs.map { ids in channels.map { ids[$0.streamID] ?? "" } }, catchUp: channels.map { $0.catchUpDays ?? -1 },
                     heldSince: heldSince.isEmpty ? nil : heldSince)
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
                  guideIDs: guideIDs.map { Dictionary(uniqueKeysWithValues: zip(saved.ids, $0).filter { !$0.1.isEmpty }) }, readAt: saved.readAt,
                  heldSince: saved.heldSince ?? [:])
    }
}

/// A list with some of its channels left out, and where the others are now.
struct LivePlaylistShown: Sendable {
    let channels: [LiveBroadcast]
    /// Each row of the whole list: its row here, or -1. Together with the
    /// list's own lookup that's all it takes to find a channel.
    private let rows: [Int32]

    /// `hidden` are rows of the list.
    fileprivate init(_ list: [LiveBroadcast], without hidden: [Int]) {
        var rows = [Int32](repeating: 0, count: list.count), channels: [LiveBroadcast] = []
        for row in hidden { rows[row] = -1 }
        channels.reserveCapacity(list.count)
        for (row, channel) in list.enumerated() where rows[row] == 0 {
            rows[row] = Int32(channels.count)
            channels.append(channel)
        }
        self.channels = channels
        self.rows = rows
    }

    /// Nil for one that's hidden.
    func place(ofRow row: Int) -> Int? { rows.indices.contains(row) && rows[row] >= 0 ? Int(rows[row]) : nil }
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

    /// The places of the names with every word in them, best first.
    func matches(_ text: String, limit: Int) -> [Int] { Array(ranks(of: text).joined().prefix(limit)) }

    /// The same apart: those that begin with what was typed, then those with
    /// words that do, then the rest, each in the list's order. Stops early,
    /// with nothing, once its task is cancelled.
    func ranks(of text: String) -> [[Int]] {
        let words = Self.folded(text).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard let first = words.first else { return [[], [], []] }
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
        return ranks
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

    private static func listName(_ playlistID: String) -> String { "channels-v1-" + String(LiveHash.of(playlistID), radix: 16) }

    /// Each account a playlist has been for has a file of its own, so one's
    /// list is never taken for another's, whatever became of the other file.
    private func file(_ playlistID: String, _ account: String, _ scope: LiveScope) -> URL? {
        folder(scope)?.appendingPathComponent(Self.listName(playlistID) + "-" + String(LiveHash.of(account), radix: 16))
    }

    /// Every list there is for a playlist.
    private static func lists(_ playlistID: String, in folder: URL) -> [URL] {
        let name = listName(playlistID), files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix(name + "-") }
    }

    /// Where a whole guide's programmes are kept, in with the lists. Under
    /// the fixture nothing else is, so it goes with the temporary files.
    func guideFile(_ playlistID: String, _ scope: LiveScope, _ kind: LiveGuideKind) -> URL {
        (folder(scope) ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent((kind == .own ? "whole-guide-v1-" : "guide-v2-") + String(LiveHash.of(playlistID), radix: 16))
    }

    func read(_ playlistID: String, account: String, _ scope: LiveScope) async -> LivePlaylistContents? {
        guard let file = file(playlistID, account, scope) else { return nil }
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                let saved = (try? Data(contentsOf: file)).flatMap { try? LiveDiskCache.unpack(LivePlaylistContents.Saved.self, $0) }
                continuation.resume(returning: saved.flatMap { LivePlaylistContents($0, playlistID: playlistID) })
            }
        }
    }

    func write(_ contents: LivePlaylistContents, _ playlistID: String, account: String, _ scope: LiveScope) {
        guard let file = file(playlistID, account, scope) else { return }
        Self.queue.async(qos: .utility) {
            guard let data = try? LiveDiskCache.pack(contents.saved) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    func remove(_ playlistID: String, _ scope: LiveScope) {
        guard let folder = folder(scope) else { return }
        let guides = LiveGuideKind.allCases.map { guideFile(playlistID, scope, $0) }
        Self.queue.async { for file in guides + Self.lists(playlistID, in: folder) { try? FileManager.default.removeItem(at: file) } }
    }

    /// The lists alone, of every account it has been for.
    func removeLists(_ playlistID: String, _ scope: LiveScope) {
        guard let folder = folder(scope) else { return }
        Self.queue.async { for file in Self.lists(playlistID, in: folder) { try? FileManager.default.removeItem(at: file) } }
    }

    func removeGuide(_ playlistID: String, _ scope: LiveScope, _ kind: LiveGuideKind) {
        try? FileManager.default.removeItem(at: guideFile(playlistID, scope, kind))
    }

    func removeAll(_ scope: LiveScope) {
        guard let folder = folder(scope) else { return }
        Self.queue.async { try? FileManager.default.removeItem(at: folder) }
    }
}


/// Finds a playlist's username or password in an address that would be kept,
/// such as a channel's logo. Made once for a list, as there can be tens of
/// thousands of addresses to look at.
///
/// A username or password that could be nothing else (eight characters or
/// more, or five with something other than letters in it) is looked for
/// anywhere after the host, whatever its case, and so are its hex and base64
/// forms. A shorter or plainer one ("sport") is in the names of ordinary
/// logos too, so it only counts where a login would be: a whole part of the
/// path, a file's name without its ending, a query's name or value, or a
/// piece of one of those between ":" and the like. A username of four
/// characters or fewer ("tv") is the name of a folder too often to count as
/// a part of the path by itself. Everything is looked at as written and with
/// its percent-encoding undone, up to three times over. The host is never
/// looked at: a service's own name is often in both.
struct LiveLoginTraces: Sendable {
    private struct Word: Sendable {
        let exact: [UInt8]
        let folded: [UInt8]
        let isDistinct: Bool
        /// False for a short username.
        let countsAlone: Bool
    }

    private let words: [Word]
    /// The distinct ones in hex, lowercased.
    private let hex: [[UInt8]]
    /// And in base64, wherever in a longer text they began.
    private let base64: [[UInt8]]
    private let hasSpace: Bool

    init(_ login: LivePlaylistLogin) {
        words = [(login.username, false), (login.password, true)].filter { !$0.0.isEmpty }.map { text, isPassword in
            let isDistinct = text.count >= 8 || (text.count >= 5 && !text.allSatisfy(\.isLetter))
            return Word(exact: Array(text.utf8), folded: Self.folded(Array(text.utf8)), isDistinct: isDistinct,
                        countsAlone: isPassword || text.count >= 5)
        }
        let distinct = words.filter(\.isDistinct).map(\.exact)
        hex = distinct.map { $0.flatMap { Array(String($0 >> 4, radix: 16).utf8) + Array(String($0 & 15, radix: 16).utf8) } }
        base64 = distinct.flatMap(Self.base64)
        hasSpace = words.contains { $0.exact.contains(UInt8(ascii: " ")) }
    }

    func isSafe(_ address: String) -> Bool {
        let all = Array(address.utf8), colon = UInt8(ascii: ":"), slash = UInt8(ascii: "/")
        guard let mark = all.firstIndex(of: colon), all[mark...].starts(with: [colon, slash, slash]),
              ["http", "https"].contains(String(decoding: all[..<mark], as: UTF8.self).lowercased()) else { return false }
        let host = all[(mark + 3)...]
        let end = host.firstIndex { $0 == slash || $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") } ?? all.count
        // A user name, with or without a password.
        guard !host[..<end].contains(UInt8(ascii: "@")) else { return false }
        let rest = Array(all[end...])
        // Nearly every address stops here.
        let isEncoded = rest.contains(UInt8(ascii: "%")) || (hasSpace && rest.contains(UInt8(ascii: "+")))
        if !isEncoded {
            let low = Self.folded(rest)
            guard words.contains(where: { Self.has(low, $0.folded) }) || hex.contains(where: { Self.has(low, $0) })
                || base64.contains(where: { Self.has(rest, $0) }) else { return true }
        }
        for text in forms(rest) {
            let low = Self.folded(text)
            if words.contains(where: { $0.isDistinct && Self.has(low, $0.folded) }) || hex.contains(where: { Self.has(low, $0) })
                || base64.contains(where: { Self.has(text, $0) }) { return false }
        }
        let plain = words.filter { !$0.isDistinct }
        guard !plain.isEmpty else { return true }
        return !Self.parts(rest).contains { part in forms(part.text).contains { Self.holds($0, plain, isPath: part.isPath) } }
    }

    /// As written, then with its percent-encoding undone, and undone again
    /// where it was encoded more than once.
    private func forms(_ bytes: [UInt8]) -> [[UInt8]] {
        var forms = [bytes]
        for _ in 0..<3 {
            guard let last = forms.last, last.contains(UInt8(ascii: "%")) else { break }
            let next = Self.unescaped(last)
            if next == last { break }
            forms.append(next)
        }
        // A space can be written as "+".
        if hasSpace { forms += forms.filter { $0.contains(UInt8(ascii: "+")) }.map { $0.map { $0 == UInt8(ascii: "+") ? UInt8(ascii: " ") : $0 } } }
        return forms
    }

    /// The parts of the path, the query's names and values, and what's after
    /// "#", as they're written.
    private static func parts(_ rest: [UInt8]) -> [(text: [UInt8], isPath: Bool)] {
        func cut(_ bytes: ArraySlice<UInt8>, at mark: Character) -> (ArraySlice<UInt8>, ArraySlice<UInt8>?) {
            guard let place = bytes.firstIndex(of: mark.asciiValue ?? 0) else { return (bytes, nil) }
            return (bytes[..<place], bytes[(place + 1)...])
        }
        let (address, fragment) = cut(rest[...], at: "#"), (path, query) = cut(address, at: "?")
        var parts = path.split(separator: UInt8(ascii: "/")).map { (text: Array($0), isPath: true) }
        for field in (query ?? []).split(separator: UInt8(ascii: "&")) {
            let (name, value) = cut(field, at: "=")
            parts.append((Array(name), false))
            if let value { parts.append((Array(value), false)) }
        }
        if let fragment { parts.append((Array(fragment), false)) }
        return parts
    }

    /// Whether one of `words` is all of this, or all of a piece of it, give
    /// or take a file's ending.
    private static func holds(_ text: [UInt8], _ words: [Word], isPath: Bool) -> Bool {
        let marks = Array("/?&=#:,;|@".utf8)
        let pieces = text.split { marks.contains($0) }
        // A part of the path with nothing else in it.
        let isAlone = isPath && pieces.count == 1 && pieces[0].count == text.count
        return ([text[...]] + pieces).contains { piece in
            words.contains { word in
                (word.countsAlone || !isAlone) && piece.starts(with: word.exact)
                    && (piece.count == word.exact.count || piece[piece.startIndex + word.exact.count] == UInt8(ascii: "."))
            }
        }
    }

    /// Lenient: a "%" that isn't followed by two hex digits stays as it is.
    private static func unescaped(_ bytes: [UInt8]) -> [UInt8] {
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
            default: nil
            }
        }
        var plain: [UInt8] = [], at = 0
        plain.reserveCapacity(bytes.count)
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "%"), at + 2 < bytes.count, let high = digit(bytes[at + 1]), let low = digit(bytes[at + 2]) {
                plain.append(high << 4 | low)
                at += 3
            } else {
                plain.append(bytes[at])
                at += 1
            }
        }
        return plain
    }

    /// Its base64 wherever in a longer text it began, in both alphabets,
    /// without the characters that depend on what came before or after it.
    private static func base64(_ word: [UInt8]) -> [[UInt8]] {
        (0..<3).flatMap { before -> [[UInt8]] in
            let text = Array(Data(Array(repeating: 0, count: before) + word).base64EncodedString().utf8.prefix { $0 != UInt8(ascii: "=") })
            let core = Array(text.dropFirst([0, 2, 3][before]).dropLast((before + word.count) % 3 == 0 ? 0 : 1))
            guard core.count >= 8 else { return [] }
            let other = core.map { $0 == UInt8(ascii: "+") ? UInt8(ascii: "-") : $0 == UInt8(ascii: "/") ? UInt8(ascii: "_") : $0 }
            return other == core ? [core] : [core, other]
        }
    }

    private static func folded(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") ? $0 + 32 : $0 }
    }

    private static func has(_ text: [UInt8], _ word: [UInt8]) -> Bool {
        guard !word.isEmpty, text.count >= word.count else { return false }
        return text.withUnsafeBytes { text in word.withUnsafeBytes { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil } }
    }
}
