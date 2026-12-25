import XCTest
@testable import Vivid

/// Which profiles keep what they watch off the Lock Screen, and what their
/// download notifications and Live Activity say.
@MainActor
final class ProfilePINCheckTests: XCTestCase {
    private static let emby = "emby:one"
    private static let silo = "silo-one"

    // MARK: The profile's own PIN

    func testEachProfileIsJudgedByItsOwnPINWhicheverIsInUse() throws {
        let rig = try makeRig()
        let locked = account("locked"), open = account("open")
        XCTAssertTrue(rig.keychain.set("{}", for: SharedStorage.savedProfilePINAccount(for: locked.id)))
        for active in [locked, open] {
            let check = try makeCheck([locked, open], active: active, in: rig)
            XCTAssertEqual(check.hasPIN(serverID: Self.emby, profileID: "locked"), true)
            XCTAssertEqual(check.hasPIN(serverID: Self.emby, profileID: "open"), false)
            XCTAssertEqual(check.profilesWithPIN, [EpisodeAirScope(serverID: Self.emby, profileID: "locked")])
        }
        // The same profile ID on another server is another profile.
        let check = try makeCheck([locked, open], active: open, in: rig)
        XCTAssertNil(check.hasPIN(serverID: "emby:two", profileID: "locked"))
    }

    func testAPINAddedLaterIsSeenAtOnce() throws {
        let rig = try makeRig()
        let viewer = account("viewer")
        let check = try makeCheck([viewer], active: viewer, in: rig)
        XCTAssertEqual(check.hasPIN(serverID: Self.emby, profileID: "viewer"), false)
        XCTAssertTrue(rig.keychain.set("{}", for: SharedStorage.savedProfilePINAccount(for: viewer.id)))
        XCTAssertEqual(check.hasPIN(serverID: Self.emby, profileID: "viewer"), true)
    }

    func testAKeychainThatCantAnswerIsUnknown() throws {
        let rig = try makeRig(readItem: { _ in (errSecInteractionNotAllowed, nil) })
        let viewer = account("viewer")
        let check = try makeCheck([viewer], active: viewer, in: rig)
        XCTAssertNil(check.hasPIN(serverID: Self.emby, profileID: "viewer"))
        XCTAssertTrue(check.profilesWithPIN.isEmpty)
        // The flag alone still says there is one.
        let flagged = account("flagged", pinEnabled: true)
        XCTAssertEqual(try makeCheck([flagged], active: flagged, in: rig).hasPIN(serverID: Self.emby, profileID: "flagged"), true)
    }

    func testAnUnsavedProfileIsKnownOnlyWhileInUse() throws {
        let rig = try makeRig()
        let check = try makeCheck([], active: nil, live: (Self.emby, "new"), in: rig)
        XCTAssertEqual(check.hasPIN(serverID: Self.emby, profileID: "new"), false)
        XCTAssertNil(check.hasPIN(serverID: Self.emby, profileID: "removed"))
        XCTAssertNil(check.hasPIN(serverID: "", profileID: ""))

        // Chosen in Silo, but the saved profile in use still holds another.
        let list = TopShelfAccess.ViewingProfiles(accountEpoch: "epoch", profileIDs: ["main", "member"], lockedProfileIDs: [])
        let main = account("main", serverID: Self.silo), locked = account("main", serverID: Self.silo, pinEnabled: true)
        for (active, expected) in [(main, false), (locked, true)] {
            let check = try makeCheck([active], active: active, live: (Self.silo, "member"), lists: [Self.silo: list], in: rig)
            XCTAssertEqual(check.hasPIN(serverID: Self.silo, profileID: "member"), expected)
        }
        // Another saved profile without a PIN already holds it.
        let member = account("member", serverID: Self.silo)
        let both = try makeCheck([locked, member], active: locked, live: (Self.silo, "member"), lists: [Self.silo: list], in: rig)
        XCTAssertEqual(both.hasPIN(serverID: Self.silo, profileID: "member"), true)
    }

    func testASiloProfilePINCountsFromAnyCopy() throws {
        let rig = try makeRig()
        let saved = account("saved", serverID: Self.silo, siloHasPIN: true)
        let listed = account("listed", serverID: Self.silo)
        let open = account("open", serverID: Self.silo)
        let list = TopShelfAccess.ViewingProfiles(
            accountEpoch: "epoch", profileIDs: ["saved", "listed", "open", "member"], lockedProfileIDs: ["listed"]
        )
        let check = try makeCheck([saved, listed, open], active: open, lists: [Self.silo: list], in: rig)
        XCTAssertEqual(check.hasPIN(serverID: Self.silo, profileID: "saved"), true)
        XCTAssertEqual(check.hasPIN(serverID: Self.silo, profileID: "listed"), true)
        XCTAssertEqual(check.hasPIN(serverID: Self.silo, profileID: "open"), false)
        XCTAssertNil(check.hasPIN(serverID: Self.silo, profileID: "member"), "not saved here, so its Vivid PIN isn't known")
        XCTAssertEqual(check.profilesWithoutPIN, [EpisodeAirScope(serverID: Self.silo, profileID: "open")])
        // Once removed from this device, nothing vouches for a profile.
        let removed = try makeCheck([saved, listed], active: saved, lists: [Self.silo: list], in: rig)
        XCTAssertTrue(removed.profilesWithoutPIN.isEmpty)
    }

