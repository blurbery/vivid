#if os(iOS) || os(tvOS)
import Foundation

/// A redacted crash, hang or exit record kept on this device. Nothing here is
/// uploaded: a report only leaves the device when someone shares it from
/// Settings → About → Diagnostics.
///
/// Every field is either an enum-style token, a number or redacted text. No
/// titles, item IDs, server addresses or account details are recorded.
struct AppHealthReport: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case crash
        case hang
        case cpuException = "cpu_exception"
        case diskWriteException = "disk_write_exception"
        case slowLaunch = "slow_launch"
        case unexpectedExit = "unexpected_exit"
        case playbackFailure = "playback_failure"
        case appError = "app_error"
        case downloadFailure = "download_failure"

        var title: String {
            switch self {
            case .crash: return String(localized: "Crash")
            case .hang: return String(localized: "Hang")
            case .cpuException: return String(localized: "High CPU use")
            case .diskWriteException: return String(localized: "Heavy disk writes")
            case .slowLaunch: return String(localized: "Slow launch")
            case .unexpectedExit: return String(localized: "Unexpected exit")
            case .playbackFailure: return String(localized: "Playback failure")
            case .appError: return String(localized: "App error")
            case .downloadFailure: return String(localized: "Download failure")
            }
        }

        /// Pruning order when the store is full: app errors go first, then
        /// performance reports and download failures, so routine noise never
        /// pushes out a crash.
        var retentionPriority: Int {
            switch self {
            case .appError: return 0
            case .hang, .cpuException, .diskWriteException, .slowLaunch, .downloadFailure: return 1
            case .crash, .unexpectedExit, .playbackFailure: return 2
            }
        }
    }

    /// Where the report came from. MetricKit hangs and watchdog hangs can
    /// describe the same stall, so the source keeps them apart.
    enum Source: String, Codable {
        case metricKit = "metrickit"
        case watchdog
        case exitMarker = "exit_marker"
        case app
    }

    static let formatVersion = 1

    let format: Int
    let id: String
    let kind: Kind
    let source: Source
    let recordedAt: Date
    let app: AppHealthAppInfo
    let details: [String: DiagnosticsJSONValue]
    let context: [String: DiagnosticsJSONValue]?
    /// Allow-listed MetricKit call stack tree. Binary UUIDs and offsets are
    /// kept so the stacks can be symbolicated against the build's dSYMs.
    let callStackTree: DiagnosticsJSONValue?
    /// Recent app events before the problem, from `AppHealthTrail`.
    let recentEvents: [String]?
    /// How many times this problem happened within the repeat window. Nil
    /// means once; repeats update this report instead of adding new ones.
    let occurrences: Int?
    /// When the most recent repeat happened.
    let lastSeenAt: Date?
    /// True for a MetricKit report an earlier build stored with its call
    /// stack nested, flattened when it was loaded. Its ID was made from the
    /// nested form, so a copy of the same payload gets a different ID and is
    /// matched by the ID that build would have given it
    /// (`isEarlierBuildCopy(ofPayloadWithID:)`).
    let flattenedFromNestedStack: Bool?
    /// The payload folded into an exit marker. The marker keeps its own
    /// ID for the report list and sent state.
    let metricKitID: String?
    /// Where the main thread was during a freeze, and during repeats that
    /// froze somewhere else. Nil in reports from earlier builds.
    let freezes: [AppHealthFreeze]?

    var occurrenceCount: Int { max(occurrences ?? 1, 1) }
    /// When this problem last happened: the latest repeat, or when it was
    /// first recorded.
    var lastOccurredAt: Date { lastSeenAt ?? recordedAt }
    /// "Happened 3 times, last 4 Oct 2026 at 9:12 am", for a report that
    /// repeated.
    var repeatSummary: String {
        let last = lastOccurredAt.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Happened \(occurrenceCount) times, last \(last)")
    }

    init(
        kind: Kind,
        source: Source,
        recordedAt: Date,
        app: AppHealthAppInfo,
        details: [String: DiagnosticsJSONValue],
        context: [String: DiagnosticsJSONValue]? = nil,
        callStackTree: DiagnosticsJSONValue? = nil,
        recentEvents: [String]? = nil,
        freezes: [AppHealthFreeze]? = nil,
        fingerprintSeed: String
    ) {
        // The seed identifies the underlying event, so a payload MetricKit
        // delivers twice (live and again through the past payloads) is stored
        // once. Host tokens change with each launch's salt, so they're made
        // plain first.
        let seed = DiagLog.withoutHostTokens(fingerprintSeed)
        let id = DiagnosticsSHA256.shortHex(
            data: Data("\(kind.rawValue)|\(source.rawValue)|\(seed)".utf8),
            count: 24
        )
        self.init(
            id: id,
            kind: kind,
            source: source,
            recordedAt: recordedAt,
            app: app,
            details: details,
            context: context,
            callStackTree: callStackTree,
            recentEvents: recentEvents?.isEmpty == true ? nil : recentEvents,
            occurrences: nil,
            lastSeenAt: nil,
            freezes: freezes
        )
    }
}

