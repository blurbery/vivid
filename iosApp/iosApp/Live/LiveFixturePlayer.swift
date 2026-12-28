#if DEBUG
import AVFoundation
import Foundation

/// Plays one local video as every title of the Live fixture, so the preview
/// and full screen can be tried with no server. Launch with
/// `VIVID_LIVE_FIXTURE` and `VIVID_LIVE_FIXTURE_VIDEO`, the path of the file.
/// A title that's joined past the end of the file starts part-way in all the
/// same. Never in a release build.
@MainActor
enum LiveFixturePlayer {
    private static let file: URL? = {
        guard LiveFixture.shared != nil, let path = setting("VIVID_LIVE_FIXTURE_VIDEO") else { return nil }
        return URL(fileURLWithPath: path)
    }()

    /// From the environment, or a launch argument of the same name for tools
    /// that can only pass those.
    static func setting(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name] ?? UserDefaults.standard.string(forKey: name)
    }

    static func make() -> PlayerViewModel {
        let model = PlayerViewModel()
        guard let file else { return model }
        let recorder = PlayerTestRecorder()
        recorder.prepareFreshPlayback = { [weak model] position in
            let length = try await AVURLAsset(url: file).load(.duration).seconds
            let id = model?.programmeEntry?.contentId ?? "fixture"
            let title = model?.programmeEntry?.episode.title ?? ""
            let start = (position ?? 0).truncatingRemainder(dividingBy: max(1, length))
            let detail = try JSONDecoder().decode(WatchDetail.self, from: JSONSerialization.data(withJSONObject: [
                "contentId": id, "type": "movie", "title": title, "versions": [["fileId": 1]],
            ]))
            let version = FileVersion(
                fileId: 1, fileName: file.lastPathComponent, resolution: "1920x1080", codecVideo: "h264", codecAudio: "aac",
                hdr: false, container: file.pathExtension, fileSize: 1, duration: length, bitrate: 8_000_000,
                videoTracks: nil, audioTracks: nil, subtitleTracks: nil, chapters: nil, intro: nil, credits: nil, recap: nil)
            return PreparedPlayback(watchDetail: detail, selectedVersion: version, session: PlaybackSessionResponse(
                sessionId: "fixture-\(UUID().uuidString)", userId: nil, profileId: nil, mediaFileId: 1,
                playMethod: "DirectPlay", position: start, isPaused: false, streamUrl: file.absoluteString,
                audioTrackIndex: nil, durationSeconds: length, subtitleUrls: nil, playbackInfo: nil))
        }
        model.testRecorder = recorder
        return model
    }
}
#endif
