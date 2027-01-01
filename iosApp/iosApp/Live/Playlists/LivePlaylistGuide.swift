import Foundation
import Observation

/// What's on the playlist channels a page is showing.
///
/// A row is filled the moment it's asked for from the whole guides kept on the
/// device, still or moving, and asks the network for nothing. A channel those
/// have nothing for is asked for by itself: only for the rows on screen, a few
/// at a time, never while they move, and again as its guide runs out. A row
/// that has scrolled away is kept for a while and then dropped. Time nothing
/// is known about is filled with the channel's name.
@MainActor
@Observable
final class LivePlaylistGuide {
    /// What the guide needs from the store.
    struct Source {
        /// Nil when the channel isn't one the viewer has.
        var channel: @MainActor (String) -> LiveBroadcast?
        var hasGuide: @MainActor (LiveBroadcast) -> Bool
        /// What the list calls the channel in a guide, empty when it doesn't
        /// say. Nil when no list is open to tell.
        var guideID: @MainActor (LiveBroadcast) -> String? = { _ in nil }
        /// When the list was first read with this name for it, and when it
        /// was last read. Nil when that isn't known.
        var listedAt: @MainActor (LiveBroadcast) -> ClosedRange<Date>? = { _ in nil }
        /// Asks the service for one channel's guide.
        var read: @MainActor (LiveBroadcast) async throws -> [XtreamListing]
        var isOn: @MainActor () -> Bool
        var now: @MainActor () -> Date
        /// Which reading of a whole guide a channel is in. 0 for none.
        var version: @MainActor (LiveBroadcast, LiveGuideKind) -> Int = { _, _ in 0 }
        /// What a whole guide has from a moment on, read on the spot and
        /// without descriptions, and all of it with them.
        var brief: @MainActor (LiveBroadcast, LiveGuideKind, Date) -> [XtreamListing] = { _, _, _ in [] }
        var listings: @MainActor (LiveBroadcast, LiveGuideKind) async -> [XtreamListing] = { _, _ in [] }
        /// A guide kept from before is still being opened.
        var isOpening: @MainActor (LiveBroadcast) -> Bool = { _ in false }
        /// What the viewer calls a channel, by its ID. It's put on an event
        /// once that has been read from the playlist's own name.
        var viewerName: @MainActor (String) -> String? = { _ in nil }
    }

    /// What's known of a channel's guide.
    enum Knowledge: Sendable {
        /// Not read yet, so there's nothing to say.
        case unread
        /// Read. It may have nothing in it, which is a channel with no guide.
        case read
        /// It couldn't be read, and will be tried again.
        case failed
    }

    /// One channel's row, observed by itself.
    @MainActor
    @Observable
    fileprivate final class Row {
        var timeline: LivePlaylistTimeline
        var revision: Int
        var knowledge = Knowledge.unread
        @ObservationIgnored var isAnswered = false
        @ObservationIgnored var dueAt = Date.distantPast
        /// Someone pressed Refresh, so it's asked for whatever is known.
        @ObservationIgnored var isUrgent = false
        @ObservationIgnored var failures = 0
        @ObservationIgnored var lastUsed = 0
        /// The readings its programmes are from, and its descriptions.
        @ObservationIgnored var versions: [LiveGuideKind: Int] = [:]
        @ObservationIgnored var described: [LiveGuideKind: Int] = [:]
        /// When the whole guide says what's on, with no gap in any of them.
        @ObservationIgnored var covered: [Range<Int>] = []
        /// What the list called it in a guide when this was read.
        @ObservationIgnored var guideID: String?
        /// The event in the channel's name, with the name and the list it was
        /// read from.
        @ObservationIgnored var named: (name: String, listed: ClosedRange<Date>?, event: LiveEvent?)?
        /// What the viewer called it when this was last drawn.
        @ObservationIgnored var viewerName: String?

        init(_ timeline: LivePlaylistTimeline, revision: Int) {
            self.timeline = timeline
            self.revision = revision
        }
    }

    /// Channels asked for at once, of one playlist. One that turns that away
    /// is asked for one at a time from then on.
    static let atOnce = 4
    /// How many programmes to ask for. About a day and a half of half hours.
    static let programmesAsked = 72
    /// Rows kept, on screen or not.
    static let rowsKept = 200

