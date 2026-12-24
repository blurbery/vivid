import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Apple TV's top bar takes focus when Home has settled with nothing to show.
/// Until then an empty list only means rows are on their way, and taking
/// focus early would keep a normal launch from landing on Home's content.
@MainActor
final class EmptyHomeTests: XCTestCase {
    private struct StubFailure: Error {}

    /// Lets a stubbed fetch look at the model that asked for it.
    private final class ModelBox {
        var model: HomeViewModel?
        var wasSettledDuringFetch: Bool?
    }

    override func setUp() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
    }

    override func tearDown() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
    }

    private func makeRow() throws -> ResolvedSection {
        let json: [String: Any] = ["contentId": "movie", "type": "movie", "title": "Test Item"]
        let item = try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
        return ResolvedSection(
            id: "latest", sectionType: "latest", title: "Latest", featured: false, itemLimit: nil,
            totalCount: 1, isCustom: false, customized: false, items: [item]
        )
    }

    // MARK: The server's answer

    func testHomeSettlesOnlyOnceTheServerSaysItIsEmpty() async {
        let box = ModelBox()
        let model = HomeViewModel(
            fetchHomeSections: {
                box.wasSettledDuringFetch = box.model?.hasSettled
                return SectionsResponse(sections: [])
            },
            recentHomeSections: { nil }
        )
        box.model = model
        XCTAssertFalse(model.hasSettled, "nothing has been asked for yet")

        await model.refreshForHomeEntry(sinceLastHidden: nil)
        XCTAssertEqual(box.wasSettledDuringFetch, false, "still loading")
        XCTAssertTrue(model.hasSettled)
        XCTAssertTrue(model.sections.isEmpty)
        XCTAssertFalse(model.isLoading)
        box.model = nil
    }

    /// The launch prefetch can answer first, so Home itself never asks.
    func testAnEmptyLaunchPrefetchSettlesHome() async {
        let now = Date()
        let model = HomeViewModel(
            fetchHomeSections: {
                XCTFail("fresh rows are used as they are")
                return SectionsResponse(sections: [])
            },
            recentHomeSections: { RecentHomeSections(response: SectionsResponse(sections: []), fetchedAt: now) }
        )

        await model.refreshForHomeEntry(sinceLastHidden: nil, now: now.addingTimeInterval(1))
        XCTAssertTrue(model.hasSettled)
    }

    // MARK: Failures

    /// Every row Home already has may be hidden, so a server that's down
    /// must not keep the bar out of reach.
    func testAFailedRefreshSettlesTheRowsHomeAlreadyHas() async throws {
        let model = HomeViewModel(fetchHomeSections: { throw StubFailure() }, recentHomeSections: { nil })
        model.sections = [try makeRow()]

        await model.loadSections()
        XCTAssertTrue(model.hasSettled)
        XCTAssertNil(model.error)
    }

    func testACancelledRefreshDoesNotSettleHome() async throws {
        let model = HomeViewModel(fetchHomeSections: { throw CancellationError() }, recentHomeSections: { nil })
        model.sections = [try makeRow()]

        await model.loadSections()
        XCTAssertFalse(model.hasSettled)
    }

    // MARK: Saved library rows

    func testAShownSavedRowIsWaitedForUntilItIsHidden() throws {
        let suiteName = "test.empty-home-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let layout = HomeSectionPreferences(
            defaults: SharedDefaults(suite: suite, standard: suite), storageKey: { "layout" }
        )
        layout.enforceVisibleRowLimit(in: [])
        XCTAssertFalse(layout.awaitsSmartRows)

        let row = SmartHomeRow(id: "smart:films", name: "Films", libraryId: 7,
                               libraryName: "Films", filters: .none, mediaType: .movie)
        XCTAssertNil(layout.saveSmartRow(row, expectedKey: "layout"))
        XCTAssertTrue(layout.awaitsSmartRows)

        layout.setVisible(false, sectionId: row.id)
        XCTAssertFalse(layout.awaitsSmartRows)
    }
}
