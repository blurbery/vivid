import Foundation

/// Something with a start and an end, in seconds since 1970.
protocol LiveTimed {
    var start: Int { get }
    /// 0 when the guide leaves it out.
    var end: Int { get set }
}

extension XtreamListing: LiveTimed {}

/// How a guide's channels and a playlist's are compared: by ID without case,
/// and by name without case, accents or spaces. Only a number is kept for
/// each, so a guide's whole channel list costs next to nothing.
enum LiveGuideKey {
    static func id(_ text: String) -> UInt64 { LiveHash.of(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }

    /// Nil for one that says nothing: guides list a channel's number among
    /// its names.
    static func name(_ text: String) -> UInt64? {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
        return folded.isEmpty || folded.allSatisfy(\.isNumber) ? nil : LiveHash.of(folded)
    }
}

/// A playlist's channels as a guide is matched to them.
struct LiveGuideMatcher: Sendable {
    fileprivate struct Channel: Sendable {
        let stream: Int
        let id: UInt64?
        let name: UInt64?
    }

    fileprivate let channels: [Channel]
    private let ids: Set<UInt64>
    private let names: Set<UInt64>
    var channelCount: Int { channels.count }

    init(_ contents: LivePlaylistContents) {
        channels = contents.channels.lazy.filter { !$0.isHeading }.map { channel in
            Channel(stream: channel.streamID, id: contents.guideIDs?[channel.streamID].map(LiveGuideKey.id), name: LiveGuideKey.name(channel.name))
        }
        ids = Set(channels.compactMap(\.id))
        names = Set(channels.compactMap(\.name))
    }

    func wants(id: UInt64) -> Bool { ids.contains(id) }
    func wants(names keys: [UInt64]) -> Bool { keys.contains(where: names.contains) }
}

/// Which of a guide's channels each of a playlist's is.
struct LiveGuideMap: Sendable {
    /// The guide's channel, by the playlist's stream ID.
    fileprivate(set) var slots: [Int: Int] = [:]
    /// The playlist now has a channel this guide knows, but whose programmes
    /// weren't kept when it was read. Only the whole guide has them.
    fileprivate(set) var needsReading = false
}

/// A guide's programmes for one playlist, on disk and never in memory.
///
/// It has every channel's titles and times laid out to be read in place, so a
/// row can be filled the moment it appears, with no more work than making its
/// words. The file is mapped, so what's looked at costs no memory the system
/// can't take straight back. The descriptions are packed apart, with the whole
/// of what was kept, for a row that has come to rest.
///
/// Which of its channels a playlist's is isn't in it, but worked out for a
/// list (`map(_:)`), so a new list gets the guide that's here at once.
final class LiveGuideFile: @unchecked Sendable {
    /// How far ahead titles can be read in place: everything that's kept, as
    /// Search looks through all of it.
    static let hoursInPlace = LiveGuideReader.hoursAhead

    fileprivate enum Slot {
        /// In the guide with nothing on, and in it but not read.
        static let empty = 0xFFFF_FFFE, unread = 0xFFFF_FFFF
    }

    fileprivate struct Layout {
        var pieces = 0, channels = 0, channelCount = 0, ids = 0, idCount = 0, names = 0, nameCount = 0
        var brief = 0, briefCount = 0, titles = 0, titleBytes = 0, programmes = 0, isPartial = 0

        static var paths: [WritableKeyPath<Layout, Int>] {
            [\.pieces, \.channels, \.channelCount, \.ids, \.idCount, \.names, \.nameCount, \.brief, \.briefCount, \.titles, \.titleBytes,
             \.programmes, \.isPartial]
        }
        static let mark: UInt64 = 0x3276_7464_6976_6976
        static var size: Int { (paths.count + 1) * 8 }
    }

    private let base: UnsafeRawPointer
    private let length: Int
    private let layout: Layout

    var channelCount: Int { layout.channelCount }
    /// Programmes kept in all.
    var programmeCount: Int { layout.programmes }
    var isPartial: Bool { layout.isPartial & 1 != 0 }
    /// The guide went on past what was kept of it, so reading it again later
    /// gives more, whether or not it has changed.
    var hasMore: Bool { layout.isPartial & 2 != 0 }

