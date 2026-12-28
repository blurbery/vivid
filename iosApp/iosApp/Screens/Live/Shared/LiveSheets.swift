#if os(iOS)
import SwiftUI

/// The sheets Live opens on iPhone, iPad and iPhone Duo.
enum LiveSheet: Identifiable {
    /// The picker, then a channel's set-up in the same sheet.
    case add
    case edit(LiveChannel)
    /// What pressing and holding a channel shows.
    case channelMenu(LiveChannel)
    /// A later title from the guide, with Watch Now.
    case programme(LiveProgramme)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let channel): "edit.\(channel.id)"
        case .channelMenu(let channel): "menu.\(channel.id)"
        case .programme(let programme): "programme.\(programme.id)"
        }
    }
}

extension View {
    /// `onAdded` runs as a new channel's row should appear, before its titles
    /// fly to it, so the guide can scroll it into view.
    func liveSheets(_ sheet: Binding<LiveSheet?>, flight: LiveLineUpFlight,
                    onAdded: @escaping (LiveChannel) -> Void = { _ in }) -> some View {
        self
    }
}
#endif
