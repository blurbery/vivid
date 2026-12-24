import AVFoundation
import Combine
import SwiftUI
import XCTest
@testable import Vivid

@MainActor
final class PlayerSurfaceLayoutTests: XCTestCase {
    @Observable final class Presentation {
        var preview = false
        var transitioning = false
        var hasPreviewBounds = true
        var viewport: CGSize?
    }

    private struct Harness: View {
        let presentation: Presentation
        let engine: VividEngine
        var legacy = false
        var reduceMotion = true
        var nextUpModel: PlayerViewModel?

        var body: some View {
            Group {
                if legacy {
                    // Even structural replacement must reuse Lucid’s engine-owned host.
                    if presentation.preview {
                        VStack { VividPlayerSurface(engine: engine).frame(width: 240, height: 135) }
                    } else {
                        VividPlayerSurface(engine: engine)
                    }
                } else {
                    PlayerSurfaceLayout(isPreview: presentation.preview,
                                        isTransitioning: presentation.transitioning) {
                        VividPlayerSurface(engine: engine)
                    } content: {
                        ZStack {
                            Color.black.ignoresSafeArea()
                            if presentation.preview, let nextUpModel {
                                PlayerNextUpScreen(viewModel: nextUpModel, onClose: {})
                            } else if presentation.preview && presentation.hasPreviewBounds {
                                Color.clear
                                    .frame(width: 240, height: 135)
                                    .anchorPreference(key: PlayerPreviewBoundsKey.self, value: .bounds) {
                                        .init(bounds: $0)
                                    }
                            }
                        }
                    }
                }
            }
            .frame(width: presentation.viewport?.width, height: presentation.viewport?.height)
            .transaction { $0.disablesAnimations = reduceMotion }
        }
    }

    private func surfaces(in view: UIView) -> [VividMPVHostView] {
        (view as? VividMPVHostView).map { [$0] } ?? view.subviews.flatMap { surfaces(in: $0) }
    }

    func testSuccessorTransitionUsesFullSizeSurfaceWithoutReplacingOrResumingPlayer() async throws {
        _ = try await TestWindowScene.connected()
        let engine = try VividEngine()
        let presentation = Presentation()
        let window = makeWindow(Harness(presentation: presentation, engine: engine, reduceMotion: false))
        defer { window.isHidden = true; window.rootViewController = nil; engine.stop() }
        try await settle(window)
        let surface = try XCTUnwrap(surfaces(in: window).first)
        let fullSize = surface.bounds.size
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        try await engine.load(url: url, options: LoadOptions(autoplay: false))
        let layer = try XCTUnwrap(engine.softwarePiPSource).layer
        engine.pause()
        let pausedPosition = engine.clock.currentTime
        var loads = 0
        let observation = engine.$startupProgress.compactMap { $0?.checkpoint }
            .filter { $0 == "opening" }.sink { _ in loads += 1 }
        defer { observation.cancel() }

        presentation.preview = true
        try await settle(window)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertLessThan(surface.bounds.width, fullSize.width)

        presentation.transitioning = true
        try await settle(window)
        XCTAssertEqual(surface.bounds.width, fullSize.width, accuracy: 1)
        XCTAssertEqual(surface.bounds.height, fullSize.height, accuracy: 1)
        XCTAssertTrue(surfaces(in: window).first === surface)
        XCTAssertTrue(engine.softwarePiPSource?.layer === layer)
        XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
        XCTAssertEqual(engine.state, .paused)
        XCTAssertEqual(engine.clock.currentTime, pausedPosition, accuracy: 0.1)
        XCTAssertEqual(loads, 0)

        presentation.preview = false
        presentation.transitioning = false
        try await settle(window)
        XCTAssertEqual(surface.bounds.width, fullSize.width, accuracy: 1)
        XCTAssertTrue(surfaces(in: window).first === surface)
        XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
        XCTAssertEqual(engine.state, .paused)
        XCTAssertEqual(loads, 0)
    }

    private func settle(_ window: UIWindow) async throws {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        window.layoutIfNeeded()
    }

