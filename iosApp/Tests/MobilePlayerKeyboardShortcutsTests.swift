import UIKit
import XCTest
@testable import Vivid

/// The iPhone and iPad player's hardware keyboard shortcuts: what each key
/// does, and everything that switches the keys off.
@MainActor
final class MobilePlayerKeyboardShortcutsTests: XCTestCase {
    private typealias Shortcut = MobilePlayerKeyboardShortcut
    private typealias Key = MobilePlayerKeyboardShortcut.Key

    private let playing = MobilePlayerKeyboardShortcut.State()

    // MARK: - Routing

    func testEachKeyRoutesToItsCommandDuringPlayback() {
        let expected: [Key: Shortcut.Command] = [
            .space: .togglePlayPause,
            .leftArrow: .skipBackward,
            .rightArrow: .skipForward,
            .upArrow: .volumeUp,
            .downArrow: .volumeDown,
            .m: .toggleMute,
            .s: .openSubtitles,
            .f: .cycleVideoGravity,
            .escape: .closePlayer,
        ]
        XCTAssertEqual(Set(expected.keys), Set(Key.allCases))
        for (key, command) in expected {
            XCTAssertEqual(Shortcut.command(for: key, state: playing), command, "\(key)")
        }
    }

    func testSkipsMatchTheCentreButtonsTenSeconds() {
        XCTAssertEqual(Shortcut.skipSeconds, 10)
    }

    // MARK: - Gates

    func testTypingInATextFieldSwitchesEveryKeyOff() {
        var state = playing
        state.isTextInputActive = true
        assertNoKeyRoutes(in: state)
    }

    func testAnOpenSheetOrPopoverSwitchesEveryKeyOff() {
        var state = playing
        state.isSheetPresented = true
        assertNoKeyRoutes(in: state)
    }

    func testALockedScreenSwitchesEveryKeyOff() {
        var state = playing
        state.isScreenLocked = true
        assertNoKeyRoutes(in: state)
    }

    /// Close is on screen while loading, on Next Up and beside a failure.
    func testOnlyEscapeWorksWhenNothingIsPlaying() {
        var state = playing
        state.isPlaybackActive = false
        for key in Key.allCases where key != .escape {
            XCTAssertNil(Shortcut.command(for: key, state: state), "\(key)")
        }
        XCTAssertEqual(Shortcut.command(for: .escape, state: state), .closePlayer)
    }

    func testEscapeStaysOffBehindASheetEvenWhenNothingIsPlaying() {
        var state = playing
        state.isPlaybackActive = false
        state.isSheetPresented = true
        XCTAssertNil(Shortcut.command(for: .escape, state: state))
    }

    // MARK: - Modifiers

    func testCommandControlOptionAndShiftLeaveTheKeyToTheSystem() {
        let modifiers: [UIKeyModifierFlags] = [
            .command, .control, .alternate, .shift, [.command, .shift], [.control, .alternate],
        ]
        for modifier in modifiers {
            for key in Key.allCases {
                XCTAssertNil(
                    Shortcut.command(for: key, modifiers: modifier, state: playing),
                    "\(key) with \(modifier.rawValue)"
                )
            }
        }
    }

    func testCapsLockAndTheNumberPadFlagDoNotBlockAKey() {
        XCTAssertEqual(Shortcut.command(for: .m, modifiers: .alphaShift, state: playing), .toggleMute)
        XCTAssertEqual(Shortcut.command(for: .leftArrow, modifiers: .numericPad, state: playing), .skipBackward)
        XCTAssertNil(Shortcut.command(for: .m, modifiers: [.alphaShift, .command], state: playing))
    }

    // MARK: - Repeats

    func testAHeldToggleFiresOnce() {
        for key in [Key.space, .m, .s, .f, .escape] {
            XCTAssertFalse(key.repeats, "\(key)")
            XCTAssertNil(Shortcut.command(for: key, isRepeat: true, state: playing), "\(key)")
        }
    }

