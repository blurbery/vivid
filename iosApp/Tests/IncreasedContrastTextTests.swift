import SwiftUI
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The three quiet text levels follow the device's Increase Contrast.
@MainActor
final class IncreasedContrastTextTests: XCTestCase {
    private let levels: [(name: String, colour: Color, standard: CGFloat, increased: CGFloat)] = [
        ("facts", .vividTextTertiary, 0.50, 0.80),
        ("credits", .vividSecondaryText, 153.0 / 255, 0.85),
        ("synopses", .vividTextBody, 0.72, 0.92),
    ]

    private func components(_ colour: UIColor) -> [CGFloat] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha]
    }

    /// The colour as a view in a window with that contrast draws it, over
    /// black, before and after the setting changes.
    private func drawn(_ colour: Color) throws -> (off: [UInt8], on: [UInt8], offAgain: [UInt8]) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.rootViewController = UIHostingController(rootView: ZStack { Color.black; colour }.ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }

        func pixel(_ contrast: UIAccessibilityContrast) throws -> [UInt8] {
            window.traitOverrides.accessibilityContrast = contrast
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { context in
                window.layer.render(in: context.cgContext)
            }
            let picture = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: 100, y: 100, width: 1, height: 1)))
            var bytes = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes
        }
        return (try pixel(.normal), try pixel(.high), try pixel(.normal))
    }

    func testEachLevelStepsUpOnlyWithIncreaseContrast() {
        for level in levels {
            let colour = UIColor(level.colour)
            for contrast in [UIAccessibilityContrast.normal, .unspecified] {
                let shown = components(colour.resolvedColor(with: UITraitCollection(accessibilityContrast: contrast)))
                let before = components(UIColor(Color(.sRGB, red: 237 / 255, green: 237 / 255, blue: 237 / 255,
                                                      opacity: Double(level.standard))))
                for (new, old) in zip(shown, before) { XCTAssertEqual(new, old, accuracy: 0.0001, level.name) }
            }
            let increased = components(colour.resolvedColor(with: UITraitCollection(accessibilityContrast: .high)))
            XCTAssertEqual(increased[0], 237.0 / 255, accuracy: 0.0001, level.name)
            XCTAssertEqual(increased[3], level.increased, accuracy: 0.0001, level.name)
        }
    }

    /// What's on screen follows the setting while it's showing, and with it
    /// off is what the plain colour draws.
    func testAShownPageFollowsTheSettingBothWays() throws {
        for level in levels {
            let plain = Color(.sRGB, red: 237 / 255, green: 237 / 255, blue: 237 / 255, opacity: Double(level.standard))
            let before = try drawn(plain)
            let now = try drawn(level.colour)
            XCTAssertGreaterThan(before.off[0], 0, "Nothing was drawn")
            XCTAssertEqual(now.off, before.off, level.name)
            XCTAssertEqual(now.offAgain, before.off, level.name)
            XCTAssertGreaterThan(now.on[0], now.off[0], level.name)
        }
    }
}
