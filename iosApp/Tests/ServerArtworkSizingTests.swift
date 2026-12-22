import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby and Jellyfin artwork links ask for a width that fits where the
/// artwork is drawn on iPhone and iPad, and stay as they are on Apple TV.
final class ServerArtworkSizingTests: XCTestCase {
    private let poster = URL(string: "https://media.example/emby/Items/abc123/Images/Primary?tag=t1&maxWidth=780&quality=90")!
    private let backdrop = URL(string: "https://media.example/Items/abc123/Images/Backdrop?tag=t2&maxWidth=1920&quality=90")!

    private func width(_ url: URL) -> Int? {
        ServerArtworkSizing.artwork(in: url)?.maxWidth
    }

    #if os(iOS)
    func testCatalogueLookaheadUsesTheDisplayedDecodeAndSavedWidth() throws {
        let scope = "grid-" + UUID().uuidString
        let box = CGSize(width: 396, height: 594)
        let row = CatalogPosterRow(urls: [poster], pixelSize: box, scope: scope)
        let drawn = PosterImageCache.displayRequest(url: ServerArtworkSizing.url(poster, width: 500), pixelSize: box, cacheScope: scope)
        defer { ServerArtworkSavedCopies.shared.removeAll() }
        PosterImageCache.recordSavedCopy(nil, for: drawn)
        let warm = try XCTUnwrap(row.request(for: poster))
        XCTAssertEqual(warm.priority, .low)
        XCTAssertEqual(warm, drawn)
        PosterImageCache.recordSavedCopy(poster, for: drawn)
        XCTAssertEqual(row.request(for: poster), PosterImageCache.displayRequest(url: poster, pixelSize: box, cacheScope: scope))
    }
    #endif

    // MARK: - Which links

    func testRecognisesEmbyAndJellyfinArtworkLinks() {
        XCTAssertEqual(ServerArtworkSizing.artwork(in: poster)?.kind, "Primary")
        XCTAssertEqual(ServerArtworkSizing.artwork(in: poster)?.maxWidth, 780)
        XCTAssertEqual(ServerArtworkSizing.artwork(in: backdrop)?.kind, "Backdrop")
        XCTAssertEqual(ServerArtworkSizing.artwork(in: backdrop)?.maxWidth, 1920)
        // A base path that itself contains `Items` or `Images`.
        let based = URL(string: "https://media.example/Images/Items/jf/Items/abc/Images/Primary?maxWidth=780")!
        XCTAssertEqual(ServerArtworkSizing.artwork(in: based)?.kind, "Primary")
        let indexed = URL(string: "https://media.example/jf/Items/abc/Images/Backdrop/0?maxWidth=1920")!
        XCTAssertEqual(ServerArtworkSizing.artwork(in: indexed)?.kind, "Backdrop")
        let thumb = URL(string: "https://media.example/items/abc/images/thumb?maxWidth=780&quality=90")!
        XCTAssertEqual(ServerArtworkSizing.artwork(in: thumb)?.kind, "Thumb")
    }

    func testLeavesOtherLinksAlone() {
        let others = [
            // Logos keep their width.
            "https://media.example/Items/abc/Images/Logo?tag=t&maxWidth=780&quality=90",
            // No width to change.
            "https://media.example/Items/abc/Images/Primary?tag=t",
            "https://media.example/Items/abc/Images/Primary?maxWidth=wide",
            // A user's picture, not an item's.
            "https://media.example/Users/u1/Images/Primary?maxWidth=780",
            // Not an image index.
            "https://media.example/Items/abc/Images/Backdrop/first?maxWidth=1920",
            "https://media.example/Items/abc/Images/Backdrop/0/extra?maxWidth=1920",
            // Silo and TMDb.
            "https://silo.example/api/v1/images/poster/42.jpg?image_size=large",
            "https://image.tmdb.org/t/p/w780/poster.jpg",
        ].map { URL(string: $0)! }
        for url in others {
            XCTAssertNil(ServerArtworkSizing.artwork(in: url), url.absoluteString)
            XCTAssertEqual(ServerArtworkSizing.sizedURL(url, pixelSize: CGSize(width: 100, height: 150), fills: true, sizesArtwork: true), url)
        }
    }

