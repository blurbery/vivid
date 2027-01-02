import Foundation

/// A channel as a playlist's guide lists it. Favourites has Vivid's own
/// channels among them.
struct LivePlaylistGuideItem: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// A playlist's channel.
        case broadcast
        /// One of Vivid's own, in Favourites.
        case own
        /// "##### SPORT #####": a line of the list with nothing to play. It
        /// never takes focus or a press.
        case heading
    }

    let id: String
    /// What it's shown as: the viewer's name for it, or the playlist's.
    let name: String
    /// As the playlist has it, which is how anything is known to be the same.
    let ownName: String
    var logoURL: String?
    var kind = Kind.broadcast

    init(id: String, name: String, ownName: String? = nil, logoURL: String? = nil, kind: Kind = .broadcast) {
        self.id = id
        self.name = name
        self.ownName = ownName ?? name
        self.logoURL = logoURL
        self.kind = kind
    }

    /// `name` is the viewer's own for it, if they've given it one.
    init(_ broadcast: LiveBroadcast, name: String? = nil) {
        self.init(id: broadcast.id, name: name ?? broadcast.name, ownName: broadcast.name, logoURL: broadcast.logoURL, kind: broadcast.isHeading ? .heading : .broadcast)
    }

    init(_ channel: LiveChannel) {
        self.init(id: channel.id, name: channel.name, kind: .own)
    }
}

/// What a section lists, held as the store holds it. A playlist can have
/// 50,000 channels, so nothing here goes through them all: a row is made when
/// it's asked for, and taking the list costs the same however long it is.
struct LivePlaylistGuideList: Sendable {
    private enum Storage: Sendable {
        case broadcasts([LiveBroadcast], LivePlaylistPlaces?)
        case favourites([LiveFavourite])
        case items([LivePlaylistGuideItem])
    }

    private let storage: Storage
    /// The viewer's names, by channel ID.
    private let names: [String: String]

    static let empty = LivePlaylistGuideList(items: [])

    /// `places` finds a channel by its ID without looking through the list.
    init(broadcasts: [LiveBroadcast], places: LivePlaylistPlaces? = nil, names: [String: String] = [:]) {
        storage = .broadcasts(broadcasts, places)
        self.names = names
    }

    init(favourites: [LiveFavourite], names: [String: String] = [:]) {
        storage = .favourites(favourites)
        self.names = names
    }

    init(items: [LivePlaylistGuideItem]) {
        storage = .items(items)
        names = [:]
    }

    /// Empty for Vivid's own channels, which have their own guide.
    @MainActor
    init(_ section: LiveSection, in store: LivePlaylistStore) {
        switch section {
        case .library: self = .empty
        case .favourites, .channelGroup: self.init(favourites: store.channels(in: section), names: store.channelNames(in: section))
        case .playlist, .group: self.init(broadcasts: store.broadcasts(in: section), places: store.places(in: section), names: store.channelNames(in: section))
        }
    }

    var count: Int {
        switch storage {
        case .broadcasts(let list, _): list.count
        case .favourites(let list): list.count
        case .items(let list): list.count
        }
    }

    var isEmpty: Bool { count == 0 }
    var indices: Range<Int> { 0..<count }

    subscript(_ row: Int) -> LivePlaylistGuideItem {
        switch storage {
        case .broadcasts(let list, _): return item(list[row])
        case .favourites(let list):
            switch list[row] {
            case .channel(let channel): return LivePlaylistGuideItem(channel)
            case .broadcast(let broadcast): return item(broadcast)
            }
        case .items(let list): return list[row]
        }
    }

    /// Most people have renamed nothing, and then no ID is made to look for.
    private func item(_ broadcast: LiveBroadcast) -> LivePlaylistGuideItem {
        LivePlaylistGuideItem(broadcast, name: names.isEmpty ? nil : names[broadcast.id])
    }

    /// Whether a playlist's is the very list that was here before, told by
    /// where it's held and not by going through it.
    func isSameReading(as other: Self) -> Bool {
        guard case .broadcasts(let list, _) = storage, case .broadcasts(let old, _) = other.storage, list.count == old.count else { return false }
        return list.withUnsafeBufferPointer { list in old.withUnsafeBufferPointer { list.baseAddress == $0.baseAddress } }
    }

    /// Nil past either end.
    func item(at row: Int) -> LivePlaylistGuideItem? { indices.contains(row) ? self[row] : nil }

    func isHeading(_ row: Int) -> Bool { self[row].kind == .heading }

    /// Where a channel is. A playlist's list knows. In any other it's looked
    /// for first where it was, as it's nearly always there or close by.
    func index(of id: String, near guess: Int? = nil) -> Int? {
        if case .broadcasts(let list, let places?) = storage {
            return places.place(of: id).flatMap { list.indices.contains($0) && list[$0].id == id ? $0 : nil }
        }
        if let guess, !isEmpty {
            let low = max(0, guess - 64), high = min(count, guess + 65)
            if low < high, let near = (low..<high).first(where: { self[$0].id == id }) { return near }
        }
        switch storage {
        case .broadcasts(let list, _):
            // By number, as making 50,000 IDs to compare takes far longer.
            guard let (playlistID, streamID) = LiveBroadcast.parts(of: id) else { return nil }
            return list.firstIndex { $0.streamID == streamID && $0.playlistID == playlistID }
        case .favourites(let list): return list.firstIndex { $0.id == id }
        case .items(let list): return list.firstIndex { $0.id == id }
        }
    }

