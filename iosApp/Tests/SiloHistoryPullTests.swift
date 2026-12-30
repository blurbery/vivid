import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's full history read into a profile's downloads file, from a stand-in
/// server that follows Silo's own rules: a snapshot never changes, a repeated
/// request ID gets the same one from its first page, and a cursor can be used
/// again.
///
/// Every test has its own manager, files, sign-in and server ID. Nothing reads
/// the active server or profile, and nothing goes to a server.
@MainActor
final class SiloHistoryPullTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk

    /// Saves to the device's files that are counted and can fail.
    private final class Saves: Sendable {
        private struct State {
            var count = 0
            var isFull = false
            var during: (text: String, run: @Sendable () -> Void)?
        }

        private let state = Mutex(State())
        var count: Int { state.withLock { $0.count } }
        func setFull(_ full: Bool) { state.withLock { $0.isFull = full } }

        /// Runs once, while the next file without `text` is being written.
        func duringNextWrite(without text: String, _ run: @escaping @Sendable () -> Void) {
            state.withLock { $0.during = (text, run) }
        }

        func write(_ data: Data, to url: URL) throws {
            let text = String(decoding: data, as: UTF8.self)
            let run = state.withLock { state -> (@Sendable () -> Void)? in
                state.count += 1
                guard let during = state.during, !text.contains(during.text) else { return nil }
                state.during = nil
                return during.run
            }
            run?()
            if state.withLock({ $0.isFull }) { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }
    }

    /// What a hook leaves for the test to read.
    @MainActor private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private let saves = Saves()
    private let server = UUID().uuidString
    private var viewer = DownloadScope(serverId: "", profileId: "")
    private var http: HTTPClient!
    private var tokens: TokenStore!
    private var auth: CapturedOrdinaryRequestAuth!
    private var a: DownloadScope { DownloadScope(serverId: server, profileId: "a") }
    private var b: DownloadScope { DownloadScope(serverId: server, profileId: "b") }
    /// The same profile ID on another server.
    private var c: DownloadScope { DownloadScope(serverId: "other-" + server, profileId: "a") }
    /// Longer than any test, so only a pull that ends saves its pages.
    private let never = Duration.seconds(3_600)

    override func setUp() async throws {
        try await super.setUp()
        SiloHistoryStub.reset()
        let name = "SiloHistoryPullTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SiloHistoryStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            await tokens.clearTokens()
            UserDefaults().removePersistentDomain(forName: name)
        }
        self.tokens = tokens
        http = HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
        try await signIn(to: a)
    }

    private func signIn(to scope: DownloadScope) async throws {
        await tokens.switchActiveServer(serverId: scope.serverId)
        await tokens.setServerUrl("http://silo-history-test.invalid")
        await tokens.setProfileId(scope.profileId)
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let captured = await tokens.captureOrdinaryRequestAuth()
        auth = try XCTUnwrap(captured)
        viewer = scope
    }

    override func tearDown() async throws {
        SiloHistoryStub.reset()
        for scope in [a, c] {
            try? FileManager.default.removeItem(at: Disk.scopeDirectory(scope).deletingLastPathComponent())
        }
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func record(_ id: String) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: id, episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "completed",
            localStatus: .paused, fileSize: 1, bytesDownloaded: 0, registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    private func place(_ position: Double) -> SavedProgress {
        SavedProgress(position: position, duration: 5_400, completed: false, updatedAt: Date(timeIntervalSinceReferenceDate: 5))
    }

    /// A profile with one download and a history from last time.
    private func open(_ scope: DownloadScope) async throws -> DownloadManager {
        var state = DownloadStoreFile.empty
        state.records["film"] = record("film")
        state.localProgress = ["film": place(100), "gone-from-server": place(200)]
        try JSONEncoder().encode(state).write(to: Disk.storeFile(scope))
        return await relaunched()
    }

    /// A new launch: only what's in the files is known.
    private func relaunched() async -> DownloadManager {
        let manager = DownloadManager(
            store: DownloadEngine.Store(writeData: { [saves] in try saves.write($0, to: $1) }),
            transfers: DownloadEngine.Transfers(configuration: .ephemeral), activeScope: { [unowned self] in viewer }
        )
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
    }

    private func onDisk(_ scope: DownloadScope) throws -> DownloadStoreFile {
        try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
    }

    private func pull(_ manager: DownloadManager, saveInterval: Duration) async throws {
        try await manager.pullSiloSnapshot(auth, http: http, tokens: tokens, saveInterval: saveInterval)
    }

    private func finishSaves(of manager: DownloadManager) async {
        await withCheckedContinuation { continuation in manager.enqueueStoreChange { continuation.resume() } }
    }

    /// The pull ends early. The profile keeps the history it had, in memory
    /// and in its file, and `rows` staged rows.
    private func assertCutShort(_ manager: DownloadManager, saveInterval: Duration, rows: Int?, line: UInt = #line) async throws {
        do {
            try await pull(manager, saveInterval: saveInterval)
            XCTFail("The pull should have ended early", line: line)
        } catch {}
        await finishSaves(of: manager)
        for state in [manager.file, try onDisk(a)] {
            // A stage only: no row shows before the whole history does.
            XCTAssertEqual(state.localProgress.keys.sorted(), ["film", "gone-from-server"], line: line)
            XCTAssertEqual(state.progressBootstrap?.items.count, rows, line: line)
        }
    }

    /// The profile has the server's history, all of it and nothing else.
    private func assertWhole(_ manager: DownloadManager, except: Set<String> = [], line: UInt = #line) async throws {
        await finishSaves(of: manager)
        let rows = SiloHistoryStub.rows
        for state in [manager.file, try onDisk(a)] {
            XCTAssertNil(state.progressBootstrap, line: line)
            XCTAssertEqual(Set(state.localProgress.keys), Set(rows.map(\.id)).union(except), line: line)
            for row in rows where !except.contains(row.id) {
                let saved = try XCTUnwrap(state.localProgress[row.id], line: line)
                XCTAssertEqual(saved.position, row.position, line: line)
                XCTAssertEqual(saved.duration, row.duration, line: line)
                XCTAssertEqual(saved.completed, row.completed, line: line)
                XCTAssertEqual(saved.updatedAt.timeIntervalSince1970, Double(row.changed ?? 1_766_000_000), accuracy: 0.001, line: line)
            }
        }
    }

    // MARK: A pull that finishes

    /// The same history whether pages are saved one at a time or not, with
    /// odd titles and with none at all.
    func testTheWholeHistoryReplacesTheSavedOne() async throws {
        for (count, interval) in [(0, never), (1, never), (31, never), (30, never), (31, .zero)] {
            SiloHistoryStub.reset(rows: count)
            let manager = try await open(a)
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }

    /// Nothing went wrong, but nothing was read either, so a place the server
    /// has since an outage is still to be asked for.
    func testAHistorySiloCantGiveNowIsNotTakenForOneRead() async throws {
        SiloHistoryStub.reset(rows: 3)
        SiloHistoryStub.setAvailable(false)
        let manager = try await open(a)
        var isRead = try await manager.pullSiloSnapshot(auth, http: http, tokens: tokens)
        XCTAssertFalse(isRead)
        SiloHistoryStub.setAvailable(true)
        isRead = try await manager.pullSiloSnapshot(auth, http: http, tokens: tokens)
        XCTAssertTrue(isRead)
        try await assertWhole(manager)
    }

    /// Saving every page wrote every earlier row again each time.
    func testPagesAreNotSavedOneByOne() async throws {
        SiloHistoryStub.reset(rows: 60)
        let manager = try await open(a)
        let before = saves.count
        try await pull(manager, saveInterval: never)
        try await assertWhole(manager)
        XCTAssertEqual(SiloHistoryStub.pages.count, 20)
        XCTAssertLessThanOrEqual(saves.count - before, 3, "The request ID, the whole history, and what changed while it was saved")
    }

    /// Stops watched offline and changes to downloads while pages are only
    /// in memory are saved at once, and the history leaves them alone.
    func testWhatChangesDuringThePullIsKept() async throws {
        for interval in [never, .zero] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            let seen = Box<[DownloadStoreFile]>([])
            SiloHistoryStub.beforePage { page in
                switch page {
                case 2:
                    manager.recordOfflineProgress(mediaItemId: "film", position: 900, duration: 5_400, completed: false)
                case 5:
                    manager.recordOfflineProgress(mediaItemId: "row-4", position: 5_300, duration: 5_400, completed: true)
                    manager.file.records["added"] = self.record("added")
                    manager.file.records["film"] = nil
                    manager.persist()
                default:
                    break
                }
                if let saved = try? self.onDisk(self.a) { seen.value.append(saved) }
                return .serve
            }
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager, except: ["film", "row-4"])

            for state in [manager.file, try onDisk(a)] {
                XCTAssertEqual(Array(state.records.keys), ["added"])
                XCTAssertEqual(state.progressQueue.map(\.mediaItemId), ["film", "row-4"])
                XCTAssertEqual(state.localProgress["film"]?.position, 900)
                XCTAssertEqual(state.localProgress["row-4"]?.position, 5_300)
                XCTAssertEqual(state.localProgress["row-4"]?.completed, true)
            }
            XCTAssertEqual(seen.value.count, 11)
            for state in seen.value {
                XCTAssertNotNil(state.localProgress["gone-from-server"], "No page may show before the whole history does")
                XCTAssertNotNil(state.progressBootstrap, "The request ID is saved before anything is asked for")
            }
            XCTAssertEqual(Set(seen.value.map(\.progressBootstrap?.requestId)).count, 1)
        }
    }

    // MARK: A pull that's cut short

    /// The server fails partway. What arrived is saved, and the next pull, in
    /// this launch or a later one, asks only for the rest.
    func testAFailedPullCarriesOnFromItsLastPage() async throws {
        for relaunches in [false, true] {
            for page in [2, 5, 11] {
                SiloHistoryStub.reset(rows: 31)
                var manager = try await open(a)
                SiloHistoryStub.beforePage { $0 == page ? .status(500) : .serve }
                try await assertCutShort(manager, saveInterval: never, rows: (page - 1) * 3)

                SiloHistoryStub.forgetPages()
                SiloHistoryStub.beforePage { _ in .serve }
                if relaunches { manager = await relaunched() }
                try await pull(manager, saveInterval: never)
                try await assertWhole(manager)
                XCTAssertEqual(SiloHistoryStub.pages, Array(page...11))
                XCTAssertEqual(SiloHistoryStub.snapshots, 1)
            }
        }
    }

    /// Vivid is killed while pages are only in memory. The file still has the
    /// request ID, or an earlier page, and the next launch asks from there.
    func testAKilledPullAsksAgainFromWhatWasSaved() async throws {
        for (interval, firstAskedAgain) in [(never, 1), (.zero, 6)] {
            SiloHistoryStub.reset(rows: 31)
            let first = try await open(a)
            let left = Box<Data?>(nil)
            SiloHistoryStub.beforePage { page in
                if page == 6 { left.value = try? Data(contentsOf: Disk.storeFile(self.a)) }
                return .serve
            }
            try await pull(first, saveInterval: interval)
            await finishSaves(of: first)
            // The file as it was then. A pull that saved every page has more.
            try XCTUnwrap(left.value).write(to: Disk.storeFile(a))
            SiloHistoryStub.forgetPages()

            let second = await relaunched()
            try await pull(second, saveInterval: never)
            try await assertWhole(second)
            XCTAssertEqual(SiloHistoryStub.pages.last, 11)
            XCTAssertTrue([firstAskedAgain, 6].contains(SiloHistoryStub.pages.first))
            XCTAssertEqual(SiloHistoryStub.snapshots, 1, "Silo allows only two at once")
        }
    }

    func testACancelledPullKeepsItsPages() async throws {
        SiloHistoryStub.reset(rows: 31)
        let manager = try await open(a)
        let task = Box<Task<Void, Error>?>(nil)
        SiloHistoryStub.beforePage { page in
            if page == 4 { task.value?.cancel() }
            return .serve
        }
        task.value = Task { try await self.assertCutShort(manager, saveInterval: self.never, rows: 9) }
        try await task.value?.value
        SiloHistoryStub.beforePage { _ in .serve }
        try await pull(manager, saveInterval: never)
        try await assertWhole(manager)
        XCTAssertEqual(SiloHistoryStub.snapshots, 1)
    }

    /// A page that repeats a title adds none of its rows. They would make the
    /// good page look like a repeat.
    func testARefusedPageLeavesNothingBehind() async throws {
        for answer in [SiloHistoryStub.Answer.repeatedRow, .repeatedInPage] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { $0 == 4 ? answer : .serve }
            try await assertCutShort(manager, saveInterval: never, rows: 9)
            SiloHistoryStub.beforePage { _ in .serve }
            try await pull(manager, saveInterval: never)
            try await assertWhole(manager)
        }
    }

    /// Silo has dropped the snapshot, so its pages are no use.
    func testAResetStartsAgain() async throws {
        for status in [404, 409, 413] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { $0 == 4 ? .status(status) : .serve }
            try await assertCutShort(manager, saveInterval: never, rows: nil)
            SiloHistoryStub.beforePage { _ in .serve }
            try await pull(manager, saveInterval: never)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 2)
        }
    }

    /// Nothing can be saved from the fourth page on. The profile keeps its
    /// old history until there's space for the new one.
    func testAFullDeviceKeepsTheOldHistory() async throws {
        for interval in [never, .zero] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { page in
                if page == 4 { self.saves.setFull(true) }
                return .serve
            }
            do {
                try await pull(manager, saveInterval: interval)
                XCTFail("Nothing could be saved")
            } catch {}
            await finishSaves(of: manager)
            for state in [manager.file, try onDisk(a)] {
                XCTAssertEqual(state.localProgress.keys.sorted(), ["film", "gone-from-server"])
                XCTAssertNotNil(state.progressBootstrap)
            }
            saves.setFull(false)
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }

    /// The profile is left while the pull waits for page four, and the pages
    /// before it are only in memory. They go to its own file and nowhere else,
    /// and the next pull asks for page four.
    func testLeavingTheProfileKeepsItsPages() async throws {
        for way in Leaving.allCases {
            for interval in [never, .zero] {
                SiloHistoryStub.reset(rows: 31)
                try await signIn(to: a)
                let others = try [b, c].map { try Data(contentsOf: writeOther($0)) }
                let manager = try await open(a)
                SiloHistoryStub.beforePage { page in
                    if page == 4 { await self.leave(way, manager) }
                    return .serve
                }
                do {
                    try await pull(manager, saveInterval: interval)
                    XCTFail("The profile was left: \(way)")
                } catch {}
                await finishSaves(of: manager)

                XCTAssertEqual(try [b, c].map { try Data(contentsOf: Disk.storeFile($0)) }, others, "\(way)")
                XCTAssertEqual(manager.file.localProgress.keys.sorted(), way.leaves, "\(way)")
                let left = try onDisk(a)
                XCTAssertEqual(Array(left.records.keys), ["film"], "\(way)")
                XCTAssertEqual(left.localProgress.keys.sorted(), ["film", "gone-from-server"], "\(way)")
                XCTAssertEqual(left.progressBootstrap?.items.count, 9, "\(way)")

                // Back again, in a later launch.
                try await signIn(to: a)
                SiloHistoryStub.forgetPages()
                SiloHistoryStub.beforePage { _ in .serve }
                let back = await relaunched()
                try await pull(back, saveInterval: never)
                try await assertWhole(back)
                XCTAssertEqual(SiloHistoryStub.pages, Array(4...11), "\(way)")
                XCTAssertEqual(SiloHistoryStub.snapshots, 1, "\(way)")
            }
        }
    }

    /// The profile is left while the finished history is being written. It
    /// isn't replaced by the old one again, whether this pull read the pages
    /// or an earlier one did and then failed.
    func testLeavingDuringTheLastSaveKeepsTheNewHistory() async throws {
        for (way, resumes) in [Leaving.profile, .server, .signOut, .signInOnly].flatMap({ [($0, false), ($0, true)] }) {
            SiloHistoryStub.reset(rows: 31)
            try await signIn(to: a)
            let others = try [b, c].map { try Data(contentsOf: writeOther($0)) }
            let manager = try await open(a)
            if resumes { try await failAfterTheLastPage(manager) }
            let leaving = Box<Task<Void, Never>?>(nil)
            let hasLeft = Box(false)
            // Leaving waits for this write, so it's only started during it.
            let start: @MainActor @Sendable () -> Void = {
                leaving.value = Task {
                    await self.leave(way, manager)
                    hasLeft.value = true
                }
            }
            let isLeaving: @MainActor @Sendable () -> Bool = { hasLeft.value || manager.currentScope != self.a }
            saves.duringNextWrite(without: "progressBootstrap") {
                DispatchQueue.main.sync { MainActor.assumeIsolated { start() } }
                for _ in 0..<2_000 where !DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { isLeaving() } }) {
                    usleep(1_000)
                }
            }
            do {
                try await pull(manager, saveInterval: never)
                XCTFail("The profile was left: \(way) \(resumes)")
            } catch {}
            let task = try XCTUnwrap(leaving.value, "The history was written")
            await task.value
            await finishSaves(of: manager)
            let left = try onDisk(a)
            XCTAssertNil(left.progressBootstrap, "\(way) \(resumes)")
            XCTAssertEqual(Set(left.localProgress.keys), Set(SiloHistoryStub.rows.map(\.id)), "\(way) \(resumes)")
            XCTAssertEqual(try [b, c].map { try Data(contentsOf: Disk.storeFile($0)) }, others, "\(way) \(resumes)")
        }
    }

    /// A transfer's own progress still waits for a save when the finished
    /// history couldn't be written.
    func testAFailedLastSaveLeavesATransfersProgressToBeSaved() async throws {
        for waits in [true, false] {
            SiloHistoryStub.reset(rows: 31)
            try await failAfterTheLastPage(open(a))
            // A new launch, so no page of its own waits.
            let manager = await relaunched()
            manager.hasUnsavedProgress = waits
            saves.duringNextWrite(without: "progressBootstrap") { [saves] in saves.setFull(true) }
            do {
                try await pull(manager, saveInterval: never)
                XCTFail("The history couldn't be saved")
            } catch {}
            await finishSaves(of: manager)
            saves.setFull(false)
            XCTAssertEqual(manager.hasUnsavedProgress, waits)
            XCTAssertEqual(try onDisk(a).localProgress.keys.sorted(), ["film", "gone-from-server"])

            try await pull(manager, saveInterval: never)
            try await assertWhole(manager)
            XCTAssertFalse(manager.hasUnsavedProgress)
        }
    }

    /// Every page arrives and the server fails before the history is written.
    private func failAfterTheLastPage(_ manager: DownloadManager) async throws {
        SiloHistoryStub.beforePage { page in
            if page == 11 { SiloHistoryStub.setCapabilityStatus(500) }
            return .serve
        }
        try await assertCutShort(manager, saveInterval: never, rows: 31)
        SiloHistoryStub.setCapabilityStatus(200)
        SiloHistoryStub.beforePage { _ in .serve }
    }

    /// Nothing more can be saved from page four on, and the profile is left.
    /// Its file stays as it was, and its next pull finishes the snapshot.
    func testLeavingAFullDeviceKeepsTheOldHistory() async throws {
        for way in [Leaving.profile, .signOut] {
            SiloHistoryStub.reset(rows: 31)
            try await signIn(to: a)
            _ = try writeOther(b)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { page in
                if page == 4 {
                    self.saves.setFull(true)
                    await self.leave(way, manager)
                }
                return .serve
            }
            do {
                try await pull(manager, saveInterval: never)
                XCTFail("The profile was left")
            } catch {}
            await finishSaves(of: manager)
            saves.setFull(false)
            XCTAssertEqual(try onDisk(a).localProgress.keys.sorted(), ["film", "gone-from-server"])
            XCTAssertNotNil(try onDisk(a).progressBootstrap)
            XCTAssertEqual(try onDisk(b).localProgress.keys.sorted(), ["other"])

            try await signIn(to: a)
            SiloHistoryStub.beforePage { _ in .serve }
            let back = await relaunched()
            try await pull(back, saveInterval: never)
            try await assertWhole(back)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }

    /// Vivid goes to the background, where iOS may close it without a word.
    func testGoingToTheBackgroundSavesThePages() async throws {
        SiloHistoryStub.reset(rows: 31)
        let manager = try await open(a)
        let closed = Box<Data?>(nil)
        SiloHistoryStub.beforePage { page in
            if page == 4 {
                manager.handOffQueuedTransfers()
                await self.finishSaves(of: manager)
                closed.value = try? Data(contentsOf: Disk.storeFile(self.a))
            }
            return .serve
        }
        try await pull(manager, saveInterval: never)
        try await assertWhole(manager)

        try XCTUnwrap(closed.value).write(to: Disk.storeFile(a))
        SiloHistoryStub.forgetPages()
        SiloHistoryStub.beforePage { _ in .serve }
        let later = await relaunched()
        try await pull(later, saveInterval: never)
        try await assertWhole(later)
        XCTAssertEqual(SiloHistoryStub.pages, Array(4...11))
    }

    private enum Leaving: CaseIterable {
        /// `signInOnly` is the moment in a switch when the sign-in has moved
        /// on and the downloads haven't yet.
        case profile, server, signOut, signInOnly, thereAndBack

        /// The titles the downloads have in memory afterwards.
        var leaves: [String] {
            switch self {
            case .profile, .server: ["other"]
            case .signOut: []
            case .signInOnly, .thereAndBack: ["film", "gone-from-server"]
            }
        }
    }

    private func leave(_ way: Leaving, _ manager: DownloadManager) async {
        switch way {
        case .profile, .thereAndBack:
            viewer = b
            await tokens.setProfileId("b")
            await manager.activateScopeIfNeeded()
            guard way == .thereAndBack else { return }
            viewer = a
            await tokens.setProfileId("a")
            await manager.activateScopeIfNeeded()
        case .server:
            viewer = c
            await tokens.switchActiveServer(serverId: c.serverId)
            await manager.activateScopeIfNeeded()
        case .signOut:
            await manager.clearForSignOut(scope: a)
            await tokens.clearTokens()
        case .signInOnly:
            await tokens.setProfileId("b")
        }
    }

    /// Another profile's file, with a download and a history of its own.
    private func writeOther(_ scope: DownloadScope) throws -> URL {
        var other = DownloadStoreFile.empty
        other.records["other"] = record("other")
        other.localProgress = ["other": place(300)]
        try JSONEncoder().encode(other).write(to: Disk.storeFile(scope))
        return Disk.storeFile(scope)
    }
}

