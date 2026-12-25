import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A title's year or its initials find it too, as `dune 2021` and `lotr`.
/// Both only add titles: what a query finds as typed keeps its place, above
/// all a title with a number in its name.
final class SearchYearAndInitialsTests: XCTestCase {
    /// An index of movies with these titles and years, numbered from 1.
    private func index(_ titles: (String, Int?)...) -> LibrarySearchIndex {
        LibrarySearchIndex(titles: titles.enumerated().map {
            StudioLibraryDatabase.SearchTitle(
                contentId: String($0.offset + 1), type: "movie", title: $0.element.0, year: $0.element.1
            )
        })
    }

    private func index(named titles: String...) -> LibrarySearchIndex {
        LibrarySearchIndex(titles: titles.enumerated().map {
            StudioLibraryDatabase.SearchTitle(contentId: String($0.offset + 1), type: "movie", title: $0.element, year: nil)
        })
    }

    private func item(_ id: String, _ title: String, year: Int? = nil) throws -> BrowseItem {
        var object: [String: Any] = ["contentId": id, "type": "movie", "title": title]
        if let year { object["year"] = year }
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: Reading a year

    func testAYearIsReadFromEitherEndOfALongerQuery() {
        func readings(_ query: String) -> [String] {
            SearchYear.readings(of: query).map { "\($0.year) \(SearchMatching.key($0.title))" }
        }
        XCTAssertEqual(readings("dune 2021"), ["2021 dune"])
        XCTAssertEqual(readings("2021 dune"), ["2021 dune"])
        XCTAssertEqual(readings("Dune (2021)"), ["2021 dune"])
        XCTAssertEqual(readings("2001 1968"), ["1968 2001", "2001 1968"])
        for query in ["", "?!", "1917", "(2012)", "dune", "dune 202", "dune 20211", "dune2021", "se7en 0000", "the 2021 dune"] {
            XCTAssertEqual(readings(query), [], query)
        }
    }

    // MARK: Year

    func testAYearFindsOnlyThatYearsTitle() {
        let index = index(("Dune", 1984), ("Dune", 2021), ("Dune: Part Two", 2024), ("Dune", nil), ("Arrival", 2021))

        for query in ["dune 2021", "2021 dune", "Dune (2021)"] {
            let found = index.search(query)
            XCTAssertEqual(found.map(\.contentId), ["2"], query)
            XCTAssertEqual(found.map(\.tier), [.year], query)
            XCTAssertEqual(found.map(\.isStrong), [true], query)
            XCTAssertEqual(found.map(\.matchesAsTyped), [false], query)
        }
        XCTAssertEqual(index.search("dune 1984").map(\.contentId), ["1"])
        XCTAssertTrue(index.search("dune 1999").isEmpty)
        XCTAssertTrue(index.search("dune 2021", types: ["series"]).isEmpty)
    }

    func testTitlesWithANumberInTheirNameAreFoundAsBefore() {
        let index = index(
            ("1917", 2019), ("2012", 2009), ("2001: A Space Odyssey", 1968), ("Blade Runner", 1982),
            ("Blade Runner 2049", 2017), ("Wonder Woman 1984", 2020)
        )

        for (query, title) in [
            ("1917", "1917"), ("2012", "2012"), ("2001 a space odyssey", "2001: A Space Odyssey"),
            ("blade runner 2049", "Blade Runner 2049"), ("wonder woman 1984", "Wonder Woman 1984"),
        ] {
            XCTAssertEqual(index.search(query).map(\.title), [title], query)
            XCTAssertEqual(index.search(query).map(\.tier), [.exact], query)
        }
        XCTAssertEqual(index.search("2049 blade runner").map(\.tier), [.allWords])
        XCTAssertEqual(index.search("blade runner").map(\.title), ["Blade Runner", "Blade Runner 2049"])
        XCTAssertEqual(index.search("blade runner 1982").map(\.title), ["Blade Runner"])
        XCTAssertEqual(index.search("1917 2019").map(\.title), ["1917"])
        XCTAssertEqual(index.search("2001 1968").map(\.title), ["2001: A Space Odyssey"])
    }

    func testANumberInTheNameComesBeforeTheSameNumberAsAYear() {
        let space = index(("Office Space", 1999), ("Space: 1999", 1975)).search("space 1999")
        XCTAssertEqual(space.map(\.title), ["Space: 1999", "Office Space"])
        XCTAssertEqual(space.map(\.tier), [.exact, .year])

        // Even when it only matches with a typo, and strong enough that Search
        // shows it no later than the other.
        let race = index(("Deth Race", 2000), ("Death Race 2000", 1975)).search("deth race 2000")
        XCTAssertEqual(race.map(\.title), ["Death Race 2000", "Deth Race"])
        XCTAssertEqual(race.map(\.isStrong), [true, true])

        // Without a title from that year, the typo ranks as it always has.
        let alone = index(("Death Race 2000", 1975)).search("deth race 2000")
        XCTAssertEqual(alone.map(\.tier), [.typo])
        XCTAssertEqual(alone.map(\.distance), [1])
    }

    func testATitleMatchedAsTypedKeepsItsPlaceWhateverItsYear() {
        // Both came out in 2005, but only one matches the whole query.
        let kong = index(("King Kong", 2005), ("King Kong 2005", 2005))
        XCTAssertEqual(kong.search("king kog 2005").map(\.contentId), ["2", "1"])
        XCTAssertEqual(kong.search("king kog 2005", limit: 1).map(\.contentId), ["2", "1"])

        // A typo in the number is still a match as typed.
        let dune = index(("Dune", 2021), ("Dune 2020", 2021), ("Dune 2022", 1999))
        XCTAssertEqual(dune.search("dune 2021").map(\.contentId), ["3", "2", "1"])
        XCTAssertEqual(dune.search("dune 2021").map(\.isStrong), [true, true, true])
        XCTAssertEqual(dune.search("dune 2021", limit: 1).map(\.contentId), ["3", "1"])

        // Letters inside a word still rank ahead of a typo, as without a year.
        let mixed = index(("Dune 2020", 1999), ("The Long Undune 2021", 1999), ("Dune", 2021))
        XCTAssertEqual(mixed.search("dune 2021").map(\.contentId), ["2", "1", "3"])
    }

    func testATypoInOneOfSeveralWordsKeepsAYearMatchWeak() {
        let index = index(("Harry Potter and the Goblet of Fire", 2005))
        XCTAssertEqual(index.search("goblet harry 2005").map(\.isStrong), [true])

        let typo = index.search("goblet harry poter 2005")
        XCTAssertEqual(typo.map(\.tier), [.year])
        XCTAssertEqual(typo.map(\.distance), [1])
        XCTAssertEqual(typo.map(\.isStrong), [false])

        // Without a year, a match in any order ranks as it always has.
        XCTAssertEqual(index.search("goblet harry poter").map(\.distance), [0])
        XCTAssertEqual(index.search("goblet harry poter").map(\.isStrong), [true])
    }

    func testAYearBacksUpATypoButNotLettersInsideAWord() {
        let index = index(("Interstellar", 2014), ("Split", 2017), ("It Comes at Night", 2017), ("It", 2017))

        let typo = index.search("interstelar 2014")
        XCTAssertEqual(typo.map(\.title), ["Interstellar"])
        XCTAssertEqual(typo.map(\.distance), [1])
        XCTAssertEqual(typo.map(\.isStrong), [false])
        XCTAssertEqual(index.search("it 2017").map(\.title), ["It", "It Comes at Night"])
    }

    func testAYearWorksWithTitlesInOtherLanguages() {
        let index = index(("Le Fabuleux Destin d'Amélie Poulain", 2001), ("進撃の巨人", 2013), ("Война и мир", 1966))
        XCTAssertEqual(index.search("amelie 2001").map(\.contentId), ["1"])
        XCTAssertEqual(index.search("進撃 2013").map(\.contentId), ["2"])
        XCTAssertEqual(index.search("1966 война").map(\.contentId), ["3"])
    }

    // MARK: Initials

    func testInitialsFindTitlesWithAndWithoutTheirSmallWords() {
        let index = index(
            ("The Lord of the Rings: The Return of the King", 2003), ("The Lord of the Rings: The Two Towers", 2002),
            ("The Lord of the Rings: The Fellowship of the Ring", 2001), ("Game of Thrones", 2011),
            ("How I Met Your Mother", 2005)
        )

        for query in ["lotr", "LOTR", "tlotr"] {
            XCTAssertEqual(index.search(query).map(\.contentId), ["3", "2", "1"], query)
            XCTAssertEqual(index.search(query).map(\.tier), [.initials, .initials, .initials], query)
        }
        XCTAssertEqual(index.search("got").map(\.title), ["Game of Thrones"])
        XCTAssertEqual(index.search("himym").map(\.title), ["How I Met Your Mother"])
        XCTAssertEqual(index.search("rotk").map(\.contentId), ["1"])
        XCTAssertEqual(index.search("got").map(\.isStrong), [false])
        XCTAssertEqual(index.search("got").map(\.matchesAsTyped), [false])
    }

    func testInitialsReadPunctuationAndNumbers() {
        XCTAssertEqual(index(named: "It's Always Sunny in Philadelphia").search("iasip").count, 1)
        XCTAssertEqual(index(named: "The Handmaid’s Tale").search("tht").count, 1)
        XCTAssertEqual(index(named: "Spider-Man: Far From Home").search("smffh").count, 1)
        XCTAssertEqual(index(named: "Law & Order: Special Victims Unit").search("svu").count, 1)
        XCTAssertEqual(index(named: "(500) Days of Summer").search("dos").count, 1)
        XCTAssertEqual(index(named: "High School Musical 2").search("hsm").count, 1)
        XCTAssertEqual(index(named: "Guardians of the Galaxy Vol. 2").search("gotg").count, 1)
        // A number in any script can be left out, but not typed.
        XCTAssertEqual(index(named: "Star Wars 2013 Force").search("swf").count, 1)
        XCTAssertEqual(index(named: "Star Wars ２０１３ Force").search("swf").count, 1)
        XCTAssertTrue(index(named: "High School Musical 2").search("hsm2").isEmpty)
    }

    func testInitialsInOtherLanguages() {
        let index = index(
            named: "La Casa de Papel", "Le Fabuleux Destin d'Amélie Poulain", "Das Leben der Anderen",
            "Война и мир", "별에서 온 그대"
        )
        XCTAssertEqual(index.search("lcdp").map(\.contentId), ["1"])
        XCTAssertEqual(index.search("cdp").map(\.contentId), ["1"])
        XCTAssertEqual(index.search("fdap").map(\.contentId), ["2"])
        XCTAssertEqual(index.search("dlda").map(\.contentId), ["3"])
        XCTAssertEqual(index.search("вим").map(\.contentId), ["4"])
        XCTAssertEqual(index.search("별온그").map(\.contentId), ["5"])
    }

    func testOnlyAPlausibleQueryIsReadAsInitials() {
        let index = index(named: "The Lord of the Rings", "Guardians of the Galaxy", "How I Met Your Mother", "Deep Space Nine")
        // Too short, too long, more than one word, with a digit, or stopping
        // partway through a title with only three letters.
        for query in ["lr", "hm", "lotr x", "ds9", "got", "him", "lotrlotrl"] {
            XCTAssertTrue(index.search(query).isEmpty, query)
        }
    }

    func testInitialsComeAfterEveryTitleMatchAndTakeNoPlaceFromOne() {
        let index = index(named: "Game of Thrones", "Forgotten", "Gotham", "The Last Got", "Got")
        let found = index.search("got")
        XCTAssertEqual(found.map(\.title), ["Got", "Gotham", "The Last Got", "Forgotten", "Game of Thrones"])
        XCTAssertEqual(found.map(\.tier), [.exact, .prefix, .wordStart, .contains, .initials])
        // The limit is the title matches' own.
        XCTAssertEqual(index.search("got", limit: 2).map(\.title), ["Got", "Gotham", "Game of Thrones"])

        let thrones = LibrarySearchIndex(titles: (0..<50).map {
            StudioLibraryDatabase.SearchTitle(contentId: String($0), type: "movie", title: "Game of Thrones", year: nil)
        })
        XCTAssertEqual(thrones.search("got").count, LibrarySearchIndex.initialsLimit)
    }

    // MARK: Asking the server

    func testTheServersTitlesFromAYearAreKept() throws {
        let old = try item("1", "Dune", year: 1984), new = try item("2", "Dune", year: 2021)
        let named = try item("3", "Making Dune 2021", year: 2022), it = try item("4", "It", year: 2017)
        let split = try item("5", "Split", year: 2017)

        XCTAssertEqual(SearchMatching.matches(in: [[old, new, named]], query: "dune 2021").map(\.contentId), ["3", "2"])
        XCTAssertEqual(SearchMatching.matches(in: [[split, it]], query: "it 2017").map(\.contentId), ["4"])
        XCTAssertTrue(SearchMatching.hasMatch(in: [old, new], query: "dune 2021"))
        XCTAssertFalse(SearchMatching.hasMatch(in: [old], query: "dune 2021"))
        XCTAssertFalse(SearchMatching.hasMatch(in: [try item("6", "Dune")], query: "dune 2021"))
    }

    func testPiecesAskForTheTitleWhenTheYearIsTheLongestWord() {
        XCTAssertEqual(SearchMatching.pieces(of: "dune 2021"), ["dune"])
        XCTAssertEqual(SearchMatching.pieces(of: "it 2017"), ["2017", "it"])
        XCTAssertEqual(SearchMatching.pieces(of: "2021 dune"), ["2021", "dune"])
        XCTAssertEqual(SearchMatching.pieces(of: "blade runner 2049"), ["runner", "run"])
        XCTAssertEqual(SearchMatching.pieces(of: "1917"), [])
    }
}

/// Where Search puts titles found by year or initials, and what it asks the
/// server, with a stand-in index and server.
@MainActor
final class SearchYearAndInitialsFlowTests: XCTestCase {
    func testAYearsTitleShowsFirstAndTheServerIsAskedForTheQueryAsTyped() async throws {
        let server = SearchFlowServer(answers: ["dune 2021": ["9": "Dune 2021 Live"]], pieces: ["dune": ["8": "Making Dune 2021"]])
        let model = makeModel(server, titles: ["1": ("Dune", 1984), "2": ("Dune", 2021)])

        model.query = "dune 2021"
        await model.search(reset: true)

        XCTAssertEqual(model.results.map(\.contentId), ["2", "9", "8"])
        XCTAssertEqual(server.asked, ["dune 2021"])
        // The same pieces as before the index read years, so a title it
        // doesn't hold yet is still found.
        XCTAssertEqual(server.askedPieces, ["dune"])
    }

