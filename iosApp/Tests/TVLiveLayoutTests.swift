#if os(tvOS)
import XCTest
@testable import VividTV

/// The sums behind Live's page on Apple TV: where the backdrop sits, how big
/// a logo is drawn and what the words say about a channel.
@MainActor
final class TVLiveLayoutTests: XCTestCase {
    private let box = TVLiveArtwork.size
    private let backdrop = CGSize(width: 1920, height: 1080)

    func testTheBackdropPutsItsSubjectClearOfTheWords() {
        // The mock-up's own sums for a subject in the middle of the image.
        let frame = TVLiveArtwork.frame(image: backdrop, subject: CGPoint(x: 0.5, y: 0.45), in: box)
        XCTAssertEqual(frame.width, max(box.width * 0.76, box.height * 16 / 9 * 1.06), accuracy: 0.01)
        XCTAssertEqual(frame.minX + 0.5 * frame.width, box.width * 0.72, accuracy: 0.01)
        XCTAssertEqual(frame.minY + 0.45 * frame.height, box.height * 0.42, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(frame.maxX, box.width)
        // A subject near the top can't be brought down without leaving a
        // gap above the image, so the image stays at the top.
        let high = TVLiveArtwork.frame(image: backdrop, subject: CGPoint(x: 0.5, y: 0.2), in: box)
        XCTAssertEqual(high.minY, 0)
    }

    func testTheBackdropAlwaysReachesTheFarEdgeAndCoversTheHeight() {
        for x in stride(from: CGFloat(0), through: 1, by: 0.05) {
            for y in stride(from: CGFloat(0), through: 1, by: 0.25) {
                let frame = TVLiveArtwork.frame(image: backdrop, subject: CGPoint(x: x, y: y), in: box)
                XCTAssertGreaterThanOrEqual(frame.maxX, box.width - 0.01, "subject \(x), \(y)")
                XCTAssertLessThanOrEqual(frame.minY, 0.01)
                XCTAssertGreaterThanOrEqual(frame.maxY, box.height - 0.01)
                // A subject at the image's far side isn't chased with a
                // great enlargement.
                XCTAssertLessThanOrEqual(frame.width, box.height * 16 / 9 * 1.06 * 1.3 + 0.01)
            }
        }
    }

    func testABackdropOfAnotherShapeKeepsItsShape() {
        let wide = CGSize(width: 2400, height: 1000)
        let frame = TVLiveArtwork.frame(image: wide, subject: TVLiveArtwork.defaultSubject, in: box)
        XCTAssertEqual(frame.width / frame.height, 2.4, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(frame.height, box.height)
        XCTAssertEqual(TVLiveArtwork.frame(image: .zero, subject: .zero, in: box), CGRect(origin: .zero, size: box))
    }

    func testALogoTakesTheSameAreaWhateverItsShape() {
        let square = TVLiveInfoPanel.logoSize(aspect: 1)
        XCTAssertEqual(square.width * square.height, 40_000, accuracy: 1)
        let wide = TVLiveInfoPanel.logoSize(aspect: 4)
        XCTAssertEqual(wide.width * wide.height, 40_000, accuracy: 1)
        // A very long one stops at the column's width and gets shorter.
        let banner = TVLiveInfoPanel.logoSize(aspect: 10)
        XCTAssertEqual(banner.width, 560)
        XCTAssertEqual(banner.height, 56)
    }

    func testTheMenuKnowsItsHeight() {
        // Start Over, four channel rows, Remove: two dividers.
        XCTAssertEqual(TVLiveChannelMenu.height(rows: 6, groups: 3), 24 + 6 * 68 + 2 * 17)
        XCTAssertEqual(TVLiveChannelMenu.height(rows: 3, groups: 3), 24 + 3 * 68 + 2 * 17)
    }

    func testAChannelsSizeIsCountedOnceItIsRead() {
        let films = (0..<5).map { LiveTitle(id: "f\($0)", kind: .movie, title: "Film \($0)", seconds: 7200) }
        let collection = LiveCandidate(source: .collection(id: "c", kind: .regular, libraryID: 1), name: "Films", count: 5)
        XCTAssertEqual(TVLiveInfoPanel.size(of: collection, draft: nil), String(localized: "\(5) titles"))
        let draft = LiveDraft(candidate: collection, titles: films, episodes: [], count: 5, totalSeconds: 36_000,
                              seed: 1, anchor: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(TVLiveInfoPanel.size(of: collection, draft: draft),
                       "\(String(localized: "\(5) titles")) · \(String(localized: "\(10) hours"))")
        XCTAssertTrue(TVLiveInfoPanel.contents(of: draft)?.hasPrefix("Film 0, Film 1, Film 2") ?? false)
        XCTAssertNil(TVLiveInfoPanel.size(of: LiveCandidate(source: .studio(brandID: "s"), name: "Studio"), draft: nil))
        // Before it's read, the first few titles say what's in it.
        var known = collection
        known.contents = .init(films, count: nil, isWhole: true)
        XCTAssertEqual(TVLiveInfoPanel.size(of: known, draft: nil), TVLiveInfoPanel.size(of: collection, draft: draft))
        XCTAssertEqual(known.contents.flatMap(TVLiveInfoPanel.words(for:)), TVLiveInfoPanel.contents(of: draft))
        let few = LiveCandidate.Contents(Array(films.prefix(3)), count: nil, isWhole: true)
        XCTAssertEqual(TVLiveInfoPanel.words(for: few), ["Film 0", "Film 1", "Film 2"].formatted(.list(type: .and, width: .narrow)))
        let some = LiveCandidate.Contents(films, count: 40, isWhole: false)
        XCTAssertEqual(TVLiveInfoPanel.words(for: some), String(localized: "\("Film 0, Film 1, Film 2") and \(37) more"))
        let unknown = LiveCandidate.Contents(films, count: nil, isWhole: false)
        XCTAssertEqual(TVLiveInfoPanel.words(for: unknown), String(localized: "\("Film 0, Film 1, Film 2") and more"))
        let series = LiveCandidate.Contents(series: LiveTitle(id: "s", kind: .series, title: "S", overview: "About it."))
        XCTAssertEqual(TVLiveInfoPanel.words(for: series), "About it.")
        // More than three days is counted in days.
        let long = LiveDraft(candidate: collection, titles: films, episodes: [], count: 5, totalSeconds: 5 * 86_400,
                             seed: 1, anchor: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertTrue(TVLiveInfoPanel.size(of: collection, draft: long)?.hasSuffix(String(localized: "\(5) days")) ?? false)
    }
}
#endif
