import Foundation

/// Why the server converts what's playing instead of sending the file as it
/// is: the Reason row in the player's Stats.
///
/// Only causes Vivid knows are named. A server's own text and codes never
/// reach the screen, and a code that isn't listed here shows no row, as does
/// one that covers several causes (Silo's `container_normalization` and
/// `copy_routes_exhausted`, or `DirectPlayError` on Emby and Jellyfin).
enum PlaybackConversionReason: Equatable, Sendable {
    /// The device can't decode the video, or the output can't show its range.
    case videoFormat
    case audioFormat
    case fileFormat
    /// The picture is larger than this device plays.
    case resolution
    /// The server draws the chosen subtitle into the video.
    case subtitles
    /// The file is over the quality the player is set to, whether the viewer
    /// chose it or Vivid stepped down to it.
    case selectedQuality
    /// The server's own limit, known because the file is within Vivid's.
    case serverLimit
    /// A bitrate limit that may be Vivid's or the server's.
    case bitrateLimit

    /// A word or two, so the row stays on one line in every language.
    var displayText: String {
        switch self {
        case .videoFormat: String(localized: "Video format", comment: "Playback stats: why the server converts the stream; the device can't play the video's format")
        case .audioFormat: String(localized: "Audio format", comment: "Playback stats: why the server converts the stream; the device can't play the audio's format")
        case .fileFormat: String(localized: "File format", comment: "Playback stats: why the server converts the stream; the device can't open the file's format")
        case .resolution: String(localized: "Resolution")
        case .subtitles: String(localized: "Subtitles")
        case .selectedQuality: String(localized: "Selected quality", comment: "Playback stats: why the server converts the stream; the quality the player is set to")
        case .serverLimit: String(localized: "Server limit", comment: "Playback stats: why the server converts the stream; the server's own bitrate limit")
        case .bitrateLimit: String(localized: "Bitrate limit", comment: "Playback stats: why the server converts the stream; it isn't known whose limit")
        }
    }

    // MARK: Silo

    /// The reason in a Silo plan's `decision_reason`, which names the last
    /// step that shaped the stream. `bandwidthCap` is the one Vivid sent.
    static func silo(plan: PlaybackV3Plan, qualityID: String, bandwidthCap: CarriedBandwidthCap) -> Self? {
        guard plan.delivery != PlaybackProtocolV3.PlanDelivery.originalHTTP else { return nil }
        let encodesVideo = plan.delivery == PlaybackProtocolV3.PlanDelivery.transcodeHLS
        switch plan.decisionReason {
        case "subtitle_burn_in_required": return .subtitles
        case "audio_adaptation", "hls_audio_adaptation": return .audioFormat
        case "quality_device_limit": return .resolution
        case "quality_auto_source":
            // Nothing lowered the quality, so the video itself needs it.
            return encodesVideo ? .videoFormat : nil
        case "quality_fixed_rung":
            // Also sent when the file already fits the chosen quality and is
            // encoded for its format.
            guard encodesVideo, let height = plan.source.height, height > 0,
                  let sent = plan.effectiveRecipe.height, sent > 0 else { return nil }
            // An odd height is encoded one line shorter.
            if sent < height - 1 { return .selectedQuality }
            guard case .inEffect(let cap) = bandwidthCap else { return nil }
            guard let cap else { return .videoFormat }
            guard let bitrate = plan.source.bitrateKbps, bitrate > 0 else { return nil }
            return bitrate > cap ? .selectedQuality : .videoFormat
        case "quality_bandwidth_cap":
            switch bandwidthCap {
            // Vivid asked for no cap, so this one is the server's.
            case .inEffect(nil): return .serverLimit
            case .inEffect(let cap?):
                return (plan.source.bitrateKbps ?? 0) > cap ? overAskedCap(qualityID: qualityID) : .bitrateLimit
            case .savedSetting: return .bitrateLimit
            }
        default: return nil
        }
    }

    // MARK: Emby and Jellyfin

