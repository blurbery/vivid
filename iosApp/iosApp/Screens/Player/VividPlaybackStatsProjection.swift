import Foundation

/// The session's fixed source details that the engine can't infer from the
/// media: where it streams from, how it's delivered and why it's converted,
/// the container, the playback rate and the secondary subtitle's name.
struct VividPlaybackStatsSourceMetadata: Equatable {
    let source: String?
    let delivery: String?
    let container: String?
    let playbackRate: Double?
    let secondarySubtitleLabel: String?
    let conversionReason: String?

    init(
        sourceURL: URL?,
        delivery: String?,
        container: String?,
        playbackRate: Double?,
        secondarySubtitleLabel: String? = nil,
        conversionReason: String? = nil
    ) {
        source = Self.sourceLabel(for: sourceURL)
        self.delivery = Self.deliveryLabel(delivery)
        self.container = Self.containerLabel(container)
        self.playbackRate = playbackRate
        self.secondarySubtitleLabel = secondarySubtitleLabel
        self.conversionReason = conversionReason
    }

    private static func sourceLabel(for url: URL?) -> String? {
        guard let url else { return nil }
        if url.isFileURL { return String(localized: "Offline file", comment: "Playback stats source: a downloaded file") }
        if let host = url.host, !host.isEmpty { return host }
        return url.scheme?.uppercased()
    }

    private static func deliveryLabel(_ value: String?) -> String? {
        switch value {
        case PlaybackProtocolV3.PlanDelivery.originalHTTP: return String(localized: "Original HTTP", comment: "Playback stats delivery")
        case PlaybackProtocolV3.PlanDelivery.remuxProgressive: return String(localized: "Remux")
        case PlaybackProtocolV3.PlanDelivery.remuxHLS: return String(localized: "Remux HLS", comment: "Playback stats delivery")
        case PlaybackProtocolV3.PlanDelivery.transcodeHLS: return String(localized: "Transcode HLS", comment: "Playback stats delivery")
        // A plan with any other delivery is refused before it loads.
        default: return nil
        }
    }

    private static func containerLabel(_ value: String?) -> String? {
        guard let value = normalized(value) else { return nil }
        switch value.lowercased() {
        case "matroska", "mkv": return "MKV"
        case "mpegts", "mpeg-ts", "ts": return "MPEG-TS"
        case "quicktime", "mov": return "MOV"
        case "mp4", "m4v": return value.uppercased()
        default: return value
        }
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}

/// A value copy of the engine state the playback stats need. Keeping it apart
/// from observation leaves load fencing and update cadence to the view model,
/// not this formatter.
struct VividPlaybackStatsSnapshot: Equatable {
    let route: VideoRoute
    let phase: PlaybackPhase
    let telemetry: LiveTelemetry?
    let readAheadAvailableSeconds: Double?
    let activeVideoDecoder: String?
    let activeAudioDecoder: String?
    let audioOutputFormat: String?
    let sourceVideoFormat: VideoFormat
    let outputVideoFormat: VideoFormat
    let outputDolbyProfileLabel: String?
    let sourceDVProfile: Int?
    let sourceVideoWidth: Int32
    let sourceVideoHeight: Int32
    let sourceVideoPixelAspectRatio: Double
    let sourceVideoFrameRate: Double?
    let sourceVideoBitrateBps: Int64
    let audioTracks: [TrackInfo]
    let activeAudioTrackIndex: Int?
    let subtitleTracks: [TrackInfo]
    let isSubtitleActive: Bool
    let activeSubtitleTrackIndex: Int?
    let isSecondarySubtitleActive: Bool

