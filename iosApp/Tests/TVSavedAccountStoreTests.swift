import Security
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// `TVSavedAccountStore` keeps the saved profiles, their sessions and PINs,
/// decides when to ask who's watching, and applies what iCloud sync brings.
///
/// Every test builds its own store over its own defaults suites and Keychain
/// service, with a stand-in for each shared service the tested rules call,
/// so no test can reach the real saved profiles, the live session or iCloud.
/// Restoring the saved session at launch, signing in, switching, capturing
/// the live session, the Silo viewing profile's target and committing its
/// choice, saving the profile order, signing out and deleting call the
/// shared services directly and are not covered here.
@MainActor
final class TVSavedAccountStoreTests: XCTestCase {
    // MARK: Loading and saving

    func testANewStoreLoadsTheSavedProfilesActiveProfileAndChangeDates() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        try seed([first, second], activeID: second.id, in: rig)

        let store = makeStore(rig)
        XCTAssertEqual(store.accounts, [first, second])
        XCTAssertEqual(store.activeID, second.id)
        XCTAssertEqual(store.activeAccount, second)

        // A change is saved with a new date. The other profile keeps its own.
        XCTAssertTrue(store.renameServer(for: first.id, to: "Lounge"))
        await waitForSynchronize(1, rig)

        let reloaded = makeStore(rig)
        XCTAssertEqual(reloaded.accounts.map(\.id), [first.id, second.id])
        XCTAssertEqual(reloaded.accounts.first?.serverName, "Lounge")
        XCTAssertEqual(reloaded.activeID, second.id)
        let dates = try savedChangeDates(rig)
        XCTAssertEqual(dates[second.id], Self.seededAt)
        XCTAssertGreaterThan(try XCTUnwrap(dates[first.id]), Self.seededAt)
        // The reloaded store gives iCloud sync the same dates.
        rig.fakes.servers[server] = Self.entry(server)
        let snapshot = reloaded.cloudSnapshot()
        XCTAssertEqual(snapshot[Self.identity(second)]?.updatedAt, Self.seededAt)
        XCTAssertEqual(snapshot[Self.identity(first)]?.updatedAt, dates[first.id])
    }

    func testProfilesSavedBeforeChangeDatesExistedAreDatedAtLaunch() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let dated = account("dated", serverID: server, userID: "1")
        let undated = account("undated", serverID: server, userID: "2")
        try seed([dated, undated], changeDates: [dated.id: Self.seededAt], in: rig)
        let before = Date()

        _ = makeStore(rig)

        let dates = try savedChangeDates(rig)
        XCTAssertEqual(dates[dated.id], Self.seededAt, "a date already kept must not move")
        let stamped = try XCTUnwrap(dates[undated.id], "the undated profile was not saved with a date")
        XCTAssertGreaterThanOrEqual(stamped, before.addingTimeInterval(-1))
        XCTAssertLessThanOrEqual(stamped, Date().addingTimeInterval(1))

        // A list from a build that kept no dates at all.
        let older = try makeRig()
        older.defaults.set(try JSONEncoder().encode([dated, undated]), forKey: SharedStorage.savedAccountsKey)
        _ = makeStore(older)
        XCTAssertEqual(Set(try savedChangeDates(older).keys), [dated.id, undated.id])
    }

    /// The App Group can load the saved profiles when the app's own settings
    /// don't load. Launch stops then, so the store must not save anything.
    func testNothingIsSavedWhileTheSettingsCannotBeRead() throws {
        let rig = try makeRig()
        let undated = account("undated", serverID: Self.siloServerID())
        let pending = try JSONEncoder().encode(["vivid.tests.gone": "unreadable:test"])
        rig.defaults.suite.set(try JSONEncoder().encode([undated]), forKey: SharedStorage.savedAccountsKey)
        rig.defaults.suite.set(pending, forKey: PendingCredentialDeletions.defaultsKey)

        let store = TVSavedAccountStore(defaults: rig.defaults, keychain: rig.keychain,
                                        collaborators: rig.fakes.collaborators, settingsAreReadable: false)

        XCTAssertEqual(store.accounts, [undated])
        XCTAssertNil(rig.defaults.data(forKey: Self.changeDatesKey))
        XCTAssertEqual(rig.defaults.data(forKey: PendingCredentialDeletions.defaultsKey), pending)
    }

    func testSessionsAreReadFromTheKeychain() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let signedIn = account("signed-in", serverID: server, userID: "1")
        let signedOut = account("signed-out", serverID: server, userID: "2", requiresLogin: true)
        let noSession = account("no-session", serverID: server, userID: "3")
        let unreadable = account("unreadable", serverID: server, userID: "4")
        try seed([signedIn, signedOut, noSession, unreadable], in: rig)
        try saveSession(Self.session("a"), for: signedIn, in: rig)
        try saveSession(Self.session("b"), for: signedOut, in: rig)
        XCTAssertTrue(rig.keychain.set("not a session", for: Self.sessionAccount(unreadable.id)))
        let store = makeStore(rig)

        XCTAssertEqual(store.savedSession(for: signedIn)?.accessToken, "access-a")
        XCTAssertEqual(store.savedSession(for: signedIn)?.refreshToken, "refresh-a")
        XCTAssertFalse(store.needsLogin(signedIn))
        XCTAssertTrue(store.needsLogin(signedOut), "marked as needing sign-in, whatever the Keychain holds")
        XCTAssertNil(store.savedSession(for: noSession))
        XCTAssertTrue(store.needsLogin(noSession))
        XCTAssertNil(store.savedSession(for: unreadable))
        XCTAssertTrue(store.needsLogin(unreadable))
    }

    // MARK: PINs

    func testAPINIsExactlyFourASCIIDigits() async throws {
        let rig = try makeRig()
        let (store, viewer) = try makeSignedInStore(rig)

        // The last one is four Arabic-Indic digits.
        for rejected in ["", "123", "12345", "12a4", "12 4", "\u{0661}\u{0662}\u{0663}\u{0664}"] {
            store.error = nil
            XCTAssertFalse(store.setPIN(rejected, accountID: viewer.id), "accepted \"\(rejected)\"")
            XCTAssertNotNil(store.error)
        }
        XCTAssertFalse(store.hasPIN(viewer.id))
        XCTAssertNil(rig.keychain.get(Self.pinAccount(viewer.id)))
        await settle()
        XCTAssertEqual(rig.fakes.synchronizeCount, 0, "a refused PIN is not a change to share")

        store.error = nil
        XCTAssertTrue(store.setPIN("4821", accountID: viewer.id))
        XCTAssertNil(store.error)
        XCTAssertTrue(store.hasPIN(viewer.id))
        XCTAssertEqual(store.accounts.first?.pinEnabled, true)
        // Kept as a salted SHA-256 digest, in the Keychain.
        let record = try pinRecord(for: viewer.id, in: rig)
        XCTAssertEqual((record["digest"] as? String)?.count, 64)
        XCTAssertEqual(record["failures"] as? Int, 0)
        await waitForSynchronize(1, rig)
        XCTAssertEqual(makeStore(rig).accounts.first?.pinEnabled, true)
        XCTAssertGreaterThan(try XCTUnwrap(try savedChangeDates(rig)[viewer.id]), Self.seededAt)
    }

    func testOnlyTheSignedInActiveProfileChangesItsPIN() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1")
        let other = account("other", serverID: server, userID: "2")
        try seed([active, other], activeID: active.id, in: rig)
        rig.fakes.isLoggedIn = true
        let store = makeStore(rig)

        XCTAssertFalse(store.setPIN("1234", accountID: other.id), "another profile's PIN")
        store.showsSelector = true
        XCTAssertFalse(store.setPIN("1234", accountID: active.id), "nobody has been chosen while the selector is up")
        store.showsSelector = false
        rig.fakes.isLoggedIn = false
        XCTAssertFalse(store.setPIN("1234", accountID: active.id), "signed out")
        XCTAssertFalse(store.hasPIN(active.id))
        XCTAssertFalse(store.hasPIN(other.id))

        rig.fakes.isLoggedIn = true
        XCTAssertTrue(store.setPIN("1234", accountID: active.id))

        // Removing it follows the same rule.
        rig.fakes.isLoggedIn = false
        XCTAssertFalse(store.removePIN(active.id))
        XCTAssertTrue(store.hasPIN(active.id))
        rig.fakes.isLoggedIn = true
        XCTAssertFalse(store.removePIN(other.id))
        XCTAssertTrue(store.removePIN(active.id))
        XCTAssertFalse(store.hasPIN(active.id))
        XCTAssertEqual(store.accounts.first?.pinEnabled, false)
        XCTAssertNil(rig.keychain.get(Self.pinAccount(active.id)))
        await waitForSynchronize(2, rig)
    }

    func testUnlockTakesOnlyTheRightPIN() throws {
        let rig = try makeRig()
        let (store, viewer) = try makeSignedInStore(rig)
        XCTAssertTrue(store.setPIN("4821", accountID: viewer.id))

        XCTAssertFalse(store.unlock(viewer.id, pin: "0000"))
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.unlock(viewer.id, pin: "48210"), "a longer entry that starts with the PIN")
        XCTAssertFalse(store.unlock(viewer.id, pin: ""))
        XCTAssertTrue(store.unlock(viewer.id, pin: "4821"))
        XCTAssertNil(store.error)
        XCTAssertFalse(store.unlock("no-such-profile", pin: "4821"), "a profile without a PIN has nothing to unlock")
    }

    func testFiveWrongTriesBlockEvenTheRightPIN() throws {
        let rig = try makeRig()
        let (store, viewer) = try makeSignedInStore(rig)
        XCTAssertTrue(store.setPIN("4821", accountID: viewer.id))

        for _ in 0..<4 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        let incorrect = try XCTUnwrap(store.error)
        let counting = try pinRecord(for: viewer.id, in: rig)
        XCTAssertEqual(counting["failures"] as? Int, 4)
        XCTAssertNil(counting["blockedUntil"], "four wrong tries don't block yet")

        XCTAssertFalse(store.unlock(viewer.id, pin: "0000"))
        let blocked = try pinRecord(for: viewer.id, in: rig)
        let until = try XCTUnwrap(blocked["blockedUntil"] as? Double)
        let remaining = until - Date().timeIntervalSinceReferenceDate
        XCTAssertGreaterThan(remaining, 25)
        XCTAssertLessThanOrEqual(remaining, 30)
        XCTAssertEqual(blocked["failures"] as? Int, 0)

        store.error = nil
        XCTAssertFalse(store.unlock(viewer.id, pin: "4821"), "the right PIN during the block")
        XCTAssertNotEqual(try XCTUnwrap(store.error), incorrect, "the block has its own message")
        // A refused try neither counts nor makes the block longer.
        let after = try pinRecord(for: viewer.id, in: rig)
        XCTAssertEqual(after["blockedUntil"] as? Double, until)
        XCTAssertEqual(after["failures"] as? Int, 0)
    }

    func testTheCountStartsAgainAfterTheBlock() throws {
        let rig = try makeRig()
        let (store, viewer) = try makeSignedInStore(rig)
        XCTAssertTrue(store.setPIN("4821", accountID: viewer.id))
        for _ in 0..<5 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        try endBlock(for: viewer.id, in: rig)

        // A count carried over from before the block would block on the first
        // of these.
        for _ in 0..<4 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        XCTAssertTrue(store.unlock(viewer.id, pin: "4821"), "four wrong tries after a block must not block again")
        let cleared = try pinRecord(for: viewer.id, in: rig)
        XCTAssertNil(cleared["blockedUntil"])
        XCTAssertEqual(cleared["failures"] as? Int, 0)

        // The fifth wrong try in a row blocks again.
        for _ in 0..<5 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        XCTAssertFalse(store.unlock(viewer.id, pin: "4821"))
    }

    func testTheRightPINStartsTheCountAgain() throws {
        let rig = try makeRig()
        let (store, viewer) = try makeSignedInStore(rig)
        XCTAssertTrue(store.setPIN("4821", accountID: viewer.id))

        for _ in 0..<4 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        XCTAssertTrue(store.unlock(viewer.id, pin: "4821"))
        for _ in 0..<4 { XCTAssertFalse(store.unlock(viewer.id, pin: "0000")) }
        XCTAssertTrue(store.unlock(viewer.id, pin: "4821"), "eight wrong tries with a right one between them never block")
    }

    func testAPINIsKnownFromTheFlagOrTheKeychain() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let flagged = account("flagged", serverID: server, userID: "1", pinEnabled: true)
        let stored = account("stored", serverID: server, userID: "2")
        let plain = account("plain", serverID: server, userID: "3")
        try seed([flagged, stored, plain], in: rig)
        XCTAssertTrue(rig.keychain.set("{}", for: Self.pinAccount(stored.id)))
        let store = makeStore(rig)

        XCTAssertTrue(store.hasPIN(flagged.id), "the flag arrives from another device before its record")
        XCTAssertTrue(store.hasPIN(stored.id), "a record in the Keychain")
        XCTAssertFalse(store.hasPIN(plain.id))
    }

    // MARK: Choosing a server in Manage Servers

    func testChoosingAServerAsksForThePINOfTheProfileItWouldOpen() async throws {
        for server in [Self.siloServerID(), "emby:\(UUID().uuidString)", "jellyfin:\(UUID().uuidString)"] {
            let rig = try makeRig()
            rig.fakes.isLoggedIn = true
            let current = account("current", serverID: Self.siloServerID(), userID: "7")
            let locked = account("locked", serverID: server, userID: "1", profile: Self.profile("main", isPrimary: true))
            try seed([current, locked], activeID: locked.id, in: rig)
            try saveSession(Self.session("locked"), for: locked, in: rig)
            let setup = makeStore(rig)
            XCTAssertTrue(setup.setPIN("4821", accountID: locked.id))
            await waitForSynchronize(1, rig)
            rig.defaults.set(current.id, forKey: SharedStorage.activeSavedAccountKey)
            let store = makeStore(rig)
            let saved = try XCTUnwrap(store.accounts.last)
            let revision = store.contentRevision

            XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: "main"), .enterPIN(saved))
            // Without a viewing profile to restore, Silo enters the primary one.
            XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: nil), .enterPIN(saved))

            // Cancelling leaves everything as it was.
            XCTAssertEqual(store.activeID, current.id)
            XCTAssertEqual(store.accounts.map(\.id), [current.id, locked.id])
            XCTAssertEqual(store.contentRevision, revision)
            XCTAssertFalse(store.showsSelector)
            // The pad opens it with the right PIN only.
            XCTAssertFalse(store.unlock(saved.id, pin: "0000"))
            XCTAssertEqual(store.activeID, current.id)
            XCTAssertTrue(store.unlock(saved.id, pin: "4821"))
        }
    }

    func testChoosingAServerWithSeveralProfilesFindsTheOneItWouldOpen() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let parent = account("parent", serverID: server, profile: Self.profile("parent", isPrimary: true), pinEnabled: true)
        let child = account("child", serverID: server, profile: Self.profile("child"), siloProfileID: "child")
        let other = account("other", serverID: server, userID: "2", profile: Self.profile("other", isPrimary: true))
        try seed([parent, child, other], in: rig)
        for profile in [parent, child, other] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        let store = makeStore(rig)

        XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: "parent"), .enterPIN(parent))
        XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: nil), .enterPIN(parent))
        XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: "child"), .switchServer)
        XCTAssertEqual(store.serverSwitch(to: server, userID: "2", viewingProfileID: "other"), .switchServer)
        // An unknown user, or a viewing profile with no saved profile.
        XCTAssertEqual(store.serverSwitch(to: server, userID: nil, viewingProfileID: "parent"), .chooseProfile)
        XCTAssertEqual(store.serverSwitch(to: server, userID: "3", viewingProfileID: nil), .chooseProfile)
        XCTAssertEqual(store.serverSwitch(to: server, userID: "1", viewingProfileID: "guest"), .chooseProfile)
    }

    func testChoosingAServerWhoseLockedProfileMustSignInAgainOpensTheSelector() throws {
        let rig = try makeRig()
        let server = "emby:\(UUID().uuidString)"
        let signedOut = account("signed-out", serverID: server, requiresLogin: true, pinEnabled: true)
        try seed([signedOut], in: rig)

        XCTAssertEqual(makeStore(rig).serverSwitch(to: server, userID: "1", viewingProfileID: nil), .chooseProfile)
    }

    /// The last profile used there is a household member with a PIN, beside
    /// a primary profile without one.
    func testChoosingAServerWhoseSessionCannotBeReadOpensTheSelector() throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let server = Self.siloServerID()
        let primary = account("primary", serverID: server, profile: Self.profile("primary", isPrimary: true))
        let member = account("member", serverID: server, profile: Self.profile("member"), pinEnabled: true, siloProfileID: "member")
        try seed([primary, member], in: rig)
        for profile in [primary, member] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        let launch = ProfileLaunchPreferences(defaults: rig.defaults, stateDidChange: {})
        XCTAssertTrue(launch.remember(profileID: "member", requiresPIN: true, accountEpoch: "epoch", for: server))
        let access = TokenStore.accessTokenKey(for: server)
        let epoch = TokenStore.accountEpochKey(for: server)
        let proof = TokenStore.profileTokenKey(for: server)
        for (item, value) in [(access, "access"), (epoch, "epoch"), (proof, "proof")] {
            XCTAssertTrue(rig.keychain.set(value, for: item))
        }
        let store = makeStore(rig)
        func step() -> SavedServerSwitch {
            store.serverSwitch(to: server, userID: "1", keychain: rig.keychain, launch: launch)
        }

        XCTAssertEqual(step(), .enterPIN(member))
        for item in [access, epoch, proof] {
            faults.reads = [item]
            XCTAssertEqual(step(), .chooseProfile, item)
        }
        faults.reads = []
        XCTAssertEqual(step(), .enterPIN(member))

        // One that is simply absent means the primary profile opens.
        for (item, value) in [(epoch, "epoch"), (proof, "proof")] {
            XCTAssertTrue(rig.keychain.delete(item))
            XCTAssertEqual(step(), .switchServer, item)
            XCTAssertTrue(rig.keychain.set(value, for: item))
        }
        XCTAssertTrue(rig.keychain.delete(access))
        XCTAssertEqual(step(), .switchServer)
    }

    func testChoosingAServerWithoutAPINSwitchesAsBefore() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let elsewhere = account("elsewhere", serverID: Self.siloServerID(), pinEnabled: true)
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        try seed([elsewhere, first, second], in: rig)
        let store = makeStore(rig)

        for destination in [server, Self.siloServerID()] {
            XCTAssertEqual(store.serverSwitch(to: destination, userID: nil, viewingProfileID: nil), .switchServer)
            XCTAssertEqual(store.serverSwitch(to: destination), .switchServer)
        }
    }

    func testSwitchingServerMakesTheProfileItOpenedActive() throws {
        let destination = Self.siloServerID()
        let emby = "emby:" + Self.siloServerID()
        let start = account("start", serverID: Self.siloServerID())
        let parent = account("parent", serverID: destination, userID: "2", profile: Self.profile("parent", isPrimary: true))
        let child = account("child", serverID: destination, userID: "2", profile: Self.profile("child"), siloProfileID: "child")
        let native = account("native", serverID: emby, userID: "3")

        func activeAfterSwitch(to server: String, userID: String?, viewing: String?, signedIn: Bool = true) throws -> String? {
            let rig = try makeRig()
            try seed([start, parent, child, native], activeID: start.id, in: rig)
            rig.fakes.activeServerID = server
            rig.fakes.isLoggedIn = signedIn
            if let userID { rig.fakes.liveUserIDs[server] = userID }
            let store = makeStore(rig)
            store.noteServerSwitch(viewingProfileID: viewing)
            XCTAssertEqual(rig.defaults.string(forKey: SharedStorage.activeSavedAccountKey), store.activeID)
            return store.activeID
        }

        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: "2", viewing: "parent"), parent.id)
        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: "2", viewing: "child"), child.id)
        XCTAssertEqual(try activeAfterSwitch(to: emby, userID: "3", viewing: nil), native.id)

        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: "2", viewing: nil), start.id, "still choosing")
        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: "2", viewing: "guest"), start.id, "not saved here")
        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: "9", viewing: "parent"), start.id, "another login")
        XCTAssertEqual(try activeAfterSwitch(to: destination, userID: nil, viewing: "parent"), start.id, "unknown login")
        XCTAssertEqual(try activeAfterSwitch(to: emby, userID: "3", viewing: nil, signedIn: false), start.id)
    }

    // MARK: Launch and background

    func testAColdLaunchAsksWhoIsWatchingOnlyWhenItMatters() throws {
        let server = Self.siloServerID()
        func showsSelector(_ accounts: [TVSavedAccount], storedPINFor pinned: TVSavedAccount? = nil) throws -> Bool {
            let rig = try makeRig()
            try seed(accounts, activeID: accounts.first?.id, in: rig)
            if let pinned { XCTAssertTrue(rig.keychain.set("{}", for: Self.pinAccount(pinned.id))) }
            let store = makeStore(rig)
            store.prepareColdLaunch()
            XCTAssertEqual(rig.fakes.launchBehaviorResets, 1)
            return store.showsSelector
        }
        let plain = account("plain", serverID: server, userID: "1")
        let another = account("another", serverID: server, userID: "2")

        XCTAssertFalse(try showsSelector([]))
        XCTAssertFalse(try showsSelector([plain]), "one plain profile goes straight in")
        XCTAssertTrue(try showsSelector([plain, another]), "several profiles")
        XCTAssertTrue(try showsSelector([account("signed-out", serverID: server, requiresLogin: true)]))
        XCTAssertTrue(try showsSelector([account("flagged", serverID: server, pinEnabled: true)]))
        XCTAssertTrue(try showsSelector([plain], storedPINFor: plain))
    }

    /// iCloud brought it to a new Apple TV, and Vivid was left before anyone
    /// opened it.
    func testAProfileNobodyHasChosenYetIsAskedAboutAtEveryLaunch() throws {
        let rig = try makeRig()
        let plain = account("plain", serverID: Self.siloServerID())
        try seed([plain], activeID: plain.id, in: rig)
        makeStore(rig).restoredIsUnchosen = true
        for _ in 0..<2 {
            let next = makeStore(rig)
            next.prepareColdLaunch()
            XCTAssertTrue(next.showsSelector)
        }
        // With every profile removed there's nobody to ask about.
        try seed([], activeID: nil, in: rig)
        let empty = makeStore(rig)
        empty.prepareColdLaunch()
        XCTAssertFalse(empty.showsSelector)
    }

    func testAColdLaunchForgetsTheLastTimeAway() throws {
        let rig = try makeRig()
        let plain = account("plain", serverID: Self.siloServerID())
        try seed([plain], activeID: plain.id, in: rig)
        rig.defaults.set(String(Date().timeIntervalSince1970 - 60 * 60), forKey: Self.backgroundedAtKey)
        let store = makeStore(rig)
        store.showsSelector = true
        store.showsAnimation = true

        store.prepareColdLaunch()

        XCTAssertFalse(store.showsSelector)
        XCTAssertFalse(store.showsAnimation)
        XCTAssertNil(rig.defaults.string(forKey: Self.backgroundedAtKey))
    }

    func testComingBackAfterFifteenMinutesAsksWhoIsWatching() throws {
        let server = Self.siloServerID()
        let plain = account("plain", serverID: server, userID: "1")
        let another = account("another", serverID: server, userID: "2")
        let pinned = account("pinned", serverID: server, userID: "3", pinEnabled: true)
        func asksAfter(minutes: Double?, _ accounts: [TVSavedAccount], activeID: String?) throws -> Bool {
            let rig = try makeRig()
            try seed(accounts, activeID: activeID, in: rig)
            if let minutes {
                rig.defaults.set(String(Date().timeIntervalSince1970 - minutes * 60), forKey: Self.backgroundedAtKey)
            }
            let store = makeStore(rig)
            store.enteredForeground()
            XCTAssertNil(rig.defaults.string(forKey: Self.backgroundedAtKey), "the time away is used once")
            XCTAssertEqual(store.showsAnimation, store.showsSelector)
            return store.showsSelector
        }

        // Exactly 15 minutes away asks again; just under doesn't.
        XCTAssertTrue(try asksAfter(minutes: 15, [plain, another], activeID: plain.id))
        XCTAssertFalse(try asksAfter(minutes: 14.5, [plain, another], activeID: plain.id))
        XCTAssertFalse(try asksAfter(minutes: nil, [plain, another], activeID: plain.id), "never left")
        XCTAssertFalse(try asksAfter(minutes: 16, [plain], activeID: plain.id), "one plain profile")
        XCTAssertTrue(try asksAfter(minutes: 16, [pinned], activeID: pinned.id), "the active profile has a PIN")
        XCTAssertFalse(try asksAfter(minutes: 16, [pinned], activeID: nil), "nobody is active to lock")
    }

    func testAlwaysAskingAsksOnEveryReturnWithSeveralProfiles() throws {
        let server = Self.siloServerID()
        let plain = account("plain", serverID: server, userID: "1")
        let another = account("another", serverID: server, userID: "2")
        let pinned = account("pinned", serverID: server, userID: "3", pinEnabled: true)
        func store(_ accounts: [TVSavedAccount]) throws -> TVSavedAccountStore {
            let rig = try makeRig()
            try seed(accounts, activeID: accounts.first?.id, in: rig)
            XCTAssertFalse(makeStore(rig).alwaysAsks, "off until turned on")
            makeStore(rig).alwaysAsks = true
            return makeStore(rig)
        }

        let several = try store([plain, another])
        XCTAssertTrue(several.alwaysAsks, "kept for the next launch")
        several.enteredForeground()
        XCTAssertFalse(several.showsSelector, "never left, as after Control Centre")
        several.enteredBackground()
        XCTAssertTrue(several.linksWait, "a link that arrives on the way back")
        several.enteredForeground()
        XCTAssertTrue(several.showsSelector)
        XCTAssertTrue(several.showsAnimation)

        // Leaving Who's watching itself, say for a password.
        several.showsAnimation = false
        several.enteredBackground()
        several.enteredForeground()
        XCTAssertTrue(several.showsSelector)
        XCTAssertFalse(several.showsAnimation, "the page that's open stays as it is")

        several.showsSelector = false
        several.alwaysAsks = false
        several.enteredBackground()
        several.enteredForeground()
        XCTAssertFalse(several.showsSelector, "as before once it's off")

        for only in [plain, pinned] {
            let alone = try store([only])
            alone.enteredBackground()
            alone.enteredForeground()
            XCTAssertFalse(alone.showsSelector, "nobody else to choose, so the 15 minutes stand")
        }
    }

    func testAlwaysAskingAsksAgainWhenVividWasLeftDuringASwitch() throws {
        func away(_ store: TVSavedAccountStore) {
            store.enteredBackground()
            store.enteredForeground()
        }
        for fromSelector in [false, true] {
            let store = try makeAlwaysAskingStore()
            store.showsSelector = fromSelector
            store.beginSwitch()
            store.closeSelectorAfterSwitch()
            XCTAssertFalse(store.showsSelector, "nobody left, so the choice stands")

            let left = try makeAlwaysAskingStore()
            left.showsSelector = fromSelector
            left.beginSwitch()
            away(left)
            left.closeSelectorAfterSwitch()
            XCTAssertTrue(left.showsSelector)
            left.closeSelectorAfterSwitch()
            XCTAssertFalse(left.showsSelector, "the next choice closes it")

            // The one before is saved first, which can take a moment.
            let early = try makeAlwaysAskingStore()
            early.showsSelector = fromSelector
            early.noteChoice()
            away(early)
            early.beginSwitch()
            early.closeSelectorAfterSwitch()
            XCTAssertTrue(early.showsSelector)
            early.noteChoice()
            early.beginSwitch()
            early.closeSelectorAfterSwitch()
            XCTAssertFalse(early.showsSelector, "and it's used once")
        }
    }

    func testAlwaysAskingLeavesASignInPageOpen() throws {
        let rig = try makeRig()
        let store = try makeAlwaysAskingStore(rig)
        let page = UUID(), another = UUID()
        store.setSignInPage(page, isOpen: true)
        store.setSignInPage(another, isOpen: true)
        store.setSignInPage(another, isOpen: false)
        store.enteredBackground()
        XCTAssertFalse(store.linksWait)
        store.enteredForeground()
        XCTAssertFalse(store.showsSelector)

        rig.defaults.set(String(Date().timeIntervalSince1970 - 16 * 60), forKey: Self.backgroundedAtKey)
        store.enteredForeground()
        XCTAssertTrue(store.showsSelector, "the 15 minutes still stand")

        store.showsSelector = false
        store.setSignInPage(page, isOpen: false)
        store.enteredBackground()
        store.enteredForeground()
        XCTAssertTrue(store.showsSelector, "the page has gone")
    }

    private func makeAlwaysAskingStore(_ rig: Rig? = nil) throws -> TVSavedAccountStore {
        let rig = try rig ?? makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        try seed([first, account("second", serverID: server, userID: "2")], activeID: first.id, in: rig)
        let store = makeStore(rig)
        store.alwaysAsks = true
        return store
    }

    func testLeavingNotesTheTimeForTheNextReturn() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        try seed([first, account("second", serverID: server, userID: "2")], activeID: first.id, in: rig)
        let store = makeStore(rig)

        store.enteredBackground()

        let noted = try XCTUnwrap(Double(try XCTUnwrap(rig.defaults.string(forKey: Self.backgroundedAtKey))))
        XCTAssertEqual(noted, Date().timeIntervalSince1970, accuracy: 5)
        store.enteredForeground()
        XCTAssertFalse(store.showsSelector, "back straight away")
    }

    func testAnExpiredSessionMarksTheActiveProfileForSignIn() throws {
        let rig = try makeRig()
        let active = account("active", serverID: Self.siloServerID(), userID: "1")
        let other = account("other", serverID: Self.siloServerID(), userID: "2")
        try seed([active, other], activeID: active.id, in: rig)
        try saveSession(Self.session("active"), for: active, in: rig)
        let store = makeStore(rig)

        // Another server's session expiring says nothing about this profile.
        store.sessionExpired(serverID: other.serverID)
        XCTAssertEqual(store.accounts.map(\.requiresLogin), [false, false])
        XCTAssertTrue(store.showsSelector)

        store.showsSelector = false
        store.sessionExpired(serverID: active.serverID)

        XCTAssertEqual(store.accounts.map(\.requiresLogin), [true, false])
        XCTAssertTrue(store.needsLogin(try XCTUnwrap(store.activeAccount)))
        XCTAssertTrue(store.showsSelector)
        XCTAssertEqual(store.activeID, active.id, "kept, so sync doesn't pick another profile by itself")
        XCTAssertEqual(makeStore(rig).accounts.map(\.requiresLogin), [true, false])
        // Not a change to share: other devices' sessions may be fine.
        XCTAssertEqual(try savedChangeDates(rig)[active.id], Self.seededAt)

        let empty = makeStore(try makeRig())
        empty.sessionExpired(serverID: active.serverID)
        XCTAssertFalse(empty.showsSelector, "no saved profiles to choose from")
    }

    // MARK: Silo household members

    func testBeginningAProfileChoiceHoldsTheSessionWithNoActiveProfile() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let saved = account("saved", serverID: server)
        try seed([saved], activeID: saved.id, in: rig)
        let store = makeStore(rig)

        store.beginProfileChoice()
        XCTAssertNil(store.pendingProfileChoice, "no server to choose a profile on")
        XCTAssertEqual(store.activeID, saved.id)

        rig.fakes.activeServerID = server
        store.beginProfileChoice()
        XCTAssertEqual(store.pendingProfileChoice, PendingSiloProfileChoice(serverID: server))
        XCTAssertNil(store.activeID)
        XCTAssertNil(rig.defaults.string(forKey: SharedStorage.activeSavedAccountKey))

        // A second sign-in can't take over a choice that's under way.
        rig.fakes.activeServerID = Self.siloServerID()
        store.beginProfileChoice()
        XCTAssertEqual(store.pendingProfileChoice?.serverID, server)
    }

    func testTheChosenProfileBindsOnlyAnotherHouseholdMember() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let store = makeStore(rig)
        let member = Self.profile("member")
        let primary = Self.profile("primary", isPrimary: true)

        store.noteChosenProfile(member, profileCount: 3)
        XCTAssertNil(store.pendingProfileChoice, "nothing is pending, so nothing is noted")

        rig.fakes.activeServerID = server
        store.beginProfileChoice()
        store.noteChosenProfile(member, profileCount: 3)
        XCTAssertEqual(store.pendingProfileChoice,
                       PendingSiloProfileChoice(serverID: server, profile: member, binding: member.id))
        store.noteChosenProfile(primary, profileCount: 3)
        XCTAssertEqual(store.pendingProfileChoice, PendingSiloProfileChoice(serverID: server, profile: primary, binding: nil))
        store.noteChosenProfile(member, profileCount: 1)
        XCTAssertEqual(store.pendingProfileChoice, PendingSiloProfileChoice(serverID: server, profile: member, binding: nil),
                       "an account's only profile keeps the original saved profile")
    }

    func testAbandoningAProfileChoiceGoesBackToTheSelector() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        try seed([account("saved", serverID: server)], in: rig)
        rig.fakes.activeServerID = server
        let store = makeStore(rig)

        XCTAssertFalse(store.abandonProfileChoice(), "nothing to abandon")
        XCTAssertFalse(store.showsSelector)

        store.beginProfileChoice()
        XCTAssertTrue(store.abandonProfileChoice())
        XCTAssertNil(store.pendingProfileChoice)
        XCTAssertTrue(store.showsSelector)

        // With no saved profiles there is no selector to show.
        let emptyRig = try makeRig()
        emptyRig.fakes.activeServerID = server
        let empty = makeStore(emptyRig)
        empty.beginProfileChoice()
        XCTAssertTrue(empty.abandonProfileChoice())
        XCTAssertFalse(empty.showsSelector)
    }

    func testAHouseholdMemberIsFoundByItsBindingOrItsOriginalSavedProfile() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let embyServer = "emby:" + UUID().uuidString
        let primary = Self.profile("primary", isPrimary: true)
        let bound = Self.profile("bound")
        let held = Self.profile("held")
        let unsaved = Self.profile("unsaved")
        try seed([
            account("original", serverID: server, userID: "7", profile: primary),
            account("member", serverID: server, userID: "7", profile: bound, siloProfileID: bound.id),
            // Saved before members had their own saved profiles.
            account("older", serverID: server, userID: "8", profile: held),
            account("emby", serverID: embyServer, userID: "9"),
        ], in: rig)
        let store = makeStore(rig)
        func has(_ profile: UserProfile, user: String = "7", on serverID: String? = nil, of count: Int = 3) -> Bool {
            store.hasSavedProfile(profile, serverID: serverID ?? server, userID: user, profileCount: count)
        }

        XCTAssertTrue(has(primary))
        XCTAssertTrue(has(bound))
        XCTAssertFalse(has(unsaved))
        XCTAssertTrue(has(unsaved, of: 1), "an account's only profile is its original saved profile")
        XCTAssertTrue(has(held, user: "8"), "an original saved profile already holds this member")
        XCTAssertFalse(has(bound, user: "8"), "another login's member")
        XCTAssertFalse(has(bound, on: Self.siloServerID()), "another server")
        XCTAssertTrue(has(unsaved, user: "9", on: embyServer), "Emby and Jellyfin have one saved profile per login")
    }

    func testAddingAHouseholdMemberSavesItsOwnProfileAndSession() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let primary = Self.profile("primary", isPrimary: true)
        let owner = account("owner", serverID: server, userID: "7", profile: primary)
        try seed([owner], activeID: owner.id, in: rig)
        try saveSession(Self.session("owner"), for: owner, in: rig)
        let store = makeStore(rig)
        let member = Self.profile("member")
        XCTAssertFalse(store.hasSavedProfile(member, serverID: server, userID: "7", profileCount: 2))

        XCTAssertTrue(store.addHouseholdProfile(member, profileCount: 2, session: Self.session("member"), alongside: owner))

        XCTAssertEqual(store.accounts.count, 2)
        let added = try XCTUnwrap(store.accounts.last)
        XCTAssertNotEqual(added.id, owner.id)
        XCTAssertEqual(added.serverID, server)
        XCTAssertEqual(added.userID, "7")
        XCTAssertEqual(added.username, owner.username)
        XCTAssertEqual(added.profile, member)
        XCTAssertEqual(added.siloProfileID, member.id)
        XCTAssertFalse(added.requiresLogin)
        XCTAssertEqual(store.savedSession(for: added)?.accessToken, "access-member")
        XCTAssertEqual(store.savedSession(for: owner)?.accessToken, "access-owner")
        XCTAssertEqual(store.activeID, owner.id, "the live session and the active profile stay")
        XCTAssertEqual(rig.fakes.explicitAuthentications, [added])
        XCTAssertTrue(store.hasSavedProfile(member, serverID: server, userID: "7", profileCount: 2))
        await waitForSynchronize(1, rig)
        // The list in defaults never holds a session.
        let list = try XCTUnwrap(rig.defaults.data(forKey: SharedStorage.savedAccountsKey))
        XCTAssertFalse(String(decoding: list, as: UTF8.self).contains("access-member"))
        XCTAssertNotNil(rig.keychain.get(Self.sessionAccount(added.id)))
        XCTAssertEqual(makeStore(rig).accounts, [owner, added])

        // The same member again, and the primary profile the login already
        // has a saved profile for, are refused.
        XCTAssertFalse(store.addHouseholdProfile(member, profileCount: 2, session: Self.session("again"), alongside: owner))
        XCTAssertFalse(store.addHouseholdProfile(primary, profileCount: 2, session: Self.session("again"), alongside: owner))
        XCTAssertEqual(store.accounts.count, 2)
        XCTAssertEqual(store.savedSession(for: added)?.accessToken, "access-member")
        XCTAssertEqual(rig.fakes.explicitAuthentications.count, 1)
        await settle()
        XCTAssertEqual(rig.fakes.synchronizeCount, 1)
    }

    func testAHouseholdMemberIsRefusedAtEightSavedProfiles() async throws {
        XCTAssertEqual(TVSavedAccountStore.maximumAccounts, 8)
        let rig = try makeRig()
        let server = Self.siloServerID()
        let saved = (0..<TVSavedAccountStore.maximumAccounts).map { account("p\($0)", serverID: server, userID: "\($0)") }
        try seed(saved, in: rig)
        let store = makeStore(rig)
        XCTAssertFalse(store.canAddAccount)

        XCTAssertFalse(store.addHouseholdProfile(Self.profile("member"), profileCount: 2,
                                                 session: Self.session("member"), alongside: saved[0]))

        XCTAssertEqual(store.accounts, saved)
        XCTAssertTrue(rig.fakes.explicitAuthentications.isEmpty)
        await settle()
        XCTAssertEqual(rig.fakes.synchronizeCount, 0)
    }

    // MARK: Server names, addresses and order

    func testRenamingAServerIsPerProfileAndShared() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let named = account("named", serverID: server, userID: "1")
        let other = account("other", serverID: server, userID: "2")
        try seed([named, other], in: rig)
        let store = makeStore(rig)
        func serverName(_ account: TVSavedAccount) -> String? {
            store.accounts.first { $0.id == account.id }?.serverName
        }

        XCTAssertFalse(store.renameServer(for: "no-such-profile", to: "Lounge"))
        XCTAssertTrue(store.renameServer(for: named.id, to: "  Lounge \n"))
        XCTAssertEqual(serverName(named), "Lounge")
        XCTAssertNil(serverName(other), "each profile names the server for itself")
        await waitForSynchronize(1, rig)

        // The same name again changes nothing, so there is nothing to share.
        XCTAssertTrue(store.renameServer(for: named.id, to: "Lounge"))
        await settle()
        XCTAssertEqual(rig.fakes.synchronizeCount, 1)

        // A blank name shows the server's own label again.
        XCTAssertTrue(store.renameServer(for: named.id, to: "   "))
        XCTAssertNil(serverName(named))
        await waitForSynchronize(2, rig)
        XCTAssertEqual(makeStore(rig).accounts, [named, other])
    }

    func testChangedServerAddressesMarkEveryProfileOnThatServer() async throws {
        let rig = try makeRig()
        let changed = Self.siloServerID()
        let first = account("first", serverID: changed, userID: "1")
        let second = account("second", serverID: changed, userID: "2")
        let elsewhere = account("elsewhere", serverID: Self.siloServerID(), userID: "3")
        try seed([first, second, elsewhere], in: rig)
        let store = makeStore(rig)

        store.serverAddressesChanged(serverID: changed)

        await waitForSynchronize(1, rig)
        let dates = try savedChangeDates(rig)
        let marked = try XCTUnwrap(dates[first.id])
        XCTAssertGreaterThan(marked, Self.seededAt)
        XCTAssertEqual(dates[second.id], marked, "one change, one date")
        XCTAssertEqual(dates[elsewhere.id], Self.seededAt)

        // A server no saved profile uses has nothing to share.
        store.serverAddressesChanged(serverID: Self.siloServerID())
        await settle()
        XCTAssertEqual(rig.fakes.synchronizeCount, 1)
    }

    func testOnlyFirstEmptyCloudImportNotifiesSavedProfiles() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        _ = await store.applyCloudVault(Self.vault([]))
        XCTAssertEqual(rig.fakes.savedProfileChangeNotices, 1)
        _ = await store.applyCloudVault(Self.vault([]))
        XCTAssertEqual(rig.fakes.savedProfileChangeNotices, 1)
    }

    func testAnOrderFromICloudSortsTheSavedProfiles() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        let third = account("third", serverID: server, userID: "3")
        try seed([first, second, third], in: rig)
        let store = makeStore(rig)

        // Profiles the order doesn't name keep their place after it, and
        // names it has that aren't saved here are skipped.
        store.applyCloudOrder(legacy: ["not-saved-here", Self.identity(third), Self.identity(first)], full: nil)

        XCTAssertEqual(rig.fakes.savedProfileChangeNotices, 1)
        XCTAssertEqual(store.accounts, [third, first, second])
        XCTAssertEqual(makeStore(rig).accounts, [third, first, second])
    }

    func testAnOlderBuildsOrderMovesOnlyTheOriginalProfiles() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        let member = account("member", serverID: server, userID: "1", profile: Self.profile("member"),
                             siloProfileID: "member")
        try seed([second, first, member], in: rig)
        let store = makeStore(rig)

        // The full order places everyone. The older order, which a build that
        // doesn't know about members may have changed since, then orders the
        // original profiles within the places they hold.
        store.applyCloudOrder(legacy: [Self.identity(first), Self.identity(second)],
                              full: [Self.identity(second), Self.identity(member), Self.identity(first)])

        XCTAssertEqual(store.accounts, [first, member, second])
        XCTAssertEqual(makeStore(rig).accounts, [first, member, second])
    }

    // MARK: iCloud: what this device sends

    func testTheSnapshotCarriesAProfileWithItsSessionServerAndPIN() throws {
        let rig = try makeRig()
        let known = Self.siloServerID()
        let missing = Self.siloServerID()
        let kept = account("kept", serverID: known, userID: "1")
        let orphan = account("orphan", serverID: missing, userID: "2")
        try seed([kept, orphan], in: rig)
        try saveSession(Self.session("kept"), for: kept, in: rig)
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(kept.id)))
        rig.fakes.servers[known] = Self.entry(known)
        let store = makeStore(rig)

        let snapshot = store.cloudSnapshot()

        XCTAssertEqual(Set(snapshot.keys), [Self.identity(kept)], "a profile without its saved server is left out")
        let envelope = try XCTUnwrap(snapshot[Self.identity(kept)])
        XCTAssertEqual(envelope.account, kept)
        XCTAssertEqual(envelope.session?.accessToken, "access-kept")
        XCTAssertEqual(envelope.server, Self.entry(known))
        XCTAssertEqual(envelope.pinRecord, "pin-record")
        XCTAssertEqual(envelope.updatedAt, Self.seededAt)
        #if os(tvOS)
        XCTAssertEqual(Set(rig.fakes.restoreRequests), [known, missing])
        #else
        XCTAssertTrue(rig.fakes.restoreRequests.isEmpty, "only Apple TV puts a missing server back")
        #endif
    }

    #if os(tvOS)
    func testTheSnapshotPutsAMissingServerBackFirst() throws {
        let rig = try makeRig()
        let missing = Self.siloServerID()
        let profile = account("viewer", serverID: missing)
        try seed([profile], in: rig)
        rig.fakes.restorableServers[missing] = Self.entry(missing)

        let snapshot = makeStore(rig).cloudSnapshot()

        XCTAssertEqual(snapshot[Self.identity(profile)]?.server, Self.entry(missing))
    }
    #endif

    func testTheSnapshotKeepsTheNewerOfTwoProfilesWithOneIdentity() throws {
        for newerFirst in [true, false] {
            let rig = try makeRig()
            let server = Self.siloServerID()
            let older = account("older", serverID: server, userID: "7")
            let newer = account("newer", serverID: server, userID: "7")
            try seed(newerFirst ? [newer, older] : [older, newer],
                     changeDates: [older.id: Self.seededAt, newer.id: Self.later], in: rig)
            rig.fakes.servers[server] = Self.entry(server)

            let snapshot = makeStore(rig).cloudSnapshot()

            XCTAssertEqual(snapshot.count, 1)
            XCTAssertEqual(snapshot[Self.identity(older)]?.account.id, newer.id, "newer first: \(newerFirst)")
            XCTAssertEqual(snapshot[Self.identity(older)]?.updatedAt, Self.later)
        }
    }

    // MARK: iCloud: applying a vault

    func testANewProfileFromICloudIsSavedWithItsSessionPINAndServer() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let remote = account("remote", serverID: Self.siloServerID(), userID: "9", pinEnabled: true)
        let vault = Self.vault([Self.envelope(remote, session: Self.session("remote"), changedAt: Self.later,
                                              pinRecord: "pin-record")])
        let revision = store.contentRevision

        let result = await store.applyCloudVault(vault)

        XCTAssertEqual(store.accounts, [remote])
        XCTAssertEqual(store.savedSession(for: remote)?.accessToken, "access-remote")
        XCTAssertEqual(rig.keychain.get(Self.pinAccount(remote.id)), "pin-record")
        XCTAssertEqual(rig.fakes.servers[remote.serverID], Self.entry(remote.serverID))
        XCTAssertEqual(store.activeID, remote.id, "the only signed-in profile becomes the active one")
        XCTAssertNotEqual(store.contentRevision, revision, "a new active profile rebuilds the screens")
        XCTAssertFalse(result.activeAccountDeleted)
        XCTAssertFalse(result.activeSessionInvalidated)
        XCTAssertTrue(result.orphanedServerIDs.isEmpty)
        XCTAssertEqual(rig.fakes.signOutCount, 0)
        XCTAssertEqual(try savedChangeDates(rig), [remote.id: Self.later], "iCloud's change date is kept")
        let reloaded = makeStore(rig)
        XCTAssertEqual(reloaded.accounts, [remote])
        XCTAssertEqual(reloaded.activeID, remote.id)
    }

    func testANewerCopyFromICloudReplacesTheLocalOneAndKeepsItsID() async throws {
        let rig = try makeRig()
        let local = account("local", serverID: Self.siloServerID(), userID: "9", isAdmin: true)
        try seed([local], activeID: local.id, in: rig)
        try saveSession(Self.session("old"), for: local, in: rig)
        XCTAssertTrue(rig.keychain.set("old-pin", for: Self.pinAccount(local.id)))
        let store = makeStore(rig)
        let remote = copyFromAnotherDevice(of: local, username: "renamed", serverName: "Lounge")
        let revision = store.contentRevision

        let result = await store.applyCloudVault(
            Self.vault([Self.envelope(remote, session: Self.session("new"), changedAt: Self.later)]))

        XCTAssertEqual(store.accounts.count, 1)
        let merged = try XCTUnwrap(store.accounts.first)
        XCTAssertEqual(merged.id, local.id)
        XCTAssertEqual(merged.username, "renamed")
        XCTAssertEqual(merged.serverName, "Lounge")
        XCTAssertEqual(merged.isAdmin, true, "a copy that doesn't know the role keeps ours")
        XCTAssertEqual(store.savedSession(for: local)?.accessToken, "access-new")
        XCTAssertNil(rig.keychain.get(Self.pinAccount(local.id)), "the PIN follows iCloud's copy, which has none")
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(remote.id)), "nothing is kept under the other device's ID")
        XCTAssertEqual(store.activeID, local.id)
        XCTAssertEqual(store.contentRevision, revision, "new details alone must not rebuild the open screens")
        XCTAssertFalse(result.activeSessionInvalidated)
        XCTAssertEqual(rig.fakes.signOutCount, 0)
        XCTAssertEqual(try savedChangeDates(rig), [local.id: Self.later])
    }

    func testAnOlderOrEqualCopyFromICloudIsIgnored() async throws {
        let rig = try makeRig()
        let local = account("local", serverID: Self.siloServerID(), userID: "9")
        try seed([local], activeID: local.id, changeDates: [local.id: Self.later], in: rig)
        try saveSession(Self.session("local"), for: local, in: rig)
        let store = makeStore(rig)
        let remote = copyFromAnotherDevice(of: local, username: "stale", requiresLogin: true)

        for stale in [Self.seededAt, Self.later] {
            let result = await store.applyCloudVault(
                Self.vault([Self.envelope(remote, session: Self.session("stale"), changedAt: stale, pinRecord: "stale-pin")]))

            XCTAssertEqual(store.accounts, [local])
            XCTAssertEqual(store.savedSession(for: local)?.accessToken, "access-local")
            XCTAssertNil(rig.keychain.get(Self.pinAccount(local.id)))
            XCTAssertFalse(result.activeSessionInvalidated)
        }

        XCTAssertEqual(rig.fakes.signOutCount, 0)
        XCTAssertEqual(rig.fakes.adoptedAddresses.map(\.id), [local.serverID, local.serverID],
                       "only its server's address list is offered")
        XCTAssertTrue(rig.fakes.servers.isEmpty, "the stale copy's server is not saved over ours")
        XCTAssertEqual(try savedChangeDates(rig), [local.id: Self.later])
    }

    // MARK: Two devices sharing one saved profile

    func testARoutineCaptureOfAnUnchangedProfileKeepsItsDateAndStillMakesItActive() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        try seed([first, second], activeID: first.id, in: rig)
        for profile in [first, second] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        let store = makeStore(rig)

        XCTAssertTrue(store.saveCapture(second, session: Self.session("second"), isSignIn: false))
        XCTAssertEqual(try savedChangeDates(rig), [first.id: Self.seededAt, second.id: Self.seededAt])
        XCTAssertEqual(makeStore(rig).activeID, second.id, "the active profile is saved even when nothing else changed")

        // A renewed session, new details, a new sign-in and a first capture are changes.
        XCTAssertTrue(store.saveCapture(second, session: Self.session("renewed"), isSignIn: false))
        let renewed = try XCTUnwrap(try savedChangeDates(rig)[second.id])
        XCTAssertGreaterThan(renewed, Self.seededAt)
        XCTAssertEqual(store.savedSession(for: second)?.accessToken, "access-renewed")
        var detailed = first
        detailed.isAdmin = true
        XCTAssertTrue(store.saveCapture(detailed, session: Self.session("first"), isSignIn: false))
        let changed = try XCTUnwrap(try savedChangeDates(rig)[first.id])
        XCTAssertGreaterThan(changed, Self.seededAt)
        XCTAssertTrue(store.saveCapture(detailed, session: Self.session("first"), isSignIn: true))
        XCTAssertGreaterThan(try XCTUnwrap(try savedChangeDates(rig)[first.id]), changed)
        let added = account("added", serverID: server, userID: "3")
        XCTAssertTrue(store.saveCapture(added, session: Self.session("added"), isSignIn: false))
        XCTAssertEqual(store.accounts.last, added)
        XCTAssertNotNil(try savedChangeDates(rig)[added.id])
    }

    func testAPINSetOnAnotherDeviceSurvivesACaptureHere() async throws {
        for token in ["shared", "renewed"] {
            let (phone, tv) = try makeTwoDevices()
            var vault = VividCloudAccountVault()
            XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
            try await sync(phone, &vault)

            // The TV captures its live session before it has seen the PIN.
            try capture(tv, session: Self.session(token))
            try await sync(tv, &vault)
            try await sync(phone, &vault)
            try await sync(tv, &vault)

            for device in [phone, tv] {
                XCTAssertTrue(device.store.hasPIN(device.id), token)
                XCTAssertTrue(device.store.unlock(device.id, pin: "4821"), token)
                XCTAssertEqual(device.store.accounts.first?.pinEnabled, true, token)
                XCTAssertEqual(device.store.activeAccount.flatMap { device.store.savedSession(for: $0) }?.accessToken,
                               "access-\(token)", "the newer session is shared")
            }
            XCTAssertNotNil(vault.accounts.values.first?.pinRecord, token)
        }
    }

    func testAPINRemovedOnAnotherDeviceStaysRemovedAfterACaptureHere() async throws {
        for token in ["shared", "renewed"] {
            let (phone, tv) = try makeTwoDevices()
            var vault = VividCloudAccountVault()
            XCTAssertTrue(tv.store.setPIN("4821", accountID: tv.id))
            try await sync(tv, &vault)
            try await sync(phone, &vault)
            XCTAssertTrue(phone.store.hasPIN(phone.id))
            XCTAssertTrue(phone.store.removePIN(phone.id))
            try await sync(phone, &vault)

            try capture(tv, session: Self.session(token))
            try await sync(tv, &vault)
            try await sync(phone, &vault)

            XCTAssertFalse(phone.store.hasPIN(phone.id), token)
            XCTAssertFalse(tv.store.hasPIN(tv.id), token)
            XCTAssertNil(vault.accounts.values.first?.pinRecord, token)
        }
    }

    func testAServerNameSetOnAnotherDeviceSurvivesACaptureHere() async throws {
        for token in ["shared", "renewed"] {
            let (phone, tv) = try makeTwoDevices()
            var vault = VividCloudAccountVault()
            XCTAssertTrue(phone.store.renameServer(for: phone.id, to: "Lounge"))
            try await sync(phone, &vault)

            // The TV changes its PIN too, so each device has one newer field.
            try capture(tv, session: Self.session(token))
            XCTAssertTrue(tv.store.setPIN("4821", accountID: tv.id))
            try await sync(tv, &vault)
            try await sync(phone, &vault)

            for device in [phone, tv] {
                XCTAssertEqual(device.store.accounts.first?.serverName, "Lounge", token)
                XCTAssertTrue(device.store.hasPIN(device.id), token)
            }
        }
    }

    /// The session here can be older than iCloud's while the PIN is newer.
    func testANewerPINGoesUpWithoutReplacingANewerSession() async throws {
        let (phone, tv) = try makeTwoDevices()
        var vault = VividCloudAccountVault()
        XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
        try capture(tv, session: Self.session("renewed"))
        try await sync(tv, &vault)

        try await sync(phone, &vault)
        let shared = try XCTUnwrap(vault.accounts.values.first)
        XCTAssertNotNil(shared.pinRecord)
        XCTAssertEqual(shared.session?.accessToken, "access-renewed")
        try await sync(tv, &vault)
        XCTAssertTrue(tv.store.hasPIN(tv.id))
    }

    /// Sending only a PIN must not make the rest of iCloud's copy newer than
    /// a change another device hasn't sent yet.
    func testSendingANewerPINLeavesALaterSignOutElsewhereInPlace() async throws {
        let server = Self.siloServerID()
        let phone = try makeDevice(server), tv = try makeDevice(server), tablet = try makeDevice(server)
        var vault = VividCloudAccountVault()
        XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
        try await pause()
        try capture(tv, session: Self.session("renewed"))
        try await sync(tv, &vault)
        try await pause()
        var signedOut = try XCTUnwrap(tablet.store.activeAccount)
        signedOut.requiresLogin = true
        XCTAssertTrue(tablet.store.saveCapture(signedOut, session: Self.session("shared"), isSignIn: false))
        try await pause()

        try await sync(phone, &vault)
        for device in [tablet, phone, tv] { try await sync(device, &vault) }

        for device in [phone, tv, tablet] {
            XCTAssertEqual(device.store.accounts.first?.requiresLogin, true, "the sign-out was the last change")
            XCTAssertTrue(device.store.hasPIN(device.id))
        }
        let settled = try XCTUnwrap(vault.accounts.values.first?.updatedAt)
        for device in [phone, tv, tablet, phone] { try await sync(device, &vault) }
        XCTAssertEqual(vault.accounts.values.first?.updatedAt, settled, "nobody keeps sending it again")
    }

    /// Before the update, only the whole profile had a date, so a stale copy
    /// dated later isn't a later PIN edit.
    func testAProfileRedatedBeforeTheUpdateIsNotAPINOrNameEdit() async throws {
        for (current, stale) in [("pin-record", nil), (nil, "pin-record")] as [(String?, String?)] {
            let server = Self.siloServerID()
            let phone = try makeDevice(server, pinRecord: current)
            let tv = try makeDevice(server, changedAt: Self.seededAt.addingTimeInterval(60), pinRecord: stale)
            var vault = VividCloudAccountVault()
            try capture(phone, session: Self.session("renewed"))
            for device in [phone, tv, phone] { try await sync(device, &vault) }

            for device in [phone, tv] {
                XCTAssertEqual(device.store.hasPIN(device.id), current != nil)
                XCTAssertEqual(device.store.activeAccount.flatMap { device.store.savedSession(for: $0) }?.accessToken,
                               "access-renewed")
            }
            XCTAssertEqual(vault.accounts.values.first?.pinRecord, current)
        }
    }

    /// A PIN removed with an older build just before it updated is later than
    /// an edit recorded elsewhere earlier.
    func testAPINChangedBeforeTheUpdateIsNotLostToAnEarlierEdit() async throws {
        let server = Self.siloServerID()
        let phone = try makeDevice(server)
        var vault = VividCloudAccountVault()
        XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
        try await sync(phone, &vault)
        try await pause()
        let tv = try makeDevice(server, changedAt: Date())

        try await sync(tv, &vault)
        try await sync(phone, &vault)

        XCTAssertFalse(tv.store.hasPIN(tv.id))
        XCTAssertFalse(phone.store.hasPIN(phone.id))
    }

    /// An older build removes the PIN, and a device that took its copy, or a
    /// new install, sends the profile again. The device that set the PIN was
    /// away and still has its recorded edit.
    func testAStaleEditDoesNotReturnOverAnOlderBuildsChange() async throws {
        for isNewInstall in [false, true] {
            let server = Self.siloServerID()
            let phone = try makeDevice(server), tv = try makeDevice(server)
            var vault = VividCloudAccountVault()
            XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
            for device in [phone, tv] { try await sync(device, &vault) }
            try await pause()
            let copy = copyFromAnotherDevice(of: try XCTUnwrap(phone.store.activeAccount))
            vault = Self.vault([Self.envelope(copy, session: Self.session("shared"), changedAt: Date())])
            try await pause()

            let sender = isNewInstall ? try makeDevice(server, isNew: true) : tv
            if !isNewInstall { try await sync(tv, &vault) }
            try capture(sender, session: Self.session("renewed"))
            for device in [sender, phone, sender] { try await sync(device, &vault) }

            XCTAssertFalse(phone.store.hasPIN(phone.id), "new install: \(isNewInstall)")
            XCTAssertFalse(sender.store.hasPIN(sender.id), "new install: \(isNewInstall)")
        }
    }

    func testASignOutOnAnotherDeviceSurvivesARoutineCaptureHere() async throws {
        let (_, tv) = try makeTwoDevices()
        let viewer = try XCTUnwrap(tv.store.activeAccount)
        let signedOut = copyFromAnotherDevice(of: viewer, requiresLogin: true)
        try capture(tv, session: Self.session("shared"))

        let result = await tv.store.applyCloudVault(
            Self.vault([Self.envelope(signedOut, session: nil, changedAt: Self.later)]))

        XCTAssertTrue(result.activeSessionInvalidated)
        XCTAssertEqual(tv.store.accounts.first?.requiresLogin, true)
        XCTAssertNil(tv.store.savedSession(for: viewer))
    }

    /// A copy from an older build has no dates for its PIN or server name,
    /// so whichever copy of the whole profile is newer wins.
    func testAnOlderBuildsCopyStillWinsOrLosesAsAWhole() async throws {
        let (_, tv) = try makeTwoDevices()
        let viewer = try XCTUnwrap(tv.store.activeAccount)
        XCTAssertTrue(tv.store.setPIN("4821", accountID: tv.id))
        XCTAssertTrue(tv.store.renameServer(for: tv.id, to: "Lounge"))
        let copy = copyFromAnotherDevice(of: viewer, serverName: "Study")

        var vault = Self.vault([Self.envelope(copy, session: Self.session("older"), changedAt: Self.seededAt)])
        _ = await tv.store.applyCloudVault(vault)
        XCTAssertTrue(tv.store.hasPIN(tv.id))
        XCTAssertEqual(tv.store.accounts.first?.serverName, "Lounge")
        VividCloudAccountSync.mergeLocalProfiles(tv.store.uploadableCloudSnapshot(), into: &vault, resurrections: [:])
        XCTAssertNotNil(vault.accounts.values.first?.pinRecord)
        XCTAssertEqual(vault.accounts.values.first?.account.serverName, "Lounge")

        let newer = Self.vault([Self.envelope(copy, session: Self.session("newer"),
                                              changedAt: Date().addingTimeInterval(60))])
        _ = await tv.store.applyCloudVault(newer)
        XCTAssertFalse(tv.store.hasPIN(tv.id))
        XCTAssertEqual(tv.store.accounts.first?.serverName, "Study")
    }

    func testAPINThatCannotBeReadHereIsKeptEverywhere() async throws {
        let faults = KeychainFaults()
        let (phone, tv) = try makeTwoDevices(tvFaults: faults)
        var vault = VividCloudAccountVault()
        XCTAssertTrue(phone.store.setPIN("4821", accountID: phone.id))
        try await sync(phone, &vault)
        try await sync(tv, &vault)

        faults.reads = [Self.pinAccount(tv.id)]
        try capture(tv, session: Self.session("renewed"))
        try await sync(tv, &vault)
        try await sync(phone, &vault)
        XCTAssertNotNil(vault.accounts.values.first?.pinRecord)
        XCTAssertTrue(phone.store.unlock(phone.id, pin: "4821"))
        XCTAssertTrue(tv.store.hasPIN(tv.id))

        faults.reads = []
        XCTAssertTrue(tv.store.unlock(tv.id, pin: "4821"))
    }

    func testImportingStopsAtEightSavedProfiles() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let saved = (0..<TVSavedAccountStore.maximumAccounts).map { account("p\($0)", serverID: server, userID: "\($0)") }
        try seed(saved, activeID: saved[0].id, in: rig)
        let store = makeStore(rig)
        let ninth = account("ninth", serverID: Self.siloServerID(), userID: "99")
        let renamed = copyFromAnotherDevice(of: saved[3], username: "renamed")

        _ = await store.applyCloudVault(Self.vault([
            Self.envelope(ninth, session: Self.session("ninth"), changedAt: Self.later),
            Self.envelope(renamed, session: Self.session("renamed"), changedAt: Self.later),
        ]))

        XCTAssertEqual(store.accounts.map(\.id), saved.map(\.id))
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(ninth.id)))
        XCTAssertNil(rig.fakes.servers[ninth.serverID])
        XCTAssertEqual(store.accounts.first { $0.id == saved[3].id }?.username, "renamed",
                       "a profile already saved still updates at the limit")
    }

    func testAHouseholdMembersCopyAppliesOnlyUnderItsOwnIdentity() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let member = account("member", serverID: Self.siloServerID(), userID: "7", siloProfileID: "member-2")
        let envelope = Self.envelope(member, session: Self.session("member"), changedAt: Self.later)
        var misfiled = VividCloudAccountVault()
        misfiled.accounts[VividCloudAccountIdentity.key(serverID: member.serverID, userID: member.userID)] = envelope

        _ = await store.applyCloudVault(misfiled)
        XCTAssertTrue(store.accounts.isEmpty, "it must not replace the login's original saved profile")
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(member.id)))

        _ = await store.applyCloudVault(Self.vault([envelope]))
        XCTAssertEqual(store.accounts, [member])
    }

    func testAProfileWhoseServerCantBeSavedIsNotAdded() async throws {
        let rig = try makeRig()
        rig.fakes.savesServers = false
        let store = makeStore(rig)
        let remote = account("remote", serverID: Self.siloServerID())

        _ = await store.applyCloudVault(Self.vault([Self.envelope(remote, session: Self.session("remote"), changedAt: Self.later)]))

        // Only the profile list is checked. The import writes the session to
        // the Keychain before it saves the server, so the session is left
        // there when the save fails; that order is noted in the pull request
        // and isn't asserted either way here.
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertNil(store.activeID)
    }

    func testPartialServerDeletionPersistsOnlyCompletedCardsAndRetriesTheRest() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let first = account("first", serverID: server, userID: "1")
        let second = account("second", serverID: server, userID: "2")
        try seed([first, second], in: rig)
        rig.fakes.servers[server] = Self.entry(server)
        let store = makeStore(rig)
        var recorded: [String] = []
        var serverDeletions: [String] = []
        let result = await store.finishDeletion([first, second], removedServerID: server, recordProfile: {
            if $0.id == second.id { throw ServerRegistryError.persistenceFailed }
            recorded.append($0.id)
        }, recordServer: { serverDeletions.append($0) })
        XCTAssertFalse(result)
        XCTAssertEqual(recorded, [first.id])
        XCTAssertEqual(store.accounts, [second])
        XCTAssertEqual(try savedChangeDates(rig), [second.id: Self.seededAt])
        XCTAssertTrue(serverDeletions.isEmpty)
        XCTAssertTrue(rig.fakes.removedServerIDs.isEmpty)
        XCTAssertNotNil(rig.fakes.servers[server])

        let reopened = makeStore(rig)
        XCTAssertEqual(reopened.accounts, [second])
        let retry = await reopened.finishDeletion(reopened.accounts, removedServerID: server, recordProfile: {
            recorded.append($0.id)
        }, recordServer: { serverDeletions.append($0) })
        XCTAssertTrue(retry)
        XCTAssertEqual(recorded, [first.id, second.id])
        XCTAssertEqual(rig.fakes.removedServerIDs, [server])
        XCTAssertEqual(serverDeletions, [server])
        XCTAssertTrue(makeStore(rig).accounts.isEmpty)
    }

    func testProfileDeletionCompletesWhenUnusedServerCleanupFails() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let profile = account("only", serverID: server)
        try seed([profile], in: rig)
        rig.fakes.servers[server] = Self.entry(server)
        var services = rig.fakes.collaborators
        services.removeServer = { _ in false }
        let store = TVSavedAccountStore(defaults: rig.defaults, keychain: rig.keychain, collaborators: services)
        let result = await store.finishDeletion([profile], removedServerID: nil,
                                                recordProfile: { _ in }, recordServer: { _ in XCTFail() })
        XCTAssertTrue(result)
        XCTAssertTrue(makeStore(rig).accounts.isEmpty)
        XCTAssertNotNil(rig.fakes.servers[server])
    }

    func testServerRemovalFailureCanRetryAfterLastCardIsGone() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let profile = account("only", serverID: server)
        try seed([profile], in: rig)
        rig.fakes.servers[server] = Self.entry(server)
        var services = rig.fakes.collaborators
        services.removeServer = { _ in false }
        let store = TVSavedAccountStore(defaults: rig.defaults, keychain: rig.keychain, collaborators: services)
        let result = await store.finishDeletion([profile], removedServerID: server,
                                                recordProfile: { _ in }, recordServer: { _ in XCTFail() })
        XCTAssertFalse(result)
        XCTAssertNotNil(rig.fakes.servers[server])
        let reopened = makeStore(rig)
        XCTAssertTrue(reopened.accounts.isEmpty)
        var deleted: [String] = []
        let retry = await reopened.finishDeletion([], removedServerID: server,
                                                  recordProfile: { _ in XCTFail() }, recordServer: { deleted.append($0) })
        XCTAssertTrue(retry)
        XCTAssertEqual(deleted, [server])
        XCTAssertNil(rig.fakes.servers[server])
    }

    func testADeletionFromICloudRemovesTheProfileItsCredentialsAndItsUnusedServer() async throws {
        let rig = try makeRig()
        let solo = Self.siloServerID()
        let shared = Self.siloServerID()
        let deleted = account("deleted", serverID: solo, userID: "1", pinEnabled: true)
        let kept = account("kept", serverID: shared, userID: "2")
        let alsoDeleted = account("also-deleted", serverID: shared, userID: "3")
        try seed([deleted, kept, alsoDeleted], activeID: deleted.id, in: rig)
        for profile in [deleted, kept, alsoDeleted] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(deleted.id)))
        rig.fakes.servers = [solo: Self.entry(solo), shared: Self.entry(shared)]
        let store = makeStore(rig)
        // A copy still in the vault must not bring a deleted profile back.
        let vault = Self.vault([Self.envelope(deleted, session: Self.session("back"), changedAt: Date())],
                               deleting: [deleted, alsoDeleted])
        let revision = store.contentRevision
        var choicesWait = false
        rig.fakes.whileSigningOut = { choicesWait = store.endingCloudSession != nil }

        let result = await store.applyCloudVault(vault)

        XCTAssertTrue(choicesWait, "a profile chosen during the sign-out waits for it")
        XCTAssertNil(store.endingCloudSession)
        XCTAssertEqual(store.accounts, [kept])
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(deleted.id)))
        XCTAssertNil(rig.keychain.get(Self.pinAccount(deleted.id)))
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(alsoDeleted.id)))
        XCTAssertEqual(store.savedSession(for: kept)?.accessToken, "access-kept")
        XCTAssertEqual(Set(rig.fakes.localDataDeletions), [deleted.id, alsoDeleted.id])
        XCTAssertTrue(result.activeAccountDeleted)
        XCTAssertFalse(result.activeSessionInvalidated)
        XCTAssertEqual(result.orphanedServerIDs, [solo, shared])
        XCTAssertEqual(rig.fakes.removedServerIDs, [solo], "a server another saved profile uses stays")
        XCTAssertEqual(rig.fakes.signOutCount, 1, "the deleted profile's live session ends")
        XCTAssertEqual(store.activeID, kept.id, "the signed-in profile that's left takes over")
        XCTAssertNotEqual(store.contentRevision, revision)
        XCTAssertEqual(Set(try savedChangeDates(rig).keys), [kept.id])
        XCTAssertEqual(makeStore(rig).accounts, [kept])
    }

    // MARK: Credential sync safety

    func testOneFailedReadCannotUploadAMissingUnflaggedPIN() throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let server = Self.siloServerID()
        let viewer = account("viewer", serverID: server)
        try seed([viewer], activeID: viewer.id, in: rig)
        try saveSession(Self.session("viewer"), for: viewer, in: rig)
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(viewer.id)))
        rig.fakes.servers[server] = Self.entry(server)
        let store = makeStore(rig)
        XCTAssertTrue(store.renameServer(for: viewer.id, to: "Lounge"))
        let identity = Self.identity(viewer)
        faults.failNextRead(Self.pinAccount(viewer.id))
        XCTAssertNil(store.uploadableCloudSnapshot()[identity])
        XCTAssertEqual(store.uploadableCloudSnapshot()[identity]?.pinRecord, "pin-record")
    }

    func testOnlySignInsCarriedByTheSavedVaultAreRetired() {
        let server = Self.siloServerID()
        let viewer = account("viewer", serverID: server)
        let member = account("member", serverID: server, siloProfileID: "child")
        let signIns = [Self.identity(viewer): Self.later, Self.identity(member): Self.later]
        var vault = VividCloudAccountVault()
        func uploaded(_ householdAvailable: Bool) -> [String: Date] {
            VividCloudAccountSync.uploadedResurrections(signIns, in: vault, householdAvailable: householdAvailable)
        }
        XCTAssertTrue(uploaded(true).isEmpty, "Both profiles were held back")
        var old = Self.envelope(viewer, session: Self.session("viewer"), changedAt: Self.seededAt)
        old.authenticatedAt = Self.seededAt
        vault.accounts[Self.identity(viewer)] = old
        XCTAssertTrue(uploaded(true).isEmpty, "The previous cloud copy predates the local sign-in")
        for profile in [viewer, member] {
            var current = Self.envelope(profile, session: Self.session(profile.username), changedAt: Self.later)
            current.authenticatedAt = Self.later
            vault.accounts[Self.identity(profile)] = current
        }
        XCTAssertEqual(uploaded(false), [Self.identity(viewer): Self.later])
        XCTAssertEqual(uploaded(true), signIns)
    }

    /// What was chosen for a series goes with a removal, but only in the
    /// iCloud account it was made in.
    func testARemovalFromBeforeAnAccountsOwnSignInIsNotItsRemoval() {
        let viewer = account("viewer", serverID: Self.siloServerID()), identity = Self.identity(viewer)
        let removal = [identity: VividCloudAccountTombstone(deletedAt: Self.seededAt)]
        var vault = VividCloudAccountVault()
        func counts() -> Bool { !VividCloudAccountSync.ownRemovals(removal, in: vault).isEmpty }
        XCTAssertTrue(counts())
        var saved = Self.envelope(viewer, session: Self.session("viewer"), changedAt: Self.later)
        vault.accounts[identity] = saved
        XCTAssertTrue(counts(), "signed in to here again, which the vault hasn't heard of")
        saved.authenticatedAt = Self.seededAt.addingTimeInterval(-60)
        vault.accounts[identity] = saved
        XCTAssertTrue(counts())
        saved.authenticatedAt = Self.later
        vault.accounts[identity] = saved
        XCTAssertFalse(counts(), "another iCloud account's profile, signed in to since")
    }

    func testAnUnreadableHouseholdRecordDeletesNoHouseholdMember() {
        let server = Self.siloServerID()
        let viewer = account("viewer", serverID: server)
        let member = account("member", serverID: server, siloProfileID: "child")
        let gone = account("gone", serverID: server, siloProfileID: "guest")
        let deletion = VividCloudAccountTombstone(deletedAt: Self.seededAt)
        let local = Dictionary(uniqueKeysWithValues: [viewer, member].map {
            (Self.identity($0), Self.envelope($0, session: Self.session($0.username), changedAt: Self.later))
        })
        /// The old removals of the server, or of the two member cards, that
        /// this device still keeps.
        func deleted(server serverDeleted: Bool, signIns: [String: Date] = [:], readable: Bool) -> Set<String> {
            var vault = VividCloudAccountVault()
            VividCloudAccountSync.mergeDeletions(
                into: &vault, resurrections: signIns, local: local,
                profiles: serverDeleted ? [:] : [Self.identity(member): deletion, Self.identity(gone): deletion],
                servers: serverDeleted ? [server: deletion] : [:],
                unreadable: readable ? [] : [Self.identity(member)]
            )
            return Set(vault.tombstones.keys)
        }

        XCTAssertEqual(deleted(server: true, readable: false), [Self.identity(viewer)])
        XCTAssertEqual(deleted(server: false, readable: false), [Self.identity(gone)], "one no longer saved here still goes")
        // With the record read, a real deletion applies and a later sign-in beats it.
        XCTAssertEqual(deleted(server: true, readable: true), [Self.identity(viewer), Self.identity(member)])
        let signIns = [Self.identity(member): Self.later]
        XCTAssertEqual(deleted(server: true, signIns: signIns, readable: true), [Self.identity(viewer)])
        XCTAssertEqual(deleted(server: false, signIns: signIns, readable: true), [Self.identity(gone)])
    }

    func testLegacySeerrMigrationRequiresAConfirmedEmptyDestination() throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let legacy = "vivid.seerr.legacy"
        let canonical = "vivid.cloud.credential.seerr.test"
        func migrate() {
            TVSeerrConnectionStore.migrate(legacy: legacy, canonical: canonical, keychain: rig.keychain)
        }
        XCTAssertTrue(rig.keychain.set("legacy", for: legacy))
        faults.reads = [canonical]
        migrate()
        faults.reads = []
        XCTAssertNil(rig.keychain.get(canonical))
        XCTAssertEqual(rig.keychain.get(legacy), "legacy")
        XCTAssertTrue(rig.keychain.set("current", for: canonical))
        migrate()
        XCTAssertEqual(rig.keychain.get(canonical), "current")
        XCTAssertEqual(rig.keychain.get(legacy), "legacy")
        XCTAssertTrue(rig.keychain.delete(canonical))
        migrate()
        XCTAssertEqual(rig.keychain.get(canonical), "legacy")
        XCTAssertNil(rig.keychain.get(legacy))
    }

    func testFailedSeerrRollbackCannotBeCapturedAsAConnection() throws {
        let rig = try makeRig()
        let key = "vivid.cloud.credential.seerr.test"
        let pending = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
        for old in [nil, "previous"] as [String?] {
            if let old { XCTAssertTrue(rig.keychain.set(old, for: key)) }
            let previous = old.map { VividCloudPreference(value: Data($0.utf8), modifiedAt: Self.seededAt, writer: "phone") }
            XCTAssertThrowsError(try VividCloudPreferencePolicy.commitCredential(
                "rejected", writer: "phone", read: { try rig.keychain.getChecked(key) },
                write: { $0 == "rejected" && rig.keychain.set($0, for: key) }, delete: { false },
                rollbackFailed: { pending.note(key, value: $0) },
                persist: { _ in throw ServerRegistryError.persistenceFailed }))
            XCTAssertEqual(rig.keychain.get(key), "rejected")
            let reopened = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
            let observed = reopened.usable(key).map { Data($0.utf8) }
            XCTAssertNil(observed)
            XCTAssertEqual(VividCloudPreferencePolicy.capturedCredential(
                "keychain|" + key, observed: observed, previous: previous, bootstrap: false, writer: "phone"), previous)
            reopened.retry()
            XCTAssertNil(rig.keychain.get(key))
        }
    }

    /// Finding B. Renaming a server marks the profile as changed. If its
    /// session or PIN then can't be read, uploading the profile would tell
    /// every other device to delete theirs.
    func testAProfileWhoseCredentialsCannotBeReadIsNotUploaded() async throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let server = Self.siloServerID()
        let viewer = account("viewer", serverID: server, pinEnabled: true)
        let other = account("other", serverID: server, userID: "2")
        let signedOut = account("signed-out", serverID: server, userID: "3", requiresLogin: true)
        try seed([viewer, other, signedOut], activeID: viewer.id, in: rig)
        for profile in [viewer, other] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(viewer.id)))
        rig.fakes.servers[server] = Self.entry(server)
        let store = makeStore(rig)
        XCTAssertTrue(store.renameServer(for: viewer.id, to: "Lounge"))
        let identity = Self.identity(viewer)

        // Each read failing on its own keeps the profile back, and only it.
        for unreadable in [Self.sessionAccount(viewer.id), Self.pinAccount(viewer.id)] {
            faults.reads = [unreadable]
            let snapshot = store.uploadableCloudSnapshot()
            XCTAssertNil(snapshot[identity], unreadable)
            XCTAssertEqual(snapshot[Self.identity(other)]?.session?.accessToken, "access-other")
        }
        faults.reads = []

        // A session that no longer decodes, or is missing while the profile
        // still counts as signed in, is held back too. So is a PIN-protected
        // profile whose PIN record is missing.
        let session = try XCTUnwrap(rig.keychain.get(Self.sessionAccount(viewer.id)))
        XCTAssertTrue(rig.keychain.set("{not a session", for: Self.sessionAccount(viewer.id)))
        XCTAssertNil(store.uploadableCloudSnapshot()[identity])
        XCTAssertTrue(rig.keychain.delete(Self.sessionAccount(viewer.id)))
        XCTAssertNil(store.uploadableCloudSnapshot()[identity])
        XCTAssertTrue(rig.keychain.set(session, for: Self.sessionAccount(viewer.id)))
        XCTAssertTrue(rig.keychain.delete(Self.pinAccount(viewer.id)))
        XCTAssertNil(store.uploadableCloudSnapshot()[identity])
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(viewer.id)))

        // Once everything reads again the rename goes up, credentials intact.
        let healthy = try XCTUnwrap(store.uploadableCloudSnapshot()[identity])
        XCTAssertEqual(healthy.account.serverName, "Lounge")
        XCTAssertEqual(healthy.session?.accessToken, "access-viewer")
        XCTAssertEqual(healthy.pinRecord, "pin-record")
        XCTAssertGreaterThan(healthy.updatedAt, Self.seededAt)

        // A real sign-out, and a profile with no PIN, still upload as they are.
        let out = try XCTUnwrap(store.uploadableCloudSnapshot()[Self.identity(signedOut)])
        XCTAssertNil(out.session)
        XCTAssertNil(out.pinRecord)
        XCTAssertNil(store.uploadableCloudSnapshot()[Self.identity(other)]?.pinRecord)
        // Server deletions still see every profile on this device.
        faults.reads = [Self.sessionAccount(viewer.id)]
        XCTAssertNotNil(store.cloudSnapshot()[identity])
    }

    /// Finding J. A profile deleted on another device is removed here even
    /// when Keychain refuses to delete its session and PIN. The deletion
    /// must be tried again, including after a restart.
    func testACredentialKeychainRefusedToDeleteIsRemovedAfterARestart() async throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let server = Self.siloServerID()
        let deleted = account("deleted", serverID: server, pinEnabled: true)
        let kept = account("kept", serverID: server, userID: "2")
        try seed([deleted, kept], activeID: kept.id, in: rig)
        for profile in [deleted, kept] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(deleted.id)))
        rig.fakes.servers[server] = Self.entry(server)
        // A tracker sign-in whose deletion failed is remembered the same way.
        let tracker = "vivid.simkl.tokens.v1.scope"
        XCTAssertTrue(rig.keychain.set("tokens", for: tracker))
        let pending = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
        faults.deletes = [Self.sessionAccount(deleted.id), Self.pinAccount(deleted.id), tracker]
        XCTAssertFalse(pending.delete(tracker))

        let store = makeStore(rig)
        _ = await store.applyCloudVault(Self.vault([], deleting: [deleted]))
        XCTAssertEqual(store.accounts, [kept])
        XCTAssertNotNil(rig.keychain.get(Self.sessionAccount(deleted.id)), "Keychain refused the deletion")
        XCTAssertFalse(pending.isEmpty)

        // Another sync while Keychain still refuses changes nothing.
        _ = await store.applyCloudVault(Self.vault([]))
        XCTAssertNotNil(rig.keychain.get(Self.pinAccount(deleted.id)))

        // After a restart Keychain works again.
        faults.deletes = []
        let reopened = makeStore(rig)
        XCTAssertEqual(reopened.accounts, [kept])
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(deleted.id)))
        XCTAssertNil(rig.keychain.get(Self.pinAccount(deleted.id)))
        XCTAssertNil(rig.keychain.get(tracker))
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(reopened.savedSession(for: kept)?.accessToken, "access-kept")
    }

    func testInterruptedTrackerReplacementSurvivesAnUnreadableDeletion() throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let scope = "replacement"
        let key = TraktTokenVault.key(scope)
        let vault = TraktTokenVault(keychain: rig.keychain, defaults: rig.defaults)
        let pending = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
        let tokens = TraktTokens(accessToken: "replacement", refreshToken: "refresh", expiresAt: Self.later)

        // Include the empty records written by earlier builds.
        for legacy in [true, false] {
            XCTAssertTrue(rig.keychain.set("old", for: key))
            faults.reads = [key]
            faults.deletes = [key]
            XCTAssertFalse(pending.delete(key))
            faults.reads = []
            faults.deletes = []
            if legacy {
                rig.defaults.set(try JSONEncoder().encode([key: ""]), forKey: PendingCredentialDeletions.defaultsKey)
            }
            let before = try XCTUnwrap(rig.defaults.data(forKey: PendingCredentialDeletions.defaultsKey))
            XCTAssertNil(pending.usable(key))
            XCTAssertTrue(vault.write(tokens, scope: scope))
            // Simulate a restart with the Keychain write but no defaults acknowledgement.
            rig.defaults.set(before, forKey: PendingCredentialDeletions.defaultsKey)
            let reopened = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
            XCTAssertEqual(vault.read(scope: scope)?.accessToken, "replacement")
            reopened.retry()
            XCTAssertEqual(vault.read(scope: scope)?.accessToken, "replacement")
            XCTAssertTrue(reopened.isEmpty)
        }
    }

    func testNewTrackerSignInsSurviveRetryAfterAnUnreadableDeletion() throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let pending = PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain)
        let scope = "server|user|profile"
        let simklKey = SimklSyncStore.tokenKeychainAccount(scope)
        let traktKey = TraktTokenVault.key(scope)
        let trakt = TraktTokenVault(keychain: rig.keychain, defaults: rig.defaults)

        func signIn(_ token: String) {
            let simklTokens = SimklTokens(accessToken: token, refreshToken: token, expiresAt: Self.later, scope: "media:write")
            let traktTokens = TraktTokens(accessToken: token, refreshToken: token, expiresAt: Self.later)
            XCTAssertTrue(SimklSyncStore.writeTokens(simklTokens, key: simklKey, rig.keychain, defaults: rig.defaults))
            XCTAssertTrue(trakt.write(traktTokens, scope: scope))
        }

        signIn("old")
        let otherKey = TraktTokenVault.key("server|user|other")
        XCTAssertTrue(rig.keychain.set("unchanged", for: otherKey))
        faults.reads = [simklKey, traktKey, otherKey]
        faults.deletes = faults.reads
        for key in faults.deletes {
            XCTAssertFalse(rig.keychain.delete(key))
            pending.note(key)
        }
        faults.reads = []
        XCTAssertFalse(pending.isEmpty)
        // A refresh mustn't revive a sign-in that the profile removal cancelled.
        XCTAssertNil(SimklSyncStore.readTokens(simklKey, rig.keychain, defaults: rig.defaults))
        XCTAssertNil(trakt.read(scope: scope))

        signIn("new")
        faults.deletes = []
        pending.retry()
        XCTAssertEqual(SimklSyncStore.readTokens(simklKey, rig.keychain, defaults: rig.defaults)?.accessToken, "new")
        XCTAssertEqual(trakt.read(scope: scope)?.accessToken, "new")
        XCTAssertNil(rig.keychain.get(otherKey), "An unreadable sign-in that wasn't replaced still needs deleting")
        XCTAssertTrue(pending.isEmpty)
    }

    /// Finding J. A sign-out or PIN removal made on another device must end
    /// use of the old session and PIN here even while Keychain refuses to
    /// delete them, and a later sign-in must survive the retry.
    func testACredentialWaitingToBeDeletedIsNeverUsedAndANewerOneIsKept() async throws {
        let faults = KeychainFaults()
        let rig = try makeRig(faults: faults)
        let server = Self.siloServerID()
        let viewer = account("viewer", serverID: server, pinEnabled: true)
        try seed([viewer], activeID: nil, in: rig)
        try saveSession(Self.session("viewer"), for: viewer, in: rig)
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(viewer.id)))
        rig.fakes.servers[server] = Self.entry(server)
        let store = makeStore(rig)
        faults.deletes = [Self.sessionAccount(viewer.id), Self.pinAccount(viewer.id)]

        // Signed out and PIN removed on another device.
        let remote = account("viewer", serverID: server, requiresLogin: true, pinEnabled: false)
        _ = await store.applyCloudVault(Self.vault([Self.envelope(remote, session: nil, changedAt: Self.later)]))
        XCTAssertNil(store.savedSession(for: viewer))
        XCTAssertFalse(store.hasPIN(viewer.id))
        let uploaded = try XCTUnwrap(store.cloudSnapshot()[Self.identity(viewer)])
        XCTAssertNil(uploaded.session, "the stale session must not be sent back")
        XCTAssertNil(uploaded.pinRecord)
        // Still held after a restart while Keychain keeps refusing.
        XCTAssertNil(makeStore(rig).savedSession(for: viewer))

        // A newer sign-in arrives under the same name: it is used, and the
        // retry that follows leaves it alone.
        let fresh = Self.envelope(viewer, session: Self.session("fresh"), changedAt: Self.later.addingTimeInterval(1),
                                  pinRecord: "new-pin")
        _ = await store.applyCloudVault(Self.vault([fresh]))
        XCTAssertEqual(store.savedSession(for: viewer)?.accessToken, "access-fresh")
        faults.deletes = []
        let reopened = makeStore(rig)
        XCTAssertEqual(reopened.savedSession(for: viewer)?.accessToken, "access-fresh")
        XCTAssertEqual(rig.keychain.get(Self.pinAccount(viewer.id)), "new-pin")
        XCTAssertTrue(PendingCredentialDeletions(defaults: rig.defaults, keychain: rig.keychain).isEmpty)
    }

    /// Finding 10. A profile deleted on another device loses its recent
    /// searches here at once, not only the next time Search opens.
    func testADeletionFromICloudForgetsTheProfilesRecentSearches() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let deleted = account("deleted", serverID: server)
        let kept = account("kept", serverID: server, userID: "2")
        try seed([deleted, kept], activeID: kept.id, in: rig)
        rig.fakes.servers[server] = Self.entry(server)
        // The store clears the app's own list, so the entries use this
        // test's unique profile IDs and are removed again whatever happens.
        addTeardownBlock { @MainActor in
            RecentSearches.shared.clear(for: deleted.id)
            RecentSearches.shared.clear(for: kept.id)
        }
        RecentSearches.shared.record("gone", for: deleted.id)
        RecentSearches.shared.record("stays", for: kept.id)
        let store = makeStore(rig)

        _ = await store.applyCloudVault(Self.vault([], deleting: [deleted]))

        XCTAssertEqual(store.accounts, [kept])
        XCTAssertEqual(RecentSearches.shared.queries(for: deleted.id), [])
        XCTAssertEqual(RecentSearches.shared.queries(for: kept.id), ["stays"])
    }

    func testLocalDeletionDuringCloudCleanupBlocksStaleSessionUntilNewSignIn() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let cleanup = account("cleanup", serverID: server)
        let deleted = account("deleted", serverID: server, userID: "2")
        let kept = account("kept", serverID: server, userID: "3")
        try seed([cleanup], activeID: nil, in: rig)
        let store = makeStore(rig)
        let identity = Self.identity(deleted)
        rig.fakes.duringCleanup = { [weak fakes = rig.fakes] in
            fakes?.pendingDeletions[identity] = VividCloudAccountTombstone(deletedAt: Self.later)
        }
        var stale = Self.envelope(deleted, session: Self.session("old"), changedAt: Self.later)
        stale.authenticatedAt = Self.later
        let other = Self.envelope(kept, session: Self.session("kept"), changedAt: Self.later)
        _ = await store.applyCloudVault(Self.vault([stale, other], deleting: [cleanup]))

        XCTAssertEqual(makeStore(rig).accounts, [kept])
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(deleted.id)))
        var fresh = Self.envelope(deleted, session: Self.session("new"), changedAt: Self.later.addingTimeInterval(1))
        fresh.authenticatedAt = fresh.updatedAt
        _ = await store.applyCloudVault(Self.vault([fresh]))
        XCTAssertEqual(store.savedSession(for: deleted)?.accessToken, "access-new")
    }

    func testASignInAfterTheDeletionKeepsTheProfile() async throws {
        let rig = try makeRig()
        let profile = account("viewer", serverID: Self.siloServerID())
        try seed([profile], activeID: profile.id, in: rig)
        try saveSession(Self.session("viewer"), for: profile, in: rig)
        rig.fakes.servers[profile.serverID] = Self.entry(profile.serverID)
        rig.fakes.signedInAfterDeletion = [Self.identity(profile)]
        let store = makeStore(rig)

        let result = await store.applyCloudVault(Self.vault([], deleting: [profile]))

        XCTAssertEqual(store.accounts, [profile])
        XCTAssertEqual(store.savedSession(for: profile)?.accessToken, "access-viewer")
        XCTAssertFalse(result.activeAccountDeleted)
        XCTAssertTrue(result.orphanedServerIDs.isEmpty)
        XCTAssertTrue(rig.fakes.localDataDeletions.isEmpty)
        XCTAssertTrue(rig.fakes.removedServerIDs.isEmpty)
        XCTAssertEqual(rig.fakes.signOutCount, 0)
    }

    func testADeletedProfileWhoseCacheCantBeClearedStaysSignedOutForTheNextSync() async throws {
        let rig = try makeRig()
        let stuck = account("stuck", serverID: Self.siloServerID(), pinEnabled: true)
        try seed([stuck], activeID: stuck.id, in: rig)
        try saveSession(Self.session("stuck"), for: stuck, in: rig)
        XCTAssertTrue(rig.keychain.set("pin-record", for: Self.pinAccount(stuck.id)))
        rig.fakes.servers[stuck.serverID] = Self.entry(stuck.serverID)
        rig.fakes.localDataDeletionFails = true
        let store = makeStore(rig)
        let vault = Self.vault([], deleting: [stuck])

        let result = await store.applyCloudVault(vault)

        XCTAssertEqual(store.accounts.count, 1)
        let left = try XCTUnwrap(store.accounts.first)
        XCTAssertEqual(left.id, stuck.id)
        XCTAssertTrue(left.requiresLogin)
        XCTAssertEqual(left.pinEnabled, false)
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(stuck.id)), "its credentials go even so")
        XCTAssertNil(rig.keychain.get(Self.pinAccount(stuck.id)))
        XCTAssertNotNil(store.error)
        XCTAssertTrue(result.activeAccountDeleted)
        XCTAssertEqual(rig.fakes.signOutCount, 1)
        XCTAssertTrue(rig.fakes.removedServerIDs.isEmpty, "its server stays while the profile does")
        XCTAssertEqual(makeStore(rig).accounts.map(\.requiresLogin), [true])

        // The next sync clears the cache and finishes the deletion.
        rig.fakes.localDataDeletionFails = false
        _ = await store.applyCloudVault(vault)
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertNil(store.activeID)
        XCTAssertEqual(rig.fakes.removedServerIDs, [stuck.serverID])
    }

    func testICloudPicksTheMostRecentlyChangedSignedInProfile() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let server = Self.siloServerID()
        let older = account("older", serverID: server, userID: "1")
        let newest = account("newest", serverID: server, userID: "2")
        let signedOut = account("signed-out", serverID: server, userID: "3", requiresLogin: true)
        let noSession = account("no-session", serverID: server, userID: "4")

        // The two that can't be used are the most recently changed.
        _ = await store.applyCloudVault(Self.vault([
            Self.envelope(older, session: Self.session("older"), changedAt: Self.later),
            Self.envelope(newest, session: Self.session("newest"), changedAt: Self.later.addingTimeInterval(60)),
            Self.envelope(signedOut, session: Self.session("signed-out"), changedAt: Self.later.addingTimeInterval(120)),
            Self.envelope(noSession, session: nil, changedAt: Self.later.addingTimeInterval(180)),
        ]))

        XCTAssertEqual(store.accounts.count, 4)
        XCTAssertEqual(store.activeID, newest.id)
        XCTAssertEqual(rig.defaults.string(forKey: SharedStorage.activeSavedAccountKey), newest.id)
    }

    func testICloudPicksNoProfileWhileFirstLaunchSetupHoldsIt() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let remote = account("remote", serverID: Self.siloServerID())
        let vault = Self.vault([Self.envelope(remote, session: Self.session("remote"), changedAt: Self.later)])
        store.holdsCloudRestore = true

        _ = await store.applyCloudVault(vault)
        XCTAssertEqual(store.accounts, [remote], "the profile is still imported")
        XCTAssertNil(store.activeID)

        store.resumeCloudRestore()
        _ = await store.applyCloudVault(vault)
        XCTAssertEqual(store.activeID, remote.id)
    }

    func testICloudPicksNoProfileWhileSigningInToAChosenServer() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let remote = account("remote", serverID: Self.siloServerID())
        let vault = Self.vault([Self.envelope(remote, session: Self.session("remote"), changedAt: Self.later)])
        rig.fakes.activeServerID = Self.siloServerID()
        store.noteChosenServer()

        _ = await store.applyCloudVault(vault)
        XCTAssertEqual(store.accounts, [remote])
        XCTAssertNil(store.activeID, "picking one would switch servers under the sign-in screen")

        // The chosen server is no longer the active one, so there is nothing to keep.
        rig.fakes.activeServerID = nil
        _ = await store.applyCloudVault(vault)
        XCTAssertEqual(store.activeID, remote.id)
    }

    func testICloudPicksNoProfileWhileAProfileChoiceIsPending() async throws {
        let rig = try makeRig()
        let store = makeStore(rig)
        let remote = account("remote", serverID: Self.siloServerID())
        let vault = Self.vault([Self.envelope(remote, session: Self.session("remote"), changedAt: Self.later)])
        rig.fakes.activeServerID = remote.serverID
        store.beginProfileChoice()

        _ = await store.applyCloudVault(vault)
        XCTAssertNil(store.activeID, "the pending choice owns the live session")

        XCTAssertTrue(store.abandonProfileChoice())
        _ = await store.applyCloudVault(vault)
        XCTAssertEqual(store.activeID, remote.id)
    }

    func testACopyThatSignsOutTheActiveProfileEndsItsSession() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1")
        let other = account("other", serverID: server, userID: "2")
        try seed([active, other], activeID: active.id, in: rig)
        try saveSession(Self.session("active"), for: active, in: rig)
        try saveSession(Self.session("other"), for: other, in: rig)
        let store = makeStore(rig)
        let signedOut = copyFromAnotherDevice(of: active, requiresLogin: true)
        let revision = store.contentRevision

        let result = await store.applyCloudVault(Self.vault([Self.envelope(signedOut, session: nil, changedAt: Self.later)]))

        XCTAssertTrue(result.activeSessionInvalidated)
        XCTAssertFalse(result.activeAccountDeleted)
        XCTAssertEqual(rig.fakes.signOutCount, 1)
        XCTAssertEqual(store.activeID, active.id, "kept, so sync doesn't switch to the other profile by itself")
        XCTAssertTrue(try XCTUnwrap(store.activeAccount).requiresLogin)
        XCTAssertNil(rig.keychain.get(Self.sessionAccount(active.id)))
        XCTAssertNotEqual(store.contentRevision, revision)
        XCTAssertTrue(rig.fakes.removedServerIDs.isEmpty)
    }

    func testACopyThatSignsOutAnotherProfileLeavesTheLiveSession() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1")
        let other = account("other", serverID: server, userID: "2")
        try seed([active, other], activeID: active.id, in: rig)
        try saveSession(Self.session("active"), for: active, in: rig)
        try saveSession(Self.session("other"), for: other, in: rig)
        let store = makeStore(rig)
        let signedOut = copyFromAnotherDevice(of: other, requiresLogin: true)
        let revision = store.contentRevision

        let result = await store.applyCloudVault(Self.vault([Self.envelope(signedOut, session: nil, changedAt: Self.later)]))

        XCTAssertFalse(result.activeSessionInvalidated)
        XCTAssertEqual(rig.fakes.signOutCount, 0)
        XCTAssertEqual(store.accounts.map(\.requiresLogin), [false, true])
        XCTAssertNil(store.savedSession(for: other))
        XCTAssertEqual(store.savedSession(for: active)?.accessToken, "access-active")
        XCTAssertEqual(store.activeID, active.id)
        XCTAssertEqual(store.contentRevision, revision)
    }

    func testAProfileICloudMakesActiveIsAskedForLikeAColdLaunch() async throws {
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1")
        let plain = account("plain", serverID: server, userID: "2")
        let another = account("another", serverID: server, userID: "3")
        let locked = account("locked", serverID: server, userID: "4", pinEnabled: true)

        func asksAfterDeletingTheActive(leaving others: [TVSavedAccount]) async throws -> Bool {
            let rig = try makeRig()
            try seed([active] + others, activeID: active.id, in: rig)
            for profile in [active] + others { try saveSession(Self.session(profile.username), for: profile, in: rig) }
            rig.fakes.servers[server] = Self.entry(server)
            let store = makeStore(rig)
            var askedDuringSignOut: Bool?
            rig.fakes.whileSigningOut = { askedDuringSignOut = store.showsSelector }

            _ = await store.applyCloudVault(Self.vault([], deleting: [active]))

            XCTAssertNotNil(store.activeID)
            XCTAssertNotEqual(store.activeID, active.id)
            XCTAssertEqual(askedDuringSignOut, store.showsSelector, "the sign-out can wait for its server")
            return store.showsSelector
        }
        let withPIN = try await asksAfterDeletingTheActive(leaving: [locked])
        XCTAssertTrue(withPIN, "nobody entered its PIN")
        let withSeveral = try await asksAfterDeletingTheActive(leaving: [plain, another])
        XCTAssertTrue(withSeveral, "nobody chose either")
        let withOne = try await asksAfterDeletingTheActive(leaving: [plain])
        XCTAssertFalse(withOne, "one plain profile takes over, as at a cold launch")
    }

    func testAFirstImportFromICloudIsAskedForLikeAColdLaunch() async throws {
        func asks(_ accounts: [TVSavedAccount]) async throws -> Bool {
            let store = makeStore(try makeRig())
            _ = await store.applyCloudVault(Self.vault(accounts.map {
                Self.envelope($0, session: Self.session($0.username), changedAt: Self.later, pinRecord: $0.pinEnabled == true ? "pin" : nil)
            }))
            XCTAssertNotNil(store.activeID)
            return store.showsSelector
        }
        let server = Self.siloServerID()
        let plain = account("plain", serverID: server, userID: "1")
        let locked = account("locked", serverID: server, userID: "2", pinEnabled: true)

        let onePlain = try await asks([plain])
        XCTAssertFalse(onePlain)
        let oneLocked = try await asks([locked])
        XCTAssertTrue(oneLocked)
        let several = try await asks([plain, locked])
        XCTAssertTrue(several)
    }

    func testAnOrdinarySyncNeverAsksWhoIsWatching() async throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1", pinEnabled: true)
        let other = account("other", serverID: server, userID: "2")
        let new = account("new", serverID: server, userID: "3")
        try seed([active, other], activeID: active.id, in: rig)
        for profile in [active, other] { try saveSession(Self.session(profile.username), for: profile, in: rig) }
        let store = makeStore(rig)

        _ = await store.applyCloudVault(Self.vault([Self.envelope(new, session: Self.session("new"), changedAt: Self.later)],
                                                   deleting: [other]))

        XCTAssertEqual(store.accounts, [active, new])
        XCTAssertEqual(store.activeID, active.id)
        XCTAssertFalse(store.showsSelector, "the profile in use didn't change")
    }

    func testSigningOutTheOnlyProfileElsewhereAsksForIt() async throws {
        let rig = try makeRig()
        let active = account("active", serverID: Self.siloServerID())
        try seed([active], activeID: active.id, in: rig)
        try saveSession(Self.session("active"), for: active, in: rig)
        let store = makeStore(rig)
        let signedOut = copyFromAnotherDevice(of: active, requiresLogin: true)

        _ = await store.applyCloudVault(Self.vault([Self.envelope(signedOut, session: nil, changedAt: Self.later)]))

        XCTAssertTrue(store.showsSelector)
    }

    // MARK: iCloud: restoring the active session

    func testAnotherUsersLiveSessionOnTheSameServerIsReplaced() async throws {
        let rig = try makeRig()
        let store = try makeStoreWithRestorableProfile(rig)
        let profile = try XCTUnwrap(store.activeAccount)
        rig.fakes.isLoggedIn = true
        rig.fakes.activeServerID = profile.serverID

        rig.fakes.liveUserIDs[profile.serverID] = profile.userID
        XCTAssertFalse(store.needsRestore(profile))
        let own = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertTrue(own)
        XCTAssertTrue(rig.fakes.restored.isEmpty)

        rig.fakes.liveUserIDs[profile.serverID] = "someone-else"
        XCTAssertTrue(store.needsRestore(profile), "choosing the profile must open its own session")
        let restored = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(rig.fakes.restored.map(\.accountID), [profile.userID])
    }

    func testOpeningAProfileRestoresItUnlessItIsAlreadyLive() throws {
        let rig = try makeRig()
        let server = Self.siloServerID()
        let active = account("active", serverID: server, userID: "1")
        let other = account("other", serverID: server, userID: "2")
        try seed([active, other], activeID: active.id, in: rig)
        rig.fakes.activeServerID = server
        rig.fakes.isLoggedIn = true
        let store = makeStore(rig)

        XCTAssertFalse(store.needsRestore(active), "an unknown live user counts as the profile's own")
        XCTAssertTrue(store.needsRestore(other))
        rig.fakes.isLoggedIn = false
        XCTAssertTrue(store.needsRestore(active))
        rig.fakes.isLoggedIn = true
        rig.fakes.activeServerID = Self.siloServerID()
        XCTAssertTrue(store.needsRestore(active))
    }

    func testRestoringNeedsAnActiveSignedInProfileWithItsSessionAndServer() async throws {
        let server = Self.siloServerID()
        func attempt(active: Bool = true, requiresLogin: Bool = false, hasSession: Bool = true,
                     hasServer: Bool = true) async throws -> (restored: Bool, calls: Int) {
            let rig = try makeRig()
            let profile = account("viewer", serverID: server, userID: "5", requiresLogin: requiresLogin)
            try seed([profile], activeID: active ? profile.id : nil, in: rig)
            if hasSession { try saveSession(Self.session("viewer"), for: profile, in: rig) }
            if hasServer { rig.fakes.servers[server] = Self.entry(server) }
            let restored = await makeStore(rig).restoreActiveCloudSessionIfNeeded()
            return (restored, rig.fakes.restored.count)
        }

        let complete = try await attempt()
        XCTAssertTrue(complete.restored)
        XCTAssertEqual(complete.calls, 1)
        let inactive = try await attempt(active: false)
        XCTAssertFalse(inactive.restored)
        XCTAssertEqual(inactive.calls, 0)
        let signedOut = try await attempt(requiresLogin: true)
        XCTAssertFalse(signedOut.restored)
        XCTAssertEqual(signedOut.calls, 0)
        let noSession = try await attempt(hasSession: false)
        XCTAssertFalse(noSession.restored)
        XCTAssertEqual(noSession.calls, 0)
        let noServer = try await attempt(hasServer: false)
        XCTAssertFalse(noServer.restored)
        XCTAssertEqual(noServer.calls, 0)
    }

    func testRestoringUsesTheActiveProfilesOwnSession() async throws {
        let rig = try makeRig()
        let store = try makeStoreWithRestorableProfile(rig)
        let profile = try XCTUnwrap(store.activeAccount)
        var flagDuringRestore: Bool?
        rig.fakes.whileRestoring = { flagDuringRestore = store.isRestoringCloudSession }

        let restored = await store.restoreActiveCloudSessionIfNeeded()

        XCTAssertEqual(flagDuringRestore, true, "first launch reads this while the restore runs")
        XCTAssertTrue(restored)
        XCTAssertEqual(rig.fakes.restored.count, 1)
        XCTAssertEqual(rig.fakes.restored.first?.accessToken, "access-viewer")
        XCTAssertEqual(rig.fakes.restored.first?.serverID, profile.serverID)
        XCTAssertEqual(rig.fakes.restored.first?.accountID, profile.userID)
        XCTAssertFalse(store.isRestoringCloudSession)
    }

    func testALiveSessionOnTheSameServerIsNotRestoredAgain() async throws {
        let rig = try makeRig()
        let store = try makeStoreWithRestorableProfile(rig)
        let profile = try XCTUnwrap(store.activeAccount)
        rig.fakes.isLoggedIn = true
        rig.fakes.activeServerID = profile.serverID

        let alreadyLive = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertTrue(alreadyLive)
        XCTAssertTrue(rig.fakes.restored.isEmpty)

        // Signed in, but to another server: the profile's own session goes back.
        rig.fakes.activeServerID = Self.siloServerID()
        let switched = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertTrue(switched)
        XCTAssertEqual(rig.fakes.restored.count, 1)
    }

    func testRestoringWaitsForFirstLaunchSetupAndAChosenServer() async throws {
        let rig = try makeRig()
        let store = try makeStoreWithRestorableProfile(rig)
        let profile = try XCTUnwrap(store.activeAccount)

        store.holdsCloudRestore = true
        let held = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertFalse(held)
        store.resumeCloudRestore()

        // The person chose another server and is signing in to it.
        rig.fakes.activeServerID = Self.siloServerID()
        store.noteChosenServer()
        let keptChosen = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertFalse(keptChosen)
        XCTAssertTrue(rig.fakes.restored.isEmpty)

        // Choosing the active profile's own server leaves nothing to keep.
        rig.fakes.activeServerID = profile.serverID
        store.noteChosenServer()
        let restored = await store.restoreActiveCloudSessionIfNeeded()
        XCTAssertTrue(restored)
        XCTAssertEqual(rig.fakes.restored.count, 1)
    }

    func testAFailedRestoreIsReported() async throws {
        let rig = try makeRig()
        let store = try makeStoreWithRestorableProfile(rig)
        rig.fakes.restoreFails = true
        var flagDuringRestore: Bool?
        rig.fakes.whileRestoring = { flagDuringRestore = store.isRestoringCloudSession }

        let restored = await store.restoreActiveCloudSessionIfNeeded()

        XCTAssertEqual(flagDuringRestore, true)
        XCTAssertFalse(restored)
        XCTAssertFalse(store.isRestoringCloudSession)
    }

    // MARK: Helpers

    /// One test's own storage and stand-ins.
    private struct Rig {
        let defaults: SharedDefaults
        let keychain: SharedKeychain
        let fakes: SavedAccountStoreFakes
    }

    /// The store's own keys, which installed apps already hold values under.
    private static let changeDatesKey = "vivid.accountModificationDates.v1"
    private static let backgroundedAtKey = "vivid.accounts.backgroundedAt"
    private static func sessionAccount(_ id: String) -> String { "vivid.account.\(id).session.v1" }
    private static func pinAccount(_ id: String) -> String { SharedStorage.savedProfilePINAccount(for: id) }

    /// Whole seconds, so a date reads back from JSON exactly.
    private static let seededAt = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private static let later = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Defaults suites and a Keychain service made for this test alone,
    /// removed again when it ends.
    private func makeRig(faults: KeychainFaults? = nil) throws -> Rig {
        let suiteName = "saved-account-store-tests.shared.\(UUID().uuidString)"
        let standardName = "saved-account-store-tests.standard.\(UUID().uuidString)"
        let service = "saved-account-store-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let standard = try XCTUnwrap(UserDefaults(suiteName: standardName))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
            Self.deleteKeychainItems(service: service)
        }
        return Rig(
            defaults: SharedDefaults(suite: suite, standard: standard),
            keychain: SharedKeychain(service: service, accessGroup: nil, usesUserIndependentKeychain: false,
                                     allowsAppLocalFallback: false,
                                     readItem: faults.map { faults in { faults.read($0) } },
                                     removeItem: faults.map { faults in { faults.remove($0) } }),
            fakes: SavedAccountStoreFakes()
        )
    }

    private func makeStore(_ rig: Rig) -> TVSavedAccountStore {
        TVSavedAccountStore(defaults: rig.defaults, keychain: rig.keychain, collaborators: rig.fakes.collaborators)
    }

    /// A store whose only profile is active and signed in, which is what
    /// changing a PIN needs.
    private func makeSignedInStore(_ rig: Rig) throws -> (TVSavedAccountStore, TVSavedAccount) {
        let viewer = account("viewer", serverID: Self.siloServerID())
        try seed([viewer], activeID: viewer.id, in: rig)
        rig.fakes.isLoggedIn = true
        return (makeStore(rig), viewer)
    }

    /// A store whose active profile has a saved session and server, with no
    /// live session, so a sync would restore it.
    private func makeStoreWithRestorableProfile(_ rig: Rig) throws -> TVSavedAccountStore {
        let viewer = account("viewer", serverID: Self.siloServerID(), userID: "5")
        try seed([viewer], activeID: viewer.id, in: rig)
        try saveSession(Self.session("viewer"), for: viewer, in: rig)
        rig.fakes.servers[viewer.serverID] = Self.entry(viewer.serverID)
        return makeStore(rig)
    }

    /// One device's store and its own ID for the shared saved profile.
    private struct Device {
        let store: TVSavedAccountStore
        let id: String
    }

    /// A device signed in to the shared saved profile, as an earlier launch
    /// or build left it, or, for a new install, without it until its first
    /// capture.
    private func makeDevice(_ server: String, changedAt: Date = seededAt, pinRecord: String? = nil, isNew: Bool = false,
                            faults: KeychainFaults? = nil) throws -> Device {
        let rig = try makeRig(faults: faults)
        let viewer = account("viewer", serverID: server, pinEnabled: pinRecord == nil ? nil : true)
        if !isNew {
            try seed([viewer], activeID: viewer.id, changeDates: [viewer.id: changedAt], in: rig)
            try saveSession(Self.session("shared"), for: viewer, in: rig)
            if let pinRecord { XCTAssertTrue(rig.keychain.set(pinRecord, for: Self.pinAccount(viewer.id))) }
        }
        rig.fakes.isLoggedIn = true
        rig.fakes.servers[server] = Self.entry(server)
        let store = makeStore(rig)
        if isNew { XCTAssertTrue(store.saveCapture(viewer, session: Self.session("shared"), isSignIn: false)) }
        return Device(store: store, id: viewer.id)
    }

    /// Two devices signed in to the same saved profile, last changed at the
    /// same time.
    private func makeTwoDevices(tvFaults: KeychainFaults? = nil) throws -> (phone: Device, tv: Device) {
        let server = Self.siloServerID()
        return (try makeDevice(server), try makeDevice(server, faults: tvFaults))
    }

    /// Lets the clock move on, so changes made in turn have dates in order.
    private func pause() async throws {
        try await Task.sleep(for: .milliseconds(5))
    }

    /// A routine capture of the device's live session.
    private func capture(_ device: Device, session: TVSavedAccountSession) throws {
        let viewer = try XCTUnwrap(device.store.activeAccount)
        XCTAssertTrue(device.store.saveCapture(viewer, session: session, isSignIn: false))
    }

    /// One sync's import and upload, with the vault stored as iCloud keeps it.
    private func sync(_ device: Device, _ vault: inout VividCloudAccountVault) async throws {
        _ = await device.store.applyCloudVault(vault)
        VividCloudAccountSync.mergeLocalProfiles(device.store.uploadableCloudSnapshot(), into: &vault, resurrections: [:])
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        decoder.dateDecodingStrategy = .millisecondsSince1970
        vault = try decoder.decode(VividCloudAccountVault.self, from: try encoder.encode(vault))
    }

    /// Writes the saved list as an earlier launch left it. Every profile is
    /// dated `seededAt` unless `changeDates` says otherwise.
    private func seed(_ accounts: [TVSavedAccount], activeID: String? = nil, changeDates: [String: Date]? = nil,
                      in rig: Rig) throws {
        let dates = changeDates ?? Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Self.seededAt) })
        rig.defaults.set(try JSONEncoder().encode(accounts), forKey: SharedStorage.savedAccountsKey)
        rig.defaults.set(try JSONEncoder().encode(dates), forKey: Self.changeDatesKey)
        if let activeID { rig.defaults.set(activeID, forKey: SharedStorage.activeSavedAccountKey) }
    }

    private func saveSession(_ session: TVSavedAccountSession, for account: TVSavedAccount, in rig: Rig) throws {
        let json = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
        XCTAssertTrue(rig.keychain.set(json, for: Self.sessionAccount(account.id)))
    }

    private func savedChangeDates(_ rig: Rig) throws -> [String: Date] {
        let data = try XCTUnwrap(rig.defaults.data(forKey: Self.changeDatesKey))
        return try JSONDecoder().decode([String: Date].self, from: data)
    }

    /// A profile's PIN record as the Keychain holds it.
    private func pinRecord(for id: String, in rig: Rig) throws -> [String: Any] {
        let raw = try XCTUnwrap(rig.keychain.get(Self.pinAccount(id)))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    /// Moves a block's end into the past, as if its 30 seconds had gone by.
    private func endBlock(for id: String, in rig: Rig) throws {
        var record = try pinRecord(for: id, in: rig)
        XCTAssertNotNil(record["blockedUntil"], "the profile is not blocked")
        record["blockedUntil"] = Date().addingTimeInterval(-1).timeIntervalSinceReferenceDate
        let json = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        XCTAssertTrue(rig.keychain.set(json, for: Self.pinAccount(id)))
    }

    /// Waits for the sync requests the store makes in tasks of its own.
    private func waitForSynchronize(_ count: Int, _ rig: Rig, file: StaticString = #filePath, line: UInt = #line) async {
        var turns = 0
        while rig.fakes.synchronizeCount < count, turns < 200 {
            try? await Task.sleep(for: .milliseconds(5))
            turns += 1
        }
        XCTAssertEqual(rig.fakes.synchronizeCount, count, "iCloud sync requests", file: file, line: line)
    }

    /// Gives a task the store might have started time to run, before
    /// checking that it didn't.
    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func account(
        _ name: String,
        serverID: String,
        userID: String = "1",
        profile: UserProfile? = nil,
        requiresLogin: Bool = false,
        pinEnabled: Bool? = nil,
        siloProfileID: String? = nil,
        isAdmin: Bool? = nil
    ) -> TVSavedAccount {
        TVSavedAccount(id: "\(name)-\(UUID().uuidString)", serverID: serverID, userID: userID, username: name,
                       profile: profile, requiresLogin: requiresLogin, pinEnabled: pinEnabled,
                       siloProfileID: siloProfileID, isAdmin: isAdmin)
    }

    /// The same sign-in as another device saved it, under that device's ID.
    private func copyFromAnotherDevice(of account: TVSavedAccount, username: String? = nil,
                                       requiresLogin: Bool = false, serverName: String? = nil) -> TVSavedAccount {
        TVSavedAccount(id: "other-device-\(UUID().uuidString)", serverID: account.serverID, userID: account.userID,
                       username: username ?? account.username, profile: account.profile, requiresLogin: requiresLogin,
                       siloProfileID: account.siloProfileID, serverName: serverName)
    }

    /// A made-up Silo server ID: one without an Emby or Jellyfin prefix.
    private static func siloServerID() -> String {
        "silo-\(UUID().uuidString.lowercased())"
    }

    private static func entry(_ serverID: String) -> ServerEntry {
        ServerEntry(id: serverID, url: "https://\(serverID).example.invalid", fetchedName: nil,
                    lastUsedAt: Date(timeIntervalSinceReferenceDate: 0))
    }

    private static func session(_ name: String) -> TVSavedAccountSession {
        TVSavedAccountSession(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", profile: nil, profileToken: nil)
    }

    private static func profile(_ id: String, isPrimary: Bool = false) -> UserProfile {
        UserProfile(id: id, name: id, avatarEmoji: nil, hasPin: false, isChild: false, isPrimary: isPrimary)
    }

    private static func identity(_ account: TVSavedAccount) -> String {
        VividCloudAccountIdentity.key(for: account)
    }

    private static func envelope(_ account: TVSavedAccount, session: TVSavedAccountSession?, changedAt: Date,
                                 pinRecord: String? = nil) -> VividCloudAccountEnvelope {
        VividCloudAccountEnvelope(account: account, session: session, server: entry(account.serverID),
                                  pinRecord: pinRecord, updatedAt: changedAt)
    }

    /// A merged vault holding `envelopes` under their own identities, with a
    /// deletion for each of `deleting`.
    private static func vault(_ envelopes: [VividCloudAccountEnvelope],
                              deleting: [TVSavedAccount] = []) -> VividCloudAccountVault {
        var vault = VividCloudAccountVault()
        for envelope in envelopes { vault.accounts[identity(envelope.account)] = envelope }
        for account in deleting { vault.tombstones[identity(account)] = VividCloudAccountTombstone(deletedAt: later) }
        return vault
    }

    /// Removes every item the test stored under its own service name.
    private nonisolated static func deleteKeychainItems(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private struct SavedAccountStoreTestFailure: Error {}

/// Makes Keychain refuse to read or delete chosen items, as it does while
/// the device is locked. Every other call reaches the real Keychain.
private final class KeychainFaults: @unchecked Sendable {
    private let lock = NSLock()
    private var unreadable: Set<String> = []
    private var undeletable: Set<String> = []
    private var nextFailure: String?

    func failNextRead(_ account: String) {
        lock.withLock { nextFailure = account }
    }

    var reads: Set<String> {
        get { lock.withLock { unreadable } }
        set { lock.withLock { unreadable = newValue } }
    }

    var deletes: Set<String> {
        get { lock.withLock { undeletable } }
        set { lock.withLock { undeletable = newValue } }
    }

    private func shouldFailRead(_ account: String) -> Bool {
        lock.withLock {
            if nextFailure == account { nextFailure = nil; return true }
            return unreadable.contains(account)
        }
    }

    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        if let account = query[kSecAttrAccount as String] as? String, shouldFailRead(account) {
            return (errSecInteractionNotAllowed, nil)
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    func remove(_ query: [String: Any]) -> OSStatus {
        if let account = query[kSecAttrAccount as String] as? String, deletes.contains(account) {
            return errSecInteractionNotAllowed
        }
        return SecItemDelete(query as CFDictionary)
    }
}

/// Stands in for every shared service the store calls, and notes each call.
/// Nothing here reaches the server registry, the live session, the launch
/// preferences, iCloud sync or the caches on the device.
@MainActor
private final class SavedAccountStoreFakes {
    var activeServerID: String?
    var liveUserIDs: [String: String] = [:]
    var servers: [String: ServerEntry] = [:]
    var savesServers = true
    /// Servers a restore request puts back, as Apple TV does from the
    /// address in a server's ID.
    var restorableServers: [String: ServerEntry] = [:]
    var restoreRequests: [String] = []
    var adoptedAddresses: [ServerEntry] = []
    var removedServerIDs: [String] = []
    var isLoggedIn = false
    var signOutCount = 0
    /// Runs inside the sign-out, which can wait for its server.
    var whileSigningOut: (@MainActor () -> Void)?
    var restoreFails = false
    var restored: [(accessToken: String, serverID: String, accountID: String)] = []
    /// Runs inside the restore, so a test can see the store's state while
    /// the session is being restored.
    var whileRestoring: (@MainActor () -> Void)?
    var launchBehaviorResets = 0
    var signedInAfterDeletion: Set<String> = []
    var explicitAuthentications: [TVSavedAccount] = []
    var synchronizeCount = 0
    var localDataDeletions: [String] = []
    var localDataDeletionFails = false
    var duringCleanup: (() -> Void)?
    var pendingDeletions: [String: VividCloudAccountTombstone] = [:]
    var savedProfileChangeNotices = 0

    var collaborators: TVSavedAccountStore.Collaborators {
        TVSavedAccountStore.Collaborators(
            activeServerID: { self.activeServerID },
            liveUserID: { self.liveUserIDs[$0] },
            serverEntry: { self.servers[$0] },
            saveServer: { entry in
                guard self.savesServers else { return nil }
                self.servers[entry.id] = entry
                return entry
            },
            restoreServer: { serverID in
                self.restoreRequests.append(serverID)
                if let entry = self.restorableServers[serverID] { self.servers[serverID] = entry }
            },
            adoptNewerAddresses: { self.adoptedAddresses.append($0) },
            removeServer: { serverID in
                self.removedServerIDs.append(serverID)
                self.servers[serverID] = nil
                return true
            },
            isLoggedIn: { self.isLoggedIn },
            signOut: {
                self.whileSigningOut?()
                self.signOutCount += 1
                return true
            },
            restoreSession: { session, serverID, accountID in
                self.whileRestoring?()
                if self.restoreFails { throw SavedAccountStoreTestFailure() }
                self.restored.append((session.accessToken, serverID, accountID))
            },
            resetLaunchBehavior: { self.launchBehaviorResets += 1 },
            signedInAfterDeletion: { identity, _ in self.signedInAfterDeletion.contains(identity) },
            pendingProfileDeletions: { self.pendingDeletions },
            noteExplicitAuthentication: { self.explicitAuthentications.append($0) },
            synchronize: { self.synchronizeCount += 1 },
            deleteLocalData: { account in
                self.localDataDeletions.append(account.id)
                self.duringCleanup?()
                if self.localDataDeletionFails { throw SavedAccountStoreTestFailure() }
            },
            savedProfilesDidChange: { self.savedProfileChangeNotices += 1 }
        )
    }
}
