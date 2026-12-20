import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The player settings in memory belong to one server and profile. These
/// check that they are read again when that changes, so a details page or a
/// new player never runs on the previous viewer's choices.
@MainActor
final class PlayerSettingsProfileSwitchTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    /// The viewer the test says is active. Only ever one of the two scopes
    /// below, in a suite of its own, so nothing here can read or write the
    /// signed-in profile's settings.
    private let active = ActiveViewer()

    /// Built the way the app builds a scope: server, profile and device.
    private static func scope(profile: String) -> String {
        Data("https://switch-tests.invalid|\(profile)|test-device".utf8).base64EncodedString()
    }

    private static let firstViewer = scope(profile: "first-viewer")
    private static let secondViewer = scope(profile: "second-viewer")

    /// Unchecked because only the tests, on the main actor, touch it.
    private final class ActiveViewer: @unchecked Sendable {
        var scope: String?
    }

    /// Settings that follow whichever viewer the test has made active.
    private func makeSettings() -> PlayerSettings {
        let active = active
        return PlayerSettings(defaults: defaults, activeScope: { active.scope })
    }

    override func setUp() async throws {
        suiteName = "vivid-profile-switch-tests-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    /// What one viewer chose, for the settings a details page and the theme
    /// music read before any player exists.
    private struct Choices: Equatable {
        var quality: String
        var hidesSpoilers: Bool
        var playsThemeMusic: Bool
        var themeMusicVolume: Int

        init(quality: String, hidesSpoilers: Bool, playsThemeMusic: Bool, themeMusicVolume: Int) {
            self.quality = quality
            self.hidesSpoilers = hidesSpoilers
            self.playsThemeMusic = playsThemeMusic
            self.themeMusicVolume = themeMusicVolume
        }

        init(_ settings: PlayerSettings) {
            quality = settings.currentQualityPreset?.id ?? ""
            hidesSpoilers = settings.hideFutureEpisodeSpoilers
            playsThemeMusic = settings.themeMusicEnabled
            themeMusicVolume = settings.themeMusicVolumePercent
        }
    }

    /// Saves a viewer's choices in their own partition, the way their own
    /// session did: through settings that only ever knew that viewer.
    private func save(_ choices: Choices, for scope: String) throws {
        let theirs = PlayerSettings(defaults: defaults, activeScope: { scope })
        theirs.setQualityPreset(try XCTUnwrap(VividQualityPresets.preset(id: choices.quality)))
        theirs.hideFutureEpisodeSpoilers = choices.hidesSpoilers
        theirs.setThemeMusicEnabled(choices.playsThemeMusic)
        theirs.setThemeMusicVolumePercent(choices.themeMusicVolume)
    }

    private let first = Choices(quality: "720p", hidesSpoilers: true, playsThemeMusic: false, themeMusicVolume: 20)
    private let second = Choices(quality: "480p", hidesSpoilers: false, playsThemeMusic: true, themeMusicVolume: 60)

    /// What is stored for a viewer, read by settings made for them alone.
    private func stored(for scope: String) -> Choices {
        Choices(PlayerSettings(defaults: defaults, activeScope: { scope }))
    }

    func testDefaultScopeFollowsTheActiveServerAndProfile() throws {
        try save(first, for: Self.firstViewer)
        try save(second, for: Self.secondViewer)

        // Supply only the raw identity. The default lookup must find the
        // independently keyed choices, both at initialisation and on reload.
        let server = " https://switch-tests.invalid "
        let settings = PlayerSettings.$testScopeInputs.withValue((server, "first-viewer", "test-device")) {
            PlayerSettings(defaults: defaults)
        }
        XCTAssertEqual(Choices(settings), first)

        PlayerSettings.$testScopeInputs.withValue((server, " second-viewer ", "test-device")) {
            XCTAssertTrue(settings.reloadIfScopeChanged())
            XCTAssertEqual(Choices(settings), second)
            XCTAssertFalse(settings.reloadIfScopeChanged())
        }
    }

    func testEachViewersOwnSettingsComeBackWhenTheActiveViewerChanges() throws {
        try save(first, for: Self.firstViewer)
        try save(second, for: Self.secondViewer)
        active.scope = Self.firstViewer
        let settings = makeSettings()
        XCTAssertEqual(Choices(settings), first)

        // The profile changes underneath; memory still holds the first
        // viewer's values until something reloads.
        active.scope = Self.secondViewer
        XCTAssertEqual(Choices(settings), first)
        XCTAssertTrue(settings.reloadIfScopeChanged())
        XCTAssertEqual(Choices(settings), second)
        XCTAssertFalse(settings.reloadIfScopeChanged(), "Nothing to do while the viewer is the same")

        // And back again.
        active.scope = Self.firstViewer
        XCTAssertTrue(settings.reloadIfScopeChanged())
        XCTAssertEqual(Choices(settings), first)
        XCTAssertFalse(settings.reloadIfScopeChanged())

        // Neither switch wrote one viewer's values over the other's.
        XCTAssertEqual(stored(for: Self.firstViewer), first)
        XCTAssertEqual(stored(for: Self.secondViewer), second)
    }

    func testReturningToARemovedViewerReloadsTheEmptyPartition() throws {
        try save(first, for: Self.firstViewer)
        active.scope = Self.firstViewer
        let settings = makeSettings()
        XCTAssertEqual(Choices(settings), first)

        // Removal clears the partition after sign-out. There may be no
        // intervening reload before this same viewer signs back in.
        active.scope = nil
        let prefix = "player.serverDeviceSettings.\(Self.firstViewer)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        active.scope = Self.firstViewer
        XCTAssertTrue(settings.reloadIfScopeChanged())
        XCTAssertTrue(settings.themeMusicEnabled)
        XCTAssertFalse(settings.hideFutureEpisodeSpoilers)
        XCTAssertFalse(settings.reloadIfScopeChanged())
    }

    func testSettingsAreLeftAloneWhileNoProfileIsActive() throws {
        try save(first, for: Self.firstViewer)
        try save(second, for: Self.secondViewer)
        active.scope = Self.firstViewer
        let settings = makeSettings()

        // Between profiles there is no scope, and nothing to load for it.
        active.scope = nil
        XCTAssertFalse(settings.reloadIfScopeChanged())
        XCTAssertEqual(Choices(settings), first)

        active.scope = Self.secondViewer
        XCTAssertTrue(settings.reloadIfScopeChanged())
        XCTAssertEqual(Choices(settings), second)
    }

    #if os(tvOS)
    /// Apple TV has no other reload on a profile change: the root model's is
    /// the only one. This runs the model's own profile-change handler, with
    /// its own reload call, against the two test viewers.
    func testTheRootModelsProfileChangeBringsInTheNewViewersSettings() async throws {
        try save(first, for: Self.firstViewer)
        try save(second, for: Self.secondViewer)
        active.scope = Self.firstViewer
        let settings = makeSettings()
        let model = AppRootModel()
        model.playerSettings = { settings }

        active.scope = Self.secondViewer
        await model.activeProfileChanged()
        XCTAssertEqual(Choices(settings), second)

        active.scope = Self.firstViewer
        await model.activeProfileChanged()
        XCTAssertEqual(Choices(settings), first)
    }
    #endif
}
