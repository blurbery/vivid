// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The finish time both players show beside the time left.
@MainActor
final class PlayerFinishTimeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// An hour-long episode, 20 minutes in, at normal speed.
    private func makeModel() throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.duration = 3_600
        model.currentTime = 1_200
        model.setPlaybackSpeed(1)
        return model
    }

    func testCountsFromThePlayheadAtThePlaybackSpeed() throws {
        let model = try makeModel()
        XCTAssertEqual(model.finishDate(from: now), now.addingTimeInterval(2_400))
        model.setPlaybackSpeed(1.5)
        XCTAssertEqual(model.finishDate(from: now), now.addingTimeInterval(1_600))
    }

    func testAPrismSessionsSpeedWins() throws {
        let model = try makeModel()
        model.setPlaybackSpeed(1.5)
        model.prismGroupRate = 2
        XCTAssertEqual(model.finishDate(from: now), now.addingTimeInterval(1_200))
    }

    func testFollowsTheScrubPosition() throws {
        let model = try makeModel()
        model.isScrubbing = true
        model.scrubPreviewTime = 3_000
        XCTAssertEqual(model.finishDate(from: now), now.addingTimeInterval(600))
        XCTAssertTrue(try XCTUnwrap(model.finishAndTimeLeft(at: now)).contains("10:00"))
        model.isScrubbing = false
    }

    func testMovesWithTheClockWhilePaused() throws {
        let model = try makeModel()
        model.isPlaying = false
        let first = try XCTUnwrap(model.finishDate(from: now))
        XCTAssertEqual(model.finishDate(from: now.addingTimeInterval(60)), first.addingTimeInterval(60))
    }

    func testAnUnknownLengthHasNoFinishTime() throws {
        let model = try makeModel()
        for length in [0, -1, Double.infinity, Double.nan] {
            model.duration = length
            XCTAssertNil(model.finishDate(from: now))
            XCTAssertNil(model.finishAndTimeLeft(at: now))
        }
    }

    func testPastTheEndItFinishesNow() throws {
        let model = try makeModel()
        model.currentTime = 3_700
        XCTAssertEqual(model.finishDate(from: now), now)
    }
}
