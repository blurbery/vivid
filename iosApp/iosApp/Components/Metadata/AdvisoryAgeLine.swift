import SwiftUI

/// Silo's advisory age on a movie or series page: plain text straight after
/// the content rating, in that line's own facts style, which the caller
/// sets. It has no box, so it can't be taken for the certification.
struct AdvisoryAgeText: View {
    let label: SiloAdvisoryAge.Label

    var body: some View {
        Text(verbatim: label.text)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(Text(verbatim: label.accessibilityLabel))
    }
}

/// Draws `line` with the advisory age when all of it fits on one line at
/// full size, and otherwise exactly as it is without one. The age is the
/// first thing to go, so nothing already on the line is shrunk, dropped or
/// wrapped to make room for it, and a title without an advisory gets the
/// line untouched.
struct AdvisoryAgeFitting<Line: View>: View {
    let advisory: SiloAdvisoryAge.Label?
    @ViewBuilder let line: (SiloAdvisoryAge.Label?) -> Line

    var body: some View {
        if let advisory {
            ViewThatFits(in: .horizontal) {
                line(advisory)
                line(nil)
            }
        } else {
            line(nil)
        }
    }
}
