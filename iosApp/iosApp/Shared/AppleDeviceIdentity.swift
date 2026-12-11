import Foundation
import os
import UIKit

/// How this device introduces itself to servers.
struct AppleDeviceIdentity: Sendable {
    let id: String
    let name: String
    let platform: String
    let clientFamily: String
    let clientName: String
    let appVersion: String
    let appBuild: String
    let channel: String

    /// Made once per process, the first time anything asks, which can be on
    /// any thread.
    static var current: AppleDeviceIdentity {
        // Reads the UIKit copy first, so the fallback's wait for main can
        // never happen inside `made`'s one-time initialiser.
        _ = deviceValues
        return made
    }

    private static let made: AppleDeviceIdentity = {
        let device = deviceValues
        #if os(tvOS)
        let platform = "tvOS"
        let family = "tv"
        let clientName = "Vivid Apple TV"
        #else
        let isPad = device.isPad
        let platform = "iOS"
        let family = isPad ? "tablet" : "mobile"
        let clientName = isPad ? "Vivid iPad" : "Vivid iPhone"
        #endif
        return AppleDeviceIdentity(
            id: storedDeviceIdentifier(),
            name: device.name,
            platform: platform,
            clientFamily: family,
            clientName: clientName,
            appVersion: bundleAppVersion,
            appBuild: bundleAppBuild,
            channel: buildChannel
        )
    }()

    static var bundleAppVersion: String { infoString("CFBundleShortVersionString") ?? "unknown" }
    static var bundleAppBuild: String { infoString("CFBundleVersion") ?? "unknown" }

    static var buildChannel: String {
        #if DEBUG
        return "dev"
        #else
        return infoString("VividBuildChannel") ?? "release"
        #endif
    }

    func applyHeaders(to request: inout URLRequest) {
        let headers = [
            ("X-Silo-Device-Id", id),
            ("X-Silo-Device-Name", name),
            ("X-Silo-Device-Platform", platform),
            ("X-Silo-Client-Family", clientFamily),
            ("X-Silo-Client", clientName),
            ("X-Silo-Client-Version", appVersion),
            ("X-Silo-Client-Build", appBuild),
            ("X-Silo-Client-Channel", channel),
        ]
        for (field, value) in headers where !value.isEmpty {
            request.setValue(value, forHTTPHeaderField: field)
        }
    }

    // MARK: - UIKit values

    /// What UIKit says about this device. UIKit only answers on the main
    /// actor and `current` can be made on any thread, so the app copies these
    /// on main at launch, before any request (`recordDeviceValues()`).
    private struct DeviceValues: Sendable {
        let name: String
        let isPad: Bool
    }

    private static let recordedDeviceValues = OSAllocatedUnfairLock<DeviceValues?>(initialState: nil)

    /// Copies UIKit's device values for `current`. `VividApp` calls this
    /// first thing at launch; later calls keep the first copy.
    @MainActor
    static func recordDeviceValues() {
        _ = readDeviceValues()
    }

    @MainActor
    private static func readDeviceValues() -> DeviceValues {
        #if os(tvOS)
        let isPad = false // Apple TV's identity doesn't use the idiom.
        #else
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        #endif
        let values = DeviceValues(name: UIDevice.current.name, isPad: isPad)
        return recordedDeviceValues.withLock { recorded in
            if let recorded { return recorded }
            recorded = values
            return values
        }
    }

    /// The launch copy. Nothing in the app asks before `VividApp` records
    /// it, but if something did, this reads UIKit on main and waits.
    private static var deviceValues: DeviceValues {
        if let recorded = recordedDeviceValues.withLock({ $0 }) { return recorded }
        if Thread.isMainThread { return MainActor.assumeIsolated { readDeviceValues() } }
        return DispatchQueue.main.sync { MainActor.assumeIsolated { readDeviceValues() } }
    }

    // MARK: - Device identifier

    private static let deviceIdentifierAccount = "com.blurbery.vivid.device.identity"

    private static func storedDeviceIdentifier() -> String {
        let keychain = SharedKeychain(audience: .userIndependent)
        let stored = Result { try keychain.getChecked(deviceIdentifierAccount) }
        let decision = deviceIdentifier(from: stored) { UUID().uuidString.lowercased() }
        if decision.save {
            keychain.set(decision.identifier, for: deviceIdentifierAccount)
        }
        return decision.identifier
    }

    /// Keeps a stored identifier, and otherwise makes a new one. A new one is
    /// saved unless the Keychain was only briefly unavailable, so the stored
    /// identifier is still there for the next launch.
    static func deviceIdentifier(
        from stored: Result<String?, Error>,
        makeIdentifier: () -> String
    ) -> (identifier: String, save: Bool) {
        switch stored {
        case .success(let value?) where !value.isEmpty:
            return (value, false)
        case .failure(let failure as KeychainReadFailure) where failure.isTemporary:
            return (makeIdentifier(), false)
        default:
            return (makeIdentifier(), true)
        }
    }

    private static func infoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
