#if os(tvOS)
import UIKit
import XCTest
@testable import VividTV

/// Which episode stills a series page warms, and what stops them.
///
/// The stills are files and decoding is held, so nothing leaves the queue
/// while it's counted, and neither the network nor an account's disk cache
/// is used.
@MainActor
final class TVSeasonStillWarmingTests: XCTestCase {
    private static let seasonCount = 20

    private let id = "season-stills-test-" + UUID().uuidString
    private let pipeline = VividImagePipeline(diskCapacity: 0)
    private lazy var stills = VividImagePrefetcher(pipeline: pipeline, destination: .memoryCache, maxConcurrentRequestCount: 2)
    private lazy var folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)

    override func setUp() async throws {
        try await super.setUp()
        pipeline.debugSuspendDecoding(true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        stills.stopPrefetching()
        pipeline.debugSuspendDecoding(false)
        ResponseCache.shared.removeAll(withPrefix: "item:" + id)
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    func testALongSeriesWarmsOnlyTheSeasonsNearTheShownOne() async throws {
        let model = try openSeries(at: 10)
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)

        let queue = stills.debugRequests
        let submitted = queue.running + queue.waiting
        // Six for each of the 19 other seasons made 114.
        XCTAssertEqual(submitted.count, 24)
        XCTAssertEqual(Set(submitted.map(\.url)), firstStills(of: [8, 9, 11, 12]))
        XCTAssertEqual(queue.running.count, 2)
        XCTAssertTrue(submitted.allSatisfy { $0.priority == .low }, "artwork on screen goes first")
        XCTAssertEqual(Set(model.episodesBySeason.keys), Set(1...Self.seasonCount).subtracting([10]),
                       "every other season's episodes still load")
    }

    func testTheFirstSeasonWarmsOnlyTheTwoAfterIt() async throws {
        let model = try openSeries(at: 1)
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)

        let queue = stills.debugRequests
        XCTAssertEqual(Set((queue.running + queue.waiting).map(\.url)), firstStills(of: [2, 3]))
    }

    func testChangingSeasonWarmsTheNewNeighboursInstead() async throws {
        let model = try openSeries(at: 10)
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)
        let started = Set(stills.debugRequests.running)

        model.selectedSeason = model.seasons.first { $0.seasonNumber == 15 }
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)

        let queue = stills.debugRequests
        XCTAssertEqual(queue.waiting.count, 24)
        XCTAssertEqual(Set(queue.waiting.map(\.url)), firstStills(of: [13, 14, 16, 17]))
        XCTAssertEqual(queue.waiting.first?.url, still(14, 1), "the nearest season goes first")
        XCTAssertEqual(Set(queue.running), started, "the two already loading finish")
    }

    func testACancelledRunLeavesTheQueueAlone() async throws {
        let model = try openSeries(at: 10)
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)
        let waiting = stills.debugRequests.waiting

        model.selectedSeason = model.seasons.first { $0.seasonNumber == 15 }
        let late = Task { [stills] in await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills) }
        late.cancel()
        await late.value

        XCTAssertEqual(stills.debugRequests.waiting, waiting)
    }

    func testLeavingStopsEverythingButAStillACardIsLoading() async throws {
        let model = try openSeries(at: 10)
        await TVDetailPlaybackRules.warmNeighbourSeasons(of: model, stills: stills)
        let started = stills.debugRequests.running
        let shared = try XCTUnwrap(started.first)
        let abandoned = try XCTUnwrap(started.last)
        XCTAssertNotEqual(shared, abandoned)

        let card = Task { [pipeline] in try await pipeline.image(for: PosterImageCache.cardWarmRequest(for: shared.url)) }
        defer { card.cancel() }
        await waitForWaiters(2, on: shared)
        await waitForWaiters(1, on: abandoned)

        stills.stopPrefetching()

        XCTAssertTrue(stills.debugRequests.waiting.isEmpty)
        XCTAssertTrue(stills.debugRequests.running.isEmpty)
        await waitForWaiters(0, on: abandoned)
        await waitForWaiters(1, on: shared)
        pipeline.debugSuspendDecoding(false)
        let image = try await card.value
        XCTAssertNotNil(image.cgImage)
    }

    // MARK: Helpers

    /// A series of twenty seasons with eight episodes each, shown at
    /// `season`, with every season's episodes already cached.
    private func openSeries(at season: Int) throws -> ItemDetailViewModel {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        for number in 1...Self.seasonCount {
            for episode in 1...8 { try picture.write(to: still(number, episode)) }
            let rows = (1...8).map { episode in
                #"{"contentId":"\#(id)-s\#(number)e\#(episode)","seasonNumber":\#(number),"episodeNumber":\#(episode),"#
                    + #""stillUrl":"\#(still(number, episode).absoluteString)"}"#
            }
            let response = try decode(EpisodesResponse.self, #"{"episodes":[\#(rows.joined(separator: ","))]}"#)
            ResponseCache.shared.set(response, for: CacheKey.itemEpisodes(seriesId: id, seasonNumber: number))
        }
        let model = ItemDetailViewModel(requests: DetailTestServer().requests)
        model.detail = try decode(ItemDetail.self, #"{"contentId":"\#(id)","type":"series","title":"Show"}"#)
        model.seasons = try (1...Self.seasonCount).map { number in
            try decode(Season.self, #"{"contentId":"\#(id)-season-\#(number)","seasonNumber":\#(number),"episodeCount":8}"#)
        }
        model.selectedSeason = model.seasons.first { $0.seasonNumber == season }
        return model
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func still(_ season: Int, _ episode: Int) -> URL {
        folder.appendingPathComponent("s\(season)e\(episode).png")
    }

    private func firstStills(of seasons: [Int]) -> Set<URL> {
        Set(seasons.flatMap { season in (1...6).map { still(season, $0) } })
    }

    private func waitForWaiters(_ count: Int, on request: VividImageRequest,
                                file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while await pipeline.debugImageFlightWaiterCount(for: request) != count {
            guard ContinuousClock.now < deadline else {
                XCTFail("The still never had \(count) waiting for it", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
#endif
