#if os(tvOS)
import SwiftUI

/// The A to Z jump on library and For You pages, as a native menu offering
/// All, # and A to Z. `nil` means All.
struct TVAlphabetMenu: View {
    let selected: String?
    var scalesOnFocus = true
    let onSelect: (String?) -> Void

    private static let letters = ["All", "#"] + (65...90).compactMap { UnicodeScalar($0).map(String.init) }

    var body: some View {
        Menu {
            ForEach(Self.letters, id: \.self) { letter in
                Button { onSelect(letter == "All" ? nil : letter) } label: {
                    // "All" stays the menu's own identity; only its label is translated.
                    let title = letter == "All" ? String(localized: "All") : letter
                    if (selected ?? "All") == letter {
                        Label(title, systemImage: "checkmark")
                    } else { Text(title) }
                }
            }
        } label: {
            selected.map { Text("A–Z · \($0)") } ?? Text("A–Z")
        }
        .menuStyle(.button)
        .buttonStyle(TVBrowseControlPillStyle(active: selected != nil, scalesOnFocus: scalesOnFocus))
        .accessibilityLabel(selected.map { Text("Jump to title, \($0)") } ?? Text("Jump to title, All"))
    }
}
#endif
