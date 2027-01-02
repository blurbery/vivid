import Foundation

/// One playlist channel's guide, made whole: in order, with no overlaps, and
/// with the time nothing is known about filled in with blocks named after the
/// channel. The same moment is always in the same block, whatever stretch is
/// asked for, so a guide can draw any window of it at any time.
struct LivePlaylistTimeline: Sendable {
    /// A gap this short is a programme that ran on.
    static let shortGap = 5 * 60
    /// A filler block shorter than this joins the one beside it.
    static let shortFiller = 10 * 60
    private static let hour = 3600

    let channelID: String
    var name: String
    /// The playlist's own, with the external guide's in the time it leaves.
    private(set) var listings: [XtreamListing] = []
    /// The playlist's own whole guide, what the service has said of this
    /// channel since, and the two together.
    private var whole: [XtreamListing] = []
    private var recent: [XtreamListing] = []
    private var own: [XtreamListing] = []
    private var external: [XtreamListing] = []

    /// When what the playlist itself knows runs out. Nil when that's nothing.
    var knownUntil: Int? { own.last?.end }

    init(channelID: String, name: String) {
        self.channelID = channelID
        self.name = name
    }

    /// Takes what the service says now. It replaces what was known from its
    /// first programme on, and what came before stays for looking back.
    mutating func merge(_ new: [XtreamListing], now: Int) {
        let new = Self.tidy(new)
        guard let first = new.first, let last = new.last else { return }
        let before = recent.filter { $0.start < first.start && $0.end > now - 6 * Self.hour }
        let after = recent.filter { $0.start >= last.end }
        recent = Self.tidy(before + new + after)
        join()
    }

    /// Takes what the playlist's whole guide has for this channel, already
    /// tidy. `keepsRecent` when what the service said since still stands.
    mutating func setWhole(_ listings: [XtreamListing], keepsRecent: Bool) {
        whole = listings
        if !keepsRecent, !listings.isEmpty { recent = [] }
        join()
    }

    private mutating func join() {
        if let first = recent.first, let last = recent.last, !whole.isEmpty {
            own = Self.tidy(whole.filter { $0.start < first.start } + recent + whole.filter { $0.start >= last.end })
        } else {
            own = recent.isEmpty ? whole : recent
        }
        listings = Self.filled(own, with: external)
    }

    /// Takes what an external guide has for this channel, already tidy, in
    /// place of what it had before.
    mutating func setExternal(_ listings: [XtreamListing]) {
        guard external != listings else { return }
        external = listings
        self.listings = Self.filled(own, with: external)
    }

    /// The playlist's own programmes never give way. One from the external
    /// guide has to have at least half its time free, and is cut to that: a
    /// film squeezed into ten minutes between two others is the wrong guide.
    static func filled(_ own: [XtreamListing], with external: [XtreamListing]) -> [XtreamListing] {
        guard !external.isEmpty else { return own }
        var all = own, place = 0
        for listing in external {
            while place < own.count, own[place].end <= listing.start { place += 1 }
            guard let room = room(for: listing, among: own[place...]) else { continue }
            var piece = listing
            piece.start = room.lowerBound
            piece.end = room.upperBound
            all.append(piece)
        }
        return tidy(all)
    }

    /// The part of something in another guide that the channel's own leaves
    /// room for, if that's enough of it. `own` is in order, and nothing in it
    /// is over by then.
    static func room<Own: Collection>(for listing: some LiveTimed, among own: Own) -> Range<Int>? where Own.Element: LiveTimed {
        var start = listing.start, next = own.startIndex
        while start < listing.end {
            let end = min(listing.end, next < own.endIndex ? own[next].start : listing.end)
            let isWhole = start == listing.start && end == listing.end
            if isWhole || (end - start >= shortGap && (end - start) * 2 >= listing.end - listing.start) { return start..<max(start, end) }
            guard next < own.endIndex else { return nil }
            start = max(start, own[next].end)
            next = own.index(after: next)
        }
        return nil
    }

    /// The same channel with an event at its time and nothing else.
    func showing(_ event: XtreamListing) -> LivePlaylistTimeline {
        var timeline = LivePlaylistTimeline(channelID: channelID, name: name)
        timeline.listings = [event]
        return timeline
    }

