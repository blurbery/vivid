#if os(iOS) || os(tvOS)
import Foundation
import os

/// Detects unexpected exits and main-thread hangs and records them as local
/// health reports. MetricKit covers crashes and hangs on iOS with call stacks;
/// tvOS has no MetricKit, so this is its only source, and on iOS it adds what
/// the app was doing at the time.
enum AppHealthMonitor {
    private struct State {
        var installed = false
        var enabled = false
        var armed = false
        var debuggerAttached = false
        var bootTime = 0
        var previousExit: PreviousExit?
        var armedAt: Date?
        var hangInProgressMs: Int?
        /// Counts long hangs, so a stack worked out late isn't put on the
        /// next one.
        var hangNumber = 0
        var freeze: AppHealthFreeze?
        /// Changes whenever the marker's armed state or hang does, so a
        /// writer can tell that what it just wrote is out of date.
        var markerRevision = 0
        // Reports recorded this session, against their caps.
        var watchdogReports = 0
        var playbackFailureReports = 0
        var downloadFailureReports = 0
        var appErrorReports = 0
        var appErrorKeys: [String: Int] = [:]
    }

    private static let markerKey = "vivid.health.exitMarker"
    private static let backgroundContextKey = "vivid.health.backgroundContext"
    /// The marker and background context have their own store. The marker is
    /// rewritten every 30 seconds and after every hang, and a write to the
    /// standard store wakes iCloud preference sync, whose capture runs on the
    /// main thread, so a slow capture could cause a hang whose marker write
    /// started the next one. Nil only if the system refuses the suite, which
    /// leaves exit detection off rather than falling back to the standard
    /// store.
    ///
    /// `nonisolated(unsafe)` only because the SDK doesn't mark `UserDefaults`
    /// `Sendable`. It's documented as thread-safe, and this is a constant.
    nonisolated(unsafe) static let store = UserDefaults(suiteName: "com.blurbery.vivid.health")

    /// A run of hangs is one problem; cap how many one session can record.
    private static let maxWatchdogReportsPerSession = 10
    /// Opening can briefly block on a slow device behind the splash screen,
    /// where a short stall goes unnoticed; only longer ones count then.
    private static let launchHangThresholdMs = 2_000
    private static let maxPlaybackFailuresPerSession = 10
    /// A season batch can fail many episodes at once; repeats of the same
    /// failure also fold into one report.
    private static let maxDownloadFailuresPerSession = 10
    private static let maxAppErrorsPerSession = 10
    /// One failing request can repeat; keep a couple of each kind.
    private static let maxAppErrorsPerKind = 2
    /// Attributes copied from an error line into its report. All are tokens,
    /// numbers or already-templated paths.
    private static let appErrorAttributes: Set<String> = [
        "method", "path", "status", "outcome", "error_code", "attempt", "phase", "reason", "state",
    ]
    /// How often memory use is written to the exit marker while active, so a
    /// memory termination report shows how use grew before it.
    private static let memorySampleInterval: DispatchTimeInterval = .seconds(30)

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let storeQueue = DispatchQueue(label: "com.blurbery.vivid.health.store", qos: .utility)
    /// Looks up a stack while the main thread is still stuck. On its own
    /// queue because the lookup can wait on a lock the main thread holds.
    private static let freezeQueue = DispatchQueue(label: "com.blurbery.vivid.health.freeze", qos: .utility)
    private static let memorySampler = OSAllocatedUnfairLock<DispatchSourceTimer?>(initialState: nil)
    private static let watchdog = MainThreadWatchdog(
        onStall: { stalledMs in AppHealthMonitor.mainThreadStalled(ms: stalledMs) },
        onStallSampled: { samples in AppHealthMonitor.mainThreadStallSampled(samples) },
        onRecovered: { durationMs, samples in
            AppHealthMonitor.mainThreadRecovered(durationMs: durationMs, samples: samples)
        }
    )

    // MARK: - Lifecycle