/// Silo v2's history snapshots for one profile, three rows a page.
private final class SiloHistoryStub: URLProtocol {
    struct Row: Sendable {
        let id: String
        let position: Double
        let duration: Double
        let completed: Bool
        /// Seconds since 1970. Nil when the server leaves the time out.
        let changed: Int?
    }

    enum Answer: Sendable {
        case serve, repeatedRow, repeatedInPage
        case status(Int)
    }

    private struct Server {
        var rows: [Row] = []
        var snapshots: [String: String] = [:]
        var pages: [Int] = []
        var capabilityStatus = 200
        var isAvailable = true
        var hook: (@MainActor @Sendable (Int) async -> Answer)?
    }

    private static let server = Mutex(Server())
    private static let pageSize = 3

    static var rows: [Row] { server.withLock { $0.rows } }
    /// The pages asked for, in order, from 1.
    static var pages: [Int] { server.withLock { $0.pages } }
    static var snapshots: Int { server.withLock { $0.snapshots.count } }
    static func setCapabilityStatus(_ status: Int) { server.withLock { $0.capabilityStatus = status } }
    static func setAvailable(_ available: Bool) { server.withLock { $0.isAvailable = available } }
    static func forgetPages() { server.withLock { $0.pages = [] } }

    /// Runs on the main actor before a page is answered, while the pull waits.
    static func beforePage(_ hook: @escaping @MainActor @Sendable (Int) async -> Answer) {
        server.withLock { $0.hook = hook }
    }

