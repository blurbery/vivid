#if os(tvOS)
import Foundation
import Observation

/// Edit Sidebar on Apple TV: every playlist's categories, hidden ones too, to
/// hide, show and put in order.
///
/// The list is one focus target, as the guide is. Where its box sits is plain
/// state here and the drawing is `canvas`'s, so moving through hundreds of
/// categories makes and lays out nothing but the rows on screen. A press hides
/// or shows, a hold picks a category up, and from there `LiveEditOrderRemote`
/// decides: Favourites' Edit Order and this are moved by one rule.
///
/// Everything is saved as it's done, and an order once, as the row is put
/// down.
@MainActor
@Observable
final class TVLiveSidebarEditing {
    struct Row: Identifiable, Equatable {
        enum ID: Hashable, Sendable {
            case playlist(String)
            /// The line under a playlist whose new categories stay hidden. It
            /// never has the box.
            case note(String)
            case category(playlistID: String, id: String)

            /// The section this row has in the sidebar itself.
            var section: LiveSection? {
                switch self {
                case .playlist(let id): .playlist(id: id)
                case .note: nil
                case .category(let playlistID, let id): LiveSidebarModel.section(id, in: playlistID)
                }
            }

            @MainActor init?(_ section: LiveSection, in sidebar: LiveSidebarModel) {
                switch section {
                case .library, .favourites, .channelGroup: return nil
                case .playlist(let id): self = .playlist(id)
                case .group:
                    guard let place = sidebar.editingPlace(of: section) else { return nil }
                    self = .category(playlistID: place.playlistID, id: place.categoryID)
                }
            }
        }

        let id: ID
        var title: String
        /// A hidden category.
        var isHidden = false
        /// How many channels a category has, when another has its name.
        var count: Int?
        /// A category that's pinned, which has a pin for its eye.
        var isPinned = false
        /// Its playlist, when another that's pinned has its name.
        var playlist: String?
        /// A playlist's button says Show All, not Hide All.
        var showsAll = false
        /// A playlist after the first has a little room above it.
        var hasGapAbove = false

        var isCategory: Bool { if case .category = id { true } else { false } }
        var isNote: Bool { if case .note = id { true } else { false } }
        /// "Pinned", over the pinned categories. It never has the box either.
        var isHeading: Bool { id == .playlist(LiveSidebarModel.pinsID) }
        /// What a press would do, which another device can change.
        func isSamePress(as other: Row) -> Bool { id == other.id && isHidden == other.isHidden && showsAll == other.showsAll }
        /// What's small at a category's end.
        @MainActor var words: String? { playlist ?? count.map(LiveSettingsCopy.channels) }
    }

    /// The small line under the title: what the remote does where the box is.
    enum Hint: Equatable {
        case hide, show, unpin, hideAll, showAll, carry, done

        var words: String {
            switch self {
            case .hide: String(localized: "Press to hide · Hold to move", comment: "Live on Apple TV, Edit Sidebar: what the remote does on a category that shows")
            case .show: String(localized: "Press to show · Hold to move", comment: "Live on Apple TV, Edit Sidebar: what the remote does on a hidden category")
            case .unpin: String(localized: "Press to unpin · Hold to move", comment: "Live on Apple TV, Edit Sidebar: what the remote does on a pinned category")
            case .hideAll: String(localized: "Press to hide every category that isn’t pinned", comment: "Live on Apple TV, Edit Sidebar: what the remote does on a playlist")
            case .showAll: String(localized: "Press to show every category", comment: "Live on Apple TV, Edit Sidebar: what the remote does on a playlist with something hidden")
            case .carry: String(localized: "Press to place · Back to cancel", comment: "Live on Apple TV, Edit Sidebar: what the remote does while a category is picked up")
            case .done: String(localized: "Changes are saved", comment: "Live on Apple TV, Edit Sidebar: said while Done has focus. Every change is saved as it's made")
            }
        }
    }

    /// The category that's picked up.
    private struct Lift {
        let playlistID: String
        let id: String
        /// Its playlist's categories as it was picked up. Any others came
        /// from somewhere else.
        let before: [String]
    }

    // MARK: Observed by the panel

    private(set) var hint = Hint.hide
    /// Done has the remote, not the list.
    private(set) var isOnDone = false
    private(set) var isCarrying = false
    /// The list has scrolled, so it fades out at its top.
    private(set) var isScrolled = false
    /// Goes up when the rows change, for the VoiceOver list.
    private(set) var changes = 0

    // MARK: Not observed

