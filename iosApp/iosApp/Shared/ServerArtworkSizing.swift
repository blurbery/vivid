// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import CoreGraphics
import Foundation
import Synchronization

/// The width Vivid asks Emby and Jellyfin for, worked out from where the
/// artwork is drawn.
///
/// Both servers resize artwork to the `maxWidth` in its link, and Vivid's
/// links ask for 780 pixels (1920 for backgrounds). On iPhone and iPad most
/// artwork is drawn far smaller than that, so the drawn width at the screen's
/// scale is rounded up to one of a few widths and written into the link.
/// The widths match those Silo publishes for its own images, and a handful of
/// sizes keeps cache hits high.
///
/// A link never asks for more than it did: the width it was built with is the
/// ceiling, so heroes and backgrounds drawn large keep the link exactly as the
/// server core made it. Apple TV keeps every link exactly as the server core
/// builds it.
///
/// Only `/Items/{id}/Images/{Primary, Backdrop or Thumb}` links with a
/// numeric `maxWidth` change. Logos, people's photos (already 300 pixels),
/// Silo and TMDb links are left alone.
enum ServerArtworkSizing {
    /// Silo's poster, still and backdrop widths, smallest first.
    static let widths = [300, 500, 780, 1280, 1920]

    /// Whether this platform sizes artwork to where it's drawn. Apple TV draws
    /// on a 4K panel and keeps the server core's sizes.
    static var platformSizesArtwork: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// An Emby or Jellyfin artwork link that can be sized, parsed once so a
    /// view can try several widths of it without reading the link again.
    struct Artwork {
        /// `Primary`, `Backdrop` or `Thumb`.
        let kind: String
        /// The width the link asks for now, which is also the most it may ask.
        let maxWidth: Int
        /// The link as parsed.
        let url: URL
        private let components: URLComponents
        private let queryItems: [URLQueryItem]

        fileprivate init(kind: String, maxWidth: Int, url: URL, components: URLComponents, queryItems: [URLQueryItem]) {
            self.kind = kind
            self.maxWidth = maxWidth
            self.url = url
            self.components = components
            self.queryItems = queryItems
        }

        /// Width over height, assumed until the image itself has been seen:
        /// posters for primary images, 16:9 for backgrounds and thumbs. An
        /// Emby episode's primary image is a 16:9 still, so the artwork view
        /// corrects the guess once it has decoded the image.
        var assumedAspect: CGFloat {
            kind == "Primary" ? 2 / 3 : 16 / 9
        }

        /// Every width this may be loaded at, smallest first, ending with its
        /// own.
        var availableWidths: [Int] {
            ServerArtworkSizing.widths.filter { $0 < maxWidth } + [maxWidth]
        }

        /// The width to ask for when drawn in a box `pixelSize` big, or nil
        /// for an empty box.
        func width(pixelSize: CGSize, fills: Bool, aspect: CGFloat? = nil) -> Int? {
            guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
            let needed = ServerArtworkSizing.neededWidth(pixelSize: pixelSize, fills: fills, aspect: aspect ?? assumedAspect)
            return ServerArtworkSizing.width(for: needed, ceiling: maxWidth)
        }

        /// The link asking for `width`; the link itself at its own width.
        func url(width: Int) -> URL {
            guard width != maxWidth else { return url }
            var copy = components
            copy.percentEncodedQueryItems = queryItems.map { item in
                item.name == "maxWidth" ? URLQueryItem(name: item.name, value: String(width)) : item
            }
            return copy.url ?? url
        }

        /// The same artwork at every width: the link without `maxWidth`.
        var identity: URL {
            var copy = components
            let kept = queryItems.filter { $0.name != "maxWidth" }
            copy.percentEncodedQueryItems = kept.isEmpty ? nil : kept
            return copy.url ?? url
        }
    }

    private static let sizedKinds = ["primary": "Primary", "backdrop": "Backdrop", "thumb": "Thumb"]

    /// The artwork `url` points at, or nil when it isn't a link this sizes.
    static func artwork(in url: URL) -> Artwork? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        // `/Items/{id}/Images/{kind}`, with an optional `/{index}`, under any
        // reverse-proxy base path.
        guard let images = parts.lastIndex(where: { $0.caseInsensitiveCompare("Images") == .orderedSame }),
              images >= 2,
              parts[images - 2].caseInsensitiveCompare("Items") == .orderedSame,
              images + 1 < parts.count,
              parts.count - images <= 3,
              let kind = sizedKinds[parts[images + 1].lowercased()]
        else { return nil }
        if images + 2 < parts.count, Int(parts[images + 2]) == nil { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.percentEncodedQueryItems,
              let width = items.first(where: { $0.name == "maxWidth" })?.value.flatMap(Int.init),
              width > 0
        else { return nil }
        return Artwork(kind: kind, maxWidth: width, url: url, components: components, queryItems: items)
    }

