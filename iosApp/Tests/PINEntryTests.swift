import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A wrong PIN used to leave the pad with no answer, or swap it for a
/// failure page. The pad now holds the refusal itself.
@MainActor
final class PINEntryModelTests: XCTestCase {
    private func type(_ digits: String, into model: PINEntryModel) -> String? {
        var complete: String?
        for digit in digits { complete = model.add(String(digit)) ?? complete }
        return complete
    }

    func testTheFourthDigitHandsOverThePINAndHoldsThePad() {
        let model = PINEntryModel()
        XCTAssertNil(type("123", into: model))
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.add("4"), "1234")
        XCTAssertTrue(model.isChecking)
        // Nothing typed or deleted while the PIN is checked.
        XCTAssertNil(model.add("5"))
        model.delete()
        XCTAssertEqual(model.pin, "1234")
    }

    func testARefusedPINClearsTheDotsKeepsThePadOpenAndSaysWhy() {
        let model = PINEntryModel()
        _ = type("1234", into: model)
        model.finish(.rejected("That PIN didn’t match. Try again."))
        XCTAssertEqual(model.pin, "")
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.message, "That PIN didn’t match. Try again.")
        XCTAssertEqual(model.rejections, 1)
        // The next try is typed straight away, and a second refusal shakes again.
        XCTAssertEqual(type("0000", into: model), "0000")
        model.finish(.rejected("Too many attempts. Wait a minute, then try again."))
        XCTAssertEqual(model.rejections, 2)
        XCTAssertEqual(model.message, "Too many attempts. Wait a minute, then try again.")
    }

    func testAnAcceptedPINKeepsItsDotsAndTakesNoMoreInput() {
        let model = PINEntryModel()
        _ = type("1234", into: model)
        model.finish(.rejected("Incorrect PIN. Try again."))
        _ = type("4321", into: model)
        model.finish(.accepted)
        XCTAssertEqual(model.pin, "4321")
        XCTAssertTrue(model.isChecking)
        XCTAssertNil(model.message)
        XCTAssertEqual(model.rejections, 1)
    }

    func testACheckThatEndedElsewhereClearsWithoutShaking() {
        let model = PINEntryModel()
        _ = type("1234", into: model)
        model.finish(.dismissed)
        XCTAssertEqual(model.pin, "")
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.rejections, 0)
    }

    func testDeleteRemovesTheLastDigit() {
        let model = PINEntryModel()
        _ = type("12", into: model)
        model.delete()
        XCTAssertEqual(model.pin, "1")
        model.delete()
        model.delete()
        XCTAssertEqual(model.pin, "")
    }

    func testAFaceIDCheckDropsTypedDigitsAndNeverRunsTwiceAtOnce() async {
        let model = PINEntryModel()
        _ = type("12", into: model)
        var runs = 0
        await model.check {
            runs += 1
            XCTAssertTrue(model.isChecking)
            XCTAssertEqual(model.pin, "")
            // A second tap on the key while the first check is still up.
            await model.check {
                runs += 1
                return .accepted
            }
            return .dismissed
        }
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.rejections, 0)
    }
}

/// A PIN the server refuses is answered on the pad. Every other failure
/// keeps the failure page, with its retry and sign-out actions.
final class LoginPreparationPINPadTests: XCTestCase {
    func testOnlyARefusedPINHasAPadMessage() {
        XCTAssertEqual(LoginPreparationFailure.wrongPIN.pinPadMessage, "That PIN didn’t match. Try again.")
        XCTAssertEqual(LoginPreparationFailure.tooManyAttempts.pinPadMessage, "Too many attempts. Wait a minute, then try again.")
        let pageOnly: [LoginPreparationFailure] = [
            .offline, .unreachable, .signInExpired, .serverError, .unexpectedResponse, .noPrimaryProfile,
            .profileUnavailable, .unknown,
        ]
        for failure in pageOnly { XCTAssertNil(failure.pinPadMessage, "\(failure)") }
    }

    @MainActor
    func testARefusedPINStaysOnThePadThatAskedForIt() {
        XCTAssertTrue(TVLoginPreparation.staysOnPINPad(.wrongPIN, checkedPIN: true, padIsShowing: true))
        XCTAssertTrue(TVLoginPreparation.staysOnPINPad(.tooManyAttempts, checkedPIN: true, padIsShowing: true))
    }