    private func makeWindow<Content: View>(_ content: Content, attachToScene: Bool = true) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 844, height: 390))
        if attachToScene {
            window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        }
        window.rootViewController = UIHostingController(rootView: content)
        window.isHidden = false
        return window
    }

    private final class MobileFrames {
        var preview = CGRect.zero
        var panel = CGRect.zero
        var rotation = CGRect.zero
        var viewport = CGRect.zero
        var extrasAppeared = false
    }

    private struct MeasuredFramesKey: PreferenceKey {
        static var defaultValue: [String: CGRect] { [:] }
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    private func nextUpFixture() throws -> PlayerViewModel {
        let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"synthetic-episode-b","seasonNumber":1,"episodeNumber":2,"title":"The next chapter"}"#.utf8
        ))
        let model = PlayerViewModel()
        // The missing episode's line makes the panel its tallest.
        model.nextUpEpisode = PlayerNextUpEpisode(
            episode: episode, seriesId: "synthetic-series", seriesTitle: "Playback regression fixture",
            missingEpisode: PlayerNextUpMissingEpisode(seasonNumber: 2, episodeNumber: 1, isInAnotherSeason: true)
        )
        model.nextUpCountdownSeconds = 5
        return model
    }

    func testMobileActionsAndPreviewFitWithoutOverlapInBothOrientations() async throws {
        let model = try nextUpFixture()
        defer { model.cleanup() }
        for size in [CGSize(width: 568, height: 320), CGSize(width: 844, height: 390),
                     CGSize(width: 390, height: 844), CGSize(width: 1024, height: 768)] {
            let frames = MobileFrames()
            let layout = PlayerNextUpMobileLayout {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("mobile-layout")) } action: { frames.preview = $0 }
            } panel: { compact in
                // Measure the real production metadata/buttons.
                PlayerNextUpScreen(viewModel: model, onClose: {}).mobileNextUpPanel(compact: compact)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("mobile-layout")) } action: { frames.panel = $0 }
            } extras: {
                Color.gray.frame(height: 1000)
                    .onAppear { frames.extrasAppeared = true }
            }
            let viewport = layout
                .frame(width: size.width, height: size.height - MobilePlayerRotationControls.topClearance)
                .padding(.top, MobilePlayerRotationControls.topClearance)
            let window = makeWindow(viewport
                .coordinateSpace(name: "mobile-layout").ignoresSafeArea())
            defer { window.isHidden = true; window.rootViewController = nil }
            try await settle(window)
            print("Mobile layout \(size): preview=\(frames.preview), actions=\(frames.panel)")
            // Render the requested viewport, not the host simulator's fixed
            // window size (which would crop portrait/iPad proof images).
            let renderer = ImageRenderer(content: viewport
                .coordinateSpace(name: "mobile-layout").ignoresSafeArea())
            let snapshot = try XCTUnwrap(renderer.uiImage)
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = "Next Up controls \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertGreaterThan(frames.panel.height, 0)
            XCTAssertGreaterThanOrEqual(frames.panel.minY, MobilePlayerRotationControls.topClearance)
            XCTAssertLessThanOrEqual(frames.panel.maxY, size.height)
            XCTAssertLessThanOrEqual(frames.panel.maxX, size.width)
            XCTAssertFalse(frames.panel.intersects(frames.preview))
            XCTAssertGreaterThan(frames.preview.height, 30)
            if size.width >= 1000 {
                // iPad: the preview grows with the screen.
                XCTAssertGreaterThan(frames.preview.width, 600)
            } else if !PhoneDuo.isDuo {
                // iPhone keeps its fixed size. The Duo scales on every screen.
                XCTAssertLessThanOrEqual(frames.preview.width, 260)
            }
            XCTAssertGreaterThanOrEqual(frames.preview.minX, frames.panel.minX)
            XCTAssertFalse(frames.extrasAppeared, "iOS must not mount an On Deck shelf")
        }
    }

    func testNextUpPreviewGrowsOnIPadAndDuoButKeepsTheIPhoneSize() {
        typealias Sizing = NextUpPreviewSizing
        func width(_ w: CGFloat, _ h: CGFloat, duo: Bool = false) -> CGFloat {
            Sizing.previewSize(in: CGSize(width: w, height: h), panelHeight: 210, compact: w > h, scalesWithScreen: duo).width
        }
        // iPhone, and an iPad window under 500 points on its shorter side.
        XCTAssertEqual(width(353, 732), 260)
        XCTAssertEqual(width(804, 366), 220)
        XCTAssertEqual(width(460, 700), 260)
        // 11-inch iPad: 70% of the width in landscape, all of it in portrait.
        XCTAssertEqual(width(1140, 728), 1140 * 0.7, accuracy: 0.5)
        XCTAssertEqual(width(780, 1072), 780, accuracy: 0.5)
        // The Duo's cover screen scales too.
        XCTAssertEqual(width(342, 570, duo: true), 342, accuracy: 0.5)
    }

    func testNextUpPreviewNeverOverlapsThePanel() {
        let sizes: [CGSize] = [
            CGSize(width: 353, height: 732), CGSize(width: 804, height: 366), CGSize(width: 460, height: 700),
            CGSize(width: 704, height: 1025), CGSize(width: 1093, height: 636), CGSize(width: 1140, height: 728),
            CGSize(width: 780, height: 1072), CGSize(width: 992, height: 1312), CGSize(width: 1336, height: 940),
            CGSize(width: 342, height: 570), CGSize(width: 629, height: 843), CGSize(width: 827, height: 577),
        ]
        for size in sizes {
            for duo in [false, true] {
                for panelHeight in stride(from: CGFloat(150), through: 420, by: 10)
                    where panelHeight + NextUpPreviewSizing.gap <= size.height {
                    let preview = NextUpPreviewSizing.previewSize(
                        in: size, panelHeight: panelHeight, compact: size.width > size.height, scalesWithScreen: duo)
                    let previewFrame = CGRect(x: size.width - preview.width, y: 0, width: preview.width, height: preview.height)
                    let panelFrame = CGRect(x: 0, y: size.height - panelHeight,
                                            width: NextUpPreviewSizing.panelWidth(in: size), height: panelHeight)
                    let label = "\(size) duo \(duo) panel \(panelHeight)"
                    XCTAssertFalse(previewFrame.intersects(panelFrame), label)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(previewFrame), label)
                    XCTAssertEqual(preview.width * 9 / 16, preview.height, accuracy: 0.01, label)
                }
            }
        }
    }

    func testFullNextUpScreenFitsArtworkAndPopulatedOnDeckDataThroughRepeatedRotation() async throws {
        let model = try nextUpFixture()
        // A non-nil still exercises the complete background-artwork branch.
        // Empty URL paints its placeholder without contacting any server.
        let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"synthetic-episode","seasonNumber":1,"episodeNumber":2,"title":"A longer episode title for a narrow screen","stillUrl":""}"#.utf8
        ))
        model.nextUpEpisode = PlayerNextUpEpisode(episode: episode, seriesId: "fixture", seriesTitle: "Synthetic series title")
        model.nextUpOnDeckItems = try (0..<8).map { index in
            let item = try JSONDecoder().decode(SectionItem.self, from: Data(
                "{\"contentId\":\"fixture-deck-\(index)\",\"type\":\"movie\",\"title\":\"On Deck fixture \(index)\"}".utf8
            ))
            return PlayerOnDeckItem(item: item)
        }
        let state = Presentation()
        state.viewport = CGSize(width: 390, height: 844)
        let frames = MobileFrames()
        let viewport = FullNextUpHarness(presentation: state, model: model)
            .overlayPreferenceValue(PlayerPreviewBoundsKey.self) { anchors in
                GeometryReader { proxy in
                    Color.clear.preference(key: MeasuredFramesKey.self, value: [
                        "preview": anchors.bounds.map { proxy[$0] } ?? .zero,
                        "panel": anchors.actions.map { proxy[$0] } ?? .zero,
                        "viewport": CGRect(origin: .zero, size: proxy.size)
                    ])
                }
            }
            .onPreferenceChange(MeasuredFramesKey.self) { value in
                frames.preview = value["preview"] ?? .zero
                frames.panel = value["panel"] ?? .zero
                frames.viewport = value["viewport"] ?? .zero
            }
        let window = makeWindow(viewport)
        defer { window.isHidden = true; window.rootViewController = nil; model.cleanup() }
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390),
                     CGSize(width: 568, height: 320), CGSize(width: 390, height: 844),
                     CGSize(width: 844, height: 390), CGSize(width: 1024, height: 768)] {
            state.viewport = size
            try await settle(window)
            XCTAssertGreaterThan(frames.preview.height, 30)
            XCTAssertGreaterThan(frames.panel.height, 0)
            XCTAssertFalse(frames.panel.intersects(frames.preview))
            XCTAssertGreaterThanOrEqual(frames.preview.minY, MobilePlayerRotationControls.topClearance)
            XCTAssertGreaterThanOrEqual(frames.panel.minX, 0)
            XCTAssertLessThanOrEqual(frames.panel.maxX, frames.viewport.width + 1)
            XCTAssertLessThanOrEqual(frames.panel.maxY, frames.viewport.height + 1)
            XCTAssertGreaterThanOrEqual(frames.preview.minX, frames.panel.minX)
            XCTAssertFalse(hasScrollView(in: window), "On Deck must not render on iOS")
        }
    }

    private struct FullNextUpHarness: View {
        let presentation: Presentation
        let model: PlayerViewModel
        var body: some View {
            PlayerNextUpScreen(viewModel: model, onClose: {})
                .frame(width: presentation.viewport?.width, height: presentation.viewport?.height)
        }
    }

    private func hasScrollView(in view: UIView) -> Bool {
        view is UIScrollView || view.subviews.contains { hasScrollView(in: $0) }
    }

    func testPlayerGlassButtonsMatchTheDetailControlSize() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
            let frames = MobileFrames()
            let viewport = HStack {
                Button {} label: {
                    Image(systemName: "xmark").frame(width: VividTheme.topBarIconHitSize)
                }
                .buttonStyle(MobilePlayerGlassButtonStyle())
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("button-sizing")) } action: { frames.preview = $0 }
                Button {} label: {
                    Label("Audio & Subtitles", systemImage: "captions.bubble").padding(.horizontal, 12)
                }
                .buttonStyle(MobilePlayerGlassButtonStyle())
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("button-sizing")) } action: { frames.panel = $0 }
                Menu { Button("Auto") {} } label: { Image(systemName: "slider.horizontal.3") }
                    .menuStyle(.button)
                    .buttonStyle(MobilePlayerGlassButtonStyle())
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("button-sizing")) } action: { frames.rotation = $0 }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "button-sizing")
            let window = makeWindow(viewport)
            defer { window.isHidden = true; window.rootViewController = nil }
            try await settle(window)
            XCTAssertEqual(frames.preview.width, 44, accuracy: 0.5)
            for frame in [frames.preview, frames.panel, frames.rotation] {
                XCTAssertEqual(frame.height, VividTheme.topBarIconHitSize, accuracy: 0.5)
                XCTAssertGreaterThanOrEqual(frame.width, VividTheme.topBarIconHitSize)
            }
        }
    }

    func testPersistentRotationPillKeepsItsSizeAndTopRightPosition() async throws {
        XCTAssertNotNil(UIImage(systemName: "rectangle.landscape.rotate"))
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390),
                     CGSize(width: 568, height: 320)] {
            let frames = MobileFrames()
            let viewport = Color.black
                .overlay(alignment: .topTrailing) {
                    MobilePlayerRotationControls(orientationCoordinator: .shared, isVisible: true)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("rotation-layout"))
                        } action: { frames.rotation = $0 }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                }
                .frame(width: size.width, height: size.height)
                .coordinateSpace(name: "rotation-layout")
                .ignoresSafeArea()
            let window = makeWindow(viewport)
            defer { window.isHidden = true; window.rootViewController = nil }
            try await settle(window)
            XCTAssertEqual(frames.rotation.width, MobilePlayerRotationControls.width, accuracy: 1)
            XCTAssertEqual(frames.rotation.height, MobilePlayerRotationControls.height, accuracy: 1)
            XCTAssertEqual(frames.rotation.maxX, size.width - 16, accuracy: 1)
            XCTAssertEqual(frames.rotation.minY, 16, accuracy: 1)
            let renderer = ImageRenderer(content: viewport)
            let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
            attachment.name = "Persistent rotation controls \(Int(size.width))x\(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testTwentyPreviewCyclesKeepOneActualVividView() async throws {
        _ = try await TestWindowScene.connected()
        let engine = try VividEngine()
        let presentation = Presentation()
        let window = makeWindow(Harness(presentation: presentation, engine: engine))
        defer { window.isHidden = true; window.rootViewController = nil; engine.stop() }
        try await settle(window)
        let original = try XCTUnwrap(surfaces(in: window).first)
        for _ in 0..<20 {
            presentation.preview = true
            try await settle(window)
            XCTAssertEqual(surfaces(in: window).count, 1)
            XCTAssertTrue(surfaces(in: window).first === original)
            XCTAssertEqual(original.bounds.width, 240, accuracy: 1)
            XCTAssertEqual(original.bounds.height, 135, accuracy: 1)
            presentation.preview = false
            try await settle(window)
            XCTAssertTrue(surfaces(in: window).first === original)
            XCTAssertGreaterThan(original.bounds.width, 240)
        }
        print("Preview lifecycle: 40 transitions, 1 Vivid view, 0 replacements")
    }

    func testEarlyExpansionAndMissingPreviewGeometryKeepTheSurface() async throws {
        let engine = try VividEngine()
        let presentation = Presentation()
        let window = makeWindow(Harness(presentation: presentation, engine: engine))
        defer { window.isHidden = true; window.rootViewController = nil; engine.stop() }
        try await settle(window)
        let original = try XCTUnwrap(surfaces(in: window).first)
        presentation.hasPreviewBounds = false
        presentation.preview = true
        try await settle(window)
        XCTAssertTrue(surfaces(in: window).first === original)
        presentation.preview = false
        presentation.preview = true
        presentation.preview = false
        try await settle(window)
        XCTAssertEqual(surfaces(in: window).count, 1)
        XCTAssertTrue(surfaces(in: window).first === original)
    }

    func testStructuralBranchChangeRetainsTheEngineOwnedSurface() async throws {
        _ = try await TestWindowScene.connected()
        let engine = try VividEngine()
        let presentation = Presentation()
        let window = makeWindow(Harness(presentation: presentation, engine: engine, legacy: true))
        defer { window.isHidden = true; window.rootViewController = nil; engine.stop() }
        try await settle(window)
        let original = try XCTUnwrap(surfaces(in: window).first)
        presentation.preview = true
        try await settle(window)
        XCTAssertTrue(surfaces(in: window).first === original)
    }

    func testPlayingPreviewRetainsVividSessionAndLayerThroughRotationAndNextEpisode() async throws {
        _ = try await TestWindowScene.connected()
        let engine = try VividEngine()
        engine.volume = 0
        let presentation = Presentation()
        presentation.preview = true
        let model = try nextUpFixture()
        let window = makeWindow(Harness(presentation: presentation, engine: engine, reduceMotion: false, nextUpModel: model))
        defer { window.isHidden = true; window.rootViewController = nil; engine.stop(); model.cleanup() }
        try await settle(window)
        let surface = try XCTUnwrap(surfaces(in: window).first)
        // The bundled clip is only two seconds long. Keep real moving media
        // running throughout layout/rotation checks instead of racing EOF.
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let asset = AVURLAsset(url: source)
        let clipDuration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        for mediaType in [AVMediaType.video, .audio] {
            for sourceTrack in try await asset.loadTracks(withMediaType: mediaType) {
                let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid))
                for index in 0..<30 {
                    try track.insertTimeRange(CMTimeRange(start: .zero, duration: clipDuration), of: sourceTrack,
                                              at: CMTimeMultiply(clipDuration, multiplier: Int32(index)))
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        exporter.outputURL = url
        exporter.outputFileType = .mov
        await exporter.export()
        guard exporter.status == .completed else { throw exporter.error ?? URLError(.cannotCreateFile) }
        let options = LoadOptions()
        try await engine.load(url: url, options: options)
        engine.play()
        let layer = try XCTUnwrap(engine.softwarePiPSource).layer
        XCTAssertEqual(engine.videoRoute, .sampleBuffer)
        XCTAssertNil(engine.currentAVPlayer)
        XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
        let deadline = ContinuousClock.now + .seconds(15)
        while !layer.isReadyForDisplay && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(layer.isReadyForDisplay, "The synthetic video must actually have a picture before expansion")
        func attachFrame(_ name: String) {
            let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        attachFrame("Before expansion - playing synthetic preview")
        let position = engine.currentTime
        var successorLoads = 0
        let observation = engine.$startupProgress.compactMap { $0?.checkpoint }
            .filter { $0 == "opening" }.sink { _ in successorLoads += 1 }
        defer { observation.cancel() }
        // Resize the actual playing Next Up screen before expanding it, not
        // just an isolated panel. The preview must remain the same ready layer.
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390),
                     CGSize(width: 390, height: 844)] {
            presentation.viewport = size
            try await settle(window)
            XCTAssertTrue(surfaces(in: window).first === surface)
            XCTAssertTrue(engine.softwarePiPSource?.layer === layer)
            XCTAssertNil(engine.currentAVPlayer)
            XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
            XCTAssertTrue(layer.isReadyForDisplay)
            XCTAssertGreaterThan(surface.bounds.height, 30)
            XCTAssertEqual(successorLoads, 0)
        }
        presentation.viewport = nil
        presentation.preview = false
        try await settle(window)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(surfaces(in: window).first === surface)
        XCTAssertTrue(engine.softwarePiPSource?.layer === layer)
        XCTAssertNil(engine.currentAVPlayer)
        XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
        XCTAssertTrue(layer.isReadyForDisplay)
        XCTAssertGreaterThanOrEqual(engine.currentTime, position)
        XCTAssertEqual(successorLoads, 0)
        attachFrame("After expansion - same synthetic video item")

        // The rotation pill changes scene geometry, not playback. Exercise
        // both resulting viewport shapes on the live native video surface.
        // Actual UIKit rotation/button delivery is checked interactively.
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
            let previousPosition = engine.currentTime
            presentation.viewport = size
            try await settle(window)
            XCTAssertTrue(surfaces(in: window).first === surface)
            XCTAssertTrue(engine.softwarePiPSource?.layer === layer)
            XCTAssertNil(engine.currentAVPlayer)
            XCTAssertTrue(layer.superlayer?.superlayer === surface.layer)
            XCTAssertTrue(layer.isReadyForDisplay)
            // The surface deliberately paints through safe-area strips;
            // the simulator adds 14 points in this landscape-sized fixture.
            // Verify the orientation, not equality with the outer safe frame.
            if size.width > size.height {
                XCTAssertGreaterThan(surface.bounds.width, surface.bounds.height)
            } else {
                XCTAssertGreaterThan(surface.bounds.height, surface.bounds.width)
            }
            XCTAssertGreaterThanOrEqual(engine.currentTime, previousPosition)
            XCTAssertEqual(successorLoads, 0)
        }
        presentation.viewport = nil
        try await settle(window)

        engine.pause()
        let pausedPosition = engine.currentTime
        presentation.preview = true
        try await settle(window)
        presentation.preview = false
        try await settle(window)
        XCTAssertEqual(engine.state, .paused, "Resizing must not resume a paused preview")
        XCTAssertEqual(engine.currentTime, pausedPosition, accuracy: 0.1)
        XCTAssertEqual(successorLoads, 0)

        // Next pressed before a preview can lay out: one actual successor
        // load, using the same engine and host with a fresh render layer.
        presentation.hasPreviewBounds = false
        presentation.preview = true
        engine.prepareForItemReplacement()
        try await engine.load(url: url, options: options)
        presentation.hasPreviewBounds = true
        engine.play()
        let successorDeadline = ContinuousClock.now + .seconds(15)
        while !engine.hasFirstFrameReadyForDisplay && ContinuousClock.now < successorDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(engine.hasFirstFrameReadyForDisplay)
        let successorLayer = try XCTUnwrap(engine.softwarePiPSource).layer
        XCTAssertTrue(successorLayer.isReadyForDisplay)
        presentation.preview = false
        try await settle(window)
        XCTAssertTrue(surfaces(in: window).first === surface)
        XCTAssertTrue(engine.softwarePiPSource?.layer === successorLayer)
        XCTAssertTrue(successorLayer.superlayer?.superlayer === surface.layer)
        XCTAssertFalse(successorLayer === layer)
        XCTAssertNil(engine.currentAVPlayer)
        XCTAssertEqual(successorLoads, 1)
        XCTAssertNil(engine.errorInfo)
        XCTAssertTrue(engine.hasFirstFrameReadyForDisplay)

    }
}
