#if os(iOS)
import SwiftUI

/// The sheet Live has open, and where its cards land. It belongs to the page
/// above both layouts, so folding iPhone Duo or resizing a window swaps the
/// guide under an open sheet and leaves a half-finished set-up as it is.
@MainActor
@Observable
final class LiveDesk {
    var sheet: LiveSheet?
    @ObservationIgnored let flight = LiveLineUpFlight()
    /// Set by the layout on screen: brings a new or edited channel's row into
    /// sight, for its titles to fly to.
    @ObservationIgnored var reveal: (LiveChannel) -> Void = { _ in }
}

/// Live on iPhone, iPad and iPhone Duo. The page's width picks the layout, so
/// folding, Split View and resizing all follow one rule. The player and the
/// sheets sit outside the choice, so they carry on through it.
struct LivePage: View {
    static let wideWidth: CGFloat = 700

    @State private var desk: LiveDesk

    /// `desk` is the page's own unless a test brings one to look at.
    init(desk: LiveDesk? = nil) {
        _desk = State(initialValue: desk ?? LiveDesk())
    }

    var body: some View {
        // Neither wrapper shows anything until there's a playlist. The outer
        // one stays put when that changes, as the player is inside it.
        LiveTouchBroadcasts {
            LivePlayerHost {
                LiveTouchPlaylists(desk: desk) {
                    GeometryReader { proxy in
                        if proxy.size.width >= Self.wideWidth {
                            LiveWidePage(desk: desk)
                        } else {
                            LivePhonePage(desk: desk)
                        }
                    }
                    .liveSheets($desk.sheet, flight: desk.flight) { desk.reveal($0) }
                }
            }
        }
        // Saved timetables show straight away, and the rest loads.
        .onAppear { LiveStore.shared.pageAppeared() }
        .onDisappear { LiveStore.shared.pageDisappeared() }
    }
}
#endif