    @ObservationIgnored let canvas: TVLiveSidebarEditCanvas
    @ObservationIgnored private(set) var rows: [Row] = []
    /// The rows the box can be on, by their place in `rows`.
    @ObservationIgnored private var stops: [Int] = []
    /// The box's place in `rows`.
    @ObservationIgnored private(set) var box: Int?
    @ObservationIgnored private var remote = LiveEditOrderRemote()
    @ObservationIgnored private var lift: Lift?
    /// The press that's down, or was last, has done what it was for: nothing
    /// more comes of it as it's let go.
    @ObservationIgnored private var isPressSpent = false
    /// The row Select went down on. The list can change before it comes up,
    /// and then the press isn't for the row that's under the box.
    @ObservationIgnored private var pressed: Row?
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var hasFinished = false
    @ObservationIgnored private let sidebar: LiveSidebarModel
    /// The list or Done is to have focus now, which wasn't the one that did.
    @ObservationIgnored var onFocus: () -> Void = {}
    /// Something was hidden, which can be the section that was open.
    @ObservationIgnored var onHidden: () -> Void = {}
    /// Back with nothing picked up.
    @ObservationIgnored var onLeave: () -> Void = {}
    /// There was no room for a change.
    @ObservationIgnored var onRefused: () -> Void = {}

    /// Opens on a section's row, or on the first category there is.
    init(sidebar: LiveSidebarModel, isRightToLeft: Bool, on section: LiveSection?) {
        self.sidebar = sidebar
        canvas = TVLiveSidebarEditCanvas(mirrored: isRightToLeft)
        canvas.onScrolled = { [weak self] in
            if self?.isScrolled != $0 { self?.isScrolled = $0 }
        }
        take(Self.rows(sidebar.editing))
        let wanted = section.flatMap { Row.ID($0, in: sidebar) }
        box = rows.firstIndex { $0.id == wanted } ?? rows.firstIndex(where: \.isCategory) ?? stops.first
        refreshHint()
        draw(animated: false, centred: true)
        watch()
    }

    static func rows(_ playlists: [LiveSidebarModel.Editing]) -> [Row] {
        var rows: [Row] = []
        for (place, playlist) in playlists.enumerated() {
            rows.append(Row(id: .playlist(playlist.id), title: playlist.name, showsAll: playlist.hasHidden, hasGapAbove: place > 0))
            if playlist.hidesNew { rows.append(Row(id: .note(playlist.id), title: newStayHidden)) }
            rows += playlist.categories.map {
                Row(id: .category(playlistID: playlist.id, id: $0.id), title: $0.name, isHidden: $0.isHidden, count: $0.count,
                    isPinned: $0.isPinned, playlist: $0.playlist)
            }
        }
        return rows
    }

    static var newStayHidden: String {
        String(localized: "New categories stay hidden.", comment: "Live, Edit Sidebar: under a playlist after Hide All, of categories its service adds later")
    }

    static func allTitle(showsAll: Bool) -> String {
        showsAll ? String(localized: "Show All", comment: "Live: shows everything that was hidden on a playlist again")
            : String(localized: "Hide All", comment: "Live, Edit Sidebar: hides every category of a playlist")
    }

    /// What VoiceOver says of a category or a channel.
    static func state(isHidden: Bool) -> String {
        isHidden ? String(localized: "Hidden", comment: "Live with VoiceOver: a category or channel that's left out of the lists")
            : String(localized: "Shown", comment: "Live with VoiceOver: a category or channel that's in the lists")
    }

    /// Where the box goes when its row has gone: the category that took its
    /// place, or with none after it the row before. It never crosses into
    /// another playlist on the way down.
    static func heir<ID: Hashable>(of place: Int, in old: [(id: ID, isCategory: Bool)], among new: Set<ID>) -> ID? {
        guard old.indices.contains(place) else { return nil }
        for next in old[(place + 1)...] {
            guard next.isCategory else { break }
            if new.contains(next.id) { return next.id }
        }
        return old[..<place].last { new.contains($0.id) }?.id
    }

    /// The row the box is on. Nil once Done has the remote.
    var boxID: Row.ID? { isOnDone ? nil : box.map { rows[$0].id } }

    // MARK: The remote, on the list

    /// One press of Up or Down, or one repeat while it's held. Held, it
    /// gathers speed through a long list as the guide does, and stops at
    /// either end.
    func move(_ direction: LivePlaylistGuideNavigation.Direction, repeats: Int = 0) {
        guard !isOnDone, direction == .up || direction == .down, let box else {
            // Nothing to put the box on yet: Done can still be reached.
            if self.box == nil, direction == .up, !isOnDone { goToDone() }
            return
        }
        if let lift {
            guard let range = categories(of: lift.playlistID) else { return }
            let step = LivePlaylistGuideNavigation.stride(repeats: repeats, count: range.count)
            return follow(remote.handle(direction == .up ? .up : .down, row: box - range.lowerBound, id: lift.id, count: range.count, by: step))
        }
        guard let place = stops.firstIndex(of: box) else { return }
        let step = LivePlaylistGuideNavigation.stride(repeats: repeats, count: stops.count)
        let next = min(max(0, place + (direction == .up ? -step : step)), stops.count - 1)
        guard next != place else {
            if direction == .up, repeats == 0 { goToDone() }
            return
        }
        self.box = stops[next]
        refreshHint()
        draw(animated: true)
    }

