import SwiftUI

/// What lies over the pictures while the channels are up or they're being
/// watched: buttons over each place, names, marks, and the channels. The host
/// draws the pictures themselves, where `LiveMultiviewLayout` says, and shows
/// this over them for `.choosing` and `.watching`.
///
/// On iPhone and iPad it's several layers among the pictures, each over the
/// picture it's for (`LiveMultiviewTouchScreen`).
///
/// It fills the screen, and nothing in it may be laid out for a picture's
/// place in any other way than with `places`.
struct LiveMultiviewScreen: View {
    let playback: LiveBroadcastPlayback
    let multiview: LiveMultiview
    let room: LiveMultiviewLayout.Room
    let places: [LiveMultiviewLayout.Place]
    /// The app's own direction. The pictures' places already follow it.
    let direction: LayoutDirection

    var body: some View {
        #if os(tvOS)
        LiveMultiviewTVScreen(playback: playback, multiview: multiview, room: room, places: places)
            // Where the remote is belongs to one multiview, and not the next.
            .id(ObjectIdentifier(multiview))
            .environment(\.layoutDirection, direction)
        #else
        LiveMultiviewTouchScreen(playback: playback, multiview: multiview, room: room, places: places)
            .environment(\.layoutDirection, direction)
        #endif
    }
}