    @MainActor
    init(engine: VividEngine, telemetry: LiveTelemetry?) {
        route = engine.videoRoute
        phase = engine.playbackPhase
        self.telemetry = telemetry
        // Lucid exposes its contiguous demuxer buffer as read-ahead. Use
        // the delivered sample, including nil, rather than pre-willSet storage.
        readAheadAvailableSeconds = telemetry?.forwardBufferSeconds
        activeVideoDecoder = engine.activeVideoDecoder
        activeAudioDecoder = engine.activeAudioDecoder
        audioOutputFormat = engine.activeAudioOutputFormat
        sourceVideoFormat = engine.sourceVideoFormat
        // Report the configured rendering format, not an inferred HDMI display mode.
        outputDolbyProfileLabel = engine.activeDolbyProfileLabel
        outputVideoFormat = engine.activeVideoFormat
        sourceDVProfile = engine.sourceDVProfile
        sourceVideoWidth = engine.sourceVideoWidth
        sourceVideoHeight = engine.sourceVideoHeight
        sourceVideoPixelAspectRatio = engine.sourceVideoPixelAspectRatio
        sourceVideoFrameRate = engine.sourceVideoFrameRate
        sourceVideoBitrateBps = engine.sourceVideoBitrate
        audioTracks = engine.audioTracks
        activeAudioTrackIndex = engine.activeAudioTrackIndex
        subtitleTracks = engine.subtitleTracks
        isSubtitleActive = engine.isSubtitleActive
        activeSubtitleTrackIndex = engine.activeSubtitleTrackIndex
        isSecondarySubtitleActive = engine.isSecondarySubtitleActive
    }

