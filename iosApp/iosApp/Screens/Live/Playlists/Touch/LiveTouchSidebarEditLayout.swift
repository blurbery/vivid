#if os(iOS)
import CoreGraphics
import Foundation

/// Where Edit Sidebar's rows are, top to bottom: each playlist's own row, a
/// line under one whose new categories stay hidden, then its categories.
///
/// It's worked out once for a list and a text size, so only the rows near
/// the screen have to exist and a drag can tell where it is in a list of any
/// length.
struct LiveTouchSidebarEditLayout: Equatable {
    enum Row: Hashable {
        case playlist(String)
        /// "New categories stay hidden."
        case note(String)
        case category(String, in: String)
    }

    struct Line: Equatable {
        let row: Row
        let y: CGFloat
        let height: CGFloat
    }

    /// Above every playlist but the first.
    static let gap: CGFloat = 10
    /// Under the last row.
    static let bottomRoom: CGFloat = 20

    private(set) var lines: [Line] = []
    private(set) var height: CGFloat = 0
    let rowHeight: CGFloat

    init(_ playlists: [LiveSidebarModel.Editing], rowHeight: CGFloat, noteHeight: CGFloat) {
        self.rowHeight = rowHeight
        var y: CGFloat = 0
        func add(_ row: Row, _ height: CGFloat) {
            lines.append(Line(row: row, y: y, height: height))
            y += height
        }
        for playlist in playlists {
            if !lines.isEmpty { y += Self.gap }
            add(.playlist(playlist.id), rowHeight)
            if playlist.hidesNew { add(.note(playlist.id), noteHeight) }
            for category in playlist.categories { add(.category(category.id, in: playlist.id), rowHeight) }
        }
        height = y + Self.bottomRoom
    }

    /// The rows that touch a stretch of the list.
    func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let first = index { $0.y + $0.height > top }, last = index { $0.y >= bottom }
        return first..<max(first, last)
    }

    /// The row at a height. Nil in the room between playlists and past the
    /// end.
    func row(at y: CGFloat) -> Int? {
        let found = index { $0.y + $0.height > y }
        return found < lines.count && lines[found].y <= y ? found : nil
    }

    func index(of row: Row) -> Int? { lines.firstIndex { $0.row == row } }

    /// The first line that passes, which every one after it does too.
    private func index(where passes: (Line) -> Bool) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if passes(lines[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// A category being dragged by its grip. It only goes among its own
/// playlist's, and is given its place once, when it's let go.
struct LiveTouchSidebarLift: Equatable {
    let id: String
    let playlistID: String
    /// Its playlist's categories as they were when it was picked up.
    let order: [String]
    private let places: [String: Int]
    let from: Int
    let rowHeight: CGFloat
    /// How far down the list the finger took it, and where the finger is now.
    let start: CGFloat
    var finger: CGFloat

    /// Nil for a category the playlist doesn't have.
    init?(_ id: String, in playlist: LiveSidebarModel.Editing, rowHeight: CGFloat, at finger: CGFloat) {
        let order = playlist.categories.map(\.id)
        guard let from = order.firstIndex(of: id), rowHeight > 0 else { return nil }
        self.id = id
        self.playlistID = playlist.id
        self.order = order
        places = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        self.from = from
        self.rowHeight = rowHeight
        start = finger
        self.finger = finger
    }

    /// Where it would go now, counted without it.
    var place: Int {
        let steps = ((finger - start) / rowHeight).rounded()
        return Int(min(max(0, CGFloat(from) + steps), CGFloat(order.count - 1)))
    }

    /// How far it's drawn from its own place. It gives a little past the
    /// first and the last.
    var travel: CGFloat {
        min(max(finger - start, CGFloat(-from) * rowHeight - 10), CGFloat(order.count - 1 - from) * rowHeight + 10)
    }

    /// How far another category of its playlist moves to make room for it.
    func room(for id: String) -> CGFloat {
        guard let index = places[id] else { return 0 }
        if index > from, index <= place { return -rowHeight }
        if index < from, index >= place { return rowHeight }
        return 0
    }

    /// Whether its playlist still lists what it did. Another device or a
    /// refresh can change that while it's held, and then where the finger is
    /// says nothing about where it should go.
    func isStillGood(in playlists: [LiveSidebarModel.Editing]) -> Bool {
        playlists.first { $0.id == playlistID }?.categories.map(\.id) == order
    }
}
#endif
