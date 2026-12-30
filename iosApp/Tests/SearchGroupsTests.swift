import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Search's row of collections, playlists, studios and networks.
@MainActor
final class SearchGroupsTests: XCTestCase {
    private func collection(_ name: String, kind: LibraryCollectionKind = .regular) -> SearchGroup {
        .collection(HomeCollection(collection: LibraryCollection(id: name, name: name, kind: kind), libraryID: 0))
    }

    private func names(_ query: String, _ names: [String]) -> [String] {
        SearchGroups.matches(query, in: names.map { collection($0) }).map(\.name)
    }

    func testNamesMatchFromTheStartOfAWordBestFirst() {
        XCTAssertEqual(
            names("marvel", ["Smart Picks", "The Marvel Shelf", "Marvel", "Marvel Cinematic Universe"]),
            ["Marvel", "Marvel Cinematic Universe", "The Marvel Shelf"]
        )
        XCTAssertEqual(names("art", ["Smart Picks", "Art House"]), ["Art House"])
        XCTAssertEqual(names("spiderman", ["The Spider-Man Collection"]), ["The Spider-Man Collection"])
        XCTAssertEqual(names("bond james", ["James Bond Collection", "James Dean"]), ["James Bond Collection"])
        XCTAssertEqual(names("noel", ["Noël en famille"]), ["Noël en famille"])
        XCTAssertEqual(names("ジブリ", ["スタジオジブリ作品"]), ["スタジオジブリ作品"])
        XCTAssertEqual(names("  ", ["Anything"]), [])
        XCTAssertEqual(names("-", ["Anything"]), [])
    }

    func testABrandAnswersToTheNamesServersUse() throws {
        let hbo = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "hbo" })
        XCTAssertEqual(SearchGroups.matches("hbo max", in: [.brand(hbo)]).map(\.name), ["HBO"])
        XCTAssertEqual(SearchGroups.matches("netflix", in: [.brand(hbo)]), [])
    }

    func testABigLibrarysMatchesAreCapped() {
        let found = names("film", (0..<400).map { "Film \($0)" })
        XCTAssertEqual(found.count, SearchGroups.limit)
    }

    /// The row is worked out before the server is asked, once per search,
    /// and stays as it is while titles arrive and lists change behind it.
    func testTheRowIsInPlaceBeforeTheTitlesAndNeverChangesUnderThem() async throws {
        var known = [collection("Bond Films")]
        var lookups = 0
        var requests = 0
        var shownWhenAsked: [String] = []
        weak var watched: SearchViewModel?
        let settings = OtherProfileSearchSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "search-groups-tests")))
        settings.isEnabled = false
        let model = SearchViewModel(
            fetchCatalog: { @MainActor _ in
                requests += 1
                shownWhenAsked = watched?.groups.map(\.name) ?? []
                known.append(self.collection("Bond Extras"))
                return try JSONDecoder().decode(CatalogResponse.self, from: Data(#"{"items":[],"hasMore":false}"#.utf8))
            },
            fetchPiece: { _ in throw URLError(.cancelled) },
            fetchPeople: { _ in [] },
            libraryIndex: { nil },
            libraryItems: { _ in [] },
            knownGroups: { lookups += 1; return known },
            otherProfileSettings: settings
        )
        watched = model
        model.query = "bond"
        await model.search(reset: true)
        XCTAssertEqual(shownWhenAsked, ["Bond Films"])
        XCTAssertEqual(model.groups.map(\.name), ["Bond Films"])
        XCTAssertEqual(model.groupsQuery, "bond")
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(requests, 1, "matching costs no request")

        // A list that loads after the search is looked in once more, which
        // `warmUp` asks for on iPhone and iPad only.
        model.groupListsDidLoad()
        XCTAssertEqual(model.groups.map(\.name), ["Bond Extras", "Bond Films"])
        XCTAssertEqual(requests, 1)

        model.query = ""
        model.queryDidChange()
        XCTAssertEqual(model.groups, [])
    }
}