    /// Where a row of an older reading of this list is now. A channel that
    /// has gone gives way to the one that's in its place.
    func place(of row: Int, from old: LivePlaylistGuideList) -> Int? {
        guard !isEmpty, let item = old.item(at: row) else { return nil }
        if let place = index(of: item.id, near: row) { return place }
        for next in (row + 1)..<max(row + 1, min(old.count, row + 65)) {
            if let place = index(of: old[next].id, near: row) { return place }
        }
        for before in stride(from: row - 1, through: max(0, row - 64), by: -1) {
            if let place = index(of: old[before].id, near: row) { return min(place + 1, count - 1) }
        }
        return min(row, count - 1)
    }

    /// The nearest row that can take focus, from `row` on and then before it.
    func playable(from row: Int) -> Int? {
        guard !isEmpty else { return nil }
        let start = min(max(0, row), count - 1)
        return (start..<count).first { !isHeading($0) } ?? (0..<start).last { !isHeading($0) }
    }
}

/// What's on one of those channels, from now to the guide's end.
struct LivePlaylistGuideRow: Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// Its guide is still being read, so nothing is said yet.
        case reading
        /// Its guide was read. Time it says nothing about has no title.
        case listed
        /// One of Vivid's own channels with nothing to show, and why.
        case message(String)
    }

    /// How bright what the row says is.
    enum Tone: Sendable {
        /// Something that's on.
        case programme
        /// Why there's no title, or how long until there is.
        case words
        /// An event that's over.
        case over
    }

    var state = State.reading
    /// Real programmes only, in order. The blocks a playlist's timetable
    /// fills its gaps with are left out, as the guide draws a gap as a line.
    var programmes: [LiveProgramme] = []
    /// Goes up when the programmes change for a reason other than time
    /// passing, so the row is drawn again.
    var revision = 0
    /// Vivid's own channels have something on at every moment, and the next
    /// title can lead its row a few seconds early.
    var isContinuous = false
    /// The event in the channel's name, for a channel that has one. Once it's
    /// placed it's in `programmes` too, by itself.
    var event: LiveEvent?
    /// Its service keeps what it has broadcast, which a mark at the end of its
    /// name's line says.
    var hasPast = false
    /// The viewer's server is recording this channel now.
    var isRecording = false
    /// Its programmes that are recording or set to, by `LiveProgramme.id`.
    var recordings: [String: LiveRecordingMark] = [:]

    init(state: State = .reading, programmes: [LiveProgramme] = [], revision: Int = 0, isContinuous: Bool = false, event: LiveEvent? = nil,
         hasPast: Bool = false, isRecording: Bool = false, recordings: [String: LiveRecordingMark] = [:]) {
        self.isRecording = isRecording
        self.recordings = recordings
        self.event = event
        self.hasPast = hasPast
        self.state = state
        self.programmes = programmes.contains(where: \.isFiller) ? programmes.filter { !$0.isFiller } : programmes
        self.revision = revision
        self.isContinuous = isContinuous
    }

    /// What's on now, by its place in `programmes`.
    func currentIndex(at now: Date) -> Int? {
        guard let first = programmes.firstIndex(where: { $0.end > now }) else { return nil }
        return isContinuous || programmes[first].start <= now ? first : nil
    }

    func current(at now: Date) -> LiveProgramme? { currentIndex(at: now).map { programmes[$0] } }

    /// Where the later titles start in `programmes`, as far as there are any.
    func laterIndex(at now: Date) -> Int {
        guard let first = programmes.firstIndex(where: { $0.end > now }) else { return programmes.count }
        return isContinuous || programmes[first].start <= now ? first + 1 : first
    }

    /// What the row says where a title goes while nothing is on.
    var words: String {
        switch state {
        case .reading: ""
        case .listed: String(localized: "No Guide", comment: "A live channel whose playlist doesn't say what's on")
        case .message(let words): words
        }
    }

    /// The same at a moment, with the event in the channel's name: how long
    /// until it starts, or its name.
    func words(at now: Date) -> (text: String, tone: Tone) {
        guard state == .listed, let event else { return (words, .words) }
        switch event.stage(at: now) {
        case .none: return (LiveEventText.none, .words)
        // It could be on, as far as anyone can tell.
        case .unplaced, .live: return (event.title ?? "", .programme)
        case .over: return (event.title ?? "", .over)
        case .upcoming:
            // Further off than the guide goes, it's named here instead.
            guard let start = event.start, programmes.contains(where: { $0.eventChannel != nil }) else { return (event.title ?? "", .words) }
            return (LiveEventText.wait(until: start, at: now), .words)
        }
    }
}

/// What the guide's one box is on: a channel and what's on it, or one of its
/// later titles.
struct LivePlaylistGuideFocus: Hashable, Sendable {
    /// The row it was on when this was made. The ID decides after the list
    /// has changed: see `LivePlaylistGuideList.index(of:near:)`.
    var row: Int
    var channelID: String
    /// `LiveProgramme.id`. Nil for the channel and what's on.
    var programmeID: String?

    static func channel(_ id: String, row: Int) -> Self { Self(row: row, channelID: id) }
    static func programme(_ programme: LiveProgramme, row: Int) -> Self {
        Self(row: row, channelID: programme.channelID, programmeID: programme.id)
    }
}
