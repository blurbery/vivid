import Foundation
import Observation

/// What's saved about a guide that was read. An external one's address is in
/// the Keychain with the password, as it can hold a login of its own.
struct LiveExternalGuideRecord: Codable, Equatable, Sendable {
    var summary: LiveExternalGuideSummary
    var readAt: Date
    var validators: XMLTVValidators?
    var receipt: LiveGuideReceipt?
}

/// A playlist's external guide as Settings shows it.
struct LiveExternalGuide: Equatable, Sendable {
    /// As it was last read.
    let summary: LiveExternalGuideSummary
    let readAt: Date
    let isRefreshing: Bool
    /// Why it couldn't be read again. What it had before is still used.
    let problem: LiveExternalGuideProblem?
    /// Moves on when another device gives the playlist another guide, which
    /// nothing else here shows until that one has been read.
    var addressVersion = 0
}

/// The two whole guides a playlist can have.
enum LiveGuideKind: CaseIterable, Sendable {
    /// The playlist's own, which comes first.
    case own
    /// One the viewer added.
    case external
}

/// Playlists' whole guides, kept on the device.
///
/// A playlist's guides are read one at a time and apart from every other
/// playlist's, so a service that's slow or gone holds up nothing else.
/// Checking an address goes ahead of refreshing, which starts over after it.
/// Files are read off the main actor as they arrive, and what a row needs is
/// then read straight from the file.
@MainActor
@Observable
final class LiveGuideLibrary {
    /// What this needs from the store.
    struct Source {
        /// The playlist's channels with their guide IDs.
        var contents: @MainActor (String) async -> LivePlaylistContents?
        /// Which reading of the list is in use. Nil when none is open.
        var list: @MainActor (String) -> UUID?
        var record: @MainActor (String, LiveGuideKind) -> LiveExternalGuideRecord?
        var setRecord: @MainActor (LiveExternalGuideRecord?, String, LiveGuideKind) -> Void
        /// Asks for a guide. Nil when there's none to ask for.
        var open: @MainActor (String, LiveGuideKind) throws -> (@Sendable (_ isAutomatic: Bool, XMLTVValidators?) async throws -> XMLTVDelivery)?
        var openAddress: @MainActor (URL) -> (@Sendable () async throws -> XMLTVDelivery)
        var saveAddress: @MainActor (String, String) -> Bool
        var removeAddress: @MainActor (String) -> Void
        var file: @MainActor (String, LiveGuideKind) -> URL?
        /// The programmes changed, so the rows on screen look again.
        var changed: @MainActor () -> Void
        var isOn: @MainActor () -> Bool
        var now: @MainActor () -> Date
    }

    enum Outcome: Equatable, Sendable {
        case done
        /// The service says the one that's here is the latest.
        case unchanged
        /// Low Data Mode is on, and nobody asked.
        case later
        case failed(LiveExternalGuideProblem)
        /// There may be one, but its login or address couldn't be read, so it
        /// wasn't asked for.
        case unavailable(LivePlaylistError)
        /// There's none, or it was called off.
        case none
    }

    private struct Key: Hashable {
        let playlistID: String
        let kind: LiveGuideKind
    }

    @MainActor
    @Observable
    fileprivate final class Shelf {
        var problem: LiveExternalGuideProblem?
        var isReading = false
        @ObservationIgnored var file: LiveGuideFile?
        @ObservationIgnored var map = LiveGuideMap()
        @ObservationIgnored var version = 0
        /// The reading of the list it's matched to.
        @ObservationIgnored var matched: UUID?
        @ObservationIgnored var readings = 0
        /// The file's titles, while Search is open.
        @ObservationIgnored var titles: (version: Int, titles: LiveGuideFile.Titles)?
        @ObservationIgnored var isOpened = false
        @ObservationIgnored var reading: Task<Result, Error>?
        /// A check took its turn, so it starts over afterwards.
        @ObservationIgnored var isPreempted = false
    }

    fileprivate struct Reading: Sendable {
        let url: URL
        let file: LiveGuideFile
        let map: LiveGuideMap
        let matched: UUID
        let summary: LiveExternalGuideSummary
        let validators: XMLTVValidators
        let receipt: LiveGuideReceipt
    }

    fileprivate enum Result: Sendable {
        case read(Reading)
        case unchanged, later
    }

