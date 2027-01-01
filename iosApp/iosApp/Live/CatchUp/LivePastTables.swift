import Foundation

/// The tables asked for as people opened channels' pasts, in memory only.
///
/// One is asked for at a time: another channel's, or the same again, cancels
/// the one under way and waits until it has stopped.
@MainActor
final class LivePastTables {
    /// How long a table is used before the service is asked again.
    static let freshFor: TimeInterval = 5 * 60
    /// The last few are kept for longer than that, for the clock their times
    /// are written by: see `XtreamClock`.
    static let kept = 8

    private struct Table {
        let channelID: String
        /// In order, with no overlaps.
        let listings: [XtreamPastListing]
        let readAt: Date
    }

    /// The latest last.
    private var tables: [Table] = []
    private var reading: (channelID: String, task: Task<[XtreamPastListing], Error>)?
    /// Goes up with each one asked for, and when one is no longer wanted.
    private var turn = 0

    /// What's known of a channel, however old. Empty when nothing is.
    func listings(_ channelID: String) -> [XtreamPastListing] { tables.last { $0.channelID == channelID }?.listings ?? [] }

    /// A channel's table, from memory if it was read a moment ago. Throws
    /// `CancellationError` when something else has taken its turn.
    func read(_ channelID: String, now: Date, ask: @escaping @Sendable () async throws -> [XtreamPastListing]) async throws -> [XtreamPastListing] {
        if let known = tables.last(where: { $0.channelID == channelID }), abs(now.timeIntervalSince(known.readAt)) < Self.freshFor {
            return known.listings
        }
        turn += 1
        let mine = turn, before = reading?.task
        before?.cancel()
        let task = Task {
            _ = await before?.result
            try Task.checkCancellation()
            return try await Self.tidied(ask())
        }
        reading = (channelID, task)
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        guard mine == turn, !task.isCancelled else { throw CancellationError() }
        reading = nil
        let listings = try result.get()
        tables.removeAll { $0.channelID == channelID }
        tables.append(Table(channelID: channelID, listings: listings, readAt: now))
        if tables.count > Self.kept { tables.removeFirst(tables.count - Self.kept) }
        return listings
    }

    /// Off the main actor.
    private nonisolated static func tidied(_ listings: [XtreamPastListing]) async -> [XtreamPastListing] { LivePlaylistTimeline.tidy(listings) }

    /// A playlist has gone, or is for another account.
    func forget(_ playlistID: String) {
        tables.removeAll { LiveBroadcast.parts(of: $0.channelID)?.playlistID == playlistID }
        if let reading, LiveBroadcast.parts(of: reading.channelID)?.playlistID == playlistID { stop() }
    }

    /// Someone else's channels now, or Live was turned off.
    func reset() {
        tables = []
        stop()
    }

    private func stop() {
        turn += 1
        // Kept until the next one, which waits for it to have stopped.
        reading?.task.cancel()
    }
}