    /// Services repeat programmes and let them overlap by a few minutes. The
    /// later start is when the next one really begins.
    static func tidy<Listing: LiveTimed>(_ listings: [Listing]) -> [Listing] {
        var tidy: [Listing] = []
        tidy.reserveCapacity(listings.count)
        for listing in listings.sorted(by: { ($0.start, $1.end) < ($1.start, $0.end) }) where listing.end - listing.start >= 60 {
            if let last = tidy.last {
                if listing.start == last.start { continue }
                if listing.start - last.end < shortGap { tidy[tidy.count - 1].end = listing.start }
                if listing.start - last.start < 60 { tidy.removeLast() }
            }
            tidy.append(listing)
        }
        return tidy
    }

    /// How long one with no end can be taken to run, in seconds.
    static let longestOpen = 6 * hour

    /// One with no end runs to the next one's start. The last can't be known,
    /// and nor can one with hours of nothing after it.
    static func closed<Listing: LiveTimed>(_ listings: [Listing]) -> [Listing] {
        guard listings.contains(where: { $0.end == 0 }) else { return listings }
        var closed: [Listing] = [], next: Int?, later: Int?
        // From the last one back, so what follows is known without looking.
        for var listing in listings.sorted(by: { $0.start < $1.start }).reversed() {
            if let later, later > listing.start { next = later }
            later = listing.start
            if listing.end == 0 {
                guard let next, next - listing.start <= longestOpen else { continue }
                listing.end = next
            }
            closed.append(listing)
        }
        return closed.reversed()
    }

    /// Everything on from `start` to `end`, whole programmes at both ends.
    /// Fillers change on the clock's own hour: `hourOffset` is how far that
    /// is from GMT's, for the places where they differ.
    func programmes(from start: Date, to end: Date, hourOffset: Int = TimeZone.current.secondsFromGMT() % 3600) -> [LiveProgramme] {
        let from = Int(start.timeIntervalSince1970.rounded(.down))
        let to = min(Int(end.timeIntervalSince1970.rounded(.up)), from + 14 * 24 * Self.hour)
        guard from < to else { return [] }
        var place = firstPlace(endingAfter: from), list: [LiveProgramme] = []
        var last = place > 0 ? listings[place - 1].end : nil
        while true {
            let next = listings.indices.contains(place) ? listings[place] : nil
            list += fillers(after: last, before: next?.start, from, to, hourOffset)
            guard let next, next.start < to else { return list }
            list.append(programme(next.start, next.end, next.title, next.overview))
            last = next.end
            place += 1
        }
    }

    private func firstPlace(endingAfter moment: Int) -> Int {
        var low = 0, high = listings.count
        while low < high {
            let middle = (low + high) / 2
            if listings[middle].end > moment { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// The blocks between two programmes, or on for ever where there's none.
    private func fillers(after last: Int?, before next: Int?, _ from: Int, _ to: Int, _ offset: Int) -> [LiveProgramme] {
        func hour(_ moment: Int) -> Int {
            let past = (moment + offset) % Self.hour
            return moment - (past < 0 ? past + Self.hour : past)
        }
        // Only the first block and the last are ever anything but an hour,
        // so there's no need to begin at the start of a long gap.
        var start = hour(from) - Self.hour
        if let last, last > from - 3 * Self.hour { start = last }
        var blocks: [LiveProgramme] = []
        while start < to, start < next ?? .max {
            var end = hour(start) + Self.hour
            if end - start < Self.shortFiller { end += Self.hour }
            if let next, next - end < Self.shortFiller { end = next }
            if end > from { blocks.append(programme(start, end, name, nil, isFiller: true)) }
            start = end
        }
        return blocks
    }

    private func programme(_ start: Int, _ end: Int, _ title: String, _ overview: String?, isFiller: Bool = false) -> LiveProgramme {
        // A title that changes at the same time has another ID, so a guide
        // knows to draw it again. It's never one a media server uses.
        let id = channelID + "/" + String(LiveHash.of(title), radix: 16)
        return LiveProgramme(channelID: channelID, start: Date(timeIntervalSince1970: TimeInterval(start)),
                             end: Date(timeIntervalSince1970: TimeInterval(end)),
                             title: LiveTitle(id: id, kind: .movie, title: title, overview: overview), episode: nil, isFiller: isFiller)
    }
}
