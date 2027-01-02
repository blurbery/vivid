import Foundation
import Observation

/// Keeps a playlist's guide showing what a section lists: the one place that
/// joins the drawing to the playlists, to Vivid's own channels among the
/// favourites, and to the guide data.
///
/// A page makes one when a playlist or Favourites is first chosen, puts its
/// `canvas` on screen and calls `tick` about once a second. Opening a section
/// takes the store's list as it is, so it costs the same for 10 channels and
/// for 50,000.
@MainActor
final class LivePlaylistGuideFeed {
    let canvas: LivePlaylistGuideCanvas
    /// `.library` until something is shown.
    private(set) var section = LiveSection.library
    var list: LivePlaylistGuideList { canvas.list }

    /// The list changed under the guide, or a row's titles did: the page
    /// makes sure its box is still on something.
    var onChange: (() -> Void)?

    private let store: LivePlaylistStore
    private let library: LiveStore
    private let playback: LivePlayback
    /// Whether the page is showing. Nothing is watched or asked for before
    /// `start` and after `stop`.
    private(set) var isRunning = false
    private var onScreen: [String] = []
    private var isMoving = false
    /// The list was read again while the guide was moving. It's taken once
    /// that stops, so nothing changes places under a finger or a held button.
    private var isListWaiting = false
    /// The list before this one, to say where a channel that has gone was.
    private var previous = LivePlaylistGuideList.empty
    private var isWatchingEdition = false
    /// The rows being watched. A watch that goes off for any other is let
    /// pass.
    private var watched: Set<String> = []
    /// The rows with a watch that hasn't gone off yet, and the revision each
    /// had when it was set. A watch can't be taken back, so a row that leaves
    /// the screen and comes back keeps the one it has and isn't given
    /// another. A revision is never the same twice, and the guide drops rows
    /// it hasn't used for a while and makes them again: a watch on one that
    /// was dropped never goes off, so a row with another revision is watched
    /// afresh.
    private var armed: [String: Int] = [:]
    /// The section whose list is being watched, and which watch it is. Another
    /// section can be another playlist, so it has a watch of its own, and the
    /// one before is let pass if it goes off.
    private var watchedSection: LiveSection?
    private var listWatch = 0

    init(metrics: LivePlaylistGuideMetrics, mirrored: Bool? = nil, store: LivePlaylistStore? = nil, library: LiveStore? = nil,
         logos: LiveChannelLogos? = nil) {
        self.store = store ?? .shared
        self.library = library ?? .shared
        playback = .shared
        canvas = LivePlaylistGuideCanvas(metrics: metrics, mirrored: mirrored, logos: logos)
        canvas.read = { [weak self] item, now in self?.row(item, from: now) ?? LivePlaylistGuideRow() }
        canvas.onShowing = { [weak self] ids, isMoving in self?.showing(ids, isMoving) }
    }

    // MARK: Coming and going

    /// Shows a section from its first row, at now. Choosing it in the sidebar
    /// has already told the store.
    func show(_ section: LiveSection, at now: Date = Date()) {
        self.section = section
        isListWaiting = false
        isRunning = true
        canvas.resumeReading()
        canvas.apply(currentList(), at: .zero, now: now)
        canvas.reportAgain()
    }

    /// The page is back. The list is taken again, as it may have changed.
    func start(at now: Date = Date()) {
        guard !isRunning else { return }
        isRunning = true
        canvas.resumeReading()
        follow(at: now)
        canvas.reportAgain()
        onChange?()
    }

    /// The page has gone, or shows Vivid's own channels again.
    func stop() {
        isRunning = false
        watched = []
        // Its logos, and the drawing still to come that would ask for more.
        canvas.stopReading()
        store.guide.stop()
    }

    /// About once a second while the guide shows.
    func tick(_ now: Date = Date()) {
        guard isRunning else { return }
        canvas.tick(now)
        if isListWaiting, !canvas.isMoving { listChanged() }
    }

