#if os(tvOS)
import SwiftUI

/// The picture behind the words on Live: the title's main backdrop, never an
/// episode's still, set at the far side of the words with its subject clear
/// of them and fading out towards them.
struct TVLiveArtwork: View {
    /// The title the box has rested on. Nil fades the picture out.
    let title: LiveTitle?

    static let size = CGSize(width: 1160, height: 530)

    private struct Picture: Equatable {
        let id: String
        let image: UIImage
        let frame: CGRect
    }

    @State private var shown: Picture?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    /// Read in `body`, so a move to another of the server's addresses loads
    /// the picture again.
    private var artworkBase: URL? {
        MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
    }

    var body: some View {
        let key = "\(title?.id ?? "")#\(title?.backdropURL ?? "")#\(ServerRegistry.shared.activeServerRoute)"
        // Laid out left to right whatever the language, with the far side
        // worked out by hand, so the sums below are the only mirroring.
        let mirrored = layoutDirection == .rightToLeft
        let near: UnitPoint = mirrored ? .trailing : .leading
        let far: UnitPoint = mirrored ? .leading : .trailing
        ZStack(alignment: .topLeading) {
            if let shown {
                Image(uiImage: shown.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: shown.frame.width, height: shown.frame.height)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.38)],
                                       startPoint: near, endPoint: far)
                    }
                    .offset(x: mirrored ? Self.size.width - shown.frame.maxX : shown.frame.minX, y: shown.frame.minY)
                    .id(shown.id)
                    .transition(.asymmetric(insertion: .opacity.animation(Self.arrive), removal: .opacity.animation(Self.leave)))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .opacity(0.88)
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0.44), .init(color: .clear, location: 0.95)],
                           startPoint: .top, endPoint: .bottom)
        }
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0.05), .init(color: .black.opacity(0.42), location: 0.42),
                                   .init(color: .black, location: 0.68)],
                           startPoint: near, endPoint: far)
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) { await load() }
        // Another title's picture never waits behind these words for a slow
        // one to arrive.
        .task(id: title?.id) {
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled, let shown, shown.id != title?.id { show(nil) }
        }
    }

    /// How long the last title's picture may stay while the next one loads.
    private static let patience = Duration.milliseconds(350)

    private static let arrive = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.6)
    private static let leave = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.4)

    private func load() async {
        guard let title, let raw = title.backdropURL, !raw.isEmpty,
              let url = SiloAPICompatibility.artworkURL(raw, relativeTo: artworkBase) else {
            show(nil)
            return
        }
        let pixels = CGSize(width: Self.size.width * displayScale, height: Self.size.height * displayScale)
        let scope = VividCacheScope.artwork
        guard let image = try? await VividImagePipeline.shared.recoveredImage(
            for: { PosterImageCache.displayRequest(url: url, pixelSize: pixels) }
        ), !Task.isCancelled else {
            if !Task.isCancelled { show(nil) }
            return
        }
        let finding = Task.detached(priority: .utility) {
            await TVSpotlightCrop.prepareSubject(in: image, key: scope + "|" + url.absoluteString)
        }
        let region = await withTaskCancellationHandler(operation: { await finding.value }, onCancel: { finding.cancel() })
        guard !Task.isCancelled, scope == VividCacheScope.artwork else { return }
        var subject = region.map { CGPoint(x: $0.midX, y: $0.midY) } ?? Self.defaultSubject
        if layoutDirection == .rightToLeft { subject.x = 1 - subject.x }
        show(Picture(id: title.id, image: image, frame: Self.frame(image: image.size, subject: subject, in: Self.size)))
    }

    private func show(_ picture: Picture?) {
        guard picture != shown else { return }
        withAnimation(reduceMotion ? nil : Self.arrive) { shown = picture }
    }

    /// Where a backdrop's subject is taken to be when nothing stands out.
    static let defaultSubject = CGPoint(x: 0.5, y: 0.33)

    /// Where to draw a backdrop in the box so its subject, a point given as
    /// fractions of the image, sits at `anchor` in the box. The image is
    /// never narrower than three quarters of the box or shorter than it, and
    /// reaches the box's far edge. A subject near the image's far side would
    /// need a great enlargement to sit at the anchor, so the enlargement is
    /// capped and the image's far edge kept on the box's.
    static func frame(image: CGSize, subject: CGPoint, in box: CGSize,
                      anchor: CGPoint = CGPoint(x: 0.72, y: 0.42)) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(origin: .zero, size: box) }
        let aspect = image.width / image.height
        let x = min(0.95, max(0, subject.x))
        let least = max(box.width * 0.76, box.height * aspect * 1.06)
        let width = min(max(least, box.width * (1 - anchor.x) / (1 - x)), least * 1.3)
        let height = width / aspect
        let left = max(box.width * anchor.x - x * width, box.width - width)
        let top = min(0, max(box.height - height, box.height * anchor.y - subject.y * height))
        return CGRect(x: left, y: top, width: width, height: height)
    }
}
#endif