    /// Goes up when a whole guide changes, for rows that are drawn but not on
    /// screen.
    private(set) var edition = 0
    @ObservationIgnored private let source: Source
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var rows: [String: Row] = [:]
    @ObservationIgnored private var visible: [String] = []
    @ObservationIgnored private var isMoving = false
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var describer: Task<Void, Never>?
    /// The playlists that take one request at a time, and when each may be
    /// asked again after it turned one away.
    @ObservationIgnored private var takesOne: Set<String> = []
    @ObservationIgnored private var pausedUntil: [String: Date] = [:]
    @ObservationIgnored private var starter: Task<Void, Never>?
    @ObservationIgnored private var waker: Task<Void, Never>?
    @ObservationIgnored private var minder: Task<Void, Never>?
    /// Never the same twice, so a row dropped and made again can't be taken
    /// for the one already drawn.
    @ObservationIgnored private var lastRevision = 0
    @ObservationIgnored private var uses = 0

    init(source: Source, settle: Duration = .milliseconds(250)) {
        self.source = source
        self.settle = settle
    }

    // MARK: Reading

    /// What's on from `start` to `end`, with no gaps and no overlaps.
    /// Any stretch can be asked for, past or future. Empty for a channel that
    /// isn't on a playlist.
    func programmes(_ id: String, from start: Date, to end: Date) -> [LiveProgramme] {
        guard let row = row(id) else { return [] }
        guard let event = event(of: row) else { return row.timeline.programmes(from: start, to: end) }
        guard let listing = event.listing else {
            // Its guide's titles say nothing, so they're time nothing is known of.
            return row.timeline.programmes(from: start, to: end).map { programme in
                var programme = programme
                programme.isFiller = true
                return programme
            }
        }
        let timeline = row.timeline.showing(listing)
        return timeline.programmes(from: start, to: end).map { programme in
            guard !programme.isFiller else { return programme }
            var programme = programme
            programme.eventChannel = event.channel
            return programme
        }
    }

    /// The event in the channel's name, when its guide says nothing better.
    /// Nil for every other channel.
    func event(_ id: String) -> LiveEvent? { row(id).flatMap(event(of:)) }

    private func event(of row: Row) -> LiveEvent? {
        let now = source.now()
        guard var event = named(row, now) else { return nil }
        if let name = source.viewerName(row.timeline.channelID) { event.channel = name }
        let listings = row.timeline.listings
        guard event.start == nil else {
            // The guide's own entry for it says what it's about.
            event.overview = event.entry(in: listings)?.overview
            return event
        }
        // Its guide may still be on its way.
        if listings.isEmpty, row.knowledge == .unread, let channel = source.channel(row.timeline.channelID), source.hasGuide(channel) {
            return event.stage(at: now) == .none ? event.beside(["-"]) : nil
        }
        let from = Int(now.timeIntervalSince1970), to = from + 24 * 3600
        return event.beside(listings.filter { $0.end > from && $0.start < to }.map(\.title))
    }

    /// What the channel's name says, read once for each name and each reading
    /// of the list.
    private func named(_ row: Row, _ now: Date) -> LiveEvent? {
        let listed = source.channel(row.timeline.channelID).flatMap(source.listedAt)
        if let named = row.named, named.name == row.timeline.name, named.listed == listed { return named.event }
        let event = LiveEventReader(now: now, listed: listed?.lowerBound, again: listed?.upperBound).read(row.timeline.name)
        row.named = (row.timeline.name, listed, event)
        return event
    }

    /// The event in a channel's name by itself, for looking through a whole
    /// playlist: it makes no row, and asks nobody for anything. Its channel is
    /// what the playlist calls it.
    func named(_ channel: LiveBroadcast) -> LiveEvent? {
        let listed = source.listedAt(channel)
        return LiveEventReader(now: source.now(), listed: listed?.lowerBound, again: listed?.upperBound).read(channel.name)
    }

    func programme(_ id: String, at date: Date) -> LiveProgramme? {
        programmes(id, from: date, to: date.addingTimeInterval(1)).first { $0.isOn(at: date) }
    }

    /// Goes up when a row's programmes change for a reason other than time
    /// passing, as `LiveStore.revision` does.
    func revision(_ id: String) -> Int { row(id)?.revision ?? 0 }

    /// Whether the channel's guide has been read, which tells one that isn't
    /// here yet from a channel that has none.
    func knowledge(_ id: String) -> Knowledge { row(id)?.knowledge ?? .unread }

    // MARK: Rows on screen

    /// The rows on screen, top to bottom. Call it as they change and once
    /// more, not moving, when they stop.
    func show(_ ids: [String], isMoving: Bool = false) {
        visible = ids.filter { $0.hasPrefix(LiveBroadcast.prefix) }
        self.isMoving = isMoving
        for id in visible { use(rows[id]) }
        let shown = Set(visible)
        for (id, task) in tasks where !shown.contains(id) {
            task.cancel()
            tasks[id] = nil
        }
        starter?.cancel()
        if visible.isEmpty {
            minder?.cancel()
            minder = nil
        } else if !isMoving {
            start(after: settle)
            mind()
        }
    }

