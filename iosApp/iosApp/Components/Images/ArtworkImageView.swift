import SwiftUI

/// Artwork through the shared cached image view, centred and resident.
struct AsyncImageView: View {
    let url: String
    var thumbhash: String? = nil
    var targetSize: CGSize? = nil
    var contentMode: ContentMode = .fill
    var placeholderStyle: ImagePlaceholderStyle = .surface
    var onImageLoaded: (() -> Void)? = nil
    var cacheScope: String? = nil
    /// Decodes at this size instead, still drawn at `targetSize`.
    var decodeSize: CGSize? = nil
    var softening: Float? = nil
    var keepsLastCopy = false

    var body: some View {
        CachedAsyncImage(
            url: url,
            targetSize: targetSize,
            thumbhash: thumbhash,
            contentMode: contentMode,
            placeholderStyle: placeholderStyle,
            onImageLoaded: onImageLoaded,
            cacheScope: cacheScope,
            decodeSize: decodeSize,
            softening: softening,
            keepsLastCopy: keepsLastCopy
        )
    }
}

#if os(iOS)
/// Artwork blurred into a wash behind a scrolling page.
///
/// It is drawn at a quarter of `size`, blurred there and kept as one small
/// flat image, then stretched, as Apple TV's Spotlight backdrop is. A live
/// full-size blur is worked out again whenever anything scrolls over it.
/// `radius` and `zoom` are as they look at full size.
struct FlattenedArtworkBlur: View {
    let url: String
    let thumbhash: String?
    let size: CGSize
    let radius: CGFloat
    var zoom: CGFloat = 1
    var saturation: Double = 1
    var brightness: Double = 0

    private static let shrink: CGFloat = 4

    var body: some View {
        let shrink = Self.shrink
        // Whole points, so stretching leaves no thin line at an edge. The
        // callers clip what runs over.
        let small = CGSize(width: (size.width / shrink).rounded(.up), height: (size.height / shrink).rounded(.up))
        // Asks for the full size, so it shares the sharp artwork's download.
        AsyncImageView(url: url, thumbhash: thumbhash, targetSize: size, contentMode: .fill)
            .frame(width: small.width, height: small.height)
            .scaleEffect(zoom)
            .saturation(saturation)
            .brightness(brightness)
            .blur(radius: radius / shrink, opaque: true)
            .frame(width: small.width, height: small.height)
            .clipped()
            .drawingGroup()
            .scaleEffect(shrink, anchor: .topLeading)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
#endif
