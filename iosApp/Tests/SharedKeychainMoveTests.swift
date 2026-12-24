import Security
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Staying signed in after an update: a sign-in an older version saved in
/// another access group moves to the shared one and is still there afterwards,
/// and signing out leaves no copy behind.
///
/// Everything runs over a Keychain held in memory, so no test reaches the
/// device's own items.
final class SharedKeychainMoveTests: XCTestCase {
    private let account = SharedStorage.accessTokenAccount(for: "server-a")
    private let pin = SharedStorage.savedProfilePINAccount(for: "account-a")

    // MARK: Moving

    func testAMovedSignInIsStillThereAtTheNextRead() throws {
        for group in [FakeKeychain.appID, FakeKeychain.appGroup] {
            let fake = FakeKeychain()
            fake.put("saved", account, in: group)
            let keychain = fake.keychain()

            XCTAssertEqual(try keychain.getChecked(account), "saved")
            XCTAssertEqual(fake.value(account, in: FakeKeychain.shared), "saved", group)
            XCTAssertNil(fake.value(account, in: group), group)
            XCTAssertEqual(try keychain.getChecked(account), "saved", group)
        }
    }

    /// Another process can finish the move between the two reads, so the read
    /// without a group finds the item already in the shared group.
    func testAnItemAlreadyInTheSharedGroupIsLeftThere() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.shared)
        fake.missesNextSharedRead = true
        let keychain = fake.keychain()

        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(fake.deletes, 0)
    }

    /// The other process then signs out, or saves a newer sign-in, before this
    /// read finishes.
    func testAChangeMadeAfterAnotherProcessMovedTheItemIsKept() throws {
        for change in [nil, "newer"] {
            let fake = FakeKeychain()
            fake.put("saved", account, in: FakeKeychain.shared)
            fake.missesNextSharedRead = true
            fake.afterOlderRead = { fake.put(change, self.account, in: FakeKeychain.shared) }

            XCTAssertEqual(try fake.keychain().getChecked(account), "saved")
            XCTAssertEqual(fake.value(account, in: FakeKeychain.shared), change)
        }
    }

    func testAMoveNeverReplacesANewerSignIn() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.appID)
        fake.afterOlderRead = { fake.put("newer", self.account, in: FakeKeychain.shared) }

        XCTAssertEqual(try fake.keychain().getChecked(account), "newer")
        XCTAssertEqual(fake.value(account, in: FakeKeychain.shared), "newer")
    }

    /// Another process signs out, or removes the PIN, between the read of the
    /// old copy and the move.
    func testAnItemDeletedDuringTheMoveStaysDeleted() throws {
        for name in [account, pin] {
            let fake = FakeKeychain()
            fake.put("saved", name, in: FakeKeychain.appID)
            fake.afterOlderRead = { XCTAssertTrue(fake.keychain().delete(name)) }

            XCTAssertNil(try fake.keychain().getChecked(name))
            XCTAssertNil(fake.value(name, in: FakeKeychain.shared))
            XCTAssertNil(try fake.keychain().getChecked(name))
        }
    }

    func testAnOldCopyWhoseGroupIsUnknownIsLeftAlone() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.appID)
        fake.reportsGroups = false
        let keychain = fake.keychain()

        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(fake.value(account, in: FakeKeychain.appID), "saved")
        XCTAssertNil(fake.value(account, in: FakeKeychain.shared))
        XCTAssertEqual(fake.deletes, 0)
    }

    func testAnItemThatCannotBeReadOrMovedStaysWhereItIs() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.appID)
        let keychain = fake.keychain()

        // Locked at the first read, then only when the older groups are read.
        for lockedReads in [Set([0]), Set([1])] {
            fake.beginLockedReads(lockedReads)
            XCTAssertThrowsError(try keychain.getChecked(account)) {
                XCTAssertEqual($0 as? KeychainReadFailure, KeychainReadFailure(status: errSecInteractionNotAllowed))
            }
            XCTAssertNil(fake.value(account, in: FakeKeychain.shared))
        }
        fake.beginLockedReads([])

        fake.writeStatus = errSecInteractionNotAllowed
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertNil(fake.value(account, in: FakeKeychain.shared))
        XCTAssertEqual(fake.value(account, in: FakeKeychain.appID), "saved")
        XCTAssertEqual(fake.deletes, 0)
    }

    /// Vivid had the value before it moved, so a Keychain that fails at the
    /// check afterwards can't make a saved PIN look like no PIN.
    func testAFailedCheckAfterTheMoveStillGivesTheValue() throws {
        for name in [account, pin] {
            let fake = FakeKeychain()
            fake.put("saved", name, in: FakeKeychain.appID)
            // The shared group, the older copy, then the shared group again.
            fake.beginLockedReads([2])

            XCTAssertEqual(try fake.keychain().getChecked(name), "saved")
            XCTAssertEqual(fake.value(name, in: FakeKeychain.shared), "saved")
        }
    }

    // MARK: Deleting

    func testADeletedItemDoesNotComeBackFromAnOldCopy() throws {
        for name in [account, pin] {
            // Left by a move that couldn't tell the old group.
            let moved = FakeKeychain()
            moved.put("saved", name, in: FakeKeychain.appID)
            moved.reportsGroups = false
            XCTAssertEqual(try moved.keychain().getChecked(name), "saved")
            XCTAssertTrue(moved.keychain().delete(name))
            XCTAssertNil(try moved.keychain().getChecked(name))

            // Never read, because a newer value was saved over it.
            let replaced = FakeKeychain()
            replaced.put("old", name, in: FakeKeychain.appID)
            XCTAssertTrue(replaced.keychain().set("new", for: name))
            XCTAssertEqual(try replaced.keychain().getChecked(name), "new")
            XCTAssertTrue(replaced.keychain().delete(name))
            XCTAssertNil(try replaced.keychain().getChecked(name))
        }
    }

    func testADeleteLeavesOtherItemsAlone() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.shared)
        fake.put("other", pin, in: FakeKeychain.shared)
        XCTAssertTrue(fake.keychain().delete(account))
        XCTAssertEqual(try fake.keychain().getChecked(pin), "other")
    }

    /// A caller that notes a failed delete recognises the item by the value it
    /// read, so an older value must not take its place.
    func testAFailedDeleteKeepsTheCurrentCopyForARetry() throws {
        let fake = FakeKeychain()
        fake.put("old", account, in: FakeKeychain.appID)
        fake.put("new", account, in: FakeKeychain.shared)
        let keychain = fake.keychain()

        fake.refusesDeletes = true
        XCTAssertFalse(keychain.delete(account))
        XCTAssertEqual(try keychain.getChecked(account), "new")

        fake.refusesDeletes = false
        XCTAssertTrue(keychain.delete(account))
        XCTAssertNil(try keychain.getChecked(account))
    }

    /// Callers such as removing a PIN change their own records only after a
    /// delete succeeds, so it can't report a failure once the item is gone.
    func testADeleteIsOneOperationThatCannotFailHalfway() throws {
        for name in [account, pin] {
            let fake = FakeKeychain()
            fake.put("old", name, in: FakeKeychain.appID)
            fake.put("new", name, in: FakeKeychain.shared)
            fake.failsDeletesAfterTheFirst = true
            let keychain = fake.keychain()

            XCTAssertTrue(keychain.delete(name))
            XCTAssertNil(try keychain.getChecked(name))
            XCTAssertEqual(fake.deleteCalls, 1)
        }
    }

    // MARK: Other places

    func testTheAppLocalFallbackKeepsAndDeletesItsItem() throws {
        let fake = FakeKeychain()
        fake.groups = [FakeKeychain.appID]
        let keychain = fake.keychain(allowsAppLocalFallback: true)

        XCTAssertTrue(keychain.set("saved", for: account))
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(fake.value(account, in: FakeKeychain.appID), "saved")
        XCTAssertTrue(keychain.delete(account))
        XCTAssertNil(try keychain.getChecked(account))
        // Without the fallback, a group the app can't use is still a failure,
        // and nothing is removed.
        fake.put("saved", account, in: FakeKeychain.appID)
        XCTAssertFalse(fake.keychain().delete(account))
        XCTAssertEqual(fake.value(account, in: FakeKeychain.appID), "saved")
    }

    #if os(tvOS)
    func testAnItemMovesToTheDeviceWideKeychainAndStays() throws {
        for group in [FakeKeychain.shared, FakeKeychain.appID] {
            let fake = FakeKeychain()
            fake.put("saved", account, in: group)
            let keychain = fake.keychain(audience: .userIndependent, usesUserIndependentKeychain: true)

            XCTAssertEqual(try keychain.getChecked(account), "saved")
            XCTAssertEqual(try keychain.getChecked(account), "saved", group)
            XCTAssertEqual(fake.value(account, in: FakeKeychain.shared, deviceWide: true), "saved", group)
            XCTAssertNil(try fake.keychain().getChecked(account), group)
        }
    }

    /// Without the device-wide Keychain, both audiences are the same place.
    func testAMovedItemStaysWithoutTheDeviceWideKeychain() throws {
        let fake = FakeKeychain()
        fake.put("saved", account, in: FakeKeychain.appID)
        let keychain = fake.keychain(audience: .userIndependent)

        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertEqual(try keychain.getChecked(account), "saved")
        XCTAssertNil(fake.value(account, in: FakeKeychain.appID))
    }
    #endif
}

