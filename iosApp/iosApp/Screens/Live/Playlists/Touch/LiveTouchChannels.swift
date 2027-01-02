#if os(iOS)
import SwiftUI
import UIKit

/// What a touch guide of a playlist or Favourites asks its page for.
enum LiveTouchGuideRequest {
    /// A later title on one of Vivid's own channels, which opens its sheet.
    case programme(LiveProgramme)
    case editOrder
}

/// Presses and menus for the channels a playlist's guide lists, the same on
/// iPhone, iPad and iPhone Duo.
@MainActor
enum LiveTouchChannels {
    /// The channel in the preview, whichever player has it.
    static var playingID: String? {
        LiveBroadcastPlayback.shared.channelID ?? LivePlayback.shared.channelID
    }

    /// The first press plays a channel in the preview, the second opens it
    /// full screen. A playlist's channel goes through live TV's own player,
    /// and one of Vivid's own through the player it has always had. A
    /// heading has nothing to play.
    static func press(_ item: LivePlaylistGuideItem) {
        switch item.kind {
        case .heading:
            break
        case .own:
            let store = LiveStore.shared
            if store.status(item.id) == .failed { store.retry(item.id) } else { LivePlayback.shared.press(channel: item.id) }
        case .broadcast:
            guard let channel = LivePlaylistStore.shared.broadcast(item.id) else { return }
            LiveBroadcastPlayback.shared.press(channel)
        }
    }

    // MARK: Favourites

    static var editOrderTitle: String { String(localized: "Edit Order", comment: "Live: lets the viewer drag their favourite channels into another order") }
    static var sortByTitle: String { String(localized: "Sort By") }

    /// Edit Order only changes the viewer's own order, so it goes back to it
    /// first.
    static func beginEditingOrder() {
        LivePlaylistStore.shared.setFavouriteSort(.custom)
    }

    /// Leaves a channel out of its playlist's lists. It plays on if it's
    /// playing, stays in Favourites, and Undo stands on the page for a moment.
    static func hide(_ id: String, named name: String) {
        let store = LivePlaylistStore.shared
        guard let undo = store.hideChannel(id, named: name) else {
            // One that has gone from the list says nothing.
            if store.broadcast(id) != nil, !store.canHideChannels { LiveToast.show(LiveSidebarModel.tooManyHidden, low: true) }
            return
        }
        LiveTouchUndoNote.show(undo) { store.undo(undo) }
    }

    /// What pressing and holding a channel offers in a playlist and in
    /// Favourites, as the system's own menu. Build it as the menu opens, so
    /// it shows the channel as it is then.
    ///
    /// A playlist's channel: Add to Favourites, or Remove once it is one, Add
    /// to Group, Rename Channel and Hide Channel. In a group: Remove from Group
    /// in place of hiding. In Favourites: Remove, Add to Group, Rename Channel,
    /// then Edit Order and Sort By. One of Vivid's own channels has its Name in
    /// Edit Channel instead. A
    /// channel whose past can be played has that over all of it, and Add to
    /// Multiview is over that while another channel plays.
    /// `onHidden` is told once a channel has gone from the list.
    /// `held` is the programme recording is about: a later title, or what's on
    /// at the time that's chosen. Nil for now. `isTitle` when the title itself
    /// was held, which has no past to offer beside it. `isGap` at a later time
    /// nothing is known about, which isn't what's on now.
    static func menu(for item: LivePlaylistGuideItem, in section: LiveSection, held: LiveProgramme? = nil, isTitle: Bool = false, isGap: Bool = false, onHidden: @escaping () -> Void = {},
                     onEditOrder: @escaping () -> Void) -> UIMenu {
        let store = LivePlaylistStore.shared
        let isFavourite = store.isFavourite(item.id)
        let mark = UIAction(title: isFavourite ? LiveFavouriteMark.removeTitle : LiveFavouriteMark.addTitle, image: UIImage(systemName: isFavourite ? "heart.slash" : "heart")) { _ in
            LiveFavouriteMark.set(item.id, name: item.name, !isFavourite)
        }
        let rename = UIAction(title: LiveRename.channel, image: UIImage(systemName: LiveRename.symbol)) { _ in
            LiveRename.ask(store.renaming(channel: item.id))
        }
        let recording = isGap ? [] : recording(item, held)
        let past = (isTitle && !recording.isEmpty ? [] : LiveTouchPastOffer.rows(for: item).map(action)) + recording
        let earlier = multiview(item) + (past.isEmpty ? [] : [UIMenu(options: .displayInline, children: past)])
        let group = LiveGroups.menu(for: item.id, name: item.name)
        if case .channelGroup(let id) = section {
            let out = UIAction(title: LiveGroups.removeTitle, image: UIImage(systemName: LiveGroups.removeSymbol)) { _ in
                if let group = store.channelGroup(id) { LiveGroups.set(item.id, name: item.name, in: group, false) }
            }
            let rows: [UIMenuElement] = [mark, group, out] + (item.kind == .broadcast ? [rename] : [])
            return earlier.isEmpty ? UIMenu(children: rows) : UIMenu(children: earlier + [UIMenu(options: .displayInline, children: rows)])
        }
        guard section == .favourites else {
            guard item.kind == .broadcast, section.playlistID != nil else { return UIMenu(children: [mark, group]) }
            let leave = UIAction(title: LiveTouchSidebarWords.hideChannel, image: UIImage(systemName: LiveTouchSidebarWords.hideSymbol)) { _ in
                hide(item.id, named: item.ownName)
                onHidden()
            }
            return earlier.isEmpty ? UIMenu(children: [mark, group, rename, leave])
                : UIMenu(children: earlier + [UIMenu(options: .displayInline, children: [mark, group, rename, leave])])
        }
        let current = store.favouriteSort
        let sorts = LiveFavouriteSort.allCases.map { sort in
            UIAction(title: sort.title, state: sort == current ? .on : .off) { _ in store.setFavouriteSort(sort) }
        }
        let sortBy = UIMenu(title: sortByTitle, subtitle: current.title, children: sorts)
        let edit = UIAction(title: editOrderTitle, image: UIImage(systemName: "arrow.up.arrow.down")) { _ in
            beginEditingOrder()
            onEditOrder()
        }
        return UIMenu(children: earlier + [
            UIMenu(options: .displayInline, children: item.kind == .broadcast ? [mark, group, rename] : [mark, group]),
            UIMenu(options: .displayInline, children: [edit, sortBy])
        ])
    }

