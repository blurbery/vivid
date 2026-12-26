#if os(iOS) || os(tvOS)
import Foundation

/// The latest playback session, for Settings → Diagnostics → Send Latest
/// Playback. Built only from fixed tokens and numbers: no titles, item IDs,
/// server addresses, URLs or account details.
///
/// A value that couldn't be measured is left out and its name is listed in
/// `notMeasured`, so a missing counter never reads as zero.
struct PlaybackSessionReport: Codable, Equatable {
    static let format = 1

    var format = PlaybackSessionReport.format
    var startedAt: Date
    var updatedAt: Date
    var app: AppHealthAppInfo
    var setup: Setup
    var media: Media
    var totals: Totals
    /// One entry per minute of playback with the app's memory use, plus
    /// anything that went wrong in it. Records saved before memory was
    /// recorded list only the minutes that had a problem.
    var timeline: [Minute]
    var notMeasured: [String]
    /// The tester's own "What happened?" text, added only to the copy being
    /// sent. The saved record never carries it.
    var note: String?

    struct Setup: Codable, Equatable {
        /// hdmi, airplay, bluetooth, speaker, headphones, usb, car or other.
        var audioOutput: String?
        /// Channels the current output accepts.
        var outputChannelsAvailable: Int?
        var multichannelSupported: Bool?
        /// HDR formats the display reports: hdr10, dolby_vision, hlg.
        var displayHDR: [String]?
        var hdrPlaybackEligible: Bool?
        /// Whether the user has Match Content turned on in Vivid.
        var matchContentEnabled: Bool?
        /// tvOS: whether the system's Match Dynamic Range / Frame Rate is on.
        var systemMatchingEnabled: Bool?
        var displayRefreshHz: Double?
        /// The audio route's reported output latency. AirPlay speakers
        /// report about 2 s; Apple's audio clocks already allow for it.
        var outputLatencyMs: Int?
        /// Apple's reported rendering mode: not_applicable, mono_stereo,
        /// surround, spatial_audio, dolby_audio or dolby_atmos. A read-only
        /// result; not_applicable has been seen while Atmos was audible.
        var renderingMode: String?
        /// Channels the active output port negotiated.
        var routeOutputChannels: Int?
        /// iPhone and iPad: Vivid has an external-display scene (AirPlay
        /// video or a cable), where these frame counts are the phone's own.
        /// Plain screen mirroring without that scene isn't detected.
        var externalScreen: Bool?
        var serverType: String?
        var playMethod: String?
        /// Whether Vivid opened the player with video turned off. False with
        /// no picture size means video was asked for but no picture was
        /// recorded.
        var audioOnly: Bool?
        /// What this title followed in the same player: automatic when Vivid
        /// moved on by itself (Next Up's count, a queue), viewer when the
        /// viewer asked for it (Play Now). Nil for a player's first title
        /// and a reload of the same one.
        var followedPrevious: String?
        /// Silo only: the direct connection's record when this was saved
        /// (the switch, why it was or wasn't used, the engine's state and
        /// counters, and whether this playback asked for and kept the direct
        /// path). Tokens, numbers and scrubbed text only. Nil for Emby and
        /// Jellyfin, in a build without the engine, and on a device that
        /// has never touched the direct path.
        var directConnection: [String: DiagnosticsJSONValue]?
    }

    struct Media: Codable, Equatable {
        var videoCodec: String?
        var width: Int?
        var height: Int?
        /// sdr, hdr10, hlg or dolby_vision as decoded.
        var sourceDynamicRange: String?
        /// What was sent to the display after any tone mapping.
        var outputDynamicRange: String?
        var dolbyVisionProfile: Int?
        var contentFps: Double?
        var hardwareDecoding: String?
        var videoBitrateKbps: Int?
        var audioCodec: String?
        var audioSourceChannels: Int?
        /// The format mpv sent to the audio output, for example a passthrough
        /// format (spdif-eac3) or PCM (floatp).
        var audioOutputFormat: String?
        var audioOutputChannels: Int?
        var audioPassthrough: Bool?
    }

