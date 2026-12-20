import Foundation
import Observation

/// The device's download preferences, kept per profile once a profile is
/// loaded. None of them is sent to a server.
@Observable
final class DownloadSettings {
    @MainActor static let shared = DownloadSettings()

    private enum Key {
        static let wifiOnly = "downloads.wifiOnly"
        static let deleteWatched = "downloads.defaultDeleteWatched"
        static let limitGB = "downloads.defaultMaxStorageGB"
        static let keepUnwatched = "downloads.defaultKeepUnwatched"
        static let order = "downloads.sortOption"
        static let keepWatched = "downloads.keepWatchedDownloads"
    }

    var wifiOnlyTransfers: Bool { didSet { store(wifiOnlyTransfers, Key.wifiOnly) } }
    var monitoringDeletesWatchedByDefault: Bool { didSet { store(monitoringDeletesWatchedByDefault, Key.deleteWatched) } }
    /// Gigabytes of 1,073,741,824 bytes; 0 means unlimited.
    var monitoringLimitGBByDefault: Int { didSet { store(monitoringLimitGBByDefault, Key.limitGB) } }
    /// Unwatched episodes an Emby or Jellyfin monitoring rule keeps; 3 at first.
    var monitoringKeepUnwatchedByDefault: Int { didSet { store(monitoringKeepUnwatchedByDefault, Key.keepUnwatched) } }
    var listOrder: DownloadListOrder { didSet { store(listOrder.rawValue, Key.order) } }
    var keepsWatchedDownloads: Bool { didSet { store(keepsWatchedDownloads, Key.keepWatched) } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var scope: String?

    /// Registers the defaults under the plain keys and reads them. Nothing is
    /// written back.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.wifiOnly: true,
            Key.deleteWatched: false,
            Key.limitGB: 0,
            Key.keepUnwatched: Self.defaultKeepUnwatched,
            Key.order: DownloadListOrder.biggestFirst.rawValue,
            Key.keepWatched: false,
        ])
        wifiOnlyTransfers = defaults.bool(forKey: Key.wifiOnly)
        monitoringDeletesWatchedByDefault = defaults.bool(forKey: Key.deleteWatched)
        monitoringLimitGBByDefault = defaults.integer(forKey: Key.limitGB)
        monitoringKeepUnwatchedByDefault = Self.keepCount(defaults.object(forKey: Key.keepUnwatched))
        listOrder = DownloadListOrder(rawValue: defaults.string(forKey: Key.order) ?? "") ?? .biggestFirst
        keepsWatchedDownloads = defaults.bool(forKey: Key.keepWatched)
    }

    static let defaultKeepUnwatched = 3

    /// A saved keep count, or the default when it's missing or below one.
    private static func keepCount(_ value: Any?) -> Int {
        guard let count = value as? Int, count >= 1 else { return defaultKeepUnwatched }
        return count
    }

    /// Loads the preferences of the player settings' current profile scope.
    @MainActor
    func reloadForCurrentProfile() {
        #if os(iOS)
        load(scope: PlayerSettings.currentScopeIdentifier)
        #endif
    }

    /// Switches to another profile's preferences (nil for the plain keys) and
    /// writes each value read straight back under that scope's keys.
    func load(scope newScope: String?) {
        guard newScope != scope else { return }
        scope = newScope
        // Registered defaults only cover the plain keys.
        wifiOnlyTransfers = defaults.object(forKey: key(Key.wifiOnly)) as? Bool ?? true
        monitoringDeletesWatchedByDefault = defaults.bool(forKey: key(Key.deleteWatched))
        monitoringLimitGBByDefault = defaults.integer(forKey: key(Key.limitGB))
        monitoringKeepUnwatchedByDefault = Self.keepCount(defaults.object(forKey: key(Key.keepUnwatched)))
        listOrder = DownloadListOrder(rawValue: defaults.string(forKey: key(Key.order)) ?? "") ?? .biggestFirst
        keepsWatchedDownloads = defaults.bool(forKey: key(Key.keepWatched))
    }

    /// Removes the preferences saved for one profile, when its saved profile
    /// is removed. The plain keys and other profiles' stay. When it is the
    /// profile loaded, the plain keys' values are shown again.
    func forget(scope removed: String) {
        for bare in [Key.wifiOnly, Key.deleteWatched, Key.limitGB, Key.keepUnwatched, Key.order, Key.keepWatched] {
            defaults.removeObject(forKey: "downloads.profile.\(removed).\(bare)")
        }
        if scope == removed { load(scope: nil) }
    }

    private func key(_ bare: String) -> String {
        guard let scope else { return bare }
        return "downloads.profile.\(scope).\(bare)"
    }

    private func store(_ value: Any, _ bare: String) {
        defaults.set(value, forKey: key(bare))
    }
}
