import AVFoundation
import Foundation

/// The HLS transcode Vivid asks Emby and Jellyfin for when a file can't play
/// as stored. Lucid Engine plays it with FFmpeg, so the stream may carry
/// whatever this device decodes and its outputs take: HEVC where VideoToolbox
/// decodes it in hardware, HDR only for a display that shows it, and as many
/// audio channels as the route takes.
///
/// Read afresh for each PlaybackInfo request (``current``), because the
/// display and the audio route can change between plays.
struct ServerHLSTranscode: Equatable, Sendable {
    /// VideoToolbox decodes HEVC in hardware: every supported iPhone, iPad
    /// and Apple TV 4K, but not Apple TV HD or the simulator.
    let hevc: Bool
    /// The display shows HDR10 or HLG.
    let hdrDisplay: Bool
    /// The most channels the audio route takes, from 2 to 8.
    let audioChannels: Int

    init(hevc: Bool, hdrDisplay: Bool, audioChannels: Int) {
        self.hevc = hevc
        self.hdrDisplay = hdrDisplay
        self.audioChannels = Self.routeChannels(audioChannels)
    }

    /// The device, display and audio route as they are now.
    static var current: ServerHLSTranscode {
        let hdr = ApplePlaybackHDRAvailability.probe()
        return ServerHLSTranscode(
            hevc: AppleDecodeCapabilities.hardwareVideoCodecs.contains("hevc"),
            hdrDisplay: hdr.supportsHDR10 || hdr.supportsHLG,
            audioChannels: AVAudioSession.sharedInstance().maximumOutputNumberOfChannels)
    }

    /// A route's channel count, kept between stereo and 7.1. A route that
    /// reports none (0) is treated as stereo.
    static func routeChannels(_ reported: Int) -> Int {
        min(max(reported, 2), 8)
    }

    /// Which server the profiles are for. The two name fragmented MP4
    /// segments differently: Jellyfin makes broken segments from Emby's name,
    /// and what Emby does with Jellyfin's isn't documented.
    ///
    /// Each core confirms the server from the version `/System/Info/Public`
    /// reports (Emby is 4.x, Jellyfin 10 and later). A server it can't
    /// confirm, such as a Jellyfin server saved as an Emby account or the
    /// other way round, or one whose version can't be read, is
    /// ``unconfirmed`` and keeps the profile Vivid asked for before.
    enum Server: Equatable, Sendable {
        case jellyfin
        /// `fragmentedMP4` for Emby 4.7.0.16 and later, the first version
        /// Emby's own web client sends `m4s` to.
        case emby(fragmentedMP4: Bool)
        /// Not confirmed as the server the core expects.
        case unconfirmed

        /// For the Emby core: Emby's web client sends `m4s,ts` for HLS from
        /// 4.7.0.16. A version of 10 or more is Jellyfin's.
        static func emby(version: String) -> Server {
            guard let major = majorVersion(version), major < 10 else { return .unconfirmed }
            return .emby(fragmentedMP4: EmbyAdapter.isVersion(version, atLeast: [4, 7, 0, 16]))
        }

        /// For the Jellyfin core: Jellyfin's versions start at 10; a lower
        /// one is Emby's.
        static func jellyfin(version: String) -> Server {
            guard let major = majorVersion(version), major >= 10 else { return .unconfirmed }
            return .jellyfin
        }

        private static func majorVersion(_ version: String) -> Int? {
            version.split(separator: ".").first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
    }

    /// The single profile Vivid sent before: MPEG-TS HLS with H.264 and
    /// stereo AAC, which both servers serve.
    static var legacyProfile: [String: Any] {
        [
            "Type": "Video", "Container": "ts", "Protocol": "hls", "VideoCodec": "h264", "AudioCodec": "aac",
            "Context": "Streaming", "MaxAudioChannels": "2", "MinSegments": 2, "SegmentLength": 6,
        ]
    }

    /// The audio codecs a transcode may carry. Both servers stream-copy a
    /// source in this list when its channels fit, and encode anything else
    /// to the first, AAC: up to 7.1 with FFmpeg's own encoder, and 5.1 when
    /// Jellyfin uses `libfdk_aac`, which it caps at six channels.
    static let audioCodecs = "aac,ac3,eac3"

    /// The `TranscodingProfiles` for one PlaybackInfo request.
    ///
    /// - Jellyfin: fragmented MP4 HLS (`Container` `mp4`, 10.7 and later)
    ///   first, then MPEG-TS HLS with H.264, which Jellyfin keeps for live TV
    ///   tuners set to the most compatible profile. Both carry the same audio,
    ///   so the MP4 profile wins every tie in Jellyfin's ranking.
    /// - Emby: one profile, `m4s,ts` as Emby's web client sends it, or `ts`
    ///   on a server older than 4.7.0.16.
    /// - A server the core can't confirm: ``legacyProfile``.
    func profiles(for server: Server, source: [String: Any]) -> [[String: Any]] {
        let video = videoCodecs(for: server, source: source).joined(separator: ",")
        func profile(container: String, videoCodec: String) -> [String: Any] {
            ["Type": "Video", "Container": container, "Protocol": "hls", "VideoCodec": videoCodec,
             "AudioCodec": Self.audioCodecs, "Context": "Streaming", "MaxAudioChannels": String(audioChannels),
             "MinSegments": 2, "SegmentLength": 6]
        }
        switch server {
        case .jellyfin:
            return [profile(container: "mp4", videoCodec: video), profile(container: "ts", videoCodec: "h264")]
        case .emby(let fragmentedMP4):
            return [profile(container: fragmentedMP4 ? "m4s,ts" : "ts", videoCodec: video)]
        case .unconfirmed:
            return [Self.legacyProfile]
        }
    }

