import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A word of a query can run on past a title's punctuation, as `its` for
/// It's, wherever the other words are, but never past a space.
final class LibrarySearchJoinedWordsTests: XCTestCase {
    /// An index of movies with these titles, numbered from 1.
    private func index(_ titles: String...) -> LibrarySearchIndex {
        LibrarySearchIndex(titles: titles.enumerated().map {
            StudioLibraryDatabase.SearchTitle(contentId: String($0.offset + 1), type: "movie", title: $0.element, year: nil)
        })
    }

    private func assertAllWords(
        _ query: String, find title: String, in index: LibrarySearchIndex, line: UInt = #line
    ) {
        let found = index.search(query)
        XCTAssertEqual(found.map(\.title), [title], query, line: line)
        XCTAssertEqual(found.map(\.tier), [.allWords], query, line: line)
    }

    func testAWordRunsOnPastPunctuationInAnyOrder() {
        let index = index(
            "It's Always Sunny in Philadelphia", "X-Men: Days of Future Past",
            "Spider-Man: Into the Spider-Verse", "Don't Tell Mom the Babysitter's Dead"
        )

        for query in ["its sunny", "sunny its"] {
            assertAllWords(query, find: "It's Always Sunny in Philadelphia", in: index)
        }
        for query in ["xmen past", "past xmen"] {
            assertAllWords(query, find: "X-Men: Days of Future Past", in: index)
        }
        assertAllWords("spiderman spiderverse", find: "Spider-Man: Into the Spider-Verse", in: index)
        assertAllWords("dont mom", find: "Don't Tell Mom the Babysitter's Dead", in: index)
    }

    func testAWordNeverRunsOnPastASpace() {
        // No typo allowance hides the answer: `its` and `xmen` are too short.
        XCTAssertTrue(index("It Shows Sunny Days").search("its sunny").isEmpty)
        XCTAssertTrue(index("X Men of the Past").search("xmen past").isEmpty)
        XCTAssertTrue(index("Car Pet Rescue").search("rescue carpet").isEmpty)
        // Punctuation beside a space doesn't join the words either side.
        XCTAssertTrue(index("X - Men: Past").search("past xmen").isEmpty)
        XCTAssertTrue(index("X-Men: Days of Future Past").search("past mendays").isEmpty)
        // A no-break space and a full-width one are spaces too.
        XCTAssertTrue(index("X\u{A0}Men of the Past").search("xmen past").isEmpty)
        XCTAssertTrue(index("全角\u{3000}空白・映画").search("映画 全角空").isEmpty)
        // The whole query in order still matches whatever the spacing.
        XCTAssertEqual(index("Car Pet Rescue").search("carpet rescue").map(\.tier), [.exact])
    }

    func testAWordRunsOnOnlyFromTheStartOfAWord() {
        XCTAssertTrue(index("Spider-Man: No Way Home").search("home erman").isEmpty)
    }

    func testATypoStaysWithinOneWord() {
        XCTAssertTrue(index("Spider-Man: No Way Home").search("home spidrman").isEmpty)
    }

    func testContiguousMatchesStayAheadAndEarlierMatchesKeepTheirPlace() {
        let homes = index("Spider-Man: No Way Home", "Spider-Man: Homecoming").search("spiderman home")
        XCTAssertEqual(homes.map(\.title), ["Spider-Man: Homecoming", "Spider-Man: No Way Home"])
        XCTAssertEqual(homes.map(\.tier), [.prefix, .allWords])

        // `wa` starts Water by itself, so S.W.A.T. doesn't move that title's
        // match nearer the start and past the other one.
        let water = index("S.W.A.T. on Water and Mud", "Our Water and Mud").search("mud wa")
        XCTAssertEqual(water.map(\.title), ["Our Water and Mud", "S.W.A.T. on Water and Mud"])
    }

    func testAmpersandWithoutSpacesJoinsAndWithSpacesDoesnt() {
        assertAllWords("show tomjerry", find: "Tom&Jerry Kids Show", in: index("Tom&Jerry Kids Show"))
        XCTAssertTrue(index("Tom & Jerry Kids Show").search("show tomjerry").isEmpty)
    }

    func testOtherScripts() {
        let index = index(
            "Человек-паук: Нет пути домой", "スパイダーマン：ノー・ウェイ・ホーム", "사랑·전쟁 이야기", "L’Été-indien d’Amélie"
        )
        assertAllWords("домой человекпаук", find: "Человек-паук: Нет пути домой", in: index)
        assertAllWords("ノーウェイ スパイダーマン", find: "スパイダーマン：ノー・ウェイ・ホーム", in: index)
        assertAllWords("이야기 사랑전쟁", find: "사랑·전쟁 이야기", in: index)
        assertAllWords("amelie lete", find: "L’Été-indien d’Amélie", in: index)
    }
}
