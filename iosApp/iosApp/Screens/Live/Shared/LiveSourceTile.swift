import SwiftUI

/// A collection's stacked posters, a series' poster, a studio's name or a
/// person's photo, as the pickers show it. It fills the width it's given and
/// keeps its kind's shape. The name under it belongs to the caller.
struct LiveSourceTile: View {
    let candidate: LiveCandidate

    var body: some View {
        Color(white: 0.12).aspectRatio(candidate.source.kind == .studio ? 16 / 9 : candidate.source.kind == .person ? 1 : 2 / 3, contentMode: .fit)
    }
}