    init(
        route: VideoRoute,
        phase: PlaybackPhase,
        telemetry: LiveTelemetry? = nil,
        readAheadAvailableSeconds: Double? = nil,
        activeVideoDecoder: String? = nil,
        activeAudioDecoder: String? = nil,
        audioOutputFormat: String? = nil,
        sourceVideoFormat: VideoFormat = .sdr,
        outputVideoFormat: VideoFormat = .sdr,
        outputDolbyProfileLabel: String? = nil,
        sourceDVProfile: Int? = nil,
        sourceVideoWidth: Int32 = 0,
        sourceVideoHeight: Int32 = 0,
        sourceVideoPixelAspectRatio: Double = 1,
        sourceVideoFrameRate: Double? = nil,
        sourceVideoBitrateBps: Int64 = 0,
        audioTracks: [TrackInfo] = [],
        activeAudioTrackIndex: Int? = nil,
        subtitleTracks: [TrackInfo] = [],
        isSubtitleActive: Bool = false,
        activeSubtitleTrackIndex: Int? = nil,
        isSecondarySubtitleActive: Bool = false
    ) {
        self.route = route
        self.phase = phase
        self.telemetry = telemetry
        self.readAheadAvailableSeconds = readAheadAvailableSeconds
        self.activeVideoDecoder = activeVideoDecoder
        self.audioOutputFormat = audioOutputFormat
        self.activeAudioDecoder = activeAudioDecoder
        self.sourceVideoFormat = sourceVideoFormat
        self.outputVideoFormat = outputVideoFormat
        self.outputDolbyProfileLabel = outputDolbyProfileLabel
        self.sourceDVProfile = sourceDVProfile
        self.sourceVideoWidth = sourceVideoWidth
        self.sourceVideoHeight = sourceVideoHeight
        self.sourceVideoPixelAspectRatio = sourceVideoPixelAspectRatio
        self.sourceVideoFrameRate = sourceVideoFrameRate
        self.sourceVideoBitrateBps = sourceVideoBitrateBps
        self.audioTracks = audioTracks
        self.activeAudioTrackIndex = activeAudioTrackIndex
        self.subtitleTracks = subtitleTracks
        self.isSubtitleActive = isSubtitleActive
        self.activeSubtitleTrackIndex = activeSubtitleTrackIndex
        self.isSecondarySubtitleActive = isSecondarySubtitleActive
    }
}

enum VividPlaybackStatsProjection {
    static func make(
        snapshot: VividPlaybackStatsSnapshot,
        source: VividPlaybackStatsSourceMetadata,
        sampledAt: Date = Date()
    ) -> PlaybackStats {
        let telemetry = snapshot.telemetry
        let activeAudio = snapshot.activeAudioTrackIndex.flatMap { activeID in
            snapshot.audioTracks.first { $0.id == activeID }
        }
        let activeSubtitle = snapshot.activeSubtitleTrackIndex.flatMap { activeID in
            snapshot.subtitleTracks.first { $0.id == activeID }
        }

        return PlaybackStats(
            sampledAt: sampledAt,
            route: routeLabel(snapshot.route),
            source: source.source,
            delivery: source.delivery,
            reason: source.conversionReason,
            container: source.container,
            video: videoStream(snapshot),
            audio: audioStream(track: activeAudio, decoder: snapshot.activeAudioDecoder, outputFormat: snapshot.audioOutputFormat),
            dynamicRange: dynamicRangeLabel(snapshot),
            subtitles: subtitleLabel(
                route: snapshot.route,
                active: snapshot.isSubtitleActive,
                track: activeSubtitle,
                secondaryActive: snapshot.isSecondarySubtitleActive,
                secondaryLabel: source.secondarySubtitleLabel
            ),
            playbackRate: source.playbackRate,
            playbackStatus: phaseLabel(snapshot.phase),
            bufferedAheadSeconds: telemetry?.forwardBufferSeconds,
            readAheadAvailableSeconds: snapshot.readAheadAvailableSeconds,
            displayCushionSeconds: telemetry?.displayCushionSeconds,
            readerWindowAheadBytes: telemetry?.readerWindowAheadBytes.map(Int64.init),
            observedFrameRate: telemetry?.observedFps,
            droppedVideoFrames: telemetry?.droppedFrameCount,
            accumulatedFrameDelaySeconds: telemetry?.accumulatedFrameDelaySeconds,
            avSyncGapMilliseconds: telemetry?.avSyncGapMs,
            instantReadBitrateBps: bitsPerSecond(telemetry?.instantBitrateMbps),
            averageReadBitrateBps: bitsPerSecond(telemetry?.averageBitrateMbps),
            audioBridgeBitrateBps: bitsPerSecond(telemetry?.audioBridgeBitrateMbps),
            networkThroughputBps: bitsPerSecond(telemetry?.networkThroughputMbps),
            bytesTransferred: telemetry?.networkTransferredBytes,
            cachedBytes: telemetry?.cachedBytes,
            demuxerBytesFetched: telemetry.map(\.demuxerBytesFetched),
            producerRestartCount: telemetry.map(\.producerRestartCount),
            residentMemoryBytes: telemetry.map { Int64($0.rssMb) * 1_000_000 }
        )
    }

    private static func videoStream(_ snapshot: VividPlaybackStatsSnapshot) -> PlaybackStats.MediaStream {
        let dimensions = dimensionLabel(
            width: snapshot.sourceVideoWidth,
            height: snapshot.sourceVideoHeight,
            pixelAspectRatio: snapshot.sourceVideoPixelAspectRatio
        )
        let frameRate = snapshot.sourceVideoFrameRate.flatMap { fps in
            fps.isFinite && fps > 0
                ? String(localized: "\(String(format: "%.3f", locale: .current, fps)) fps", comment: "Frames per second")
                : nil
        }
        let details = [dimensions, frameRate]
            .compactMap { $0 }
            .joined(separator: " · ")
        return PlaybackStats.MediaStream(
            codec: snapshot.activeVideoDecoder,
            detail: details.isEmpty ? nil : details,
            bitrateBps: snapshot.sourceVideoBitrateBps > 0
                ? Double(snapshot.sourceVideoBitrateBps)
                : nil
        )
    }

