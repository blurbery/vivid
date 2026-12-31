import Foundation
import Observation

/// Something the viewer can make a channel from, as the picker shows it.
struct LiveCandidate: Identifiable, Hashable, Sendable {
    let source: LiveSource
    let name: String
    /// Up to three posters for a collection's stack, one for a series.
    var posters: [Artwork] = []
    /// A person's photo.
    var photo: Artwork?
    /// Titles, or episodes for a series, when known without another request.
    var count: Int?
    /// What's in it, once that's known.
    var contents: Contents?

    /// A series with what's known of it.
    init(series title: LiveTitle) {
        self.init(source: .series(id: title.id), name: title.title,
                  posters: title.posterURL.map { [Artwork(url: $0, thumbhash: title.posterThumbhash)] } ?? [],
                  contents: Contents(series: title))
    }

    init(source: LiveSource, name: String, posters: [Artwork] = [], photo: Artwork? = nil, count: Int? = nil, contents: Contents? = nil) {
        self.source = source
        self.name = name
        self.posters = posters
        self.photo = photo
        self.count = count
        self.contents = contents
    }

    struct Artwork: Hashable, Sendable {
        let url: String
        var thumbhash: String?
    }

    /// What the picker can say about something before it's read in full.
    struct Contents: Hashable, Sendable {
        /// Its first title, or the series itself, whose picture stands for it.
        var lead: LiveTitle?
        /// The first few titles by name. Empty for a series.
        var names: [String] = []
        /// Titles in all. Nil when that isn't known.
        var count: Int?
        /// How long everything runs. Nil when it isn't known for every title.
        var seconds: Double?

        /// `titles` are the first few, or all of them when `isWhole`.
        init(_ titles: [LiveTitle], episodes: [String: [LiveEpisode]] = [:], count: Int?, isWhole: Bool) {
            lead = titles.first
            names = titles.map(\.title)
            self.count = isWhole ? titles.count : count
            guard isWhole, !titles.isEmpty else { return }
            var total = 0.0
            for title in titles {
                let lengths = title.kind == .movie ? [title.seconds] : episodes[title.id]?.map(\.seconds) ?? [nil]
                guard !lengths.contains(nil) else { return }
                total += lengths.reduce(0) { $0 + ($1 ?? 0) }
            }
            seconds = total
        }

        init(series: LiveTitle) { lead = series }

        var links: [String] { [lead?.posterURL, lead?.backdropURL, lead?.logoURL].compactMap { $0 } }
    }

    /// One read's worth: a collection's stacked posters and what's in it.
    struct Look: Sendable {
        var posters: [Artwork] = []
        var contents: Contents?
    }

    var id: String { source.channelID }
}

/// A channel being set up or edited: everything the line-up needs, loaded.
struct LiveDraft: Identifiable, Sendable {
    let candidate: LiveCandidate
    /// Titles as they sit in the collection, or a series alone.
    let titles: [LiveTitle]
    /// A series channel's episodes in order. Empty for other channels.
    let episodes: [LiveEpisode]
    /// Titles, or episodes for a series.
    let count: Int
    let totalSeconds: Double
    let seed: UInt64
    let anchor: Date
    /// Set when editing a channel that's already in Live.
    var editing: LiveChannel?
    /// When the set-up opened. A series put in order starts from here.
    var openedAt = Date()
    /// Whose set-up this is. It can only be saved for them.
    var scope: LiveScope?
    /// What the channel plays.
    var lineup: LiveLineup?
    /// How many watched marks that had seen (`LiveWorker`).
    var marks = 0
    /// The channel each choice of options would make, worked out while the
    /// set-up loads, so changing one waits for nothing.
    var plans: [LiveVariant: Plan] = [:]

    struct Plan: Sendable {
        let timeline: LiveTimeline
        fileprivate let window: LiveWindow
        /// The first titles from now, for the line-up. A few more than it
        /// asks for, as some end while the set-up is open.
        fileprivate let programmes: [LiveProgramme]

        /// Made with Tonight's Film marked, which is taken off when it isn't
        /// wanted.
        init(_ timeline: LiveTimeline, now: Date) {
            self.timeline = timeline
            window = LiveWindow(timeline, now: now)
            var list: [LiveProgramme] = [], hours = 48.0
            while !timeline.isEmpty {
                list = timeline.programmes(from: now, to: now.addingTimeInterval(hours * 3600))
                if list.count >= 70 || hours >= 64 * 48 || timeline.channel.rotation != nil { break }
                hours *= 2
            }
            programmes = Array(list.prefix(70))
        }
    }

