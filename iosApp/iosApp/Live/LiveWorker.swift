import Foundation

/// What reading a channel came to.
struct LiveReading: Sendable {
    var status: LiveStore.Status
    var timeline: LiveTimeline?
    var window = LiveWindow()
    /// When the channel next needs looking at.
    var checkAt: Date
}

/// A stretch of a timetable worked out ahead, so reading it costs nothing.
struct LiveWindow: Sendable {
    /// Three hours past what any guide asks for, and made again two hours
    /// later, so a guide never has to work one out itself.
    static let ahead: TimeInterval = Double(LiveStore.hoursAsked + 3) * 3600
    static let renewal: TimeInterval = 2 * 3600
    static let behind: TimeInterval = 2 * 3600

    var start = Date.distantPast
    var end = Date.distantPast
    var programmes: [LiveProgramme] = []

    init() {}

    init(_ timeline: LiveTimeline, now: Date) {
        start = now.addingTimeInterval(-Self.behind)
        end = now.addingTimeInterval(Self.ahead)
        programmes = timeline.programmes(from: start, to: end)
    }
}

/// Reads line-ups and works out timetables for one server and profile, away
/// from the main actor.
actor LiveWorker {
    /// Line-ups are read again once a day, and every two hours when what's
    /// been watched decides what plays, as another app may have watched it.
    private static func refreshInterval(_ channel: LiveChannel) -> TimeInterval {
        channel.options.unwatchedOnly ? 2 * 3600 : 24 * 3600
    }
    /// After a failure, and before Silo's signed artwork links expire.
    static let retryDelay: TimeInterval = 5 * 60
    static let artworkLead: TimeInterval = 15 * 60
    /// Between looks for a set with something left to play.
    static let searchDelay: TimeInterval = 30
    /// A title that couldn't play is left out this long on this device.
    static let blockedFor: TimeInterval = 24 * 3600
    /// Films without a length that get their own read each time a line-up is
    /// read. The rest wait for the next one.
    static let lengthReads = 12
    static let detailLifetime: TimeInterval = 7 * 24 * 3600
    /// How long the episodes of series whose turn has passed are kept.
    static let restingEpisodes: TimeInterval = 3 * 24 * 3600
    static let indexRead: TimeInterval = 3600

    let scope: LiveScope
    private let server: LiveServer
    private let disk: LiveDiskCache
    private var lineups: [String: LiveLineup] = [:]
    private var blocked: [String: Date]?
    /// Channels that have been removed, so a read still under way doesn't
    /// put their line-ups back.
    private var forgotten: Set<String> = []
    /// The latest watched marks, for a read that began before them. Its
    /// answer may be older than they are.
    private var marks: [Mark] = []
    private var markCount = 0

    private struct Mark {
        /// Its place in the order they were made.
        let made: Int
        /// When it was last told, which is later for a season, once it's
        /// known which one it was.
        var told: Int
        let contentID: String
        let watched: Bool
        /// Set when it was a whole season.
        var season: (series: String, number: Int)?
    }

    init(scope: LiveScope, server: LiveServer, disk: LiveDiskCache) {
        self.scope = scope
        self.server = server
        self.disk = disk
    }

    // MARK: Channels

    /// The channel from its saved line-up alone. Nil when that isn't enough
    /// to say what's on now.
    func saved(_ channel: LiveChannel, now: Date = Date()) async -> LiveReading? {
        guard let line = await lineup(channel.id) else { return nil }
        var timeline = timeline(channel, line, now: now)
        guard !Self.isBehind(timeline, channel) else { return nil }
        timeline.block(await blockedNow(now))
        let reading = reading(timeline, line: line, now: now)
        return reading.window.programmes.contains { $0.isOn(at: now) } ? reading : nil
    }

    /// Brings a channel up to date, reading the server only for what's
    /// missing, old or no longer matches the channel's synced place. Nil when
    /// it was cancelled. The timeline's channel differs from `channel` when
    /// its titles changed and it carries on from a new place.
    func refresh(_ channel: LiveChannel, showing: LiveTimeline?, movedAt: Date = .distantPast, force: Bool = false,
                 now: Date = Date()) async -> LiveReading? {
        forgotten.remove(channel.id)
        var seen = markCount
        let known = await lineup(channel.id)
        // What's on by the titles known so far, for any new ones to follow.
        let before = showing?.renamed(channel) ?? known.map { timeline(channel, $0, now: now) }
        do {
            // Once is enough: two devices may never see quite the same titles.
            let isBehind = before.map { Self.isBehind($0, channel) } ?? false
            let catchesUp = isBehind && (known.map { $0.titlesReadAt < movedAt } ?? true)
            var line: LiveLineup
            var channel = channel
            if let known, !force, !catchesUp, !needsTitles(known, channel, now: now) {
                line = known
            } else {
                line = try await readTitles(channel.source, previous: known, now: now)
            }
            let suits = Self.takesTurns(&channel, line, now: now)
            var (pools, isPartial) = try await loadedPools(&line, channel, force: force || catchesUp, now: now)
            while mark(&line, since: &seen) { (pools, isPartial) = try await loadedPools(&line, channel, force: false, now: now) }
            try Task.checkCancellation()
            let seconds = Int(now.timeIntervalSince1970)
            var timeline: LiveTimeline
            if let before, !before.isEmpty {
                timeline = suits ? before.changing(to: pools, now: seconds) : before.handingOver(to: channel, pools: pools, now: seconds)
            } else {
                timeline = LiveTimeline(channel, pools: pools, remembering: line.programmes(in: channel.handover, channelID: channel.id))
            }
            line.keepLeaving(timeline.kept, in: timeline.channel.handover)
            if line != known { keep(line, for: channel.id) }
            timeline.block(await blockedNow(now))
            return Task.isCancelled ? nil : reading(timeline, line: line, isPartial: isPartial, now: now)
        } catch {
            if Task.isCancelled || error is CancellationError { return nil }
            return await failed(channel, error, known: known, before: before, now: now)
        }
    }

    /// A studio that has grown past what plays at once, or shrunk a long way
    /// back, begins taking turns or stops. True when it goes on as it was.
    private static func takesTurns(_ channel: inout LiveChannel, _ line: LiveLineup, now: Date) -> Bool {
        let rotation = channel.source.kind == .series ? nil : channel.rotation
        if rotation?.suits(line.titles) ?? (LiveRotation(line.titles) == nil) { return true }
        channel.rotation = LiveRotation(line.titles)
        channel.anchor = now
        return false
    }

    private func failed(_ channel: LiveChannel, _ error: Error, known: LiveLineup?, before: LiveTimeline?, now: Date) async -> LiveReading {
        let retry = now.addingTimeInterval(Self.retryDelay)
        if LiveLibraryReader.isGone(error) {
            // The titles it last had may be gone as well. If it comes back,
            // the clock says where it has got to.
            drop(channel.id)
            return LiveReading(status: .unavailable, checkAt: retry)
        }
        // Its titles aren't shown while the server keeps the account out, but
        // they're all still there when it's let in again.
        if LiveLibraryReader.isRestricted(error) { return LiveReading(status: .unavailable, checkAt: retry) }
        guard let known, var timeline = before else { return LiveReading(status: .failed, checkAt: retry) }
        timeline.block(await blockedNow(now))
        var reading = reading(timeline, line: known, now: now)
        // The titles are known, but not the ones on now.
        if reading.status == .ready, !reading.window.programmes.contains(where: { $0.isOn(at: now) }) { reading.status = .failed }
        reading.checkAt = retry
        return reading
    }

    /// The channel as its saved line-up has it.
    private func timeline(_ channel: LiveChannel, _ line: LiveLineup, now: Date) -> LiveTimeline {
        LiveTimeline(channel, pools: pools(line, channel, now: now), remembering: line.programmes(in: channel.handover, channelID: channel.id))
    }

    /// `isPartial` when there are more sets to look through for something to
    /// play. The rest wait for the next look, soon after.
    private func reading(_ timeline: LiveTimeline, line: LiveLineup, isPartial: Bool = false, now: Date) -> LiveReading {
        let soon = now.addingTimeInterval(Self.searchDelay)
        if isPartial, timeline.isEmpty { return LiveReading(status: .loading, checkAt: soon) }
        let again = line.titlesReadAt.addingTimeInterval(Self.refreshInterval(timeline.channel))
        guard !timeline.isEmpty else {
            let isWatched = timeline.channel.options.unwatchedOnly && line.isPlayable
            return LiveReading(status: isWatched ? .allWatched : .empty, checkAt: again)
        }
        let window = LiveWindow(timeline, now: now)
        let short = now.addingTimeInterval(LiveWindow.renewal)
        if isPartial { return LiveReading(status: .ready, timeline: timeline, window: window, checkAt: soon) }
        let next = min(short, again, Self.artworkEnds(window) ?? short)
        return LiveReading(status: .ready, timeline: timeline, window: window, checkAt: max(next, now.addingTimeInterval(Self.retryDelay)))
    }

    /// The channel's synced place was worked out for titles this device
    /// hasn't seen yet.
    private static func isBehind(_ timeline: LiveTimeline, _ channel: LiveChannel) -> Bool {
        timeline.pools.contains { set, pool in
            channel.positions[set]?.lineup.map { $0 != pool.fingerprint } ?? false
        }
    }

    /// Fifteen minutes before the first signed link in the window stops
    /// working. Only what it shows is checked, not the whole library.
    private static func artworkEnds(_ window: LiveWindow) -> Date? {
        let titles = Dictionary(window.programmes.map { ($0.title.id, $0.title) }) { first, _ in first }.values
        let links = titles.flatMap { [$0.posterURL, $0.backdropURL, $0.logoURL] }
        return links.compactMap { $0.flatMap(SiloAPICompatibility.artworkExpiry) }.min()?.addingTimeInterval(-artworkLead)
    }

    private func needsTitles(_ line: LiveLineup, _ channel: LiveChannel, now: Date) -> Bool {
        let age = now.timeIntervalSince(line.titlesReadAt)
        if age < 0 || age >= Self.refreshInterval(channel) { return true }
        // Links read a moment ago that are already ending would only be read
        // again and again.
        guard age > Self.retryDelay else { return false }
        let links = line.titles.flatMap { [$0.posterURL, $0.backdropURL, $0.logoURL] }.prefix(60)
        let ends = links.compactMap { $0.flatMap(SiloAPICompatibility.artworkExpiry) }.min()
        return ends.map { $0 <= now.addingTimeInterval(Self.artworkLead) } ?? false
    }

    // MARK: Changing

    /// The channel with other options or another seed, with what's on now
    /// playing out first. Nil when its titles aren't known, so there's nothing
    /// on to follow.
    func changed(_ old: LiveChannel, to channel: LiveChannel, showing: LiveTimeline?, now: Date = Date()) async throws -> LiveReading? {
        var seen = markCount
        guard var line = await lineup(old.id) else { return nil }
        let seconds = Int(now.timeIntervalSince1970)
        let before = showing ?? timeline(old, line, now: now)
        var (pools, isPartial) = try await loadedPools(&line, channel, force: false, now: now)
        while mark(&line, since: &seen) { (pools, isPartial) = try await loadedPools(&line, channel, force: false, now: now) }
        try Task.checkCancellation()
        keep(line, for: channel.id)
        var timeline = before.following(channel, pools: pools, now: seconds)
        timeline.block(await blockedNow(now))
        return reading(timeline, line: line, isPartial: isPartial, now: now)
    }

    // MARK: Line-ups

    private func lineup(_ channelID: String) async -> LiveLineup? {
        if let line = lineups[channelID] { return line }
        let saved = await disk.readLineup(channelID, scope)
        if let line = lineups[channelID] { return line }
        lineups[channelID] = saved
        return saved
    }

    /// A channel being added or edited, with the line-up from its set-up and
    /// how many marks that had seen.
    func adopt(_ line: LiveLineup, for channelID: String, marks seen: Int) {
        var line = line, seen = seen
        _ = mark(&line, since: &seen)
        forgotten.remove(channelID)
        keep(line, for: channelID)
    }

    private func keep(_ line: LiveLineup, for channelID: String) {
        guard !forgotten.contains(channelID) else { return }
        lineups[channelID] = line
        disk.writeLineup(line, channelID, scope)
    }

    /// The channel has been removed, here or on another device.
    func forget(_ channelID: String) {
        forgotten.insert(channelID)
        drop(channelID)
    }

    private func drop(_ channelID: String) {
        lineups[channelID] = nil
        disk.remove(channelID, scope)
    }

    /// Clears out line-ups left by channels removed while Vivid was closed.
    func prune(keeping channelIDs: [String]) { disk.removeAll(scope, except: channelIDs) }

    private func readTitles(_ source: LiveSource, previous: LiveLineup?, now: Date) async throws -> LiveLineup {
        let auth = try await server.signIn(for: scope)
        let listing = try await server.listing(source, auth)
        // A studio's titles come from Home's index, which follows the profile
        // in use rather than the one this began under.
        _ = try await server.signIn(for: scope)
        var line = LiveLineup(titlesReadAt: now)
        line.titles = listing.titles
        line.listedSeries = Set(listing.episodes.keys)
        let listed = Set(listing.titles.map(\.id))
        if let previous {
            line.episodes = previous.episodes.filter { listed.contains($0.key) }
            line.episodesReadAt = previous.episodesReadAt.filter { listed.contains($0.key) }
            line.seasons = previous.seasons.filter { listed.contains($0.key) }
            line.details = previous.details.filter { listed.contains($0.key) && now.timeIntervalSince($0.value.readAt) < Self.detailLifetime }
        }
        line.episodes.merge(listing.episodes) { _, new in new }
        // Home's index is read once a day, over anything up to an hour, so
        // what has been marked since is made again.
        if let readAt = listing.watchedAsOf {
            let marks = await disk.readMarks(scope).filter { $0.value.at.timeIntervalSince(readAt) > -Self.indexRead }
            for index in line.titles.indices {
                if let mark = marks[line.titles[index].id] { line.titles[index].isWatched = mark.watched }
            }
        }
        // The other way round, its episodes are read again to find out.
        for index in line.titles.indices where line.titles[index].isWatched {
            if line.episodes[line.titles[index].id]?.contains(where: { !$0.isWatched }) == true { line.titles[index].isWatched = false }
        }
        line.applyDetails()
        // The length of films the list sent without one. One that still has
        // none is left out of the channel.
        let missing = line.titles.filter { $0.kind == .movie && $0.seconds == nil && line.details[$0.id] == nil }
            .prefix(Self.lengthReads).map(\.id)
        if !missing.isEmpty {
            line.details.merge(await details(of: missing, auth: auth, now: now)) { _, new in new }
            line.applyDetails()
        }
        try Task.checkCancellation()
        return line
    }

    private func pools(_ line: LiveLineup, _ channel: LiveChannel, variant: LiveVariant? = nil, sets: Set<Int>? = nil, now: Date) -> [Int: LivePool] {
        var pools: [Int: LivePool] = [:]
        for set in sets ?? Self.sets(channel, now: now) {
            // Half a set would give other titles than the whole one.
            var playing = channel
            playing.options.unwatchedOnly = (variant ?? LiveVariant(channel)).unwatchedOnly
            guard Self.series(in: line, playing, sets: [set]).allSatisfy({ line.episodes[$0] != nil }) else { continue }
            pools[set] = LivePool(line, variant: variant ?? LiveVariant(channel), seed: channel.seed, rotation: channel.rotation, set: set)
        }
        return pools
    }

    /// The series whose episodes these sets need. With Unwatched Only a
    /// finished one plays nothing, so it isn't read. In a channel small
    /// enough to play all at once it's read a first time all the same, as a
    /// server can call one watched that has episodes left.
    private static func series(in line: LiveLineup, _ channel: LiveChannel, sets: Set<Int>, everything: Bool = false) -> [String] {
        let own = channel.rotation?.sets(for: line.titles, seed: channel.seed)
        return line.titles.filter { title in
            let isFinished = channel.options.unwatchedOnly && title.isWatched && (channel.rotation != nil || line.episodes[title.id] != nil)
            guard title.kind == .series, everything || !isFinished else { return false }
            return own.map { sets.contains($0[title.id] ?? 0) } ?? true
        }.map(\.id)
    }

    private static func sets(_ channel: LiveChannel, now: Date, isEmpty: (Int) -> Bool = { _ in false }) -> Set<Int> {
        LiveTimeline.sets(channel, from: now, to: now.addingTimeInterval(LiveWindow.ahead), isEmpty: isEmpty)
    }

    /// The sets on now and next, with their series' episodes read. A set that
    /// turns out to have nothing to play brings in the one that stands in,
    /// but never more than two sets' worth of reading in one go: a studio
    /// watched nearly to the end is looked through a little at a time.
    private func loadedPools(_ line: inout LiveLineup, _ channel: LiveChannel, everything: Bool = false, force: Bool,
                             now: Date) async throws -> (pools: [Int: LivePool], isPartial: Bool) {
        var loaded: [Int: LivePool] = [:]
        var read = 0, isPartial = false
        while true {
            let sets = Self.sets(channel, now: now) { loaded[$0]?.isEmpty == true }.subtracting(loaded.keys)
            guard !sets.isEmpty else { break }
            let due = Self.due(line, Self.series(in: line, channel, sets: sets, everything: everything),
                               after: Self.refreshInterval(channel), force: force, now: now)
            read += due.count
            if !loaded.isEmpty, read > LiveRotation.seriesLimit {
                isPartial = true
                break
            }
            try await readEpisodes(&line, of: due, force: force, now: now)
            line.followEpisodes()
            let made = pools(line, channel, sets: sets, now: now)
            guard !made.isEmpty else { break }
            loaded.merge(made) { _, new in new }
        }
        if channel.rotation != nil {
            let old = line.episodesReadAt.filter { now.timeIntervalSince($0.value) > Self.restingEpisodes }.keys
            for series in old {
                line.episodes[series] = nil
                line.seasons[series] = nil
                line.episodesReadAt[series] = nil
            }
        }
        return (loaded, isPartial)
    }

    private static func due(_ line: LiveLineup, _ series: [String], after age: TimeInterval, force: Bool, now: Date) -> [String] {
        series.filter { id in
            guard !line.listedSeries.contains(id) else { return false }
            guard !force, line.episodes[id] != nil, let readAt = line.episodesReadAt[id] else { return true }
            return now.timeIntervalSince(readAt) >= age || readAt > now
        }
    }

    /// Any series that fails fails the whole read, so a channel never quietly
    /// loses part of its library.
    private func readEpisodes(_ line: inout LiveLineup, of due: [String], force: Bool, now: Date) async throws {
        guard !due.isEmpty else { return }
        let server = server, auth = try await server.signIn(for: scope)
        try await withThrowingTaskGroup(of: (String, LiveServer.SeriesEpisodes).self) { group in
            for id in due {
                let known = line.episodes[id].map { LiveServer.SeriesEpisodes(episodes: $0, seasons: line.seasons[id] ?? []) }
                group.addTask { (id, try await server.episodes(id, force ? nil : known, auth)) }
            }
            for try await (id, read) in group {
                line.episodes[id] = read.episodes
                line.seasons[id] = read.seasons
                line.episodesReadAt[id] = now
            }
        }
    }

    private func details(of ids: [String], auth: LiveServer.Auth?, now: Date) async -> [String: LiveTitleDetail] {
        let server = server
        return await withTaskGroup(of: (String, LiveTitleDetail?).self) { group in
            for id in ids {
                group.addTask {
                    let title = try? await server.title(id, auth)
                    return (id, title.map { LiveTitleDetail(seconds: $0.seconds, logoURL: $0.logoURL, readAt: now) })
                }
            }
            var details: [String: LiveTitleDetail] = [:]
            for await (id, detail) in group { details[id] = detail }
            return details
        }
    }

    // MARK: Logos

    /// Titles in the timetable still without a logo, soonest first. Home's
    /// studio index holds none, and neither do lists from Silo servers
    /// before v2, so those channels read each title they show once a week.
    func titlesNeedingLogos(_ channel: LiveChannel, _ programmes: [LiveProgramme], now: Date = Date()) async -> [String] {
        guard let line = await lineup(channel.id) else { return [] }
        let hasLogos = line.titles.contains { $0.logoURL != nil && line.details[$0.id]?.logoURL == nil }
        guard channel.source.kind == .studio || !hasLogos else { return [] }
        var seen = Set<String>()
        return programmes.filter { $0.end > now && $0.title.logoURL == nil && line.details[$0.title.id] == nil }
            .map(\.title.id).filter { seen.insert($0).inserted }
    }

    /// `saveLineup` saves them once the last are in.
    func readLogos(_ ids: [String], for channelID: String, now: Date = Date()) async -> [String: LiveTitleDetail] {
        guard let auth = try? await server.signIn(for: scope) else { return [:] }
        let found = await details(of: ids, auth: auth, now: now)
        guard !found.isEmpty, var line = await lineup(channelID) else { return found }
        line.details.merge(found) { _, new in new }
        line.applyDetails()
        if !forgotten.contains(channelID) { lineups[channelID] = line }
        return found
    }

    func saveLineup(_ channelID: String) {
        if let line = lineups[channelID] { keep(line, for: channelID) }
    }

    // MARK: Watched and left out

    /// Records a watched mark. Returns the channels it changes.
    func setWatched(_ contentID: String, _ watched: Bool, in channels: [LiveChannel]) async -> [String] {
        let made = note(contentID, watched)
        var changed: [String] = []
        var isKnown = false
        for channel in channels {
            guard var line = await lineup(channel.id) else { continue }
            isKnown = isKnown || line.contains(contentID)
            guard line.setWatched(contentID, watched) else { continue }
            keep(line, for: channel.id)
            changed.append(channel.id)
        }
        // A whole season has an ID no line-up holds. Asking what it is only
        // matters to a channel with episodes in it.
        guard !isKnown, channels.contains(where: { !(lineups[$0.id]?.episodes.isEmpty ?? true) }),
              let auth = try? await server.signIn(for: scope), let season = try? await server.season(contentID, auth) else { return changed }
        // It keeps its place among the marks, so one made on an episode
        // since still counts.
        guard let index = marks.firstIndex(where: { $0.made == made }) else { return changed }
        let before = markCount
        markCount += 1
        marks[index].season = (season.seriesID, season.number)
        marks[index].told = markCount
        for channel in channels {
            var seen = before
            guard var line = await lineup(channel.id), mark(&line, since: &seen) else { continue }
            keep(line, for: channel.id)
            changed.append(channel.id)
        }
        return changed
    }

    private func note(_ contentID: String, _ watched: Bool) -> Int {
        markCount += 1
        marks = marks.suffix(49) + [Mark(made: markCount, told: markCount, contentID: contentID, watched: watched)]
        return markCount
    }

    /// Makes the marks told while `line` was being read, and those made after
    /// them, in the order they were made. False when it has them already.
    private func mark(_ line: inout LiveLineup, since seen: inout Int) -> Bool {
        let last = seen
        seen = markCount
        guard let first = marks.filter({ $0.told > last }).map(\.made).min() else { return false }
        let before = line
        for mark in marks where mark.made >= first {
            if let season = mark.season {
                _ = line.setWatched(series: season.series, season: season.number, mark.watched)
            } else {
                _ = line.setWatched(mark.contentID, mark.watched)
            }
        }
        return line.hasOtherMarks(than: before)
    }

    func block(_ contentID: String, now: Date = Date()) async {
        var all = await allBlocked(now: now)
        all[contentID] = now.addingTimeInterval(Self.blockedFor)
        blocked = all
        disk.writeBlocked(all, scope)
    }

    private func allBlocked(now: Date) async -> [String: Date] {
        if blocked == nil {
            let saved = await disk.readBlocked(scope)
            if blocked == nil { blocked = saved }
        }
        let current = (blocked ?? [:]).filter { $0.value > now }
        blocked = current
        return current
    }

    private func blockedNow(_ now: Date) async -> Set<String> { Set(await allBlocked(now: now).keys) }

    // MARK: Setting up

    /// Everything the line-up needs, with the titles ready for each option,
    /// so changing one on the page waits for nothing.
    func draft(_ candidate: LiveCandidate, channel: LiveChannel, isNew: Bool, showing: LiveTimeline? = nil, now: Date) async throws -> LiveDraft {
        let isSeries = candidate.source.kind == .series
        var seen = markCount
        let known = isNew ? nil : await lineup(channel.id)
        var channel = channel
        var line: LiveLineup
        // A series shows its episodes' own pictures, so theirs are renewed
        // too. Other channels show posters only.
        let isEnding = known?.hasEndingArtwork(now: now) ?? false
        if let known, !needsTitles(known, channel, now: now), !isEnding {
            line = known
        } else {
            line = try await readTitles(candidate.source, previous: known, now: now)
        }
        let editing = isNew ? nil : channel
        var suits = true
        if isNew {
            if !isSeries { channel.rotation = LiveRotation(line.titles) }
        } else {
            suits = Self.takesTurns(&channel, line, now: now)
        }
        _ = try await loadedPools(&line, channel, everything: true, force: isSeries && isEnding, now: now)
        _ = mark(&line, since: &seen)
        // The edited channel keeps the titles it's showing until it's next
        // read, so opening the set-up never moves it.
        let current = isNew ? nil : showing ?? timeline(editing ?? channel, line, now: now)
        var plans: [LiveVariant: LiveDraft.Plan] = [:]
        for unwatchedOnly in [false, true] {
            for playsInOrder in isSeries ? [false, true] : [false] {
                var planned = channel
                planned.options.playsInOrder = playsInOrder
                planned.options.unwatchedOnly = unwatchedOnly
                // Marked as if it were wanted, which it can still be.
                planned.options.tonightsFilm = true
                let variant = LiveVariant(planned), pools = self.pools(line, planned, variant: variant, now: now)
                let timeline: LiveTimeline
                if let current, !suits {
                    timeline = current.handingOver(to: planned, pools: pools, now: Int(now.timeIntervalSince1970))
                } else if let current {
                    timeline = variant == LiveVariant(channel) ? current.renamed(planned)
                        : current.following(planned, pools: pools, now: Int(now.timeIntervalSince1970))
                } else {
                    timeline = LiveTimeline(planned, pools: pools)
                }
                plans[variant] = LiveDraft.Plan(timeline, now: now)
            }
        }
        let episodes = isSeries ? line.titles.first.flatMap { line.episodes[$0.id] } ?? [] : []
        var candidate = candidate
        if candidate.posters.isEmpty, candidate.source.kind == .collection || isSeries {
            candidate.posters = line.titles.lazy.compactMap { title in
                title.posterURL.map { LiveCandidate.Artwork(url: $0, thumbhash: title.posterThumbhash) }
            }.prefix(isSeries ? 1 : 3).map { $0 }
        }
        return LiveDraft(
            candidate: candidate, titles: line.titles, episodes: episodes, count: isSeries ? episodes.count : line.titles.count,
            totalSeconds: line.totalSeconds, seed: channel.seed, anchor: channel.anchor, editing: editing,
            openedAt: now, lineup: line, marks: seen, plans: plans
        )
    }
}

private extension LiveLineup {
    /// The set-up shows the first few titles or episodes, so theirs are the
    /// links that matter there.
    func hasEndingArtwork(now: Date) -> Bool {
        let stills = titles.count == 1 ? titles.first.flatMap { episodes[$0.id] } ?? [] : []
        let links = titles.prefix(12).map(\.posterURL) + stills.prefix(12).map(\.stillURL)
        let ends = links.compactMap { $0.flatMap(SiloAPICompatibility.artworkExpiry) }.min()
        return ends.map { $0 < now.addingTimeInterval(LiveWorker.artworkLead) } ?? false
    }

    /// How long everything here runs. Series whose episodes haven't been read
    /// count as long as the ones that have.
    var totalSeconds: Double {
        let films = titles.reduce(0) { $0 + ($1.seconds ?? 0) }
        let read = titles.compactMap { episodes[$0.id] }.map { $0.reduce(0) { $0 + ($1.seconds ?? 0) } }
        guard !read.isEmpty else { return films }
        let series = titles.filter { $0.kind == .series }.count
        return films + read.reduce(0, +) / Double(read.count) * Double(series)
    }
}
