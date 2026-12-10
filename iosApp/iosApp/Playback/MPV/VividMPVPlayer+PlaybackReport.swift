// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Latest playback report

extension VividMPVPlayer {
    /// Reads two cumulative frame counters once a second, and bitrate and
    /// display rate every 10 seconds, off the render path, for the
    /// latest-playback report. Properties the output doesn't support come
    /// back as nil and are reported as not measured.
    func startSessionSampler(token: UInt64) {
        sessionSampler?.cancel()
        guard PlaybackSessionRecorder.isEnabled else { return }
        sessionSampler = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self, generation == token, let core = self.core else { return }
                let slow = tick % 10 == 0
                tick &+= 1
                async let decoder = Self.readNumber(core, "decoder-frame-drop-count")
                async let delayed = Self.readNumber(core, "vo-delayed-frame-count")
                async let bitrate: Double? = slow ? await Self.readNumber(core, "video-bitrate") : nil
                async let displayFps: Double? = slow ? await Self.readNumber(core, "display-fps") : nil
                let values = await (decoder: decoder, delayed: delayed, bitrate: bitrate, displayFps: displayFps)
                guard !Task.isCancelled, generation == token else { return }
                if let bitrate = values.bitrate, bitrate > 0 {
                    PlaybackSessionRecorder.shared.updateMedia { $0.videoBitrateKbps = Int(bitrate / 1000) }
                }
                let inputRate = (cacheSnapshot["raw-input-rate"] as? NSNumber)?.doubleValue
                PlaybackSessionRecorder.shared.sample(
                    dropped: diagnostics.liveTelemetry?.droppedFrameCount,
                    decoderDropped: values.decoder.map(Int.init),
                    delayed: values.delayed.map(Int.init),
                    networkKbps: inputRate.flatMap { $0 > 0 && $0.isFinite ? Int($0 * 8 / 1000) : nil },
                    displayFps: values.displayFps,
                    position: currentTime)
            }
        }
    }

    /// A finite, non-negative number, or nil.
    private static func readNumber(_ core: VividMPVCore, _ name: String) async -> Double? {
        await withCheckedContinuation { continuation in
            core.getPropertyAsync(name) { result in
                let value = (try? result.get()).flatMap { $0 }.flatMap(Double.init)
                continuation.resume(returning: value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
            }
        }
    }

    func recordSourceVideo() {
        let codec = (videoTrack["codec"] as? String).flatMap(Self.formatToken)
        let (width, height) = (Int(sourceVideoWidth), Int(sourceVideoHeight))
        let range = Self.dynamicRangeToken(sourceVideoFormat)
        let profile = sourceDVProfile
        let selectedAudio = rawTracks.first { $0["type"] as? String == "audio" && $0["selected"] as? Bool == true }
        let audioChannels = (selectedAudio?["demux-channel-count"] as? Int64).map(Int.init)
        PlaybackSessionRecorder.shared.updateMedia {
            if let codec { $0.videoCodec = codec }
            if width > 0, height > 0 {
                $0.width = width
                $0.height = height
            }
            $0.sourceDynamicRange = range
            $0.dolbyVisionProfile = profile
            if let audioChannels, audioChannels > 0 { $0.audioSourceChannels = audioChannels }
        }
    }

    static func dynamicRangeToken(_ format: VideoFormat) -> String {
        switch format {
        case .dolbyVision: "dolby_vision"
        case .hdr10: "hdr10"
        case .hdr10Plus: "hdr10_plus"
        case .hlg: "hlg"
        case .sdr: "sdr"
        }
    }

    /// Codec and format names from mpv are short identifiers. Anything else,
    /// including dotted values that could be an address or hostname, is
    /// dropped so free text can never reach a report.
    nonisolated static func formatToken(_ value: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 24, trimmed.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return trimmed.lowercased()
    }
}
#endif
