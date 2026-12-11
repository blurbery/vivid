import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// SwiftUI reads the server registry and the profile launch preferences on
/// the main thread, so every change to them, and every save, has to happen
/// there too, including from their async methods. Code off the main thread
/// reads the registry's snapshots instead, which have to agree with it.
///
/// Each test uses its own defaults, Keychain service and server IDs. None
/// changes the shared token store's active server; removing a server or
/// signing out of one only deletes tokens there for IDs the test made up.
@MainActor
final class ServerRegistryIsolationTests: XCTestCase {
    func testRemovingAServerSavesOnTheMainThread() async throws {
        let registrySaves = ThreadLog()
        let made = makeRegistry(registrySaves: registrySaves)
        let (first, second) = (Self.uniqueID("server-a"), Self.uniqueID("server-b"))
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(first)))
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(second)))
        registrySaves.reset()

        let removed = await made.registry.remove(serverId: second)

        XCTAssertTrue(removed)
        XCTAssertNil(made.registry.entry(with: second))
        XCTAssertFalse(registrySaves.all.isEmpty)
        XCTAssertEqual(registrySaves.all.filter { !$0 }.count, 0, "a save ran off the main thread")
    }

    func testSigningOutOfAServerForgetsItsProfileOnTheMainThread() async throws {
        let launchSaves = ThreadLog()
        let made = makeRegistry(launchSaves: launchSaves)
        let server = Self.uniqueID("server-a")
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(server)))
        XCTAssertTrue(made.launchPreferences.remember(profileID: "profile-a", requiresPIN: false,
                                                      accountEpoch: "epoch-a", for: server))
        launchSaves.reset()

        await made.registry.signOut(serverId: server)

        XCTAssertNil(made.launchPreferences.rememberedProfile(for: server))
        XCTAssertFalse(launchSaves.all.isEmpty)
        XCTAssertEqual(launchSaves.all.filter { !$0 }.count, 0, "a save ran off the main thread")
    }

    func testSnapshotsFollowTheActiveServerAndItsAddress() async throws {
        let (first, second) = (Self.uniqueID("server-a"), Self.uniqueID("server-b"))
        let local = "https://local-\(first).example.com"
        let made = makeRegistry()
        XCTAssertNotNil(made.registry.addOrUpdate(ServerEntry(id: first, url: "https://\(first).example.com",
                                                              fetchedName: nil, lastUsedAt: .now, alternateURLs: [local])))
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(second)))
        XCTAssertEqual(made.registry.snapshotActiveServerURL, "")
        XCTAssertEqual(made.registry.snapshotActiveServerRoute, "")

        let registry = try reloadWithActiveServer(first, from: made)
        XCTAssertEqual(registry.activeServerId, first)
        XCTAssertEqual(registry.snapshotActiveServerURL, registry.activeServerUrl)
        XCTAssertEqual(registry.snapshotActiveServerRoute, registry.activeServerRoute)

        let moved = await registry.useAddress(local, forServerID: first)
        XCTAssertTrue(moved)
        XCTAssertEqual(registry.activeServerRoute, local)
        XCTAssertEqual(registry.snapshotActiveServerURL, registry.activeServerUrl)
        XCTAssertEqual(registry.snapshotActiveServerRoute, local)

        let removed = await registry.remove(serverId: second)
        XCTAssertTrue(removed)
        XCTAssertEqual(registry.activeServerId, first)
        XCTAssertEqual(registry.snapshotActiveServerURL, registry.activeServerUrl)
        XCTAssertEqual(registry.snapshotActiveServerRoute, local)
    }

    func testSavedStateIsWhatTheRegistryLoads() throws {
        let (first, second) = (Self.uniqueID("server-a"), Self.uniqueID("server-b"))
        let made = makeRegistry()
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(first)))
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(second)))
        let reloaded = try reloadWithActiveServer(second, from: made)

        let saved = ServerRegistry.savedState(defaults: made.defaults, keychain: made.keychain)

        XCTAssertEqual(saved.activeServerID, second)
        XCTAssertEqual(saved.activeServerID, reloaded.activeServerId)
        XCTAssertEqual(saved.entries.map(\.id), reloaded.entries.map(\.id))
        XCTAssertEqual(saved.entries.map(\.addresses), reloaded.entries.map(\.addresses))
    }

    func testSavedStateIsEmptyWithNothingSaved() {
        let made = makeRegistry()
        let saved = ServerRegistry.savedState(defaults: made.defaults, keychain: made.keychain)
        XCTAssertTrue(saved.entries.isEmpty)
        XCTAssertNil(saved.activeServerID)
    }

    #if os(tvOS)
    /// Loading finds nothing while the Keychain can't be read, rather than an
    /// older copy of the list, and the saved state the snapshots start from
    /// does the same.
    func testSavedStateFindsNothingWhileTheKeychainCantBeRead() throws {
        let server = Self.uniqueID("server-a")
        let made = makeRegistry()
        XCTAssertNotNil(made.registry.addOrUpdate(Self.entry(server)))
        // An older build's copy of the list, still in defaults.
        let older = Self.uniqueID("server-old")
        made.defaults.set(try JSONEncoder().encode(OlderSavedRegistry(activeServerId: older, entries: [Self.entry(older)])),
                          forKey: Self.olderRegistryKey)
        let locked = SharedKeychain(service: made.keychain.service, accessGroup: nil,
                                    readItem: { _ in (errSecInteractionNotAllowed, nil) })

        let saved = ServerRegistry.savedState(defaults: made.defaults, keychain: locked)
        let loaded = ServerRegistry(defaults: made.defaults, keychain: locked, launchPreferences: made.launchPreferences)

        XCTAssertTrue(saved.entries.isEmpty)
        XCTAssertNil(saved.activeServerID)
        XCTAssertTrue(loaded.entries.isEmpty)
        XCTAssertNil(loaded.activeServerId)
    }
    #endif

    // MARK: Helpers

    /// The key and shape of the registry as iPhone and iPad save it, and as
    /// older Apple TV builds did.
    private static let olderRegistryKey = "vividServerRegistry.v1"

    private struct OlderSavedRegistry: Codable {
        var activeServerId: String?
        var entries: [ServerEntry]
    }

    private static func uniqueID(_ name: String) -> String {
        "\(name)-\(UUID().uuidString.lowercased())"
    }

    private static func entry(_ id: String) -> ServerEntry {
        ServerEntry(id: id, url: "https://\(id).example.com", fetchedName: id, lastUsedAt: Date())
    }

    private struct MadeRegistry {
        let registry: ServerRegistry
        let launchPreferences: ProfileLaunchPreferences
        let defaults: SharedDefaults
        let keychain: SharedKeychain
    }

    /// A second registry over `made`'s saved list, loaded with `id` active.
    /// The active ID is written where each platform saves it, so no switch
    /// (and no change to the shared token store) is needed.
    private func reloadWithActiveServer(_ id: String, from made: MadeRegistry) throws -> ServerRegistry {
        #if os(tvOS)
        made.defaults.set(id, forKey: SharedStorage.activeServerIdKey)
        #else
        let data = try XCTUnwrap(made.defaults.data(forKey: Self.olderRegistryKey))
        var saved = try JSONDecoder().decode(OlderSavedRegistry.self, from: data)
        saved.activeServerId = id
        made.defaults.set(try JSONEncoder().encode(saved), forKey: Self.olderRegistryKey)
        #endif
        return ServerRegistry(defaults: made.defaults, keychain: made.keychain, launchPreferences: made.launchPreferences)
    }

    /// A registry over its own defaults suites and Keychain service, removed
    /// again when the test ends, that notes the thread each save runs on.
    private func makeRegistry(
        registrySaves: ThreadLog = ThreadLog(),
        launchSaves: ThreadLog = ThreadLog()
    ) -> MadeRegistry {
        let suiteName = "registry-isolation-tests.shared.\(UUID().uuidString)"
        let standardName = "registry-isolation-tests.standard.\(UUID().uuidString)"
        let service = "registry-isolation-tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let standard = UserDefaults(suiteName: standardName)!
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
            Self.deleteKeychainItems(service: service)
        }
        let defaults = SharedDefaults(suite: suite, standard: standard)
        let keychain = SharedKeychain(service: service, accessGroup: nil)
        let launchPreferences = ProfileLaunchPreferences(defaults: defaults, persistenceOverride: { _ in
            launchSaves.record()
            return true
        })
        let registry = ServerRegistry(
            defaults: defaults,
            keychain: keychain,
            launchPreferences: launchPreferences,
            persistenceOverride: { _, _ in
                registrySaves.record()
                return true
            }
        )
        return MadeRegistry(registry: registry, launchPreferences: launchPreferences, defaults: defaults, keychain: keychain)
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

/// Whether each recorded call ran on the main thread.
private final class ThreadLog: Sendable {
    private let values = Mutex<[Bool]>([])

    func record() {
        let isMain = Thread.isMainThread
        values.withLock { $0.append(isMain) }
    }

    func reset() {
        values.withLock { $0.removeAll() }
    }

    var all: [Bool] {
        values.withLock { $0 }
    }
}
