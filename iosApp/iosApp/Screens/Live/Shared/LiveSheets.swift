#if os(iOS)
import SwiftUI

/// The sheets Live opens on iPhone, iPad and iPhone Duo. Pressing and
/// holding a channel is a menu, not a sheet: see `LiveChannelMenu`.
enum LiveSheet: Identifiable {
    /// The picker, which pushes a channel's set-up.
    case add
    /// A channel's set-up, opened from its menu.
    case edit(LiveChannel)
    /// A later title from the guide, with Watch Now.
    case programme(LiveProgramme)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let channel): "edit.\(channel.id)"
        case .programme(let programme): "programme.\(programme.id)"
        }
    }
}

extension View {
    /// `onAdded` runs as a new channel's row should appear, before its titles
    /// fly to it, so the guide can scroll it into view. It runs after an
    /// edit too, whose titles fly to the row again.
    func liveSheets(_ sheet: Binding<LiveSheet?>, flight: LiveLineUpFlight,
                    onAdded: @escaping (LiveChannel) -> Void = { _ in }) -> some View {
        modifier(LiveSheetPresenter(sheet: sheet, flight: flight, onAdded: onAdded))
    }
}

/// Live's sheets are Vivid's own glass sheets, built like Download Options
/// and Calendar's title sheet: a navigation stack, an inline title and the
/// glass close button.
private struct LiveSheetPresenter: ViewModifier {
    @Binding var sheet: LiveSheet?
    let flight: LiveLineUpFlight
    let onAdded: (LiveChannel) -> Void

    @Environment(AppRouter.self) private var router
    /// Whether the page is the wide guide, which changes the line-up's size.
    @State private var isWide = false

    func body(content: Content) -> some View {
        let wideWidth = LivePage.wideWidth
        return content
            .onGeometryChange(for: Bool.self) { $0.size.width >= wideWidth } action: { isWide = $0 }
            .sheet(item: $sheet) { item in
                switch item {
                case .add:
                    LiveAddSheet(isWide: isWide, flight: flight, onLanded: landed)
                case .edit(let channel):
                    LiveEditSheet(channel: channel, isWide: isWide, flight: flight, onLanded: landed)
                case .programme(let programme):
                    LiveProgrammeSheet(programme: programme)
                }
            }
            .onChange(of: sheet?.id) { old, new in
                // The shell closes an open tab bar under a tab's own sheet.
                if old == nil, new != nil { router.tabSheetDidPresent() }
            }
    }

    /// Runs as a set-up's cards leave for the guide: the sheet closes and the
    /// guide makes room for the row.
    private func landed(_ channel: LiveChannel?) {
        sheet = nil
        if let channel { onAdded(channel) }
    }
}

/// Saves a set-up and sends its cards to the guide.
@MainActor
enum LiveSetupLanding {
    /// Adds the channel, or updates the one being edited, as the line-up
    /// lifts off. `onLanded` closes the sheet.
    static func land(_ draft: LiveDraft, options: LiveOptions, flight: LiveLineUpFlight,
                     onLanded: @escaping (LiveChannel?) -> Void) async {
        let store = LiveStore.shared
        await flight.drop {
            let channel: LiveChannel?
            if let editing = draft.editing {
                store.update(editing.id, options: options)
                channel = store.channel(editing.id)
            } else {
                channel = store.add(draft, options: options)
            }
            onLanded(channel)
        }
    }
}
#endif
