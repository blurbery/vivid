#if os(tvOS)
import SwiftUI

/// Setting up a channel, where the guide was: Add to Live, its name and its
/// options on the left, and its line-up on the right, which crosses over
/// into the new order whenever an option changes.
struct TVLiveSetup: View {
    let model: TVLiveModel
    let setup: TVLiveModel.Setup
    var focus: FocusState<TVLivePage.Target?>.Binding

    enum Row: Hashable {
        case commit, name, order, unwatched, tonightsFilm
    }

    @State private var name = ""

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                row(.commit, setup.isEditing ? String(localized: "Done") : String(localized: "Add to Live"), value: nil) {
                    model.commitSetup()
                }
                nameRow
                if setup.draft.candidate.source.kind == .series {
                    row(.order, String(localized: "Episodes"),
                        value: setup.options.playsInOrder
                            ? String(localized: "In Order", comment: "A Live series channel plays its episodes in order")
                            : String(localized: "Shuffle")) {
                        model.set { $0.playsInOrder.toggle() }
                    }
                }
                row(.unwatched, String(localized: "Unwatched Only", comment: "A Live channel leaves out titles already watched"),
                    value: Self.onOff(setup.options.unwatchedOnly)) {
                    model.set { $0.unwatchedOnly.toggle() }
                }
                if setup.draft.hasFilms {
                    row(.tonightsFilm, LiveGuideText.tonightsFilm, value: Self.onOff(setup.options.tonightsFilm)) {
                        model.set { $0.tonightsFilm.toggle() }
                    }
                }
            }
            .frame(width: 700)
            .focusSection()
            // The rows' boxes reach 28 points past the page's left margin,
            // so their words line up with the channel names.
            .padding(.leading, -28)
            .padding(.top, 20)

            LiveLineUpView(draft: setup.draft, options: setup.options, style: .television, flight: model.flight)
                .frame(width: 950, alignment: .topLeading)
                .padding(.leading, 118)
                .padding(.top, 26)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand { model.leaveDesk() }
        .onAppear { name = setup.options.name ?? setup.draft.candidate.name }
    }

    private static func onOff(_ isOn: Bool) -> String {
        isOn ? String(localized: "On") : String(localized: "Off")
    }

    private func row(_ row: Row, _ title: String, value: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 24) {
                Text(verbatim: title)
                    .font(.system(size: 29, weight: .semibold))
                Spacer(minLength: 0)
                if let value {
                    Text(verbatim: value)
                        .font(.system(size: 26, weight: .medium))
                        .opacity(0.65)
                }
            }
        }
        .buttonStyle(RowStyle(ring: model.ring))
        .focused(focus, equals: .option(row))
        .disabled(model.isLanding)
    }

    /// The name is a text field in a row's clothes, so a press brings up
    /// the system keyboard. An empty name keeps the source's own.
    private var nameRow: some View {
        let isFocused = focus.wrappedValue == .option(.name)
        return HStack(spacing: 24) {
            Text("Name")
                .font(.system(size: 29, weight: .semibold))
                .layoutPriority(1)
            TextField(setup.draft.candidate.name, text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .medium))
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Color.vividSecondaryText)
                // The field keeps a margin of its own inside its edge.
                .padding(.trailing, -Self.fieldMargin)
                .focused(focus, equals: .option(.name))
                .onSubmit { commitName() }
                .accessibilityLabel(Text("Name"))
        }
        .foregroundStyle(isFocused ? Color.white : Color.vividTextStrong)
        .padding(.horizontal, 28)
        .frame(height: 74)
        .background { RowBackground(ring: model.ring, isFocused: isFocused) }
    }

    private static let fieldMargin: CGFloat = 32

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let own = setup.draft.candidate.name
        if trimmed.isEmpty { name = setup.options.name ?? own }
        model.set { options in
            if !trimmed.isEmpty { options.name = trimmed == own ? nil : trimmed }
        }
    }

    private struct RowBackground: View {
        let ring: Color
        let isFocused: Bool

        var body: some View {
            ZStack {
                Capsule().fill(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255))
                Capsule().strokeBorder(ring, lineWidth: 4)
            }
            .opacity(isFocused ? 1 : 0)
            .animation(.easeOut(duration: VividTheme.normalDuration), value: isFocused)
        }
    }

    private struct RowStyle: ButtonStyle {
        let ring: Color

        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label, ring: ring)
        }

        private struct Label<Content: View>: View {
            let label: Content
            let ring: Color
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .foregroundStyle(isFocused ? Color.white : Color.vividTextStrong)
                    .lineLimit(1)
                    .padding(.horizontal, 28)
                    .frame(height: 74)
                    .background { RowBackground(ring: ring, isFocused: isFocused) }
            }
        }
    }
}
#endif
