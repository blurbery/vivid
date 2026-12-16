// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation

/// Reloads for a transient source failure, shared by every source instance
/// of one playback episode, including reloads.
///
/// One reload is allowed at a time. Another becomes available once playback
/// has run steadily for `VividPrematureEndRecoveryGate.requiredPlaybackSeconds`
/// since the last one, so a long film recovers each separate drop while a
/// source that fails again straight after reopening falls through to the
/// next option instead of looping.
public final class VividTransientRecoveryBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = VividPrematureEndRecoveryGate()
    private var cancelled = false

    public init() {}

    /// Server errors and lost or refused connections a reload may recover from.
    public static func recognises(_ code: Int) -> Bool {
        [500, 502, 503, 504, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost,
         NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
         NSURLErrorNotConnectedToInternet].contains(code)
    }

    /// Counts steady playback since the last reload, as
    /// `VividPrematureEndRecoveryGate.observe` does.
    func observe(position: Double, uptime: Double, playing: Bool, rate: Double) {
        lock.lock(); defer { lock.unlock() }
        gate.observe(position: position, uptime: uptime, playing: playing, rate: rate)
    }

    /// True for the first reload, and again after enough steady playback
    /// since the last one, until cancelled.
    public func beginReload() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        return gate.begin()
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }
}
