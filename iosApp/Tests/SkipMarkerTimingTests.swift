// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// When the skip prompts and Next Up appear: a lookup that corrects a marker
/// already up, credits shorter than the Next Up prompt, and which looked-up
/// credits are taken to be the playing file's.
@MainActor
final class SkipMarkerTimingTests: XCTestCase {
    private typealias Client = VividIntroDBClient

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    private func player(at position: Double, autoSkip: Bool = true) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, position: position).model
        model.settings.autoSkipIntro = autoSkip
        model.settings.autoSkipCredits = false
        return model
    }

    private func intro(_ start: Double, _ end: Double) -> Client.Segments {
        .init(imdb_id: "", season: 1, episode: 1, intro: .init(start_ms: start * 1000, end_ms: end * 1000), outro: nil)
    }

    // MARK: A lookup correcting a marker already up

    func testACorrectedIntroKeepsItsCountdownAndSkipsToTheNewEnd() async throws {
        let model = try player(at: 70)
        model.updateIntroDBSegments(intro(60, 150))
        let task = try XCTUnwrap(model.autoSkipIntroCountdownTask)
        model.introAutoSkipCountdownSeconds = 2

        model.updateIntroDBSegments(intro(61, 153))

        XCTAssertEqual(model.introAutoSkipCountdownSeconds, 2, "The count doesn't start again")
        XCTAssertEqual(model.pendingAutoSkipIntroKey, model.currentIntroSkipKey(for: TimeRange(start: 61, end: 153)))
        await task.value
        XCTAssertEqual(model.currentTime, 153)
        XCTAssertEqual(model.autoSkippedIntroKey, model.currentIntroSkipKey(for: TimeRange(start: 61, end: 153)))
    }

    func testACancelledCountdownStaysCancelledWhenTheIntroIsCorrected() throws {
        let model = try player(at: 70)
        model.updateIntroDBSegments(intro(60, 150))
        model.cancelIntroAutoSkip()

        model.updateIntroDBSegments(intro(61, 153))

        XCTAssertNil(model.pendingAutoSkipIntroKey)
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
        XCTAssertTrue(model.showIntroSkip, "The viewer can still press the button")
    }

    func testAnIntroAlreadySkippedIsNotSkippedAgainForItsLastSeconds() throws {
        let model = try player(at: 70)
        model.updateIntroDBSegments(intro(60, 150))
        model.skipIntro()
        model.currentTime = 151

        model.updateIntroDBSegments(intro(61, 153))
        XCTAssertNil(model.pendingAutoSkipIntroKey)
        XCTAssertEqual(model.introRange, TimeRange(start: 61, end: 153))

        // Much more of the intro left means the first marker was wrong.
        model.updateIntroDBSegments(intro(61, 200))
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
    }

    /// The old, longer range must not come back over the episode itself.
    func testAShorterCorrectionAfterASkipIsUsedAsItIs() throws {
        let model = try player(at: 70)
        model.updateIntroDBSegments(intro(60, 150))
        model.skipIntro()

        model.updateIntroDBSegments(intro(60, 90))

        XCTAssertEqual(model.introRange, TimeRange(start: 60, end: 90))
        model.currentTime = 100
        XCTAssertFalse(model.showIntroSkip)
    }

    func testCancellingARecapLeavesTheIntroCorrectedWithItAlone() throws {
        func markers(recap: Double, intro: (Double, Double)) -> Client.Segments {
            .init(imdb_id: "", season: 1, episode: 1,
                  intro: .init(start_ms: intro.0 * 1000, end_ms: intro.1 * 1000), outro: nil,
                  recap: .init(start_ms: 0, end_ms: recap * 1000))
        }
        let model = try player(at: 10)
        model.updateIntroDBSegments(markers(recap: 45, intro: (0, 60)))
        model.cancelIntroAutoSkip()

        model.updateIntroDBSegments(markers(recap: 60, intro: (59, 150)))

        XCTAssertNil(model.pendingAutoSkipIntroKey, "The recap stays cancelled")
        XCTAssertEqual(model.autoSkipIntroCancelledKey, model.currentIntroSkipKey(for: TimeRange(start: 0, end: 60)))
        model.currentTime = 70
        model.autoSkipIntroIfNeeded(at: 70)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey, "The intro still counts down")
    }

    func testACancelledCountLeavesTheOneThatReplacedItRunning() async throws {
        let model = try player(at: 70)
        model.updateIntroDBSegments(intro(60, 150))
        let first = try XCTUnwrap(model.autoSkipIntroCountdownTask)
        // The count shows 1 and starts its last second without a break, so
        // it's asleep in that second when this sees it.
        for _ in 0..<200 where model.introAutoSkipCountdownSeconds != 1 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.introAutoSkipCountdownSeconds, 1)
        model.cancelPendingIntroAutoSkip()
        model.autoSkipIntroIfNeeded(at: 70)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)

        await first.value

        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        XCTAssertNotNil(model.autoSkipIntroCountdownTask)
    }

    /// A server marker at the very start can be wrong altogether, so it must
    /// never hold on just because playback began inside it.
    func testADifferentIntroReplacesAWrongOneAndEndsItsCountdown() throws {
        let model = try player(at: 5)
        model.updateIntroDBSegments(intro(0, 34))
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)

        model.updateIntroDBSegments(intro(160, 205))

        XCTAssertNil(model.pendingAutoSkipIntroKey)
        XCTAssertEqual(model.introRange, TimeRange(start: 160, end: 205))
        XCTAssertFalse(model.showIntroSkip)
    }

    // MARK: Credits shorter than the Next Up prompt

    func testNextUpWaitsForCreditsShorterThanThePrompt() throws {
        let model = try player(at: 3_575)
        model.creditsRange = TimeRange(start: 3_583, end: 3_600)

        model.updateNextUpPresentation(for: 3_575)
        XCTAssertFalse(model.showNextUpScreen, "25 seconds left, but the credits haven't begun")

        model.updateNextUpPresentation(for: 3_583)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        model.cancelNextUpAutoPlay()
    }

    func testKeepWatchingJustBeforeShortCreditsIsRemembered() throws {
        let model = try player(at: 3_575)
        model.nextUpPromptDismissed = true
        model.creditsRange = TimeRange(start: 3_583, end: 3_600)
        model.updateNextUpPresentation(for: 3_575)
        XCTAssertTrue(model.nextUpPromptDismissed)

        model.creditsRange = nil
        model.updateNextUpPresentation(for: 3_576)
        XCTAssertFalse(model.showNextUpScreen)

        // A seek back out of the prompt's time lets it come back.
        model.creditsRange = TimeRange(start: 3_583, end: 3_600)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertFalse(model.nextUpPromptDismissed)
    }

    func testWithoutCreditsThePromptStillOpensBeforeTheEnd() throws {
        let model = try player(at: 3_575)
        model.updateNextUpPresentation(for: 3_575)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpPresentationSource, .automatic)
        model.cancelNextUpAutoPlay()
    }

    // MARK: Credits from TheIntroDB

    private func credits(_ json: String, duration: Double?) throws -> TimeRange? {
        let response = try JSONDecoder().decode(Client.TheIntroDBResponse.self, from: Data(json.utf8))
        return response.segments(for: .init(imdbID: "", season: 1, episode: 1, tmdbID: 1, durationSeconds: duration))
            .outro?.range(duration: duration ?? 0)
    }

    func testAnIntroMislabelledAsCreditsDoesNotHideTheRealOnes() throws {
        XCTAssertEqual(try credits(#"""
            {"credits":[{"start_ms":275985,"end_ms":324887,"submission_count":20},
                        {"start_ms":3193450,"end_ms":null,"submission_count":11}]}
            """#, duration: 3_384), TimeRange(start: 3_193.45, end: 3_384))
    }

    func testTheCreditsMostPeopleSubmittedWinThenTheEarliest() throws {
        XCTAssertEqual(try credits(#"""
            {"group_duration_ms":2649000,
             "credits":[{"start_ms":2549231,"end_ms":2584146,"submission_count":2},
                        {"start_ms":2630095,"end_ms":null,"submission_count":13}]}
            """#, duration: 2_700), TimeRange(start: 2_630.095, end: 2_700))
        XCTAssertEqual(try credits(#"""
            {"credits":[{"start_ms":2600000,"end_ms":null},{"start_ms":2500000,"end_ms":2550000}]}
            """#, duration: 2_700), TimeRange(start: 2_500, end: 2_550))
    }

    func testCreditsFromAnotherCutAreLeftOut() throws {
        // Timed on a 21-minute cut of a 32-minute file.
        XCTAssertNil(try credits(#"{"credits":[{"start_ms":1228000,"end_ms":1268000}]}"#, duration: 1_922))
        XCTAssertNil(try credits(
            #"{"group_duration_ms":1250000,"credits":[{"start_ms":1222821,"end_ms":null}]}"#, duration: 1_922))
        // Within five minutes it's the same release, or a scene follows them.
        XCTAssertNotNil(try credits(
            #"{"group_duration_ms":1700000,"credits":[{"start_ms":1650000,"end_ms":1700000}]}"#, duration: 1_922))
    }

    /// An episode with a long feature after its credits keeps them.
    func testEarlyCreditsTimedOnThisCutAreKept() throws {
        XCTAssertEqual(try credits(
            #"{"group_duration_ms":3500000,"credits":[{"start_ms":2900000,"end_ms":3000000}]}"#, duration: 3_500),
            TimeRange(start: 2_900, end: 3_000))
    }

    func testACutOfUnknownLengthIsNotTakenForAnotherCut() throws {
        for cut in ["0", "null"] {
            XCTAssertEqual(try credits(
                #"{"group_duration_ms":\#(cut),"credits":[{"start_ms":3300000,"end_ms":null}]}"#, duration: 3_600),
                TimeRange(start: 3_300, end: 3_600))
        }
    }

    /// With no length, submissions could favour credits past the file's end.
    func testWithoutTheFilesLengthTheEarliestCreditsAreUsed() throws {
        let response = try JSONDecoder().decode(Client.TheIntroDBResponse.self, from: Data(#"""
            {"group_duration_ms":4300000,
             "credits":[{"start_ms":4200000,"end_ms":null,"submission_count":20},
                        {"start_ms":3300000,"end_ms":null,"submission_count":1}]}
            """#.utf8))
        let picked = response.segments(for: .init(imdbID: "", season: 1, episode: 1, tmdbID: 1))
        XCTAssertEqual(picked.outro?.range(duration: 3_600), TimeRange(start: 3_300, end: 3_600))
    }

    func testTheFilesLengthIsPartOfTheLookup() {
        func episode(_ seconds: Double?) -> Client.Episode {
            .init(imdbID: "", season: 1, episode: 1, tmdbID: 1, durationSeconds: seconds)
        }
        XCTAssertEqual(episode(1_922.4).durationMs, 1_922_400)
        XCTAssertNotEqual(episode(1_922), episode(1_250), "Two cuts never share a cached answer")
        // TheIntroDB reads 0 as a cut of unknown length, so it's never sent.
        for unknown in [nil, 0, -1, .nan, .infinity] as [Double?] { XCTAssertNil(episode(unknown).durationMs) }
    }
}
