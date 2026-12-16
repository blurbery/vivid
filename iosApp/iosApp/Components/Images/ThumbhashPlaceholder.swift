import CoreGraphics
import Foundation
import SwiftUI

/// A blurred stand-in decoded from a ThumbHash, or the surface colour when
/// there is no usable hash. Takes whatever frame the caller gives it.
struct ThumbhashImage: View {
    let thumbhash: String?

    @State private var decoded: Decoded?

    private struct Decoded {
        let hash: String
        let image: PlatformImage
    }

    init(thumbhash: String?) {
        self.thumbhash = thumbhash
    }

    private var hashInUse: String? {
        guard let text = thumbhash?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    var body: some View {
        let _ = VividImageDiagnostics.shared.count("leaf.ThumbhashImage.body")
        let hash = hashInUse
        // A placeholder decoded before is drawn in this view's first frame;
        // only a hash not seen yet waits for the decode below.
        let image = hash.flatMap { hash in
            decoded?.hash == hash ? decoded?.image : Self.cachedPlaceholder(for: hash)
        }
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Color.vividSurfaceVariant
            }
        }
        .task(id: hash) {
            guard let hash else {
                decoded = nil
                return
            }
            // Held here too, so the cache dropping the entry can't blank it.
            let image = await Self.placeholder(for: hash)
            guard let image, !Task.isCancelled else { return }
            decoded = Decoded(hash: hash, image: image)
        }
    }

    /// The placeholder for a hash, if it has already been decoded. Safe to
    /// call from a view's body: it only reads the cache.
    nonisolated static func cachedPlaceholder(for hash: String) -> PlatformImage? {
        ThumbhashImageCache.shared.entry(for: hash)?.image
    }

    /// The placeholder for a hash, decoded off the main actor unless cached.
    nonisolated static func placeholder(for hash: String) async -> PlatformImage? {
        if let entry = ThumbhashImageCache.shared.entry(for: hash) { return entry.image }
        return await ThumbhashDecoder.shared.image(for: hash)
    }
}

/// Decoded placeholders, read from any thread. A hash that fails to decode
/// is remembered as a failure, so it isn't decoded again while its entry
/// stays in the cache.
///
/// `@unchecked Sendable`: `NSCache` is thread-safe and an entry never changes
/// once made.
private final class ThumbhashImageCache: @unchecked Sendable {
    static let shared = ThumbhashImageCache()

    final class Entry {
        let image: PlatformImage?
        init(image: PlatformImage?) { self.image = image }
    }

    private let entries: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        return cache
    }()

    func entry(for hash: String) -> Entry? {
        entries.object(forKey: hash as NSString)
    }

    func store(_ image: PlatformImage?, for hash: String) {
        entries.setObject(Entry(image: image), forKey: hash as NSString)
    }
}

/// Decodes placeholders off the main actor, one at a time.
private actor ThumbhashDecoder {
    static let shared = ThumbhashDecoder()

    func image(for hash: String) -> PlatformImage? {
        let cache = ThumbhashImageCache.shared
        if let entry = cache.entry(for: hash) { return entry.image }
        let image = ThumbhashImage.decodePixels(hash).flatMap(Self.makeImage)
        cache.store(image, for: hash)
        return image
    }

    private static func makeImage(_ pixels: ThumbhashImage.DecodedPixels) -> PlatformImage? {
        var bytes = pixels.rgba
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Int(bytes[index + 3])
            guard alpha < 255 else { continue }
            for channel in index..<(index + 3) {
                bytes[channel] = UInt8(Int(bytes[channel]) * alpha / 255)
            }
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                width: pixels.width,
                height: pixels.height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pixels.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .perceptual
              ) else { return nil }
        return PlatformImage.vividImage(cgImage: cgImage)
    }
}