    var id: String { candidate.id }
    var hasFilms: Bool { titles.contains { $0.kind == .movie } }
}

private extension Array where Element == LiveProgramme {
    func marked(_ marksFilm: Bool) -> [LiveProgramme] {
        marksFilm ? self : map { programme in
            guard programme.isTonightsFilm else { return programme }
            var programme = programme
            programme.isTonightsFilm = false
            return programme
        }
    }
}

/// Where Live gets everything outside itself.
struct LiveEnvironment: Sendable {
    var scope: @MainActor @Sendable () -> LiveScope?
    /// Whether the Live tab is on.
    var isOn: @MainActor @Sendable () -> Bool = { true }
    /// Picks a new shuffle.
    var seed: @MainActor @Sendable () -> UInt64 = { .random(in: .min ... .max) }
    var server: LiveServer
    var disk: LiveDiskCache
    /// The synced channel list.
    var load: @MainActor @Sendable (LiveScope) -> Data?
    var save: @MainActor @Sendable (Data, LiveScope) -> Void

    static let live = LiveEnvironment(
        scope: { LiveScope.current },
        isOn: { UserDefaults.standard.bool(forKey: MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab")) }, server: .live, disk: .shared,
        load: { SharedDefaults.shared.data(forKey: LiveChannelsSync.key(server: $0.server, profile: $0.profile)) },
        save: { SharedDefaults.shared.set($0, forKey: LiveChannelsSync.key(server: $1.server, profile: $1.profile)) }
    )
}

/// The viewer's Live channels and their timetables, for the signed-in server
/// and profile.
///
/// The channel list is a small synced document. What's on is worked out from
/// it, the clock and each channel's line-up (`LiveTimeline`), so a channel
/// runs whether or not anyone is watching and no timetable is ever saved.
/// Line-ups are read from the server once a day and kept in Caches. Nothing
/// is read until the page opens or a menu asks about a channel. While the
/// page is up a look once a minute notices a line-up that has gone old or a
/// timetable running short, and while the tab is off nothing is asked at all.
@MainActor
@Observable
final class LiveStore {
    static let shared: LiveStore = {
        isInUse = true
        #if DEBUG
        if let fixture = LiveFixture.shared { return LiveStore(environment: fixture.environment) }
        #endif
        return LiveStore()
    }()
    @ObservationIgnored private static var isInUse = false

    static let maxChannels = 10
    /// The most titles a new shuffle is worked out for on the spot.
    static let shufflesHere = 500
    /// How far ahead the guide goes.
    nonisolated static let hoursAhead = 28
    /// The furthest any guide asks for: the iPhone's keeps a few hours more
    /// than it turns to.
    nonisolated static let hoursAsked = 31

    enum Status: Equatable {
        case loading
        case ready
        /// Couldn't load and nothing is saved. `retry` tries again.
        case failed
        /// The server no longer has it, or won't show it to this profile.
        case unavailable
        /// Unwatched Only is on and everything has been watched.
        case allWatched
        /// It has nothing that can play.
        case empty
    }

    /// One channel's row. Observed by itself, so a change to one channel
    /// doesn't redraw the others.
    @MainActor
    @Observable
    fileprivate final class Row {
        var status: Status = .loading
        var programmes: [LiveProgramme] = []
        var revision = 0

        @ObservationIgnored var timeline: LiveTimeline?
        /// The stretch `programmes` covers.
        @ObservationIgnored var start = Date.distantPast
        @ObservationIgnored var end = Date.distantPast
        @ObservationIgnored var checkAt = Date.distantPast
        @ObservationIgnored var task: Task<Void, Never>?
        /// Moves on with every change, so work begun before it is dropped.
        @ObservationIgnored var token = 0
        /// The viewer's change, while what it needs is still being read.
        @ObservationIgnored var pending: LiveChannel?
        /// Whether something asked for a refresh meanwhile, and a forced one.
        @ObservationIgnored var refreshNext: Bool?
    }

    /// The list as it's shown: the first ten.
    private var shown: [LiveChannel] = []
    @ObservationIgnored private let environment: LiveEnvironment
    @ObservationIgnored private var scope: LiveScope?
    @ObservationIgnored private var document = LiveChannelsDocument()
    @ObservationIgnored private var worker: LiveWorker?
    @ObservationIgnored private var rows: [String: Row] = [:]
    /// The set-up on screen, so saving it gives exactly what it showed.
    @ObservationIgnored private var draft: LiveDraft?
    @ObservationIgnored private var isOpen = false
    /// Something changed while the tab was off, when nothing is read.
    @ObservationIgnored private var missedChanges = false
    @ObservationIgnored private var minder: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Artwork read at full size, by title and server address.
    @ObservationIgnored private var artwork: [String: LiveServer.Artwork] = [:]

    init(environment: LiveEnvironment = .live) {
        self.environment = environment
    }

    var channels: [LiveChannel] {
        followScope()
        return shown
    }
    var isFull: Bool { channels.count >= Self.maxChannels }

    func channel(_ id: String) -> LiveChannel? { channels.first { $0.id == id } }

    func contains(_ source: LiveSource) -> Bool { channel(for: source) != nil }

    /// The channel something already is. A person's channel may carry the
    /// server's own ID for them, which a cast card doesn't have and this
    /// device may have forgotten, so people are matched by number as well.
    func channel(for source: LiveSource) -> LiveChannel? {
        if let channel = channel(source.channelID) ?? channel(resolved(source).channelID) { return channel }
        guard case .person(let wanted, _) = source else { return nil }
        return channels.first { channel in
            if case .person(let id, _) = channel.source { id == wanted } else { false }
        }
    }

    /// Whose channels these are, for work that has to be sure they still are
    /// once it's done.
    var owner: LiveScope? {
        followScope()
        return scope
    }

    func status(_ id: String) -> Status { row(id).status }

    // MARK: Timetable

    /// Goes up when a channel's timetable changes for a reason other than
    /// time passing, so the guide knows to lay that row out again. Titles
    /// that come into reach as others end don't move it.
    func revision(_ id: String) -> Int { row(id).revision }

    /// What's on between any two moments, past or future. What the guide
    /// shows is worked out ahead, and anything further is worked out here.
    func programmes(_ id: String, from start: Date, to end: Date) -> [LiveProgramme] {
        let row = tended(id)
        let list = row.programmes
        if start < row.start || end > row.end, let timeline = row.timeline { return timeline.programmes(from: start, to: end) }
        let first = list.partition { $0.end > start }
        let last = list.partition { $0.start >= end }
        return first < last ? Array(list[first..<last]) : []
    }

    func programme(_ id: String, at date: Date = .now) -> LiveProgramme? {
        programmes(id, from: date, to: date.addingTimeInterval(1)).first { $0.isOn(at: date) }
    }

    /// What follows on the same channel, however long ago `programme` was on.
    /// If the channel has changed since, that's whatever is on as it ends,
    /// and never the same title over again while there's another.
    func programme(after programme: LiveProgramme) -> LiveProgramme? {
        let id = programme.channelID
        // A studio's turn from days ago isn't kept, so it rejoins the clock.
        guard let next = self.programme(id, at: programme.end) else { return self.programme(id) }
        var other = next
        for _ in 0..<3 where other.contentID == programme.contentID {
            other = self.programme(id, at: other.end) ?? next
        }
        // With one title there's nothing else to find: it follows itself.
        return other.contentID == programme.contentID ? next : other
    }

    /// The channel's row, noticing when it needs looking at.
    private func tended(_ id: String, now: Date = .now) -> Row {
        let row = row(id)
        if isOpen, isDue(row, now) {
            row.checkAt = now.addingTimeInterval(60)
            Task { if isAtWork { refresh(id) } }
        }
        return row
    }

    private func isDue(_ row: Row, _ now: Date) -> Bool {
        let isOutside = row.timeline != nil && (now < row.start || now > row.end)
        return row.task == nil && (now >= row.checkAt || (isOutside && row.checkAt.timeIntervalSince(now) > 60))
    }

    /// Whether Live may read anything: the page has been opened and the tab
    /// is still on. Turned off, it stops where it is.
    private var isAtWork: Bool {
        guard isOpen else { return false }
        if environment.isOn() { return true }
        rest()
        return false
    }

    /// The tab was turned on or off, here or through a sync. Turned off, what
    /// was still being read is dropped at once. Does nothing until Live has
    /// been used.
    static func tabChanged() {
        if isInUse, !shared.environment.isOn() { shared.rest() }
        LivePlaylistStore.tabChanged()
    }

    func rest() {
        if isOpen { missedChanges = true }
        isOpen = false
        minder?.cancel()
        endDraft()
        for row in rows.values {
            cancel(row)
            row.checkAt = .distantPast
        }
    }

    /// Looks at every channel once a minute while the page is up. A row with
    /// nothing to show is never asked for its titles, so nothing else would
    /// notice when it's time to try it again.
    private func mind() {
        minder?.cancel()
        minder = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, isAtWork else { return }
                refreshDue(at: .now)
            }
        }
    }

