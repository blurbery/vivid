import Foundation

/// Settings > Playback > Direct Connections: the one switch for Silo's
/// direct path. On by default, so Vivid follows the server; turning it off
/// stops the engine, withdraws the device's enrollment and leaves every
/// request exactly as it was before the feature existed.
///
/// Kept on this device only. The key starts with `player.`, which iCloud
/// preference sync never carries, and it isn't in the sync allowlist.
enum SiloDirectFeature {
    static let defaultsKey = "player.siloDirectConnectionsEnabled"

    /// Tests point this at their own store. `nonisolated(unsafe)`: only
    /// tests change it, before the code they check reads it.
    nonisolated(unsafe) static var defaults: UserDefaults = .standard

    /// Whether this build carries the engine. A build without it can't use
    /// the direct path whatever the switch says. The bundle doesn't change
    /// while the app runs, so the file system is asked once.
    private static let engineIsEmbedded = SiloDirectEngineLoader.isEmbedded

    /// Whether Settings shows the switch: on a Silo server, in a build that
    /// carries the engine. Without the engine the switch would do nothing.
    static var isOffered: Bool { isOffered(provider: MediaServerProvider.active, engineIsEmbedded: engineIsEmbedded) }

    static func isOffered(provider: MediaServerProvider, engineIsEmbedded: Bool) -> Bool {
        provider == .silo && engineIsEmbedded
    }

    /// Read on every use, never cached, so a change applies at once.
    static var isEnabled: Bool {
        defaults.object(forKey: defaultsKey) == nil ? true : defaults.bool(forKey: defaultsKey)
    }

    /// Stores the choice and tells the connection, which stops and withdraws
    /// when it was turned off.
    static func setEnabled(_ enabled: Bool) {
        let changed = isEnabled != enabled
        defaults.set(enabled, forKey: defaultsKey)
        guard changed else { return }
        SiloDirectConnection.shared.featureChanged()
    }

    /// Back to the default, for Reset Playback Settings.
    static func reset() {
        let wasEnabled = isEnabled
        defaults.removeObject(forKey: defaultsKey)
        if !wasEnabled { SiloDirectConnection.shared.featureChanged() }
    }
}
