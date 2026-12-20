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

    /// Saves a viewer's choices the way their own session did: through a
    /// separate settings object, leaving the one under test untouched.
    private func save(_ choices: Choices) throws {
        let theirs = PlayerSettings(defaults: defaults)
        theirs.setQualityPreset(try XCTUnwrap(VividQualityPresets.preset(id: choices.quality)))
        theirs.hideFutureEpisodeSpoilers = choices.hidesSpoilers
        theirs.setThemeMusicEnabled(choices.playsThemeMusic)
        theirs.setThemeMusicVolumePercent(choices.themeMusicVolume)
    }

    func testSettingsAreReadAgainWhenTheViewerChangesInEitherDirection() throws {
        let first = Choices(quality: "720p", hidesSpoilers: true, playsThemeMusic: false, themeMusicVolume: 20)
        let second = Choices(quality: "480p", hidesSpoilers: false, playsThemeMusic: true, themeMusicVolume: 60)

        try save(first)
        let settings = PlayerSettings(defaults: defaults)
        settings.reloadIfScopeChanged(to: "first-viewer")
        XCTAssertEqual(Choices(settings), first)

        // The second viewer's values are now the saved ones, as they are once
        // the profile changes; memory still holds the first viewer's.
        try save(second)
        XCTAssertEqual(Choices(settings), first)
        XCTAssertTrue(settings.reloadIfScopeChanged(to: "second-viewer"))
        XCTAssertEqual(Choices(settings), second)

        // And back again.
        try save(first)
        XCTAssertTrue(settings.reloadIfScopeChanged(to: "first-viewer"))
        XCTAssertEqual(Choices(settings), first)
    }

    func testSettingsAreLeftAloneWhileTheViewerIsTheSameOrUnknown() throws {
        let first = Choices(quality: "720p", hidesSpoilers: true, playsThemeMusic: false, themeMusicVolume: 20)
        let other = Choices(quality: "480p", hidesSpoilers: false, playsThemeMusic: true, themeMusicVolume: 60)

        try save(first)
        let settings = PlayerSettings(defaults: defaults)
        settings.reloadIfScopeChanged(to: "first-viewer")
        try save(other)

        XCTAssertFalse(settings.reloadIfScopeChanged(to: "first-viewer"))
        // Between profiles there is no scope, and nothing to load for it.
        XCTAssertFalse(settings.reloadIfScopeChanged(to: nil))
        XCTAssertEqual(Choices(settings), first)
    }

    #if os(tvOS)
    /// Apple TV has no other reload on a profile change: the root model's is
    /// the only one, and it has to come before the theme music is reset and
    /// before anything waits.
    func testAProfileChangeReloadsThePlayerSettings() async {
        let model = AppRootModel()
        var reloads = 0
        model.reloadPlayerSettings = { reloads += 1 }

        await model.activeProfileChanged()

        XCTAssertEqual(reloads, 1)
    }
    #endif
}