    func refreshDue(at now: Date, force: Bool = false) {
        followScope()
        guard isAtWork else { return }
        for channel in shown where force || isDue(row(channel.id), now) { refresh(channel.id, force: force) }
    }

    /// Loads what the guide needs. Saved line-ups show straight away.
    func pageAppeared() {
        isOpen = true
        observe()
        followScope()
        if document != document.withoutOldRemovals(now: .now) { saveDocument() }
        refreshDue(at: .now, force: missedChanges)
        missedChanges = false
        let channels = document.ordered.map(\.id)
        if let worker { Task { await worker.prune(keeping: channels) } }
        mind()
    }

    /// The page has gone. What's shown is kept, and looked at again when it's
    /// back.
    func pageDisappeared() { minder?.cancel() }

    func retry(_ id: String) {
        let row = row(id)
        if row.programmes.isEmpty, row.status != .loading { row.status = .loading }
        refresh(id, force: true)
    }

    /// The title couldn't play, so it's left out on this device for a day.
    /// Something else of about its length takes its place, which keeps the
    /// rest of the channel where it is on every other device.
    func couldNotPlay(_ programme: LiveProgramme) {
        followScope()
        for channel in shown {
            guard let row = rows[channel.id], var timeline = row.timeline,
                  timeline.pools.values.contains(where: { $0.contentIDs.contains(programme.contentID) }) else { continue }
            timeline.block(timeline.blocked.union([programme.contentID]))
            show(timeline, in: row)
        }
        if let worker { Task { await worker.block(programme.contentID) } }
    }

