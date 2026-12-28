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

    struct Artwork: Hashable, Sendable {
        let url: String
        var thumbhash: String?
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

    var id: String { candidate.id }
    var hasFilms: Bool { titles.contains { $0.kind == .movie } }
}

/// The viewer's Live channels and their timetables, for the signed-in server
/// and profile.
@MainActor
@Observable
final class LiveStore {
    static let shared = LiveStore()
    static let maxChannels = 10
    /// How far ahead the guide goes.
    static let hoursAhead = 28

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

    private(set) var channels: [LiveChannel] = []
    var isFull: Bool { channels.count >= Self.maxChannels }

    func channel(_ id: String) -> LiveChannel? { channels.first { $0.id == id } }
    func contains(_ source: LiveSource) -> Bool { channel(source.channelID) != nil }
    func status(_ id: String) -> Status {
        #if DEBUG
        if LiveFixture.shared != nil { return .ready }
        #endif
        return .loading
    }

    // MARK: Timetable

    /// Goes up when a channel's timetable changes for a reason other than
    /// time passing, so the guide knows to lay that row out again.
    func revision(_ id: String) -> Int { revisions[id] ?? 0 }
    private var revisions: [String: Int] = [:]
    func programmes(_ id: String, from start: Date, to end: Date) -> [LiveProgramme] {
        #if DEBUG
        if let fixture = LiveFixture.shared, let channel = channel(id) {
            return fixture.plan(channel).filter { $0.end > start && $0.start < end }
        }
        #endif
        return []
    }
    func programme(_ id: String, at date: Date = .now) -> LiveProgramme? {
        programmes(id, from: date, to: date.addingTimeInterval(1)).first { $0.isOn(at: date) }
    }
    func programme(after programme: LiveProgramme) -> LiveProgramme? {
        self.programme(programme.channelID, at: programme.end)
    }

    /// Loads what the guide needs. Saved timetables show straight away.
    func pageAppeared() {
        #if DEBUG
        if channels.isEmpty, let fixture = LiveFixture.shared { channels = fixture.startingChannels }
        #endif
    }
    func retry(_ id: String) {}
    /// The title couldn't play, so it's left out on this device for a day.
    func couldNotPlay(_ programme: LiveProgramme) {}

    // MARK: Changing channels

    @discardableResult
    func add(_ draft: LiveDraft, options: LiveOptions) -> LiveChannel? {
        guard !isFull, !contains(draft.candidate.source) else { return nil }
        let channel = LiveChannel(source: draft.candidate.source, sourceName: draft.candidate.name, options: options,
                                  seed: draft.seed, anchor: draft.anchor)
        channels.append(channel)
        return channel
    }
    /// Add to Live from a menu, without the set-up step.
    func quickAdd(_ candidate: LiveCandidate) async -> LiveChannel? {
        guard let draft = try? await draft(for: candidate) else { return nil }
        return add(draft, options: LiveOptions())
    }
    func update(_ id: String, options: LiveOptions) {
        change(id) { $0.options = options }
    }
    func remove(_ id: String) { channels.removeAll { $0.id == id } }
    func move(_ id: String, by offset: Int) {
        guard let index = channels.firstIndex(where: { $0.id == id }), channels.indices.contains(index + offset) else { return }
        channels.insert(channels.remove(at: index), at: index + offset)
    }
    func shuffleAgain(_ id: String) {
        change(id) { $0.seed = .random(in: .min ... .max) }
    }

    private func change(_ id: String, _ edit: (inout LiveChannel) -> Void) {
        guard let index = channels.firstIndex(where: { $0.id == id }) else { return }
        edit(&channels[index])
        revisions[id, default: 0] += 1
    }

    // MARK: Setting up

    func draft(for candidate: LiveCandidate) async throws -> LiveDraft {
        #if DEBUG
        if let fixture = LiveFixture.shared { return fixture.draft(candidate, editing: nil) }
        #endif
        throw CancellationError()
    }
    func draft(editing channel: LiveChannel) async throws -> LiveDraft {
        #if DEBUG
        if let fixture = LiveFixture.shared, let candidate = fixture.candidates.first(where: { $0.id == channel.id }) {
            return fixture.draft(candidate, editing: channel)
        }
        #endif
        throw CancellationError()
    }
    /// What a draft would play from now with these options, for the line-up.
    func preview(_ draft: LiveDraft, options: LiveOptions, limit: Int = 60) -> [LiveProgramme] {
        #if DEBUG
        if let fixture = LiveFixture.shared {
            let channel = LiveChannel(source: draft.candidate.source, sourceName: draft.candidate.name, options: options,
                                      seed: draft.seed, anchor: draft.anchor)
            return Array(fixture.plan(channel).filter { $0.end > .now }.prefix(limit))
        }
        #endif
        return []
    }
}

/// The picker's lists: collections, series, studios and networks, people.
@MainActor
@Observable
final class LiveCatalogue {
    enum Status: Equatable { case loading, ready, failed }

    private(set) var candidates: [LiveCandidate] = []
    private(set) var status: Status = .loading

    /// Shows one kind, or every kind that matches when `query` isn't empty.
    func show(_ kind: LiveSource.Kind, query: String = "") {
        #if DEBUG
        if let fixture = LiveFixture.shared {
            candidates = fixture.candidates.filter {
                query.isEmpty ? $0.source.kind == kind : $0.name.localizedCaseInsensitiveContains(query)
            }
            status = .ready
        }
        #endif
    }
    /// Called as tiles near the end appear, for lists that load in pages.
    func reached(_ candidate: LiveCandidate) {}
    /// A collection's stacked posters load as its tile appears.
    func loadPosters(for candidate: LiveCandidate) async {}
    func retry() {}
}
