import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A saved server's extra addresses: how they're saved and merged, which one
/// requests use, and how saved URLs follow the address in use.
@MainActor
final class ServerAlternateAddressTests: XCTestCase {
    private let main = "https://media.example.test"
    private let local = "http://media.local:8090"
    private let vpn = "https://media.tail.example.test"

    // MARK: - Saving

    func testServerWithoutExtraAddressesEncodesExactlyAsBefore() throws {
        let original = #"{"fetchedName":"Media","id":"s","lastUsedAt":0,"url":"https:\/\/media.example.test"}"#
        let entry = try JSONDecoder().decode(ServerEntry.self, from: Data(original.utf8))
        XCTAssertNil(entry.alternateURLs)
        XCTAssertNil(entry.addressesUpdatedAt)
        XCTAssertNil(entry.remoteServerID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(entry), as: UTF8.self), original)
    }

    func testExtraAddressesTravelWithTheServer() throws {
        let entry = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: [local], addressesUpdatedAt: Date(timeIntervalSince1970: 10),
                                remoteServerID: "abc")
        let decoded = try JSONDecoder().decode(ServerEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(decoded, entry)
        XCTAssertEqual(decoded.addresses, [main, local])
    }

    func testAnUnreadableAddressListDoesNotStopTheServerLoading() throws {
        let data = Data(#"{"id":"s","lastUsedAt":0,"url":"https://a.test","alternateURLs":5,"remoteServerID":[1]}"#.utf8)
        let entry = try JSONDecoder().decode(ServerEntry.self, from: data)
        XCTAssertEqual(entry.url, "https://a.test")
        XCTAssertNil(entry.alternateURLs)
        XCTAssertNil(entry.remoteServerID)
    }

    func testAddressesSkipRepeatsOfTheMainAddress() {
        let entry = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: ["HTTPS://Media.Example.Test:443", local, "http://MEDIA.local:8090/"])
        XCTAssertEqual(entry.addresses, [main, local])
    }

    func testACopyWithoutTheListKeepsTheSavedOne() {
        let saved = ServerEntry(id: "s", url: main, fetchedName: "Media", lastUsedAt: .distantPast,
                                alternateURLs: [local], addressesUpdatedAt: Date(timeIntervalSince1970: 10),
                                remoteServerID: "abc")
        // What sign-in, setup and an older build's iCloud copy look like.
        let incoming = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: Date())
        let merged = ServerEntry.merging(incoming, over: saved)
        XCTAssertEqual(merged.alternateURLs, [local])
        XCTAssertEqual(merged.addressesUpdatedAt, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(merged.remoteServerID, "abc")
        XCTAssertEqual(merged.fetchedName, "Media")
        XCTAssertEqual(merged.lastUsedAt, incoming.lastUsedAt)
    }

    func testTheMostRecentlyChangedListWins() {
        let saved = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: [local], addressesUpdatedAt: Date(timeIntervalSince1970: 10))
        let older = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: [vpn], addressesUpdatedAt: Date(timeIntervalSince1970: 5))
        let cleared = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                  alternateURLs: [], addressesUpdatedAt: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(ServerEntry.merging(older, over: saved).alternateURLs, [local])
        XCTAssertEqual(ServerEntry.merging(cleared, over: saved).alternateURLs, [])
        XCTAssertEqual(ServerEntry.merging(saved, over: cleared).alternateURLs, [])
    }

    func testSigningInAgainKeepsTheExtraAddresses() throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: "Media", lastUsedAt: .distantPast))
        XCTAssertTrue(registry.setAlternateAddresses([local], remoteServerID: "abc", forServerID: id))

        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: Date()))
        let entry = try XCTUnwrap(registry.entry(with: id))
        XCTAssertEqual(entry.alternateURLs, [local])
        XCTAssertEqual(entry.remoteServerID, "abc")
        XCTAssertNotNil(entry.addressesUpdatedAt)
    }

    func testExtraAddressesAreTidiedAndLimited() throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        let typed = [main + "/", local + "/", "HTTP://MEDIA.LOCAL:8090", vpn, "http://10.0.0.2", "http://10.0.0.3", "http://10.0.0.4"]
        XCTAssertTrue(registry.setAlternateAddresses(typed, forServerID: id))
        XCTAssertEqual(registry.entry(with: id)?.alternateURLs, [local, vpn, "http://10.0.0.2", "http://10.0.0.3"])
        XCTAssertFalse(registry.setAlternateAddresses([local], forServerID: "missing"))
    }

    func testAnyOfAServersAddressesFindsThatServer() {
        let (registry, _) = makeRegistry()
        let siloID = ServerRegistry.serverId(for: main)
        let jellyfinID = "jellyfin:" + ServerRegistry.serverId(for: "https://jf.example.test")
        registry.addOrUpdate(ServerEntry(id: siloID, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local]))
        registry.addOrUpdate(ServerEntry(id: jellyfinID, url: "https://jf.example.test", fetchedName: nil,
                                         lastUsedAt: .distantPast))
        // Typing the home address on a device that only has the server's
        // main address saved still signs in to that server.
        XCTAssertEqual(registry.savedServer(atAddress: "HTTP://Media.Local:8090/", provider: .silo)?.id, siloID)
        XCTAssertEqual(registry.savedServer(atAddress: main, provider: .silo)?.id, siloID)
        XCTAssertNil(registry.savedServer(atAddress: local, provider: .jellyfin))
        XCTAssertEqual(registry.savedServer(atAddress: "https://jf.example.test", provider: .jellyfin)?.id, jellyfinID)
        XCTAssertNil(registry.savedServer(atAddress: vpn, provider: .silo))
    }

    // MARK: - The address in use

    func testRequestsUseTheChosenAddressUntilItIsRemoved() async throws {
        let made = makeRegistryWithDefaults()
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let registry = made.0
        let defaults = made.1
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        registry.setAlternateAddresses([local], forServerID: id)
        let entry = try XCTUnwrap(registry.entry(with: id))
        XCTAssertEqual(registry.route(for: entry), main)

        let moved = await registry.useAddress("HTTP://MEDIA.LOCAL:8090/", forServerID: id)
        XCTAssertTrue(moved)
        XCTAssertEqual(registry.route(forServerID: id), local)
        // The server keeps its identity; only where requests go changes.
        XCTAssertEqual(registry.entry(with: id)?.id, id)
        // A server that isn't active only has its choice saved.
        XCTAssertNil(defaults.string(forKey: SharedStorage.serverUrlKey))

        registry.setAlternateAddresses([], forServerID: id)
        XCTAssertEqual(registry.route(forServerID: id), main)
    }

    func testAnAddressThatIsNotTheServersIsRefused() async {
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        let moved = await registry.useAddress(local, forServerID: id)
        XCTAssertFalse(moved)
        XCTAssertEqual(registry.route(forServerID: id), main)
    }

    // MARK: - Saved URLs

    func testSavedURLsMoveOntoTheAddressInUse() throws {
        let addresses = [main, "http://media.local:8090/silo", vpn]
        func rebase(_ string: String, onto route: String) -> String {
            ServerRegistry.rebase(URL(string: string)!, from: addresses, onto: route).absoluteString
        }
        XCTAssertEqual(rebase("https://media.example.test/api/v1/images/1.jpg?w=300", onto: "http://media.local:8090/silo"),
                       "http://media.local:8090/silo/api/v1/images/1.jpg?w=300")
        XCTAssertEqual(rebase("https://MEDIA.example.test:443/Items/1/Images/Primary", onto: vpn),
                       "https://media.tail.example.test/Items/1/Images/Primary")
        XCTAssertEqual(rebase("http://media.local:8090/silo/a.jpg", onto: main), "https://media.example.test/a.jpg")
        // Not under the address's path, another host or already on the route.
        XCTAssertEqual(rebase("http://media.local:8090/other/a.jpg", onto: main), "http://media.local:8090/other/a.jpg")
        XCTAssertEqual(rebase("http://media.local:8090/silos/a.jpg", onto: main), "http://media.local:8090/silos/a.jpg")
        XCTAssertEqual(rebase("https://cdn.example.test/a.jpg", onto: vpn), "https://cdn.example.test/a.jpg")
        XCTAssertEqual(rebase("https://media.example.test/a.jpg", onto: main), "https://media.example.test/a.jpg")
        XCTAssertEqual(rebase("http://media.example.test/a.jpg", onto: vpn), "http://media.example.test/a.jpg")
    }

    // MARK: - Choosing an address

    func testKeepsTheCurrentAddressWhileItAnswers() {
        var decision = ServerRouteDecision(addresses: [main, local], current: main, expectedRemoteID: "abc")
        XCTAssertEqual(decision.record(.answered(remoteServerID: "abc"), for: local), .wait)
        XCTAssertEqual(decision.record(.answered(remoteServerID: "abc"), for: main), .use(main))
    }

    func testMovesWhenTheCurrentAddressStopsAnswering() {
        var decision = ServerRouteDecision(addresses: [main, local], current: main, expectedRemoteID: "abc")
        XCTAssertEqual(decision.record(.answered(remoteServerID: "abc"), for: local), .wait)
        XCTAssertEqual(decision.record(.unreachable, for: main), .use(local))
    }

    func testWithoutACurrentAddressTheFirstAnswerWins() {
        var decision = ServerRouteDecision(addresses: [main, local, vpn], current: nil, expectedRemoteID: "abc")
        XCTAssertEqual(decision.record(.unreachable, for: main), .wait)
        XCTAssertEqual(decision.record(.answered(remoteServerID: "abc"), for: vpn), .use(vpn))
    }

    func testAnAddressReachingAnotherServerIsSkipped() {
        var decision = ServerRouteDecision(addresses: [main, local], current: nil, expectedRemoteID: "abc")
        XCTAssertEqual(decision.record(.answered(remoteServerID: "other"), for: local), .wait)
        XCTAssertEqual(decision.record(.unreachable, for: main), .none)
    }

    func testWithoutASavedIdentityTheMainAddressDecides() {
        var decision = ServerRouteDecision(addresses: [main, local], current: nil, expectedRemoteID: nil)
        XCTAssertEqual(decision.record(.answered(remoteServerID: "other"), for: local), .wait)
        XCTAssertEqual(decision.record(.answered(remoteServerID: "abc"), for: main), .use(main))

        // A main address that doesn't answer can't say which server counts,
        // so an unknown server isn't moved to another address.
        var unknown = ServerRouteDecision(addresses: [main, local], current: nil, expectedRemoteID: nil)
        XCTAssertEqual(unknown.record(.answered(remoteServerID: "abc"), for: local), .wait)
        XCTAssertEqual(unknown.record(.unreachable, for: main), .none)
    }

    func testAnAddressReportingNoIdentityIsRefusedOnceOneIsKnown() {
        // It could be anything answering at that address, such as another
        // device at the same local address on a different network.
        var decision = ServerRouteDecision(addresses: [main, local], current: nil, expectedRemoteID: "abc")
        XCTAssertEqual(decision.record(.answered(remoteServerID: nil), for: local), .wait)
        XCTAssertEqual(decision.record(.unreachable, for: main), .none)
    }

    func testAServerThatNeverReportedAnIdentityStillCounts() {
        var decision = ServerRouteDecision(addresses: [main, local], current: nil, expectedRemoteID: nil)
        XCTAssertEqual(decision.record(.answered(remoteServerID: nil), for: local), .wait)
        XCTAssertEqual(decision.record(.answered(remoteServerID: nil), for: main), .use(local))
    }

    // MARK: - Adding addresses

    func testAnAddedAddressIsSavedInTheFormThatAnswered() async throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        let main = self.main
        let coordinator = makeCoordinator(registry) { address in
            switch address {
            case main, "http://media.local", "http://media.local:8090": return .answered(remoteServerID: "abc")
            default: return .unreachable
            }
        }
        let added = await coordinator.addAddress("  Media.Local  ", toServerID: id)
        XCTAssertEqual(added, .success("http://media.local"))
        let entry = try XCTUnwrap(registry.entry(with: id))
        XCTAssertEqual(entry.alternateURLs, ["http://media.local"])
        XCTAssertEqual(entry.remoteServerID, "abc")
        let again = await coordinator.addAddress("http://MEDIA.local", toServerID: id)
        XCTAssertEqual(again, .failure(.alreadyAdded))
    }

    func testAnAddressIsOnlyAddedWhenItReachesTheSameServer() async {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         remoteServerID: "abc"))
        let coordinator = makeCoordinator(registry) { address in
            switch address {
            case "https://elsewhere.example.test": return .answered(remoteServerID: "other")
            case "https://unnamed.example.test": return .answered(remoteServerID: nil)
            default: return .unreachable
            }
        }
        let different = await coordinator.addAddress("elsewhere.example.test", toServerID: id)
        XCTAssertEqual(different, .failure(.differentServer))
        let unnamed = await coordinator.addAddress("unnamed.example.test", toServerID: id)
        XCTAssertEqual(unnamed, .failure(.differentServer))
        let unreachable = await coordinator.addAddress("nobody.example.test", toServerID: id)
        XCTAssertEqual(unreachable, .failure(.unreachable))
        let invalid = await coordinator.addAddress("  /  ", toServerID: id)
        XCTAssertEqual(invalid, .failure(.invalid))
        let own = await coordinator.addAddress("https://Media.Example.Test/", toServerID: id)
        XCTAssertEqual(own, .failure(.alreadyAdded))
        XCTAssertNil(registry.entry(with: id)?.alternateURLs)
    }

    func testChoosingAnAddressLearnsTheMainAddressIdentity() async throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local]))
        let main = self.main
        let coordinator = makeCoordinator(registry) { address in
            address == main ? .answered(remoteServerID: "abc") : .unreachable
        }
        let entry = try XCTUnwrap(registry.entry(with: id))
        let chosen = await coordinator.chooseAddress(for: entry, current: nil)
        XCTAssertEqual(chosen, main)
        XCTAssertEqual(registry.entry(with: id)?.remoteServerID, "abc")
    }

    func testKeepingTheCurrentAddressOnlyAsksThatAddress() async throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local, vpn], remoteServerID: "abc"))
        let asked = AskedAddresses()
        let coordinator = makeCoordinator(registry) { address in
            asked.add(address)
            return .answered(remoteServerID: "abc")
        }
        let entry = try XCTUnwrap(registry.entry(with: id))
        let kept = await coordinator.chooseAddress(for: entry, current: local)
        XCTAssertEqual(kept, local)
        XCTAssertEqual(asked.all, [local])
    }

    func testACheckAskedForWhileAnotherRunsFollowsInItsOwnMode() async throws {
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local], remoteServerID: "abc"))
        let switched = await registry.switchTo(serverId: id)
        XCTAssertTrue(switched)
        let asked = AskedAddresses()
        let gate = Gate()
        let main = self.main
        let coordinator = ServerRouteCoordinator(registry: registry, probe: { address, _ in
            asked.add(address)
            await gate.wait()
            return address == main ? .answered(remoteServerID: "abc") : .unreachable
        }, addressesChanged: { _ in })

        // A keep-current check is running, held at the main address.
        let running = Task { await coordinator.checkActiveServer(mode: .keepCurrent) }
        try await waitUntil { !asked.all.isEmpty }
        // Launch's check arrives meanwhile and waits for it.
        let launch = Task { await coordinator.checkActiveServer(mode: .fastest) }
        try await waitUntil { coordinator.checksWaiting == 1 }
        XCTAssertEqual(asked.all, [main])
        gate.open()
        await running.value
        await launch.value

        // The launch check ran after the first one, asking every address.
        XCTAssertEqual(asked.all.filter { $0 == main }.count, 2)
        XCTAssertTrue(asked.all.contains(local))
        XCTAssertEqual(coordinator.checksWaiting, 0)
        XCTAssertEqual(registry.activeServerRoute, main)
    }

    func testRemovingTheAddressInUseGoesBackToTheMainAddress() async throws {
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local, vpn], remoteServerID: "abc"))
        let moved = await registry.useAddress(local, forServerID: id)
        XCTAssertTrue(moved)
        let vpn = self.vpn
        var changed: [String] = []
        let coordinator = ServerRouteCoordinator(registry: registry, probe: { address, _ in
            address == vpn ? .answered(remoteServerID: "abc") : .unreachable
        }, addressesChanged: { changed.append($0) })
        let removed = await coordinator.removeAddress(local, fromServerID: id)
        XCTAssertTrue(removed)
        XCTAssertEqual(registry.entry(with: id)?.alternateURLs, [vpn])
        // The main address doesn't answer here, so it moves on to one that does.
        XCTAssertEqual(registry.route(forServerID: id), vpn)
        XCTAssertEqual(changed, [id])
        let mainRemoved = await coordinator.removeAddress(main, fromServerID: id)
        XCTAssertFalse(mainRemoved)
    }

    func testASavedIdentityIsNeverReplacedByAnotherCopy() {
        let saved = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast, remoteServerID: "abc")
        let incoming = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast, remoteServerID: "other")
        XCTAssertEqual(ServerEntry.merging(incoming, over: saved).remoteServerID, "abc")
    }

    func testANewerLocalListIsSharedAgain() {
        let listed = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                 alternateURLs: [local], addressesUpdatedAt: Date(timeIntervalSince1970: 10))
        let stripped = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast)
        let older = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: [vpn], addressesUpdatedAt: Date(timeIntervalSince1970: 5))
        XCTAssertTrue(VividCloudAccountSync.hasNewerAddresses(listed, than: stripped))
        XCTAssertTrue(VividCloudAccountSync.hasNewerAddresses(listed, than: older))
        XCTAssertFalse(VividCloudAccountSync.hasNewerAddresses(older, than: listed))
        XCTAssertFalse(VividCloudAccountSync.hasNewerAddresses(stripped, than: listed))
        XCTAssertFalse(VividCloudAccountSync.hasNewerAddresses(listed, than: listed))
    }

    func testAPasswordOnlyGoesToAnAddressAnsweringAsTheSameServer() async {
        let local = self.local, vpn = self.vpn
        let coordinator = makeCoordinator(makeRegistry().0) { address in
            switch address {
            case local: return .answered(remoteServerID: "abc")
            case vpn: return .answered(remoteServerID: "other")
            default: return .answered(remoteServerID: nil)
            }
        }
        let known = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast, remoteServerID: "abc")
        let unknown = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast)
        let sameServer = await coordinator.answersAsSameServer(local, entry: known)
        let otherServer = await coordinator.answersAsSameServer(vpn, entry: known)
        let noIdentity = await coordinator.answersAsSameServer("http://10.0.0.9", entry: known)
        let neverReported = await coordinator.answersAsSameServer("http://10.0.0.9", entry: unknown)
        XCTAssertTrue(sameServer)
        XCTAssertFalse(otherServer)
        XCTAssertFalse(noIdentity)
        XCTAssertTrue(neverReported)
    }

    func testAPasswordIsOnlySentToAnAddressAnsweringAsTheSameServer() async throws {
        let local = self.local, vpn = self.vpn
        var sentTo: [String] = []
        // The address in use here now reaches another server; the next
        // doesn't answer; the last is this server.
        let (login, address) = try await ServerAddressSignIn.attempt(
            order: [vpn, main, local],
            mainAddress: main,
            answersAsSameServer: { $0 == local },
            signIn: { address -> String in
                sentTo.append(address)
                guard address == local else { throw URLError(.cannotConnectToHost) }
                return "signed in"
            }
        )
        XCTAssertEqual(login, "signed in")
        XCTAssertEqual(address, local)
        // The main address is the server's identity, so it's always tried;
        // the address reaching another server never gets the password.
        XCTAssertEqual(sentTo, [main, local])
    }

    func testAWrongPasswordEndsTheSignIn() async {
        let local = self.local
        var sentTo: [String] = []
        do {
            _ = try await ServerAddressSignIn.attempt(
                order: [main, local], mainAddress: main, answersAsSameServer: { _ in true },
                signIn: { address -> String in
                    sentTo.append(address)
                    throw HTTPError.http(statusCode: 401, body: nil)
                }
            )
            XCTFail("A wrong password should end the sign-in")
        } catch {}
        XCTAssertEqual(sentTo, [main])
    }

    func testAnUnknownServerIsOnlyMatchedThroughItsMainAddress() async {
        let local = self.local, main = self.main
        let entry = ServerEntry(id: "s", url: main, fetchedName: nil, lastUsedAt: .distantPast)
        let mainDown = makeCoordinator(makeRegistry().0) { address in
            address == local ? .answered(remoteServerID: "abc") : .unreachable
        }
        let refused = await mainDown.answersAsSameServer(local, entry: entry)
        XCTAssertFalse(refused)
        let mainUp = makeCoordinator(makeRegistry().0) { address in
            address == main ? .answered(remoteServerID: "abc") : .answered(remoteServerID: address == local ? "abc" : "other")
        }
        let same = await mainUp.answersAsSameServer(local, entry: entry)
        let other = await mainUp.answersAsSameServer(vpn, entry: entry)
        XCTAssertTrue(same)
        XCTAssertFalse(other)
    }

    func testAnAlreadySavedFormDoesNotStopAnotherFromBeingAdded() async throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: ["http://media.local"], remoteServerID: "abc"))
        let coordinator = makeCoordinator(registry) { address in
            address == "https://media.local" ? .answered(remoteServerID: "abc") : .unreachable
        }
        let added = await coordinator.addAddress("media.local", toServerID: id)
        XCTAssertEqual(added, .success("https://media.local"))
        XCTAssertEqual(registry.entry(with: id)?.alternateURLs, ["http://media.local", "https://media.local"])
    }

    func testNothingIsAddedWhileAnUnknownServersMainAddressIsDown() async {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        let local = self.local
        let coordinator = makeCoordinator(registry) { address in
            address == local ? .answered(remoteServerID: "other") : .unreachable
        }
        let added = await coordinator.addAddress(local, toServerID: id)
        XCTAssertEqual(added, .failure(.mainAddressUnreachable))
        XCTAssertNil(registry.entry(with: id)?.alternateURLs)
    }

    func testAnIdentityLearntWhileAddingIsStillChecked() async {
        // Not Sendable; the probe below captures it and only touches it on
        // the main actor.
        nonisolated(unsafe) let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast))
        let main = self.main, local = self.local
        let coordinator = ServerRouteCoordinator(registry: registry, probe: { address, _ in
            if address == main { return .answered(remoteServerID: nil) }
            // Another check learns the identity while this one is out.
            await MainActor.run { registry.learnRemoteServerID("abc", forServerID: id) }
            return address == local ? .answered(remoteServerID: "other") : .unreachable
        }, addressesChanged: { _ in })
        let added = await coordinator.addAddress(local, toServerID: id)
        XCTAssertEqual(added, .failure(.differentServer))
        XCTAssertNil(registry.entry(with: id)?.alternateURLs)
    }

    func testRebasingUsesTheMostSpecificAddress() throws {
        let addresses = ["https://media.test", "https://media.test/proxy"]
        let atRoute = try XCTUnwrap(URL(string: "https://media.test/proxy/poster.jpg"))
        XCTAssertEqual(ServerRegistry.rebase(atRoute, from: addresses, onto: "https://media.test/proxy"), atRoute)
        let atMain = try XCTUnwrap(URL(string: "https://media.test/poster.jpg"))
        XCTAssertEqual(ServerRegistry.rebase(atMain, from: addresses, onto: "https://media.test/proxy").absoluteString,
                       "https://media.test/proxy/poster.jpg")
    }

    func testEmbyLinksMoveBetweenTheirAPIBases() throws {
        let url = try XCTUnwrap(URL(string: "https://a.example.test/emby/Videos/1/Subtitles/2/Stream.srt?api_key=k"))
        let moved = ServerRegistry.rebase(url, serverID: "emby:x", from: ["https://a.example.test", "https://b.example.test/emby"],
                                          onto: "https://b.example.test/emby")
        XCTAssertEqual(moved.absoluteString, "https://b.example.test/emby/Videos/1/Subtitles/2/Stream.srt?api_key=k")
        let back = ServerRegistry.rebase(moved, serverID: "emby:x", from: ["https://a.example.test", "https://b.example.test/emby"],
                                         onto: "https://a.example.test")
        XCTAssertEqual(back, url)
    }

    #if !os(tvOS)
    func testARemovedRequestAddressIsRepairedAtLaunch() async throws {
        let suiteName = "alternate-address-tests.shared.\(UUID().uuidString)"
        let standardName = "alternate-address-tests.standard.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
        }
        let defaults = SharedDefaults(suite: UserDefaults(suiteName: suiteName)!, standard: UserDefaults(suiteName: standardName)!)
        let service = "alternate-address-tests.\(UUID().uuidString)"
        func load() -> ServerRegistry {
            ServerRegistry(defaults: defaults, keychain: SharedKeychain(service: service, accessGroup: nil),
                           launchPreferences: ProfileLaunchPreferences(defaults: defaults))
        }
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let registry = load()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local], remoteServerID: "abc"))
        let switched = await registry.switchTo(serverId: id)
        XCTAssertTrue(switched)
        let moved = await registry.useAddress(local, forServerID: id)
        XCTAssertTrue(moved)
        // Saved without the address, then stopped before requests moved.
        registry.setAlternateAddresses([], forServerID: id)
        XCTAssertEqual(defaults.string(forKey: SharedStorage.serverUrlKey), local)

        _ = load()
        XCTAssertEqual(defaults.string(forKey: SharedStorage.serverUrlKey), main)
    }
    #endif

    func testANewerICloudListArrivesWhenTheProfileHereIsNewer() throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: "Renamed here", lastUsedAt: .distantPast,
                                         alternateURLs: [vpn], addressesUpdatedAt: Date(timeIntervalSince1970: 5)))
        // iCloud's profile is older than this device's, but its list was
        // changed later on another device.
        let cloud = ServerEntry(id: id, url: main, fetchedName: "Old name", lastUsedAt: .distantPast,
                                alternateURLs: [local], addressesUpdatedAt: Date(timeIntervalSince1970: 15))

        // First sync: the list arrives and the rest stays as it is here.
        XCTAssertTrue(registry.adoptNewerAddresses(from: cloud))
        var entry = try XCTUnwrap(registry.entry(with: id))
        XCTAssertEqual(entry.alternateURLs, [local])
        XCTAssertEqual(entry.addressesUpdatedAt, Date(timeIntervalSince1970: 15))
        XCTAssertEqual(entry.fetchedName, "Renamed here")

        // Second sync, with the same copy: nothing more changes.
        XCTAssertFalse(registry.adoptNewerAddresses(from: cloud))
        // An older list, or a copy without one, never replaces it.
        let older = ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                alternateURLs: [vpn], addressesUpdatedAt: Date(timeIntervalSince1970: 10))
        XCTAssertFalse(registry.adoptNewerAddresses(from: older))
        XCTAssertFalse(registry.adoptNewerAddresses(from: ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast)))
        entry = try XCTUnwrap(registry.entry(with: id))
        XCTAssertEqual(entry.alternateURLs, [local])
    }

    func testLinksOnARemovedAddressStillMoveOntoTheRoute() throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local], remoteServerID: "abc"))
        registry.setAlternateAddresses([], forServerID: id)
        // Queued while the removed address was in use.
        let queued = try XCTUnwrap(URL(string: local + "/Items/1/Images/Primary"))
        XCTAssertEqual(registry.rebasedOntoRoute(queued, serverID: id, checkingOtherServers: false).absoluteString,
                       main + "/Items/1/Images/Primary")

        // Once another saved server has that address, its links stay put.
        registry.addOrUpdate(ServerEntry(id: ServerRegistry.serverId(for: local), url: local, fetchedName: nil,
                                         lastUsedAt: .distantPast))
        XCTAssertEqual(registry.rebasedOntoRoute(queued, serverID: id, checkingOtherServers: false), queued)
    }

    func testAnEncodedEmbyBaseCountsAsEmby() throws {
        let encoded = "https://a.example.test/%65mby", plain = "https://b.example.test"
        let addresses = [encoded, plain]
        // Links as Emby requests build them at each address.
        let atEncoded = try EmbyConnection.url(serverURL: encoded, path: "/Items/1/Images/Primary")
        let atPlain = try EmbyConnection.url(serverURL: plain, path: "/Items/1/Images/Primary")
        XCTAssertEqual(ServerRegistry.rebase(atEncoded, serverID: "emby:x", from: addresses, onto: plain), atPlain)
        XCTAssertEqual(ServerRegistry.rebase(atPlain, serverID: "emby:x", from: addresses, onto: encoded), atEncoded)
        // Another host's link stays as it is.
        let elsewhere = try EmbyConnection.url(serverURL: "https://c.example.test", path: "/Items/1/Images/Primary")
        XCTAssertEqual(ServerRegistry.rebase(elsewhere, serverID: "emby:x", from: addresses, onto: plain), elsewhere)
    }

    func testCachedArtworkIsFoundAtEveryAddress() throws {
        let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local, vpn], remoteServerID: "abc"))
        let saved = try XCTUnwrap(URL(string: main + "/Items/1/Images/Primary"))
        let variants = Set(registry.addressVariants(of: saved).map(\.absoluteString))
        XCTAssertEqual(variants, Set([main, local, vpn].map { $0 + "/Items/1/Images/Primary" }))
        let elsewhere = try XCTUnwrap(URL(string: "https://cdn.example.test/poster.jpg"))
        XCTAssertEqual(registry.addressVariants(of: elsewhere), [elsewhere])
    }

    func testALateAnswerDoesNotUndoANewerMove() async throws {
        // Not Sendable; see the note on makeRegistry().
        nonisolated(unsafe) let (registry, _) = makeRegistry()
        let id = ServerRegistry.serverId(for: main)
        registry.addOrUpdate(ServerEntry(id: id, url: main, fetchedName: nil, lastUsedAt: .distantPast,
                                         alternateURLs: [local, vpn], remoteServerID: "abc"))
        let switched = await registry.switchTo(serverId: id)
        XCTAssertTrue(switched)
        // Another check moved requests to the VPN address first.
        let movedFirst = await registry.useAddress(vpn, forServerID: id)
        XCTAssertTrue(movedFirst)
        // The late answer was for a move away from the main address.
        let late = await registry.useAddress(local, forServerID: id, replacing: main)
        XCTAssertFalse(late)
        XCTAssertEqual(registry.activeServerRoute, vpn)
        let current = await registry.useAddress(local, forServerID: id, replacing: vpn)
        XCTAssertTrue(current)
        XCTAssertEqual(registry.activeServerRoute, local)
    }

    // MARK: - Helpers

    /// Waits for `condition`, failing after two seconds rather than hanging.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private final class AskedAddresses: Sendable {
        private let addresses = Mutex<[String]>([])
        func add(_ address: String) { addresses.withLock { $0.append(address) } }
        var all: [String] { addresses.withLock { $0 } }
    }

    /// Holds probes until opened.
    private final class Gate: Sendable {
        private let isOpen = Mutex(false)
        func open() { isOpen.withLock { $0 = true } }
        /// Gives up after five seconds, so a probe left waiting can't hang
        /// the test.
        func wait() async {
            let deadline = Date().addingTimeInterval(5)
            while !isOpen.withLock({ $0 }), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private func makeCoordinator(_ registry: ServerRegistry,
                                 probe: @escaping @Sendable (String) -> ServerAddressAnswer) -> ServerRouteCoordinator {
        ServerRouteCoordinator(registry: registry, probe: { address, _ in probe(address) }, addressesChanged: { _ in })
    }

    // `ServerRegistry` isn't Sendable, and its async methods (`switchTo`,
    // `useAddress`, `remove`) run off the main actor. A test that awaits one
    // holds the registry in a `nonisolated(unsafe)` local: it uses the
    // registry again only once that call has returned, so the test and the
    // call never touch it at once. A route coordinator a test builds on the
    // registry uses it the same way the app does.
    private func makeRegistry() -> (ServerRegistry, SharedDefaults) {
        makeRegistryWithDefaults()
    }

    private func makeRegistryWithDefaults() -> (ServerRegistry, SharedDefaults) {
        let suiteName = "alternate-address-tests.shared.\(UUID().uuidString)"
        let standardName = "alternate-address-tests.standard.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let standard = UserDefaults(suiteName: standardName)!
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
        }
        let defaults = SharedDefaults(suite: suite, standard: standard)
        let registry = ServerRegistry(
            defaults: defaults,
            keychain: SharedKeychain(service: "alternate-address-tests.\(UUID().uuidString)", accessGroup: nil),
            launchPreferences: ProfileLaunchPreferences(defaults: defaults)
        )
        return (registry, defaults)
    }
}
