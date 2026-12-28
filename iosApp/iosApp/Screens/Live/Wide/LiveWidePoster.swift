#if os(iOS)
import SwiftUI
import UIKit

/// Loads artwork for the top of the wide Live page through the app's image
/// cache, as a decoded image the page can measure before it draws.
enum LiveWideImage {
    @MainActor
    static func load(_ raw: String, pixelSize: CGSize) async -> UIImage? {
        let base = MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        guard let url = SiloAPICompatibility.artworkURL(raw, relativeTo: base) else { return nil }
        return try? await VividImagePipeline.shared.recoveredImage(
            for: { PosterImageCache.displayRequest(url: url, pixelSize: pixelSize) }
        )
    }
}

/// The poster beside the words: a movie's or a series' own, as tall as the
/// preview at the other end. A new title's fades in over the old one.
struct LiveWidePoster: View {
    let title: LiveTitle?
    let size: CGSize

    private struct Picture: Equatable {
        let key: String
        let titleID: String?
        let image: UIImage
    }

    @State private var picture: Picture?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the last title's poster may stay while the next one loads.
    private static let patience = Duration.milliseconds(350)

    var body: some View {
        // Read here, so moving to another of the server's addresses loads
        // the poster again.
        let key = "\(title?.id ?? "")|\(title?.posterURL ?? "")|\(ServerRegistry.shared.activeServerRoute)"
        let shape = RoundedRectangle(cornerRadius: LiveWideLayout.previewCornerRadius, style: .continuous)
        ZStack {
            Color.black
            if let picture {
                Image(uiImage: picture.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .id(picture.key)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(LivePreviewEdge.opacity), lineWidth: LivePreviewEdge.width) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) { await load(key: key) }
        // Another title's poster never waits beside these words for a slow
        // one to arrive.
        .task(id: title?.id) {
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled, let picture, picture.titleID != title?.id { show(nil) }
        }
    }

    private func load(key: String) async {
        guard let title, size.width > 0, let raw = await LiveStore.shared.artwork(of: title).poster, !raw.isEmpty else {
            if !Task.isCancelled { show(nil) }
            return
        }
        let pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        guard !Task.isCancelled else { return }
        let image = await LiveWideImage.load(raw, pixelSize: pixels)
        guard !Task.isCancelled else { return }
        show(image.map { Picture(key: key, titleID: title.id, image: $0) })
    }

    private func show(_ next: Picture?) {
        guard next != picture else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { picture = next }
    }
}

/// A title's logo, drawn to an area instead of a height, so a wide logo and
/// a square one carry the same weight. The title in words stands in when
/// there's no logo.
struct LiveWideLogo: View {
    let title: String
    let image: UIImage?
    let area: CGFloat
    let maxWidth: CGFloat
    let compact: Bool

    var body: some View {
        Group {
            if let image, image.size.width > 0, image.size.height > 0 {
                let ratio = image.size.width / image.size.height
                let width = min(maxWidth, (area * ratio).squareRoot())
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: width, height: width / ratio)
            } else {
                Text(verbatim: title)
                    .vividFont(size: compact ? 28 : 34, weight: .bold)
                    .foregroundStyle(Color.vividTextPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