    // MARK: Changing channels

    @discardableResult
    func add(_ draft: LiveDraft, options: LiveOptions) -> LiveChannel? {
        followScope()
        guard let worker, draft.scope == scope, document.ordered.count < Self.maxChannels,
              !contains(draft.candidate.source) else { return nil }
        guard let plan = plan(draft, options) else { return nil }
        var timeline = renamed(plan.timeline, options), window: LiveWindow? = plan.window
        // A set-up left open for a while still starts a series in order from
        // its first episode.
        if LiveVariant(timeline.channel).mode == .inOrder, Date.now.timeIntervalSince(draft.openedAt) > 5 * 60 {
            var channel = timeline.channel
            channel.anchor = Self.wholeSecond()
            timeline = timeline.renamed(channel)
            window = nil
        }
        let channel = timeline.channel, row = row(channel.id)
        cancel(row)
        show(timeline, window, in: row, emptyStatus: draft.lineup?.isPlayable == true ? .allWatched : .empty)
        document.set(channel)
        publishChannels()
        saveDocument()
        let line = draft.lineup, marks = draft.marks
        endDraft()
        Task {
            if let line { await worker.adopt(line, for: channel.id, marks: marks) }
            followScope()
            if self.worker === worker { refresh(channel.id) }
        }
        return channel
    }

    /// Add to Live from a menu, without the set-up step.
    func quickAdd(_ candidate: LiveCandidate) async -> LiveChannel? {
        guard !isFull, !contains(candidate.source), let draft = try? await draft(for: candidate) else { return nil }
        defer { discard(draft) }
        // The tab can be turned off while it's read.
        guard draft.lineup?.isPlayable == true, environment.isOn() else { return nil }
        return add(draft, options: LiveOptions())
    }

    func update(_ id: String, options: LiveOptions) {
        guard let old = channel(id) else { return }
        let row = row(id)
        var channel = row.pending ?? old
        guard channel.options != options else { return }
        channel.options = options
        if row.pending != nil { return change(old, to: channel) }
        guard LiveVariant(channel) != LiveVariant(old) else {
            document.set(channel)
            publishChannels()
            saveDocument()
            if let timeline = row.timeline?.renamed(channel) {
                // Only Tonight's Film changes what the guide shows.
                if channel.options.tonightsFilm == old.options.tonightsFilm { row.timeline = timeline } else { show(timeline, in: row) }
            }
            if draft?.editing?.id == id { endDraft() }
            // A read under way is for the channel as it was, and would move
            // it to a place that's never saved.
            if row.task != nil { refresh(id) }
            return
        }
        if let draft, draft.editing?.id == id, let line = draft.lineup, let plan = plan(draft, options) {
            let timeline = renamed(plan.timeline, options), isPlayable = line.isPlayable, marks = draft.marks
            cancel(row)
            show(timeline, plan.window, in: row, emptyStatus: isPlayable ? .allWatched : .empty)
            document.set(timeline.channel)
            publishChannels()
            saveDocument()
            endDraft()
            guard let worker else { return }
            Task {
                await worker.adopt(line, for: id, marks: marks)
                followScope()
                if self.worker === worker { refresh(id) }
            }
        } else {
            change(old, to: channel)
        }
    }