    /// True once `install()` has run, and so once crash capture has installed
    /// its signal handlers if it is going to. The Silo direct-connection
    /// engine checks this before it loads: its Go runtime installs handlers
    /// of its own and forwards to the ones already there, so Vivid's have to
    /// be in place first and nothing may install handlers afterwards.
    static var hasRunInstall: Bool { state.withLock { $0.installed } }

    /// Call once at launch, before the first scene. Turns a marker left by the
    /// previous session into a report, then starts MetricKit on iOS.
    static func install() {
        let isFirstInstall = state.withLock { state -> Bool in
            guard !state.installed else { return false }
            state.installed = true
            return true
        }
        guard isFirstInstall else { return }
        // The test runner ends its host app in the foreground, which would
        // otherwise read as an unexpected exit on the next launch.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

        let debuggerAttached = AppHealthSystem.isDebuggerAttached()
        let bootTime = AppHealthSystem.bootTime()
        state.withLock {
            $0.enabled = true
            $0.debuggerAttached = debuggerAttached
            $0.bootTime = bootTime
        }

        let previous = takeSaved(AppHealthExitMarker.self, key: markerKey)
        let backgroundContext = takeSaved(AppHealthBackgroundContext.self, key: backgroundContextKey)
        for key in [markerKey, backgroundContextKey] where UserDefaults.standard.object(forKey: key) != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let crash = AppHealthCrashCapture.collectPrevious()
        if !debuggerAttached { AppHealthCrashCapture.install() }
        let previousEvents = AppHealthTrail.collectPrevious()
        AppHealthTrail.isEnabled = true

        if let report = previousSessionReport(
            marker: previous, backgroundContext: backgroundContext, crash: crash,
            bootTime: bootTime, recentEvents: previousEvents
        ) {
            let exit = PreviousExit(pid: previous?.pid, playerOpen: previous?.context.playerOpen ?? false)
            state.withLock { $0.previousExit = exit }
            add(report)
            DiagTrace.breadcrumb(
                .essential,
                level: .warning,
                category: .crash,
                tag: "Health",
                message: "previous session ended unexpectedly",
                attrs: ["source": .string(AppHealthReport.Source.exitMarker.rawValue)]
            )
        }

        #if os(iOS)
        MetricKitReportSubscriber.install()
        #endif
    }

    /// A previous session that crashed or was closed while open.
    struct PreviousExit: Equatable, Sendable {
        /// Its process ID, from the exit marker. nil for a crash in the
        /// background, which leaves no marker.
        let pid: Int32?
        /// Whether the player was open when it ended.
        let playerOpen: Bool
    }

    /// The previous session, as found at launch, when it crashed or was
    /// closed while open. nil when it ended normally, including routine
    /// closes in the background. Lets work that was running then avoid
    /// starting the same way again.
    static var previousExit: PreviousExit? {
        state.withLock { $0.previousExit }
    }

