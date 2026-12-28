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

/// The title's main backdrop behind the words, never an episode's still. It
/// sits at the far side with its subject clear of the words and fades out
/// towards them and towards the guide. A new title's picture fades in over
/// the old one.
struct LiveWideArtwork: View {
    let title: LiveTitle?
    let size: CGSize
    /// How far the picture runs on past its box, under the open Duo's side
    /// strip.
    var bleed: CGFloat = 0

    private struct Picture: Equatable {
        let key: String
        let titleID: String?
        let image: UIImage
        /// The subject's middle as a fraction of the image, from its top
        /// left.
        let subject: CGPoint
    }

    @State private var picture: Picture?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let arrival = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.6)
    private static let departure = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.4)
    /// How long the last title's picture may stay while the next one loads.
    private static let patience = Duration.milliseconds(350)
    /// Where the subject goes in the box, from its leading edge and its top.
    private static let target = CGPoint(x: 0.72, y: 0.42)

    var body: some View {
        // Read here, so moving to another of the server's addresses loads
        // the picture again.
        let key = "\(title?.id ?? "")|\(title?.backdropURL ?? "")|\(ServerRegistry.shared.activeServerRoute)"
        ZStack(alignment: .topLeading) {
            Color.clear
            if let picture {
                let frame = Self.placement(of: picture, in: size, bleed: bleed, mirrored: layoutDirection == .rightToLeft)
                Image(uiImage: picture.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    // Its own leading edge melts away, so a picture that
                    // doesn't reach the words has no hard side.
                    .mask(LinearGradient(
                        stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.38)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    .alignmentGuide(.leading) { _ in -frame.minX }
                    .alignmentGuide(.top) { _ in -frame.minY }
                    .id(picture.key)
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity.animation(reduceMotion ? nil : Self.departure)
                    ))
            }
        }
        .frame(width: size.width + bleed, height: size.height, alignment: .topLeading)
        .clipped()
        .mask(LinearGradient(
            stops: [
                .init(color: .clear, location: 0.05 * boxShare),
                .init(color: .black.opacity(0.42), location: 0.42 * boxShare),
                .init(color: .black, location: 0.68 * boxShare),
            ],
            startPoint: .leading, endPoint: .trailing
        ))
        .mask(LinearGradient(
            stops: [.init(color: .black, location: 0.44), .init(color: .clear, location: 0.95)],
            startPoint: .top, endPoint: .bottom
        ))
        .opacity(0.88)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) { await load(key: key) }
        // Another title's picture never waits behind these words for a slow
        // one to arrive.
        .task(id: title?.id) {
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled, let picture, picture.titleID != title?.id { show(nil) }
        }
    }

    /// The box's share of the width with its bleed, so the fade towards the
    /// words stays where it is.
    private var boxShare: CGFloat { size.width > 0 ? size.width / (size.width + bleed) : 1 }

    private func load(key: String) async {
        guard let raw = title?.backdropURL, !raw.isEmpty, size.width > 0 else {
            show(nil)
            return
        }
        // The picture is drawn wider than its box at most, never smaller
        // than three quarters of it.
        let pixels = CGSize(width: size.width * displayScale, height: size.width * 9 / 16 * displayScale)
        guard let image = await LiveWideImage.load(raw, pixelSize: pixels), !Task.isCancelled else {
            if !Task.isCancelled { show(nil) }
            return
        }
        let subjectKey = VividCacheScope.artwork + "|" + raw
        let finding = Task.detached(priority: .utility) {
            await TVSpotlightCrop.prepareSubject(in: image, key: subjectKey)
        }
        let region = await withTaskCancellationHandler(operation: { await finding.value }, onCancel: { finding.cancel() })
        guard !Task.isCancelled else { return }
        // With nothing standing out, most backdrops keep their subject a
        // third of the way down the middle.
        let subject = region.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.33)
        show(Picture(key: key, titleID: title?.id, image: image, subject: subject))
    }

    private func show(_ next: Picture?) {
        guard next != picture else { return }
        withAnimation(reduceMotion ? nil : Self.arrival) { picture = next }
    }

    /// The picture's frame in the box, measured from the box's leading edge.
    /// It's at least three quarters of the box wide, tall enough to cover it,
    /// and wide enough to reach the far edge with its subject on the target.
    private static func placement(of picture: Picture, in box: CGSize, bleed: CGFloat, mirrored: Bool) -> CGRect {
        let image = picture.image.size
        guard image.width > 0, image.height > 0, box.width > 0 else { return CGRect(origin: .zero, size: box) }
        let ratio = image.width / image.height
        // A mirrored page measures the subject from the picture's other
        // side. The picture itself is never flipped.
        let across = min(0.9, max(0.1, mirrored ? 1 - picture.subject.x : picture.subject.x))
        let width = max(box.width * 0.76, box.height * ratio * 1.06, (box.width * (1 - target.x) + bleed) / (1 - across))
        let height = width / ratio
        let x = box.width * target.x - across * width
        let y = min(0, max(box.height - height, box.height * target.y - picture.subject.y * height))
        return CGRect(x: x, y: y, width: width, height: height)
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
