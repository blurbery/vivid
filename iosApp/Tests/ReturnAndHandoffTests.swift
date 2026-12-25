#if os(iOS)
import CryptoKit
import Security
import XCTest
@testable import Vivid

/// What is left behind on iPhone and iPad after coming back to Vivid or
/// switching profiles: the state device handoff waits on, a search that
/// waited for a player, and a video in the Picture in Picture window.
///
/// Every test uses its own store over its own defaults and Keychain service.
@MainActor
final class ReturnAndHandoffTests: XCTestCase {
    // MARK: Device handoff after a return

    /// `DeviceHandoffStore.scope()` is nil while either of these is set.
    func testChoosingAProfileAfterAReturnLeavesNothingHoldingHandoffBack() throws {
        let store = try makeRig().store
        for _ in 0..<2 {
            defaults?.set(String(Date().timeIntervalSince1970 - 16 * 60), forKey: "vivid.accounts.backgroundedAt")
            store.enteredForeground(video: nil)
            XCTAssertTrue(store.showsSelector)

            // How a finished switch closes Who's watching.
            store.showsSelector = false
            XCTAssertFalse(store.showsAnimation)
        }
    }

    // MARK: A search behind a player

    func testASearchBehindAPlayerOpensOnlyForTheProfileThatAsked() throws {
        let url = try XCTUnwrap(URL(string: "vivid://search?q=film"))
        for (asked, chosen) in [("owner", "owner"), ("owner", "other"), (nil, nil), (nil, "other")] as [(String?, String?)] {
            let model = makeModel(profile: asked)
            model.router.presentPlayer(contentId: "playing")
            model.handleDeepLink(url)
            XCTAssertEqual(model.pendingDeepLink, url)
            XCTAssertNil(model.router.requestedSearch)

            // Still open: it goes on waiting for the same profile.
            model.openPendingDeepLink()
            XCTAssertEqual(model.pendingDeepLink, url)

            model.router.presentedPlayer = nil
            model.selectedAccount = { chosen }
            model.openPendingDeepLink()
            XCTAssertEqual(model.router.requestedSearch?.query, asked == chosen ? "film" : nil)
            XCTAssertNil(model.pendingDeepLink, "opened or dropped, never kept for the next profile")
        }
    }

    /// The link that takes its place may come before anyone is signed in.
    func testALaterLinkDoesNotInheritTheWaitingSearchsProfile() throws {
        let model = makeModel(profile: "owner")
        model.router.presentPlayer(contentId: "playing")
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://search?q=film")))
        model.router.presentedPlayer = nil
        model.router.authState = .needsLogin
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://search?q=series")))

        model.selectedAccount = { "other" }
        model.router.authState = .authenticated
        model.openPendingDeepLink()
        XCTAssertEqual(model.router.requestedSearch?.query, "series")
    }

    // MARK: Picture in Picture and a switch

    func testOpeningAnotherProfileWithItsPINEndsTheWindow() throws {
        let rig = try makeRig()
        XCTAssertTrue(rig.store.unlock(rig.locked.id, pin: Self.pin))
        XCTAssertEqual(rig.store.sessionForSwitch(to: rig.locked)?.endsWindow, true)
        XCTAssertNil(rig.store.sessionForSwitch(to: rig.locked), "a PIN opens the profile once")
    }

    /// The switch changes the sign-in next, so the report must be out first.
    func testASwitchWaitsForThePlayersLastReport() async throws {
        let player = try PlayerPolishFixture.make(in: self).model
        let report = holdLastReport(of: player)
        player.cleanup()
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            report.release.finish()
        }

