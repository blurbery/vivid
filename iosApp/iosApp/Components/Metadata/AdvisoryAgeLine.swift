import SwiftUI

/// Silo's advisory age on a movie or series page: a parent and child, then the
/// age, straight after the content rating and bold in that line's own size,
/// which the caller sets. It has no box, so it can't be taken for the
/// certification. The symbol is Apple's: Common Sense's own logo needs its
/// written permission. VoiceOver names who suggested the age.
///
/// `joinsHeading` is for a heading with no content rating, where no badge
/// stands between the genres and the age. The age then starts with the
/// heading's own middle dot, so it doesn't read as one more genre, and the
/// caller sets it straight against the heading text. VoiceOver leaves the dot
/// out.
struct AdvisoryAgeText: View {
    let label: SiloAdvisoryAge.Label
    var joinsHeading = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if joinsHeading { Text(verbatim: " \u{00B7} ").fontWeight(.medium).foregroundStyle(Color.vividTextTertiary) }
            Image(systemName: "figure.and.child.holdinghands")
            Text(verbatim: " " + label.text)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label.accessibilityLabel))
    }
}

/// Draws `line` with the advisory age when all of it fits on one line at
/// full size, and otherwise exactly as it is without one. The age is the
/// first thing to go, so nothing already on the line is shrunk, dropped or
/// wrapped to make room for it, and a title without an advisory gets the
/// line untouched.
///
/// `room` lets the line with the age run that far past its column's
/// trailing edge, into space the caller knows is empty. Only that line gets
/// it: the line without the age is measured and drawn in the column alone,
/// as it is today, and either line starts where it always has. A caller
/// that clips its column has to leave the room open.
struct AdvisoryAgeFitting<Line: View>: View {
    let advisory: SiloAdvisoryAge.Label?
    var room: CGFloat = 0
    @ViewBuilder let line: (SiloAdvisoryAge.Label?) -> Line

    var body: some View {
        if let advisory {
            ViewThatFits(in: .horizontal) {
                line(advisory)
                line(nil).padding(.trailing, room)
            }
            .padding(.trailing, -room)
        } else {
            line(nil)
        }
    }
}