    @MainActor
    func testServerFailuresStillOpenTheFailurePage() {
        for failure in [LoginPreparationFailure.unreachable, .offline, .serverError, .signInExpired, .unknown] {
            XCTAssertFalse(TVLoginPreparation.staysOnPINPad(failure, checkedPIN: true, padIsShowing: true), "\(failure)")
        }
    }

    @MainActor
    func testALimitHitBeforeThePINWasCheckedOpensTheFailurePage() {
        // A 429 from the profile list isn't an answer to the PIN.
        XCTAssertFalse(TVLoginPreparation.staysOnPINPad(.tooManyAttempts, checkedPIN: false, padIsShowing: true))
        // With no pad showing there is nowhere else to say it.
        XCTAssertFalse(TVLoginPreparation.staysOnPINPad(.wrongPIN, checkedPIN: true, padIsShowing: false))
    }
}

/// Face ID and Touch ID unlock ends on a device when the profile's PIN was
/// changed on another one.
final class SavedProfilePINChangeTests: XCTestCase {
    private func record(salt: String, digest: String, failures: Int = 0) -> String {
        #"{"salt":"\#(salt)","digest":"\#(digest)","failures":\#(failures)}"#
    }

    func testAnotherPINIsAChange() {
        XCTAssertTrue(TVSavedAccountStore.pinChanged(from: record(salt: "a", digest: "1"), to: record(salt: "b", digest: "2")))
        XCTAssertTrue(TVSavedAccountStore.pinChanged(from: record(salt: "a", digest: "1"), to: nil))
        XCTAssertTrue(TVSavedAccountStore.pinChanged(from: nil, to: record(salt: "a", digest: "1")))
    }

    func testWrongTriesCountedOnAnotherDeviceAreNotAChange() {
        XCTAssertFalse(TVSavedAccountStore.pinChanged(from: record(salt: "a", digest: "1"),
                                                      to: record(salt: "a", digest: "1", failures: 3)))
        XCTAssertFalse(TVSavedAccountStore.pinChanged(from: nil, to: nil))
    }
}

#if os(iOS)
/// Face ID and Touch ID stand in for typing a saved profile's Vivid PIN, so
/// every unlock still has to pass the profile's own PIN check.
@MainActor
final class ProfileBiometricUnlockTests: XCTestCase {
    private final class FakeVault: ProfileBiometricVault, @unchecked Sendable {
        var kind: PINBiometricKind? = .faceID
        var pins: [String: String] = [:]
        var read: ProfileBiometricRead?
        var savesFail = false

        func availableKind() -> PINBiometricKind? { kind }
        func holdsPIN(for accountID: String) -> Bool { pins[accountID] != nil }
        func save(_ pin: String, for accountID: String) -> Bool {
            guard !savesFail else { return false }
            pins[accountID] = pin
            return true
        }
        func readPIN(for accountID: String, reason: String) async -> ProfileBiometricRead {
            read ?? pins[accountID].map { .pin($0) } ?? .missing
        }
        func delete(for accountID: String) -> Bool {
            pins[accountID] = nil
            return true
        }
    }

    private let vault = FakeVault()
    private var unlock: ProfileBiometricUnlock { ProfileBiometricUnlock(vault: vault) }
    private func accepts(_ pin: String) -> (String) -> SavedProfilePINCheck { { $0 == pin ? .valid : .wrong } }

    func testTurningOnKeepsThePINOnlyOnceItWasChecked() {
        XCTAssertEqual(unlock.enable(for: "a", pin: "0000", check: accepts("1234")), .wrong)
        XCTAssertNil(unlock.enabledKind(for: "a"))
        XCTAssertEqual(unlock.enable(for: "a", pin: "1234", check: accepts("1234")), .valid)
        XCTAssertEqual(unlock.enabledKind(for: "a"), .faceID)
        // One profile's choice never opens another.
        XCTAssertNil(unlock.enabledKind(for: "b"))
    }

    func testABlockedProfileCantTurnItOn() {
        XCTAssertEqual(unlock.enable(for: "a", pin: "1234") { _ in .blocked }, .blocked)
        XCTAssertNil(unlock.enabledKind(for: "a"))
    }

    func testADeviceWithoutFaceIDOrTouchIDOffersNothing() {
        vault.pins["a"] = "1234"
        vault.kind = nil
        XCTAssertNil(unlock.enabledKind(for: "a"))
        var checked = false
        XCTAssertEqual(unlock.enable(for: "b", pin: "1234") { _ in checked = true; return .valid }, .unreadable)
        XCTAssertFalse(checked)
        XCTAssertNil(vault.pins["b"])
    }

