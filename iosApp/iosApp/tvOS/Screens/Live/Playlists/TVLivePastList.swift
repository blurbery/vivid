#if os(tvOS)
import Foundation
import Observation

/// Past Programmes on Apple TV: everything one channel has had on, the newest
/// first, in the place of the guide it was opened from.
///
/// The list is one focus target, as the guide is. Where its box sits is plain
/// state here and the drawing is `canvas`'s, so moving through seven hundred
/// programmes makes and lays out nothing but the rows on screen. What's listed
/// comes from `LivePastProgrammes`.
@MainActor
@Observable
final class TVLivePastList {
    struct Row: Identifiable, Equatable {
        enum ID: Hashable, Sendable {
            /// Try Again, or that it's being asked for again.
            case status
            case programme(Date)
        }

        let id: ID
        /// Nil for the status.
        var programme: LivePastProgramme?
        /// What the status says.
        var words = ""
    }

    /// Rows under one heading at the left.
    struct Section: Equatable {
        /// Nil for the status, whose heading says what went wrong.
        let day: Date?
        let rows: Range<Int>
    }

    /// What the words above the list are about.
    enum Subject: Equatable {
        case programme(LivePastProgramme)
        /// Nothing to put the box on, or the box is on Try Again.
        case words(String)
    }

    /// Goes up when the rows change, for the VoiceOver list.
    private(set) var changes = 0
    /// Goes up when there are other rows, and not only other words.
    private(set) var arrangements = 0

    let item: LivePlaylistGuideItem
    let channel: LiveBroadcast
    @ObservationIgnored let past: LivePastProgrammes
    @ObservationIgnored let canvas: TVLivePastCanvas
    @ObservationIgnored private(set) var rows: [Row] = []
    @ObservationIgnored private(set) var sections: [Section] = []
    /// The box's place in `rows`.
    @ObservationIgnored private(set) var box: Int?
    /// The row that's playing.
    @ObservationIgnored private(set) var playing: Int?
    /// What's said where the rows would be while there are none.
    @ObservationIgnored private(set) var notice: String?
    /// It couldn't be read, so its status stays until it has been.
    @ObservationIgnored private var hasFailed = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var today: Date
    /// What the box is on, or what it says, may have changed.
    @ObservationIgnored var onChange: () -> Void = {}
    /// Its rows changed, so VoiceOver's list may have lost the one it was on.
    @ObservationIgnored var onRows: () -> Void = {}
    /// The moment of this channel on the screen, nil when something else plays
    /// or it's at live.
    @ObservationIgnored private let place: () -> Date?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(_ item: LivePlaylistGuideItem, channel: LiveBroadcast, store: LivePlaylistStore, isRightToLeft: Bool,
         calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date, place: @escaping () -> Date?) {
        self.item = item
        self.channel = channel
        self.calendar = calendar
        self.now = now
        self.place = place
        today = calendar.startOfDay(for: now())
        past = LivePastProgrammes(channel, store: store, calendar: calendar)
        canvas = TVLivePastCanvas(mirrored: isRightToLeft)
    }

    func open() {
        past.open()
        read()
        watch()
    }

    func close() {
        isClosed = true
        past.close()
    }

    /// Asked for again after a while away. What's listed stays meanwhile.
    func refresh() { past.open() }

    // MARK: What's listed