    // MARK: - Widths

    func testCardsAskForTheWidthTheyDraw() {
        // A 132 pt Home poster at 3x.
        let card = ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 396, height: 594), fills: true, sizesArtwork: true)
        XCTAssertEqual(width(card), 500)
        // A 132 pt Home poster at 2x.
        XCTAssertEqual(width(ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 264, height: 396), fills: true, sizesArtwork: true)), 300)
        // A 240 pt Home still at 3x.
        let still = ServerArtworkSizing.sizedURL(backdrop, pixelSize: CGSize(width: 720, height: 405), fills: true, sizesArtwork: true)
        XCTAssertEqual(width(still), 780)
    }

    func testOnlyTheWidthChanges() {
        let card = ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 396, height: 594), fills: true, sizesArtwork: true)
        XCTAssertEqual(card.absoluteString, "https://media.example/emby/Items/abc123/Images/Primary?tag=t1&maxWidth=500&quality=90")
    }

    func testLargeArtworkKeepsItsLink() {
        // A detail hero: a background filling a tall iPhone box.
        let hero = ServerArtworkSizing.sizedURL(backdrop, pixelSize: CGSize(width: 1206, height: 1650), fills: true, sizesArtwork: true)
        XCTAssertEqual(hero, backdrop)
        // Never more than the link asked for.
        let big = ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 2000, height: 3000), fills: true, sizesArtwork: true)
        XCTAssertEqual(big, poster)
        let photo = URL(string: "https://media.example/Items/p1/Images/Primary?tag=t&maxWidth=300")!
        XCTAssertEqual(ServerArtworkSizing.sizedURL(photo, pixelSize: CGSize(width: 240, height: 240), fills: true, sizesArtwork: true), photo)
    }

    func testFilledBoxesCoverTheirHeight() {
        // A 16:9 background filling a square box needs width for its height.
        let square = ServerArtworkSizing.sizedURL(backdrop, pixelSize: CGSize(width: 400, height: 400), fills: true, sizesArtwork: true)
        XCTAssertEqual(width(square), 780)
        // Fitted artwork never needs more than the box's width.
        let fitted = ServerArtworkSizing.sizedURL(backdrop, pixelSize: CGSize(width: 400, height: 400), fills: false, sizesArtwork: true)
        XCTAssertEqual(width(fitted), 500)
    }

    func testKnownShapeReplacesTheGuess() {
        // An Emby episode's primary image is a 16:9 still. In a poster box it
        // needs the full width once its shape is known.
        let box = CGSize(width: 396, height: 594)
        XCTAssertEqual(width(ServerArtworkSizing.sizedURL(poster, pixelSize: box, fills: true, sizesArtwork: true)), 500)
        XCTAssertEqual(width(ServerArtworkSizing.sizedURL(poster, pixelSize: box, fills: true, aspect: 16 / 9, sizesArtwork: true)), 780)
    }

    func testRoundingCannotPushACardUpAWidth() {
        XCTAssertEqual(ServerArtworkSizing.width(for: 501.5, ceiling: 780), 500)
        XCTAssertEqual(ServerArtworkSizing.width(for: 503, ceiling: 780), 780)
        XCTAssertEqual(ServerArtworkSizing.width(for: 0, ceiling: 780), 300)
        XCTAssertEqual(ServerArtworkSizing.width(for: 5000, ceiling: 1920), 1920)
        XCTAssertEqual(ServerArtworkSizing.width(for: 600, ceiling: 640), 640)
    }

    func testEmptyBoxesAndAppleTVKeepTheLink() {
        XCTAssertEqual(ServerArtworkSizing.sizedURL(poster, pixelSize: .zero, fills: true, sizesArtwork: true), poster)
        XCTAssertEqual(ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 396, height: 594), fills: true, sizesArtwork: false), poster)
        #if os(tvOS)
        XCTAssertFalse(ServerArtworkSizing.platformSizesArtwork)
        XCTAssertEqual(ServerArtworkSizing.sizedURL(poster, pixelSize: CGSize(width: 396, height: 594), fills: true), poster)
        #else
        XCTAssertTrue(ServerArtworkSizing.platformSizesArtwork)
        #endif
    }

    // MARK: - One artwork, several widths

    func testWidthsShareOneIdentity() {
        let small = ServerArtworkSizing.url(poster, width: 300)
        XCTAssertEqual(width(small), 300)
        XCTAssertEqual(ServerArtworkSizing.identity(of: small), ServerArtworkSizing.identity(of: poster))
        XCTAssertEqual(ServerArtworkSizing.identity(of: poster).absoluteString, "https://media.example/emby/Items/abc123/Images/Primary?tag=t1&quality=90")
        let other = URL(string: "https://artwork.example/backdrop")!
        XCTAssertEqual(ServerArtworkSizing.identity(of: other), other)
        XCTAssertEqual(ServerArtworkSizing.availableWidths(of: poster), [300, 500, 780])
        XCTAssertEqual(ServerArtworkSizing.availableWidths(of: backdrop), [300, 500, 780, 1280, 1920])
        XCTAssertEqual(ServerArtworkSizing.availableWidths(of: other), [])
    }

    /// A view keeps its bitmap up while another width of the same artwork
    /// loads, as it does across decoded sizes, but not for other artwork.
    func testAnotherWidthOfTheSameArtworkCanStandIn() {
        let shown = PosterImageCache.displayRequest(url: ServerArtworkSizing.url(poster, width: 500), pixelSize: CGSize(width: 396, height: 594))
        let wider = PosterImageCache.displayRequest(url: poster, pixelSize: CGSize(width: 600, height: 900))
        XCTAssertTrue(wider.isSameArtwork(as: shown))
        let otherItem = URL(string: "https://media.example/emby/Items/zzz/Images/Primary?tag=t1&maxWidth=500&quality=90")!
        XCTAssertFalse(wider.isSameArtwork(as: PosterImageCache.displayRequest(url: otherItem, pixelSize: CGSize(width: 396, height: 594))))
    }

    func testRemembersShapesOfSizedArtworkOnly() {
        let aspects = ServerArtworkAspects()
        aspects.record(CGSize(width: 780, height: 439), for: ServerArtworkSizing.url(poster, width: 500))
        XCTAssertEqual(aspects.aspect(of: poster) ?? 0, 780.0 / 439.0, accuracy: 0.001)
        let other = URL(string: "https://artwork.example/backdrop")!
        aspects.record(CGSize(width: 100, height: 100), for: other)
        XCTAssertNil(aspects.aspect(of: other))
        aspects.record(.zero, for: backdrop)
        XCTAssertNil(aspects.aspect(of: backdrop))
        aspects.removeAll()
        XCTAssertNil(aspects.aspect(of: poster))
    }

    // MARK: - Warmed cards

    private func forget(_ url: URL, scope: String) {
        VividImagePipeline.shared.cache.removeCachedImage(for: PosterImageCache.cardRequest(for: url, cacheScope: scope), caches: .memory)
    }

    private func warm(_ url: URL, scope: String) {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 3)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 3))
        }
        VividImagePipeline.shared.cache[PosterImageCache.cardRequest(for: url, cacheScope: scope)] = VividImageContainer(image)
    }

    func testDisplayLoadsTheWidthItNeeds() {
        let scope = "sizing-" + UUID().uuidString
        let box = CGSize(width: 396, height: 594)
        let display = PosterImageCache.displayArtwork(for: poster, pixelSize: box, fills: true, cacheScope: scope, sizesArtwork: true)
        XCTAssertEqual(display.url.flatMap(width), 500)
        XCTAssertNil(display.warmed)
    }

    func testEmptyBoxWaitsForLayout() {
        let display = PosterImageCache.displayArtwork(for: poster, pixelSize: .zero, fills: true, cacheScope: "sizing", sizesArtwork: true)
        XCTAssertNil(display.url)
        XCTAssertNil(display.warmed)
    }

    func testCardWarmedWiderIsReusedNotFetchedAgain() {
        let scope = "sizing-" + UUID().uuidString
        let warmed = ServerArtworkSizing.url(poster, width: 780)
        warm(warmed, scope: scope)
        defer { forget(warmed, scope: scope) }
        let display = PosterImageCache.displayArtwork(for: poster, pixelSize: CGSize(width: 396, height: 594), fills: true, cacheScope: scope, sizesArtwork: true)
        XCTAssertEqual(display.url, warmed)
        XCTAssertNotNil(display.warmed)
        XCTAssertFalse(display.standsIn)
    }

    func testCardWarmedNarrowerStandsInWhileTheWidthLoads() {
        let scope = "sizing-" + UUID().uuidString
        let narrow = ServerArtworkSizing.url(poster, width: 300)
        warm(narrow, scope: scope)
        defer { forget(narrow, scope: scope) }
        let display = PosterImageCache.displayArtwork(for: poster, pixelSize: CGSize(width: 396, height: 594), fills: true, cacheScope: scope, sizesArtwork: true)
        XCTAssertEqual(display.url.flatMap(width), 500)
        XCTAssertNotNil(display.warmed)
        // Only a stand-in: the box still checks the disk for a wider copy.
        XCTAssertTrue(display.standsIn)
    }

    /// Artwork an earlier build saved at full width still shows: a card
    /// whose own width isn't on disk loads a wider copy that is.
    func testWiderCopyOnDiskIsLoadedInsteadOfTheDrawnWidth() {
        let wanted = ServerArtworkSizing.url(poster, width: 500)
        // Only the full width is on disk.
        XCTAssertEqual(PosterImageCache.cachedWiderURL(for: poster, wanted: wanted) { $0 == self.poster }, poster)
        // The narrowest wider copy wins.
        let at780 = ServerArtworkSizing.url(backdrop, width: 780)
        let wantedStill = ServerArtworkSizing.url(backdrop, width: 500)
        XCTAssertEqual(
            PosterImageCache.cachedWiderURL(for: backdrop, wanted: wantedStill) { $0 == at780 || $0 == self.backdrop },
            at780
        )
        // The drawn width on disk, nothing wider, or a full-width link: load as drawn.
        XCTAssertNil(PosterImageCache.cachedWiderURL(for: poster, wanted: wanted) { _ in true })
        XCTAssertNil(PosterImageCache.cachedWiderURL(for: poster, wanted: wanted) { _ in false })
        XCTAssertNil(PosterImageCache.cachedWiderURL(for: poster, wanted: poster) { _ in true })
        // Another item's artwork never stands in.
        let other = URL(string: "https://media.example/emby/Items/zzz/Images/Primary?tag=t1&maxWidth=500&quality=90")!
        XCTAssertNil(PosterImageCache.cachedWiderURL(for: poster, wanted: other) { _ in true })
    }

    /// The disk is checked once per artwork and width, before the drawn
    /// width loads, and never for artwork already decoded in memory.
    func testSavedCopyIsCheckedOnceBeforeTheDrawnWidthLoads() {
        let scope = "sizing-" + UUID().uuidString
        let box = CGSize(width: 396, height: 594)
        let drawn = PosterImageCache.displayRequest(url: ServerArtworkSizing.url(poster, width: 500), pixelSize: box, cacheScope: scope)
        defer { ServerArtworkSavedCopies.shared.removeAll() }
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .pending)
        ServerArtworkSavedCopies.shared.record(poster, for: drawn.url, cacheScope: scope)
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .wider(poster))
        ServerArtworkSavedCopies.shared.record(nil, for: drawn.url, cacheScope: scope)
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .none)
        // Another account's scope is checked on its own.
        let elsewhere = PosterImageCache.displayRequest(url: drawn.url, pixelSize: box, cacheScope: scope + "-other")
        XCTAssertEqual(PosterImageCache.savedCopy(for: elsewhere, original: poster, sizesArtwork: true), .pending)
    }

    /// A link saved on another of the server's addresses is moved onto the
    /// one in use when its request is built. The disk check's answer must be
    /// kept under that moved link, or the card would wait for it forever.
    func testSavedCopyAnswerFollowsTheAddressInUse() {
        let previous = VividImageRequest.rebasedURL
        VividImageRequest.rebasedURL = { url in
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if parts?.host == "media.example" { parts?.host = "remote.example" }
            return parts?.url ?? url
        }
        defer {
            VividImageRequest.rebasedURL = previous
            ServerArtworkSavedCopies.shared.removeAll()
        }
        let scope = "sizing-" + UUID().uuidString
        let saved = ServerArtworkSizing.url(poster, width: 500)
        let drawn = PosterImageCache.displayRequest(url: saved, pixelSize: CGSize(width: 396, height: 594), cacheScope: scope)
        XCTAssertEqual(drawn.url.host, "remote.example")
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .pending)
        PosterImageCache.recordSavedCopy(poster, for: drawn)
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .wider(poster))
        PosterImageCache.recordSavedCopy(nil, for: drawn)
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .none)
        // A warm's answer, from the saved link, is found by the card too.
        let other = ServerArtworkSizing.url(backdrop, width: 500)
        let otherDrawn = PosterImageCache.displayRequest(url: other, pixelSize: CGSize(width: 480, height: 270), cacheScope: scope)
        XCTAssertEqual(PosterImageCache.warmURL(for: other, cacheScope: scope, sizesArtwork: true), other)
        XCTAssertEqual(PosterImageCache.savedCopy(for: otherDrawn, original: backdrop, sizesArtwork: true), .none)
    }

    func testSavedCopyIsSkippedWhereItCantHelp() {
        let scope = "sizing-" + UUID().uuidString
        let box = CGSize(width: 396, height: 594)
        // Full width, Apple TV, no link, and links this doesn't size.
        let full = PosterImageCache.displayRequest(url: poster, pixelSize: box, cacheScope: scope)
        XCTAssertEqual(PosterImageCache.savedCopy(for: full, original: poster, sizesArtwork: true), .notNeeded)
        let drawn = PosterImageCache.displayRequest(url: ServerArtworkSizing.url(poster, width: 500), pixelSize: box, cacheScope: scope)
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: false), .notNeeded)
        XCTAssertEqual(PosterImageCache.savedCopy(for: nil, original: poster, sizesArtwork: true), .notNeeded)
        let other = URL(string: "https://artwork.example/backdrop")!
        let plain = PosterImageCache.displayRequest(url: other, pixelSize: box, cacheScope: scope)
        XCTAssertEqual(PosterImageCache.savedCopy(for: plain, original: other, sizesArtwork: true), .notNeeded)
        // Already decoded in memory: shown straight away, no disk read.
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 3)).image { _ in }
        VividImagePipeline.shared.cache[drawn] = VividImageContainer(image)
        defer { VividImagePipeline.shared.cache.removeCachedImage(for: drawn, caches: .memory) }
        XCTAssertEqual(PosterImageCache.savedCopy(for: drawn, original: poster, sizesArtwork: true), .notNeeded)
    }

    /// Warms never download a width the disk already covers with a wider
    /// copy, as after an update when only full widths are saved.
    func testWarmsReuseAWiderSavedCopy() throws {
        let card = try XCTUnwrap(ServerArtworkSizing.artwork(in: ServerArtworkSizing.url(backdrop, width: 500)))
        let at780 = ServerArtworkSizing.url(backdrop, width: 780)
        XCTAssertEqual(PosterImageCache.warmURL(for: card) { $0 == at780 || $0 == self.backdrop }, at780)
        XCTAssertEqual(PosterImageCache.warmURL(for: card) { $0 == card.url }, card.url)
        XCTAssertEqual(PosterImageCache.warmURL(for: card) { _ in false }, card.url)
        // A poster link's full width, beyond any wider step it never asked for.
        let posterCard = try XCTUnwrap(ServerArtworkSizing.artwork(in: ServerArtworkSizing.url(poster, width: 500)))
        XCTAssertEqual(PosterImageCache.warmURL(for: posterCard) { $0 == self.poster }, poster)
        // Apple TV and links this doesn't size warm as given, without a disk read.
        XCTAssertEqual(PosterImageCache.warmURL(for: ServerArtworkSizing.url(poster, width: 500), sizesArtwork: false), ServerArtworkSizing.url(poster, width: 500))
        let other = URL(string: "https://artwork.example/backdrop")!
        XCTAssertEqual(PosterImageCache.warmURL(for: other), other)
    }

    func testAppleTVLoadsTheLinkAsGiven() {
        let scope = "sizing-" + UUID().uuidString
        warm(poster, scope: scope)
        defer { forget(poster, scope: scope) }
        let display = PosterImageCache.displayArtwork(for: poster, pixelSize: CGSize(width: 396, height: 594), fills: true, cacheScope: scope, sizesArtwork: false)
        XCTAssertEqual(display.url, poster)
        XCTAssertNotNil(display.warmed)
        let empty = PosterImageCache.displayArtwork(for: poster, pixelSize: .zero, fills: true, cacheScope: scope, sizesArtwork: false)
        XCTAssertEqual(empty.url, poster)
    }

    func testOddQueriesKeepOneIdentity() {
        // Only the width in the query: the identity has no query left.
        let bare = URL(string: "https://media.example/Items/abc/Images/Primary?maxWidth=780")!
        XCTAssertEqual(ServerArtworkSizing.identity(of: bare).absoluteString, "https://media.example/Items/abc/Images/Primary")
        // A repeated width: the first is read, and every copy changes together.
        let twice = URL(string: "https://media.example/Items/abc/Images/Primary?maxWidth=780&tag=t&maxWidth=780")!
        XCTAssertEqual(ServerArtworkSizing.artwork(in: twice)?.maxWidth, 780)
        XCTAssertEqual(ServerArtworkSizing.url(twice, width: 300).absoluteString, "https://media.example/Items/abc/Images/Primary?maxWidth=300&tag=t&maxWidth=300")
        XCTAssertEqual(ServerArtworkSizing.identity(of: twice).absoluteString, "https://media.example/Items/abc/Images/Primary?tag=t")
        // Percent-encoded values stay as they were.
        let encoded = URL(string: "https://media.example/Items/abc/Images/Primary?tag=a%2Fb&maxWidth=780")!
        XCTAssertEqual(ServerArtworkSizing.url(encoded, width: 500).absoluteString, "https://media.example/Items/abc/Images/Primary?tag=a%2Fb&maxWidth=500")
    }

    func testDisplayUsesARecordedShape() {
        let item = URL(string: "https://media.example/emby/Items/\(UUID().uuidString)/Images/Primary?tag=t&maxWidth=780&quality=90")!
        let box = CGSize(width: 396, height: 594)
        let scope = "sizing-" + UUID().uuidString
        XCTAssertEqual(PosterImageCache.displayArtwork(for: item, pixelSize: box, fills: true, cacheScope: scope, sizesArtwork: true).url.flatMap(width), 500)
        ServerArtworkAspects.shared.record(CGSize(width: 500, height: 281), for: ServerArtworkSizing.url(item, width: 500))
        defer { ServerArtworkAspects.shared.removeAll() }
        XCTAssertEqual(PosterImageCache.displayArtwork(for: item, pixelSize: box, fills: true, cacheScope: scope, sizesArtwork: true).url.flatMap(width), 780)
    }

    #if os(iOS)
    @MainActor
    func testCardWarmsMatchTheCardsThatDrawThem() {
        let scale = PosterImageCache.displayScale
        func drawn(_ url: URL, _ size: CGSize) -> URL? {
            PosterImageCache.displayArtwork(
                for: url,
                pixelSize: CGSize(width: size.width * scale, height: size.height * scale),
                fills: true,
                cacheScope: "sizing-" + UUID().uuidString
            ).url
        }
        XCTAssertEqual(PosterImageCache.cardWarmURL(for: poster, width: 132, isStill: false), drawn(poster, CGSize(width: 132, height: 198)))
        XCTAssertEqual(PosterImageCache.cardWarmURL(for: backdrop, width: 240, isStill: true), drawn(backdrop, CGSize(width: 240, height: 135)))
        // A still card that falls back to a poster image is warmed for the
        // still's box, which is the box it's drawn in.
        XCTAssertEqual(PosterImageCache.cardWarmURL(for: poster, width: 240, isStill: true), drawn(poster, CGSize(width: 240, height: 135)))
        // Browse's grid cards are 120 by 198 points, not 2:3, and still land
        // on the same width as the 2:3 warm.
        XCTAssertEqual(PosterImageCache.cardWarmURL(for: poster, width: 120, isStill: false), drawn(poster, CGSize(width: 120, height: 198)))
        let logo = URL(string: "https://media.example/Items/abc/Images/Logo?maxWidth=780")!
        XCTAssertEqual(PosterImageCache.cardWarmURL(for: logo, width: 132, isStill: false), logo)
    }

    /// The warms size a row's artwork as stills exactly where Home's rails
    /// draw stills.
    func testRowsThatDrawStills() throws {
        func row(_ type: String, itemTypes: [String]) throws -> ResolvedSection {
            let items = try itemTypes.enumerated().map { index, kind in
                try JSONDecoder().decode(
                    SectionItem.self,
                    from: JSONSerialization.data(withJSONObject: ["contentId": "\(type)-\(index)", "type": kind, "title": "Item"])
                )
            }
            return ResolvedSection(
                id: type, sectionType: type, title: type, featured: false, itemLimit: nil, totalCount: nil,
                isCustom: false, customized: false, items: items
            )
        }
        XCTAssertTrue(HomeFeedMeta.usesStills(try row("continue_watching", itemTypes: ["movie"])))
        XCTAssertTrue(HomeFeedMeta.usesStills(try row("in_progress", itemTypes: ["movie"])))
        XCTAssertTrue(HomeFeedMeta.usesStills(try row("next_up", itemTypes: ["movie", "episode"])))
        XCTAssertFalse(HomeFeedMeta.usesStills(try row("next_up", itemTypes: ["movie"])))
        XCTAssertFalse(HomeFeedMeta.usesStills(try row("latest", itemTypes: ["episode"])))
    }

    @MainActor
    func testHomeCardWarmsFollowTheRowNotTheArtwork() {
        let scale = TVHomeCardPreferences.shared.presentation.posterSize.scale
        XCTAssertEqual(
            PosterImageCache.homeCardURL(for: poster, isStill: true),
            PosterImageCache.cardWarmURL(for: poster, width: HomeFeedMetrics.stillWidth * scale, isStill: true)
        )
        XCTAssertEqual(
            PosterImageCache.homeCardURL(for: poster, isStill: false),
            PosterImageCache.cardWarmURL(for: poster, width: HomeFeedMetrics.posterWidth * scale, isStill: false)
        )
    }
    #endif
}
