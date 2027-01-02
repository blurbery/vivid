import Foundation

/// A programme, a match or another event that a search found, on now or to
/// come.
struct LiveShowing: Identifiable, Hashable, Sendable {
    let channel: LiveBroadcast
    let title: String
    let start: Date
    /// Nil for an event, whose name never says.
    var end: Date?
    /// When an event is taken to be over, which is a guess and never shown.
    var guessedEnd: Date?
    /// It's in the channel's name and not its guide.
    var isEvent = false
    /// The channel without the event in its name.
    var channelName: String?

    var id: String { "\(channel.id)@\(Int(start.timeIntervalSince1970))" }

    func isOn(at now: Date) -> Bool { start <= now }

    /// When it's under the wrong heading next: as it starts, or as it's over.
    func changes(after now: Date) -> Date? { start > now ? start : end ?? guessedEnd }

    /// The best few. Many playlists have a channel several times over, in one
    /// quality after another, so each thing is here once before any is again.
    static func best(_ showings: [LiveShowing], _ count: Int) -> [LiveShowing] {
        struct Key: Hashable {
            let title: String
            let start: Date
        }
        guard showings.count > count else { return showings }
        var seen = Set<Key>()
        let first = showings.filter { seen.insert(Key(title: $0.title.lowercased(), start: $0.start)).inserted }
        guard first.count < count else { return Array(first.prefix(count)) }
        let taken = Set(first.map(\.id)), all = Set((first + showings.lazy.filter { !taken.contains($0.id) }.prefix(count - first.count)).map(\.id))
        return showings.filter { all.contains($0.id) }
    }
}
