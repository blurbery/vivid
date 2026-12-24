import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Apple TV's top bar takes focus when Home has settled with nothing to show.
/// Until then an empty list only means rows are on their way, and taking
/// focus early would keep a normal launch from landing on Home's content.
///
/// Only the plain rules, on made-up values: a Home model or layout store here
/// would read and write the simulator's signed-in profile.
final class EmptyHomeTests: XCTestCase {
    private struct StubFailure: Error {}

    // MARK: Settled

    func testAnEmptyHomeIsSettledOnlyWithNothingLeftToWaitFor() {
        for hasAnswer in [true, false] {
            for isLoading in [true, false] {
                for hasError in [true, false] {
                    for awaitsSavedRows in [true, false] {
                        XCTAssertEqual(
                            tvEmptyHomeIsSettled(hasAnswer: hasAnswer, isLoading: isLoading,
                                                 hasError: hasError, awaitsSavedRows: awaitsSavedRows),
                            hasAnswer && !(isLoading || hasError || awaitsSavedRows),
                            "answer \(hasAnswer), loading \(isLoading), error \(hasError), waiting \(awaitsSavedRows)"
                        )
                    }
                }
            }
        }
    }

    /// Home draws its empty state for a moment before its first request.
    func testHomeBeforeItsFirstRequestIsNotSettled() {
        XCTAssertFalse(tvEmptyHomeIsSettled(hasAnswer: false, isLoading: false, hasError: false, awaitsSavedRows: false))
    }

    // MARK: Failures

    /// Every row Home already has may be hidden, so a server that's down
    /// must not keep the bar out of reach.
    func testAFailedRefreshAnswersWhenRowsStay() {
        XCTAssertTrue(tvHomeFailureIsAnswer(StubFailure(), keepsRows: true, taskIsCancelled: false))
        XCTAssertFalse(tvHomeFailureIsAnswer(StubFailure(), keepsRows: false, taskIsCancelled: false), "Try Again shows")
    }

    func testACancelledRefreshAnswersNothing() {
        XCTAssertFalse(tvHomeFailureIsAnswer(CancellationError(), keepsRows: true, taskIsCancelled: false))
        XCTAssertFalse(tvHomeFailureIsAnswer(StubFailure(), keepsRows: true, taskIsCancelled: true))
    }

    // MARK: Saved library rows

    func testAShownSavedRowIsWaitedForUntilItAnswers() {
        XCTAssertFalse(tvHomeAwaitsSavedRows(shown: [], withResults: [], withMessages: []))
        XCTAssertTrue(tvHomeAwaitsSavedRows(shown: ["films"], withResults: [], withMessages: []))
        XCTAssertTrue(tvHomeAwaitsSavedRows(shown: ["films", "shows"], withResults: ["films"], withMessages: []))
        XCTAssertFalse(tvHomeAwaitsSavedRows(shown: ["films", "shows"], withResults: ["films"], withMessages: ["shows"]))
    }
}