    // MARK: What downloads say

    func testNoticesNameNothingForAProfileWithAPIN() {
        let finished = record("1", title: "Secret Episode", seriesTitle: "Secret Show")
        typealias Alerts = DownloadEngine.Alerts
        XCTAssertEqual(Alerts.completedBody(finished, hidesTitles: true), "A download is ready to watch offline.")
        XCTAssertEqual(Alerts.failedBody(finished, hidesTitles: true), "Download failed")
        XCTAssertEqual(Alerts.newEpisodesBody(count: 2, seriesTitles: ["Secret Show"], hidesTitles: true),
                       "2 new episodes are downloading")

        XCTAssertEqual(Alerts.completedBody(finished, hidesTitles: false), "Secret Show (S2E8) is ready to watch offline")
        XCTAssertEqual(Alerts.failedBody(finished, hidesTitles: false), "Download failed: Secret Show (S2E8)")
        XCTAssertEqual(Alerts.newEpisodesBody(count: 2, seriesTitles: ["Secret Show"], hidesTitles: false),
                       "2 new episodes of Secret Show are downloading")
    }

    func testDownloadsWithNoKnownOwnerHideTheirTitles() {
        XCTAssertTrue(DownloadEngine.hidesTitles(of: nil))
        XCTAssertTrue(DownloadEngine.hidesTitles(of: DownloadScope(serverId: "", profileId: "")))
    }

    func testTheLiveActivityHidesTheTitleAndEpisodeButKeepsTheProgress() {
        let queue = [record("2", title: "Next Secret", seriesTitle: "Secret Show"),
                     record("1", title: "Secret Episode", seriesTitle: "Secret Show")]
        let open = DownloadLiveActivityController.state(active: queue, finishedCount: 1, totalRate: 0, hidesTitles: false)
        let hidden = DownloadLiveActivityController.state(active: queue, finishedCount: 1, totalRate: 0, hidesTitles: true)
        XCTAssertEqual(open.title, "Secret Episode")
        XCTAssertEqual(open.subtitle, "Secret Show" + DownloadEngine.dot + "S2 · E8")
        XCTAssertEqual(hidden.title, "2 downloads")
        XCTAssertNil(hidden.subtitle)
        // A PIN added while it runs isn't held back like progress is.
        XCTAssertFalse(DownloadLiveActivityController.progressOnly(from: open, to: hidden))

        var same = hidden
        same.title = open.title
        same.subtitle = open.subtitle
        XCTAssertEqual(same, open, "only the text differs")
        let one = DownloadLiveActivityController.state(active: [queue[1]], finishedCount: 0, totalRate: 0, hidesTitles: true)
        XCTAssertEqual(one.title, "Download")
    }

    // MARK: Helpers

    private struct Rig {
        let defaults: SharedDefaults
        let keychain: SharedKeychain
    }

    private func makeRig(readItem: (([String: Any]) -> (OSStatus, Data?))? = nil) throws -> Rig {
        let suiteName = "profile-pin-check-tests.\(UUID().uuidString)"
        let standardName = suiteName + ".standard"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let standard = try XCTUnwrap(UserDefaults(suiteName: standardName))
        let keychain = SharedKeychain(service: suiteName, accessGroup: nil, usesUserIndependentKeychain: false,
                                      allowsAppLocalFallback: false, readItem: readItem)
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: suiteName] as CFDictionary)
        }
        return Rig(defaults: SharedDefaults(suite: suite, standard: standard), keychain: keychain)
    }

    /// Nothing here changes the store, so its live collaborators are never used.
    private func makeCheck(_ accounts: [TVSavedAccount], active: TVSavedAccount?, live: (String, String)? = nil,
                           lists: [String: TopShelfAccess.ViewingProfiles] = [:], in rig: Rig) throws -> ProfilePINCheck {
        let dates = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Date()) })
        rig.defaults.set(try JSONEncoder().encode(accounts), forKey: SharedStorage.savedAccountsKey)
        rig.defaults.set(try JSONEncoder().encode(dates), forKey: "vivid.accountModificationDates.v1")
        rig.defaults.set(active?.id, forKey: SharedStorage.activeSavedAccountKey)
        return ProfilePINCheck(
            store: TVSavedAccountStore(defaults: rig.defaults, keychain: rig.keychain),
            liveServerID: live?.0 ?? active?.serverID, liveProfileID: live?.1 ?? active?.profile?.id,
            currentProfile: active?.profile, viewingProfiles: lists
        )
    }

    private func account(_ name: String, serverID: String = ProfilePINCheckTests.emby, pinEnabled: Bool? = nil,
                         siloHasPIN: Bool = false) -> TVSavedAccount {
        TVSavedAccount(
            id: "\(name)-\(UUID().uuidString)", serverID: serverID, userID: name, username: name,
            profile: UserProfile(id: name, name: name, avatarEmoji: nil, hasPin: siloHasPIN, isChild: false, isPrimary: true),
            requiresLogin: false, pinEnabled: pinEnabled
        )
    }

    private func record(_ id: String, title: String, seriesTitle: String) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: "series", episodeId: "episode-\(id)", mediaFileId: 1, format: "original",
            serverStatus: "ready", localStatus: .downloading, fileSize: 100, bytesDownloaded: 50,
            title: title, subtitle: "S2 · E8", seriesTitle: seriesTitle, seasonNumber: 2, episodeNumber: 8,
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }
}