    /// Nil when there's none, or it isn't whole. A newer guide can take its
    /// place on disk while this one is still being read.
    init?(_ url: URL) {
        let file = Darwin.open(url.path, O_RDONLY)
        guard file >= 0 else { return nil }
        defer { close(file) }
        let end = Int(lseek(file, 0, SEEK_END)), size = Layout.size
        guard end >= size, let map = mmap(nil, end, PROT_READ, MAP_PRIVATE, file, 0), map != MAP_FAILED else { return nil }
        let base = UnsafeRawPointer(map)
        var layout = Layout()
        func word(_ place: Int) -> Int { Int(truncatingIfNeeded: base.loadUnaligned(fromByteOffset: end - size + place * 8, as: UInt64.self)) }
        for (place, path) in Layout.paths.enumerated() { layout[keyPath: path] = word(place) }
        // Each a place, how many are there and how long one is. A damaged
        // file can say anything, so nothing is multiplied or added until
        // it's known to fit.
        let sections = [
            (layout.pieces, 0, 1), (layout.channels, layout.channelCount, 32), (layout.ids, layout.idCount, 16),
            (layout.names, layout.nameCount, 16), (layout.brief, layout.briefCount, 12), (layout.titles, layout.titleBytes, 1)
        ]
        let room = end - size
        guard word(Layout.paths.count) == Int(Layout.mark),
              sections.allSatisfy({ place, count, length in place >= 0 && place <= room && count >= 0 && count <= (room - place) / length }) else {
            munmap(map, end)
            return nil
        }
        self.base = base
        self.length = end
        self.layout = layout
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), length) }

    /// Has the system bring the titles in from the disk ahead of a scroll.
    func warm() {
        let page = Int(getpagesize()), start = layout.channels / page * page
        madvise(UnsafeMutableRawPointer(mutating: base + start), length - start, MADV_WILLNEED)
    }

    private func short(_ place: Int) -> Int {
        guard place >= 0, place + 4 <= length else { return 0 }
        return Int(base.loadUnaligned(fromByteOffset: place, as: UInt32.self))
    }

    private func long(_ place: Int) -> UInt64 {
        guard place >= 0, place + 8 <= length else { return 0 }
        return base.loadUnaligned(fromByteOffset: place, as: UInt64.self)
    }

    // MARK: Channels

    private struct Channel {
        let id: UInt64
        let firstPiece: Int, pieceCount: Int, firstBrief: Int, briefCount: Int
        let until: Int
    }

    private func channel(_ slot: Int) -> Channel? {
        guard slot >= 0, slot < layout.channelCount else { return nil }
        let place = layout.channels + slot * 32
        let channel = Channel(id: long(place), firstPiece: short(place + 8), pieceCount: short(place + 12), firstBrief: short(place + 16),
                              briefCount: short(place + 20), until: Int(truncatingIfNeeded: long(place + 24)))
        return channel.firstBrief + channel.briefCount <= layout.briefCount ? channel : nil
    }

    /// When the last thing known on a channel ends.
    func until(_ slot: Int) -> Int { channel(slot)?.until ?? 0 }

    /// The entries with this key in a list sorted by key.
    private func owners(of key: UInt64, _ section: Int, _ count: Int) -> [Int] {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if long(section + middle * 16) < key { low = middle + 1 } else { high = middle }
        }
        var owners: [Int] = []
        while low < count, long(section + low * 16) == key {
            owners.append(short(section + low * 16 + 8))
            low += 1
        }
        return owners
    }

    /// The guide's channel for each of the playlist's. Its own ID comes first,
    /// if the guide has anything for it. Two guide channels with one name
    /// could be two countries' channels, so neither is taken.
    func map(_ matcher: LiveGuideMatcher) -> LiveGuideMap {
        var map = LiveGuideMap()
        map.slots.reserveCapacity(matcher.channels.count)
        for channel in matcher.channels {
            if let id = channel.id, let owner = owners(of: id, layout.ids, layout.idCount).first {
                if owner == Slot.unread { map.needsReading = true }
                if owner < layout.channelCount {
                    map.slots[channel.stream] = owner
                    continue
                }
            }
            guard let name = channel.name else { continue }
            let named = Set(owners(of: name, layout.names, layout.nameCount))
            if named.contains(Slot.unread) {
                map.needsReading = true
                continue
            }
            let known = named.filter { $0 < layout.channelCount }
            if known.count == 1, let slot = known.first { map.slots[channel.stream] = slot }
        }
        return map
    }

    // MARK: Programmes

    /// What's on a channel, without the descriptions, read where it lies. It
    /// takes a few millionths of a second, so it's done as a row is made.
    func brief(_ slot: Int, from moment: Int) -> [XtreamListing] {
        guard let channel = channel(slot) else { return [] }
        let first = layout.brief + channel.firstBrief * 12
        var low = 0, high = channel.briefCount
        while low < high {
            let middle = (low + high) / 2
            if short(first + middle * 12 + 4) > moment { high = middle } else { low = middle + 1 }
        }
        return (low..<channel.briefCount).map { place in
            let entry = first + place * 12
            return XtreamListing(start: short(entry), end: short(entry + 4), title: title(short(entry + 8)), overview: nil)
        }
    }

    private func title(_ place: Int) -> String {
        guard place + 2 <= layout.titleBytes else { return "" }
        let start = layout.titles + place, size = Int(base.loadUnaligned(fromByteOffset: start, as: UInt16.self))
        guard place + 2 + size <= layout.titleBytes else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: base + start + 2, count: size), as: UTF8.self)
    }

    /// Everything kept of a channel, with its descriptions.
    func listings(_ slot: Int) -> [XtreamListing] {
        let bytes = records(slot)
        return bytes.withUnsafeBytes { bytes in
            LiveGuideRecord.tidied(bytes).map { record in
                let overview = record.overview(bytes)
                return XtreamListing(start: record.start, end: record.end, title: record.title(bytes), overview: overview.isEmpty ? nil : overview)
            }
        }
    }

    private func packed(_ slot: Int) -> [UnsafeRawBufferPointer] {
        // The list of pieces ends where the channels begin. A damaged file
        // can say anything of a channel's pieces and of where each one is, so
        // nothing is added to anything until it's known to fit.
        let pieces = max(0, layout.channels - layout.pieces) / 16
        guard let channel = channel(slot), channel.firstPiece <= pieces, channel.pieceCount <= pieces - channel.firstPiece else { return [] }
        return (channel.firstPiece..<(channel.firstPiece + channel.pieceCount)).compactMap { piece in
            let offset = Int(truncatingIfNeeded: long(layout.pieces + piece * 16)), size = Int(truncatingIfNeeded: long(layout.pieces + piece * 16 + 8))
            guard offset >= 0, size > 0, offset <= layout.pieces, size <= layout.pieces - offset else { return nil }
            return UnsafeRawBufferPointer(start: base + offset, count: size)
        }
    }

    private func records(_ slot: Int) -> [UInt8] {
        packed(slot).reduce(into: [UInt8]()) { all, piece in all += LiveGuideRecord.unpacked(piece) }
    }

    // MARK: Searching

    /// Every title in the guide, folded for search, and where each is. A title
    /// is kept once however often it's on, so there are far fewer of them than
    /// programmes.
    struct Titles: Sendable {
        fileprivate let index: LiveNameIndex
        fileprivate let places: [Int]
    }

    /// A programme a search found. Its title is read only for the ones shown.
    struct Found: Sendable {
        let start: Int, end: Int
        fileprivate let title: Int
        /// 0 for the best.
        let rank: Int
    }

    func titles() -> Titles {
        var names: [String] = [], places: [Int] = [], place = 0
        while place + 2 <= layout.titleBytes {
            if places.count % 1024 == 0, Task.isCancelled { break }
            let size = Int(base.loadUnaligned(fromByteOffset: layout.titles + place, as: UInt16.self))
            guard place + 2 + size <= layout.titleBytes else { break }
            names.append(title(place))
            places.append(place)
            place += 2 + size
        }
        return Titles(index: LiveNameIndex(names), places: places)
    }

    /// How good each title is, by its place: 0 for one that wasn't found. Nil
    /// when none was.
    func marks(for text: String, in titles: Titles) -> [UInt8]? {
        let ranks = titles.index.ranks(of: text)
        guard ranks.contains(where: { !$0.isEmpty }) else { return nil }
        var marks = [UInt8](repeating: 0, count: layout.titleBytes)
        for (rank, rows) in ranks.enumerated() {
            for row in rows where titles.places.indices.contains(row) { marks[titles.places[row]] = UInt8(rank + 1) }
        }
        return marks
    }

    /// What's on a channel from a moment on, of what was marked.
    func found(_ slot: Int, _ marks: [UInt8], from moment: Int, _ body: (Found) -> Void) {
        guard let channel = channel(slot) else { return }
        let first = layout.brief + channel.firstBrief * 12
        for place in 0..<channel.briefCount {
            let entry = first + place * 12, title = short(entry + 8), end = short(entry + 4)
            guard end > moment, marks.indices.contains(title), marks[title] > 0 else { continue }
            body(Found(start: short(entry), end: end, title: title, rank: Int(marks[title]) - 1))
        }
    }

    func title(of found: Found) -> String { title(found.title) }

    /// When something's on, by itself.
    struct Time: LiveTimed {
        let start: Int
        var end: Int
    }

    /// When a channel has anything on between two moments, without the titles.
    func times(_ slot: Int, from start: Int, to end: Int) -> [Time] {
        guard let channel = channel(slot) else { return [] }
        let first = layout.brief + channel.firstBrief * 12
        var low = 0, high = channel.briefCount
        while low < high {
            let middle = (low + high) / 2
            if short(first + middle * 12 + 4) > start { high = middle } else { low = middle + 1 }
        }
        var times: [Time] = []
        while low < channel.briefCount {
            let time = Time(start: short(first + low * 12), end: short(first + low * 12 + 4))
            guard time.start < end else { break }
            times.append(time)
            low += 1
        }
        return times
    }

    // MARK: Writing

    /// Writes a guide as it's found. A channel's programmes wait in memory
    /// until there are a few megabytes in all, whatever order they come in.
    final class Writer {
        private struct Kept {
            let id: UInt64
            var pieces: [(offset: Int, size: Int)] = []
            var waiting: [UInt8] = []
        }

        private let file: FileHandle
        private var kept: [Kept] = []
        private var slots: [UInt64: Int] = [:]
        private var ids: [UInt64: Int] = [:]
        private var names: [(key: UInt64, id: UInt64)] = []
        private var size = 0
        private var offset = 0
        private var buffer: [UInt8] = []
        private(set) var programmes = 0
        private static let most = 6 * 1024 * 1024

        init(_ url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw LiveExternalGuideProblem.notSaved }
            file = try FileHandle(forUpdating: url)
        }

        deinit { try? file.close() }

        /// A channel that's in the guide, whether or not it's wanted.
        func note(_ id: UInt64, names keys: [UInt64], isWanted: Bool) {
            if isWanted { ids[id] = Slot.empty } else if ids[id] == nil { ids[id] = Slot.unread }
            for key in keys { names.append((key, id)) }
        }

        func add(_ programme: XMLTVScanner.Programme, to id: UInt64) throws {
            let slot = slots[id] ?? kept.count
            if slot == kept.count {
                kept.append(Kept(id: id))
                slots[id] = slot
            }
            let before = kept[slot].waiting.count
            LiveGuideRecord.append(programme, to: &kept[slot].waiting)
            programmes += 1
            size += kept[slot].waiting.count - before
            if size > Self.most { try flush() }
        }

        private func flush() throws {
            for slot in kept.indices where !kept[slot].waiting.isEmpty {
                try autoreleasepool {
                    let packed = try (Data(kept[slot].waiting) as NSData).compressed(using: .lzfse) as Data
                    kept[slot].pieces.append((offset, packed.count))
                    try write(packed)
                }
                kept[slot].waiting = []
            }
            size = 0
            try send()
        }

        private func write<Bytes: Sequence<UInt8>>(_ bytes: Bytes) throws {
            let before = buffer.count
            buffer.append(contentsOf: bytes)
            offset += buffer.count - before
            if buffer.count > 512 * 1024 { try send() }
        }

        private func write(_ number: Int, _ bytes: Int) throws { try write(UInt64(truncatingIfNeeded: number), bytes) }

        private func write(_ number: UInt64, _ bytes: Int) throws {
            for place in 0..<bytes { buffer.append(UInt8(truncatingIfNeeded: number >> UInt64(8 * place))) }
            offset += bytes
            if buffer.count > 512 * 1024 { try send() }
        }

        private func send() throws {
            guard !buffer.isEmpty else { return }
            try file.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        /// What an older guide from the same place has for the channels this
        /// one didn't get to, packed as it is.
        func keep(what old: LiveGuideFile) throws {
            var brought: [Int: UInt64] = [:]
            for slot in 0..<old.layout.channelCount {
                guard let known = old.channel(slot), slots[known.id] == nil else { continue }
                var copy = Kept(id: known.id)
                for piece in old.packed(slot) {
                    copy.pieces.append((offset, piece.count))
                    try write(piece)
                }
                slots[known.id] = kept.count
                kept.append(copy)
                ids[known.id] = Slot.empty
                brought[slot] = known.id
                programmes += known.briefCount
            }
            for place in 0..<old.layout.nameCount {
                let entry = old.layout.names + place * 16
                if let id = brought[old.short(entry + 8)] { names.append((old.long(entry), id)) }
            }
        }

        /// The titles laid out to be read in place, then where everything is.
        func finish(isPartial: Bool, hasMore: Bool = false, now: Int, check: () throws -> Void) throws {
            try flush()
            var layout = Layout(), titles: [UInt8] = [], places: [UInt64: Int] = [:], brief: [(first: Int, count: Int)] = []
            var untils: [Int] = []
            layout.brief = offset
            let ahead = now + LiveGuideFile.hoursInPlace * 3600
            for slot in kept.indices {
                if slot % 64 == 0 { try check() }
                let first = layout.briefCount
                let bytes = try records(of: kept[slot])
                try bytes.withUnsafeBytes { bytes in
                    let records = LiveGuideRecord.tidied(bytes)
                    // From what can be shown: a programme with no end and
                    // nothing after it is in the guide and never on screen.
                    untils.append(records.map(\.end).max() ?? 0)
                    for record in records where record.start < ahead {
                        let words = UnsafeRawBufferPointer(rebasing: bytes[record.title]), key = LiveHash.of(words)
                        let place = places[key] ?? titles.count
                        if place == titles.count {
                            places[key] = place
                            titles += [UInt8(truncatingIfNeeded: words.count), UInt8(truncatingIfNeeded: words.count >> 8)]
                            titles += words
                        }
                        try write(record.start, 4)
                        try write(record.end, 4)
                        try write(place, 4)
                        layout.briefCount += 1
                    }
                }
                brief.append((first, layout.briefCount - first))
            }
            layout.titles = offset
            layout.titleBytes = titles.count
            try write(titles)
            layout.pieces = offset
            for channel in kept {
                for piece in channel.pieces {
                    try write(piece.offset, 8)
                    try write(piece.size, 8)
                }
            }
            layout.channels = offset
            layout.channelCount = kept.count
            var firstPiece = 0
            for (place, (channel, brief)) in zip(kept, brief).enumerated() {
                try write(channel.id, 8)
                for number in [firstPiece, channel.pieces.count, brief.first, brief.count] { try write(number, 4) }
                try write(untils[place], 8)
                firstPiece += channel.pieces.count
            }
            func put(_ list: [(key: UInt64, slot: Int)]) throws {
                for entry in list.sorted(by: { ($0.key, $0.slot) < ($1.key, $1.slot) }) {
                    try write(entry.key, 8)
                    try write(entry.slot, 8)
                }
            }
            for id in slots.keys where ids[id] == nil { ids[id] = Slot.empty }
            layout.ids = offset
            layout.idCount = ids.count
            try put(ids.map { ($0.key, slots[$0.key] ?? $0.value) })
            layout.names = offset
            layout.nameCount = names.count
            try put(names.map { ($0.key, slots[$0.id] ?? ids[$0.id] ?? Slot.empty) })
            layout.programmes = programmes
            layout.isPartial = (isPartial ? 1 : 0) | (hasMore ? 2 : 0)
            for path in Layout.paths { try write(layout[keyPath: path], 8) }
            try write(Layout.mark, 8)
            try send()
            try file.close()
        }

        /// One channel's records, from what was just written.
        private func records(of channel: Kept) throws -> [UInt8] {
            var all: [UInt8] = []
            for piece in channel.pieces {
                // A copy from an older guide may still be waiting to go out.
                if piece.offset + piece.size > offset - buffer.count { try send() }
                var packed = [UInt8](repeating: 0, count: piece.size)
                let got = packed.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, piece.size, off_t(piece.offset)) }
                guard got == piece.size else { throw LiveExternalGuideProblem.notSaved }
                all += packed.withUnsafeBytes { LiveGuideRecord.unpacked($0) }
            }
            return all
        }
    }
}

