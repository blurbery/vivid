import SwiftUI

/// Says the typed address is another type of server than the one picked,
/// above the button that carries on as that type. The server address form
/// on iPhone, iPad and Apple TV, and Apple TV's Add Server form, show it.
struct ServerTypeNotice: View {
    let detected: MediaServerProvider
    let chosen: MediaServerProvider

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
        .font(.vividCaption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }
}