    func testAFailedSaveIsNotReportedAsOn() {
        vault.savesFail = true
        XCTAssertEqual(unlock.enable(for: "a", pin: "1234", check: accepts("1234")), .unreadable)
    }

    func testUnlockChecksTheKeptPIN() async {
        vault.pins["a"] = "1234"
        var checked: [String] = []
        let result = await unlock.unlock("a", reason: "") { checked.append($0); return .valid }
        XCTAssertEqual(result, .unlocked)
        XCTAssertEqual(checked, ["1234"])
        XCTAssertEqual(vault.pins["a"], "1234")
    }

    func testCancellingKeepsItOnAndChecksNothing() async {
        vault.pins["a"] = "1234"
        vault.read = .cancelled
        let result = await unlock.unlock("a", reason: "") { _ in XCTFail("no PIN was read"); return .valid }
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(unlock.enabledKind(for: "a"), .faceID)
    }

    func testAPINChangedElsewhereTurnsItOff() async {
        vault.pins["a"] = "1234"
        let result = await unlock.unlock("a", reason: "", check: accepts("9999"))
        XCTAssertEqual(result, .turnedOff)
        XCTAssertNil(unlock.enabledKind(for: "a"))
    }

    func testTheLockoutAppliesAndKeepsItOn() async {
        vault.pins["a"] = "1234"
        let result = await unlock.unlock("a", reason: "") { _ in .blocked }
        XCTAssertEqual(result, .blocked)
        XCTAssertEqual(unlock.enabledKind(for: "a"), .faceID)
    }

    func testAnItemTheSystemDroppedTurnsItOff() async {
        vault.pins["a"] = "1234"
        vault.read = .missing
        let result = await unlock.unlock("a", reason: "") { _ in XCTFail("no PIN was read"); return .valid }
        XCTAssertEqual(result, .turnedOff)
        XCTAssertNil(vault.pins["a"])
    }

    func testAnUnreadablePINRecordChangesNothing() async {
        vault.pins["a"] = "1234"
        let result = await unlock.unlock("a", reason: "") { _ in .unreadable }
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(unlock.enabledKind(for: "a"), .faceID)
    }

    func testANewPINOnThisDeviceKeepsTheChoice() {
        vault.pins["a"] = "1234"
        unlock.pinChanged(for: "a", to: "5678")
        XCTAssertEqual(vault.pins["a"], "5678")
        // A profile that never turned it on isn't opted in by a PIN change.
        unlock.pinChanged(for: "b", to: "5678")
        XCTAssertNil(vault.pins["b"])
    }

    func testRemovingThePINRemovesTheKeptOne() {
        vault.pins["a"] = "1234"
        unlock.pinChanged(for: "a", to: nil)
        XCTAssertNil(vault.pins["a"])
        vault.pins["a"] = "1234"
        unlock.disable(for: "a")
        XCTAssertNil(vault.pins["a"])
    }
}
#endif

/// CodeRabbit's findings on the first version: a typed PIN belongs to the
/// profile its pad named, and a limit that isn't about the PIN leaves the pad.
final class PINPadOwnershipTests: XCTestCase {
    private func profile(_ id: String) -> UserProfile {
        UserProfile(id: id, name: id, avatarEmoji: nil, hasPin: true, isChild: false)
    }

    func testAPINIsOnlyTriedOnTheProfileItsPadNamed() {
        XCTAssertEqual(TVLoginPreparation.pinToSubmit("1234", typedFor: profile("a"), target: profile("a")), "1234")
        // The server now gives another profile: it is asked for by name.
        XCTAssertNil(TVLoginPreparation.pinToSubmit("1234", typedFor: profile("a"), target: profile("b")))
        XCTAssertNil(TVLoginPreparation.pinToSubmit(nil, typedFor: profile("a"), target: profile("a")))
        XCTAssertEqual(TVLoginPreparation.pinToSubmit("1234", typedFor: nil, target: profile("a")), "1234")
    }

    func testALimitOnTheSignInBeforeThePINCheckLeavesThePad() {
        XCTAssertTrue(SiloHouseholdSearch.staysOnPINPad(checkingPIN: true, padIsShowing: true))
        XCTAssertFalse(SiloHouseholdSearch.staysOnPINPad(checkingPIN: false, padIsShowing: true))
        XCTAssertFalse(SiloHouseholdSearch.staysOnPINPad(checkingPIN: true, padIsShowing: false))
    }
}