    /// The width artwork drawn in a box `pixelSize` big needs. Filled artwork
    /// covers the box, so it can need more width than the box has.
    static func neededWidth(pixelSize: CGSize, fills: Bool, aspect: CGFloat) -> CGFloat {
        guard fills, aspect > 0, aspect.isFinite else { return pixelSize.width }
        return max(pixelSize.width, pixelSize.height * aspect)
    }

    /// The smallest width at or above `needed`, never over `ceiling`. A width
    /// a pixel or two short still counts, so rounding can't push a card up a
    /// size.
    static func width(for needed: CGFloat, ceiling: Int) -> Int {
        let fitting = widths.first { CGFloat($0) >= needed - 2 } ?? ceiling
        return min(fitting, ceiling)
    }

    /// `url` asking for the width artwork drawn at `pixelSize` needs. Returns
    /// `url` itself when it isn't sized, when the box is empty, or when the
    /// width wouldn't be smaller than the link's own.
    ///
    /// `aspect` is the image's width over its height when it's known; the
    /// artwork kind's usual shape stands in otherwise.
    static func sizedURL(
        _ url: URL,
        pixelSize: CGSize,
        fills: Bool,
        aspect: CGFloat? = nil,
        sizesArtwork: Bool = platformSizesArtwork
    ) -> URL {
        guard sizesArtwork, let artwork = artwork(in: url),
              let width = artwork.width(pixelSize: pixelSize, fills: fills, aspect: aspect)
        else { return url }
        return artwork.url(width: width)
    }

    /// `url` with `maxWidth` set to `width`, or unchanged when that's the
    /// width it already asks for or it isn't sized.
    static func url(_ url: URL, width: Int) -> URL {
        artwork(in: url)?.url(width: width) ?? url
    }

    /// Every width `url` may be loaded at, smallest first, ending with its
    /// own; empty when it isn't sized.
    static func availableWidths(of url: URL) -> [Int] {
        artwork(in: url)?.availableWidths ?? []
    }

    /// The same artwork at every width: the link without `maxWidth`. Links
    /// this doesn't size are their own identity.
    static func identity(of url: URL) -> URL {
        artwork(in: url)?.identity ?? url
    }
}

/// The shapes of artwork Vivid has decoded, so the next box it's drawn in
/// asks for the right width straight away instead of guessing from its kind.
/// Bounded: it starts again once it holds a few thousand entries.
final class ServerArtworkAspects: Sendable {
    static let shared = ServerArtworkAspects()

    private static let limit = 4096
    private let aspects = Mutex<[URL: CGFloat]>([:])

    /// The recorded width over height of the artwork `url` points at.
    func aspect(of url: URL) -> CGFloat? {
        let key = ServerArtworkSizing.identity(of: url)
        return aspects.withLock { $0[key] }
    }

    /// The recorded width over height of `artwork`.
    func aspect(of artwork: ServerArtworkSizing.Artwork) -> CGFloat? {
        let key = artwork.identity
        return aspects.withLock { $0[key] }
    }

    /// Records the shape of a decoded image of the artwork `url` points at.
    /// Does nothing for links that aren't sized.
    func record(_ pixelSize: CGSize, for url: URL) {
        guard pixelSize.width > 0, pixelSize.height > 0,
              let key = ServerArtworkSizing.artwork(in: url)?.identity else { return }
        let aspect = pixelSize.width / pixelSize.height
        aspects.withLock { aspects in
            if aspects[key] == nil, aspects.count >= Self.limit { aspects.removeAll(keepingCapacity: true) }
            aspects[key] = aspect
        }
    }

    func removeAll() {
        aspects.withLock { $0.removeAll() }
    }
}

/// What the disk held when a box last checked for a wider saved copy of its
/// artwork, per scope and drawn link, so each artwork and width is read from
/// disk once a session rather than on every appearance. Bounded like
/// ``ServerArtworkAspects``, and cleared on an account switch.
final class ServerArtworkSavedCopies: Sendable {
    static let shared = ServerArtworkSavedCopies()

    private static let limit = 4096
    /// nil inside: checked, and nothing wider is saved.
    private let answers = Mutex<[String: URL?]>([:])

    private static func key(_ url: URL, _ scope: String) -> String {
        scope + "|" + url.absoluteString
    }

    /// nil when not checked; `.some(nil)` when nothing wider is saved.
    func answer(for drawn: URL, cacheScope: String) -> URL?? {
        let key = Self.key(drawn, cacheScope)
        return answers.withLock { $0[key] }
    }

    func record(_ wider: URL?, for drawn: URL, cacheScope: String) {
        let key = Self.key(drawn, cacheScope)
        answers.withLock { answers in
            if answers[key] == nil, answers.count >= Self.limit { answers.removeAll(keepingCapacity: true) }
            answers[key] = .some(wider)
        }
    }

    func removeAll() {
        answers.withLock { $0.removeAll() }
    }
}
