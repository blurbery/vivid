#if os(tvOS)
import SwiftUI
import UIKit

/// Brings up the system keyboard for one line of text when `request` goes
/// up, without a text field on the page to take focus or draw the system's
/// white platter. The button that asked keeps focus, and has it again when
/// the keyboard goes.
struct TVLiveTextEntry: UIViewRepresentable {
    /// Goes up each time the keyboard should open.
    let request: Int
    /// What the keyboard starts with, and its prompt.
    let text: String
    let prompt: String
    /// The text when Done is pressed. Not called when Menu backs out.
    let onDone: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextField {
        let field = Field()
        // Out of sight, but still able to become first responder.
        field.alpha = 0
        field.delegate = context.coordinator
        field.returnKeyType = .done
        field.autocorrectionType = .no
        context.coordinator.handled = request
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.onDone = onDone
        guard request != context.coordinator.handled else { return }
        context.coordinator.handled = request
        field.text = text
        field.placeholder = prompt
        // Becoming first responder is what presents the keyboard on tvOS.
        DispatchQueue.main.async { field.becomeFirstResponder() }
    }

    /// Never a focus target of its own.
    private final class Field: UITextField {
        override var canBecomeFocused: Bool { false }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var handled = 0
        var onDone: (String) -> Void = { _ in }

        func textFieldDidEndEditing(_ textField: UITextField, reason: UITextField.DidEndEditingReason) {
            guard reason == .committed else { return }
            onDone(textField.text ?? "")
        }
    }
}
#endif