extension AppHealthReport {
    /// This report with MetricKit's copy of the same crash folded in: its
    /// call stack and crash details are added, and this report keeps its ID,
    /// context and recent events.
    func merging(metricKit other: AppHealthReport) -> AppHealthReport {
        AppHealthReport(
            id: id,
            kind: .crash,
            source: source,
            recordedAt: recordedAt,
            app: app,
            details: details.merging(other.details) { _, metricKit in metricKit },
            context: context,
            callStackTree: other.callStackTree,
            recentEvents: recentEvents,
            occurrences: occurrences,
            lastSeenAt: lastSeenAt,
            metricKitID: other.id,
            freezes: freezes
        )
    }

    /// The store has already matched the process ID. Earlier merges kept
    /// neither the payload ID nor its end time, only the stack and details
    /// overlaid on the exit marker. Host tokens change on each launch.
    func containsMetricKitCrash(_ incoming: AppHealthReport) -> Bool {
        if let metricKitID { return metricKitID == incoming.id }
        guard flattenedFromNestedStack == true, kind == .crash, app.build == incoming.app.build,
              callStackTree != nil, callStackTree == incoming.callStackTree else { return false }
        // Only these three MetricKit fields could already be on the marker.
        let markerFields: Set<String> = ["signal", "exception_name", "exception_message"]
        for key in details.keys where incoming.details[key] == nil && !markerFields.contains(key) {
            if MetricKitReportSummariser.allowedValueKeys.contains(key)
                || MetricKitReportSummariser.allowedTextKeys.contains(key) { return false }
        }
        return incoming.details.allSatisfy { key, value in
            if case .string(let text) = value, case .string(let stored)? = details[key] {
                return DiagLog.withoutHostTokens(stored) == DiagLog.withoutHostTokens(text)
            }
            return details[key] == value
        }
    }

    /// This report with its nested call stack replaced by the flat form,
    /// keeping its ID.
    func flatteningNestedCallStack(to tree: DiagnosticsJSONValue?) -> AppHealthReport {
        withCallStackTree(tree, flattenedFromNestedStack: true, metricKitID: metricKitID)
    }

    /// This report as it leaves the device, without the store's markers.
    var withoutStoreMarkers: AppHealthReport {
        withCallStackTree(callStackTree, flattenedFromNestedStack: nil, metricKitID: nil)
    }

    /// This report without the direct connection key's fingerprint, which
    /// playback failure reports from earlier versions carry.
    var withoutDirectKeyFingerprint: AppHealthReport {
        guard case .object(let saved)? = self.details["direct_connection"] else { return self }
        let record = SiloDirectDiagnostics.withoutKeyFingerprint(saved)
        guard record != saved else { return self }
        var details = self.details
        details["direct_connection"] = .object(record)
        return AppHealthReport(
            id: id,
            kind: kind,
            source: source,
            recordedAt: recordedAt,
            app: app,
            details: details,
            context: context,
            callStackTree: callStackTree,
            recentEvents: recentEvents,
            occurrences: occurrences,
            lastSeenAt: lastSeenAt,
            flattenedFromNestedStack: flattenedFromNestedStack,
            metricKitID: metricKitID,
            freezes: freezes
        )
    }