    /// An address that was looked at, so adding it doesn't read it again.
    private struct Checked {
        let address: String
        let playlistID: String
        let reading: Reading
        let at: Date
    }

    @ObservationIgnored private let source: Source
    @ObservationIgnored private var shelves: [Key: Shelf] = [:]
    @ObservationIgnored private var checking: [String: Task<Result, Error>] = [:]
    @ObservationIgnored private var checked: Checked?
    @ObservationIgnored private var lastVersion = 0
    /// Moves on when someone else's playlists take over.
    @ObservationIgnored private var owner = 0
    @ObservationIgnored private var isTidy = false
    /// How many times each playlist's external guide has been taken away for
    /// one from somewhere else. Watched, so a page naming it looks again.
    private var addressVersions: [String: Int] = [:]

    /// What's kept of a guide stops three days after it was read. One that
    /// went on past that is read again whole once less than this is left,
    /// which is a little more than the longest wait between refreshes.
    private static let runsOutWithin: TimeInterval = 25 * 3600

    init(source: Source) { self.source = source }

    /// The guide the viewer added. Nil when there's none.
    func state(of playlistID: String) -> LiveExternalGuide? {
        guard let record = source.record(playlistID, .external) else { return nil }
        let shelf = shelf(playlistID, .external)
        return LiveExternalGuide(summary: record.summary, readAt: record.readAt, isRefreshing: shelf.isReading, problem: shelf.problem,
                                 addressVersion: addressVersions[playlistID] ?? 0)
    }

    // MARK: Adding

    /// Reads the guide and says what it has for this playlist, saving nothing.
    /// Throws a `LiveExternalGuideProblem`, or `CancellationError`.
    func check(_ address: String, for playlistID: String) async throws -> LiveExternalGuideSummary {
        try await reading(typed: address, playlistID).reading.summary
    }

    /// The screen closed without adding.
    func forgetCheck() {
        if let checked { try? FileManager.default.removeItem(at: checked.reading.url) }
        checked = nil
    }

    /// Adds a guide, or takes the place of the one that's there.
    @discardableResult
    func add(_ address: String, to playlistID: String) async throws -> LiveExternalGuideSummary {
        var (reading, address) = try await reading(typed: address, playlistID)
        // The playlist got other channels meanwhile, whose programmes were
        // left out.
        if let list = source.list(playlistID), list != reading.matched { (reading, address) = try await self.reading(typed: address, playlistID) }
        do { try install(reading, playlistID, .external, address: address) } catch {
            // Still here when only the address couldn't be kept.
            if !FileManager.default.fileExists(atPath: reading.url.path) { checked = nil }
            throw error
        }
        checked = nil
        // One being read from the address before is no use now.
        let shelf = shelf(playlistID, .external)
        shelf.isPreempted = false
        shelf.reading?.cancel()
        return reading.summary
    }

    /// What was kept of a guide goes, and it's read again from wherever it's
    /// kept now.
    func forget(_ playlistID: String, _ kind: LiveGuideKind) {
        if checked?.playlistID == playlistID { forgetCheck() }
        drop(playlistID, kind)
        if kind == .external { addressVersions[playlistID, default: 0] += 1 }
    }

    /// Takes the guide the viewer added away, with its address and what was
    /// kept of it.
    func remove(_ playlistID: String) {
        if checked?.playlistID == playlistID { forgetCheck() }
        let had = source.record(playlistID, .external) != nil
        drop(playlistID, .external)
        guard had else { return }
        source.setRecord(nil, playlistID, .external)
        source.removeAddress(playlistID)
        source.changed()
    }

    /// The playlist is going, and both its guides with it.
    func removeAll(_ playlistID: String) {
        checking[playlistID]?.cancel()
        remove(playlistID)
        drop(playlistID, .own)
    }

    /// The playlist is for another account now. Its own guide goes. One the
    /// viewer added stays, and is matched to the new channels as it's opened
    /// again.
    func accountChanged(_ playlistID: String) {
        if checked?.playlistID == playlistID { forgetCheck() }
        drop(playlistID, .own)
        close(playlistID, .external)
    }

    private func close(_ playlistID: String, _ kind: LiveGuideKind) {
        let shelf = shelves.removeValue(forKey: Key(playlistID: playlistID, kind: kind))
        shelf?.isPreempted = false
        shelf?.reading?.cancel()
        shelf?.isReading = false
    }