    struct Totals: Codable, Equatable {
        var playedSeconds: Double = 0
        var warmupSeconds: Double = 0
        /// Frames the video output dropped outside warm-up.
        var droppedFrames: Int?
        /// Frames the decoder dropped because it fell behind.
        var decoderDroppedFrames: Int?
        /// Frames shown later than their due time.
        var delayedFrames: Int?
        /// Frames the video output dropped during start, seek, resume and
        /// display switches, which are normal and not counted above. Late
        /// and decoder drops during warm-up aren't kept.
        var warmupDroppedFrames: Int?
        var maxAvSyncMs: Double?
        /// Seconds with audio/video drift over 100 ms outside warm-up.
        var avSyncOver100msSeconds: Double = 0
        var rebuffers = 0
        var rebufferSeconds: Double = 0
        /// The playhead stopping for 2 s or more in steady playback without
        /// buffering, such as a stalled audio clock.
        var stalls = 0
        var stallSeconds: Double = 0
        /// Seconds from opening to the first frame on screen, and to the
        /// playhead first moving. The gap is the audio output starting; on
        /// AirPlay, the speakers engaging.
        var firstFrameSeconds: Double?
        var playbackStartSeconds: Double?
        var seeks = 0
        var displaySwitches = 0
        /// Same-video reloads, for example to recover audio or after a
        /// sign-in refresh.
        var reloads = 0
        var audioOutputChanges = 0
        /// Fault token → count, for example decode_error or audio_system_restart.
        var audioFaults: [String: Int] = [:]
        var lowestNetworkKbps: Int?
        var endReason: String?
        /// Seconds paused after playback started. Optional so records saved
        /// before these fields existed still load.
        var pausedSeconds: Double?
        /// Seconds waiting for the player to load after opening, seeking or
        /// resuming. That isn't a rebuffer, but a long wait is how playback
        /// stuck after a seek shows.
        var waitSeconds: Double?
        /// The longest single wait of that kind.
        var longestWaitSeconds: Double?
        /// iPhone and iPad only: how many times the player controls appeared,
        /// and the shortest time they stayed. Optional so older records load.
        var controlsShown: Int?
        var shortestControlsVisibleMs: Int?
        /// The controls going away within `earlyControlsHideSeconds` of
        /// appearing, as "shown_by>hidden_by" → count, for example
        /// "video_tap>background_tap".
        var controlsHiddenEarly: [String: Int]?
        /// The latest of those, oldest first, with how long the controls
        /// stayed, for example "video_tap>background_tap 120 ms".
        var recentEarlyControlsHides: [String]?
        /// Audio session interruptions (a call, Siri, an alarm) that began
        /// and ended during the session, and how many of the endings came
        /// with the system's suggestion to resume. Vivid never resumes by
        /// itself. These and the fields below are optional so older records
        /// load; a record from a build that has them starts them at zero.
        var interruptionsBegan: Int?
        var interruptionsEnded: Int?
        var interruptionsEndedShouldResume: Int?
        /// iPhone and iPad only: the system's reason for each interruption
        /// that began → count. Tokens: default, app_was_suspended,
        /// built_in_mic_muted, scene_was_backgrounded, route_disconnected,
        /// device_unauthenticated, other or not_reported.
        var interruptionReasons: [String: Int]?
        /// The latest of them, oldest first, with whole seconds since the
        /// session opened, for example "began:default at 1325 s" and
        /// "ended:should_resume at 1410 s".
        var recentInterruptions: [String]?
        /// Audio route changes by the system's reason → count. Vivid's own
        /// category changes are left out. `audioOutputChanges` above counts
        /// only a new device, a lost device and an override.
        var routeChanges: [String: Int]?
        /// The latest of them, oldest first, as "reason:old>new" with the
        /// output port types before and after, for example
        /// "old_device_unavailable:headphones>speaker at 1325 s". Port types
        /// use the `audioOutput` tokens, or none; never a port's name. The
        /// output after is read just after the change, so two changes close
        /// together can show the same one, and a change right before
        /// playback stopped can be missing here while `routeChanges` has it.
        var recentRouteChanges: [String]?
        /// Times the playback controller began holding the player, by why →
        /// count: interruption or output_lost when Vivid meant to be playing
        /// (the play intent or Picture in Picture's Play), and
        /// interruption_while_paused when an interruption began without
        /// either. Headphones lost without either, outside an interruption,
        /// hold nothing, and lost during an interruption they keep the hold
        /// already open, under its own name, until Play. A restart of the
        /// system's media services holds an open player as
        /// media_services_reset, or media_services_reset_while_paused when
        /// nothing was playing. A hold that began before this record did
        /// isn't in it.
        var localHolds: [String: Int]?
        /// What ended each hold → count: play, window_play (the Picture in
        /// Picture window), interruption_ended or session_end. A hold
        /// still open when the record was saved isn't here yet.
        var localHoldEnds: [String: Int]?
        /// Seconds spent in holds that have ended.
        var localHeldSeconds: Double?
        /// The latest ended holds, oldest first, as "why>ended_by" with how
        /// long it lasted and when it began, for example
        /// "interruption>play 42 s at 1325 s".
        var recentLocalHolds: [String]?
        /// Times the system's media services restarted while a player was
        /// open. Each one holds the player (`localHolds` counts it as
        /// media_services_reset, or media_services_reset_while_paused) and
        /// kills its engine. This and the two fields below are left out of
        /// a record that saw no reset.
        var mediaServicesResets: Int?
        /// Counts of started, rebuilt, failed, cancelled, deferred and
        /// not_needed. A Silo reanchor records reanchor_requested when
        /// requested and reanchored only on commit in the same record.
        /// A rebuild whose load the engine failed
        /// ends the record first, so it shows as started with a failed
        /// `endReason` and no outcome here.
        var mediaServicesRebuilds: [String: Int]?
        /// The latest of those steps, oldest first, with whole seconds since
        /// the session opened, for example "rebuilt at 1326 s".
        var recentMediaServicesRebuilds: [String]?
        /// The longest single stall, from when the playhead stopped to the
        /// last position sample that still found it there.
        var longestStallSeconds: Double?
        /// What each stall followed → count. The key is worked out when the
        /// stall is noticed, at least 2 seconds after the playhead stopped,
        /// at the next position reading. It starts with the audio path at that moment
        /// (passthrough, pcm or audio_unknown), then any of after_hold,
        /// after_interruption and after_route_change that happened from 15
        /// seconds before the playhead stopped up to that moment, for
        /// example "passthrough,after_interruption".
        var stallContexts: [String: Int]?
        /// The latest stalls, oldest first, with that key, the stall's
        /// length and when the playhead stopped, for example
        /// "passthrough,after_interruption 12 s at 1325 s".
        var recentStalls: [String]?
        /// The first steps of the audio output, oldest first, in tenths of a
        /// second since the session opened, for example
        /// "previous_player_closed at 0.3 s" and "player_playing at 1.4 s".
        /// Steps: the replaced player closing, the passthrough player's own
        /// state (player_paused, player_playing or player_waiting with its
        /// reason), and a passthrough start that needed its recovery seek or
        /// never started.
        var audioStart: [String]?
    }

