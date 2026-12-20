import XCTest
@testable import Vivid

final class DownloadEnginePreferencesTests: XCTestCase {
    /// With no profile loaded the preferences live under the plain keys and
    /// survive a new settings object.
    func testDownloadPreferencesPersist() throws {
        let suiteName = "vivid.tests.download-preferences.plain.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = DownloadSettings(defaults: defaults)
        XCTAssertTrue(settings.wifiOnlyTransfers)
        XCTAssertFalse(settings.keepsWatchedDownloads)
        settings.wifiOnlyTransfers = false
        settings.keepsWatchedDownloads = true

        let reloaded = DownloadSettings(defaults: defaults)
        XCTAssertFalse(reloaded.wifiOnlyTransfers)
        XCTAssertTrue(reloaded.keepsWatchedDownloads)
    }

    /// Removing a saved profile removes its six download preferences, so
    /// the profile starts from the defaults if it is added again. Another
    /// profile's preferences and the plain keys stay.
    func testRemovingAProfileForgetsItsDownloadPreferences() throws {
        let suiteName = "vivid.tests.download-preferences.forget.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bare = ["downloads.wifiOnly", "downloads.defaultDeleteWatched", "downloads.defaultMaxStorageGB",
                    "downloads.defaultKeepUnwatched", "downloads.sortOption", "downloads.keepWatchedDownloads"]
        func keys(_ scope: String) -> [String] { bare.map { "downloads.profile.\(scope).\($0)" } }
        let settings = DownloadSettings(defaults: defaults)
        for scope in ["a", "b"] {
            settings.load(scope: scope)
            settings.wifiOnlyTransfers = false
            settings.monitoringDeletesWatchedByDefault = true
            settings.monitoringLimitGBByDefault = 20
            settings.monitoringKeepUnwatchedByDefault = 5
            settings.listOrder = DownloadListOrder.allCases.first { $0 != .biggestFirst } ?? .biggestFirst
            settings.keepsWatchedDownloads = true
            // Every value is written under the profile's own keys.
            for key in keys(scope) { XCTAssertNotNil(defaults.object(forKey: key), key) }
        }

        // Removed while another profile is loaded.
        settings.forget(scope: "a")
        for key in keys("a") { XCTAssertNil(defaults.object(forKey: key), key) }
        for key in keys("b") { XCTAssertNotNil(defaults.object(forKey: key), key) }
        XCTAssertFalse(settings.wifiOnlyTransfers, "the loaded profile keeps its values")

        // Added again: the defaults, and only for that profile.
        settings.load(scope: "a")
        XCTAssertTrue(settings.wifiOnlyTransfers)
        XCTAssertFalse(settings.monitoringDeletesWatchedByDefault)
        XCTAssertEqual(settings.monitoringLimitGBByDefault, 0)
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, DownloadSettings.defaultKeepUnwatched)
        XCTAssertEqual(settings.listOrder, .biggestFirst)
        XCTAssertFalse(settings.keepsWatchedDownloads)
        settings.load(scope: "b")
        XCTAssertEqual(settings.monitoringLimitGBByDefault, 20)

        // Removed while it is the profile loaded: its values are not kept
        // in memory to be shown, or written back, later.
        settings.forget(scope: "b")
        for key in keys("b") { XCTAssertNil(defaults.object(forKey: key), key) }
        settings.load(scope: "b")
        XCTAssertEqual(settings.monitoringLimitGBByDefault, 0)
        XCTAssertTrue(settings.wifiOnlyTransfers)
    }
}