    private func drop(_ playlistID: String, _ kind: LiveGuideKind) {
        close(playlistID, kind)
        if let file = source.file(playlistID, kind) { try? FileManager.default.removeItem(at: file) }
    }

    /// One typed without http or https is tried as both, https first, and the
    /// one that answered is what's kept.
    private func reading(typed text: String, _ playlistID: String) async throws -> (reading: Reading, address: String) {
        let address = XMLTVAddress.trimmed(text)
        guard !address.contains("://") else { return (try await reading(address, playlistID), address) }
        let secure = "https://" + address, plain = "http://" + address
        if let checked, checked.address == plain, checked.playlistID == playlistID {
            return (try await reading(plain, playlistID), plain)
        }
        do {
            return (try await reading(secure, playlistID), secure)
        } catch LiveExternalGuideProblem.unreachable {
            return (try await reading(plain, playlistID), plain)
        }
    }

    private func reading(_ address: String, _ playlistID: String) async throws -> Reading {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines), owner = owner
        if let checked, checked.address == address, checked.playlistID == playlistID, source.now().timeIntervalSince(checked.at) < 10 * 60,
           // It holds only what the channels of the time had.
           source.list(playlistID).map({ $0 == checked.reading.matched }) ?? true {
            return checked.reading
        }
        forgetCheck()
        guard let url = XMLTVAddress.url(address) else { throw LiveExternalGuideProblem.notAnAddress }
        let shelf = shelf(playlistID, .external), before = checking[playlistID], refresh = shelf.reading
        let open = source.openAddress(url)
        // One at a time: what's under way stops first, and a refresh starts
        // over once this is done.
        before?.cancel()
        if refresh != nil { shelf.isPreempted = true }
        refresh?.cancel()
        let task = Task { () throws -> Result in
            _ = await before?.result
            _ = await refresh?.result
            try Task.checkCancellation()
            return try await read(playlistID, old: nil, isUrgent: true, open)
        }
        checking[playlistID] = task
        defer { if checking[playlistID] == task { checking[playlistID] = nil } }
        guard case .read(let reading) = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() }) else {
            throw LiveExternalGuideProblem.unreachable
        }
        guard owner == self.owner, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: reading.url)
            throw CancellationError()
        }
        checked = Checked(address: address, playlistID: playlistID, reading: reading, at: source.now())
        return reading
    }

    // MARK: Opening and refreshing

    /// Opens what's kept, which is there at once.
    func open(_ playlistID: String, _ contents: LivePlaylistContents) async {
        var changed = false, isBehind = false
        for kind in LiveGuideKind.allCases {
            let shelf = shelf(playlistID, kind)
            guard !shelf.isOpened, let url = source.file(playlistID, kind), source.record(playlistID, kind) != nil else { continue }
            shelf.isOpened = true
            guard let (file, map, summary) = await Self.opened(url, contents, now: source.now()), shelves[Key(playlistID: playlistID, kind: kind)] === shelf, shelf.file == nil else { continue }
            // The playlist has another list since, with other channels under
            // the same numbers. Whoever brought that one found nothing here
            // to match it to, so it's opened again for the list there is now.
            guard isInUse(contents, playlistID) else {
                shelf.isOpened = false
                isBehind = true
                continue
            }
            show(file, map, shelf)
            shelf.matched = contents.id
            note(summary, playlistID, kind)
            changed = true
        }
        if changed { source.changed() }
        if isBehind, let latest = await source.contents(playlistID), latest.id != contents.id { await open(playlistID, latest) }
    }

    /// Whether a list is still the one the playlist is showing. Matching
    /// takes a moment, and an older list's can finish after a newer one's.
    private func isInUse(_ contents: LivePlaylistContents, _ playlistID: String) -> Bool {
        source.list(playlistID).map { $0 == contents.id } ?? true
    }

    /// The playlist has another list: its channels are matched to the guides
    /// that are here, so new ones have theirs straight away.
    func listChanged(_ playlistID: String, _ contents: LivePlaylistContents) async {
        var changed = false
        for kind in LiveGuideKind.allCases {
            let shelf = shelf(playlistID, kind)
            guard let file = shelf.file else { continue }
            // It may have been matched to this very list as it was opened.
            guard shelf.matched != contents.id else { continue }
            let (map, summary) = await Self.map(file, contents, now: source.now())
            guard shelves[Key(playlistID: playlistID, kind: kind)] === shelf, shelf.file === file, isInUse(contents, playlistID) else { continue }
            show(file, map, shelf)
            shelf.matched = contents.id
            note(summary, playlistID, kind)
            changed = true
        }
        if changed { source.changed() }
    }

    /// Settings says what a guide has for the channels there are now.
    private func note(_ summary: LiveExternalGuideSummary, _ playlistID: String, _ kind: LiveGuideKind) {
        guard var record = source.record(playlistID, kind), record.summary != summary else { return }
        record.summary = summary
        source.setRecord(record, playlistID, kind)
    }

    /// Goes up each time a guide is read.
    func readings(of playlistID: String, _ kind: LiveGuideKind) -> Int { shelves[Key(playlistID: playlistID, kind: kind)]?.readings ?? 0 }

    /// Whether a guide that has been read is here to be looked at.
    func has(_ playlistID: String, _ kind: LiveGuideKind) -> Bool { shelves[Key(playlistID: playlistID, kind: kind)]?.file != nil }

    /// Reads a guide again, and comes back once that's done or it can't be.
    /// What's here stays in use until a new one takes its place.
    func refresh(_ playlistID: String, _ kind: LiveGuideKind, byHand: Bool) async -> Outcome {
        let key = Key(playlistID: playlistID, kind: kind), shelf = shelf(playlistID, kind)
        while true {
            while kind == .external, let check = checking[playlistID] { _ = await check.result }
            // One that was called off takes a moment to stop.
            while let last = shelf.reading {
                _ = await last.result
                await Task.yield()
            }
            guard shelves[key] === shelf, !Task.isCancelled, source.isOn() else { return .none }
            let open: (@Sendable (Bool, XMLTVValidators?) async throws -> XMLTVDelivery)?
            // The Keychain can be locked for a while, which is no reason to
            // ask for a login again. Nor has the guide been read.
            do { open = try source.open(playlistID, kind) } catch {
                if kind == .external { shelf.problem = .unreachable }
                return .unavailable(error as? LivePlaylistError ?? .unreachable)
            }
            guard let open else { return .none }
            let old = shelf.file, record = source.record(playlistID, kind)
            var isCurrent = old.map { !$0.isPartial && !shelf.map.needsReading } ?? false
            // The service saying it hasn't changed is no use once what was
            // kept of it is nearly over and the guide itself went on: it's
            // asked for whole, for the days that weren't kept last time.
            if old?.hasMore == true, let until = record?.summary.until, until.timeIntervalSince(source.now()) < Self.runsOutWithin { isCurrent = false }
            let validators = isCurrent ? record?.validators : nil
            let task = Task { try await read(playlistID, old: old, isUrgent: byHand) { try await open(!byHand, validators) } }
            shelf.reading = task
            shelf.isReading = true
            let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
            if shelf.reading == task {
                shelf.reading = nil
                shelf.isReading = false
            }
            if shelf.isPreempted {
                shelf.isPreempted = false
                if case .success(.read(let reading)) = result { try? FileManager.default.removeItem(at: reading.url) }
                continue
            }
            guard shelves[key] === shelf, !task.isCancelled, source.isOn() else {
                if case .success(.read(let reading)) = result { try? FileManager.default.removeItem(at: reading.url) }
                return .none
            }
            let outcome = finish(result, playlistID, kind, shelf)
            // It can take minutes, and was matched to the list there was when
            // it began.
            if outcome == .done, let list = source.list(playlistID), list != shelf.matched, let latest = await source.contents(playlistID) {
                await listChanged(playlistID, latest)
            }
            return outcome
        }
    }

    private func finish(_ result: Swift.Result<Result, Error>, _ playlistID: String, _ kind: LiveGuideKind, _ shelf: Shelf) -> Outcome {
        do {
            switch try result.get() {
            case .later:
                return .later
            case .unchanged:
                // The same guide as before, and all of it is over: that's no
                // more of a refresh than reading it again would have been.
                // Nor is one with none of the channels there are now.
                if let summary = source.record(playlistID, kind)?.summary {
                    if let until = summary.until, until <= source.now() { throw LiveExternalGuideProblem.outOfDate }
                    if summary.matched == 0 { throw LiveExternalGuideProblem.noMatches }
                }
                shelf.problem = nil
                if var record = source.record(playlistID, kind) {
                    record.readAt = source.now()
                    source.setRecord(record, playlistID, kind)
                }
                return .unchanged
            case .read(let reading):
                try install(reading, playlistID, kind)
                return .done
            }
        } catch {
            guard let problem = error as? LiveExternalGuideProblem else { return .none }
            shelf.problem = problem
            return .failed(problem)
        }
    }

    /// Live was turned off: whatever is being read stops.
    func rest() {
        for shelf in shelves.values {
            shelf.isPreempted = false
            shelf.reading?.cancel()
        }
        for check in checking.values { check.cancel() }
    }

    /// Someone else's playlists now.
    func reset() {
        owner += 1
        rest()
        shelves = [:]
        forgetCheck()
    }

    // MARK: Programmes

    /// Which reading a channel's programmes are from. 0 when a guide has
    /// nothing for it.
    func version(_ channel: LiveBroadcast, _ kind: LiveGuideKind) -> Int {
        guard let shelf = shelves[Key(playlistID: channel.playlistID, kind: kind)], shelf.map.slots[channel.streamID] != nil else { return 0 }
        return shelf.version
    }

    /// What's on a channel from a moment on, without descriptions. Read where
    /// it lies, as a row is made.
    func brief(_ channel: LiveBroadcast, _ kind: LiveGuideKind, from moment: Date) -> [XtreamListing] {
        guard let shelf = shelves[Key(playlistID: channel.playlistID, kind: kind)], let slot = shelf.map.slots[channel.streamID] else { return [] }
        return shelf.file?.brief(slot, from: Int(moment.timeIntervalSince1970)) ?? []
    }

    /// A guide as Search looks through it.
    struct Searchable: Sendable {
        let file: LiveGuideFile
        let map: LiveGuideMap
        let titles: LiveGuideFile.Titles
    }

    /// Nil when there's no guide of that kind here.
    func searchable(_ playlistID: String, _ kind: LiveGuideKind) async -> Searchable? {
        guard let shelf = shelves[Key(playlistID: playlistID, kind: kind)], let file = shelf.file else { return nil }
        let map = shelf.map, version = shelf.version
        if let known = shelf.titles, known.version == version { return Searchable(file: file, map: map, titles: known.titles) }
        let titles = await Self.titles(file)
        // Search has closed, or something else was typed: they may not be all.
        guard !Task.isCancelled else { return nil }
        if shelf.version == version { shelf.titles = (version, titles) }
        return Searchable(file: file, map: map, titles: titles)
    }

    private nonisolated static func titles(_ file: LiveGuideFile) async -> LiveGuideFile.Titles { file.titles() }

    /// Search has closed. They take a few megabytes.
    func forgetTitles() { for shelf in shelves.values { shelf.titles = nil } }

    /// The same with descriptions, for a row that's at rest.
    func listings(_ channel: LiveBroadcast, _ kind: LiveGuideKind) async -> [XtreamListing] {
        guard let shelf = shelves[Key(playlistID: channel.playlistID, kind: kind)], let slot = shelf.map.slots[channel.streamID],
              let file = shelf.file else { return [] }
        return await Self.listings(file, slot)
    }

    // MARK: Reading

    private func read(_ playlistID: String, old: LiveGuideFile?, isUrgent: Bool,
                      _ open: @escaping @Sendable () async throws -> XMLTVDelivery) async throws -> Result {
        if !isTidy {
            isTidy = true
            await Self.clearLeftovers()
        }
        guard let contents = await source.contents(playlistID) else { throw LiveExternalGuideProblem.unreachable }
        try Task.checkCancellation()
        let began = Date()
        switch try await open() {
        case .later: return .later
        case .unchanged: return .unchanged
        case .guide(let guide): return .read(try await Self.read(guide, contents, old, source.now(), began, isUrgent))
        }
    }

    /// On a thread of its own, as it waits for the guide to arrive.
    private nonisolated static func read(_ guide: XMLTVIncoming, _ contents: LivePlaylistContents, _ old: LiveGuideFile?, _ now: Date, _ began: Date,
                                         _ isUrgent: Bool) async throws -> Reading {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: isUrgent ? .userInitiated : .utility).async {
                    continuation.resume(with: Swift.Result { try reading(guide, contents, old, now, began) })
                }
            }
        } onCancel: { guide.cancel() }
    }

    private nonisolated static func reading(_ guide: XMLTVIncoming, _ contents: LivePlaylistContents, _ old: LiveGuideFile?, _ now: Date,
                                            _ began: Date) throws -> Reading {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(leftover + UUID().uuidString)
        let matcher = LiveGuideMatcher(contents)
        let file = try LiveGuideReader.read(guide, into: url, matcher: matcher, old: old, now: now)
        do {
            let map = file.map(matcher)
            let summary = try LiveGuideReader.summary(of: file, map, channelCount: matcher.channelCount, now: now)
            let result = guide.result
            return Reading(url: url, file: file, map: map, matched: contents.id, summary: summary, validators: result.validators,
                           receipt: LiveGuideReceipt(bytes: result.bytes, programmes: file.programmeCount, seconds: Date().timeIntervalSince(began),
                                                     waited: result.waited))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    nonisolated static let leftover = "live-guide-"

    /// Downloads left behind when the app was closed part-way.
    private nonisolated static func clearLeftovers() async {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(leftover) {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if changed.timeIntervalSinceNow < -3600 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private nonisolated static func opened(_ url: URL, _ contents: LivePlaylistContents, now: Date) async -> (LiveGuideFile, LiveGuideMap, LiveExternalGuideSummary)? {
        guard let file = LiveGuideFile(url) else { return nil }
        file.warm()
        let (map, summary) = await map(file, contents, now: now)
        return (file, map, summary)
    }

    private nonisolated static func map(_ file: LiveGuideFile, _ contents: LivePlaylistContents,
                                        now: Date) async -> (LiveGuideMap, LiveExternalGuideSummary) {
        let matcher = LiveGuideMatcher(contents), map = file.map(matcher)
        if let summary = try? LiveGuideReader.summary(of: file, map, channelCount: matcher.channelCount, now: now) { return (map, summary) }
        // All of it is over, which it says by when it ended, or it has none
        // of the channels.
        let ends = map.slots.values.map(file.until).filter { $0 > 0 }
        return (map, .init(matched: ends.count, channelCount: matcher.channelCount,
                           until: ends.max().map { Date(timeIntervalSince1970: TimeInterval($0)) }, isPartial: file.isPartial))
    }

    private nonisolated static func listings(_ file: LiveGuideFile, _ slot: Int) async -> [XtreamListing] { file.listings(slot) }

    /// Puts a guide that was just read in its place. `address` is where it's
    /// from when that's new, and either both are kept or nothing changes.
    private func install(_ reading: Reading, _ playlistID: String, _ kind: LiveGuideKind, address: String? = nil) throws {
        guard let place = source.file(playlistID, kind) else { throw CancellationError() }
        // The one that's there, until the new address is kept too.
        let before = FileManager.default.temporaryDirectory.appendingPathComponent(Self.leftover + UUID().uuidString)
        var isAside = false
        do {
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if address != nil { isAside = rename(place.path, before.path) == 0 }
            // In one step, so there's always one or the other.
            guard rename(reading.url.path, place.path) == 0 else { throw LiveExternalGuideProblem.notSaved }
        } catch {
            if isAside { _ = rename(before.path, place.path) }
            try? FileManager.default.removeItem(at: reading.url)
            throw LiveExternalGuideProblem.notSaved
        }
        if let address, !source.saveAddress(address, playlistID) {
            _ = rename(place.path, reading.url.path)
            if isAside { _ = rename(before.path, place.path) }
            throw LiveExternalGuideProblem.notSaved
        }
        if isAside { try? FileManager.default.removeItem(at: before) }
        let shelf = shelf(playlistID, kind)
        shelf.problem = nil
        shelf.isOpened = true
        shelf.readings += 1
        source.setRecord(.init(summary: reading.summary, readAt: source.now(), validators: reading.validators, receipt: reading.receipt), playlistID, kind)
        show(reading.file, reading.map, shelf)
        shelf.matched = reading.matched
        source.changed()
    }

    private func show(_ file: LiveGuideFile, _ map: LiveGuideMap, _ shelf: Shelf) {
        lastVersion += 1
        shelf.file = file
        shelf.map = map
        shelf.version = lastVersion
    }

    private func shelf(_ playlistID: String, _ kind: LiveGuideKind) -> Shelf {
        let key = Key(playlistID: playlistID, kind: kind)
        if let shelf = shelves[key] { return shelf }
        let shelf = Shelf()
        shelves[key] = shelf
        return shelf
    }
}
