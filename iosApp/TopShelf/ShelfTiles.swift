import Foundation
import TVServices

/// Turns a feed into what tvOS draws. The layout is decided in `ShelfPlan`;
/// this only hands it to TVServices.
enum ShelfTiles {
    // TEMPORARY: which layout to build, for the comparison screenshots.
    static let preview = "carousel"

    static func content(for feed: ShelfFeed, strings: ShelfStrings) -> TVTopShelfContent? {
        var feed = feed
        if preview == "posters" || preview == "wide" {
            let wide = preview == "wide"
            func strip(_ entry: ShelfEntry) -> ShelfEntry {
                var entry = entry
                if wide, let backdrop = entry.backdrop { entry.poster = backdrop }
                entry.backdrop = nil
                return entry
            }
            feed.resume = feed.resume.map(strip)
            feed.upNext = feed.upNext.map(strip)
        }
        switch ShelfPlan(feed: feed, strings: strings) {
        case .carousel(let slides):
            return TVTopShelfCarouselContent(style: preview == "actions" ? .actions : .details, items: slides.map(slide))
        case .posters(let resume, let upNext):
            let rows = [
                row(titled: strings.continueWatching, cards: resume),
                row(titled: strings.nextUp, cards: upNext),
            ].compactMap { $0 }
            return rows.isEmpty ? nil : TVTopShelfSectionedContent(sections: rows)
        case nil:
            return nil
        }
    }

    // MARK: - Carousel

    private static func slide(for card: ShelfCard) -> TVTopShelfCarouselItem {
        let slide = TVTopShelfCarouselItem(identifier: card.id)
        slide.title = card.title
        slide.contextTitle = card.context
        slide.summary = card.summary
        if let duration = card.durationSeconds { slide.duration = duration }
        link(slide, to: card)
        return slide
    }

    // MARK: - Poster rows

    /// Nil for an empty row, so tvOS doesn't show a heading with nothing
    /// under it.
    private static func row(titled title: String, cards: [ShelfCard]) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        guard !cards.isEmpty else { return nil }
        let row = TVTopShelfItemCollection(items: cards.map(tile))
        row.title = title
        return row
    }

    private static func tile(for card: ShelfCard) -> TVTopShelfSectionedItem {
        let tile = TVTopShelfSectionedItem(identifier: card.id)
        tile.title = card.title
        tile.imageShape = preview == "wide" ? .hdtv : .poster
        if let progress = card.progress { tile.playbackProgress = progress }
        link(tile, to: card)
        return tile
    }

    /// The two buttons and the picture, the same for every kind of item.
    private static func link(_ item: TVTopShelfItem, to card: ShelfCard) {
        item.displayAction = TVTopShelfAction(url: card.open)
        item.playAction = TVTopShelfAction(url: card.play)
        if let artwork = card.artwork {
            item.setImageURL(artwork.standard, for: .screenScale1x)
            item.setImageURL(artwork.large, for: .screenScale2x)
        }
    }
}
