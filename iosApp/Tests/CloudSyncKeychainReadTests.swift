import CryptoKit
import Security
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// How often one iCloud sync reads the Keychain for a saved profile, and
/// what it must still notice while it reads less.
///
/// Everything runs over a Keychain held in memory, so no test reaches the
/// device's own items, saved profiles or iCloud.
@MainActor
final class CloudSyncKeychainReadTests: XCTestCase {
    /// A signed-in profile without a PIN, plugin keys or anything saved by an
    /// older version. The comments give the count for a build that has both
    /// older places. It was 77 when every read searched them again.
    func testOneSyncSearchesTheOlderPlacesOncePerCredential() throws {
        let fake = FakeKeychain()
        let account = makeAccount()
        let store = try makeStore(account, fake)
        let preferences = VividCloudPreferences(keychain: fake.keychain)
        let older = FakeKeychain.olderSearches

        // The same steps, in the same order, as VividCloudAccountSync.
        let baseline = try preferences.capture(accounts: [account])
        XCTAssertEqual(fake.takeReads(), 9 + 7 * older) // 23, was 27
        let captured = try preferences.capture(accounts: [account], baseline: baseline)
        XCTAssertEqual(fake.takeReads(), 9) // was 27
        XCTAssertEqual(store.cloudSnapshot().count, 1)
        XCTAssertEqual(fake.takeReads(), 2 + older) // 4, unchanged
        XCTAssertEqual(store.uploadableCloudSnapshot().values.first?.session?.accessToken, "access")
        XCTAssertEqual(fake.takeReads(), 2 + older) // 4, unchanged
        _ = try preferences.reconcile([:], accounts: [account], captured: captured)
        XCTAssertEqual(fake.takeReads(), 5) // was 15

        // The next sync starts again and searches everywhere.
        _ = try preferences.capture(accounts: [account])
        XCTAssertEqual(fake.takeReads(), 9 + 7 * older)
    }

    func testACredentialSavedDuringASyncIsSeen() throws {
        let fake = FakeKeychain()
        let account = makeAccount()
        let preferences = VividCloudPreferences(keychain: fake.keychain)
        let names = Names(account)

        let baseline = try preferences.capture(accounts: [account])
        XCTAssertTrue(fake.keychain.set("mdblist", for: names.mdblist))
        let captured = try preferences.capture(accounts: [account], baseline: baseline)
        XCTAssertEqual(captured.entries["keychain|" + names.mdblist]?.value, Data("mdblist".utf8))

        // A Seerr sign-in saved under its old name is still moved across.
        XCTAssertTrue(fake.keychain.set("seerr", for: names.seerrAlias))
        _ = try preferences.reconcile([:], accounts: [account], captured: captured)
        XCTAssertEqual(fake.value(names.seerr), "seerr")
        XCTAssertNil(fake.value(names.seerrAlias))
    }

    func testAFailedReadIsNotTakenAsMissing() throws {
        let fake = FakeKeychain()
        let account = makeAccount()
        let preferences = VividCloudPreferences(keychain: fake.keychain)
        let names = Names(account)
        XCTAssertTrue(fake.keychain.set("subtitles", for: names.openSubtitles))
        let known = try XCTUnwrap(
            preferences.capture(accounts: [account]).entries["keychain|" + names.openSubtitles])

        // One item can't be read, and another can't be read in the older
        // group that holds it.
        fake.items[.init(group: FakeKeychain.appID, account: names.mdblist)] = Data("mdblist".utf8)
        fake.failing = [.init(group: FakeKeychain.group, account: names.openSubtitles),
                        .init(group: FakeKeychain.appID, account: names.mdblist)]
        let baseline = try preferences.capture(accounts: [account])
        XCTAssertEqual(baseline.entries["keychain|" + names.openSubtitles], known)
        XCTAssertNil(baseline.entries["keychain|" + names.mdblist])
        XCTAssertFalse(baseline.searched.contains(names.openSubtitles))
        XCTAssertFalse(baseline.searched.contains(names.mdblist))

        // The same sync finds both once they can be read.
        fake.failing = []
        let captured = try preferences.capture(accounts: [account], baseline: baseline)
        XCTAssertEqual(captured.entries["keychain|" + names.openSubtitles], known)
        XCTAssertEqual(captured.entries["keychain|" + names.mdblist]?.value, Data("mdblist".utf8))
    }

