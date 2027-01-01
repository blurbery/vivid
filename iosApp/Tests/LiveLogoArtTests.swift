import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Playlist logos: trimmed, fitted, in their own colours, and never lost on
/// black.
@MainActor
final class LiveLogoArtTests: XCTestCase {
    private let room = CGSize(width: 240, height: 128)

    /// A picture drawn on clear, at one pixel to the point.
    private func picture(_ width: CGFloat, _ height: CGFloat, _ draw: (CGContext) -> Void) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { draw($0.cgContext) }.cgImage!
    }

    private func fill(_ context: CGContext, _ colour: UIColor, _ rect: CGRect) {
        context.setFillColor(colour.cgColor)
        context.fill(rect)
    }

    /// The colour at a place given as shares of the width and height.
    private func colour(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (red: Int, green: Int, blue: Int, alpha: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let px = (CGFloat(image.width) * x).rounded(.down), py = (CGFloat(image.height) * (1 - y)).rounded(.down)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -px, y: -py, width: CGFloat(image.width), height: CGFloat(image.height)))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
    }

    func testClearMarginsGoAndItFillsTheRoom() throws {
        // A wide mark lost in the middle of a big square.
        let wide = picture(600, 600) { self.fill($0, .orange, CGRect(x: 200, y: 280, width: 200, height: 50)) }
        // Not a full rectangle, so it has no box of its own.
        let mark = picture(400, 400) { context in
            context.setFillColor(UIColor.systemRed.cgColor)
            context.fillEllipse(in: CGRect(x: 100, y: 100, width: 200, height: 200))
        }
        let tall = try XCTUnwrap(LiveLogoArt.prepare(mark, room: room))
        XCTAssertEqual(CGSize(width: tall.width, height: tall.height), CGSize(width: 128, height: 128))
        let fitted = try XCTUnwrap(LiveLogoArt.prepare(wide, room: room))
        XCTAssertEqual(Double(fitted.width) / Double(fitted.height), 4, accuracy: 0.1)
        XCTAssertEqual(fitted.width, Int((240 * LiveLogoArt.boxShare).rounded()))
    }

    func testColoursStay() throws {
        let mark = picture(200, 200) { context in
            context.setFillColor(UIColor(red: 0.9, green: 0.1, blue: 0.2, alpha: 1).cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 200, height: 200))
        }
        let middle = colour(try XCTUnwrap(LiveLogoArt.prepare(mark, room: room)), 0.5, 0.5)
        XCTAssertEqual(middle.red, 230, accuracy: 6)
        XCTAssertEqual(middle.green, 26, accuracy: 6)
        XCTAssertEqual(middle.blue, 51, accuracy: 6)
    }

    func testDarkInkOnClearTurnsLight() throws {
        for ink in [UIColor.black, UIColor(red: 0, green: 0, blue: 0.3, alpha: 1)] {
            let words = picture(300, 100) { context in
                for letter in 0..<5 {
                    context.setFillColor(ink.cgColor)
                    context.fillEllipse(in: CGRect(x: letter * 60, y: 10, width: 50, height: 80))
                }
            }
            let shown = colour(try XCTUnwrap(LiveLogoArt.prepare(words, room: room)), 0.085, 0.5)
            XCTAssertGreaterThan(shown.red + shown.green + shown.blue, 540)
            XCTAssertEqual(shown.alpha, 255, accuracy: 3)
        }
    }

    /// A dim grey reads on black, but not on a guide's grey tile, where it
    /// has to be brighter to stand out.
    func testInkIsJudgedAgainstTheTileItStandsOn() throws {
        let ink = UIColor(white: 0.2, alpha: 1)
        let words = picture(300, 100) { context in
            for letter in 0..<5 {
                context.setFillColor(ink.cgColor)
                context.fillEllipse(in: CGRect(x: letter * 60, y: 10, width: 50, height: 80))
            }
        }
        let onBlack = colour(try XCTUnwrap(LiveLogoArt.prepare(words, room: room)), 0.085, 0.5)
        XCTAssertEqual(onBlack.red, 51, accuracy: 4, "Left as it is on black")
        let onTile = colour(try XCTUnwrap(LiveLogoArt.prepare(words, room: room, ground: 9)), 0.085, 0.5)
        XCTAssertGreaterThan(onTile.red + onTile.green + onTile.blue, 540, "Turned light on a tile")
    }

    /// The words go light; the mark beside them keeps its colour.
    func testAColouredMarkWithDarkWordsKeepsItsColour() throws {
        let logo = picture(400, 100) { context in
            context.setFillColor(UIColor(red: 1, green: 0.75, blue: 0, alpha: 1).cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 100, height: 100))
            for letter in 0..<4 {
                context.setFillColor(UIColor.black.cgColor)
                context.fillEllipse(in: CGRect(x: 120 + letter * 70, y: 10, width: 60, height: 80))
            }
        }
        let shown = try XCTUnwrap(LiveLogoArt.prepare(logo, room: room))
        let sun = colour(shown, 0.125, 0.5), word = colour(shown, 0.375, 0.5)
        XCTAssertGreaterThan(sun.red, 240)
        XCTAssertLessThan(sun.blue, 20)
        XCTAssertGreaterThan(min(word.red, word.green, word.blue), 240)
    }

    /// Light already reads on black, whatever dark there is around it.
    func testLightWordsAreLeftAlone() throws {
        let onDisc = picture(200, 200) { context in
            context.setFillColor(UIColor.black.cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 200, height: 200))
            self.fill(context, .white, CGRect(x: 60, y: 80, width: 80, height: 40))
        }
        let disc = try XCTUnwrap(LiveLogoArt.prepare(onDisc, room: room))
        XCTAssertLessThan(colour(disc, 0.5, 0.15).red, 20)
        XCTAssertGreaterThan(colour(disc, 0.5, 0.5).red, 240)

        let outlined = picture(200, 100) { context in
            context.setFillColor(UIColor.black.cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 200, height: 100))
            context.setFillColor(UIColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: 12, y: 12, width: 176, height: 76))
        }
        let words = try XCTUnwrap(LiveLogoArt.prepare(outlined, room: room))
        XCTAssertGreaterThan(colour(words, 0.5, 0.5).red, 240)
        XCTAssertLessThan(colour(words, 0.5, 0.03).red, 60)
    }

    func testADarkBadgeWithALightRimKeepsItsColours() throws {
        // A navy badge ringed in white, with white words and a number under it.
        let navy = UIColor(red: 0.04, green: 0.13, blue: 0.3, alpha: 1)
        let badge = picture(200, 160) { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(navy.cgColor)
            context.fillEllipse(in: CGRect(x: 6, y: 6, width: 188, height: 108))
            self.fill(context, .white, CGRect(x: 60, y: 45, width: 80, height: 30))
            self.fill(context, .white, CGRect(x: 80, y: 130, width: 40, height: 30))
        }
        let kept = try XCTUnwrap(LiveLogoArt.prepare(badge, room: room))
        XCTAssertLessThan(colour(kept, 0.5, 0.16).red, 40, "The badge stays navy")
        XCTAssertGreaterThan(colour(kept, 0.5, 0.38).red, 240, "Its words stay light")
    }

    func testAPictureWithItsOwnBoxKeepsItWithRoundCorners() throws {
        let boxed = picture(200, 200) { context in
            self.fill(context, .white, CGRect(x: 0, y: 0, width: 200, height: 200))
            self.fill(context, .black, CGRect(x: 60, y: 60, width: 80, height: 80))
        }
        let shown = try XCTUnwrap(LiveLogoArt.prepare(boxed, room: room))
        XCTAssertEqual(shown.height, Int((128 * LiveLogoArt.boxShare).rounded()))
        XCTAssertEqual(colour(shown, 0.001, 0.001).alpha, 0, accuracy: 60)
        XCTAssertGreaterThan(colour(shown, 0.1, 0.5).red, 240)
        XCTAssertLessThan(colour(shown, 0.5, 0.5).red, 20)
    }

    func testATinyPictureIsntBlownUp() throws {
        let tiny = picture(20, 20) { context in
            context.setFillColor(UIColor.cyan.cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        XCTAssertEqual(try XCTUnwrap(LiveLogoArt.prepare(tiny, room: room)).width, 40, accuracy: 2)
    }

    func testNothingToSeeIsNoLogo() {
        XCTAssertNil(LiveLogoArt.prepare(picture(100, 100) { _ in }, room: room))
        XCTAssertNil(LiveLogoArt.prepare(picture(1, 1) { self.fill($0, .red, CGRect(x: 0, y: 0, width: 1, height: 1)) }, room: room))
        XCTAssertNil(LiveLogoArt.prepare(Data("<html>".utf8), room: room))
        XCTAssertNil(LiveLogoArt.prepare(Data(), room: room))
    }

    // MARK: Reading them

    private final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        private var wasMain = false
        private var held = false
        /// Nothing is handed over while it's set.
        var isHeld: Bool {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
        var pictures: [String: Data] = [:]
        var requests: [String] { lock.withLock { asked } }
        var ranOnMain: Bool { lock.withLock { wasMain } }

        func read(_ url: URL) async throws -> Data {
            lock.withLock {
                asked.append(url.absoluteString)
                if pthread_main_np() != 0 { wasMain = true }
            }
            repeat { try await Task.sleep(for: .milliseconds(2)) } while isHeld
            guard let data = pictures[url.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return data
        }
    }

    private func png() -> Data {
        UIImage(cgImage: picture(60, 40) { context in
            context.setFillColor(UIColor.green.cgColor)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 60, height: 40))
        }).pngData()!
    }

    func testOnlyTheOnesStillWantedAreReadAndOnce() async throws {
        LiveChannelLogos.forgetAll()
        let shelf = Shelf()
        let addresses = (0..<20).map { "http://logos.example/\($0).png" }
        shelf.pictures = Dictionary(uniqueKeysWithValues: addresses.dropFirst().map { ($0, png()) })
        let logos = LiveChannelLogos(read: { try await shelf.read($0) })
        let size = CGSize(width: 120, height: 64)
        guard case .none = logos.look(nil, room: size, scale: 2) else { return XCTFail("No address is no logo") }

        shelf.isHeld = true
        logos.want(addresses, room: size, scale: 2)
        XCTAssertEqual(logos.load.reading, LiveChannelLogos.atOnce)
        for _ in 0..<500 where shelf.requests.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        // It moved on: the rest are never asked for.
        logos.want(Array(addresses.prefix(2)), room: size, scale: 2)
        XCTAssertEqual(logos.load.waiting, 0)
        shelf.isHeld = false
        for _ in 0..<200 where logos.load.reading > 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertLessThanOrEqual(shelf.requests.count, LiveChannelLogos.atOnce)
        XCTAssertFalse(shelf.ranOnMain)
        guard case .ready(let image) = logos.look(addresses[1], room: size, scale: 2) else { return XCTFail("It should be ready") }
        XCTAssertEqual(image.size.height, 40, accuracy: 0.5)
        // One that can't be read is Live's symbol, and isn't asked for again.
        guard case .none = logos.look(addresses[0], room: size, scale: 2) else { return XCTFail("It should have failed") }
        let asked = shelf.requests.count
        logos.want(Array(addresses.prefix(2)), room: size, scale: 2)
        XCTAssertEqual(logos.load.reading, 0)
        XCTAssertEqual(shelf.requests.count, asked)
        LiveChannelLogos.forgetAll()
    }

    /// A long playlist with no logos to be had doesn't leave a line behind for
    /// every channel passed.
    func testWhatCouldntBeReadIsKeptSmall() {
        var failures = LiveArtworkFailures()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for n in 0..<5_000 { failures.note("k\(n)", now: start.addingTimeInterval(Double(n) * 0.01), lasting: 120) }
        XCTAssertLessThanOrEqual(failures.count, LiveArtworkFailures.limit)
        let last = start.addingTimeInterval(49.99)
        XCTAssertTrue(failures.has("k4999", now: last, lasting: 120), "The newest are the ones kept")
        XCTAssertFalse(failures.has("k0", now: last, lasting: 120))
        // One that has run out is asked for again, and forgotten.
        let before = failures.count
        XCTAssertFalse(failures.has("k4999", now: last.addingTimeInterval(121), lasting: 120))
        XCTAssertEqual(failures.count, before - 1)
    }

    /// Who the artwork is for, standing in for the signed-in server, account
    /// and profile.
    @MainActor
    private final class Viewer {
        var name = "one"
    }

    /// A logo made ready for one profile is never drawn for another, nor is
    /// what couldn't be read for one held against the other, and one that
    /// arrives after the profile changed belongs to neither.
    func testALogoReadyForOneProfileIsntAnothers() async throws {
        LiveChannelLogos.forgetAll()
        let shelf = Shelf()
        let shared = "http://logos.example/shared.png", missing = "http://logos.example/missing.png", late = "http://logos.example/late.png"
        shelf.pictures = [shared: png(), late: png()]
        let viewer = Viewer()
        let logos = LiveChannelLogos(read: { try await shelf.read($0) }, scope: { viewer.name })
        let size = CGSize(width: 120, height: 64)

        let first = await logos.image(shared, room: size, scale: 2)
        XCTAssertNotNil(first)
        let none = await logos.image(missing, room: size, scale: 2)
        XCTAssertNil(none)
        guard case .ready = logos.look(shared, room: size, scale: 2) else { return XCTFail("It should be ready for the one it was read for") }
        guard case .none = logos.look(missing, room: size, scale: 2) else { return XCTFail("It should have failed for the one it was read for") }

        // Another profile, with the same address at the same size.
        viewer.name = "two"
        guard case .waiting = logos.look(shared, room: size, scale: 2) else { return XCTFail("One profile's logo was drawn for another") }
        guard case .waiting = logos.look(missing, room: size, scale: 2) else { return XCTFail("One profile's failure was held against another") }
        let before = shelf.requests.count
        let again = await logos.image(shared, room: size, scale: 2)
        XCTAssertNotNil(again)
        XCTAssertEqual(shelf.requests.count, before + 1, "It's read again for the profile that asks")

        // One that's still being read when the profile changes.
        shelf.isHeld = true
        let reading = Task { await logos.image(late, room: size, scale: 2) }
        for _ in 0..<500 where !shelf.requests.contains(late) { try await Task.sleep(for: .milliseconds(1)) }
        viewer.name = "one"
        shelf.isHeld = false
        let arrived = await reading.value
        XCTAssertNil(arrived, "It finished after the profile changed")
        guard case .waiting = logos.look(late, room: size, scale: 2) else { return XCTFail("It was kept for the profile that took over") }
        viewer.name = "two"
        guard case .waiting = logos.look(late, room: size, scale: 2) else { return XCTFail("It was kept for the profile that left") }
        LiveChannelLogos.forgetAll()
    }
}
