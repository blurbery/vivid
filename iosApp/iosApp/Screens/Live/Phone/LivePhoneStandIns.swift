#if os(iOS)
import SwiftUI
import UIKit

// Delete this file once `feat/live-player` and the channel menu from
// `feat/live-shared` are merged. Both bring the real thing.

extension View {
    /// The preview's place with the page's buttons over the picture.
    func livePreviewSlot<Controls: View>(cornerRadius: CGFloat, @ViewBuilder controls: () -> Controls) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius).overlay { controls() }
    }
}

/// The channel menu.
@MainActor
enum LiveChannelMenu {
    static func uiMenu(for channel: LiveChannel, onEdit: @escaping () -> Void) -> UIMenu {
        let store = LiveStore.shared
        let index = store.channels.firstIndex { $0.id == channel.id } ?? 0
        var moves: [UIAction] = []
        if index > 0 {
            moves.append(UIAction(title: String(localized: "Move Up"), image: UIImage(systemName: "arrow.up")) { _ in store.move(channel.id, by: -1) })
        }
        if index < store.channels.count - 1 {
            moves.append(UIAction(title: String(localized: "Move Down"), image: UIImage(systemName: "arrow.down")) { _ in store.move(channel.id, by: 1) })
        }
        let first = [
            UIAction(title: String(localized: "Start Over"), image: UIImage(systemName: "arrow.counterclockwise")) { _ in LivePlayback.shared.startOver(channel: channel.id) },
            UIAction(title: String(localized: "Edit Channel"), image: UIImage(systemName: "slider.horizontal.3")) { _ in onEdit() },
            UIAction(title: String(localized: "Shuffle Again"), image: UIImage(systemName: "shuffle")) { _ in store.shuffleAgain(channel.id) }
        ]
        let remove = UIAction(title: String(localized: "Remove"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in store.remove(channel.id) }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: first), UIMenu(options: .displayInline, children: moves),
            UIMenu(options: .displayInline, children: [remove])
        ])
    }
}
#endif
