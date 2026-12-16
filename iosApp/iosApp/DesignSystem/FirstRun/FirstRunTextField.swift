#if os(iOS)
import SwiftUI
import UIKit

enum AuroraFieldContentType {
    case username
    case password
    case url

    var textContentType: UITextContentType {
        switch self {
        case .username: .username
        case .password: .password
        case .url: .URL
        }
    }
}

enum AuroraFieldKeyboard {
    case `default`
    case url
    case number

    var keyboardType: UIKeyboardType {
        switch self {
        case .default: .default
        case .url: .URL
        case .number: .numberPad
        }
    }
}

extension View {
    /// The glass a first-run field, card or pill sits on: the main button's
    /// surface with a quieter rim, which brightens while `isLit`.
    func firstRunGlass(in shape: some InsettableShape, isLit: Bool = false, interactive: Bool = false) -> some View {
        background { shape.fill(Color.white.opacity(isLit ? 0.12 : 0.06)) }
            .vividGlass(in: shape, interactive: interactive)
            .overlay { shape.strokeBorder(Color.white.opacity(isLit ? 0.60 : 0.22), lineWidth: 1) }
    }
}

/// A labelled first-run text field on glass. It draws its own placeholder,
/// and its rim brightens while focused; secure fields can offer a reveal
/// button. A group of fields under one heading can hide their own captions
/// and name themselves in their placeholders.
struct AuroraTextField<F: Hashable>: View {
    private let label: Text
    @Binding private var text: String
    private let placeholder: Text
    private let focus: FocusState<F?>.Binding
    private let equals: F
    private let isSecure: Bool
    private let showsRevealToggle: Bool
    private let showsCaption: Bool
    private let contentType: AuroraFieldContentType?
    private let keyboard: AuroraFieldKeyboard
    private let submitLabel: SubmitLabel
    private let onSubmit: () -> Void

    @State private var isRevealed = false

    init(
        label: LocalizedStringKey,
        text: Binding<String>,
        placeholder: LocalizedStringKey? = nil,
        focus: FocusState<F?>.Binding,
        equals: F,
        isSecure: Bool = false,
        showsRevealToggle: Bool = false,
        showsCaption: Bool = true,
        contentType: AuroraFieldContentType? = nil,
        keyboard: AuroraFieldKeyboard = .default,
        submitLabel: SubmitLabel = .next,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.init(
            label: Text(label),
            text: text,
            placeholder: placeholder.map { Text($0) } ?? Text(verbatim: ""),
            focus: focus,
            equals: equals,
            isSecure: isSecure,
            showsRevealToggle: showsRevealToggle,
            showsCaption: showsCaption,
            contentType: contentType,
            keyboard: keyboard,
            submitLabel: submitLabel,
            onSubmit: onSubmit
        )
    }

    init(
        label: Text,
        text: Binding<String>,
        placeholder: Text = Text(verbatim: ""),
        focus: FocusState<F?>.Binding,
        equals: F,
        isSecure: Bool = false,
        showsRevealToggle: Bool = false,
        showsCaption: Bool = true,
        contentType: AuroraFieldContentType? = nil,
        keyboard: AuroraFieldKeyboard = .default,
        submitLabel: SubmitLabel = .next,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.label = label
        _text = text
        self.placeholder = placeholder
        self.focus = focus
        self.equals = equals
        self.isSecure = isSecure
        self.showsRevealToggle = showsRevealToggle
        self.showsCaption = showsCaption
        self.contentType = contentType
        self.keyboard = keyboard
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
    }

    private var isFocused: Bool { focus.wrappedValue == equals }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FirstRunMetrics.cornerRadius)
        VStack(alignment: .leading, spacing: 8) {
            if showsCaption {
                FirstRunFieldCaption(label: label)
            }
            HStack(spacing: 10) {
                ZStack(alignment: .leading) {
                    if text.isEmpty {
                        placeholder
                            .foregroundStyle(Color.auroraInkTertiary)
                            .allowsHitTesting(false)
                            // With no caption the placeholder names the
                            // field, which the field's own label already says.
                            .accessibilityHidden(!showsCaption)
                    }
                    entry
                }
                if showsRevealToggle {
                    revealButton
                }
            }
            .font(.system(size: 17))
            .padding(.horizontal, 16)
            .frame(height: FirstRunMetrics.controlHeight)
            .firstRunGlass(in: shape, isLit: isFocused)
            .animation(VividTheme.springAnimation, value: isFocused)
        }
    }

    @ViewBuilder
    private var field: some View {
        if isSecure && !isRevealed {
            SecureField(text: $text) { Text(verbatim: "") }
        } else {
            TextField(text: $text) { Text(verbatim: "") }
        }
    }

    private var entry: some View {
        field
            .focused(focus, equals: equals)
            .textContentType(contentType?.textContentType)
            .keyboardType(keyboard.keyboardType)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(submitLabel)
            .onSubmit(onSubmit)
            .foregroundStyle(Color.auroraInk)
            .tint(Color.auroraAccent)
            .accessibilityLabel(label)
    }

    private var revealButton: some View {
        Button {
            isRevealed.toggle()
        } label: {
            Image(systemName: isRevealed ? "eye.slash.fill" : "eye.fill")
                .foregroundStyle(isFocused ? Color.auroraInkSecondary : Color.auroraInkTertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRevealed ? Text("Hide password") : Text("Show password"))
    }
}
#endif