    func testInitialsShowAfterTheServersTitlesAndThePieces() async throws {
        let server = SearchFlowServer(answers: ["himym": ["9": "Himym Reunion"]], pieces: ["him": ["8": "The Himym Story"]])
        let model = makeModel(server, titles: ["1": ("How I Met Your Mother", 2005)])

        model.query = "himym"
        await model.search(reset: true)

        XCTAssertEqual(model.results.map(\.contentId), ["9", "8", "1"])
        XCTAssertEqual(server.askedPieces, ["him"])
    }

    func testInitialsShowWhenTheServerCantBeReached() async throws {
        let server = SearchFlowServer(answers: nil, pieces: [:])
        let model = makeModel(server, titles: ["1": ("Game of Thrones", 2011), "2": ("Forgotten", 2017), "3": ("Gotham", 2014)])

        model.query = "got"
        await model.search(reset: true)

        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.results.map(\.contentId), ["3", "2", "1"])
    }

    private func makeModel(_ server: SearchFlowServer, titles: [String: (String, Int)]) -> SearchViewModel {
        let suiteName = "SearchYearAndInitialsFlowTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let otherProfiles = OtherProfileSearchSettings(defaults: suite)
        otherProfiles.isEnabled = false
        let index = LibrarySearchIndex(titles: titles.map {
            StudioLibraryDatabase.SearchTitle(contentId: $0.key, type: "movie", title: $0.value.0, year: $0.value.1)
        })
        let items = titles.mapValues(\.0)
        return SearchViewModel(
            fetchCatalog: { try await server.answer($0) },
            fetchPiece: { await server.piece($0) },
            fetchPeople: { _ in [] },
            libraryIndex: { index },
            libraryItems: { ids in SearchFlowServer.page(items.filter { ids.contains($0.key) }).items },
            otherProfileSettings: otherProfiles
        )
    }
}