    private func watch() {
        withObservationTracking {
            _ = past.state
            _ = past.days
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isClosed else { return }
                self.read()
                self.watch()
            }
        }
    }

    private func read() {
        let days = past.days
        var status: String?
        notice = nil
        switch past.state {
        case .loading:
            if hasFailed { status = String(localized: "Loading…") } else if days.isEmpty { notice = String(localized: "Loading…") }
        case .listed:
            hasFailed = false
        case .empty:
            hasFailed = false
            notice = Self.nothing
        case .failed:
            hasFailed = true
            status = String(localized: "Try Again")
        }
        var new = status.map { [Row(id: .status, words: $0)] } ?? []
        var sections = new.isEmpty ? [] : [Section(day: nil, rows: 0..<1)]
        for day in days {
            sections.append(Section(day: day.date, rows: new.count..<(new.count + day.programmes.count)))
            new += day.programmes.map { Row(id: .programme($0.start), programme: $0) }
        }
        let old = box.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
        let isNew = new.map(\.id) != rows.map(\.id)
        rows = new
        self.sections = sections
        playing = playingRow()
        box = settled(old)
        draw(animated: false)
        changes &+= 1
        onChange()
        if isNew {
            arrangements &+= 1
            onRows()
        }
    }

    private static var nothing: String {
        String(localized: "Nothing to Play", comment: "A Live channel with no titles that can play")
    }

    /// The box stays on what it was on, or goes to what was on before that.
    /// From Try Again, once that has gone, it's the newest. A
    /// list that had nothing to put it on opens on what's playing, or on its
    /// first row.
    private func settled(_ old: Row.ID?) -> Int? {
        guard !rows.isEmpty else { return nil }
        if let old, let same = rows.firstIndex(where: { $0.id == old }) { return same }
        if case .programme(let start)? = old {
            return rows.firstIndex { $0.programme.map { $0.start <= start } ?? false } ?? rows.count - 1
        }
        return old == nil ? playing ?? 0 : 0
    }

    private func playingRow() -> Int? {
        guard let moment = place() else { return nil }
        // The newest first, so the first that had begun by then.
        return rows.firstIndex { $0.programme.map { $0.start <= moment } ?? false }
            .flatMap { moment < (rows[$0].programme?.end ?? .distantPast) ? $0 : nil }
    }

    private func draw(animated: Bool) {
        let titles = sections.map { section in TVLivePastCanvas.Section(title: title(of: section), rows: section.rows) }
        canvas.show(rows, sections: titles, filler: channelName, notice: notice, box: box, playing: playing, animated: animated)
    }

    /// A section's heading. The status has one only while it says what's wrong.
    func title(of section: Section) -> String {
        if let day = section.day { return TVLivePastText.heading(day, now: now(), calendar: calendar) }
        if case .failed = past.state { return Self.failed }
        return ""
    }

    private static var failed: String { String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded") }

    /// An hour nothing is known about goes by its channel, as it does in the
    /// player.
    private var channelName: String { item.name }

    /// About once a second: what's playing goes from one programme to the next,
    /// and a day ends.
    func timePassed() {
        let day = calendar.startOfDay(for: now())
        let playing = playingRow()
        guard playing != self.playing || day != today else { return }
        today = day
        self.playing = playing
        draw(animated: false)
        changes &+= 1
        onChange()
    }

    /// The viewer's clock reads another way now.
    func redraw() {
        canvas.forget()
        today = calendar.startOfDay(for: now())
        past.regroup()
        read()
    }

    // MARK: The remote

    var subject: Subject {
        guard let box else { return .words(notice ?? "") }
        if let programme = rows[box].programme { return .programme(programme) }
        if case .failed(let problem) = past.state { return .words(LiveSettingsCopy.failure(problem)) }
        return .words(rows[box].words)
    }

    /// A status that's gone is where VoiceOver's list has its words.
    var boxID: Row.ID { box.map { rows[$0].id } ?? .status }

    /// Up or Down. Held, it gathers speed as the guide does, and stops at
    /// either end.
    func move(_ step: Int, repeats: Int = 0) {
        guard let box, !rows.isEmpty else { return }
        let next = min(max(0, box + step * LivePlaylistGuideNavigation.stride(repeats: repeats, count: rows.count)), rows.count - 1)
        guard next != box else { return }
        self.box = next
        draw(animated: true)
        onChange()
    }

    /// VoiceOver's list moved.
    func listed(_ id: Row.ID) {
        guard let row = rows.firstIndex(where: { $0.id == id }), row != box else { return }
        box = row
        draw(animated: false)
        onChange()
    }

    /// What a press is for: a programme to play, or nil when there's none, as
    /// on Try Again, which this does itself.
    func press() -> LivePastProgramme? {
        guard let box else { return nil }
        if let programme = rows[box].programme { return programme.isKept ? programme : nil }
        if case .failed = past.state { past.tryAgain() }
        return nil
    }

    var programmes: [LivePastProgramme] { past.days.flatMap(\.programmes) }
}
#endif