    private static func multiview(_ item: LivePlaylistGuideItem) -> [UIMenu] {
        guard offersMultiview(item) else { return [] }
        let add = UIAction(title: LiveMultiviewText.add, image: UIImage(systemName: "rectangle.grid.2x2")) { _ in addToMultiview(item) }
        return [UIMenu(options: .displayInline, children: [add])]
    }

    /// Record on Server, or its opposite for one that's set. It names the
    /// programme, so there's no doubt which it is.
    private static func recording(_ item: LivePlaylistGuideItem, _ held: LiveProgramme?) -> [UIMenuElement] {
        guard item.kind == .broadcast, let offer = LiveRecordingOffer.offer(for: item.id, held) else { return [] }
        let image = offer.symbol.flatMap { UIImage(systemName: $0) }
        if let lengths = offer.lengths {
            return [UIMenu(title: offer.title, image: image, children: lengths.map { length in UIAction(title: length.title) { _ in length.perform() } })]
        }
        return [UIAction(title: offer.title, subtitle: offer.subject(), image: image) { _ in offer.perform() }]
    }

    private static func action(_ offer: LiveTouchPastOffer) -> UIAction {
        UIAction(title: offer.title, image: UIImage(systemName: offer.symbol)) { _ in offer.perform() }
    }

    /// The same menu, item for item, as VoiceOver actions. Sort By's choices
    /// follow it by name.
    static func actions(for item: LivePlaylistGuideItem, in section: LiveSection, held: LiveProgramme? = nil, isGap: Bool = false, onHidden: @escaping () -> Void = {},
                        onEditOrder: @escaping () -> Void) -> [UIAccessibilityCustomAction] {
        actions(of: menu(for: item, in: section, held: held, isGap: isGap, onHidden: onHidden, onEditOrder: onEditOrder))
    }

    /// Any menu's rows as VoiceOver actions, a submenu's with its name.
    static func actions(of menu: UIMenu) -> [UIAccessibilityCustomAction] {
        flat(menu, under: menu.title.isEmpty ? nil : menu.title).map { name, action in
            UIAccessibilityCustomAction(name: name) { _ in
                MainActor.assumeIsolated { action.performWithSender(nil, target: nil) }
                return true
            }
        }
    }

    private static func flat(_ menu: UIMenu, under title: String?) -> [(String, UIAction)] {
        var found: [(String, UIAction)] = []
        for child in menu.children {
            if let action = child as? UIAction {
                // A group the channel is in already takes it out.
                let title = title == LiveGroups.addTitle && action.state == .on ? LiveGroups.removeTitle : title
                let name = [title, action.title, action.subtitle].compactMap { $0 }.joined(separator: ", ")
                found.append((name, action))
            } else if let submenu = child as? UIMenu {
                found += flat(submenu, under: submenu.title.isEmpty ? title : submenu.title)
            }
        }
        return found
    }

    /// Whether a favourite that's picked up is still where the drag left it.
    /// The order can change on another device meanwhile, and then the drag's
    /// travel no longer says where the channel should go.
    static func isHeld(_ id: String, at place: Int, in order: [String]) -> Bool {
        order.indices.contains(place) && order[place] == id
    }

    /// Edit Order's steps for VoiceOver and a keyboard, which can't drag.
    static func moveActions(for id: String, done: @escaping () -> Void) -> [UIAccessibilityCustomAction] {
        let store = LivePlaylistStore.shared
        let listed = store.favourites.map(\.id)
        guard let place = listed.firstIndex(of: id) else { return [] }
        var actions: [UIAccessibilityCustomAction] = []
        if place > 0 {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Up")) { _ in
                MainActor.assumeIsolated {
                    store.moveFavourite(id, by: -1)
                    done()
                }
                return true
            })
        }
        if place < listed.count - 1 {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Down")) { _ in
                MainActor.assumeIsolated {
                    store.moveFavourite(id, by: 1)
                    done()
                }
                return true
            })
        }
        return actions
    }
}

