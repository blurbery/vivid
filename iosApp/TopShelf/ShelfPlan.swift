import Foundation

/// One Top Shelf item worked out in full: what it says, its picture and
/// where its two buttons go. Foundation only, like the feed, so the layout
/// can be checked without an Apple TV.
struct ShelfCard: Equatable, Sendable {
    let id: String
    let title: String
    /// Why it's on the shelf. Only the carousel shows it.
    var context: String?
    var summary: String?
    var durationSeconds: Double?
    /// Only tiles draw a progress bar; tvOS gives the carousel none.
    var progress: Double?
    var artwork: ShelfArtwork?
    /// `vivid://item/<id>`: the tile's click, and the carousel's More Info.
    let open: URL
    /// `vivid://play/<id>`: the Play/Pause button, and the carousel's Play.
    let play: URL
}

/// What the Top Shelf shows for a feed.
enum ShelfPlan: Equatable, Sendable {
    /// One full-screen background at a time, Continue Watching first.
    case carousel([ShelfCard])
    /// A row of posters for each list that has any.
    case posters(resume: [ShelfCard], upNext: [ShelfCard])

    /// How many backgrounds the carousel holds at most. Each is a 4K
    /// picture tvOS downloads, and nobody pages through two dozen.
    static let carouselLimit = 10

    /// The carousel when anything has a background to fill the screen, and
    /// the poster rows otherwise. Nil when nothing can be shown at all.
    init?(feed: ShelfFeed, strings: ShelfStrings) {
        let resume = feed.resume.compactMap { ShelfCard(entry: $0, inResume: true, strings: strings) }
        let upNext = feed.upNext.compactMap { ShelfCard(entry: $0, inResume: false, strings: strings) }
        guard !resume.isEmpty || !upNext.isEmpty else { return nil }

        let slides = Self.slides(from: feed, strings: strings)
        self = slides.isEmpty ? .posters(resume: resume, upNext: upNext) : .carousel(slides)
    }

    /// The carousel's items: Continue Watching and then Next Up, in the
    /// server's order. tvOS needs each ID once, so a title in both lists
    /// keeps its first place. One without a background is left out, because
    /// a poster stretched across the screen shows little but its middle.
    private static func slides(from feed: ShelfFeed, strings: ShelfStrings) -> [ShelfCard] {
        var seen: Set<String> = []
        var slides: [ShelfCard] = []
        let entries = feed.resume.map { ($0, true) } + feed.upNext.map { ($0, false) }
        for (entry, inResume) in entries where entry.backdrop != nil && !seen.contains(entry.id) {
            guard var slide = ShelfCard(entry: entry, inResume: inResume, strings: strings) else { continue }
            slide.artwork = entry.backdrop
            slide.context = strings.context(for: entry, inResume: inResume)
            slide.progress = nil
            slides.append(slide)
            seen.insert(entry.id)
            if slides.count == carouselLimit { break }
        }
        return slides
    }
}

private extension ShelfCard {
    /// The entry as a poster tile. Nil when it can't be linked back into
    /// Vivid, because an item that does nothing when pressed is worse than
    /// none.
    init?(entry: ShelfEntry, inResume: Bool, strings: ShelfStrings) {
        guard let open = Self.link("item", entry.id), let play = Self.link("play", entry.id) else { return nil }
        self.init(
            id: entry.id,
            title: strings.title(for: entry),
            context: nil,
            summary: entry.summary,
            durationSeconds: entry.durationSeconds,
            progress: entry.progress,
            artwork: entry.poster,
            open: open,
            play: play
        )
    }

    /// `vivid://<action>/<id>`, with the ID escaped to stay one path segment.
    static func link(_ action: String, _ id: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard !id.isEmpty, let segment = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "vivid://\(action)/\(segment)")
    }
}