    /// The page has gone. What's known is kept for when it's back.
    func stop() { show([]) }

    /// Someone else's channels now.
    func reset() {
        stop()
        describer?.cancel()
        describer = nil
        waker?.cancel()
        rows = [:]
        pausedUntil = [:]
        takesOne = []
    }

    /// Asks the service for the rows on screen again, now. Comes back when
    /// they've answered: true when any did, false when none could, and nil
    /// when there was nothing to ask.
    func refreshVisible(_ playlistID: String) async -> Bool? {
        guard !isMoving else { return nil }
        let asked = visible.compactMap { id -> Row? in
            guard let channel = source.channel(id), channel.playlistID == playlistID, !channel.isHeading, source.hasGuide(channel) else { return nil }
            return row(id)
        }
        guard !asked.isEmpty else { return nil }
        for row in asked {
            row.isUrgent = true
            row.failures = 0
        }
        pausedUntil[playlistID] = nil
        startNext()
        // Rows that scroll away meanwhile have their turn when they're back.
        let clock = ContinuousClock(), deadline = clock.now + .seconds(20)
        while !Task.isCancelled, clock.now < deadline {
            let shown = Set(visible)
            if isMoving || !asked.contains(where: { $0.isUrgent && shown.contains($0.timeline.channelID) }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return asked.contains { $0.failures == 0 && !$0.isUrgent }
    }

    /// The channel lists were read again, or a playlist has gone.
    func channelsChanged() {
        for (id, row) in rows {
            guard let channel = source.channel(id) else {
                rows[id] = nil
                tasks.removeValue(forKey: id)?.cancel()
                continue
            }
            if row.dueAt == .distantFuture { row.dueAt = .distantPast }
            let guideID = source.guideID(channel) ?? row.guideID
            // A list can give a number to another channel. One it has no ID
            // for can only be told by its name.
            if row.guideID.map({ $0 != guideID }) == true || ((guideID ?? "").isEmpty && row.timeline.name != channel.name) {
                tasks.removeValue(forKey: id)?.cancel()
                // With nothing of the old one's to show, it says what it said
                // until there's an answer.
                if row.timeline.listings.isEmpty { row.dueAt = .distantPast } else { clear(row) }
            }
            row.guideID = guideID
            if row.timeline.name != channel.name {
                row.timeline.name = channel.name
                row.revision = nextRevision()
            } else {
                dateAgain(row)
            }
        }
        namesChanged()
        if !visible.isEmpty, !isMoving { start(after: settle) }
    }

    /// The viewer may have renamed some of the channels, here or elsewhere.
    func namesChanged() {
        for (id, row) in rows {
            let name = source.viewerName(id)
            guard name != row.viewerName else { continue }
            row.viewerName = name
            row.revision = nextRevision()
        }
    }

    /// The list was read again and nothing in it has changed.
    func listReadAgain() {
        for row in rows.values { dateAgain(row) }
    }

    /// A time with no day is on the day the list first had it, and can't be
    /// placed once it's still there the next.
    private func dateAgain(_ row: Row) {
        if let before = row.named, named(row, source.now()) != before.event { row.revision = nextRevision() }
    }

    /// A playlist is for another account, whose channels can have the same
    /// numbers. Its rows start again with nothing known.
    func forget(_ playlistID: String) {
        takesOne.remove(playlistID)
        pausedUntil[playlistID] = nil
        for (id, row) in rows where LiveBroadcast.parts(of: id)?.playlistID == playlistID {
            tasks.removeValue(forKey: id)?.cancel()
            clear(row)
            row.guideID = nil
        }
        edition += 1
        if !visible.isEmpty, !isMoving { start(after: settle) }
    }

    private func clear(_ row: Row) {
        row.timeline = LivePlaylistTimeline(channelID: row.timeline.channelID, name: row.timeline.name)
        row.revision = nextRevision()
        row.knowledge = .unread
        row.isAnswered = false
        row.dueAt = .distantPast
        row.failures = 0
        row.versions = [:]
        row.described = [:]
        row.covered = []
    }

    /// A whole guide was opened, read, matched to another list or taken away.
    func guidesChanged() {
        for id in visible { _ = row(id) }
        edition += 1
        if !visible.isEmpty, !isMoving { start(after: settle) }
    }

    private func start(after delay: Duration) {
        starter?.cancel()
        starter = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { startNext() }
        }
    }

    /// Looks once a minute for a row whose guide is running out.
    private func mind() {
        guard minder == nil else { return }
        minder = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.startNext()
            }
        }
    }

    private func startNext() {
        let now = source.now()
        guard !isMoving, source.isOn() else { return }
        describe()
        var busy: [String: Int] = [:]
        for id in tasks.keys { busy[LiveBroadcast.parts(of: id)?.playlistID ?? "", default: 0] += 1 }
        for id in visible where tasks[id] == nil {
            guard let row = row(id), let channel = source.channel(id) else { continue }
            guard !channel.isHeading, source.hasGuide(channel) else {
                // The playlist says it has none, so that's known now.
                row.dueAt = .distantFuture
                row.isAnswered = true
                learn(row, channel)
                continue
            }
            // The whole guide has it, for an hour yet at least.
            let moment = Int(now.timeIntervalSince1970), isCovered = row.covered.contains { $0.contains(moment) && $0.upperBound > moment + 3600 }
            guard row.isUrgent || (row.dueAt <= now && !isCovered), now >= pausedUntil[channel.playlistID] ?? .distantPast else { continue }
            guard busy[channel.playlistID, default: 0] < (takesOne.contains(channel.playlistID) ? 1 : Self.atOnce) else { continue }
            busy[channel.playlistID, default: 0] += 1
            tasks[id] = Task { await read(channel, into: row) }
        }
    }

    private func read(_ channel: LiveBroadcast, into row: Row) async {
        let result: Result<[XtreamListing], Error>
        do { result = .success(try await source.read(channel)) } catch { result = .failure(error) }
        // Whoever cancelled it has taken it off the list already.
        guard !Task.isCancelled else { return }
        tasks[channel.id] = nil
        guard rows[channel.id] === row else { return startNext() }
        let now = source.now()
        switch result {
        case .success(let listings):
            row.failures = 0
            row.isUrgent = false
            row.isAnswered = true
            take(listings, into: row, now)
        case .failure(XtreamClient.Failure.refused) where !takesOne.contains(channel.playlistID):
            // It may only take one at a time, so that's what it gets.
            takesOne.insert(channel.playlistID)
            pause(channel.playlistID, 1.5, now)
        case .failure(let error):
            row.failures += 1
            row.isUrgent = false
            row.dueAt = now.addingTimeInterval(min(1800, 30 * pow(2, Double(row.failures))))
            // Everything waits, or the rest would be turned away too.
            if error as? XtreamClient.Failure == .refused { pause(channel.playlistID, 30, now) }
        }
        learn(row, channel)
        startNext()
    }

    private func pause(_ playlistID: String, _ seconds: Double, _ now: Date) {
        pausedUntil[playlistID] = now.addingTimeInterval(seconds)
        waker?.cancel()
        waker = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { startNext() }
        }
    }

    /// Brings the descriptions in for the rows on screen, which are packed
    /// away from the titles.
    private func describe() {
        guard describer == nil else { return }
        let waiting = visible.compactMap { id -> (Row, LiveBroadcast)? in
            guard let row = row(id), row.described != row.versions, let channel = source.channel(id) else { return nil }
            return (row, channel)
        }
        guard !waiting.isEmpty else { return }
        describer = Task {
            for (row, channel) in waiting where visible.contains(channel.id) {
                let versions = row.versions
                for kind in LiveGuideKind.allCases where versions[kind] != row.described[kind] {
                    let listings = versions[kind] == 0 ? [] : await source.listings(channel, kind)
                    guard !Task.isCancelled, row.versions == versions else { break }
                    var timeline = row.timeline
                    switch kind {
                    case .own: if !listings.isEmpty { timeline.setWhole(listings, keepsRecent: true) }
                    case .external: timeline.setExternal(listings)
                    }
                    show(timeline, in: row, source.now())
                }
                guard !Task.isCancelled else { return }
                row.described = versions
            }
            describer = nil
            startNext()
        }
    }

    private func take(_ listings: [XtreamListing], into row: Row, _ now: Date) {
        var new = row.timeline
        new.merge(listings, now: Int(now.timeIntervalSince1970))
        show(new, in: row, now)
        // Some services give four programmes whatever they're asked for, so
        // those rows are asked for more often, and none more than this.
        let known = new.knownUntil.map { Date(timeIntervalSince1970: TimeInterval($0 - 3600)) } ?? .distantFuture
        row.dueAt = min(max(known, now.addingTimeInterval(15 * 60)), now.addingTimeInterval(6 * 3600))
    }

    private func show(_ new: LivePlaylistTimeline, in row: Row, _ now: Date) {
        let old = row.timeline
        guard new.listings != old.listings else {
            row.timeline = new
            return
        }
        // A description that arrives isn't worth drawing the row again for.
        let isSame = new.listings.count == old.listings.count && zip(new.listings, old.listings).allSatisfy {
            $0.start == $1.start && $0.end == $1.end && $0.title == $1.title
        }
        let end = now.addingTimeInterval(Double(LiveStore.hoursAsked) * 3600)
        func shown(_ timeline: LivePlaylistTimeline) -> [Drawn] {
            timeline.programmes(from: now, to: end).map { Drawn(start: $0.start, end: $0.end, title: $0.title.title, isFiller: $0.isFiller) }
        }
        let changes = !isSame && shown(new) != shown(old)
        row.timeline = new
        if changes { row.revision = nextRevision() }
    }

    /// What a guide draws of a programme.
    private struct Drawn: Equatable {
        let start: Date
        let end: Date
        let title: String
        let isFiller: Bool
    }

    private func learn(_ row: Row, _ channel: LiveBroadcast) {
        let knowledge: Knowledge
        if !row.timeline.listings.isEmpty {
            knowledge = .read
        } else if source.isOpening(channel) {
            knowledge = .unread
        } else if row.isAnswered {
            knowledge = .read
        } else {
            knowledge = row.failures > 0 ? .failed : .unread
        }
        if row.knowledge != knowledge { row.knowledge = knowledge }
    }

    private func nextRevision() -> Int {
        lastRevision += 1
        return lastRevision
    }

    private func use(_ row: Row?) {
        uses += 1
        row?.lastUsed = uses
    }

    private func row(_ id: String) -> Row? {
        // Asked for first, as this can be what finds out that it's another
        // profile's turn, and then the rows are gone.
        guard id.hasPrefix(LiveBroadcast.prefix), let channel = source.channel(id) else { return nil }
        if let row = rows[id] {
            use(row)
            fill(row, channel)
            // It answered while a guide was being opened that has nothing more.
            if row.knowledge == .unread, row.isAnswered { learn(row, channel) }
            return row
        }
        let row = Row(LivePlaylistTimeline(channelID: id, name: channel.name), revision: nextRevision())
        row.guideID = source.guideID(channel)
        row.viewerName = source.viewerName(id)
        fill(row, channel)
        learn(row, channel)
        rows[id] = row
        use(row)
        if rows.count > Self.rowsKept + Self.rowsKept / 4 { dropOldRows() }
        return row
    }

    /// Takes what the whole guides have for a channel, if they've changed
    /// since it last did.
    private func fill(_ row: Row, _ channel: LiveBroadcast) {
        guard !channel.isHeading else { return }
        let own = source.version(channel, .own), external = source.version(channel, .external)
        guard row.versions[.own, default: 0] != own || row.versions[.external, default: 0] != external else { return }
        let now = source.now(), from = now.addingTimeInterval(-3600)
        var timeline = row.timeline
        if row.versions[.own, default: 0] != own {
            let listings = own == 0 ? [] : source.brief(channel, .own, from)
            row.covered = Self.stretches(of: listings)
            // One that doesn't say what's on now leaves what the service said
            // of that where it is.
            let moment = Int(now.timeIntervalSince1970)
            timeline.setWhole(listings, keepsRecent: !row.covered.contains { $0.contains(moment) })
        }
        if row.versions[.external, default: 0] != external { timeline.setExternal(external == 0 ? [] : source.brief(channel, .external, from)) }
        row.versions = [.own: own, .external: external]
        row.described = [:]
        show(timeline, in: row, now)
        learn(row, channel)
    }

    /// The time a list of programmes in order covers, with those that follow
    /// one another taken together.
    private static func stretches(of listings: [XtreamListing]) -> [Range<Int>] {
        var stretches: [Range<Int>] = []
        for listing in listings where listing.end > listing.start {
            if let last = stretches.last, listing.start - last.upperBound < LivePlaylistTimeline.shortGap {
                stretches[stretches.count - 1] = last.lowerBound..<max(last.upperBound, listing.end)
            } else {
                stretches.append(listing.start..<listing.end)
            }
        }
        return stretches
    }

    private func dropOldRows() {
        let shown = Set(visible)
        let old = rows.filter { !shown.contains($0.key) }.sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (id, _) in old.prefix(rows.count - Self.rowsKept) { rows[id] = nil }
    }

    /// How many rows are held, and being asked for.
    var load: (rows: Int, reading: Int) { (rows.count, tasks.count) }
}