    private func withCallStackTree(
        _ tree: DiagnosticsJSONValue?, flattenedFromNestedStack: Bool?, metricKitID: String?
    ) -> AppHealthReport {
        AppHealthReport(
            id: id,
            kind: kind,
            source: source,
            recordedAt: recordedAt,
            app: app,
            details: details,
            context: context,
            callStackTree: tree,
            recentEvents: recentEvents,
            occurrences: occurrences,
            lastSeenAt: lastSeenAt,
            flattenedFromNestedStack: flattenedFromNestedStack,
            metricKitID: metricKitID,
            freezes: freezes
        )
    }

    /// Whether this report, whose stack was flattened from an earlier
    /// build's nested form, is the one that build made from a payload it
    /// would have given `earlierBuildID`
    /// (`MetricKitReportSummariser.earlierBuildID(of:)`). A flattened report
    /// keeps its ID, and the ID covers the payload's end time to the
    /// fraction of a second, its details and every frame, so the match is
    /// exact: another payload that ends within the same second is another
    /// report.
    func isEarlierBuildCopy(ofPayloadWithID earlierBuildID: String) -> Bool {
        flattenedFromNestedStack == true && source == .metricKit && id == earlierBuildID
    }

    /// This report counted once more, keeping its first details and events,
    /// and where the repeat froze if that was somewhere new.
    func repeated(by repeatReport: AppHealthReport) -> AppHealthReport {
        AppHealthReport(
            id: id,
            kind: kind,
            source: source,
            recordedAt: recordedAt,
            app: app,
            details: details,
            context: context,
            callStackTree: callStackTree,
            recentEvents: recentEvents,
            occurrences: occurrenceCount + 1,
            lastSeenAt: max(repeatReport.recordedAt, lastSeenAt ?? recordedAt),
            flattenedFromNestedStack: flattenedFromNestedStack,
            metricKitID: metricKitID,
            freezes: AppHealthFreezeBuilder.adding(repeatReport.freezes, to: freezes)
        )
    }

    private init(
        id: String,
        kind: Kind,
        source: Source,
        recordedAt: Date,
        app: AppHealthAppInfo,
        details: [String: DiagnosticsJSONValue],
        context: [String: DiagnosticsJSONValue]?,
        callStackTree: DiagnosticsJSONValue?,
        recentEvents: [String]?,
        occurrences: Int?,
        lastSeenAt: Date?,
        flattenedFromNestedStack: Bool? = nil,
        metricKitID: String? = nil,
        // No default: a copy that forgets it has to fail to compile.
        freezes: [AppHealthFreeze]?
    ) {
        self.format = Self.formatVersion
        self.id = id
        self.kind = kind
        self.source = source
        self.recordedAt = recordedAt
        self.app = app
        self.details = details
        self.context = context
        self.callStackTree = callStackTree
        self.recentEvents = recentEvents
        self.occurrences = occurrences
        self.lastSeenAt = lastSeenAt
        self.flattenedFromNestedStack = flattenedFromNestedStack
        self.metricKitID = metricKitID
        self.freezes = freezes
    }
}

struct AppHealthAppInfo: Codable, Equatable {
    let version: String
    let build: String
    let os: String
    let device: String

    static let current: AppHealthAppInfo = {
        let info = Bundle.main.infoDictionary
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let platform = "tvOS"
        #else
        let platform = "iOS"
        #endif
        return AppHealthAppInfo(
            version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown",
            os: "\(platform) \(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)",
            device: AppHealthSystem.hardwareModel
        )
    }()
}

/// Process and device facts the monitor needs. Kept separate so tests can
/// supply their own values.
enum AppHealthSystem {
    /// The hardware model identifier, such as `iPhone16,2` or `AppleTV14,1`.
    /// It names the model, not the individual device.
    static let hardwareModel: String = {
        #if targetEnvironment(simulator)
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        #endif
        var systemInfo = utsname()
        uname(&systemInfo)
        let model = withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return model.isEmpty ? "unknown" : model
    }()

    /// Wall-clock boot time in whole seconds. A different value on the next
    /// launch means the device restarted, which ends the app without a crash.
    static func bootTime() -> Int {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &bootTime, &size, nil, 0) == 0 else { return 0 }
        return Int(bootTime.tv_sec)
    }

    /// True when a debugger is attached. Stopping the app from Xcode kills it
    /// in the foreground, which must not read as an unexpected exit.
    static func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }
}
#endif
