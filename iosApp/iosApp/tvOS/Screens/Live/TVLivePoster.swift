#if os(tvOS)
import SwiftUI

/// The poster beside the words on Live: a movie's or a series' own, as tall
/// as the preview at the other end. With no title to show, its place keeps
/// the preview's thin edge, so the words never move.
struct TVLivePoster: View {
    let model: TVLiveModel

    static let size = CGSize(width: 270, height: 405)

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = Self.title(for: model.subject)
        ZStack {
            if let title, let request = Self.request(for: title, scale: displayScale) {
                // One already in memory shows at once. Any other loads when
                // the box has rested on its title, as the logo does.
                VividLazyImage(request: request, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.2)),
                               isLoadingEnabled: model.settledTitle?.id == title.id) { state in
                    // Never empty: a loader with nothing in it never starts.
                    ZStack {
                        Color.black
                        if let image = state.image {
                            image
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                                .frame(width: Self.size.width, height: Self.size.height)
                                .id(title.id)
                                .transition(.opacity)
                        }
                    }
                }
            } else if model.subject == .invite {
                Image(systemName: "plus")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(Color.vividTextBody)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: TVLivePage.previewRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: TVLivePage.previewRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.17), lineWidth: 1.5)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: title?.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Whose poster stands for what the words describe: for something to
    /// make a channel from, its first title's.
    static func title(for subject: TVLiveModel.Subject) -> LiveTitle? {
        switch subject {
        case .programme(let programme): programme.title
        case .source(let candidate): candidate.contents?.lead
        case .none, .channel, .invite: nil
        }
    }

    static func request(for title: LiveTitle, scale: CGFloat) -> VividImageRequest? {
        let base = MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        guard let raw = title.posterURL, !raw.isEmpty,
              let url = SiloAPICompatibility.artworkURL(raw, relativeTo: base) else { return nil }
        return PosterImageCache.displayRequest(url: url, pixelSize: CGSize(width: size.width * scale, height: size.height * scale))
    }
}
#endif