    func remove(_ id: String) {
        guard channel(id) != nil else { return }
        document.remove(id)
        if let row = rows.removeValue(forKey: id) { cancel(row) }
        if let worker { Task { await worker.forget(id) } }
        publishChannels()
        saveDocument()
    }

    func move(_ id: String, by offset: Int) {
        followScope()
        var order = document.ordered.map(\.id)
        guard let index = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(index + offset) else { return }
        order.insert(order.remove(at: index), at: index + offset)
        document.setOrder(order)
        publishChannels()
        saveDocument()
    }

    /// A new order once what's on has finished. A series in order has only
    /// the one, so it keeps it.
    func shuffleAgain(_ id: String) {
        guard let old = channel(id) else { return }
        let row = row(id)
        var channel = row.pending ?? old
        guard LiveVariant(channel).mode != .inOrder else { return }
        channel.seed = environment.seed()
        // Another seed deals a studio's series into other sets, which have to
        // be read first.
        // Thousands of titles take a moment to sort, which is the worker's too.
        guard row.pending == nil, channel.rotation == nil, let timeline = row.timeline,
              timeline.pools.values.allSatisfy({ $0.titles.count <= Self.shufflesHere }) else {
            channel.anchor = Self.wholeSecond()
            change(old, to: channel)
            return
        }
        let shuffled = timeline.following(channel, pools: timeline.pools.mapValues { $0.shuffled(channel.seed) }, now: Self.seconds())
        cancel(row)
        document.set(shuffled.channel)
        publishChannels()
        saveDocument()
        show(shuffled, in: row)
        refresh(id)
    }

    /// Works out a change that needs reading first. The old timetable stays
    /// up until the new one is ready, and stays for good if it can't be read.
    private func change(_ old: LiveChannel, to channel: LiveChannel) {
        guard let worker else { return }
        let row = row(old.id)
        cancel(row)
        row.pending = channel
        let token = row.token
        row.task = Task {
            let reading: LiveReading?
            do {
                reading = try await worker.changed(old, to: channel, showing: row.timeline)
            } catch {
                guard isCurrent(row, token) else { return }
                let force = row.refreshNext ?? false
                cancel(row)
                return refresh(old.id, force: force)
            }
            guard isCurrent(row, token) else { return }
            let force = row.refreshNext
            cancel(row)
            document.set(reading?.timeline?.channel ?? channel)
            publishChannels()
            saveDocument()
            if let reading { show(reading, in: row) }
            if reading == nil || force != nil { refresh(old.id, force: force ?? false) }
        }
    }

    // MARK: Setting up

    func draft(for candidate: LiveCandidate) async throws -> LiveDraft {
        let source = resolved(candidate.source)
        let candidate = source == candidate.source ? candidate
            : LiveCandidate(source: source, name: candidate.name, posters: candidate.posters, photo: candidate.photo, count: candidate.count,
                            contents: candidate.contents)
        let channel = LiveChannel(source: source, sourceName: candidate.name, seed: environment.seed(), anchor: Self.wholeSecond())
        return try await draft(candidate, channel, isNew: true)
    }

    func draft(editing channel: LiveChannel) async throws -> LiveDraft {
        try await draft(LiveCandidate(source: channel.source, name: channel.sourceName), channel, isNew: false)
    }

    private func draft(_ candidate: LiveCandidate, _ channel: LiveChannel, isNew: Bool) async throws -> LiveDraft {
        followScope()
        guard let worker else { throw HTTPError.requestIdentityChanged }
        let showing = isNew ? nil : rows[channel.id]?.timeline
        var draft = try await worker.draft(candidate, channel: channel, isNew: isNew, showing: showing, now: Self.wholeSecond())
        try Task.checkCancellation()
        followScope()
        guard self.worker === worker else { throw HTTPError.requestIdentityChanged }
        draft.scope = worker.scope
        endDraft()
        self.draft = draft
        return draft
    }

    private func endDraft() { draft = nil }

