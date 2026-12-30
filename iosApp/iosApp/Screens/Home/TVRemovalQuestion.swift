#if os(tvOS)
import SwiftUI

/// Asks before Remove from Continue Watching on Apple TV with Jellyfin,
/// where it clears the title's saved place and there's no Undo. Silo and
/// Emby only hide the card, so there it's removed straight away.
@Observable @MainActor
final class TVRemovalQuestion {
    struct Pending {
        let title: String
        let remove: () -> Void
    }

    private(set) var pending: Pending?

    static func isAsked(on provider: MediaServerProvider) -> Bool { provider == .jellyfin }

    /// Runs `remove` now, or once it's confirmed. `remove` keeps the scope
    /// the card was chosen in, as the answer can come after a switch.
    func removing(_ item: SectionItem, on provider: MediaServerProvider = .active, remove: @escaping () -> Void) {
        guard Self.isAsked(on: provider) else { return remove() }
        pending = Pending(title: Self.name(of: item), remove: remove)
    }

    func dismiss() { pending = nil }

    /// A film's title, or an episode's series with its number and its own
    /// title unless that's hidden as a spoiler.
    static func name(of item: SectionItem) -> String {
        guard EpisodeCardCaption.isEpisode(item) else { return item.title }
        let shown = HomeEpisodeSpoilers.captioned(item)
        let parts = [shown.seriesTitle ?? shown.title, EpisodeCardCaption.statusCardLine(for: shown)]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

/// Reads the question itself, so asking doesn't redraw the page behind it.
struct TVRemovalQuestionAlert: ViewModifier {
    let question: TVRemovalQuestion

    func body(content: Content) -> some View {
        let pending = question.pending
        content.tvSystemAlert(
            "Remove from Continue Watching?",
            isPresented: Binding(get: { question.pending != nil }, set: { if !$0 { question.dismiss() } }),
            message: "Your place in \(pending?.title ?? "") will be cleared.",
            buttons: [.cancel("Cancel"), .destructive("Remove") { pending?.remove() }]
        )
    }
}
#endif