    /// A press, as it's let go: hides or shows a category, or all of a
    /// playlist's.
    func press() {
        guard !isPressSpent, lift == nil, !isOnDone, let box, pressed?.isSamePress(as: rows[box]) != false else { return }
        toggle(rows[box])
    }

    /// Select has been held long enough: the category is picked up, and the
    /// button is still down.
    func hold() {
        guard !isPressSpent, lift == nil, !isOnDone, let box, pressed == nil || pressed?.id == rows[box].id,
              case .category(let playlistID, let id) = rows[box].id,
              let range = categories(of: playlistID) else { return }
        isPressSpent = true
        lift = Lift(playlistID: playlistID, id: id, before: ids(in: range))
        follow(remote.handle(.selectDown, row: box - range.lowerBound, id: id, count: range.count))
    }

    /// Select went down or came up.
    func select(isDown: Bool) {
        guard !isOnDone else { return }
        if isDown {
            isPressSpent = false
            pressed = box.map { rows[$0] }
        }
        guard let lift, let box, let range = categories(of: lift.playlistID) else { return }
        isPressSpent = true
        follow(remote.handle(isDown ? .selectDown : .selectUp, row: box - range.lowerBound, id: lift.id, count: range.count))
    }

    /// Takes a picked-up category home, or leaves when there's none.
    func back() {
        guard let lift, let box, let range = categories(of: lift.playlistID) else { return onLeave() }
        follow(remote.handle(.back, row: box - range.lowerBound, id: lift.id, count: range.count))
    }

    /// Down from Done.
    func leaveDone() {
        guard isOnDone, box != nil else { return }
        isOnDone = false
        refreshHint()
        draw(animated: true)
        onFocus()
    }

    private func goToDone() {
        isOnDone = true
        refreshHint()
        draw(animated: true)
        onFocus()
    }

    private func follow(_ action: LiveEditOrderRemote.Action) {
        guard let lift else { return }
        switch action {
        // The box only moves by itself with nothing picked up.
        case .stay, .moveBox, .leave: return
        case .pickUp: break
        case .carry(_, let place): carry(to: place)
        case .putDown: putDown()
        case .takeHome(_, let place):
            carry(to: place)
            // Nothing was saved, so there's nothing to put back.
            self.lift = nil
        }
        // Down again where it was picked up from.
        if self.lift?.id == lift.id, remote.lifted == nil { self.lift = nil }
        if isCarrying != (self.lift != nil) { isCarrying = self.lift != nil }
        refreshHint()
        draw(animated: true)
        // What came in while it was up and was only kept in step with.
        if self.lift == nil { reload() }
    }

    /// The picked-up category goes to another place in its playlist, and the
    /// box with it. Only the list here has it until it's put down.
    private func carry(to place: Int) {
        guard let lift, let box, let range = categories(of: lift.playlistID), range.contains(range.lowerBound + place) else { return }
        let row = rows.remove(at: box)
        rows.insert(row, at: range.lowerBound + place)
        self.box = range.lowerBound + place
    }

    private func putDown() {
        guard let lift, let box, let range = categories(of: lift.playlistID) else { return }
        self.lift = nil
        guard ids(in: range) != lift.before else { return }
        place(lift.id, in: lift.playlistID, at: box - range.lowerBound, of: lift.before)
    }

    private func place(_ id: String, in playlistID: String, at place: Int, of listed: [String]) {
        if sidebar.place(id, in: playlistID, at: place, of: listed) { return }
        // One that another device had moved meanwhile isn't for want of room.
        if sidebar.editing.first(where: { $0.id == playlistID })?.categories.map(\.id) == listed { onRefused() }
    }

    /// Ends whatever is under way: the panel is closing or VoiceOver's list is
    /// taking over. A category that's up stays where it is now.
    func settle() {
        guard lift != nil else { return }
        remote.drop()
        putDown()
        isCarrying = false
        reload()
        // Put down where it was, there's nothing new to read, and it still
        // looks picked up.
        refreshHint()
        draw(animated: true)
    }

    /// The panel has gone. Nothing more is followed.
    func finish() {
        hasFinished = true
        remote.drop()
        lift = nil
    }

    // MARK: VoiceOver's list

    func toggle(_ row: Row) {
        switch row.id {
        case .note: return
        case .playlist(let id): sidebar.toggleAll(in: id, showsAll: row.showsAll)
        case .category(let playlistID, let id):
            // One that has gone from the playlist isn't for want of room.
            if !sidebar.setHidden(!row.isHidden, id, in: playlistID),
               sidebar.editing.contains(where: { $0.id == playlistID && $0.categories.contains { $0.id == id } }) { onRefused() }
        }
        reload()
        onHidden()
    }

