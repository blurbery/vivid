import Foundation
import Observation

/// Search's Live tab: channels on the viewer's playlists, by the names the
/// playlists give them and the viewer's own, and what's on them now and later.
/// Nobody is asked, as the lists and the guides are on the device, and a hidden
/// channel stays hidden.
@Observable
@MainActor
final class LiveSearchModel {
    private(set) var finds = LivePlaylistStore.Finds()
    /// Sections that show everything they have, until something else is typed.
    private(set) var open: Set<Section> = []
    /// What found them. Empty until something has been looked for.
    private(set) var found = ""

    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var shown: Set<String> = []

    init(store: LivePlaylistStore = .shared, pause: Duration = .milliseconds(150)) {
        self.store = store
        self.pause = pause
    }

    enum Section: Hashable { case channels, onNow, upcoming }

    /// How many a section starts with. One that's alone starts with them all.
    static let few = 4

    func isOpen(_ section: Section) -> Bool {
        open.contains(section) || [finds.channels.isEmpty, finds.onNow.isEmpty, finds.upcoming.isEmpty].count { !$0 } == 1
    }

    func show(_ section: Section) { open.insert(section) }

    /// Lists that haven't been opened yet are read, as the sidebar does.
    func appeared() { store.sidebarOpened() }

    /// Goes up with every list and guide there is, one that has only just been
    /// read included, and with what's hidden.
    var version: [Int] { store.playlists.map { store.listVersion(of: $0.id) } + [store.guide.edition] }

    /// A playlist has nothing to look through, as it couldn't be read.
    var hasFailed: Bool { store.playlists.contains { if case .failed = store.status(of: $0.id) { store.summary(of: $0.id) == nil } else { false } } }

    /// A list is still on its way, so there may be more to find.
    var isReading: Bool { store.playlists.contains { store.status(of: $0.id) == .loading } }

    /// Looks again. What's there stays until the new ones are, so nothing
    /// blinks between two letters.
    func search(_ query: String) { search(query, after: pause) }

    private func search(_ query: String, after pause: Duration) {
        running?.cancel()
        following?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            finds = .init()
            open = []
            found = ""
            return
        }
        running = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let finds = await self?.store.find(text), !Task.isCancelled, let self else { return }
            if found != text { open = [] }
            self.finds = finds
            found = text
            follow()
        }
    }

    /// Looks again as the next thing starts or ends, so each is under the right
    /// heading, and a press on what has just started plays it.
    private func follow() {
        let now = store.now
        // By the heading it's under, as it can have started while this looked.
        guard let next = (finds.upcoming.map(\.start) + finds.onNow.compactMap(\.over)).min() else { return }
        following = Task { [weak self] in
            // A little after, and never over and over for one that's late.
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSince(now) + 0.5)))
            guard !Task.isCancelled, let self else { return }
            search(found, after: .zero)
        }
    }

    /// The rows on screen, which are the ones whose guide is asked for.
    func row(_ id: String, isShown: Bool) {
        if isShown { shown.insert(id) } else { shown.remove(id) }
        store.guide.show(Array(shown))
    }

    /// Live's own guide has its turn again. On Apple TV it takes it as its page
    /// comes back.
    func disappeared() {
        running?.cancel()
        following?.cancel()
        shown = []
        store.guide.stop()
        store.searchEnded()
        #if os(iOS)
        NotificationCenter.default.post(name: .livePlaylistGuideIsFree, object: nil)
        #endif
    }
}
