#if os(iOS) || os(tvOS)
import AVFoundation
import Foundation
import UIKit

/// Keeps the latest playback session for Settings → Diagnostics → Send
/// Latest Playback. Each new play replaces the previous session.
///
/// Recording never adds work to the player's render path: inputs are values
/// the player already receives, plus a once-a-second read of two counters
/// and of the app's memory footprint (one cheap `task_info` call). Apart from
/// that memory read, the main thread only updates counts. Apple's audio-route and HDR
/// queries, JSON encoding and file writes all run on a background queue.
/// The session lives in memory and is written to one small file when
/// playback stops, when the app goes to the background and once a minute.
@MainActor
final class PlaybackSessionRecorder {
    static let shared = PlaybackSessionRecorder()

    /// Raised when the saved session changes, so Diagnostics can refresh.
    static let didChange = Notification.Name("vivid.playbackSession.didChange")

    private var accumulator: PlaybackSessionAccumulator?
    private var report: PlaybackSessionReport?
    private var lastSave: TimeInterval = 0
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var renderingModeObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var inForeground = true
    private var pictureInPicture = false
    /// Changes with each session, so a late background read can't land on
    /// the next video's record.
    private(set) var sessionID = 0
    /// The record a reset's rebuild went on in, when its replacement began a
    /// new one: outcomes recorded against `from` go to `to`.
    private var rebuildContinuation: (from: Int, to: Int)?
    /// The rebuild outcomes recorded for the latest reset, by the record
    /// that saw it.
    private var rebuildOutcomes: (resetSessionID: Int, outcomes: [String])?
    /// What the player last said it output, and the range of the picture
    /// under any Dolby Vision. Kept so the reported output can be worked out
    /// again when the display's formats arrive after the video format.
    private var outputRange: (output: String, base: String)?
    /// Counts display reads, so one that finishes after a newer read can't
    /// put the older display facts back.
    private var displayReads = 0
    private static let saveInterval: TimeInterval = 60

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Launch with `-vividDisableSessionRecorder` to compare playback with
    /// and without recording. Normal launches always record.
    nonisolated static let isEnabled = !ProcessInfo.processInfo.arguments.contains("-vividDisableSessionRecorder")

