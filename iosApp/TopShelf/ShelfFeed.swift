import Foundation

/// One picture at the two sizes tvOS asks for: an Apple TV HD draws at 1x
/// and an Apple TV 4K at 2x.
struct ShelfArtwork: Equatable, Sendable {
    let standard: URL
    let large: URL

    init(standard: URL, large: URL) {
        self.standard = standard
        self.large = large
    }

    /// A server that sizes its own pictures has one address for both.
    init(_ url: URL) {
        self.init(standard: url, large: url)
    }
}

/// One thing the Top Shelf can show: a film or episode the viewer has
/// started, or the episode they'd watch next. Foundation only, so the native
/// client and these models can be checked without an Apple TV.
struct ShelfEntry: Equatable, Sendable {
    enum Kind: String, Sendable { case movie, episode, other }

    /// The item to open and play.
    let id: String
    let kind: Kind
    let title: String
    let seriesID: String?
    let seriesTitle: String?
    let season: Int?
    let episode: Int?
    /// From 0 to 1, or nil when the server gave no position or no length.
    let progress: Double?
    /// Seconds still to watch, or nil when playback hasn't started or the
    /// server gave no length.
    var remainingSeconds: Double? = nil
    /// The whole length in seconds, when the server gave one.
    var durationSeconds: Double? = nil
    /// What it's about, in the server's own words.
    var summary: String? = nil
    /// The 2:3 poster: an episode shows its series'.
    var poster: ShelfArtwork?
    /// The 16:9 background: a film's own, and for an episode its series',
    /// or the episode's still when the series has none.
    var backdrop: ShelfArtwork? = nil

    /// How far through playback is. Without a position and a positive length
    /// there's nothing honest to draw, so the tile gets no progress bar.
    static func progress(positionSeconds: Double?, durationSeconds: Double?) -> Double? {
        guard let positionSeconds, let durationSeconds,
              positionSeconds.isFinite, durationSeconds.isFinite, durationSeconds > 0
        else { return nil }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    /// How much is left to watch. Nil before playback has started, once
    /// it's past the end, or without a positive length, so the shelf never
    /// says "0 min left" or counts a whole unwatched film as left.
    static func remaining(positionSeconds: Double?, durationSeconds: Double?) -> Double? {
        guard let positionSeconds, let durationSeconds,
              positionSeconds.isFinite, durationSeconds.isFinite,
              positionSeconds > 0, durationSeconds > positionSeconds
        else { return nil }
        return durationSeconds - positionSeconds
    }

    /// A length worth showing: finite and above zero.
    static func duration(seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    /// A summary with the space around it removed, or nil when nothing is left.
    static func summary(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// The two Top Shelf rows for one viewer, each in the order the server sent.
/// Servers already put the most recent first, and Continue Watching mixes
/// started titles with the next episode of a show, which has no watch time
/// of its own, so sorting by watch time would push those episodes behind
/// the films.
struct ShelfFeed: Equatable, Sendable {
    var resume: [ShelfEntry]
    var upNext: [ShelfEntry]

    var isEmpty: Bool { resume.isEmpty && upNext.isEmpty }
}