/// A Keychain in memory that treats access groups as Apple documents them: a
/// query that names no group reads, updates and deletes across every group the
/// app can use, and a new item goes to the first one.
private final class FakeKeychain {
    private struct Place: Hashable {
        let deviceWide: Bool
        let group: String
        let account: String
    }

    static let shared = "TEST.com.blurbery.vivid.shared"
    static let appID = "TEST.com.blurbery.vivid.older"
    static let appGroup = "group.com.blurbery.vivid.test"

    /// The app's groups, in the system's order.
    var groups = [shared, appID, appGroup]
    var reportsGroups = true
    var missesNextSharedRead = false
    /// Runs once, as another process would, after an older copy is read.
    var afterOlderRead: (() -> Void)?
    var refusesDeletes = false
    var failsDeletesAfterTheFirst = false
    var writeStatus = errSecSuccess
    private(set) var deletes = 0
    private(set) var deleteCalls = 0
    private var items: [Place: Data] = [:]
    private var reads = 0
    private var lockedReads: Set<Int> = []

    func keychain(audience: KeychainAudience = .currentUser, usesUserIndependentKeychain: Bool = false,
                  allowsAppLocalFallback: Bool = false) -> SharedKeychain {
        SharedKeychain(
            service: "shared-keychain-move-tests", accessGroup: Self.shared, audience: audience,
            usesUserIndependentKeychain: usesUserIndependentKeychain, allowsAppLocalFallback: allowsAppLocalFallback,
            addItem: { self.matches($0).isEmpty ? self.write($0) : errSecDuplicateItem },
            moveItem: { self.move($0, $1) },
            readAttributes: { query in
                let found = self.read(query)
                self.afterOlderRead?()
                self.afterOlderRead = nil
                return found
            },
            readItem: { query in
                let (status, item) = self.read(query)
                return (status, item?[kSecValueData as String] as? Data)
            },
            removeItem: { self.remove($0) },
            writeItem: { self.write($0) }
        )
    }