    private init() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                let recorder = PlaybackSessionRecorder.shared
                recorder.inForeground = false
                recorder.updateVideoVisible()
                recorder.save()
            }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                PlaybackSessionRecorder.shared.inForeground = true
                PlaybackSessionRecorder.shared.updateVideoVisible()
            }
        }
    }

    /// Video counts while the app is on screen or in picture in picture.
    private func updateVideoVisible() {
        accumulator?.setVideoVisible(inForeground || pictureInPicture, at: now)
    }

    func setPictureInPicture(_ active: Bool) {
        pictureInPicture = active
        updateVideoVisible()
    }

    // MARK: Session lifecycle

    /// Starts a new session, replacing the previous one on disk.
    func begin(matchContentEnabled: Bool, audioOnly: Bool? = nil) {
        guard Self.isEnabled else { return }
        let started = Date()
        sessionID &+= 1
        outputRange = nil
        accumulator = PlaybackSessionAccumulator(startedAt: now)
        var setup = PlaybackSessionReport.Setup()
        setup.matchContentEnabled = matchContentEnabled
        setup.serverType = MediaServerProvider.active.rawValue
        setup.playMethod = nextPlayMethod
        setup.audioOnly = audioOnly
        setup.followedPrevious = nextFollowedPrevious
        nextFollowedPrevious = nil
        report = PlaybackSessionReport(
            startedAt: started, updatedAt: started, app: .current, setup: setup,
            media: .init(), totals: .init(), timeline: [], notMeasured: []
        )
        observeAudioRoute()
        updateVideoVisible()
        refreshEnvironment(display: true)
        save(force: true)
    }

    func end(reason: String) {
        guard accumulator != nil else { return }
        accumulator?.ended(reason: reason, at: now)
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let renderingModeObserver { NotificationCenter.default.removeObserver(renderingModeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        routeObserver = nil
        renderingModeObserver = nil
        save(force: true)
        accumulator = nil
    }

    // MARK: Inputs from the player

    func updateMedia(_ change: (inout PlaybackSessionReport.Media) -> Void) {
        guard report != nil else { return }
        change(&report!.media)
        accumulator?.setAudioPassthrough(report?.media.audioPassthrough)
    }

    /// The dynamic range the player output. `output` is the player's own
    /// label, which is Dolby Vision for every Dolby Vision source; `base` is
    /// the range of the same picture without Dolby Vision. The record keeps
    /// what the display can show of it.
    func setOutputDynamicRange(_ output: String, base: String) {
        guard report != nil else { return }
        outputRange = (output, base)
        applyOutputRange()
    }

    /// Call again whenever `setup.displayHDR` changes.
    private func applyOutputRange() {
        guard let outputRange, let setup = report?.setup else { return }
        report?.media.outputDynamicRange = Self.shownDynamicRange(
            output: outputRange.output, base: outputRange.base, displayHDR: setup.displayHDR)
    }

    /// What a display with these HDR formats shows of the player's output.
    /// Lucid asks for Dolby Vision without checking the display, and a
    /// display without it shows the base picture instead: in that picture's
    /// own range if the display lists it, otherwise in SDR. Other outputs,
    /// and any output while the display's formats are unknown, stay as the
    /// player reported them.
    nonisolated static func shownDynamicRange(output: String, base: String, displayHDR: [String]?) -> String {
        guard output == "dolby_vision", let displayHDR, !displayHDR.contains("dolby_vision") else { return output }
        return displayHDR.contains(base) ? base : "sdr"
    }

    /// The play method of the load about to start. It's set before the
    /// load, so a stream that fails to open still has it: a new record takes
    /// it in `begin`, and a continued one in `reloaded`.
    private var nextPlayMethod: String?

    func setPlayMethod(_ method: String?) {
        nextPlayMethod = AppHealthContextSnapshot.playMethodToken(method)
    }

    /// What the title about to load follows, for the record its load begins.
    /// Used once, so a later stream of the same title doesn't take it too.
    private var nextFollowedPrevious: String?

    func setFollowedPrevious(_ start: String?) { nextFollowedPrevious = start }

    func setPlaying(_ playing: Bool) { accumulator?.setPlaying(playing, at: now) }
    func setBuffering(_ buffering: Bool) { accumulator?.setBuffering(buffering, at: now) }
    func seeked() { accumulator?.seeked(at: now) }
    func setSeeking(_ seeking: Bool) { accumulator?.setSeeking(seeking, at: now) }
    func reloaded() {
        accumulator?.reloaded(at: now)
        nextFollowedPrevious = nil
        if accumulator != nil, let nextPlayMethod { report?.setup.playMethod = nextPlayMethod }
    }
    var isRecording: Bool { accumulator != nil }
    /// Starts a short warm-up for changes that briefly disturb playback:
    /// a display switch starting, a speed change or an audio track switch.
    func settling() { accumulator?.markWarmup(at: now) }

    /// Re-reads the audio route once output has started; at the start of a
    /// session the latency and rendering mode can still be the old route's.
    func refreshAudioRoute() { refreshEnvironment(display: false) }

    func displaySwitched() {
        accumulator?.displaySwitched(at: now)
        refreshEnvironment(display: true)
    }
    func avSync(ms: Double?) { accumulator?.avSync(ms: ms, at: now) }
    func audioFault(_ token: String) { accumulator?.audioFault(token, at: now) }
    func audioStartEvent(_ step: String) { accumulator?.audioStartEvent(step, at: now) }
    /// The same for news that can arrive after the next video's record has begun.
    func audioStartEvent(_ step: String, sessionID: Int) {
        guard sessionID == self.sessionID else { return }
        audioStartEvent(step)
    }
    func controlsChanged(visible: Bool, cause: String) {
        accumulator?.controlsChanged(visible: visible, cause: cause, at: now)
    }

    /// The playback controller began holding the player for an interruption
    /// or a lost personal output, reported only when a hold begins. `pausing`
    /// is whether Vivid meant to be playing (the play intent or Picture in
    /// Picture's Play), which the engine's own state doesn't decide.
    /// Recording only; nothing here reaches the player.
    func localHold(began reason: String, pausing: Bool) {
        accumulator?.localHoldBegan(reason: reason, pausing: pausing, at: now)
    }

    /// What ended that hold: play, window_play or interruption_ended.
    /// The end of a hold that began before this record is ignored.
    func localHold(ended cause: String) { accumulator?.localHoldEnded(by: cause, at: now) }

    /// The system's media services restarted while a player was open.
    /// Recording only, like the holds.
    func mediaServicesReset() {
        // A same-source rebuild can keep this recording for several resets.
        // Keep its totals, but only carry the new reset into a replacement.
        rebuildContinuation = nil
        rebuildOutcomes = (sessionID, [])
        accumulator?.mediaServicesReset(at: now)
    }

    /// A delayed outcome belongs only to the record that saw the reset, or
    /// to the record the reset's own rebuild went on in
    /// (`continueMediaServicesRebuild`).
    func mediaServicesRebuild(_ outcome: String, sessionID: Int) {
        let continued = rebuildContinuation.flatMap { $0.from == sessionID ? $0.to : nil }
        guard (continued ?? sessionID) == self.sessionID else { return }
        // Kept as well as counted: a replacement that begins a new record
        // takes the reset's outcomes so far with it.
        if rebuildOutcomes?.resetSessionID != sessionID { rebuildOutcomes = (sessionID, []) }
        rebuildOutcomes?.outcomes.append(outcome)
        accumulator?.mediaServicesRebuild(outcome, at: now)
    }

    /// The rebuild after the reset that record `sessionID` saw has opened
    /// its replacement. That began a new record when the stream's address
    /// changed (a Silo reanchor, a fresh session) or the old record had
    /// ended with its engine, and a new record replaces the old one on
    /// disk. The reset's outcomes so far are counted again in the new
    /// record, and those still to come go to it. A replacement that kept
    /// the same record changes nothing. The count of resets stays with the
    /// record that saw the reset.
    func continueMediaServicesRebuild(from sessionID: Int) {
        guard accumulator != nil else { return }
        let current = rebuildContinuation.flatMap { $0.from == sessionID ? $0.to : nil } ?? sessionID
        guard current != self.sessionID else { return }
        rebuildContinuation = (from: sessionID, to: self.sessionID)
        guard let kept = rebuildOutcomes, kept.resetSessionID == sessionID else { return }
        for outcome in kept.outcomes { accumulator?.mediaServicesRebuild(outcome, at: now) }
    }

    /// A once-a-second sample of the player's cumulative counters. Nil means
    /// the player didn't report that counter.
    func sample(dropped: Int?, decoderDropped: Int?, delayed: Int?, networkKbps: Int?, displayFps: Double?,
                position: Double?) {
        guard accumulator != nil else { return }
        let time = now
        accumulator?.position(position, at: time)
        accumulator?.counter(.dropped, value: dropped, at: time)
        accumulator?.counter(.decoderDropped, value: decoderDropped, at: time)
        accumulator?.counter(.delayed, value: delayed, at: time)
        accumulator?.networkKbps(networkKbps)
        accumulator?.memory(mb: AppHealthMemory.footprintMB())
        if let displayFps, displayFps > 0 { report?.setup.displayRefreshHz = (displayFps * 1000).rounded() / 1000 }
        accumulator?.tick(at: time)
        if time - lastSave >= Self.saveInterval { save() }
    }

    // MARK: Reading back

    /// The latest session, from memory while it runs, otherwise from disk.
    func latest() -> PlaybackSessionReport? {
        if let report, let accumulator { return Self.finish(report, accumulator) }
        return Self.load()
    }

    /// The exact JSON that is sent.
    nonisolated static func encode(_ report: PlaybackSessionReport) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(report)
    }

    // MARK: Building the report

    /// The diagnostics relay accepts up to 128 KB; stay well inside it.
    nonisolated static let maxEncodedBytes = 60 * 1024

    /// `directConnection` is a parameter so tests can supply their own.
    static func finish(
        _ report: PlaybackSessionReport, _ accumulator: PlaybackSessionAccumulator,
        directConnection: SiloDirectDiagnostics = .shared
    ) -> PlaybackSessionReport {
        bounded(snapshot(report, accumulator, directConnection: directConnection))
    }

    /// The current values, without the size check, which encodes.
    private static func snapshot(
        _ report: PlaybackSessionReport, _ accumulator: PlaybackSessionAccumulator,
        directConnection: SiloDirectDiagnostics = .shared
    ) -> PlaybackSessionReport {
        var result = report
        result.updatedAt = Date()
        result.totals = accumulator.totals
        result.timeline = accumulator.timeline
        if result.setup.serverType == MediaServerProvider.silo.rawValue {
            result.setup.directConnection = directConnection.snapshot()
        }
        result.notMeasured = notMeasured(result)
        return result
    }

    /// Drops the oldest minutes until the record fits. Every played minute
    /// carries a memory reading, so only a session of several hours, or one
    /// with many kinds of fault every minute, gets near this.
    nonisolated static func bounded(_ report: PlaybackSessionReport) -> PlaybackSessionReport {
        var result = report
        while !result.timeline.isEmpty, (encode(result)?.count ?? 0) > maxEncodedBytes {
            result.timeline.removeFirst(max(1, result.timeline.count / 8))
        }
        return result
    }

    /// Everything the report couldn't measure, by name, so a missing value
    /// is never mistaken for zero.
    nonisolated static func notMeasured(_ report: PlaybackSessionReport) -> [String] {
        var missing: [String] = []
        let checks: [(String, Bool)] = [
            ("audio_output", report.setup.audioOutput == nil),
            ("output_channels_available", report.setup.outputChannelsAvailable == nil),
            ("display_hdr", report.setup.displayHDR == nil),
            ("display_refresh_hz", report.setup.displayRefreshHz == nil),
            ("video_codec", report.media.videoCodec == nil),
            ("video_bitrate", report.media.videoBitrateKbps == nil),
            ("content_fps", report.media.contentFps == nil),
            ("audio_output_format", report.media.audioOutputFormat == nil),
            ("dropped_frames", report.totals.droppedFrames == nil),
            ("decoder_dropped_frames", report.totals.decoderDroppedFrames == nil),
            ("delayed_frames", report.totals.delayedFrames == nil),
            ("av_sync", report.totals.maxAvSyncMs == nil),
            ("network_speed", report.totals.lowestNetworkKbps == nil),
            ("output_latency", report.setup.outputLatencyMs == nil),
            ("playback_start", report.totals.firstFrameSeconds != nil && report.totals.playbackStartSeconds == nil),
        ]
        for (name, isMissing) in checks where isMissing { missing.append(name) }
        if report.setup.audioOutput == "airplay" {
            // AirPlay receivers don't tell the sender which formats they decode.
            missing.append("airplay_receiver_formats")
        }
        return missing
    }

    // MARK: Environment

    private func observeAudioRoute() {
        // `begin` calls this just after moving to the new session's ID. A
        // notification or task still queued when the next video's record
        // begins carries the old ID and is dropped.
        let id = sessionID
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            // The port type only: a port's name can be a room or a device.
            let previous = (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                as? AVAudioSessionRouteDescription)?.outputs.first
                .map { PlaybackSessionRecorder.audioOutputToken($0.portType) } ?? "none"
            // Category changes are Vivid's own. Recorded in the notification's
            // own turn on the main queue, so its time is the change's.
            if reason != .categoryChange {
                let token = PlaybackSessionRecorder.routeChangeReasonToken(reason)
                MainActor.assumeIsolated {
                    let recorder = PlaybackSessionRecorder.shared
                    guard recorder.sessionID == id else { return }
                    recorder.recordRouteChange(reason: token, from: previous)
                }
            }
            Task { @MainActor in
                let recorder = PlaybackSessionRecorder.shared
                // This task can run after the next video's record has begun.
                guard recorder.sessionID == id, recorder.accumulator != nil else { return }
                // Category changes are Vivid's own; only count real output changes.
                if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable || reason == .override {
                    recorder.accumulator?.audioOutputChanged(at: recorder.now)
                }
                recorder.refreshEnvironment(display: false)
            }
        }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { notification in
            let info = notification.userInfo
            guard let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return }
            let began = type == .began
            let shouldResume = (info?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            #if os(iOS)
            let reason: String? = PlaybackSessionRecorder.interruptionReasonToken(
                info?[AVAudioSessionInterruptionReasonKey] as? UInt)
            #else
            // tvOS doesn't give a reason.
            let reason: String? = nil
            #endif
            // In the notification's own turn on the main queue, like a route
            // change, and only into the record this observer was added for.
            MainActor.assumeIsolated {
                let recorder = PlaybackSessionRecorder.shared
                guard recorder.sessionID == id else { return }
                recorder.accumulator?.audioInterruption(
                    began: began, reason: reason, shouldResume: shouldResume, at: recorder.now)
            }
        }
        if let renderingModeObserver { NotificationCenter.default.removeObserver(renderingModeObserver) }
        renderingModeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.renderingModeChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in PlaybackSessionRecorder.shared.refreshAudioRoute() }
        }
    }

    /// One serial queue for reading the output a route changed to, so the
    /// reads finish, and reach the list, in the order the changes arrived.
    nonisolated private static let routeReadQueue = DispatchQueue(label: "vivid.playback-session.route", qos: .utility)

    /// Counts a route change and keeps its time straight away. Only its
    /// entry in the recent list waits, for the output the route changed to,
    /// which is read off the main thread like the other audio session reads.
    /// That read happens just after the change, so it can already show a
    /// later change's output, and an entry whose read finishes after the
    /// session has ended or been replaced is left out.
    private func recordRouteChange(reason: String, from previous: String) {
        guard accumulator != nil else { return }
        let id = sessionID
        let time = now
        accumulator?.audioRouteChanged(reason: reason, at: time)
        Self.routeReadQueue.async {
            let current = AVAudioSession.sharedInstance().currentRoute.outputs.first
                .map { Self.audioOutputToken($0.portType) } ?? "none"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let recorder = PlaybackSessionRecorder.shared
                    guard recorder.sessionID == id else { return }
                    recorder.accumulator?.audioRouteChangeOutputs(reason: reason, from: previous, to: current, at: time)
                }
            }
        }
    }

    /// Facts from Apple's audio session and AVPlayer. These calls go to
    /// system services and can block briefly, so they're made off the main
    /// thread and applied only if the same session is still recording.
    private struct AudioFacts: Sendable {
        var output: String?
        var channelsAvailable: Int?
        var multichannel: Bool
        var routeChannels: Int?
        var latencyMs: Int?
        var renderingMode: String
    }

    private struct DisplayFacts: Sendable {
        var eligible: Bool
        var formats: [String]
    }

    private func refreshEnvironment(display: Bool) {
        guard accumulator != nil else { return }
        let id = sessionID
        if display { displayReads &+= 1 }
        let displayRead = displayReads
        Task.detached(priority: .utility) {
            let audio = Self.readAudio()
            let screen = display ? Self.readDisplay() : nil
            await MainActor.run {
                let recorder = PlaybackSessionRecorder.shared
                guard recorder.sessionID == id, recorder.accumulator != nil, var setup = recorder.report?.setup else { return }
                setup.audioOutput = audio.output
                setup.outputChannelsAvailable = audio.channelsAvailable
                setup.multichannelSupported = audio.multichannel
                setup.routeOutputChannels = audio.routeChannels
                setup.outputLatencyMs = audio.latencyMs
                setup.renderingMode = audio.renderingMode
                #if os(iOS)
                // The same test the player uses to move video to a TV.
                setup.externalScreen = UIApplication.shared.connectedScenes.contains {
                    VividExternalDisplay.isExternalDisplayRole($0.session.role)
                }
                #endif
                if let screen, recorder.displayReads == displayRead {
                    setup.hdrPlaybackEligible = screen.eligible
                    setup.displayHDR = screen.formats
                    #if os(tvOS)
                    setup.systemMatchingEnabled = VividDisplayContext.matchContentEnabled
                    #endif
                }
                recorder.report?.setup = setup
                recorder.applyOutputRange()
            }
        }
    }

    nonisolated private static func readAudio() -> AudioFacts {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let latency = session.outputLatency
        // Counts and tokens only: port and channel names can carry room or
        // device names.
        return AudioFacts(
            output: outputs.first.map { audioOutputToken($0.portType) },
            channelsAvailable: session.maximumOutputNumberOfChannels > 0 ? session.maximumOutputNumberOfChannels : nil,
            multichannel: session.supportsMultichannelContent,
            routeChannels: outputs.first?.channels.map(\.count).flatMap { $0 > 0 ? $0 : nil },
            latencyMs: latency.isFinite && latency > 0 ? Int((latency * 1000).rounded()) : nil,
            renderingMode: renderingModeToken(session.renderingMode))
    }

    nonisolated private static func readDisplay() -> DisplayFacts {
        let hdr = ApplePlaybackHDRAvailability.probe()
        var formats: [String] = []
        if hdr.supportsHDR10 { formats.append("hdr10") }
        if hdr.supportsDolbyVision { formats.append("dolby_vision") }
        if hdr.supportsHLG { formats.append("hlg") }
        return DisplayFacts(eligible: hdr.hdrPlaybackEligible, formats: formats)
    }

    nonisolated static func renderingModeToken(_ mode: AVAudioSession.RenderingMode) -> String {
        switch mode {
        case .monoStereo: "mono_stereo"
        case .surround: "surround"
        case .spatialAudio: "spatial_audio"
        case .dolbyAudio: "dolby_audio"
        case .dolbyAtmos: "dolby_atmos"
        default: "not_applicable"
        }
    }

    nonisolated static func routeChangeReasonToken(_ reason: AVAudioSession.RouteChangeReason?) -> String {
        switch reason {
        case .newDeviceAvailable: "new_device_available"
        case .oldDeviceUnavailable: "old_device_unavailable"
        case .categoryChange: "category_change"
        case .override: "override"
        case .wakeFromSleep: "wake_from_sleep"
        case .noSuitableRouteForCategory: "no_suitable_route"
        case .routeConfigurationChange: "configuration_change"
        default: "unknown"
        }
    }

    /// The raw `AVAudioSession.InterruptionReason`, by number so reasons
    /// newer than the deployment target still get their own token.
    nonisolated static func interruptionReasonToken(_ raw: UInt?) -> String {
        switch raw {
        case nil: "not_reported"
        case 0: "default"
        case 1: "app_was_suspended"
        case 2: "built_in_mic_muted"
        case 3: "scene_was_backgrounded"
        case 4: "route_disconnected"
        case 5: "device_unauthenticated"
        default: "other"
        }
    }

    nonisolated static func audioOutputToken(_ port: AVAudioSession.Port) -> String {
        switch port {
        case .HDMI: "hdmi"
        case .airPlay: "airplay"
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: "bluetooth"
        case .builtInSpeaker, .builtInReceiver: "speaker"
        case .headphones: "headphones"
        case .usbAudio: "usb"
        case .carAudio: "car"
        default: "other"
        }
    }

    // MARK: Storage

    /// One serial queue: saves land in order, so an older snapshot can't
    /// overwrite a newer one, and encoding stays off the main thread.
    nonisolated private static let ioQueue = DispatchQueue(label: "vivid.playback-session.io", qos: .utility)

    private func save(force: Bool = false) {
        guard let report else { return }
        if accumulator == nil, !force { return }
        let current = accumulator.map { Self.snapshot(report, $0) } ?? report
        lastSave = now
        let url = Self.fileURL
        Self.ioQueue.async {
            guard let data = Self.encode(Self.bounded(current)) else { return }
            Self.write(data, to: url)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        }
    }

    nonisolated static var fileURL: URL {
        #if os(tvOS)
        // tvOS apps can only keep data in Caches.
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return base.appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("LatestPlayback.json")
    }

    nonisolated private static func write(_ data: Data, to url: URL) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableFolder = folder
        try? mutableFolder.setResourceValues(values)
        #endif
        try? data.write(to: url, options: [.atomic])
    }

    /// The saved session, without the direct connection key's fingerprint
    /// that earlier versions kept. `url` is a parameter so tests can supply
    /// their own file.
    nonisolated static func load(from url: URL = fileURL) -> PlaybackSessionReport? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var report = try? decoder.decode(PlaybackSessionReport.self, from: data),
              report.format == PlaybackSessionReport.format else { return nil }
        report.setup.directConnection = report.setup.directConnection.map(SiloDirectDiagnostics.withoutKeyFingerprint)
        return report
    }
}
#endif
