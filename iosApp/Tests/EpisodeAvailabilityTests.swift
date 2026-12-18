#if os(iOS)
import XCTest
@testable import Vivid

@MainActor
final class EpisodeAvailabilityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPrivateRouteRequiresCurrentOwnerExactTokenAndUnexpiredRecord() throws {
        let hit = AvailabilityHit(contentID: "private-item", seriesID: nil, season: nil, episode: nil)
        let token = UUID().uuidString
        let url = try XCTUnwrap(URL(string: "vivid://availability/" + token))
        var state = AvailabilityNotifications.State(owner: "profile")
        state.routes[token] = .init(hit: hit, created: now, items: [hit.contentID])
        let restored = try JSONDecoder().decode(AvailabilityNotifications.State.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.route(for: url, owner: "profile", now: now)?.hit, hit)
        XCTAssertNil(restored.route(for: url, owner: "switched", now: now))
        XCTAssertNil(restored.route(for: url, owner: "profile", now: now.addingTimeInterval(31 * 86400)))
        XCTAssertNil(restored.route(for: url.appendingPathComponent(token), owner: "profile", now: now))
        XCTAssertFalse(url.absoluteString.contains(hit.contentID))
    }

    private func upcoming(_ number: Int, offset: TimeInterval = 0, series: String = "series") -> UpcomingEpisode {
        UpcomingEpisode(seriesContentId: series, seriesTitle: "Show", posterUrl: nil, posterThumbhash: nil,
                        season: 2, number: number, name: nil, day: now.addingTimeInterval(offset),
                        airsAt: nil, source: .watchlist)
    }

    private func row(_ number: Int) throws -> EpisodeListItem {
        try JSONDecoder().decode(EpisodeListItem.self, from: Data("""
        {"contentId":"ep\(number)","seasonNumber":2,"episodeNumber":\(number),"files":[{"fileId":1}]}
        """.utf8))
    }

    func testSilentBaselineLateDropAndUncommittedRetry() async throws {
        let rows = try [row(1), row(2), row(3)]
        let first = await EpisodeAvailability.update(
            previous: nil, upcoming: [upcoming(1), upcoming(2), upcoming(3)], now: now,
            episodes: { _, _ in [rows[0]] }, verify: { _ in true }
        )
        let initial = try XCTUnwrap(first)
        XCTAssertTrue(initial.1.isEmpty)
        let offline = await EpisodeAvailability.update(
            previous: initial.0, upcoming: [upcoming(2, offset: 3_600)], now: now,
            episodes: { _, _ in throw URLError(.notConnectedToInternet) }, verify: { _ in true }
        )
        let pending = try XCTUnwrap(offline)
        XCTAssertTrue(pending.1.isEmpty)
        XCTAssertTrue(pending.2)

        func refresh(_ state: Data) async throws -> (Data, [AvailabilityHit], Bool) {
            let result = await EpisodeAvailability.update(
                previous: state, upcoming: [], now: now.addingTimeInterval(86_400),
                episodes: { id, season in
                    XCTAssertEqual(id, "series")
                    XCTAssertEqual(season, 2)
                    return rows
                }, verify: { _ in true }
            )
            return try XCTUnwrap(result)
        }
        let drop = try await refresh(pending.0)
        XCTAssertEqual(drop.1.map(\.contentID), ["ep2", "ep3"])
        let retry = try await refresh(pending.0)
        XCTAssertEqual(retry.1, drop.1)
        let committed = try await refresh(drop.0)
        XCTAssertTrue(committed.1.isEmpty)
    }

    func testFailedBaselineNeverArmsAnExistingEpisode() async throws {
        let first = await EpisodeAvailability.update(
            previous: nil, upcoming: [upcoming(1)], now: now,
            episodes: { _, _ in throw URLError(.timedOut) }, verify: { _ in true }
        )
        let next = await EpisodeAvailability.update(
            previous: try XCTUnwrap(first).0, upcoming: [], now: now,
            episodes: { _, _ in [try self.row(1)] }, verify: { _ in true }
        )
        XCTAssertTrue(try XCTUnwrap(next).1.isEmpty)
    }

    func testMissingSeasonRequiresIndependentConfirmationBeforeArming() async throws {
        let premiere = try row(1)
        for seasonList: [Int]? in [[1], [1, 2], nil] {
            let first = await EpisodeAvailability.update(
                previous: nil, upcoming: [upcoming(1)], now: now,
                episodes: { _, _ in throw HTTPError.http(statusCode: 404, body: nil) },
                seasonNumbers: { series in
                    XCTAssertEqual(series, "series")
                    guard let seasonList else { throw URLError(.timedOut) }
                    return seasonList
                }, verify: { _ in XCTFail("No episode to check"); return false }
            )
            let baseline = try XCTUnwrap(first)
            XCTAssertEqual(baseline.2, seasonList != [1])
            let next = await EpisodeAvailability.update(
                previous: baseline.0, upcoming: [], now: now,
                episodes: { _, _ in [premiere] }, verify: { _ in true }
            )
            XCTAssertEqual(try XCTUnwrap(next).1.count, seasonList == [1] ? 1 : 0)
        }
    }

    func testMissingFilesAndPlaceholdersArmButAnOfflineDetailDoesNot() async throws {
        let missing = try JSONDecoder().decode(EpisodeListItem.self, from: Data("""
        {"contentId":"ep1","seasonNumber":2,"episodeNumber":1,"files":null}
        """.utf8))
        let rows = try [missing, row(2), row(3)]
        let first = await EpisodeAvailability.update(
            previous: nil, upcoming: [upcoming(1), upcoming(2), upcoming(3)], now: now,
            episodes: { _, _ in rows }, verify: { hit in
                if hit.episode == 3 { throw URLError(.timedOut) }
                return false
            }
        )
        let baseline = try XCTUnwrap(first)
        XCTAssertTrue(baseline.2)
        let next = await EpisodeAvailability.update(
            previous: baseline.0, upcoming: [], now: now,
            episodes: { _, _ in rows }, verify: { _ in true }
        )
        XCTAssertEqual(try XCTUnwrap(next).1.map(\.contentID), ["ep1", "ep2"])
    }

    func testPlayedAndExpiredTargetsAreRetired() async throws {
        let first = await EpisodeAvailability.update(
            previous: nil, upcoming: [upcoming(1), upcoming(2)], now: now,
            episodes: { _, _ in [] }, verify: { _ in false }
        )
        var watched = try row(1)
        watched.userData = LeafItemUserData(played: true)
        let second = await EpisodeAvailability.update(
            previous: try XCTUnwrap(first).0, upcoming: [], now: now,
            episodes: { _, _ in [watched] }, verify: { _ in XCTFail("Already played"); return true }
        )
        XCTAssertTrue(try XCTUnwrap(second).1.isEmpty)
        let expired = await EpisodeAvailability.update(
            previous: try XCTUnwrap(second).0, upcoming: [upcoming(1, offset: 15 * 86400)],
            now: now.addingTimeInterval(15 * 86400),
            episodes: { _, _ in XCTFail("No pending episodes"); return [] }, verify: { _ in true }
        )
        XCTAssertTrue(try XCTUnwrap(expired).1.isEmpty)
    }

    func testNinthSeasonGetsASilentFirstCheckBeforeOlderSeasonsRepeat() async throws {
        let items = (1...9).map { upcoming(1, series: "show-\($0)") }
        var checked: [String] = []
        let first = await EpisodeAvailability.update(
            previous: nil, upcoming: items, now: now,
            episodes: { id, _ in checked.append(id); return [] }, verify: { _ in false }
        )
        XCTAssertEqual(checked.count, 8)
        let existing = try row(1)
        let second = await EpisodeAvailability.update(
            previous: try XCTUnwrap(first).0, upcoming: items, now: now.addingTimeInterval(60),
            episodes: { id, _ in checked.append(id); return id == "show-9" ? [existing] : [] },
            verify: { _ in true }
        )
        XCTAssertEqual(checked.dropFirst(8).first, "show-9")
        XCTAssertTrue(try XCTUnwrap(second).1.isEmpty)
    }

    func testMoviesRequireMatchingTypeIdentityAndNativePermission() throws {
        let movie = AvailabilityHit(contentID: "item", seriesID: nil, season: nil, episode: nil)
        let malformed = AvailabilityHit(contentID: "item", seriesID: nil, season: 1, episode: 1)
        func detail(type: String) throws -> WatchDetail {
            try JSONDecoder().decode(WatchDetail.self, from: Data("""
            {"contentId":"item","type":"\(type)","title":"Movie","versions":[{"fileId":1}]}
            """.utf8))
        }
        var item = try detail(type: "movie")
        XCTAssertTrue(EpisodeAvailability.matches(movie, detail: item, provider: .silo))
        XCTAssertFalse(EpisodeAvailability.matches(malformed, detail: item, provider: .silo))
        XCTAssertFalse(EpisodeAvailability.matches(movie, detail: try detail(type: "episode"), provider: .silo))
        XCTAssertFalse(EpisodeAvailability.matches(movie, detail: item, provider: .emby))
        XCTAssertFalse(EpisodeAvailability.matches(movie, detail: item, provider: .jellyfin))
        item.nativePlaybackAllowed = true
        XCTAssertTrue(EpisodeAvailability.matches(movie, detail: item, provider: .emby))
        XCTAssertTrue(EpisodeAvailability.matches(movie, detail: item, provider: .jellyfin))
    }

    func testPlayabilityRequiresTheRightEpisodeAndAccess() throws {
        let hit = AvailabilityHit(contentID: "ep1", seriesID: "series", season: 2, episode: 1)
        func detail(_ series: String = "series", files: String = #"[{"fileId":1}]"#) throws -> WatchDetail {
            try JSONDecoder().decode(WatchDetail.self, from: Data("""
            {"contentId":"ep1","title":"One","type":"episode","seriesId":"\(series)",
             "seasonNumber":2,"episodeNumber":1,"versions":\(files)}
            """.utf8))
        }
        var item = try detail()
        XCTAssertTrue(EpisodeAvailability.matches(hit, detail: item, provider: .silo))
        XCTAssertFalse(EpisodeAvailability.matches(hit, detail: try detail("other"), provider: .silo))
        XCTAssertFalse(EpisodeAvailability.matches(hit, detail: try detail(files: "[]"), provider: .silo))
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let denied: [[String: Any]] = [
                ["PlayAccess": "None"], ["LocationType": "Virtual"], ["LocationType": "Offline"],
                ["IsPlaceHolder": true], ["IsMissing": true], ["IsVirtualItem": true]
            ]
            for field in denied {
                item.nativePlaybackAllowed = WatchDetail.permitsNativePlayback(field)
                XCTAssertFalse(EpisodeAvailability.matches(hit, detail: item, provider: provider))
            }
            item.nativePlaybackAllowed = WatchDetail.permitsNativePlayback(["PlayAccess": "Full"])
            XCTAssertTrue(EpisodeAvailability.matches(hit, detail: item, provider: provider))
        }
    }
}
#endif