    func put(_ value: String?, _ account: String, in group: String) {
        items[Place(deviceWide: false, group: group, account: account)] = value.map { Data($0.utf8) }
    }

    func value(_ account: String, in group: String, deviceWide: Bool = false) -> String? {
        items[Place(deviceWide: deviceWide, group: group, account: account)].map { String(decoding: $0, as: UTF8.self) }
    }

    /// Counts reads from zero again and answers these as a locked Keychain.
    func beginLockedReads(_ indexes: Set<Int>) {
        reads = 0
        lockedReads = indexes
    }

    private func read(_ query: [String: Any]) -> (OSStatus, [String: Any]?) {
        defer { reads += 1 }
        if lockedReads.contains(reads) { return (errSecInteractionNotAllowed, nil) }
        guard isAllowed(query) else { return (errSecMissingEntitlement, nil) }
        if missesNextSharedRead, group(query) == Self.shared {
            missesNextSharedRead = false
            return (errSecItemNotFound, nil)
        }
        guard let place = matches(query).first, let data = items[place] else { return (errSecItemNotFound, nil) }
        var item: [String: Any] = [kSecValueData as String: data]
        if reportsGroups { item[kSecAttrAccessGroup as String] = place.group }
        return (errSecSuccess, item)
    }

    private func remove(_ query: [String: Any]) -> OSStatus {
        deleteCalls += 1
        if failsDeletesAfterTheFirst, deleteCalls > 1 { return errSecNotAvailable }
        guard isAllowed(query) else { return errSecMissingEntitlement }
        if refusesDeletes { return errSecInteractionNotAllowed }
        let found = matches(query)
        guard !found.isEmpty else { return errSecItemNotFound }
        deletes += 1
        for place in found { items[place] = nil }
        return errSecSuccess
    }

    private func write(_ query: [String: Any]) -> OSStatus {
        guard isAllowed(query) else { return errSecMissingEntitlement }
        guard writeStatus == errSecSuccess else { return writeStatus }
        let found = matches(query)
        let places = found.isEmpty ? Array(places(query).prefix(1)) : found
        for place in places { items[place] = query[kSecValueData as String] as? Data }
        return errSecSuccess
    }

    /// An update that changes the group moves the item, and fails when the
    /// other group already has one.
    private func move(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        guard writeStatus == errSecSuccess else { return writeStatus }
        guard let old = matches(query).first, let group = group(changes) else { return errSecItemNotFound }
        let new = Place(deviceWide: old.deviceWide, group: group, account: old.account)
        guard items[new] == nil else { return errSecDuplicateItem }
        items[new] = items.removeValue(forKey: old)
        return errSecSuccess
    }

    private func group(_ query: [String: Any]) -> String? {
        query[kSecAttrAccessGroup as String] as? String
    }

    /// The shared group needs an entitlement. The Keychain finds nothing in
    /// any other group the app isn't in.
    private func isAllowed(_ query: [String: Any]) -> Bool {
        group(query) != Self.shared || groups.contains(Self.shared)
    }

    private func matches(_ query: [String: Any]) -> [Place] {
        places(query).filter { items[$0] != nil }
    }

    private func places(_ query: [String: Any]) -> [Place] {
        #if os(tvOS)
        let deviceWide = query[kSecUseUserIndependentKeychain as String] as? Bool ?? false
        #else
        let deviceWide = false
        #endif
        let account = query[kSecAttrAccount as String] as? String ?? ""
        return groups.filter { group(query) == nil || $0 == group(query) }.map {
            Place(deviceWide: deviceWide, group: $0, account: account)
        }
    }
}
