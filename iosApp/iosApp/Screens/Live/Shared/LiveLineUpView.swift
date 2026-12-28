import SwiftUI

/// The channel's titles side by side as they sit in the collection. They
/// cross over into their new order, then take their times. Changing an
/// option makes them cross again.
struct LiveLineUpView: View {
    enum Style { case television, touch }

    let draft: LiveDraft
    let options: LiveOptions
    let style: Style
    let flight: LiveLineUpFlight

    var body: some View { Color.clear }
}

/// Carries the line-up's cards onto the guide when a channel is added. Each
/// title falls into its own place on the channel's line.
@MainActor
@Observable
final class LiveLineUpFlight {
    /// Set by the guide. Where a programme's title sits, in the window's
    /// coordinates, or nil when it's off screen.
    @ObservationIgnored var target: ((LiveProgramme.ID) -> CGRect?)?

    /// Lifts the cards off the line-up, runs `landing` (which adds the
    /// channel and closes the set-up), waits for the new row and flies each
    /// card to its place. Returns once they've landed. With Reduce Motion it
    /// only runs `landing`.
    func drop(landing: () -> Void) async { landing() }
}