    /// Titles with odd IDs, no length, no time or a place in a watched title
    /// come up among ordinary ones.
    static func reset(rows count: Int = 0) {
        let odd = ["ünï-ço-dé", "with space/and slash", "\u{1F37F}", "UPPER", "upper"]
        // One value at a time: together they take older Xcodes too long to type-check.
        let rows = (0..<count).map { index -> Row in
            let isOdd = index % 6 == 5 && index / 6 < odd.count
            let id: String = isOdd ? odd[index / 6] : "row-\(index)"
            let position: Double = index % 3 == 0 ? 0 : 1_234.5 + Double(index)
            let duration: Double = index % 7 == 6 ? 0 : 2_640.25
            let completed: Bool = index % 4 == 0 || index % 5 == 1
            let changed: Int? = index % 8 == 7 ? nil : 1_760_000_000 + index
            return Row(id: id, position: position, duration: duration, completed: completed, changed: changed)
        }
        server.withLock {
            $0 = Server()
            $0.rows = rows
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path {
        case "/api/v2/system/info":
            reply(200, ["api_major": 2])
        case "/api/v2/account/me":
            reply(200, ["id": "1", "username": "u", "email": "u@example.invalid", "role": "user", "download_allowed": true])
        case "/api/v2/sync/progress/capabilities":
            reply(Self.server.withLock { $0.capabilityStatus }, ["state": Self.server.withLock { $0.isAvailable } ? "available" : "unavailable", "allowed": true, "mode": "full_replace", "incremental": false,
                        "installation_id": "inst", "generation": "gen"])
        case "/api/v2/sync/progress/snapshots":
            guard let id = Self.requestID(of: request) else { return reply(400, [:]) }
            let snapshot = Self.server.withLock { server in
                let known = server.snapshots[id] ?? UUID().uuidString
                server.snapshots[id] = known
                return known
            }
            page(1, of: snapshot)
        default:
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
            guard url.path.hasPrefix("/api/v2/sync/progress/snapshots/"), let page = cursor.flatMap(Int.init) else {
                return reply(404, [:])
            }
            self.page(page, of: url.lastPathComponent)
        }
    }

    private func page(_ number: Int, of snapshot: String) {
        let (rows, hook) = Self.server.withLock { server in
            server.pages.append(number)
            return (server.rows, server.hook)
        }
        // This thread only loads, so it can wait while the main actor works.
        let answer = Mutex(Answer.serve)
        if let hook {
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                let given = await hook(number)
                answer.withLock { $0 = given }
                done.signal()
            }
            done.wait()
        }
        let start = (number - 1) * Self.pageSize
        let end = min(start + Self.pageSize, rows.count)
        var served = Array(rows[start..<end])
        switch answer.withLock({ $0 }) {
        case .serve: break
        case .status(let status):
            reply(status, [:])
            return
        case .repeatedRow: served[served.count - 1] = rows[0]
        case .repeatedInPage: served[served.count - 1] = served[0]
        }
        let more = end < rows.count
        let items = served.map { row -> [String: Any] in
            var item: [String: Any] = ["media_item_id": row.id, "position_seconds": row.position,
                                       "duration_seconds": row.duration, "completed": row.completed]
            if let changed = row.changed { item["updated_at"] = Self.date(changed) }
            return item
        }
        var paging: [String: Any] = ["has_more": more]
        if more { paging["next_cursor"] = "\(number + 1)" }
        var body: [String: Any] = [
            "snapshot_id": snapshot, "installation_id": "inst", "account_id": "1", "profile_id": "a", "generation": "gen",
            "mode": "full_replace", "captured_at": Self.date(1_766_000_000),
            "expires_at": Self.date(Int(Date().timeIntervalSince1970) + 900), "item_count": rows.count,
            "items": items, "page": paging, "complete": !more
        ]
        if !more { body["completion_token"] = "token" }
        reply(number == 1 ? 201 : 200, body)
    }

    private func reply(_ status: Int, _ body: [String: Any]) {
        guard let url = request.url, let data = try? JSONSerialization.data(withJSONObject: body),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func date(_ seconds: Int) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(seconds)))
    }

    private static func requestID(of request: URLRequest) -> String? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer[0..<count])
            }
        }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["request_id"] as? String
    }
}