    /// The reason for an Emby or Jellyfin transcode, from the
    /// `TranscodeReasons` in `transcodingURL` and from what Vivid asked for:
    /// `body` is its PlaybackInfo request, `source` the media source and
    /// `qualityID` the quality that request was for. The URL is the answer
    /// from before any subtitle was asked for, which says why there's a
    /// transcode at all.
    ///
    /// With several, a cause in the video comes first, as it's the one that
    /// makes the server encode, then the subtitle, the audio and the file.
    static func mediaServer(
        transcodingURL: String?, body: [String: Any], source: [String: Any], qualityID: String?, drawsSubtitle: Bool
    ) -> Self? {
        let codes = Set(ServerSubtitleBurnIn.transcodeReasons(transcodingURL: transcodingURL))
        if !codes.isDisjoint(with: videoFormatCodes) { return .videoFormat }
        // Vivid rules out a video copy itself when the picture must shrink.
        if body["AllowVideoStreamCopy"] as? Bool == false || codes.contains("videoresolutionnotsupported") {
            return isTaller(source, thanQuality: qualityID) ? .selectedQuality : .resolution
        }
        if codes.contains("containerbitrateexceedslimit") {
            return bitrateReason(body: body, source: source, qualityID: qualityID)
        }
        if drawsSubtitle { return .subtitles }
        if !codes.isDisjoint(with: audioFormatCodes) { return .audioFormat }
        return codes.contains("containernotsupported") ? .fileFormat : nil
    }

    private static let videoFormatCodes: Set<String> = [
        "videocodecnotsupported", "videoprofilenotsupported", "videolevelnotsupported", "videobitdepthnotsupported",
        "videoframeratenotsupported", "videorangetypenotsupported", "videocodectagnotsupported",
        "refframesnotsupported", "anamorphicvideonotsupported", "interlacedvideonotsupported",
    ]

    private static let audioFormatCodes: Set<String> = [
        "audiocodecnotsupported", "audiochannelsnotsupported", "audioprofilenotsupported",
        "audiosampleratenotsupported", "audiobitdepthnotsupported",
    ]

    /// Whose bitrate limit it is. Vivid's request always carries one, high
    /// enough for any file when no quality sets it.
    private static func bitrateReason(body: [String: Any], source: [String: Any], qualityID: String?) -> Self {
        let profile = body["DeviceProfile"] as? [String: Any]
        guard let asked = profile?["MaxStreamingBitrate"] as? Int, let bitrate = source["Bitrate"] as? Int, bitrate > 0 else {
            return .bitrateLimit
        }
        return bitrate > asked ? overAskedCap(qualityID: qualityID ?? ApplePlaybackQuality.autoId) : .serverLimit
    }

    private static func isTaller(_ source: [String: Any], thanQuality qualityID: String?) -> Bool {
        let video = (source["MediaStreams"] as? [[String: Any]] ?? []).first { $0["Type"] as? String == "Video" }
        guard let height = video?["Height"] as? Int,
              let limit = ApplePlaybackQuality.requestOptions.first(where: { $0.id == qualityID })?.resolution
                  .split(separator: "p").first.flatMap({ Int($0) }) else { return false }
        return height > limit
    }

    // MARK: Shared

    /// A file over the cap Vivid asked for is over the selected quality,
    /// unless that is Auto or Original: a cap saved without a resolution
    /// names no quality the viewer would recognise.
    private static func overAskedCap(qualityID: String) -> Self {
        [ApplePlaybackQuality.autoId, ApplePlaybackQuality.originalId].contains(qualityID) ? .bitrateLimit : .selectedQuality
    }
}

extension PreparedPlayback {
    /// Why the server converts this stream, or nil when it doesn't or Vivid
    /// can't say.
    var conversionReason: PlaybackConversionReason? {
        guard let protocolV3 else { return serverConversionReason }
        return PlaybackConversionReason.silo(plan: protocolV3.plan, qualityID: activeQualityId, bandwidthCap: bandwidthCap)
    }

    /// How an Emby or Jellyfin transcode is delivered, as a Silo plan would
    /// name it: a remux when the server only repackages the video, even if it
    /// converts the audio. A subtitle drawn in needs a full encode. Both
    /// servers call the stream a transcode, so that's also the answer when
    /// nothing shows the video is copied.
    var serverHLSDelivery: String {
        transcodeSubtitles?.copiesVideo == true && transcodeSubtitles?.burnedIndex == nil
            ? PlaybackProtocolV3.PlanDelivery.remuxHLS
            : PlaybackProtocolV3.PlanDelivery.transcodeHLS
    }
}