    private static func audioStream(track: TrackInfo?, decoder: String?, outputFormat: String?) -> PlaybackStats.MediaStream {
        guard let track else {
            let output = outputFormat.map(outputFormatLabel)
            return PlaybackStats.MediaStream(codec: decoder ?? output, detail: decoder == nil ? nil : output, bitrateBps: nil)
        }
        var details: [String] = []
        if !track.name.isEmpty { details.append(track.name) }
        if let language = normalized(track.language),
           !details.contains(where: { $0.caseInsensitiveCompare(language) == .orderedSame }) {
            details.append(language)
        }
        if track.isAtmos {
            details.append("Atmos")
        } else if let channels = channelLabel(track.channels) {
            details.append(channels)
        }
        if let decoder = normalized(decoder),
           !details.contains(where: { $0.caseInsensitiveCompare(decoder) == .orderedSame }) {
            details.append(decoder)
        }
        if let outputFormat = normalized(outputFormat), outputFormat != "Not reported" {
            let output = outputFormatLabel(outputFormat)
            details.append(String(localized: "Output: \(output)", comment: "Playback stats: the audio format sent to the output"))
        }
        return PlaybackStats.MediaStream(
            codec: track.codec,
            detail: details.joined(separator: " · "),
            bitrateBps: track.bitrate > 0 ? Double(track.bitrate) : nil
        )
    }

    private static func subtitleLabel(
        route: VideoRoute,
        active: Bool,
        track: TrackInfo?,
        secondaryActive: Bool,
        secondaryLabel: String?
    ) -> String? {
        guard route != .none else { return nil }
        guard active else {
            return secondaryActive
                ? String(localized: "Secondary only", comment: "Playback stats: only the secondary subtitle is showing")
                : String(localized: "Off")
        }

        var primaryParts: [String] = []
        if let track {
            if !track.name.isEmpty { primaryParts.append(track.name) }
            if let language = normalized(track.language),
               !primaryParts.contains(where: { $0.caseInsensitiveCompare(language) == .orderedSame }) {
                primaryParts.append(language)
            }
            if !track.codec.isEmpty { primaryParts.append(track.codec.uppercased()) }
            if track.isForced, !containsToken("forced", in: primaryParts) {
                primaryParts.append(String(localized: "Forced", comment: "Track attribute pill: forced subtitles"))
            }
            if track.isHearingImpaired, !containsToken("sdh", in: primaryParts) {
                primaryParts.append("SDH")
            }
        }
        let label = primaryParts.isEmpty ? String(localized: "On") : primaryParts.joined(separator: " · ")
        if secondaryActive {
            let secondary = normalized(secondaryLabel)
                ?? String(localized: "secondary", comment: "Playback stats: an unnamed secondary subtitle")
            return String(localized: "\(label) + \(secondary)", comment: "Playback stats: primary and secondary subtitles")
        }
        return label
    }

    private static func dimensionLabel(width: Int32, height: Int32, pixelAspectRatio: Double) -> String? {
        guard width > 0, height > 0 else { return nil }
        let coded = "\(width)×\(height)"
        guard pixelAspectRatio.isFinite,
              pixelAspectRatio > 0,
              abs(pixelAspectRatio - 1) > 0.001 else { return coded }
        let displayWidth = Int((Double(width) * pixelAspectRatio).rounded())
        return String(localized: "\(coded) (\(String(displayWidth))×\(String(Int(height))) display)", comment: "Playback stats: coded size and the anamorphic display size")
    }

    private static func dynamicRangeLabel(
        _ snapshot: VividPlaybackStatsSnapshot
    ) -> String? {
        guard snapshot.sourceVideoWidth > 0, snapshot.sourceVideoHeight > 0 else { return nil }
        if snapshot.outputVideoFormat == .dolbyVision, let label = snapshot.outputDolbyProfileLabel {
            return label
        }
        return videoFormatLabel(snapshot.outputVideoFormat, dvProfile: nil)
    }