    /// Only that the next sync finds the item. Keeping its new copy is the
    /// Keychain's own job, whichever sync reads it.
    func testAnItemThatTurnsUpInAnOlderPlaceIsFoundByTheNextSync() throws {
        for place in FakeKeychain.olderGroups {
            let fake = FakeKeychain()
            let account = makeAccount()
            let preferences = VividCloudPreferences(keychain: fake.keychain)
            let names = Names(account)
            let baseline = try preferences.capture(accounts: [account])
            _ = try preferences.capture(accounts: [account], baseline: baseline)

            fake.items[.init(group: place, account: names.mdblist)] = Data("mdblist".utf8)
            fake.items[.init(group: place, account: names.seerrAlias)] = Data("seerr".utf8)
            let next = try preferences.capture(accounts: [account])

            XCTAssertEqual(next.entries["keychain|" + names.mdblist]?.value, Data("mdblist".utf8))
            XCTAssertEqual(next.entries["keychain|" + names.seerr]?.value, Data("seerr".utf8))
            XCTAssertEqual(fake.value(names.seerr), "seerr")
        }
    }

    /// An item that turns up in an older place once this sync has searched
    /// there waits for the next one, so iCloud's value is saved over it.
    func testICloudsValueWinsOverAnOlderItemThatArrivesDuringASync() throws {
        for place in FakeKeychain.olderGroups {
            let fake = FakeKeychain()
            let account = makeAccount()
            let preferences = VividCloudPreferences(keychain: fake.keychain)
            let names = Names(account)
            let name = "keychain|" + names.mdblist
            let remote = VividCloudPreference(value: Data("icloud".utf8), modifiedAt: Date(timeIntervalSince1970: 200),
                                              writer: "other")

            let baseline = try preferences.capture(accounts: [account])
            fake.items[.init(group: place, account: names.mdblist)] = Data("older".utf8)
            let captured = try preferences.capture(accounts: [account], baseline: baseline)
            XCTAssertNil(captured.entries[name])
            // Refusing the ledger stops reconcile after it saves the item and
            // before it reloads the app's shared stores, which this test must
            // not reach.
            fake.refusesLedger = true
            XCTAssertThrowsError(try preferences.reconcile([name: remote], accounts: [account], captured: captured))
            fake.refusesLedger = false

            XCTAssertEqual(fake.value(names.mdblist), "icloud")
            XCTAssertEqual(try preferences.capture(accounts: [account]).entries[name], remote)
        }
    }

    /// A disconnect in iCloud, whether or not this device already knew of it,
    /// also removes a copy that turned up in an older place during the sync.
    func testADisconnectRemovesAnOlderItemThatArrivesDuringASync() throws {
        let disconnected = VividCloudPreference(value: nil, modifiedAt: Date(timeIntervalSince1970: 200), writer: "other")
        for (place, known) in FakeKeychain.olderGroups.flatMap({ [($0, true), ($0, false)] }) {
            let fake = FakeKeychain()
            let account = makeAccount()
            let names = Names(account)
            // A new OpenSubtitles disconnect also clears the app's shared
            // memory of chosen files, so only a known one is tested.
            let keys = [names.seerr, names.mdblist] + (known ? [names.openSubtitles] : [])
            var remote = Dictionary(uniqueKeysWithValues: keys.map { ("keychain|" + $0, disconnected) })
            if known { fake.items[.init(group: FakeKeychain.group, account: FakeKeychain.ledger)] = try JSONEncoder().encode(remote) }
            let preferences = VividCloudPreferences(keychain: fake.keychain)

            let baseline = try preferences.capture(accounts: [account])
            let captured = try preferences.capture(accounts: [account], baseline: baseline)
            for key in keys { fake.items[.init(group: place, account: key)] = Data("older".utf8) }
            // As above, a refused ledger keeps this test off the shared stores.
            // The extra entry makes sure there is something to save.
            remote["setting|other"] = VividCloudPreference(value: Data("new".utf8), modifiedAt: .distantPast, writer: "other")
            fake.refusesLedger = true
            XCTAssertThrowsError(try preferences.reconcile(remote, accounts: [account], captured: captured))
            fake.refusesLedger = false

            let next = try preferences.capture(accounts: [account])
            for key in keys {
                XCTAssertFalse(fake.items.keys.contains { $0.account == key }, "\(place), known: \(known)")
                XCTAssertEqual(next.entries["keychain|" + key], disconnected, "\(place), known: \(known)")
            }
        }
    }

    // MARK: Helpers

    /// The Keychain names one saved profile's credentials use.
    @MainActor
    private struct Names {
        let seerr: String
        let seerrAlias: String
        let mdblist: String
        let openSubtitles: String

