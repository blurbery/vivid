#if os(iOS)
import UIKit

/// The items of a channel's press-and-hold menu.
///
/// A stand-in with the agreed signature, so the wide page builds until the
/// shared one arrives. The shared file replaces this one.
@MainActor
enum LiveChannelMenu {
    static func uiMenu(for channel: LiveChannel, onEdit: @escaping () -> Void) -> UIMenu {
        let store = LiveStore.shared
        let playback = LivePlayback.shared
        let id = channel.id
        let index = store.channels.firstIndex { $0.id == id }
        func item(_ title: String, _ symbol: String, attributes: UIMenuElement.Attributes = [],
                  _ run: @escaping @MainActor () -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in run() }
        }
        var playing = [item(String(localized: "Start Over"), "arrow.counterclockwise") { playback.startOver(channel: id) }]
        if playback.channelID == id, !playback.isWithTimetable {
            playing.append(item(String(localized: "Back to Live"), "dot.radiowaves.left.and.right") { playback.backToLive(channel: id) })
        }
        var arranging = [item(String(localized: "Edit Channel"), "slider.horizontal.3", onEdit)]
        if !(channel.source.kind == .series && channel.options.playsInOrder) {
            arranging.append(item(String(localized: "Shuffle Again"), "shuffle") { store.shuffleAgain(id) })
        }
        if let index, index > 0 {
            arranging.append(item(String(localized: "Move Up"), "arrow.up") { store.move(id, by: -1) })
        }
        if let index, index < store.channels.count - 1 {
            arranging.append(item(String(localized: "Move Down"), "arrow.down") { store.move(id, by: 1) })
        }
        let remove = item(String(localized: "Remove"), "trash", attributes: .destructive) { store.remove(id) }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: playing),
            UIMenu(options: .displayInline, children: arranging),
            UIMenu(options: .displayInline, children: [remove]),
        ])
    }
}
#endif
