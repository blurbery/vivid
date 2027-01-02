import UIKit

/// The viewer's own groups of channels, the same from every menu on every
/// device. Like Favourites they exist for playlists, so without one nothing
/// here is offered.
@MainActor
enum LiveGroups {
    nonisolated static var addTitle: String { String(localized: "Add to Group", comment: "Live: opens the list of the viewer's own groups of channels, to put a channel in one") }
    nonisolated static var removeTitle: String { String(localized: "Remove from Group", comment: "Live: takes a channel out of the group that's showing") }
    nonisolated static var newTitle: String { String(localized: "New Group", comment: "Live: makes a group of channels. Also the title of the box where its name is typed") }
    nonisolated static var renameTitle: String { String(localized: "Rename Group", comment: "Live: gives one of the viewer's groups of channels another name. Also the title of the box where it's typed") }
    nonisolated static var deleteTitle: String { String(localized: "Delete Group", comment: "Live: deletes one of the viewer's groups of channels") }

    nonisolated static let addSymbol = "folder.badge.plus", removeSymbol = "folder.badge.minus", newSymbol = "plus", deleteSymbol = "trash"

    static var emptyTitle: String { String(localized: "No channels in this group yet", comment: "Live: one of the viewer's groups with no channels in it") }
    static var emptyWords: String {
        String(localized: "Press and hold a channel, then choose Add to Group.", comment: "Live: under No channels in this group yet")
    }

    private static var tooMany: String {
        String(localized: "No room for more in your groups. Take a channel out or delete a group first.",
               comment: "Live: a short note when a channel can't be put in a group, or a group made, because the viewer has as many as Vivid keeps")
    }

    private static var tooManyGroups: String {
        String(localized: "No room for another group. Delete one first.",
               comment: "Live: a short note when a group can't be made, because the viewer has as many groups as Vivid keeps")
    }

    /// Puts a channel of either kind in a group or takes it out, and says so in
    /// the short note Favourites has. A test's own store is changed without it.
    static func set(_ id: String, name: String, in group: LiveChannelGroup, _ isIn: Bool, store: LivePlaylistStore = .shared) {
        let name = store.noteName(ofChannel: id, or: name), result = store.setInGroup(group.id, id, isIn)
        // Renamed on another device since the menu opened, it's said as it is.
        guard store === LivePlaylistStore.shared, let group = store.channelGroup(group.id) else { return }
        switch result {
        case .done:
            LiveToast.show(isIn
                ? String(localized: "\(name) added to \(group.name)",
                         comment: "Live: a short note after a channel is put in one of the viewer's groups. The channel's name, then the group's")
                : String(localized: "\(name) removed from \(group.name)",
                         comment: "Live: a short note after a channel is taken out of one of the viewer's groups. The channel's name, then the group's"))
        case .tooMany, .tooManyGroups: LiveToast.show(tooMany, low: true)
        case .nothing: break
        }
    }

    /// Asks for a new group's name and makes it, with the channel it was asked
    /// from as its first. `ended` follows, and a way out without one too: Apple
    /// TV's page has to take its focus back.
    static func askForNew(with id: String, name: String, store: LivePlaylistStore = .shared, ended: @escaping () -> Void = {}) {
        let name = store.noteName(ofChannel: id, or: name)
        let question = LiveNameQuestion(title: newTitle, message: String(localized: "\(name) will be its first channel.",
                                                                         comment: "Live: where a new group's name is typed. The placeholder is a channel's name"),
                                        placeholder: String(localized: "Name"), button: String(localized: "Create"))
        LiveNameBox.show(question) { typed in
            // Someone else may be about to watch.
            if let typed, !TVSavedAccountStore.shared.showsSelector {
                switch store.addGroup(named: typed, with: id) {
                case .done:
                    if let group = store.channelGroups.last {
                        LiveToast.show(String(localized: "\(name) added to \(group.name)",
                                              comment: "Live: a short note after a channel is put in one of the viewer's groups. The channel's name, then the group's"))
                    }
                case .tooMany: LiveToast.show(tooMany, low: true)
                case .tooManyGroups: LiveToast.show(tooManyGroups, low: true)
                case .nothing: break
                }
            }
            ended()
        }
    }

    static func askToRename(_ id: String, store: LivePlaylistStore = .shared, saving: @escaping (() -> Void) -> Void = { $0() }, ended: @escaping () -> Void = {}) {
        guard let group = store.channelGroup(id) else { return ended() }
        LiveNameBox.show(LiveNameQuestion(title: renameTitle, text: group.name, placeholder: group.name)) { typed in
            if let typed, !TVSavedAccountStore.shared.showsSelector { saving { store.renameGroup(id, to: typed) } }
            ended()
        }
    }

    /// Asked first, as there's no way back. Cancel is where Apple TV's focus
    /// starts.
    static func askToDelete(_ id: String, store: LivePlaylistStore = .shared, deleting: @escaping (() -> Void) -> Void = { $0() }, ended: @escaping () -> Void = {}) {
        guard let group = store.channelGroup(id) else { return ended() }
        let box = UIAlertController(title: String(localized: "Delete “\(group.name)”?", comment: "Live: asks before deleting one of the viewer's groups of channels. The placeholder is its name"),
                                    message: String(localized: "Its channels stay in their playlists.", comment: "Live: under the question whether to delete a group"),
                                    preferredStyle: .alert)
        box.addAction(UIAlertAction(title: deleteTitle, style: .destructive) { _ in
            if !TVSavedAccountStore.shared.showsSelector { deleting { store.deleteGroup(id) } }
            ended()
        })
        let cancel = UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in ended() }
        box.addAction(cancel)
        box.overrideUserInterfaceStyle = .dark
        #if os(iOS)
        LiveNameBox.present(box)
        #else
        box.preferredAction = cancel
        // The menu it was chosen from hands focus back first.
        DispatchQueue.main.async {
            var top = LiveToast.keyWindow?.rootViewController
            while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
            guard let top else { return ended() }
            top.present(box, animated: true)
        }
        #endif
    }

    #if os(iOS)
    /// Add to Group, with the groups ticked where the channel already is.
    static func menu(for id: String, name: String) -> UIMenu {
        let store = LivePlaylistStore.shared
        let groups = store.channelGroups.map { group in
            let isIn = store.isInGroup(group.id, id)
            return UIAction(title: group.name, state: isIn ? .on : .off) { _ in set(id, name: name, in: group, !isIn) }
        }
        let new = UIAction(title: newTitle, image: UIImage(systemName: newSymbol)) { _ in askForNew(with: id, name: name) }
        return UIMenu(title: addTitle, image: UIImage(systemName: addSymbol), children: [
            UIMenu(options: .displayInline, children: groups), UIMenu(options: .displayInline, children: [new])
        ])
    }
    #endif
}