    /// The set-up closed. One that's been opened since stays.
    func discard(_ draft: LiveDraft) {
        if self.draft?.id == draft.id, self.draft?.openedAt == draft.openedAt { endDraft() }
    }

    /// What a draft would play from now with these options, for the line-up.
    /// Saving it gives the same titles the same times. Empty when Unwatched
    /// Only leaves nothing.
    func preview(_ draft: LiveDraft, options: LiveOptions, limit: Int = 60) -> [LiveProgramme] {
        let now = Date.now
        return Array((plan(draft, options)?.programmes ?? []).drop { $0.end <= now }.prefix(limit)).marked(options.tonightsFilm)
    }

    /// The channel these options would make. An edited one follows what's on,
    /// so once that has ended it's worked out again from what's on now.
    private func plan(_ draft: LiveDraft, _ options: LiveOptions) -> LiveDraft.Plan? {
        let variant = LiveVariant(isSeries: draft.candidate.source.kind == .series, options: options)
        let latest = self.draft.flatMap { $0.id == draft.id && $0.openedAt == draft.openedAt ? $0 : nil } ?? draft
        guard let known = latest.plans[variant] else { return nil }
        guard let editing = draft.editing, variant != LiveVariant(editing), let ends = known.timeline.kept.last?.end, ends <= .now,
              let showing = rows[editing.id]?.timeline else { return known }
        var channel = showing.channel
        channel.options = known.timeline.channel.options
        let plan = LiveDraft.Plan(showing.following(channel, pools: known.timeline.pools, now: Self.seconds()), now: .now)
        self.draft?.plans[variant] = plan
        return plan
    }

    private func renamed(_ timeline: LiveTimeline, _ options: LiveOptions) -> LiveTimeline {
        guard timeline.channel.options != options else { return timeline }
        var channel = timeline.channel
        channel.options = options
        return timeline.renamed(channel)
    }

    // MARK: Following the account

    /// Picks up a server or profile switch. Another profile's channels are
    /// never shown.
    private func followScope() {
        let current = environment.scope()
        guard current != scope else { return }
        for row in rows.values { cancel(row) }
        rows = [:]
        artwork = [:]
        endDraft()
        scope = current
        worker = current.map { LiveWorker(scope: $0, server: environment.server, disk: environment.disk) }
        readDocument()
    }

    private func readDocument() {
        document = scope.flatMap(environment.load).flatMap(LiveChannelsDocument.decoded) ?? LiveChannelsDocument()
        publishChannels()
    }

    private func publishChannels() {
        let list = Array(document.ordered.prefix(Self.maxChannels))
        if list != shown { shown = list }
        // One that has moved past the ten starts afresh if it comes back, as
        // it can be edited meanwhile.
        for (id, row) in rows where !list.contains(where: { $0.id == id }) {
            cancel(row)
            rows[id] = nil
        }
        // New here, or waiting behind the first ten until now.
        let new = list.filter { rows[$0.id] == nil }
        if !new.isEmpty, isAtWork { for channel in new { refresh(channel.id) } }
    }

    private func saveDocument() {
        guard let scope else { return }
        document = document.withoutOldRemovals(now: .now)
        if let data = document.encoded, data != environment.load(scope) { environment.save(data, scope) }
    }

    /// Called after a sync wrote new preferences and after a profile was
    /// removed. Does nothing until Live has been used.
    static func channelsChangedElsewhere() {
        if isInUse { shared.reloadChannels() }
    }