    struct Minute: Codable, Equatable {
        /// Minutes since playback started.
        var minute: Int
        var droppedFrames = 0
        var decoderDroppedFrames = 0
        var delayedFrames = 0
        var maxAvSyncMs: Double?
        var rebufferSeconds: Double = 0
        var stallSeconds: Double = 0
        var faults: [String: Int] = [:]
        /// The app's highest memory use in this minute, in MB, as the system
        /// counts it against the app's limit. Past the 240-minute cap the last
        /// entry keeps the highest reading of all the time after it. Optional
        /// so older records load.
        var memoryMB: Int?

        /// Nothing went wrong in this minute. Memory use isn't a problem.
        var isQuiet: Bool {
            droppedFrames == 0 && decoderDroppedFrames == 0 && delayedFrames == 0
                && (maxAvSyncMs ?? 0) <= 100 && rebufferSeconds == 0 && stallSeconds == 0 && faults.isEmpty
        }
    }
}

extension PlaybackSessionReport {
    /// A wait to load this long gets a mention in the headline.
    static let longWaitSeconds: Double = 10

    /// A short headline for the Diagnostics list and the email subject.
    var headline: String {
        var parts: [String] = []
        if let output = setup.audioOutput { parts.append(output.uppercased() == "HDMI" ? "HDMI" : output.capitalized) }
        if let height = media.height { parts.append(height >= 2000 ? "4K" : "\(height)p") }
        if let range = media.sourceDynamicRange, range != "sdr" { parts.append(Self.dynamicRangeLabel(range)) }
        if let dropped = totals.droppedFrames, dropped > 0 { parts.append(String(localized: "\(dropped) dropped frames")) }
        if totals.rebuffers > 0 { parts.append(String(localized: "\(totals.rebuffers) rebuffers")) }
        if totals.stalls > 0 { parts.append(String(localized: "\(totals.stalls) stalls")) }
        if let wait = totals.longestWaitSeconds, wait >= Self.longWaitSeconds {
            let seconds = Int(wait)
            parts.append(String(localized: "waited \(seconds) s to load"))
        }
        let faults = totals.audioFaults.values.reduce(0, +)
        if faults > 0 { parts.append(String(localized: "\(faults) audio faults")) }
        let earlyHides = totals.controlsHiddenEarly?.values.reduce(0, +) ?? 0
        if earlyHides > 0 { parts.append(String(localized: "controls hid early \(earlyHides)×")) }
        return parts.joined(separator: " · ")
    }