        await player.waitForCleanupCompletion(upTo: .seconds(30))
        XCTAssertEqual(report.sent.count, 1)
    }

    func testAServerThatNeverAnswersHoldsASwitchOnlyForTheLimit() async throws {
        let player = try PlayerPolishFixture.make(in: self).model
        let report = holdLastReport(of: player)
        player.cleanup()

        await player.waitForCleanupCompletion(upTo: .milliseconds(100))
        XCTAssertEqual(report.sent.count, 0, "it went on without the report")

        report.release.finish()
        await player.waitForCleanupCompletion()
        XCTAssertEqual(report.sent.count, 1, "left to finish, not cancelled")
    }

    func testASwitchThatCannotHappenLeavesTheWindowPlaying() throws {
        let noSession = try makeRig(savesSession: false)
        XCTAssertTrue(noSession.store.unlock(noSession.locked.id, pin: Self.pin))
        XCTAssertNil(noSession.store.sessionForSwitch(to: noSession.locked))

        let signedOut = try makeRig(requiresLogin: true)
        XCTAssertTrue(signedOut.store.unlock(signedOut.locked.id, pin: Self.pin))
        XCTAssertNil(signedOut.store.sessionForSwitch(to: signedOut.locked))

        // The switch goes on, to fail with its usual message.
        let noServer = try makeRig(knowsServer: false)
        XCTAssertTrue(noServer.store.unlock(noServer.locked.id, pin: Self.pin))
        XCTAssertEqual(noServer.store.sessionForSwitch(to: noServer.locked)?.endsWindow, false)

        let stillLocked = try makeRig()
        XCTAssertNil(stillLocked.store.sessionForSwitch(to: stillLocked.locked))
    }

    func testTheSameProfileOrOneWithoutAPINKeepsTheWindow() throws {
        let same = try makeRig(activeID: "locked")
        XCTAssertTrue(same.store.unlock(same.locked.id, pin: Self.pin))
        XCTAssertEqual(same.store.sessionForSwitch(to: same.locked)?.endsWindow, false)

        let plain = try makeRig(activeID: "locked")
        XCTAssertEqual(plain.store.sessionForSwitch(to: plain.plain)?.endsWindow, false)
    }

    // MARK: Fixture

    private static let pin = "4821"
    private var defaults: SharedDefaults?

    @MainActor
    private final class Counter { var count = 0 }

    private struct Rig {
        let store: TVSavedAccountStore
        let plain: TVSavedAccount
        let locked: TVSavedAccount
    }

    /// Holds the write `cleanup()` waits for first until `release` finishes.
    /// `sent` counts it only if nothing cancelled it meanwhile.
    private func holdLastReport(of player: PlayerViewModel) -> (sent: Counter, release: AsyncStream<Void>.Continuation) {
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        let sent = Counter()
        player.naturalEndProgressTask = Task { @MainActor in
            for await _ in held {}
            if !Task.isCancelled { sent.count += 1 }
        }
        return (sent, release)
    }

    private func makeModel(profile: String?) -> AppRootModel {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { profile }
        return model
    }

    /// Two saved profiles on one server: "plain", and "locked" with a PIN.
    private func makeRig(activeID: String = "plain", savesSession: Bool = true, requiresLogin: Bool = false,
                         knowsServer: Bool = true) throws -> Rig {
        let suiteName = "return-and-handoff-tests.shared.\(UUID().uuidString)"
        let standardName = "return-and-handoff-tests.standard.\(UUID().uuidString)"
        let service = "return-and-handoff-tests.\(UUID().uuidString)"
        let shared = SharedDefaults(suite: try XCTUnwrap(UserDefaults(suiteName: suiteName)),
                                    standard: try XCTUnwrap(UserDefaults(suiteName: standardName)))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service] as CFDictionary)
        }
        let plain = TVSavedAccount(id: "plain", serverID: "server", userID: "1", username: "viewer",
                                   profile: nil, requiresLogin: false, pinEnabled: false)
        let locked = TVSavedAccount(id: "locked", serverID: "server", userID: "2", username: "viewer",
                                    profile: nil, requiresLogin: requiresLogin, pinEnabled: true)
        shared.set(try JSONEncoder().encode([plain, locked]), forKey: SharedStorage.savedAccountsKey)
        shared.set(try JSONEncoder().encode([plain.id: Date(), locked.id: Date()]),
                   forKey: "vivid.accountModificationDates.v1")
        shared.set(activeID, forKey: SharedStorage.activeSavedAccountKey)

        let keychain = SharedKeychain(service: service, accessGroup: nil, usesUserIndependentKeychain: false,
                                      allowsAppLocalFallback: false)
        let salt = "salt"
        let digest = SHA256.hash(data: Data((salt + Self.pin).utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(keychain.set(#"{"salt":"\#(salt)","digest":"\#(digest)","failures":0}"#,
                                   for: SharedStorage.savedProfilePINAccount(for: locked.id)))
        if savesSession {
            for account in [plain, locked] {
                let session = TVSavedAccountSession(accessToken: "access", refreshToken: "refresh",
                                                    profile: nil, profileToken: nil)
                let json = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
                XCTAssertTrue(keychain.set(json, for: "vivid.account.\(account.id).session.v1"))
            }
        }

        var collaborators = TVSavedAccountStore.Collaborators.live
        collaborators.resetLaunchBehavior = {}
        collaborators.synchronize = {}
        collaborators.savedProfilesDidChange = {}
        collaborators.serverEntry = { id in
            knowsServer ? ServerEntry(id: id, url: "https://server.invalid", fetchedName: nil, lastUsedAt: Date()) : nil
        }
        collaborators.endPictureInPicture = {}
        defaults = shared
        return Rig(store: TVSavedAccountStore(defaults: shared, keychain: keychain, collaborators: collaborators),
                   plain: plain, locked: locked)
    }
}
#endif