    func testHeldArrowsRepeat() {
        XCTAssertEqual(Shortcut.command(for: .leftArrow, isRepeat: true, state: playing), .skipBackward)
        XCTAssertEqual(Shortcut.command(for: .rightArrow, isRepeat: true, state: playing), .skipForward)
        XCTAssertEqual(Shortcut.command(for: .upArrow, isRepeat: true, state: playing), .volumeUp)
        XCTAssertEqual(Shortcut.command(for: .downArrow, isRepeat: true, state: playing), .volumeDown)
    }

    func testARepeatingArrowStillRespectsTheGates() {
        var state = playing
        state.isSheetPresented = true
        XCTAssertNil(Shortcut.command(for: .rightArrow, isRepeat: true, state: state))
    }

    // MARK: - Repeat tracker (before iOS 26)

    /// A hold with its presses reported: the first command acts and every
    /// repeat after it is dropped, however long the key stays down.
    func testAHeldKeyWithReportedPressesActsOnce() {
        var tracker = MobilePlayerKeyRepeatTracker()
        tracker.pressBegan(.space, at: 100)
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100))
        var time = 100.45
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: time))
        while time < 104 {
            time += 0.05
            XCTAssertTrue(tracker.commandIsRepeat(.space, at: time), "\(time)")
        }
    }

    /// UIKit may run the command just before it reports the press.
    func testAHoldWhoseCommandComesBeforeItsPressStillActsOnce() {
        var tracker = MobilePlayerKeyRepeatTracker()
        XCTAssertFalse(tracker.commandIsRepeat(.m, at: 100))
        tracker.pressBegan(.m, at: 100.01)
        XCTAssertTrue(tracker.commandIsRepeat(.m, at: 100.45))
        XCTAssertTrue(tracker.commandIsRepeat(.m, at: 100.5))
    }

    func testTwoQuickTapsBothActWithReportedPresses() {
        for key in [Key.f, .space] {
            var tracker = MobilePlayerKeyRepeatTracker()
            tracker.pressBegan(key, at: 100)
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100), "\(key)")
            tracker.pressEnded(key)
            tracker.pressBegan(key, at: 100.2)
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100.2), "\(key)")
        }
    }

    func testTwoQuickTapsBothActWithNoPressesReported() {
        for key in [Key.f, .space] {
            var tracker = MobilePlayerKeyRepeatTracker()
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100), "\(key)")
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100.2), "\(key)")
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100.4), "\(key)")
        }
    }

    /// The release never arrives, but the next press does.
    func testTwoQuickTapsBothActWhenTheReleaseIsNeverReported() {
        for key in [Key.f, .space] {
            var tracker = MobilePlayerKeyRepeatTracker()
            tracker.pressBegan(key, at: 100)
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100), "\(key)")
            tracker.pressBegan(key, at: 100.2)
            XCTAssertFalse(tracker.commandIsRepeat(key, at: 100.2), "\(key)")
        }
    }

    /// One press was reported and nothing after it. A tap can be lost only
    /// inside the repeat delay, and a lost tap doesn't restart that delay.
    func testADroppedCommandDoesNotLengthenTheWait() {
        var tracker = MobilePlayerKeyRepeatTracker()
        tracker.pressBegan(.space, at: 100)
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100))
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: 100.3))
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: 100.5))
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100.01 + MobilePlayerKeyRepeatTracker.repeatDelay))
    }

    /// With no presses reported, a hold's first repeat gets through and the
    /// rest are dropped: a repeat let through rather than a tap lost.
    func testAHoldWithNoPressesReportedDropsTheFastRepeats() {
        var tracker = MobilePlayerKeyRepeatTracker()
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100))
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100.45))
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: 100.5))
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: 100.55))
        XCTAssertTrue(tracker.commandIsRepeat(.space, at: 100.6))
    }

    func testEachKeyHasItsOwnHold() {
        var tracker = MobilePlayerKeyRepeatTracker()
        tracker.pressBegan(.space, at: 100)
        XCTAssertFalse(tracker.commandIsRepeat(.space, at: 100))
        XCTAssertFalse(tracker.commandIsRepeat(.m, at: 100.05))
    }

    func testResettingForgetsHeldKeys() {
        var tracker = MobilePlayerKeyRepeatTracker()
        tracker.pressBegan(.f, at: 10)
        XCTAssertFalse(tracker.commandIsRepeat(.f, at: 10))
        tracker.reset()
        XCTAssertFalse(tracker.commandIsRepeat(.f, at: 10.05))
    }

    // MARK: - Key commands

    func testEveryKeyMapsToItsKeyCommandInputAndBack() {
        for key in Key.allCases {
            XCTAssertEqual(Key(input: key.input), key)
        }
        XCTAssertEqual(Key(input: "M"), .m)
        XCTAssertEqual(Key(input: UIKeyCommand.inputEscape), .escape)
        XCTAssertNil(Key(input: "x"))
        XCTAssertNil(Key(input: ""))
    }

    /// The commands leave Tab, Space and the arrows to the focus engine and
    /// text editing, take no modifier but Caps Lock, and add nothing to the
    /// shortcut list iPadOS shows.
    func testKeyCommandsDeferToTheSystemAndStayOutOfTheShortcutList() {
        let commands = MobilePlayerKeyCommandView.makeKeyCommands()
        XCTAssertEqual(commands.count, Key.allCases.count * 2)
        for command in commands {
            XCTAssertFalse(command.wantsPriorityOverSystemBehavior)
            XCTAssertTrue(command.title.isEmpty)
            XCTAssertTrue((command.discoverabilityTitle ?? "").isEmpty)
            XCTAssertTrue(command.modifierFlags.isSubset(of: .alphaShift))
            XCTAssertNotNil(command.input.flatMap(Key.init(input:)))
        }
    }

    func testTheKeyCommandViewOffersNothingBehindASheet() {
        let view = MobilePlayerKeyCommandView()
        XCTAssertEqual(view.keyCommands?.count, Key.allCases.count * 2)

        view.state.isSheetPresented = true
        XCTAssertEqual(view.keyCommands?.count, 0)

        view.state = .init(isPlaybackActive: false)
        XCTAssertEqual(view.keyCommands?.compactMap(\.input), [UIKeyCommand.inputEscape, UIKeyCommand.inputEscape])
    }

    // MARK: - Picture, volume and mute

    func testFCyclesFitFillStretchAndBackToFit() {
        XCTAssertEqual(Shortcut.videoGravity(after: .fit), .fill)
        XCTAssertEqual(Shortcut.videoGravity(after: .fill), .stretch)
        XCTAssertEqual(Shortcut.videoGravity(after: .stretch), .fit)
    }

    func testVolumeStepsBySixteenthsAndStopsAtTheEnds() {
        XCTAssertEqual(Shortcut.volume(0.5, steppedBy: 1), 0.5625, accuracy: 0.0001)
        XCTAssertEqual(Shortcut.volume(0.5, steppedBy: -1), 0.4375, accuracy: 0.0001)
        XCTAssertEqual(Shortcut.volume(0.99, steppedBy: 1), 1)
        XCTAssertEqual(Shortcut.volume(0.01, steppedBy: -1), 0)
    }

    func testMuteGoesToZeroAndBackToTheEarlierLevel() {
        var mute = MobilePlayerKeyboardMute()
        XCTAssertEqual(mute.toggledLevel(from: 0.7), 0)
        XCTAssertEqual(mute.toggledLevel(from: 0), 0.7)
        // The level was used; the next mute remembers afresh.
        XCTAssertEqual(mute.toggledLevel(from: 0.3), 0)
        XCTAssertEqual(mute.toggledLevel(from: 0), 0.3)
    }

    func testUnmutingAVolumeThatWasAlreadyZeroUsesAQuietLevel() {
        var mute = MobilePlayerKeyboardMute()
        XCTAssertEqual(mute.toggledLevel(from: 0), Shortcut.unmuteFallbackLevel)
    }

    /// The volume was raised by hand while muted, so M mutes again.
    func testMuteAfterTheVolumeWasRaisedElsewhereMutesAgain() {
        var mute = MobilePlayerKeyboardMute()
        XCTAssertEqual(mute.toggledLevel(from: 0.7), 0)
        XCTAssertEqual(mute.toggledLevel(from: 0.2), 0)
        XCTAssertEqual(mute.toggledLevel(from: 0), 0.2)
    }

    /// The audio session reports a new level late, so a held Up steps from
    /// the level the last key set.
    func testHeldVolumeKeysStepFromTheLevelJustSet() {
        var target = MobilePlayerKeyboardVolumeTarget()
        var level = target.current(reported: 0.5, at: 10)
        for step in 1...3 {
            let now = 10 + Double(step) * 0.05
            level = Shortcut.volume(target.current(reported: 0.5, at: now), steppedBy: 1)
            target.didSet(level, replacing: 0.5, at: now)
        }
        XCTAssertEqual(level, 0.6875, accuracy: 0.0001)
    }

    func testAQuickSecondMuteRestoresWhileTheOldLevelIsStillReported() {
        var target = MobilePlayerKeyboardVolumeTarget()
        var mute = MobilePlayerKeyboardMute()
        let muted = mute.toggledLevel(from: target.current(reported: 0.7, at: 10))
        target.didSet(muted, replacing: 0.7, at: 10)
        XCTAssertEqual(muted, 0)
        XCTAssertEqual(mute.toggledLevel(from: target.current(reported: 0.7, at: 10.2)), 0.7)
    }

    /// M mutes, a volume button raises the level, and M comes again before
    /// the mute has settled: the new level is what gets muted.
    func testMuteAfterAVolumeButtonDuringSettlingMutesTheNewLevel() {
        var target = MobilePlayerKeyboardVolumeTarget()
        var mute = MobilePlayerKeyboardMute()
        target.didSet(mute.toggledLevel(from: 0.7), replacing: 0.7, at: 10)

        let current = target.current(reported: 0.0625, at: 10.2)
        XCTAssertEqual(current, 0.0625)
        XCTAssertEqual(mute.toggledLevel(from: current), 0)
        XCTAssertEqual(mute.toggledLevel(from: 0), 0.0625)
    }

    /// A late report of a level an earlier key in the same hold set is
    /// still the keys' own, not an outside change.
    func testALateReportOfAnEarlierStepIsNotAnOutsideChange() {
        var target = MobilePlayerKeyboardVolumeTarget()
        target.didSet(0.5625, replacing: 0.5, at: 10)
        target.didSet(0.625, replacing: 0.5, at: 10.05)
        XCTAssertEqual(target.current(reported: 0.5625, at: 10.1), 0.625)
        XCTAssertEqual(target.current(reported: 0.625, at: 10.1), 0.625)
        XCTAssertEqual(target.current(reported: 0.25, at: 10.1), 0.25)
    }

    /// Once the set has settled, the volume buttons and Control Centre count.
    func testTheReportedLevelCountsAgainOnceASetHasSettled() {
        var target = MobilePlayerKeyboardVolumeTarget()
        XCTAssertEqual(target.current(reported: 0.4, at: 10), 0.4)
        target.didSet(0.5, replacing: 0.4, at: 10)
        XCTAssertEqual(target.current(reported: 0.4, at: 10.1), 0.5)
        let later = 10 + MobilePlayerKeyboardVolumeTarget.settleSeconds
        XCTAssertEqual(target.current(reported: 0.9, at: later), 0.9)
    }

    // MARK: - Helpers

    private func assertNoKeyRoutes(
        in state: MobilePlayerKeyboardShortcut.State,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for key in Key.allCases {
            XCTAssertNil(Shortcut.command(for: key, state: state), "\(key)", file: file, line: line)
        }
    }
}
