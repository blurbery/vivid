import SwiftUI

/// What a PIN, typed or read back for Face ID or Touch ID, came to.
enum PINEntryOutcome: Equatable {
    /// The PIN was accepted. Whoever asked for it closes the pad.
    case accepted
    /// The PIN was refused. The pad shakes, clears and shows this message.
    case rejected(String)
    /// The check ended another way that is shown elsewhere, or was
    /// cancelled. The pad only clears.
    case dismissed
}

/// What checking a saved profile's Vivid PIN came to.
enum SavedProfilePINCheck: Equatable {
    case valid
    case wrong
    /// Too many wrong tries: the profile takes no PIN for a while.
    case blocked
    /// The PIN record couldn't be read or saved.
    case unreadable
}

/// Which of the device's own checks can stand in for typing a PIN.
enum PINBiometricKind: Equatable {
    case faceID
    case touchID
    case opticID

    var symbol: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        }
    }

    /// Apple's name for the check, which stays as it is in every language.
    var name: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        }
    }

    /// The setting's title, and the pad key's VoiceOver label.
    var unlockTitle: String { String(localized: "Unlock with \(name)") }
}

/// The pad's Face ID or Touch ID key: what it shows and what it runs.
struct PINEntryBiometric {
    let kind: PINBiometricKind
    let unlock: () async -> PINEntryOutcome
}

/// What the PIN pad holds: the digits typed, whether they are being checked
/// and what the last check said.
@Observable @MainActor
final class PINEntryModel {
    static let length = 4

    private(set) var pin = ""
    /// A check is running, or the PIN was accepted and the pad is closing.
    /// The pad takes no input meanwhile.
    private(set) var isChecking = false
    /// Why the last PIN was refused.
    private(set) var message: String?
    /// How many PINs were refused. Each one shakes the dots and, on iPhone
    /// and iPad, plays the error haptic.
    private(set) var rejections = 0

    /// Adds a digit. Returns the PIN to check when this digit completed it.
    func add(_ digit: String) -> String? {
        guard !isChecking, pin.count < Self.length else { return nil }
        pin.append(digit)
        guard pin.count == Self.length else { return nil }
        isChecking = true
        return pin
    }

    func delete() {
        guard !isChecking, !pin.isEmpty else { return }
        pin.removeLast()
    }

    /// Takes a check's answer. A refused PIN clears the dots and keeps the
    /// pad open; an accepted one leaves them filled while the pad closes.
    func finish(_ outcome: PINEntryOutcome) {
        switch outcome {
        case .accepted:
            message = nil
        case .rejected(let reason):
            pin = ""
            message = reason
            rejections += 1
            isChecking = false
        case .dismissed:
            pin = ""
            isChecking = false
        }
    }

    /// Runs a check that needs no typed PIN, such as Face ID, unless one is
    /// already running. Digits typed so far are dropped.
    func check(_ operation: () async -> PINEntryOutcome) async {
        guard !isChecking else { return }
        pin = ""
        isChecking = true
        finish(await operation())
    }
}
