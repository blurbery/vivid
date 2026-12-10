import TVServices

/// The Top Shelf extension's entry point, named in Info.plist. tvOS calls it
/// whenever it wants fresh rows; returning nil keeps the static artwork.
final class ContentProvider: TVTopShelfContentProvider {
    // `nonisolated(nonsending)` so the non-Sendable content can go back to
    // the caller. tvOS only calls this through the Objective-C completion
    // handler, whose task has no actor, so it still runs off the main thread.
    nonisolated(nonsending) override func loadTopShelfContent() async -> TVTopShelfContent? {
        // The language is settled first, so it's in place for the whole run.
        let strings = ShelfStrings.current()
        guard let feed = await ShelfLoad().run() else { return nil }
        return ShelfTiles.content(for: feed, strings: strings)
    }
}
