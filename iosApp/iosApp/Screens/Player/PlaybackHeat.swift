import Foundation

/// The device's heat and power state, as playback reads it.
struct PlaybackHeatReading: Equatable, Sendable {
    var thermalState: ProcessInfo.ThermalState = .nominal
    var isLowPowerModeEnabled = false

    /// The device as it is now. Both are cheap reads of process state.
    static var current: PlaybackHeatReading {
        let process = ProcessInfo.processInfo
        return PlaybackHeatReading(
            thermalState: process.thermalState,
            isLowPowerModeEnabled: process.isLowPowerModeEnabled
        )
    }

    /// `.serious` or `.critical`: the system is already slowing the device
    /// down to cool it.
    var isHot: Bool { thermalState == .serious || thermalState == .critical }

    /// Why work the picture doesn't depend on should wait, or nil. A fixed
    /// token for logs.
    var backgroundWorkHold: String? {
        if isHot { return "thermal" }
        if isLowPowerModeEnabled { return "lowPower" }
        return nil
    }

    var thermalToken: String {
        switch thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

/// What playback does about a hot device.
///
/// It is deliberately narrow. Only `.serious` or worse counts, and the only
/// change to the picture is asking the server for a 1080p transcode of a
/// larger one that is being decoded on the processor, once per item. A
/// picture VideoToolbox decodes is left alone, and Low Power Mode never
/// changes the picture: it only holds background work (the scrub stills).
///
/// Which codecs a device decodes in software at all is `AppleDecodeCapabilities`'
/// business, settled before the stream is chosen. This only reads what the
/// engine says it is doing now.
enum PlaybackHeatPolicy {
    /// A picture larger than this, decoded in software on a hot device, is
    /// swapped for a transcode.
    static let softwareDecodeMaxWidth = 1_920
    static let softwareDecodeMaxHeight = 1_080
    /// A transcode this close to the end isn't worth the reload.
    static let minimumRemainingSeconds: Double = 120

    /// The quality asked for: the 1080p mode, which the server transcodes
    /// the larger picture down to.
    static let transcodeQualityId = PlaybackFallbackMode.fullHD.rawValue

    struct Playback: Equatable {
        /// The engine's name for the decoder in use. Nil until it says.
        var videoDecoder: String?
        var videoWidth: Int
        var videoHeight: Int
        /// The item can be reloaded at another quality right now: it's a
        /// stream with a lower quality to go to, settled and not mid-change.
        var canChangeQuality: Bool
        var remainingSeconds: Double?
        /// This item was already asked for a transcode because of heat.
        var alreadyAsked: Bool
    }

    enum Action: Equatable {
        case none
        case requestTranscode
    }

    /// Anything other than VideoToolbox is decoding on the processor. Nil
    /// until the engine names its decoder.
    static func decodesInSoftware(videoDecoder: String?) -> Bool? {
        videoDecoder.map { !$0.lowercased().contains("videotoolbox") }
    }

    static func action(reading: PlaybackHeatReading, playback: Playback) -> Action {
        guard reading.isHot, !playback.alreadyAsked, playback.canChangeQuality,
              decodesInSoftware(videoDecoder: playback.videoDecoder) == true else { return .none }
        guard playback.videoWidth > softwareDecodeMaxWidth || playback.videoHeight > softwareDecodeMaxHeight else {
            return .none
        }
        if let remaining = playback.remainingSeconds, remaining < minimumRemainingSeconds { return .none }
        return .requestTranscode
    }
}
