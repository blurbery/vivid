#if os(iOS)
import SwiftUI
import UIKit

/// What holding a row of the sidebar offers, and the same for VoiceOver.
/// Hiding isn't marked as destructive and asks nothing: it deletes nothing,
/// and Undo stands on the page for a moment.
@MainActor
enum LiveTouchSidebarMenu: Hashable {
    case pin, unpin, moveToTop, moveUp, moveDown, rename, hide, edit
    case renameGroup, deleteGroup

    var title: String {
        switch self {
        case .pin: LiveTouchSidebarWords.pinCategory
        case .unpin: LiveTouchSidebarWords.unpinCategory
        case .moveToTop: LiveTouchSidebarWords.moveToTop
        case .moveUp: String(localized: "Move Up")
        case .moveDown: String(localized: "Move Down")
        case .rename: LiveRename.category
        case .hide: LiveTouchSidebarWords.hideCategory
        case .edit: LiveTouchSidebarWords.edit
        case .renameGroup: LiveGroups.renameTitle
        case .deleteGroup: LiveGroups.deleteTitle
        }
    }

    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .pin: LiveTouchSidebarWords.pinSymbol
        case .unpin: LiveTouchSidebarWords.unpinSymbol
        case .moveToTop: "arrow.up.to.line"
        case .moveUp: "arrow.up"
        case .moveDown: "arrow.down"
        case .rename: LiveRename.symbol
        case .hide: LiveTouchSidebarWords.hideSymbol
        case .edit: LiveTouchSidebarWords.editSymbol
        case .renameGroup: LiveRename.symbol
        case .deleteGroup: LiveGroups.deleteSymbol
        }
    }

    /// Drawn in red, as there's no way back.
    var isDestructive: Bool { self == .deleteGroup }

    /// A section at a time. Empty for My Channels and Favourites, which always
    /// stay at the top.
    static func sections(for section: LiveSection, in model: LiveSidebarModel) -> [[LiveTouchSidebarMenu]] {
        let canRise = model.canMove(section, by: -1)
        let changing: [LiveTouchSidebarMenu]
        switch section {
        case .library, .favourites: return []
        case .channelGroup:
            return [[.renameGroup] + (canRise ? [.moveUp] : []) + (model.canMove(section, by: 1) ? [.moveDown] : []), [.deleteGroup]]
        case .group where model.isPinned(section): changing = [.unpin, .rename]
        case .group: changing = (model.canPin(section) ? [.pin] : []) + (canRise ? [.moveToTop] : []) + [.rename, .hide]
        case .playlist: changing = (canRise ? [.moveUp] : []) + (model.canMove(section, by: 1) ? [.moveDown] : [])
        }
        return [changing, [.edit]].filter { !$0.isEmpty }
    }

    /// VoiceOver's actions, with a step up or down for a category too, as it
    /// can't drag one.
    static func actions(for section: LiveSection, in model: LiveSidebarModel) -> [LiveTouchSidebarMenu] {
        var all = Array(sections(for: section, in: model).joined())
        if case .group = section, let place = all.firstIndex(of: .edit) {
            let steps = (model.canMove(section, by: -1) ? [.moveUp] : []) + (model.canMove(section, by: 1) ? [LiveTouchSidebarMenu.moveDown] : [])
            all.insert(contentsOf: steps, at: place)
        }
        return all
    }

    /// `y` is how far down the list the row is, for Edit Sidebar to open with
    /// it there.
    /// `title` is the playlist's own for the row as the menu opened.
    static func perform(_ action: LiveTouchSidebarMenu, on section: LiveSection, titled title: String, stage: LiveTouchSidebarStage, y: CGFloat?) {
        let model = stage.model
        guard model.isStill(section, title) else { return }
        switch action {
        case .pin: stage.glide { model.pin(section) }
        case .unpin: stage.glide { model.unpin(section) }
        case .moveToTop: stage.glide { model.moveToTop(section) }
        case .moveUp: stage.glide { model.move(section, by: -1) }
        case .moveDown: stage.glide { model.move(section, by: 1) }
        case .rename:
            LiveRename.ask(model.renaming(section)) { save in
                stage.glide(save)
                stage.renamed(section)
            }
        case .hide:
            guard let undo = stage.glide({ model.hide(section) }) else {
                if model.isListed(section) { LiveToast.show(LiveSidebarModel.noRoom, low: true) }
                return
            }
            LiveTouchUndoNote.show(undo) { stage.glide { model.undo(undo) } }
        case .renameGroup:
            if case .channelGroup(let id) = section { LiveGroups.askToRename(id, saving: { save in stage.glide(save) }) }
        case .deleteGroup:
            if case .channelGroup(let id) = section { LiveGroups.askToDelete(id, deleting: { delete in stage.glide(delete) }) }
        case .edit:
            let row: LiveTouchSidebarEditLayout.Row? = switch section {
            case .library, .favourites, .channelGroup: nil
            case .playlist(let id): .playlist(id)
            case .group: model.editingPlace(of: section).map { .category($0.categoryID, in: $0.playlistID) }
            }
            stage.startEditing(at: row.flatMap { row in y.map { .init(row: row, y: $0) } })
        }
    }
}

/// Names a held row to the system's menu.
final class LiveTouchSidebarHeldRow: NSObject, NSCopying {
    let section: LiveSection

    init(section: LiveSection) { self.section = section }

    func copy(with zone: NSZone? = nil) -> Any { self }
}

/// Where the sections' rows are in the panel. SwiftUI draws them and the
/// menu is UIKit's, so that the row lifts on the same card as the guide's
/// rows do. Nothing is drawn again when these change.
@MainActor
final class LiveTouchSidebarPlaces {
    typealias RowID = LiveSidebarModel.Row.ID

    /// The list's own area. A row that has scrolled out of it can't be held.
    var list = CGRect.zero
    private var frames: [RowID: CGRect] = [:]
    /// The ones that exist now. What's known of the others is from before.
    private var here: Set<RowID> = []

    func set(_ frame: CGRect, for row: RowID) { frames[row] = frame }
    func appeared(_ row: RowID) { here.insert(row) }
    func disappeared(_ row: RowID) { here.remove(row) }

    func frame(of row: RowID) -> CGRect? { here.contains(row) ? frames[row] : nil }

    func row(at point: CGPoint) -> RowID? {
        guard list.contains(point) else { return nil }
        return here.first { frames[$0]?.contains(point) == true }
    }

    /// How far down the list a row is.
    func y(of row: RowID) -> CGFloat? { frame(of: row).map { $0.minY - list.minY } }
}
#endif
