import CoreGraphics
import Foundation
import ImageIO

/// Makes a channel's logo ready for a black page, or a dark tile on one: its clear margins gone,
/// fitted to its room, in its own colours. Playlists' logos are every shape
/// there is, so one that would be lost on black is turned light, one with a
/// box of its own keeps it with rounded corners, and a tiny one isn't blown
/// up into a blur.
///
/// Plain functions of the picture, called away from the main actor.
enum LiveLogoArt {
    /// Decoded no larger than this. A logo with wide margins still has
    /// enough left once they're trimmed.
    static let decodedSide = 768
    /// Smaller than this once trimmed, it's a placeholder and not a logo.
    static let smallest = 8
    /// The most a tiny picture is enlarged, in pixels.
    static let growth: CGFloat = 2
    /// A picture with its own box is held in a little, as the whole of it is
    /// bright.
    static let boxShare: CGFloat = 0.86

    /// The logo at the size it's drawn, in pixels, or nil when there's nothing
    /// to see in it.
    ///
    /// - Parameter ground: how bright what it's drawn on is, out of 100.
    ///   Black unless a guide puts its logos on tiles.
    static func prepare(_ data: Data, room: CGSize, ground: Int = 0) -> CGImage? {
        guard room.width >= 1, room.height >= 1,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: decodedSide
              ] as CFDictionary) else { return nil }
        return prepare(image, room: room, ground: ground)
    }

    static func prepare(_ image: CGImage, room: CGSize, ground: Int = 0) -> CGImage? {
        guard var pixels = Pixels(image), let bounds = pixels.visibleBounds(),
              max(bounds.width, bounds.height) >= CGFloat(smallest) else { return nil }
        let isBoxed = pixels.hasOpaqueCorners(bounds)
        if !isBoxed, pixels.isLostOnBlack(bounds, ground: ground) { pixels.turnDarkInkLight(bounds) }
        guard let trimmed = pixels.image?.cropping(to: bounds) else { return nil }
        let size = fittedSize(bounds.size, room: room, isBoxed: isBoxed)
        return draw(trimmed, size: size, radius: isBoxed ? min(size.width, size.height) * 0.14 : 0)
    }

    /// As large as the room allows by width and by height.
    static func fittedSize(_ size: CGSize, room: CGSize, isBoxed: Bool = false) -> CGSize {
        let share = isBoxed ? boxShare : 1
        let scale = min(room.width * share / size.width, room.height * share / size.height, growth)
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    private static func draw(_ image: CGImage, size: CGSize, radius: CGFloat) -> CGImage? {
        guard let context = Pixels.context(width: Int(size.width), height: Int(size.height)) else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        context.interpolationQuality = .high
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
        }
        context.draw(image, in: rect)
        return context.makeImage()
    }

    /// The picture as bytes: red, green, blue and alpha, with the colours
    /// already multiplied by the alpha.
    struct Pixels {
        let width: Int
        let height: Int
        private let context: CGContext

        static func context(width: Int, height: Int) -> CGContext? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }

        init?(_ image: CGImage) {
            guard image.width > 0, image.height > 0, let context = Self.context(width: image.width, height: image.height) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            self.context = context
            width = image.width
            height = image.height
        }

        var image: CGImage? { context.makeImage() }

        private func withBytes<Result>(_ body: (UnsafeMutablePointer<UInt8>) -> Result) -> Result? {
            guard let data = context.data else { return nil }
            return body(data.assumingMemoryBound(to: UInt8.self))
        }

        /// Everything that isn't clear, or next to it.
        func visibleBounds() -> CGRect? {
            withBytes { bytes -> CGRect? in
                var left = width, right = -1, top = height, bottom = -1
                for y in 0..<height {
                    let row = bytes + y * width * 4
                    var x = 0
                    while x < width, row[x * 4 + 3] <= 12 { x += 1 }
                    guard x < width else { continue }
                    var last = width - 1
                    while row[last * 4 + 3] <= 12 { last -= 1 }
                    left = min(left, x)
                    right = max(right, last)
                    top = min(top, y)
                    bottom = y
                }
                guard right >= left, bottom >= top else { return nil }
                return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            } ?? nil
        }

        /// Whether it fills its own rectangle, so it has a background.
        func hasOpaqueCorners(_ bounds: CGRect) -> Bool {
            let left = Int(bounds.minX), right = Int(bounds.maxX) - 1, top = Int(bounds.minY), bottom = Int(bounds.maxY) - 1
            return withBytes { bytes in
                [(left, top), (right, top), (left, bottom), (right, bottom)].allSatisfy { bytes[($0.1 * width + $0.0) * 4 + 3] > 230 }
            } ?? false
        }

        /// Dark ink straight on clear. Light words on a dark disc aren't:
        /// the words still read once the disc is lost, and turning it light
        /// would lose them. Nor are light words with a dark outline, or a dark
        /// badge with a light rim, which stands out on black by itself.
        ///
        /// On a lit tile ink has to be a little brighter to stand out than
        /// it does on black, so more of it counts as dark there.
        func isLostOnBlack(_ bounds: CGRect, ground: Int = 0) -> Bool {
            let darkest = 18 + ground / 2
            var seen = 0, dark = 0, light = 0, edge = 0, lightEdge = 0
            withBytes { bytes in
                for y in Int(bounds.minY)..<Int(bounds.maxY) {
                    let row = bytes + y * width * 4
                    for x in Int(bounds.minX)..<Int(bounds.maxX) {
                        let alpha = Int(row[x * 4 + 3])
                        guard alpha > 127 else { continue }
                        seen += 1
                        let red = Int(row[x * 4]), green = Int(row[x * 4 + 1]), blue = Int(row[x * 4 + 2])
                        // Brightness out of 100, with the alpha taken out.
                        let brightness = (red * 21 + green * 72 + blue * 7) / alpha
                        if brightness < darkest { dark += 1 }
                        let isLight = brightness > 45
                        if isLight { light += 1 }
                        let isEdge = x == 0 || x == width - 1 || row[x * 4 - 1] <= 127 || row[x * 4 + 7] <= 127
                        if isEdge {
                            edge += 1
                            if isLight { lightEdge += 1 }
                        }
                    }
                }
            }
            guard seen > 0, dark * 10 >= seen * 3, dark > light else { return false }
            return light * 20 < seen || (lightEdge * 33 >= edge && lightEdge * 2 < edge)
        }

        /// Turns each dark colour to the light one as far from the middle, so
        /// black becomes white and navy a pale blue. What's light already
        /// stays.
        mutating func turnDarkInkLight(_ bounds: CGRect) {
            withBytes { bytes in
                for y in Int(bounds.minY)..<Int(bounds.maxY) {
                    let row = bytes + y * width * 4
                    for x in Int(bounds.minX)..<Int(bounds.maxX) {
                        let pixel = row + x * 4
                        let alpha = Int(pixel[3])
                        guard alpha > 0 else { continue }
                        let red = Int(pixel[0]), green = Int(pixel[1]), blue = Int(pixel[2])
                        let lift = alpha - max(red, green, blue) - min(red, green, blue)
                        guard lift > 0 else { continue }
                        pixel[0] = UInt8(min(alpha, red + lift))
                        pixel[1] = UInt8(min(alpha, green + lift))
                        pixel[2] = UInt8(min(alpha, blue + lift))
                    }
                }
            }
        }
    }
}
