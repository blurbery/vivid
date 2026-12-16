import SwiftUI

/// Says the typed address is another type of server than the one picked,
/// above the button that carries on as that type. The server address form
/// on iPhone, iPad and Apple TV, and Apple TV's Add Server form, show it.
struct ServerTypeNotice: View {
    let detected: MediaServerProvider
    let chosen: MediaServerProvider
    /// The first-run caption, or the Settings type in Apple TV's editor.
    var font: Font = .vividCaption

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
        .font(font)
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
