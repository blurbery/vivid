#if os(tvOS)
import XCTest
@testable import VividTV

/// The sums behind Live's page on Apple TV: whose poster shows, how big a
/// logo is drawn and what the words say about a channel.
@MainActor
final class TVLiveLayoutTests: XCTestCase {
    /// Every title brings its own poster, and something to add its first
    /// title's. The rest keep an empty place.
    func testThePosterIsTheTitlesOwn() {
        let film = LiveTitle(id: "f", kind: .movie, title: "Film", posterURL: "http://live.invalid/f.jpg", backdropURL: "http://live.invalid/b.jpg")
        let programme = LiveProgramme(channelID: "c", start: .now, end: .now.addingTimeInterval(60), title: film, episode: nil)
        XCTAssertEqual(TVLivePoster.title(for: .programme(programme)), film)
        XCTAssertEqual(TVLivePoster.request(for: film, scale: 2)?.url.absoluteString, "http://live.invalid/f.jpg")
        let candidate = LiveCandidate(source: .collection(id: "x", kind: .regular, libraryID: 1), name: "X", contents: .init([film], count: 1, isWhole: true))
        XCTAssertEqual(TVLivePoster.title(for: .source(candidate)), film)
        XCTAssertNil(TVLivePoster.title(for: .invite))
        XCTAssertNil(TVLivePoster.request(for: LiveTitle(id: "n", kind: .movie, title: "None"), scale: 2))
    }

    func testALogoTakesTheSameAreaWhateverItsShape() {
        // A tall one stops at the height that leaves room for the words.
        let square = TVLiveInfoPanel.logoSize(aspect: 1)
        XCTAssertEqual(square, CGSize(width: 130, height: 130))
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