/// Answers by query, with nothing for a query it doesn't know, or a failure
/// for every search when it has no answers.
@MainActor
private final class SearchFlowServer {
    private(set) var asked: [String] = []
    private(set) var askedPieces: [String] = []
    private let answers: [String: [String: String]]?
    private let pieces: [String: [String: String]]

    init(answers: [String: [String: String]]?, pieces: [String: [String: String]]) {
        self.answers = answers
        self.pieces = pieces
    }

    func answer(_ query: [String: String]) async throws -> CatalogResponse {
        let text = query["q"] ?? ""
        asked.append(text)
        guard let answers else { throw URLError(.notConnectedToInternet) }
        return Self.page(answers[text] ?? [:])
    }

    func piece(_ query: [String: String]) async -> CatalogResponse {
        let text = query["q"] ?? ""
        askedPieces.append(text)
        return Self.page(pieces[text] ?? [:])
    }

    /// A page of movies from their IDs and titles.
    nonisolated static func page(_ titles: [String: String]) -> CatalogResponse {
        let items = titles.sorted { $0.key < $1.key }.map { ["contentId": $0.key, "type": "movie", "title": $0.value] }
        let object: [String: Any] = ["items": items, "hasMore": false, "total": items.count]
        return try! JSONDecoder().decode(CatalogResponse.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
