import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Watchlist's Unwatched choice, and what reloads its order.
final class WatchlistFilterTests: XCTestCase {
    private func item(_ id: String, played: Bool?) throws -> BrowseItem {
        var row: [String: Any] = ["contentId": id, "type": "series", "title": id]
        if let played { row["userState"] = ["played": played, "isFavorite": false, "inWatchlist": true] }
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: row))
    }

    @MainActor
    func testUnwatchedKeepsATitleWhoseStateIsNotKnown() throws {
        let titles = try [item("new", played: false), item("done", played: true), item("unknown", played: nil)]
        XCTAssertEqual(PersonalListLoader.unwatched(titles).map(\.contentId), ["new", "unknown"])
    }

    /// Taken off and added again on another device: the same titles, in
    /// another order.
    func testATitleAddedAgainElsewhereReloadsTheList() throws {
        let name = "watchlist-order-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        ProviderWatchlistStore.set("a", present: true, prefix: "p", now: start, defaults: defaults)
        ProviderWatchlistStore.set("b", present: true, prefix: "p", now: start.addingTimeInterval(1), defaults: defaults)
        let later = ProviderWatchlistPolicy.milliseconds(start.addingTimeInterval(60))
        XCTAssertTrue(ProviderWatchlistStore.apply(["a": later], prefix: "p", now: start, defaults: defaults).listChanged)
        XCTAssertFalse(ProviderWatchlistStore.apply(["a": later], prefix: "p", now: start, defaults: defaults).listChanged)
        XCTAssertEqual(ProviderWatchlistStore.ids(prefix: "p", defaults: defaults), ["a", "b"], "the saved list itself is untouched")
    }

    func testOnlyTheWatchlistOffersIt() {
        var filter = PersonalListFilter()
        filter.unwatchedOnly = true
        XCTAssertEqual(filter.activeCount, 1)
        XCTAssertTrue(filter.needsWholeList)
        XCTAssertNotEqual(filter.cacheKey, PersonalListFilter().cacheKey)
        XCTAssertTrue(filter.limited(to: .watchlist).unwatchedOnly)
        XCTAssertFalse(filter.limited(to: .lists).isActive)
    }
}