    /// Whether the display refresh is a whole multiple of the video's frame
    /// rate. If not, frames are shown for uneven times, which looks like
    /// judder even with nothing dropped. Nil when either rate is unknown.
    var frameRateMatched: Bool? {
        guard let fps = media.contentFps, fps > 1, let refresh = setup.displayRefreshHz, refresh > 1 else { return nil }
        let ratio = refresh / fps
        return abs(ratio - ratio.rounded()) < 0.01 && ratio.rounded() >= 1
    }

    /// Plain-language rows for the preview. Values that weren't measured
    /// say so rather than showing zero.
    var summaryRows: [(label: String, value: String)] {
        let missing = String(localized: "Not measured")
        let none = String(localized: "None", comment: "Playback report value: nothing of this kind happened")
        func count(_ value: Int?) -> String { value.map { "\($0)" } ?? missing }
        /// Seconds as the record holds them, e.g. "1.25", with the locale's
        /// decimal separator.
        func seconds(_ value: Double) -> String {
            "\(value)".replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        }
        var rows: [(String, String)] = []
        var output = setup.audioOutput.map { $0 == "hdmi" ? "HDMI" : $0 == "airplay" ? "AirPlay" : $0.capitalized } ?? missing
        if let channels = setup.routeOutputChannels ?? setup.outputChannelsAvailable {
            output += " · " + String(localized: "\(channels) channels")
        }
        if let latency = setup.outputLatencyMs {
            let latencySeconds = String(format: "%.2g", locale: .current, Double(latency) / 1000)
            output += " · " + String(localized: "\(latencySeconds) s latency")
        }
        rows.append((String(localized: "Audio output"), output))
        if let mode = setup.renderingMode { rows.append((String(localized: "Apple rendering"), Self.renderingModeLabel(mode))) }
        if setup.externalScreen == true { rows.append((String(localized: "External screen"), String(localized: "Yes"))) }
        let hdr = setup.displayHDR.map { $0.isEmpty ? String(localized: "SDR only") : $0.map(Self.dynamicRangeLabel).joined(separator: ", ") } ?? missing
        rows.append((String(localized: "Display HDR"), hdr))
        if let refresh = setup.displayRefreshHz { rows.append((String(localized: "Display refresh"), String(format: "%.5g Hz", locale: .current, refresh))) }
        if let matched = frameRateMatched, let fps = media.contentFps, let refresh = setup.displayRefreshHz {
            let fpsText = String(format: "%.5g", locale: .current, fps)
            let refreshText = String(format: "%.5g", locale: .current, refresh)
            let value = matched
                ? String(localized: "Yes (\(fpsText) fps on \(refreshText) Hz)")
                : String(localized: "No (\(fpsText) fps on \(refreshText) Hz)")
            rows.append((String(localized: "Frame rate matched"), value))
        }
        if let matching = setup.systemMatchingEnabled {
            rows.append((String(localized: "Match content (Apple TV)"), matching ? String(localized: "On") : String(localized: "Off")))
        }
        var video = [media.videoCodec?.uppercased(), media.height.map { "\($0)p" },
                     media.sourceDynamicRange.map(Self.dynamicRangeLabel),
                     media.contentFps.map { String(format: "%.5g fps", locale: .current, $0) }].compactMap { $0 }.joined(separator: " · ")
        if let out = media.outputDynamicRange, out != media.sourceDynamicRange {
            let shown = Self.dynamicRangeLabel(out)
            video += " " + String(localized: "→ shown as \(shown)")
        }
        rows.append((String(localized: "Video"), video.isEmpty ? missing : video))
        var audio = [media.audioCodec?.uppercased(), media.audioSourceChannels.map { String(localized: "\($0) ch") }]
            .compactMap { $0 }.joined(separator: " · ")
        if let passthrough = media.audioPassthrough {
            audio += " · " + (passthrough ? String(localized: "passthrough") : String(localized: "decoded"))
        }
        rows.append((String(localized: "Audio"), audio.isEmpty ? missing : audio))
        if let method = setup.playMethod { rows.append((String(localized: "Play method"), method)) }
        rows.append((String(localized: "Played"), Duration.seconds(totals.playedSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))))
        rows.append((String(localized: "Ended"), Self.endReasonLabel(totals.endReason)))
        if let memory = memorySummary { rows.append((String(localized: "Memory"), memory)) }
        rows.append((String(localized: "Dropped frames"), count(totals.droppedFrames)))
        rows.append((String(localized: "Decoder dropped frames"), count(totals.decoderDroppedFrames)))
        rows.append((String(localized: "Late frames"), count(totals.delayedFrames)))
        rows.append((String(localized: "Worst A/V sync"), totals.maxAvSyncMs.map { "\(Int($0)) ms" } ?? missing))
        let rebufferSeconds = Int(totals.rebufferSeconds)
        rows.append((String(localized: "Rebuffering"),
                     totals.rebuffers == 0 ? none : String(localized: "\(totals.rebuffers) times, \(rebufferSeconds) s")))
        let stallSeconds = Int(totals.stallSeconds)
        rows.append((String(localized: "Stalls"),
                     totals.stalls == 0 ? none : String(localized: "\(totals.stalls) times, \(stallSeconds) s")))
        if let wait = totals.waitSeconds {
            let waited = Int(wait)
            let value = totals.longestWaitSeconds.map { String(localized: "\(waited) s, longest \(Int($0)) s") } ?? "\(waited) s"
            rows.append((String(localized: "Waiting to load"), wait < 1 ? none : value))
        }
        if let paused = totals.pausedSeconds {
            rows.append((String(localized: "Paused"), paused < 1 ? none : Duration.seconds(paused).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))))
        }
        let startup = [totals.firstFrameSeconds.map { String(localized: "first frame \(seconds($0)) s") },
                       totals.playbackStartSeconds.map { String(localized: "playing \(seconds($0)) s") }]
            .compactMap { $0 }.joined(separator: ", ")
        rows.append((String(localized: "Startup"), startup.isEmpty ? missing : startup))
        let faults = totals.audioFaults.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }
        rows.append((String(localized: "Audio faults"), faults.isEmpty ? none : faults.joined(separator: ", ")))
        if let shown = totals.controlsShown {
            let value = totals.shortestControlsVisibleMs.map { String(localized: "Shown \(shown) times, shortest \($0) ms") }
                ?? String(localized: "Shown \(shown) times")
            rows.append((String(localized: "Player controls"), value))
            let early = totals.recentEarlyControlsHides ?? []
            rows.append((String(localized: "Controls hid early"), early.isEmpty ? none : early.joined(separator: ", ")))
        }
        if !notMeasured.isEmpty { rows.append((String(localized: "Not measured"), notMeasured.joined(separator: ", "))) }
        return rows
    }

    /// The first and highest memory readings, for example "640 MB in minute 0,
    /// highest 1,690 MB in minute 9". Nil for records without readings.
    var memorySummary: String? {
        let readings = timeline.compactMap { minute in minute.memoryMB.map { (minute: minute.minute, mb: $0) } }
        guard let first = readings.first, let highest = readings.max(by: { $0.mb < $1.mb }) else { return nil }
        guard highest.mb > first.mb else { return String(localized: "\(first.mb) MB in minute \(first.minute)") }
        return String(localized: "\(first.mb) MB in minute \(first.minute), highest \(highest.mb) MB in minute \(highest.minute)")
    }

    /// "failed_<kind>" comes from the player's error kind, for example
    /// failed_sourceRefused becomes "Failed (source refused)".
    static func endReasonLabel(_ reason: String?) -> String {
        switch reason {
        case nil: return String(localized: "Still playing or closed unexpectedly")
        case "ended": return String(localized: "Finished")
        case "stopped": return String(localized: "Stopped")
        case "replaced": return String(localized: "Another video started")
        case let reason?:
            guard reason.hasPrefix("failed_") else { return reason }
            let words = reason.dropFirst("failed_".count).reduce(into: "") { text, character in
                if character.isUppercase { text += " " }
                text += character == "_" ? " " : String(character).lowercased()
            }
            return String(localized: "Failed (\(words))")
        }
    }

    static func renderingModeLabel(_ token: String) -> String {
        switch token {
        case "mono_stereo": return String(localized: "Stereo")
        case "surround": return String(localized: "Surround")
        case "spatial_audio": return String(localized: "Spatial Audio")
        case "dolby_audio": return "Dolby Audio"
        case "dolby_atmos": return "Dolby Atmos"
        default: return String(localized: "Not reported")
        }
    }

    static func dynamicRangeLabel(_ token: String) -> String {
        switch token {
        case "dolby_vision": return "Dolby Vision"
        case "hdr10": return "HDR10"
        case "hdr10_plus": return "HDR10+"
        case "hlg": return "HLG"
        default: return "SDR"
        }
    }
}
#endif
