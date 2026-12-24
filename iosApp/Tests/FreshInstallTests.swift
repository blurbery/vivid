import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Old Keychain items are cleared on a new install, and never because the
/// settings failed to load.
///
/// The settings are held in memory and the file is the test's own, so nothing
/// reaches the device's settings or Keychain.
final class FreshInstallTests: XCTestCase {
    private let marker = "vivid.installationMarker.v1"
    private let defaults = MemoryDefaults()
    private let appGroup = MemoryDefaults()
    private var file: URL!
    private var clears = 0
    private var clearSucceeds = true
    private var stop: FreshInstallLocalData.LaunchStop?
    /// The settings as a launch cut off during the last clear leaves them.
    private var valuesDuringClear: [String: Any] = [:]

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-install-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        file = folder.appendingPathComponent("settings.plist")
    }

    // MARK: New installs

    func testAFirstInstallAndAReinstallClearOnce() {
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 1)
        XCTAssertNotNil(defaults.values[marker])
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 1)
    }

    /// The system can save its own settings, and the Top Shelf its status,
    /// before the app first opens.
    func testSettingsTheAppDidNotSaveStillCountAsNew() throws {
        try save(["AppleLanguages": ["en"]])
        defaults.values = ["AppleLanguages": ["en"]]
        appGroup.values = [SharedStorage.topShelfLastStatusKey: "empty", SharedStorage.topShelfLastRunAtKey: "now"]
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 1)
    }

    /// Vivid saves settings of its own before the next launch.
    func testAFailedClearIsTriedOnceMoreAndNeverAfterThat() {
        for secondTrySucceeds in [true, false] {
            defaults.values = [:]
            clears = 0
            clearSucceeds = false
            XCTAssertFalse(prepare(), "Launch must not go on with an earlier install's logins")
            XCTAssertEqual(stop, .oldLoginsNotCleared)
            defaults.values["vivid.somethingNew"] = "saved"

            clearSucceeds = secondTrySucceeds
            XCTAssertTrue(prepare(), "A clear that keeps failing must not lock the person out")
            XCTAssertEqual(clears, 2)

            // The person has signed in by now.
            defaults.values["serverUrl"] = "https://server.example"
            for succeeds in [true, false] {
                clearSucceeds = succeeds
                XCTAssertTrue(prepare())
            }
            XCTAssertEqual(clears, 2)
        }
    }

    func testAClearThatWasCutOffIsTriedOnceMoreAndNeverAfterThat() {
        XCTAssertTrue(prepare())
        defaults.values = valuesDuringClear
        clearSucceeds = false
        XCTAssertTrue(prepare(), "A launch that was cut off must not lock the person out")
        XCTAssertEqual(clears, 2)

        defaults.values = valuesDuringClear
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 2)
    }

    /// An older version takes the pending marker for an existing install.
    func testLoginsSavedBeforeTheRetryAreKept() {
        for store in [defaults, appGroup] {
            defaults.values = [:]
            clears = 0
            clearSucceeds = false
            XCTAssertFalse(prepare())
            store.values[SharedStorage.savedAccountsKey] = Data()

            clearSucceeds = true
            XCTAssertTrue(prepare())
            store.values[SharedStorage.savedAccountsKey] = nil
            XCTAssertTrue(prepare())
            XCTAssertEqual(clears, 1)
        }
    }

    // MARK: Settings that don't load

    func testSettingsOnDiskThatDoNotLoadKeepTheLogins() throws {
        for saved in [[marker: "saved", "vivid.accounts.v1": Data()], ["serverUrl": "https://server.example"]] as [[String: Any]] {
            try save(saved)
            XCTAssertFalse(prepare())
            XCTAssertEqual(stop, .settingsUnreadable)
            XCTAssertEqual(clears, 0)
            XCTAssertTrue(defaults.values.isEmpty, "Nothing may be written over settings that couldn't be read")
        }
    }

    func testAFileThatCannotBeReadKeepsTheLogins() throws {
        try Data("not settings".utf8).write(to: file)
        XCTAssertFalse(prepare())

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertFalse(prepare())

        XCTAssertEqual(clears, 0)
        XCTAssertTrue(defaults.values.isEmpty)
    }

    /// The App Group reading correctly doesn't make the app's own settings
    /// safe to write over.
    func testUnreadSettingsAreLeftAloneEvenWhenTheAppGroupLoads() throws {
        try save([marker: "saved"])
        appGroup.values = [SharedStorage.savedAccountsKey: Data()]
        XCTAssertFalse(prepare())
        XCTAssertEqual(clears, 0)
        XCTAssertTrue(defaults.values.isEmpty)
    }

    func testSettingsThatCannotBeSavedKeepTheLogins() {
        defaults.dropsWrites = true
        XCTAssertFalse(prepare())
        XCTAssertEqual(clears, 0)
    }

    // MARK: Earlier installs

    func testAnUpdateFromBeforeTheMarkerKeepsTheLogins() throws {
        for key in ["vivid.accounts.v1", "serverUrl", "vivid.somethingOlder"] {
            defaults.values = [key: "saved"]
            try save([key: "saved"])
            XCTAssertTrue(prepare(), key)
            XCTAssertNotNil(defaults.values[marker], key)
        }
        XCTAssertEqual(clears, 0)
    }

    /// As after a backup or a move to a new device, which bring the marker.
    func testRestoredSettingsKeepTheLoginsAndTheMarker() throws {
        defaults.values = [marker: "restored"]
        try save([marker: "restored"])
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 0)
        XCTAssertEqual(defaults.values[marker] as? String, "restored")
    }

    func testSavedProfilesInTheAppGroupKeepTheLogins() {
        appGroup.values = [SharedStorage.savedAccountsKey: Data()]
        XCTAssertTrue(prepare())
        XCTAssertEqual(clears, 0)
        XCTAssertNotNil(defaults.values[marker])
    }

    // MARK: Helpers

    /// Whether launch can go on. `stop` says why not.
    private func prepare() -> Bool {
        stop = FreshInstallLocalData.prepare(defaults: defaults, appGroup: appGroup, settingsFile: file) {
            clears += 1
            valuesDuringClear = defaults.values
            return clearSucceeds
        }
        return stop == nil
    }

    private func save(_ settings: [String: Any]) throws {
        try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0).write(to: file)
    }
}

/// Settings kept in memory. Nothing is read from or saved to the device.
private final class MemoryDefaults: UserDefaults {
    var values: [String: Any] = [:]
    var dropsWrites = false

    convenience init() { self.init(suiteName: "fresh-install-tests.unused")! }

    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func dictionaryRepresentation() -> [String: Any] { values }
    override func set(_ value: Any?, forKey key: String) {
        if !dropsWrites { values[key] = value }
    }
}