    private static func videoFormatLabel(_ format: VideoFormat, dvProfile: Int?) -> String {
        switch format {
        case .sdr: return "SDR"
        case .hdr10: return "HDR10"
        case .hdr10Plus: return "HDR10+"
        case .dolbyVision:
            return dvProfile.map { String(localized: "Dolby Vision Profile \($0)") } ?? "Dolby Vision"
        case .hlg: return "HLG"
        }
    }

    private static func routeLabel(_ route: VideoRoute) -> String? {
        switch route {
        case .none: return nil
        case .remoteBypass: return String(localized: "\(VividPlaybackEngineIdentity.name) remote HLS", comment: "Playback stats route; the name is the playback engine")
        case .loopback: return String(localized: "\(VividPlaybackEngineIdentity.name) loopback HLS", comment: "Playback stats route; the name is the playback engine")
        case .sampleBuffer: return String(localized: "\(VividPlaybackEngineIdentity.name) sample-buffer video", comment: "Playback stats route; the name is the playback engine")
        case .audio: return String(localized: "\(VividPlaybackEngineIdentity.name) audio", comment: "Playback stats route; the name is the playback engine")
        }
    }

    private static func phaseLabel(_ phase: PlaybackPhase) -> String? {
        switch phase {
        case .idle: return nil
        case .loading: return String(localized: "Loading", comment: "Playback status")
        case .playing: return String(localized: "Playing", comment: "Playback status")
        case .paused: return String(localized: "Paused", comment: "Playback status")
        case .seeking: return String(localized: "Seeking", comment: "Playback status")
        case .rebuffering: return String(localized: "Rebuffering", comment: "Playback status")
        case .stalled(let reconnecting):
            return reconnecting
                ? String(localized: "Reconnecting", comment: "Playback status")
                : String(localized: "Stalled", comment: "Playback status")
        case .ended: return String(localized: "Ended", comment: "Playback status")
        case .error: return String(localized: "Error", comment: "Playback status")
        }
    }

    private static func channelLabel(_ channels: Int) -> String? {
        switch channels {
        case 1: return String(localized: "Mono", comment: "Audio channel layout")
        case 2: return String(localized: "Stereo", comment: "Audio channel layout")
        case 6: return "5.1"
        case 8: return "7.1"
        case let count where count > 0: return String(localized: "\(count) channels", comment: "Audio channel count")
        default: return nil
        }
    }

    /// The engine's audio output format, with its two English placeholders
    /// translated. The engine keeps them English: this projection matches
    /// "Not reported" to leave it out of the audio detail.
    private static func outputFormatLabel(_ format: String) -> String {
        switch format {
        case "Not reported": return String(localized: "Not reported")
        case "Compressed audio": return String(localized: "Compressed audio", comment: "Audio output format: a compressed bitstream")
        default: return format
        }
    }

    private static func bitsPerSecond(_ megabitsPerSecond: Double?) -> Double? {
        guard let value = megabitsPerSecond, value.isFinite, value >= 0 else { return nil }
        return value * 1_000_000
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private static func containsToken(_ token: String, in values: [String]) -> Bool {
        values.contains { value in
            value.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Limits how often the stats are formatted (at most every 0.9 seconds).
/// Recovery and timeline buffer values are updated before this gate, and
/// state and track changes can force a refresh.
struct VividPlaybackStatsCadence {
    private var lastRefreshUptime: TimeInterval?

    mutating func shouldRefresh(at uptime: TimeInterval, force: Bool = false) -> Bool {
        if !force, remainingDelay(at: uptime) > 0 { return false }
        lastRefreshUptime = uptime
        return true
    }

    func remainingDelay(at uptime: TimeInterval) -> TimeInterval {
        guard let lastRefreshUptime, uptime >= lastRefreshUptime else { return 0 }
        return max(0, 0.9 - (uptime - lastRefreshUptime))
    }

    mutating func reset() { lastRefreshUptime = nil }
}