    /// The list again, for when what's in it or its order was just changed
    /// here: a favourite moved, removed or sorted. Rows glide to their places.
    func reload(animated: Bool, at now: Date = Date()) {
        guard isRunning else { return }
        canvas.apply(currentList(), now: now, animated: animated)
        onChange?()
    }

    #if os(tvOS)
    /// The guide for the remote's rules.
    var navigation: LivePlaylistGuideNavigation.Guide {
        LivePlaylistGuideNavigation.Guide(list: canvas.list, now: canvas.now) { [canvas] in canvas.data(at: $0) }
    }
    #endif

    // MARK: The list

    /// The section's channels, watching for another reading of them.
    private func currentList() -> LivePlaylistGuideList {
        let section = section, store = store
        // Set again only after it has gone off, so watches don't pile up.
        guard watchedSection != section else { return LivePlaylistGuideList(section, in: store) }
        watchedSection = section
        listWatch += 1
        let watch = listWatch
        return withObservationTracking {
            LivePlaylistGuideList(section, in: store)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.listWatch == watch else { return }
                self.watchedSection = nil
                if self.isRunning { self.listChanged() }
            }
        }
    }

    /// The playlist was read again. Whoever is browsing keeps their row, by its
    /// channel and not its place in the list.
    private func listChanged() {
        guard isRunning else { return }
        guard !canvas.isMoving else {
            isListWaiting = true
            return
        }
        follow(at: canvas.now)
        onChange?()
    }

    private func follow(at now: Date) {
        isListWaiting = false
        let old = canvas.list, new = currentList()
        // Something else about the playlist can be what changed, such as how
        // many channels its guide has. The one before is still the one before.
        if !new.isSameReading(as: old) { previous = old }
        // Favourites are in the viewer's own order, or one they've just
        // chosen, and a group in the order it was filled, so it's the place
        // that's kept.
        guard !section.isPicked, let row = anchor, let place = new.place(of: row, from: old), place != row else {
            return canvas.apply(new, now: now)
        }
        var offset = canvas.offset
        offset.y += CGFloat(place - row) * canvas.guide.rowHeight
        let furthest = canvas.guide.contentSize(rows: new.count).height - canvas.bounds.height
        offset.y = min(max(0, offset.y), max(0, furthest))
        canvas.apply(new, at: offset, now: now)
        canvas.reportAgain()
    }

    /// The row to keep where it is: the one the box is on, or the first that's
    /// whole on screen.
    private var anchor: Int? {
        let shown = canvas.rowsOnScreen
        if let focus = canvas.focus, shown.contains(focus.row) { return focus.row }
        let height = canvas.guide.rowHeight
        guard height > 0, !shown.isEmpty else { return nil }
        return min(max(shown.lowerBound, Int(((canvas.offset.y - canvas.guide.rowsTopInset) / height).rounded(.up))), shown.upperBound - 1)
    }

    /// Where a box belongs in the list there is now. Its own channel's row, or
    /// the one that has taken its place.
    func followed(_ focus: LivePlaylistGuideFocus) -> LivePlaylistGuideFocus {
        var focus = focus
        if let row = list.index(of: focus.channelID, near: focus.row) {
            focus.row = row
        } else if let was = previous.index(of: focus.channelID, near: focus.row), let row = list.place(of: was, from: previous) {
            focus.row = row
        }
        return focus
    }

    // MARK: Rows

    private func row(_ item: LivePlaylistGuideItem, from now: Date) -> LivePlaylistGuideRow {
        let end = now.addingTimeInterval(Double(LiveStore.hoursAhead) * 3600)
        switch item.kind {
        case .heading:
            return LivePlaylistGuideRow(state: .listed)
        case .own:
            let status = library.status(item.id)
            let listed = status == .ready ? library.programmes(item.id, from: now, to: end) : []
            return LivePlaylistGuideRow(state: LiveGuideText.message(for: status).map { .message($0) } ?? .listed,
                                        programmes: playback.asItAirs(listed, on: item.id), revision: library.revision(item.id),
                                        isContinuous: true)
        case .broadcast:
            let programmes = store.guide.programmes(item.id, from: now, to: end)
            let event = store.guide.event(item.id)
            // Nothing is looked up for the many who have no such server.
            let records = LiveRecordings.shared.isOffered && store === LivePlaylistStore.shared
            let marks = records ? Dictionary(programmes.compactMap { programme in LiveRecordingMark.of(programme).map { (programme.id, $0) } }) { first, _ in first } : [:]
            return LivePlaylistGuideRow(state: event == nil && store.guide.knowledge(item.id) == .unread ? .reading : .listed, programmes: programmes,
                                        revision: revision(item.id), event: event,
                                        hasPast: store.broadcast(item.id).map { store.reach(of: $0) != nil } ?? false,
                                        isRecording: records && LiveRecordingMark.now(on: item.id) != nil, recordings: marks)
        }
    }

    private func showing(_ ids: [String], _ isMoving: Bool) {
        onScreen = ids
        self.isMoving = isMoving
        guard isRunning else { return }
        store.guide.show(ids, isMoving: isMoving)
        guard !isMoving else { return }
        let arrived = Set(ids).subtracting(watched)
        watch(ids)
        watchEdition()
        // Rows are made ready beside the screen before they're on it, and
        // nothing watches them there. One that has just come on is read
        // again, in case what it said has changed since, as it has for a
        // channel that was still loading. The canvas is still laying itself
        // out, so it's done next.
        if !arrived.isEmpty {
            Task { [weak self] in self?.reread(arrived) }
        }
        guard isListWaiting else { return }
        // The canvas is still laying itself out.
        Task { [weak self] in
            if let self, self.isListWaiting { self.listChanged() }
        }
    }

    private func reread(_ ids: Set<String>) {
        guard isRunning else { return }
        let before = ids.map { canvas.row($0)?.data }
        canvas.refresh(ids)
        if before != ids.map({ canvas.row($0)?.data }) { onChange?() }
    }

    /// A whole guide has every row in it, those off the screen too.
    private func watchEdition() {
        guard !isWatchingEdition else { return }
        isWatchingEdition = true
        withObservationTracking {
            _ = store.guide.edition
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatchingEdition = false
                guard self.isRunning else { return }
                self.canvas.refreshAll()
                self.watchEdition()
                self.onChange?()
            }
        }
    }

    /// Reads a row again when its guide arrives or changes.
    private func watch(_ ids: [String]) {
        watched = Set(ids)
        for id in ids {
            let current = revision(id)
            if armed[id] != current { arm(id, at: current) }
        }
        // Rows passed long ago and dropped by the guide since, whose watches
        // will never go off, aren't kept count of for ever.
        if armed.count > Self.armedKept { armed = armed.filter { watched.contains($0.key) } }
    }

    private static let armedKept = 1_000

    /// A playlist channel's titles and the marks on them change apart.
    private func revision(_ id: String) -> Int {
        id.hasPrefix(LiveBroadcast.prefix) ? store.guide.revision(id) &+ LiveRecordings.shared.revision &* 1_000_003 : library.revision(id)
    }

    /// One watch on a row's guide. It goes off once.
    private func arm(_ id: String, at revision: Int) {
        armed[id] = revision
        withObservationTracking {
            if id.hasPrefix(LiveBroadcast.prefix) {
                _ = (self.revision(id), store.guide.knowledge(id))
            } else {
                // What's playing has times of its own once it has drifted.
                _ = (library.revision(id), library.status(id), playback.airing)
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // A newer watch, set because the row had changed before this
                // was heard, stays as it is. The row is read again either way.
                if self.armed[id] == revision { self.armed[id] = nil }
                self.rowChanged(id)
            }
        }
    }

    private func rowChanged(_ id: String) {
        guard isRunning, watched.remove(id) != nil else { return }
        canvas.refresh([id])
        if onScreen.contains(id), !isMoving { watch(Array(watched) + [id]) }
        onChange?()
    }
}