    /// Reads and removes what the previous process saved. Earlier builds kept
    /// it in the standard store, which is still read once, so a crash just
    /// before an update keeps what the app was doing.
    private static func takeSaved<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        let value = (store?.data(forKey: key) ?? UserDefaults.standard.data(forKey: key))
            .flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
        store?.removeObject(forKey: key)
        return value
    }

    /// A recorded signal is a crash whatever the marker says, including one
    /// that happened in the background. Otherwise a marker that survived is
    /// an unexpected exit, unless it's explained away.
    private static func previousSessionReport(
        marker: AppHealthExitMarker?,
        backgroundContext: AppHealthBackgroundContext?,
        crash: AppHealthCrashCapture.Previous?,
        bootTime: Int,
        recentEvents: [String]
    ) -> AppHealthReport? {
        let app = AppHealthAppInfo.current
        if let crash {
            return AppHealthExitMarker.crashReport(
                crash,
                marker: marker.flatMap { $0.debuggerAttached ? nil : $0 },
                backgroundContext: backgroundContext,
                detectedAt: Date(),
                app: app,
                recentEvents: recentEvents
            )
        }
        let verdict = AppHealthExitMarker.evaluate(marker, currentBuild: app.build, currentBootTime: bootTime)
        guard case .unexpectedExit(let marker) = verdict else { return nil }
        return marker.report(detectedAt: Date(), app: app, recentEvents: recentEvents)
    }

    static func sceneDidBecomeActive() {
        let watchdogAllowed = state.withLock { state -> Bool in
            guard state.enabled else { return false }
            if !state.armed {
                state.armed = true
                state.armedAt = Date()
                state.markerRevision += 1
            }
            // Breakpoints stop the main thread, so a debugger session would
            // report every pause as a hang.
            return !state.debuggerAttached
        }
        writeMarker()
        if watchdogAllowed { watchdog.start() }
        if state.withLock({ $0.enabled }) { startMemorySampler() }
    }

    /// Background and normal termination both end the foreground session
    /// cleanly. Background jetsam kills are routine and are not reported.
    static func sessionEndedCleanly() {
        watchdog.stop()
        stopMemorySampler()
        state.withLock {
            $0.armed = false
            $0.armedAt = nil
            $0.hangInProgressMs = nil
            $0.freeze = nil
            $0.markerRevision += 1
        }
        store?.removeObject(forKey: markerKey)
        AppHealthCrashCapture.processSurvived()
        let background = AppHealthBackgroundContext(pid: getpid(), context: AppHealthContext.snapshot())
        if let data = try? JSONEncoder().encode(background) {
            store?.set(data, forKey: backgroundContextKey)
        }
        AppHealthTrail.flushSoon()
    }

    // MARK: - Context

    static func firstContentShown() {
        contextChanged { $0.phase = "browsing" }
        #if DEBUG
        if CommandLine.arguments.contains("-healthCrashTest") {
            // Crashes after launch so the next launch records a crash report.
            // Launch without a debugger, or the handler is not installed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                fatalError("Health crash test")
            }
        }
        if CommandLine.arguments.contains("-healthHangTest") {
            // Blocks the main thread long enough for the watchdog to record a
            // hang. Launch without a debugger, or the watchdog stays off.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Thread.sleep(forTimeInterval: 2.5)
            }
        }
        #endif
    }

    static func memoryWarningReceived() {
        contextChanged { $0.memoryWarnings += 1 }
        storeQueue.async { sampleMemory() }
    }

    static func playerOpened() {
        contextChanged {
            $0.playerOpen = true
            $0.playMethod = nil
            $0.playerOpenedAt = Date()
        }
        AppHealthTrail.flushSoon()
    }

    static func playerClosed() {
        contextChanged {
            $0.playerOpen = false
            $0.playMethod = nil
            $0.playerOpenedAt = nil
        }
        AppHealthTrail.flushSoon()
    }

    static func playMethodChanged(_ playMethod: String?) {
        let token = AppHealthContextSnapshot.playMethodToken(playMethod)
        contextChanged { $0.playMethod = token }
    }

    /// Silo's direct connection changed state. Called on changes only, like
    /// reachability, so the exit marker isn't rewritten for nothing.
    static func directConnectionChanged(state: String, engineLoaded: Bool) {
        let token = AppHealthContextSnapshot.playMethodToken(state)
        let current = AppHealthContext.snapshot()
        guard current.directConnection != token || (current.directEngineLoaded ?? false) != engineLoaded else { return }
        contextChanged {
            $0.directConnection = token
            $0.directEngineLoaded = engineLoaded ? true : nil
        }
    }

    static func deviceOnlineChanged(_ online: Bool) {
        contextChanged { $0.deviceOnline = online }
    }

    static func serverReachabilityChanged(_ reachable: Bool) {
        contextChanged { $0.serverReachable = reachable }
    }

    private static func contextChanged(_ change: (inout AppHealthContextSnapshot) -> Void) {
        _ = AppHealthContext.update(change)
        writeMarker()
    }

    // MARK: - Playback failures, download failures and app errors

    /// Playback ended in failure. `reason` is the player's stable failure
    /// token; the position is rounded to the minute.
    static func playbackFailed(reason: String, playMethod: String?, positionMs: Int?) {
        guard shouldReportPlaybackFailure(reason: reason, context: AppHealthContext.snapshot()),
              claim(\.playbackFailureReports, limit: maxPlaybackFailuresPerSession) else { return }
        recordWithRecentEvents(
            kind: .playbackFailure,
            details: playbackFailureDetails(reason: reason, playMethod: playMethod, positionMs: positionMs))
    }

    /// What a playback failure report says. The provider and the direct
    /// connection's record are parameters so tests can supply their own.
    static func playbackFailureDetails(
        reason: String, playMethod: String?, positionMs: Int?,
        provider: MediaServerProvider = .active, directConnection: SiloDirectDiagnostics = .shared
    ) -> [String: DiagnosticsJSONValue] {
        var details: [String: DiagnosticsJSONValue] = [
            "reason": .string(AppHealthContextSnapshot.playMethodToken(reason) ?? "unknown"),
            "server": .string(provider.rawValue),
        ]
        if let method = AppHealthContextSnapshot.playMethodToken(playMethod) { details["play_method"] = .string(method) }
        if let positionMs { details["position_min"] = .int(max(positionMs, 0) / 60_000) }
        // On Silo, whether the failing attempt was on the direct path, with
        // the direct connection's record. Absent for Emby and Jellyfin, in a
        // build without the engine, and on a device that has never touched
        // the direct path.
        if provider == .silo, let direct = directConnection.snapshot() {
            details["direct"] = .bool(directConnection.latestPlaybackUsedDirect ?? false)
            details["direct_connection"] = .object(direct)
        }
        return details
    }

    /// Cancelled playback is not a fault, and network failures while the
    /// device is offline or the server is down are not the app's.
    static func shouldReportPlaybackFailure(reason: String, context: AppHealthContextSnapshot) -> Bool {
        if reason == "cancelled" { return false }
        let networkReasons: Set<String> = ["network", "timeout"]
        if networkReasons.contains(reason), !context.deviceOnline || !context.serverReachable { return false }
        return true
    }

    /// A download failed for good (registration refused, or preparing or
    /// transferring it ran out of retries). Connectivity failures, and other
    /// network failures while the device is offline or the server is
    /// unreachable, aren't recorded.
    static func downloadFailed(_ failure: DownloadFailureReport) {
        guard shouldReportDownloadFailure(failure, context: AppHealthContext.snapshot()),
              claim(\.downloadFailureReports, limit: maxDownloadFailuresPerSession) else { return }
        recordWithRecentEvents(kind: .downloadFailure, details: failure.details)
    }

    static func shouldReportDownloadFailure(_ failure: DownloadFailureReport, context: AppHealthContextSnapshot) -> Bool {
        guard !failure.isConnectivity else { return false }
        return !(failure.isNetwork && (!context.deviceOnline || !context.serverReachable))
    }

    /// Called by `DiagTrace` for every essential error line. Playback errors
    /// have their own report, and network errors while the device is offline
    /// are expected, so neither is recorded here.
    static func errorLogged(
        category: DiagnosticsLogCategory,
        tag: String,
        attrs: [String: DiagLogAttributeValue]
    ) {
        guard category != .playback, category != .crash else { return }
        if category == .network, !isAppSideNetworkError(attrs) { return }
        var details: [String: DiagnosticsJSONValue] = [
            "category": .string(category.rawValue),
            "tag": .string(DiagLog.sanitizedText(tag, maxLength: 64)),
            "server": .string(MediaServerProvider.active.rawValue),
        ]
        for (key, value) in attrs where appErrorAttributes.contains(key) {
            switch value {
            case .string(let text): details[key] = .string(DiagLog.sanitizedText(text, maxLength: 128))
            case .int(let number): details[key] = .int(number)
            case .bool(let flag): details[key] = .bool(flag)
            case .double, .url, .error: continue
            }
        }
        // The same failure from the same place counts towards one kind's cap.
        let code = attrs["error_code"].flatMap(token) ?? attrs["outcome"].flatMap(token) ?? ""
        let kindKey = [category.rawValue, tag, code].joined(separator: "|")
        let allowed = state.withLock { state -> Bool in
            guard state.enabled, state.appErrorReports < maxAppErrorsPerSession,
                  state.appErrorKeys[kindKey, default: 0] < maxAppErrorsPerKind else { return false }
            state.appErrorReports += 1
            state.appErrorKeys[kindKey, default: 0] += 1
            return true
        }
        guard allowed else { return }
        recordWithRecentEvents(kind: .appError, details: details)
    }

    /// Network errors only count when they point at the app: a response it
    /// could not read, or a request the server rejected as malformed.
    /// Connectivity, TLS, timeouts, server faults and the statuses a normal
    /// session meets (expired sign-in, missing item, rate limits) do not, nor
    /// does a playback session the server ended on purpose.
    static func isAppSideNetworkError(_ attrs: [String: DiagLogAttributeValue]) -> Bool {
        if case .string(let outcome)? = attrs["outcome"],
           outcome == HTTPDiagnosticsOutcome.decodeFailed || outcome == HTTPDiagnosticsOutcome.invalidResponse {
            return true
        }
        guard case .int(let status)? = attrs["status"] else { return false }
        if let code = attrs["error_code"].flatMap(token), SiloPlaybackSessionEnd.Reason(rawValue: code) != nil { return false }
        let expected: Set<Int> = [401, 403, 404, 408, 429]
        return (400..<500).contains(status) && !expected.contains(status)
    }

    private static func token(_ value: DiagLogAttributeValue) -> String? {
        if case .string(let text) = value { return text }
        return nil
    }

    /// Counts one more report against a session cap. False once monitoring
    /// is off or the cap is reached.
    private static func claim(_ counter: WritableKeyPath<State, Int>, limit: Int) -> Bool {
        state.withLockUnchecked { state in
            guard state.enabled, state[keyPath: counter] < limit else { return false }
            state[keyPath: counter] += 1
            return true
        }
    }

    /// Builds the report once the triggering line has reached the event log,
    /// so the log ends with it.
    private static func recordWithRecentEvents(kind: AppHealthReport.Kind, details: [String: DiagnosticsJSONValue]) {
        let recordedAt = Date()
        let context = AppHealthContext.snapshot().attributes
        AppHealthTrail.queue.async {
            add(AppHealthReport(
                kind: kind,
                source: .app,
                recordedAt: recordedAt,
                app: AppHealthAppInfo.current,
                details: details,
                context: context,
                recentEvents: AppHealthTrail.recentOnQueue(),
                fingerprintSeed: "\(recordedAt.timeIntervalSince1970)|\(kind.rawValue)"
            ))
        }
    }

    /// Store writes happen off the caller's thread, in order.
    private static func add(_ report: AppHealthReport) {
        storeQueue.async { AppHealthStore.shared.add(report) }
    }

    // MARK: - Memory

    private static func startMemorySampler() {
        memorySampler.withLockUnchecked { timer in
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: storeQueue)
            source.schedule(deadline: .now(), repeating: memorySampleInterval, leeway: .seconds(5))
            source.setEventHandler { sampleMemory() }
            source.resume()
            timer = source
        }
    }

    private static func stopMemorySampler() {
        memorySampler.withLockUnchecked { timer in
            timer?.cancel()
            timer = nil
        }
    }

    private static func sampleMemory() {
        guard let footprint = AppHealthMemory.footprintMB() else { return }
        let available = AppHealthMemory.availableMB()
        let now = Date()
        contextChanged {
            $0.memoryMB = footprint
            $0.peakMemoryMB = max($0.peakMemoryMB ?? 0, footprint)
            $0.memoryAvailableMB = available
            $0.memorySampledAt = now
        }
    }

    // MARK: - Watchdog

    private static func mainThreadStalled(ms: Int) {
        state.withLock {
            $0.hangInProgressMs = ms
            $0.hangNumber += 1
            $0.freeze = nil
            $0.markerRevision += 1
        }
        writeMarker()
    }

    /// Adds where the main thread is to the marker `mainThreadStalled` just
    /// wrote, in case the app never recovers.
    private static func mainThreadStallSampled(_ samples: [MainThreadStackSampler.RawSample]) {
        guard !samples.isEmpty else { return }
        let hangNumber = state.withLock { $0.hangNumber }
        let recordedAt = Date()
        freezeQueue.async {
            let freeze = AppHealthFreezeBuilder.freeze(
                from: samples, recordedAt: recordedAt, durationMs: nil, build: AppHealthAppInfo.current.build)
            // The hang may have ended, or the app left, in the meantime.
            let isCurrent = state.withLock { state -> Bool in
                guard state.armed, state.hangInProgressMs != nil, state.hangNumber == hangNumber else { return false }
                state.freeze = freeze
                state.markerRevision += 1
                return true
            }
            if isCurrent { writeMarker() }
        }
    }

    private static func mainThreadRecovered(durationMs: Int?, samples: [MainThreadStackSampler.RawSample]) {
        let launching = AppHealthContext.snapshot().phase == "launching"
        let shouldReport = state.withLock { state -> Bool in
            state.hangInProgressMs = nil
            state.freeze = nil
            state.markerRevision += 1
            guard let durationMs, state.watchdogReports < maxWatchdogReportsPerSession else { return false }
            if launching, durationMs < launchHangThresholdMs { return false }
            state.watchdogReports += 1
            return true
        }
        writeMarker()
        guard shouldReport, let durationMs else { return }
        let recordedAt = Date()
        let context = AppHealthContext.snapshot().attributes
        let recentEvents = AppHealthTrail.recent()
        storeQueue.async {
            let app = AppHealthAppInfo.current
            let freeze = AppHealthFreezeBuilder.freeze(
                from: samples, recordedAt: recordedAt, durationMs: durationMs, build: app.build)
            AppHealthStore.shared.add(AppHealthReport(
                kind: .hang,
                source: .watchdog,
                recordedAt: recordedAt,
                app: app,
                details: ["duration_ms": .int(durationMs)],
                context: context,
                recentEvents: recentEvents,
                freezes: freeze.map { [$0] },
                fingerprintSeed: "\(recordedAt.timeIntervalSince1970)|\(durationMs)"
            ))
        }
        DiagTrace.breadcrumb(
            .essential,
            level: .warning,
            category: .crash,
            tag: "Health",
            message: "main thread hang \(durationMs) ms",
            attrs: ["source": .string(AppHealthReport.Source.watchdog.rawValue)]
        )
    }

    // MARK: - Marker

    /// UserDefaults hands the write to the preferences daemon straight away,
    /// so it survives the process being killed moments later.
    ///
    /// Several queues write it, and the app can go to the background between
    /// a writer's read of the state and its write. The marker would then
    /// outlive a clean exit and read as an unexpected one, so each writer
    /// checks afterwards and puts right what it wrote. The state's lock can't
    /// be held across the write instead: observers of the change run on this
    /// thread and may need it.
    private static func writeMarker() {
        var hasWritten = false
        var revision: Int
        repeat {
            let current = state.withLock { $0 }
            revision = current.markerRevision
            if current.armed, let armedAt = current.armedAt {
                let marker = AppHealthExitMarker(
                    build: AppHealthAppInfo.current.build,
                    bootTime: current.bootTime,
                    armedAt: armedAt,
                    debuggerAttached: current.debuggerAttached,
                    pid: getpid(),
                    context: AppHealthContext.snapshot(),
                    hangInProgressMs: current.hangInProgressMs,
                    freeze: current.freeze
                )
                guard let data = try? JSONEncoder().encode(marker) else { return }
                store?.set(data, forKey: markerKey)
                hasWritten = true
            } else if hasWritten {
                store?.removeObject(forKey: markerKey)
            } else {
                return
            }
        } while state.withLock({ $0.markerRevision }) != revision
    }
}
#endif