        init(_ account: TVSavedAccount) {
            let profile = account.profile?.id ?? ""
            seerr = VividCloudPreferences.credentialKey("seerr", server: account.serverID, profile: profile)
            let raw = [account.serverID, account.id, profile].joined(separator: "\u{0}")
            seerrAlias = "vivid.seerr." + SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            let scope = VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile)
            mdblist = "vivid.mdblist.key.v1." + scope
            openSubtitles = "vivid.opensubtitles.key.v1." + scope
        }
    }

    /// Made-up IDs, so nothing the device has saved matches them.
    private func makeAccount() -> TVSavedAccount {
        TVSavedAccount(
            id: "account-\(UUID().uuidString)", serverID: "silo-\(UUID().uuidString.lowercased())", userID: "1",
            username: "viewer",
            profile: UserProfile(id: "profile", name: "Viewer", avatarEmoji: nil, hasPin: false, isChild: false),
            requiresLogin: false)
    }

    private func makeStore(_ account: TVSavedAccount, _ fake: FakeKeychain) throws -> TVSavedAccountStore {
        let name = "cloud-sync-keychain-read-tests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        defaults.set(try JSONEncoder().encode([account]), forKey: SharedStorage.savedAccountsKey)
        let session = TVSavedAccountSession(accessToken: "access", refreshToken: "refresh", profile: nil, profileToken: nil)
        fake.items[.init(group: FakeKeychain.group, account: "vivid.account.\(account.id).session.v1")] =
            try JSONEncoder().encode(session)
        let server = ServerEntry(id: account.serverID, url: "https://silo.example.invalid", fetchedName: nil,
                                 lastUsedAt: Date(timeIntervalSinceReferenceDate: 0))
        return TVSavedAccountStore(defaults: defaults, keychain: fake.keychain, collaborators: .init(
            activeServerID: { nil }, liveUserID: { _ in nil }, serverEntry: { $0 == server.id ? server : nil }, saveServer: { $0 },
            restoreServer: { _ in }, adoptNewerAddresses: { _ in }, removeServer: { _ in true },
            isLoggedIn: { false }, signOut: { true }, restoreSession: { _, _, _ in }, resetLaunchBehavior: {},
            signedInAfterDeletion: { _, _ in false }, pendingProfileDeletions: { [:] },
            noteExplicitAuthentication: { _ in }, synchronize: {}, deleteLocalData: { _ in },
            savedProfilesDidChange: {}))
    }
}

/// A Keychain in memory that counts reads. As Apple documents, a query that
/// names no access group covers every group the app can use.
private final class FakeKeychain {
    struct Place: Hashable {
        let group: String
        let account: String
    }

    static let ledger = "vivid.cloud.preferences.ledger.v1"
    static let group = "TEST.com.blurbery.vivid.shared"
    /// The group older versions used. Without a team prefix, SharedKeychain
    /// looks there only through the query without a group.
    static let appID = olderGroup ?? "TEST.com.blurbery.vivid.older"
    static let olderGroups = [appID, "group.com.blurbery.vivid.test"]
    /// How many reads SharedKeychain makes for an item its own group doesn't
    /// have: one without a group, then one in the older group.
    static let olderSearches = olderGroup == nil ? 1 : 2

    private static var olderGroup: String? {
        guard let prefix = SharedStorage.legacyTeamPrefix, let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return prefix + bundleID
    }

    var items: [Place: Data] = [:]
    /// Places that answer as a locked Keychain does.
    var failing: Set<Place> = []
    var refusesLedger = false
    private var reads = 0

    var keychain: SharedKeychain {
        SharedKeychain(
            service: "cloud-sync-keychain-read-tests", accessGroup: Self.group, usesUserIndependentKeychain: false,
            allowsAppLocalFallback: false,
            readItem: { query in
                let places = Self.places(query)
                // The sync ledger is one item, however many profiles there are.
                if Self.account(query) != Self.ledger { self.reads += 1 }
                if places.contains(where: self.failing.contains) { return (errSecInteractionNotAllowed, nil) }
                guard let data = places.lazy.compactMap({ self.items[$0] }).first else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, data)
            },
            removeItem: { query in
                let found = Self.places(query).filter { self.items[$0] != nil }
                for place in found { self.items[place] = nil }
                return found.isEmpty ? errSecItemNotFound : errSecSuccess
            },
            writeItem: { query in
                if self.refusesLedger, Self.account(query) == Self.ledger { return errSecInteractionNotAllowed }
                // Vivid always names the group it writes to here.
                guard let place = Self.places(query).first else { return errSecMissingEntitlement }
                self.items[place] = query[kSecValueData as String] as? Data
                return errSecSuccess
            }
        )
    }

    /// The reads since the last call.
    func takeReads() -> Int {
        defer { reads = 0 }
        return reads
    }

    func value(_ account: String) -> String? {
        items[Place(group: Self.group, account: account)].map { String(decoding: $0, as: UTF8.self) }
    }

    private static func account(_ query: [String: Any]) -> String {
        query[kSecAttrAccount as String] as? String ?? ""
    }

    private static func places(_ query: [String: Any]) -> [Place] {
        let named = query[kSecAttrAccessGroup as String] as? String
        return ([group] + olderGroups).filter { named == nil || $0 == named }.map {
            Place(group: $0, account: account(query))
        }
    }
}
