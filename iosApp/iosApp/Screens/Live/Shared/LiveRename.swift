import SwiftUI
import UIKit

/// Giving a playlist's category or channel a name of the viewer's own, the
/// same from every menu. An iPhone or iPad asks in the
/// system's box and Apple TV with the system keyboard. Vivid's own channels
/// have a Name in Edit Channel, and none of this.
@MainActor
enum LiveRename {
    nonisolated static let symbol = "pencil"

    nonisolated static var category: String {
        String(localized: "Rename Category", comment: "Live: gives a playlist's category a name of the viewer's own. Also the title of the box where it's typed")
    }

    nonisolated static var channel: String {
        String(localized: "Rename Channel", comment: "Live: gives a playlist's channel a name of the viewer's own. Also the title of the box where it's typed")
    }

    static func title(_ renaming: LiveRenaming) -> String { renaming.isCategory ? category : channel }

    /// Under the box's title.
    static func message(_ renaming: LiveRenaming) -> String {
        String(localized: "Leave it empty to use \(renaming.playlist)’s own name, \(renaming.ownName).",
               comment: "Live: where a playlist's category or channel is renamed. The playlist's name, then what the playlist calls it")
    }

    /// Said when there's no room for another name.
    static var tooManyCategories: String {
        String(localized: "Too many categories are renamed. Give one its own name back first.",
               comment: "Live: a short note when a category can't be renamed because the viewer has renamed as many as Vivid keeps")
    }

    static var tooMany: String {
        String(localized: "Too many channels are renamed. Give one its own name back first.",
               comment: "Live: a short note when a channel can't be renamed because the viewer has renamed as many as Vivid keeps")
    }

    /// Opens the box or the keyboard. With no room for another name it says so
    /// instead, before anything is typed. `saving` is given the save to make,
    /// so a page can move its rows with it. `ended` follows, and a way out
    /// without saving too: Apple TV's page has to take its focus back.
    static func ask(_ renaming: LiveRenaming?, saving: @escaping (() -> Void) -> Void = { $0() }, ended: @escaping () -> Void = {}) {
        guard let renaming else { return }
        guard LivePlaylistStore.shared.hasRoom(for: renaming) else { return sayFull(renaming) }
        LiveNameBox.show(.init(title: title(renaming), message: message(renaming), text: renaming.name, placeholder: renaming.ownName)) { typed in
            // Someone else may be about to watch.
            if let typed, !TVSavedAccountStore.shared.showsSelector { saving { save(renaming, typed) } }
            ended()
        }
    }

    static func save(_ renaming: LiveRenaming, _ typed: String) {
        guard LivePlaylistStore.shared.rename(renaming, to: typed) else { return sayFull(renaming) }
        // What's playing plays on, under its new name.
        LiveBroadcastPlayback.shared.namesChanged()
    }

    private static func sayFull(_ renaming: LiveRenaming) {
        LiveToast.show(renaming.isCategory ? tooManyCategories : tooMany, low: true)
    }
}

/// What a name is asked for with. Apple TV's keyboard shows only the
/// placeholder and what's been typed.
struct LiveNameQuestion {
    let title: String
    var message: String?
    var text = ""
    let placeholder: String
    var button = String(localized: "Save")
}

#if os(iOS)
/// The system's own box with a text field, over whatever is showing. It stays,
/// with what's been typed, while the page under it changes, as when an iPhone
/// Duo unfolds.
@MainActor
enum LiveNameBox {
    /// `done` has nil when it's left without saving.
    static func show(_ question: LiveNameQuestion, done: @escaping (String?) -> Void) {
        let box = UIAlertController(title: question.title, message: question.message, preferredStyle: .alert)
        box.addTextField { field in
            field.text = question.text
            field.placeholder = question.placeholder
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.accessibilityLabel = question.title
        }
        let save = UIAlertAction(title: question.button, style: .default) { [weak box] _ in done(box?.textFields?.first?.text ?? "") }
        box.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done(nil) })
        box.addAction(save)
        box.preferredAction = save
        box.overrideUserInterfaceStyle = .dark
        box.view.tintColor = .white
        present(box)
    }

    static func present(_ box: UIAlertController) {
        Task {
            // The menu it was chosen from may still be on its way out, and
            // UIKit won't present over that.
            await Task.yield()
            for _ in 0..<20 where PrismCenter.topViewController()?.presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let top = PrismCenter.topViewController(), top.presentedViewController == nil, !(top is UIAlertController) else { return }
            top.present(box, animated: true)
        }
    }
}
#else
/// Brings up the system keyboard with no text field on the page to take focus,
/// as `TVLiveTextEntry` does, from any page. What had focus has it again when
/// the keyboard goes.
@MainActor
final class LiveNameBox: NSObject, UITextFieldDelegate {
    private static var open: LiveNameBox?

    private let field = Field()
    private let done: (String?) -> Void

    private final class Field: UITextField {
        override var canBecomeFocused: Bool { false }
    }

    /// `done` has nil when it's left without saving.
    static func show(_ question: LiveNameQuestion, done: @escaping (String?) -> Void) {
        guard let window = LiveToast.keyWindow else { return }
        open?.field.removeFromSuperview()
        let box = LiveNameBox(question, done: done)
        open = box
        window.addSubview(box.field)
        // Becoming first responder is what presents the keyboard. The menu it
        // was chosen from hands focus back first.
        DispatchQueue.main.async { box.field.becomeFirstResponder() }
    }

    private init(_ question: LiveNameQuestion, done: @escaping (String?) -> Void) {
        self.done = done
        super.init()
        field.alpha = 0
        field.text = question.text
        field.placeholder = question.placeholder
        field.returnKeyType = .done
        field.autocorrectionType = .no
        field.delegate = self
    }

    func textFieldDidEndEditing(_ textField: UITextField, reason: UITextField.DidEndEditingReason) {
        // Back leaves it as it was.
        done(reason == .committed ? textField.text ?? "" : nil)
        field.removeFromSuperview()
        if Self.open === self { Self.open = nil }
    }
}
#endif
