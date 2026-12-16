import SwiftUI

/// Says the typed address is another type of server than the one picked,
/// above the button that carries on as that type. The server address form
/// on iPhone, iPad and Apple TV, and Apple TV's Add Server form, show it.
struct ServerTypeNotice: View {
    let detected: MediaServerProvider
    let chosen: MediaServerProvider
    /// The Settings type in Apple TV's editor. Without one it is the
    /// first-run caption, which follows Dynamic Type on iPhone and iPad.
    var font: Font?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.requestSky)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: ServerTypeMismatch.title(for: detected))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.auroraInk)
                Text(verbatim: ServerTypeMismatch.detail(chosen: chosen))
                    .foregroundStyle(Color.auroraInkSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(NoticeFont(font: font))
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
        .onAppear {
            // It appears in place of an error, away from where VoiceOver is.
            AccessibilityNotification.Announcement(
                ServerTypeMismatch.title(for: detected) + " " + ServerTypeMismatch.detail(chosen: chosen)
            ).post()
        }
    }
}

private struct NoticeFont: ViewModifier {
    let font: Font?

    func body(content: Content) -> some View {
        if let font {
            content.font(font)
        } else {
            content.vividFont(.caption)
        }
    }
}