    /// VoiceOver's list moved, so the box is there when it's drawn again.
    func listed(_ id: Row.ID) {
        guard let place = rows.firstIndex(where: { $0.id == id }) else { return }
        if isOnDone { isOnDone = false }
        box = place
        refreshHint()
        draw(animated: false)
    }

    /// Done has focus without the list having handed it over, as VoiceOver
    /// moves it.
    func listedDone() {
        if !isOnDone { isOnDone = true }
        refreshHint()
        // The drawn list has no box now either, for when it's back.
        draw(animated: false)
    }

    func canMove(_ id: Row.ID, by offset: Int) -> Bool {
        guard case .category(let playlistID, _) = id, let range = categories(of: playlistID),
              let place = rows.firstIndex(where: { $0.id == id }) else { return false }
        return range.contains(place + offset)
    }

    /// A step past the next category, hidden or not.
    func move(_ id: Row.ID, by offset: Int) {
        guard canMove(id, by: offset), case .category(let playlistID, let category) = id, let range = categories(of: playlistID),
              let place = rows.firstIndex(where: { $0.id == id }) else { return }
        listed(id)
        self.place(category, in: playlistID, at: place + offset - range.lowerBound, of: ids(in: range))
        reload()
    }

    // MARK: The rows

    /// Where a playlist's categories are in `rows`.
    private func categories(of playlistID: String) -> Range<Int>? {
        func isOwn(_ row: Row) -> Bool { if case .category(playlistID, _) = row.id { true } else { false } }
        guard let first = rows.firstIndex(where: isOwn), let last = rows.lastIndex(where: isOwn) else { return nil }
        return first..<last + 1
    }

    private func ids(in range: Range<Int>) -> [String] {
        rows[range].compactMap { if case .category(_, let id) = $0.id { id } else { nil } }
    }

    private func take(_ new: [Row]) {
        rows = new
        stops = new.indices.filter { !new[$0].isNote && !new[$0].isHeading }
    }

    /// The store's rows again, after a change here or from another device. The
    /// box stays on its row, or goes to the one that took its place.
    private func reload() {
        guard !hasFinished else { return }
        var new = Self.rows(sidebar.editing), hasEndedLift = false
        if let lift {
            let isOwn: (Row) -> Bool = { if case .category(lift.playlistID, _) = $0.id { true } else { false } }
            let now = new.filter(isOwn)
            if now.map(\.id) == lift.before.map({ .category(playlistID: lift.playlistID, id: $0) }) {
                // The same categories in the same order: it's still up, and
                // where it has been carried to.
                let known = Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0) })
                var carried = rows.filter(isOwn).compactMap { known[$0.id] }.makeIterator()
                for place in new.indices where isOwn(new[place]) { new[place] = carried.next() ?? new[place] }
            } else {
                // The places either side of it no longer mean what they did.
                // It's put down where the order now has it, and nothing is
                // moved for it.
                remote.drop()
                self.lift = nil
                isCarrying = false
                hasEndedLift = true
            }
        }
        guard new != rows else {
            if hasEndedLift {
                refreshHint()
                draw(animated: true)
            }
            return
        }
        let old = rows, was = box
        take(new)
        if let was {
            let id = old[was].id
            let next = new.contains { $0.id == id } ? id
                : Self.heir(of: was, in: old.map { ($0.id, $0.isCategory) }, among: Set(stops.map { new[$0].id }))
            box = new.firstIndex { $0.id == next } ?? stops.first
        } else {
            box = new.firstIndex(where: \.isCategory) ?? stops.first
        }
        changes &+= 1
        refreshHint()
        draw(animated: true)
    }

    /// The categories can change from another device, or as a playlist is
    /// read, at any time.
    private func watch() {
        guard !isWatching, !hasFinished else { return }
        isWatching = true
        withObservationTracking {
            _ = sidebar.editing
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatching = false
                self.reload()
                self.watch()
            }
        }
    }

    private func refreshHint() {
        let next: Hint
        if lift != nil {
            next = .carry
        } else if isOnDone || box == nil {
            next = .done
        } else if let box, rows[box].isCategory {
            next = rows[box].isPinned ? .unpin : rows[box].isHidden ? .show : .hide
        } else {
            next = box.map { rows[$0].showsAll } == true ? .showAll : .hideAll
        }
        if next != hint { hint = next }
    }

    private func draw(animated: Bool, centred: Bool = false) {
        canvas.show(rows, box: isOnDone ? nil : box, lifted: lift == nil ? nil : box, animated: animated, centred: centred)
    }
}
#endif
