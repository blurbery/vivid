import Foundation
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A store for Live's page tests, over a sample library. `hold` keeps every
/// answer back until `release`, for a pick that's still loading.
@MainActor
final class LivePageStandIn {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isHeld = false
        var held: Bool {
            get { lock.withLock { isHeld } }
            set { lock.withLock { isHeld = newValue } }
        }

        func pass() async throws {
            while held { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private let gate = Gate()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LivePageStandIn-" + UUID().uuidString)
    private var saved: Data?
    let lineup = LiveSample(films: 12, series: 3).lineup
    private(set) var store: LiveStore!
    /// The picker's lists, which are empty and ask no server for anything.
    private(set) var catalogue: LiveCatalogue!

    init() {
        let gate = gate
        let lineup = lineup
        let server = LiveServer(
            signIn: { nil },
            listing: { source, _ in
                try await gate.pass()
                if case .series(let id) = source { return .init(titles: lineup.titles.filter { $0.id == id }) }
                return .init(titles: lineup.titles)
            },
            episodes: { id, _, _ in
                try await gate.pass()
                return .init(episodes: lineup.episodes[id] ?? [])
            },
            title: { id, _ in
                guard let title = lineup.titles.first(where: { $0.id == id }) else { throw HTTPError.http(statusCode: 404, body: nil) }
                return title
            },
            season: { _, _ in nil }, look: { _, _ in .init() },
            series: { _, _, _, _ in .init(candidates: [], nextOffset: 0, hasMore: false) },
            people: { _, _ in [] }, own: { _ in .init() }, bestRated: { _ in [] }, leads: { _, _, _ in [] }, playlists: { _ in [] }
        )
        catalogue = LiveCatalogue(server: server, shelf: .init(
            collections: { ([], .ready) }, studios: { ([], .ready) }, studio: { _ in nil }, taste: { ([], []) },
            titles: { _ in [] }, casts: { _ in [:] }, load: { _, _ in }, scope: { LiveScope(server: "server", profile: "one") }))
        let seeds = LiveSeeds()
        store = LiveStore(environment: LiveEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, seed: { seeds.next() }, server: server, disk: LiveDiskCache(folder: folder),
            load: { [weak self] _ in self?.saved }, save: { [weak self] data, _ in self?.saved = data }
        ))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    func hold() { gate.held = true }
    func release() { gate.held = false }

    static func candidate(_ id: String) -> LiveCandidate {
        LiveCandidate(source: .collection(id: id, kind: .regular, libraryID: 1), name: id)
    }

    @discardableResult
    func add(_ ids: [String]) async throws -> [LiveChannel] {
        var added: [LiveChannel] = []
        for id in ids {
            let draft = try await store.draft(for: Self.candidate(id))
            if let channel = store.add(draft, options: LiveOptions()) { added.append(channel) }
        }
        return added
    }
}
