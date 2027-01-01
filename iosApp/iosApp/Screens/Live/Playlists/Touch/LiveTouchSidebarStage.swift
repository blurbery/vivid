#if os(iOS)
import SwiftUI

/// Joins Live's page to its sidebar, which is drawn above the tab bar and so
/// outside the page. The page says where its guide is; the sidebar says when
/// it opens and closes.
///
/// `page` stays nil for anyone without a playlist, and then nothing of the
/// sidebar exists.
@MainActor
@Observable
final class LiveTouchSidebarStage {
    static let shared = LiveTouchSidebarStage()

    /// Where Live's page is, in the window's coordinates.
    struct Page: Equatable {
        /// What the page keeps clear at its leading edge.
        var leading: CGFloat
        /// The top of the guide, and of its first row.
        var guideTop: CGFloat
        var rowsTop: CGFloat
        /// iPad and the open iPhone Duo's layout.
        var isWide: Bool
    }

    /// Nil unless Live is the page on screen and there's a playlist.
    private(set) var page: Page?
    /// The pages that have said where they are, the newest last. As one
    /// layout takes over from another both are there for a moment, in either
    /// order, and whichever stays keeps the sidebar.
    @ObservationIgnored private var pages: [(owner: UUID, page: Page)] = []
    /// A picture has the whole screen, and the sidebar isn't there at all.
    var isCovered = false
    /// Whether it's open, or on its way there.
    private(set) var isOpen = false
    /// Goes up each time it opens, so its list can bring the current section
    /// into sight.
    private(set) var opens = 0
    /// Live has been seen with no playlist since one was last on the page.
    @ObservationIgnored var sawNoPlaylists = false
    /// A row of Edit Sidebar, and how far down the panel's list it was when it
    /// was chosen from its menu.
    struct EditStart: Equatable {
        let row: LiveTouchSidebarEditLayout.Row
        let y: CGFloat
    }

    /// Edit Sidebar is in the panel, in the sections' place. It's here and not
    /// in the list, so it stays as it is while the page under it swaps one
    /// layout for another.
    private(set) var isEditing = false
    @ObservationIgnored private(set) var editStart: EditStart?
    /// Goes up with each row hidden, shown again or moved here, so the
    /// sections glide to their new places. The page beside the panel changes
    /// as it always has.
    private(set) var glides = 0
    /// The category that was just renamed, for the list to keep in sight:
    /// under A to Z it can go a long way. Another rename is another one.
    private(set) var followed: (id: LiveSidebarModel.Row.ID, time: Int)?
    /// Add Playlist was chosen. The page shows the form.
    var isAddingPlaylist = false
    @ObservationIgnored weak var controller: LiveTouchSidebarController?
    /// What it lists, in the order and words every device shares.
    @ObservationIgnored let model = LiveSidebarModel()

    func open() { controller?.settle(open: true) }
    func close() { controller?.settle(open: false) }

    @discardableResult
    func glide<Result>(_ change: () -> Result) -> Result {
        glides += 1
        return change()
    }

    func renamed(_ section: LiveSection) {
        guard model.sort == .name, !model.isPinned(section) else { return }
        followed = (.section(section), (followed?.time ?? 0) + 1)
    }

    func startEditing(at start: EditStart? = nil) {
        guard !isEditing else { return }
        editStart = start
        isEditing = true
        controller?.contentsChanged()
    }

    /// Done, and a panel that has closed. Everything was saved as it was
    /// changed.
    func stopEditing() {
        guard isEditing else { return }
        isEditing = false
        editStart = nil
        controller?.contentsChanged()
    }

    /// Called by the sidebar itself as it turns towards open or closed.
    func turned(open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if open {
            opens += 1
            // Every playlist's categories are about to show.
            model.opened()
        }
    }

    /// Where the guide is, from a page that's showing.
    func show(_ page: Page, from owner: UUID) {
        pages.removeAll { $0.owner == owner }
        pages.append((owner, page))
        if self.page != page { self.page = page }
    }

    /// A page has gone: another tab, a pushed page or no playlist.
    func leave(_ owner: UUID) {
        pages.removeAll { $0.owner == owner }
        let next = pages.last?.page
        if page != next { page = next }
        if next == nil {
            isOpen = false
            isCovered = false
            stopEditing()
        }
    }
}

/// Live's sidebar above the tab bar. It's in the shell, not the page, so it
/// opens over the bar and stays as it is while the page under it swaps one
/// layout for another. Without a playlist it's nothing at all.
struct LiveTouchSidebarLayer: View {
    var body: some View {
        if let page = LiveTouchSidebarStage.shared.page, !LiveTouchSidebarStage.shared.isCovered {
            LiveTouchSidebarHost(page: page)
                .ignoresSafeArea()
        }
    }
}

private struct LiveTouchSidebarHost: UIViewControllerRepresentable {
    let page: LiveTouchSidebarStage.Page

    func makeUIViewController(context: Context) -> LiveTouchSidebarController {
        LiveTouchSidebarController(page: page)
    }

    func updateUIViewController(_ controller: LiveTouchSidebarController, context: Context) {
        controller.page = page
    }
}
#endif