/// One programme as it's packed: when it starts and ends, its title and its
/// description. Taken apart by place, so nothing is made until it's wanted.
private struct LiveGuideRecord: LiveTimed {
    let start: Int
    var end: Int
    let title: Range<Int>
    let overview: Range<Int>

    func title(_ bytes: UnsafeRawBufferPointer) -> String { String(decoding: bytes[title], as: UTF8.self) }
    func overview(_ bytes: UnsafeRawBufferPointer) -> String { String(decoding: bytes[overview], as: UTF8.self) }

    static func append(_ programme: XMLTVScanner.Programme, to bytes: inout [UInt8]) {
        func put(_ number: Int, _ size: Int) { for place in 0..<size { bytes.append(UInt8(truncatingIfNeeded: number >> (8 * place))) } }
        func put(_ text: String) {
            // The first few lines are all a page shows.
            var text = text.utf8.count > 600 ? String(text.prefix(300)) + "…" : text
            text.withUTF8 { words in
                put(words.count, 2)
                bytes.append(contentsOf: words)
            }
        }
        put(programme.start, 5)
        put(programme.end ?? 0, 5)
        put(programme.title)
        put(programme.overview ?? "")
    }

    static func unpacked(_ packed: UnsafeRawBufferPointer) -> [UInt8] {
        guard let start = packed.baseAddress else { return [] }
        return autoreleasepool {
            let data = NSData(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), length: packed.count, freeWhenDone: false)
            return (try? data.decompressed(using: .lzfse) as Data).map { [UInt8]($0) } ?? []
        }
    }

    /// In order, with missing ends filled in and overlaps settled.
    static func tidied(_ bytes: UnsafeRawBufferPointer) -> [LiveGuideRecord] {
        var at = 0, records: [LiveGuideRecord] = []
        func number(_ size: Int) -> Int {
            defer { at += size }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        func words() -> Range<Int>? {
            guard at + 2 <= bytes.count else { return nil }
            let size = number(2)
            guard at + size <= bytes.count else { return nil }
            defer { at += size }
            return at..<(at + size)
        }
        while at + 14 <= bytes.count {
            let start = number(5), end = number(5)
            guard let title = words(), let overview = words() else { break }
            records.append(LiveGuideRecord(start: start, end: end, title: title, overview: overview))
        }
        return LivePlaylistTimeline.tidy(LivePlaylistTimeline.closed(records))
    }
}

extension LiveHash {
    static func of(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return hash
    }
}
