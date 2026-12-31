#if os(iOS)
import SwiftUI

/// What stands under the preview on iPhone before there's a channel, and the
/// type the page's words are set in.
struct LivePhoneInfo: View {
    @State private var store = LiveStore.shared

    nonisolated static let who = VividTextStyle(size: 13, weight: .semibold)
    nonisolated static let title = VividTextStyle(size: 22, weight: .bold)
    nonisolated static let detail = VividTextStyle(size: 15, weight: .medium)
    nonisolated static let when = VividTextStyle(size: 14, weight: .medium)
    nonisolated static let button: CGFloat = 44

    /// The words, with 14 points above them and as much below.
    nonisolated static func height(_ typeSize: DynamicTypeSize) -> CGFloat {
        line(who, 18, typeSize) + line(title, 27, typeSize) + line(detail, 21, typeSize) + line(when, 20, typeSize) + 42
    }

    /// The design's own line height, or what larger text needs.
    nonisolated static func line(_ style: VividTextStyle, _ height: CGFloat, _ typeSize: DynamicTypeSize) -> CGFloat {
        max(height, style.lineHeight(for: typeSize))
    }

    var body: some View {
        if store.channels.isEmpty { LivePhoneNothingOn() }
    }
}

private struct LivePhoneNothingOn: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing on yet", comment: "Live with no channels")
                .vividFont(LivePhoneInfo.title)
                .foregroundStyle(Color.vividTextPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Choose a collection, series, studio or person, and it plays around the clock like a channel of your own.")
                .vividFont(size: 15)
                .foregroundStyle(Color.vividTextBody)
                .lineSpacing(2.25)
                .lineLimit(4)
                .minimumScaleFactor(0.8)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LivePhoneRoundButton: View {
    let symbol: String
    var isOverVideo = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.vividTextPrimary)
                .frame(width: LivePhoneInfo.button, height: LivePhoneInfo.button)
                .contentShape(Circle())
            if isOverVideo {
                icon.vividPlayerGlass(in: Circle())
            } else {
                icon.vividGlass(in: Circle())
            }
        }
        .buttonStyle(LivePhonePressStyle())
    }
}

/// Dims while it's held, as every button on the page does.
struct LivePhonePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}
#endif