/// Where a playlist's guide is scrolled to, up and down. The page above both
/// layouts keeps it, so after a fold, Split View or a resize the next layout's
/// guide opens where the last one was.
@MainActor
final class LiveTouchGuidePlace {
    /// The app's own, for as long as it's open.
    static let shared = LiveTouchGuidePlace()

    private(set) var section = LiveSection.library
    /// The row at the top of the guide, and how much of it has scrolled past.
    private(set) var row = 0
    private(set) var part: CGFloat = 0

    /// How far down the section's guide is, in rows. Nil for another section.
    func rows(in section: LiveSection) -> CGFloat? {
        self.section == section ? CGFloat(row) + part : nil
    }

    func remember(_ section: LiveSection, offset: CGFloat, rowHeight: CGFloat) {
        guard rowHeight > 0 else { return }
        let rows = max(0, offset) / rowHeight
        self.section = section
        row = Int(rows.rounded(.down))
        part = rows - rows.rounded(.down)
    }

    /// A channel chosen in Search, which its section's guide opens at, whether
    /// that's on the page already or not.
    private var wanted: (section: LiveSection, channelID: String)?

    /// By its ID, as the list can be read again before a guide gets to it.
    func bring(_ channelID: String, in section: LiveSection) { wanted = (section, channelID) }

    /// How far down a list the channel is brought to the top, with the row
    /// before it over it, which says there's more.
    static func rows(to channelID: String, in list: LivePlaylistGuideList) -> CGFloat? {
        list.index(of: channelID).map { CGFloat(max(0, $0 - 1)) }
    }

    func takeWanted(in section: LiveSection) -> String? {
        guard let wanted, wanted.section == section else { return nil }
        self.wanted = nil
        return wanted.channelID
    }

    /// Another section starts at its first row.
    func reset(to section: LiveSection) {
        self.section = section
        row = 0
        part = 0
    }
}

/// Scrolls a guide by itself while a picked-up row is held near its top or
/// bottom edge, as a list does while one of its rows is dragged.
@MainActor
final class LiveTouchEdgeScroll {
    /// How near an edge the finger has to be, and the most it scrolls in a
    /// second.
    static let reach: CGFloat = 64
    static let fastest: CGFloat = 620

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    /// Asked every frame: how far to scroll, in points, for this long.
    var step: (_ seconds: CFTimeInterval) -> Void = { _ in }

    /// Points a second: up (negative) near the top edge, down near the
    /// bottom, faster the nearer the finger is.
    static func speed(touch: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        if touch < top + reach { return -fastest * min(1, max(0, (top + reach - touch) / reach)) }
        if touch > bottom - reach { return fastest * min(1, max(0, (touch - (bottom - reach)) / reach)) }
        return 0
    }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame))
        last = 0
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        let seconds = last == 0 ? link.duration : link.targetTimestamp - last
        last = link.targetTimestamp
        step(min(0.05, max(0, seconds)))
    }
}

/// The glass capsule that finishes Edit Order, at the end of the guide's
/// header.
struct LiveTouchDoneButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Done")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.vividTextPrimary)
                .padding(.horizontal, 16)
                .frame(minHeight: 34)
                .vividGlass(in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(LivePhonePressStyle())
        .hoverEffect(.highlight)
    }
}

/// One thing VoiceOver can land on in a guide that's a drawing. It asks
/// where it is and what it says when VoiceOver needs it.
final class LiveTouchGuideElement: UIAccessibilityElement {
    var frame: (() -> CGRect?)?
    var value: (() -> String?)?
    var activate: (() -> Void)?
    var actions: (() -> [UIAccessibilityCustomAction])?
    var focused: (() -> Void)?

    override var accessibilityFrame: CGRect {
        get {
            guard let container = accessibilityContainer as? UIView, let frame = frame?() else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(frame, in: container)
        }
        set {}
    }

    override var accessibilityValue: String? {
        get { value?() }
        set {}
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions?() }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }

    override func accessibilityElementDidBecomeFocused() { focused?() }
}

/// A place a hardware keyboard's focus can land. Return or Space presses it.
/// It takes no touches, so the guide under it scrolls and presses as ever.
final class LiveTouchFocusTarget: UIView {
    var activate: (() -> Void)?

    override var canBecomeFocused: Bool { true }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    func place(_ frame: CGRect, radius: CGFloat) {
        guard frame != self.frame else { return }
        self.frame = frame
        focusEffect = UIFocusHaloEffect(roundedRect: bounds, cornerRadius: radius, curve: .continuous)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Taken here so the press that began on this target also ends on it.
        if !presses.contains(where: { $0.type == .select }) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) {
            activate?()
        } else {
            super.pressesEnded(presses, with: event)
        }
    }
}
#endif