    /// The video codecs a transcode may carry, in the order the server
    /// should encode them. A source codec anywhere in the list can be copied.
    ///
    /// HEVC is offered only with a hardware decoder, and never for an HDR
    /// source on a display that can't show HDR: both servers encode to SDR,
    /// but a copy would carry HDR, so that source is encoded to SDR H.264 as
    /// before. It's never offered for a Dolby Vision source either: Jellyfin
    /// keeps the Dolby Vision configuration record in a copy only for a
    /// client that declares the `DOVI` range type, which would also change
    /// direct play, and a profile 5 copy without it decodes with the wrong
    /// colours (Emby's handling isn't documented). Jellyfin lists HEVC first, which
    /// only takes effect when its admin turns on HEVC encoding
    /// (`AllowHevcEncoding`, off by default; otherwise Jellyfin moves HEVC
    /// behind H.264). Emby lists it second, so its encodes stay H.264, since
    /// Emby's HEVC encoding is experimental.
    func videoCodecs(for server: Server, source: [String: Any]) -> [String] {
        guard hevc, !Self.isDolbyVision(source), hdrDisplay || !Self.isHDR(source) else { return ["h264"] }
        switch server {
        case .jellyfin: return ["hevc", "h264"]
        case .emby: return ["h264", "hevc"]
        case .unconfirmed: return ["h264"]
        }
    }

    /// Whether a transcode of `source` may copy HDR video: an HEVC HDR
    /// source with HEVC offered. Any other HDR source (AV1 or VP9, say) is
    /// encoded, never copied.
    func mayCopyHDR(to server: Server, source: [String: Any]) -> Bool {
        let codec = (Self.video(source)["Codec"] as? String ?? "").lowercased()
        return ["hevc", "h265"].contains(codec) && Self.isHDR(source)
            && videoCodecs(for: server, source: source).contains("hevc")
    }

    /// Whether the transcode URL leaves the video to be copied: no
    /// `AllowVideoStreamCopy=false` (a size or range change) and no subtitle
    /// drawn in (`SubtitleMethod=Encode`). Jellyfin adds its SDR versions
    /// only to a copy.
    static func urlAllowsVideoCopy(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value?.lowercased()
        }
        return value("AllowVideoStreamCopy") != "false" && value("SubtitleMethod") != "encode"
    }

    /// Jellyfin's variant playlist (`main.m3u8`, with the same query) in
    /// place of its master playlist. When Jellyfin copies HDR video, its
    /// master playlist adds SDR versions of the stream at the same bitrate
    /// (an H.264 encode, and an HEVC one when HEVC encoding is on), and
    /// FFmpeg opens every version it lists. Each opening starts a new encode
    /// of the play session and stops the others, so opening the stream would
    /// start a 4K tone-mapping encode and restart the copy. The master lists
    /// `main.m3u8` with the same query as the copy itself.
    static func variantPlaylistURL(_ url: URL) -> URL {
        guard url.lastPathComponent.caseInsensitiveCompare("master.m3u8") == .orderedSame,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let slash = components.percentEncodedPath.lastIndex(of: "/") else { return url }
        components.percentEncodedPath = String(components.percentEncodedPath[...slash]) + "main.m3u8"
        return components.url ?? url
    }

    /// Whether the source's video is HDR or Dolby Vision: the range the
    /// playback limits read, plus Emby's `ExtendedVideoType`.
    static func isHDR(_ source: [String: Any]) -> Bool {
        isDolbyVision(source) || ["hdr", "hlg", "hyperloggamma"].contains { rangeText(source).contains($0) }
    }

    /// Whether the source's video is Dolby Vision, of any profile.
    static func isDolbyVision(_ source: [String: Any]) -> Bool {
        (video(source)["DvProfile"] as? Int ?? 0) > 0 || ["dovi", "dolby"].contains { rangeText(source).contains($0) }
    }

    private static func video(_ source: [String: Any]) -> [String: Any] {
        (source["MediaStreams"] as? [[String: Any]] ?? []).first { $0["Type"] as? String == "Video" } ?? [:]
    }

    private static func rangeText(_ source: [String: Any]) -> String {
        let video = video(source)
        return ((video["VideoRangeType"] as? String ?? "") + " " + (video["VideoRange"] as? String ?? "")
            + " " + (video["ExtendedVideoType"] as? String ?? "")).lowercased()
    }
}
