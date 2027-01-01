import Foundation

/// A stretch of a channel's past, for a service that keeps what it has
/// broadcast. Its times are moments and never text: how a service writes them
/// is worked out where its addresses are made.
struct LiveArchiveSpan: Hashable, Sendable {
    let start: Date
    let end: Date
    /// The moment wanted, when that's part-way through the minute it starts on.
    var from: Date?
}

/// A programme that has been on, as Past Programmes lists it.
struct LivePastProgramme: Identifiable, Hashable, Sendable {
    let start: Date
    let end: Date
    /// Nil for an hour nothing is known about.
    let title: String?
    let overview: String?
    /// False for one the service says it didn't keep.
    var isKept = true

    var id: Date { start }
}
