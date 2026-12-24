import Combine
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// External subtitle files are parsed off the main thread. While one is being
/// parsed, its track is already listed and can be chosen or removed, and the
/// title can change, just as while the file is still being fetched.
@MainActor
final class SubtitleParsingOffMainTests: XCTestCase {
    /// Records the thread each parse starts on and, while held, keeps the
    /// parse there until the test lets it go. It never holds the main thread,
    /// so code that parses on it fails these tests instead of hanging them.
    private final class ParseGate: @unchecked Sendable {
        private let lock = NSLock()
        private let released = DispatchSemaphore(value: 0)
        private let holds: Bool
        private var onMainThread: [Bool] = []

        init(holds: Bool = false) { self.holds = holds }

        var parses: [Bool] { lock.withLock { onMainThread } }

        func parsingStarted() {
            let main = Thread.isMainThread
            lock.withLock { onMainThread.append(main) }
            if holds, !main { _ = released.wait(timeout: .now() + 10) }
        }

        func release() { released.signal() }
    }

    func testEveryFileIsParsedOnceOffTheMainThreadAndListedAtOnce() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let gate = ParseGate()
        let files = try (0..<6).map { try fixture("Line \($0)") }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let added = files.enumerated().map { offset, file in
            let track = add(file, to: engine, gate: gate, name: "File \(offset)")
            XCTAssertEqual(engine.subtitleTracks.last?.id, track.id, "listed before it's read")
            return track
        }
        XCTAssertEqual(Set(added.map(\.id)).count, files.count)
        XCTAssertEqual(add(files[2], to: engine, gate: gate, name: "File 2").id, added[2].id, "the same file keeps its id")
        try await wait("every file loads") { !engine.isLoadingSubtitles }

        XCTAssertEqual(gate.parses, Array(repeating: false, count: files.count), "one parse a file, none on the main thread")
        XCTAssertEqual(engine.subtitleTracks.map(\.id), added.map(\.id))
        XCTAssertEqual(engine.subtitleTracks.map(\.name), (0..<files.count).map { "File \($0)" })
        engine.debugReceivePlaybackTime(1)
        for (offset, track) in added.enumerated() {
            engine.selectSubtitleTrack(index: track.id)
            XCTAssertEqual(texts(engine.subtitleCues), ["Line \(offset)"])
        }
    }

    func testATrackChosenBeforeItsParseEndsShowsOnceItHas() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let gate = ParseGate(holds: true)
        defer { gate.release() }
        let file = try fixture("Caption")
        defer { try? FileManager.default.removeItem(at: file) }
        let track = add(file, to: engine, gate: gate)
        try await wait("parsing starts") { !gate.parses.isEmpty }
        engine.debugReceivePlaybackTime(1)
        engine.selectSubtitleTrack(index: track.id)
        engine.selectSecondarySubtitleTrack(index: track.id)
        XCTAssertTrue(engine.isLoadingSubtitles)
        XCTAssertFalse(engine.hasLoadedExternalSubtitle(id: track.id))
        XCTAssertTrue(engine.subtitleCues.isEmpty)

        gate.release()
        try await wait("the file loads") { !engine.isLoadingSubtitles }
        XCTAssertTrue(engine.hasLoadedExternalSubtitle(id: track.id))
        XCTAssertEqual(engine.activeSubtitleTrackIndex, track.id)
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
        XCTAssertEqual(texts(engine.secondarySubtitleCues), ["Caption"])
    }

    func testATitleSwitchMidParseDropsTheOldFile() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        var failures: [Int] = []
        let subscription = engine.externalSubtitleFailed.sink { failures.append($0) }
        defer { subscription.cancel() }
        let gate = ParseGate(holds: true)
        defer { gate.release() }
        let oldFile = try fixture("Old title"), newFile = try fixture("New title")
        defer { [oldFile, newFile].forEach { try? FileManager.default.removeItem(at: $0) } }
        let old = add(oldFile, to: engine, gate: gate)
        engine.selectSubtitleTrack(index: old.id)
        try await wait("parsing starts") { !gate.parses.isEmpty }
        XCTAssertFalse(engine.hasLoadedExternalSubtitle(id: old.id), "still parsing")

        engine.stop()
        XCTAssertFalse(engine.isLoadingSubtitles)
        let new = add(newFile, to: engine, gate: ParseGate())
        engine.selectSubtitleTrack(index: new.id)
        try await wait("the new title's file loads") { !engine.isLoadingSubtitles }
        engine.debugReceivePlaybackTime(1)
        XCTAssertEqual(texts(engine.subtitleCues), ["New title"])

        gate.release()
        try await settle()
        XCTAssertFalse(engine.hasLoadedExternalSubtitle(id: old.id), "the old title's cues were dropped")
        XCTAssertEqual(engine.subtitleTracks.map(\.id), [new.id])
        XCTAssertEqual(texts(engine.subtitleCues), ["New title"])
        XCTAssertFalse(engine.isLoadingSubtitles)
        XCTAssertTrue(failures.isEmpty)
    }

    func testAFileRemovedWhileItIsParsedStaysRemoved() async throws {
        let engine = VividEngine()
        defer { engine.stop() }
        var failures: [Int] = []
        let subscription = engine.externalSubtitleFailed.sink { failures.append($0) }
        defer { subscription.cancel() }
        let gate = ParseGate(holds: true)
        defer { gate.release() }
        let file = try fixture("Caption")
        defer { try? FileManager.default.removeItem(at: file) }
        let removed = add(file, to: engine, gate: gate)
        engine.selectSubtitleTrack(index: removed.id)
        engine.debugReceivePlaybackTime(1)
        try await wait("parsing starts") { !gate.parses.isEmpty }
        XCTAssertTrue(engine.removeExternalSubtitleTrack(id: removed.id), "its text hasn't arrived yet")
        XCTAssertFalse(engine.isLoadingSubtitles)

        gate.release()
        try await settle()
        XCTAssertFalse(engine.hasLoadedExternalSubtitle(id: removed.id))
        XCTAssertTrue(engine.subtitleTracks.isEmpty)
        XCTAssertNil(engine.activeSubtitleTrackIndex)
        XCTAssertTrue(engine.subtitleCues.isEmpty)
        XCTAssertTrue(failures.isEmpty, "a removed file isn't a failed one")

        let again = add(file, to: engine, gate: ParseGate())
        XCTAssertNotEqual(again.id, removed.id)
        engine.selectSubtitleTrack(index: again.id)
        try await wait("the file loads again") { !engine.isLoadingSubtitles }
        XCTAssertEqual(texts(engine.subtitleCues), ["Caption"])
    }

    // MARK: - Helpers

    /// Adds a file whose parse reports to `gate`, and to no other test's.
    private func add(_ file: URL, to engine: VividEngine, gate: ParseGate, name: String? = nil) -> TrackInfo {
        VividSubtitleLoader.$debugParsingStarted.withValue({ gate.parsingStarted() }) {
            engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: file, name: name))
        }
    }

    private func fixture(_ line: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-parse-test-" + UUID().uuidString).appendingPathExtension("srt")
        try "1\n00:00:00,000 --> 00:00:10,000\n\(line)\n".write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    /// Time for a released parse to end and come back to the main actor.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }

    private func texts(_ cues: [SubtitleCue]) -> [String] {
        cues.map { if case .text(let text) = $0.body { return text }; return "Non-text cue" }
    }
}