    func reloadChannels() {
        followScope()
        let before = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) }), known = Set(document.ordered.map(\.id))
        readDocument()
        let kept = Set(document.ordered.map(\.id))
        for (id, row) in rows where !kept.contains(id) {
            cancel(row)
            rows[id] = nil
        }
        // Removed on another device, whether or not they had a row here.
        for id in known.subtracting(kept) { if let worker { Task { await worker.forget(id) } } }
        for channel in shown {
            guard let old = before[channel.id], old != channel, let row = rows[channel.id] else { continue }
            if old.seed == channel.seed, LiveVariant(old) == LiveVariant(channel), old.rotation == channel.rotation,
               let timeline = row.timeline?.renamed(channel) {
                // Another device's place takes over at once, so both show the
                // same.
                show(timeline, in: row)
            } else {
                row.timeline = nil
            }
            cancel(row)
            row.checkAt = .distantPast
            if isAtWork { refresh(channel.id) }
        }
    }

    /// Jellyfin's numeric person ID only works on the device that made it, so
    /// a channel takes the ID it stands for.
    private func resolved(_ source: LiveSource) -> LiveSource {
        guard case .person(let id, nil) = source, let scope else { return source }
        return LiveLibraryReader.person(id: id, server: scope.server, profile: scope.profile)
    }

    // MARK: Rows

    private func row(_ id: String) -> Row {
        followScope()
        if let row = rows[id] { return row }
        let row = Row()
        rows[id] = row
        return row
    }

    /// Drops whatever the row is waiting for.
    private func cancel(_ row: Row) {
        row.token += 1
        row.task?.cancel()
        row.task = nil
        row.pending = nil
        row.refreshNext = nil
    }

    /// Whether work that has just come back is still wanted. A profile switch
    /// is only noticed when someone looks, so this looks.
    private func isCurrent(_ row: Row, _ token: Int) -> Bool {
        followScope()
        return row.token == token && environment.isOn()
    }

    private func refresh(_ id: String, force: Bool = false) {
        guard let channel = channel(id), let worker else { return }
        let row = row(id)
        // The viewer's own change comes first, or this would undo it.
        if row.pending != nil {
            row.refreshNext = force || row.refreshNext == true
            return
        }
        cancel(row)
        let token = row.token
        let movedAt = Date(timeIntervalSince1970: Double(document.channels[id]?.movedAt ?? 0) / 1000)
        row.task = Task {
            if row.timeline == nil, let saved = await worker.saved(channel) {
                guard isCurrent(row, token) else { return }
                show(saved, in: row)
            }
            let reading = await worker.refresh(channel, showing: row.timeline, movedAt: movedAt, force: force)
            guard isCurrent(row, token) else { return }
            guard let reading else {
                row.task = nil
                return
            }
            // Its titles changed, so it carries on from a new place, which
            // the viewer's other devices need as well.
            if let moved = reading.timeline?.channel, moved != channel, self.channel(id) == channel {
                document.move(moved)
                publishChannels()
                saveDocument()
            }
            show(reading, in: row)
            await showLogos(for: channel, in: row, token: token, worker: worker)
            if isCurrent(row, token) { row.task = nil }
        }
    }

    private func show(_ reading: LiveReading, in row: Row) {
        row.checkAt = reading.checkAt
        if let timeline = reading.timeline, reading.status == .ready {
            show(timeline, reading.window, in: row)
            return
        }
        row.timeline = nil
        if !row.programmes.isEmpty {
            row.programmes = []
            row.revision += 1
        }
        if row.status != reading.status { row.status = reading.status }
    }

    /// `window` is one worked out already, with Tonight's Film marked.
    private func show(_ timeline: LiveTimeline, _ window: LiveWindow? = nil, in row: Row, emptyStatus: Status) {
        if var window, !timeline.isEmpty {
            window.programmes = window.programmes.marked(timeline.channel.options.tonightsFilm)
            show(timeline, window, in: row)
        } else {
            show(timeline, in: row, emptyStatus: emptyStatus)
        }
    }

    private func show(_ timeline: LiveTimeline, in row: Row, emptyStatus: Status = .empty) {
        guard !timeline.isEmpty else {
            row.checkAt = .distantPast
            show(LiveReading(status: emptyStatus, checkAt: .distantPast), in: row)
            return
        }
        show(timeline, LiveWindow(timeline, now: .now), in: row)
    }

    private func show(_ timeline: LiveTimeline, _ window: LiveWindow, in row: Row) {
        row.timeline = timeline
        // New links for the same titles, and titles coming into reach at the
        // far end, aren't worth a new layout.
        let isSame = row.programmes.agrees(with: window.programmes)
        row.start = window.start
        row.end = window.end
        if row.programmes != window.programmes { row.programmes = window.programmes }
        if !isSame { row.revision += 1 }
        if row.status != .ready { row.status = .ready }
    }

    /// Fills in logos for channels whose lists have none: what's on and next
    /// first, then the rest of what the guide shows.
    private func showLogos(for channel: LiveChannel, in row: Row, token: Int, worker: LiveWorker) async {
        var waiting = await worker.titlesNeedingLogos(channel, row.programmes)[...]
        var size = 2
        while !waiting.isEmpty, isCurrent(row, token) {
            let found = await worker.readLogos(Array(waiting.prefix(size)), for: channel.id)
            waiting = waiting.dropFirst(size)
            size = 8
            guard isCurrent(row, token), !found.isEmpty else { break }
            // Only what a logo was found for, and only in place: the
            // timetable itself hasn't changed.
            let logos = found.filter { $0.value.logoURL != nil }
            guard !logos.isEmpty else { continue }
            row.timeline?.apply(logos)
            row.programmes = row.programmes.map { $0.filled(from: logos) }
        }
        await worker.saveLineup(channel.id)
    }

    // MARK: Artwork

    /// The title's poster and background at the sizes its own page has, read
    /// once. What it was listed with stands in when they can't be read, and
    /// is tried again next time.
    func artwork(of title: LiveTitle) async -> LiveServer.Artwork {
        let listed = title.listedArtwork
        guard listed.poster != nil || listed.backdrop != nil else { return listed }
        followScope()
        let key = title.id + "|" + ServerRegistry.shared.activeServerRoute
        if let known = artwork[key], [known.poster, known.backdrop].compactMap({ $0.flatMap(SiloAPICompatibility.artworkExpiry) })
            .allSatisfy({ $0 > .now.addingTimeInterval(60) }) {
            return known
        }
        let scope = scope, server = environment.server
        do {
            let read = try await server.artwork(title, server.signIn(for: scope))
            guard scope == self.scope else { return listed }
            artwork[key] = read
            return read
        } catch {
            return listed
        }
    }

    // MARK: Changes from outside

    /// Only once the page has been opened.
    private func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ change: @escaping @MainActor @Sendable (LiveStore, Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                nonisolated(unsafe) let notification = notification
                MainActor.assumeIsolated { if let self { change(self, notification) } }
            })
        }
        observe(.watchedMarkDidChange) { store, notification in
            // A mark that can't say whose it is could be another profile's.
            guard let mark = notification.object as? WatchedMarkChange, let server = mark.serverId, let profile = mark.profileId else { return }
            store.setWatched(mark.contentId, mark.played, by: LiveScope(server: server, profile: profile))
        }
        // Tonight's Film goes by the device's own evening, and a new time puts
        // the channel somewhere else.
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            observe(name) { store, _ in store.clockChanged() }
        }
    }

    /// A mark the server has taken, from anywhere in Vivid. While the tab is
    /// on it's kept for a few days, as Home's studio index won't have it yet.
    nonisolated static func markMade(_ contentID: String, watched: Bool, server: String, profile: String) {
        let tab = "vivid.mobile.showLiveTab.profile." + Data("\(server)|\(profile)".utf8).base64EncodedString()
        guard UserDefaults.standard.bool(forKey: tab) else { return }
        LiveDiskCache.shared.noteMark(contentID, watched: watched, LiveScope(server: server, profile: profile))
    }

    private func setWatched(_ contentID: String, _ watched: Bool, by owner: LiveScope) {
        followScope()
        // Someone else's title, though this profile may have it too.
        guard owner == scope, isAtWork, let worker else { return }
        let channels = shown
        Task {
            let changed = await worker.setWatched(contentID, watched, in: channels)
            followScope()
            guard self.worker === worker, isAtWork else { return }
            // Not only the ones it leaves: an episode that's no longer
            // watched may have to hide its words again.
            for id in changed { refresh(id) }
        }
    }

    private func clockChanged() {
        followScope()
        guard isAtWork else { return }
        for channel in shown {
            let row = row(channel.id)
            if let timeline = row.timeline { show(timeline, in: row) }
            refresh(channel.id)
        }
    }

    // MARK: Time

    private static func seconds() -> Int { Int(Date.now.timeIntervalSince1970) }

    private static func wholeSecond() -> Date { Date(timeIntervalSince1970: TimeInterval(seconds())) }
}

private extension Array where Element == LiveProgramme {
    /// Whether two stretches show the same where they overlap.
    func agrees(with other: [LiveProgramme]) -> Bool {
        guard let first = first, let last = last, let start = other.first, let end = other.last else { return isEmpty && other.isEmpty }
        let mine = filter { $0.start >= start.start && $0.start <= end.start }, theirs = other.filter { $0.start >= first.start && $0.start <= last.start }
        return !mine.isEmpty && mine.count == theirs.count && zip(mine, theirs).allSatisfy { lhs, rhs in
            lhs.start == rhs.start && lhs.end == rhs.end && lhs.contentID == rhs.contentID && lhs.isTonightsFilm == rhs.isTonightsFilm
                && lhs.title.title == rhs.title.title && lhs.episode?.title == rhs.episode?.title
                && lhs.title.isWatched == rhs.title.isWatched && lhs.episode?.isWatched == rhs.episode?.isWatched
        }
    }

    /// The first index `isPast` holds from, in a list in time order.
    func partition(_ isPast: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if isPast(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
