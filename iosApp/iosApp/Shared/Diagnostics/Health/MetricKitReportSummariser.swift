#if os(iOS) || os(tvOS)
import Foundation

/// One MetricKit diagnostic, copied out of the `MX*` objects. The subscriber
/// fills this in on iOS; tests build it directly, since MetricKit payloads
/// cannot be constructed outside the system.
struct MetricKitDiagnosticInput {
    var kind: AppHealthReport.Kind
    var payloadEnd: Date
    var appVersion: String
    var appBuild: String
    var osVersion: String
    var deviceType: String
    /// Used only to match a report the crash capture already made.
    var pid: Int32?
    /// Numeric and boolean facts (signal, exception codes, durations).
    var values: [String: DiagnosticsJSONValue] = [:]
    /// Free text from the system, such as a termination reason or an
    /// Objective-C exception message. Always redacted before it is kept.
    var text: [String: String] = [:]
    /// `MXCallStackTree.jsonRepresentation()`.
    var callStackTreeJSON: Data?
}

/// Turns MetricKit diagnostics into health reports. Only allow-listed fields
/// survive: region format, process IDs, memory region dumps and any other
/// field MetricKit adds later are dropped.
///
/// Free text goes through the diagnostics redactor. Call stacks do not,
/// because the redactor removes UUIDs and the binary UUIDs are what make a
/// stack symbolicatable. Stack fields are numbers, UUIDs and binary names
/// only, and anything else in them is dropped.
enum MetricKitReportSummariser {
    static let allowedValueKeys: Set<String> = [
        "signal", "exception_type", "exception_code",
        "duration_ms", "cpu_time_ms", "sampled_time_ms", "writes_bytes",
        "low_power_mode", "testflight", "architecture",
    ]
    static let allowedTextKeys: Set<String> = [
        "termination_reason", "exception_name", "exception_class",
        "exception_kind", "exception_message",
    ]

    static let maxStacks = 8
    static let maxDepth = 256
    static let maxFrames = 3_000

    static func report(from input: MetricKitDiagnosticInput) -> AppHealthReport {
        var details: [String: DiagnosticsJSONValue] = [:]
        for (key, value) in input.values where allowedValueKeys.contains(key) {
            switch value {
            case .string(let text):
                details[key] = .string(DiagLog.sanitizedText(text, maxLength: 64))
            case .int, .double, .bool:
                details[key] = value
            default:
                continue
            }
        }
        for (key, text) in input.text where allowedTextKeys.contains(key) {
            details[key] = .string(DiagLog.sanitizedText(text, maxLength: 512))
        }
        let tree = input.callStackTreeJSON.flatMap { allowListedCallStackTree($0) }
        let app = AppHealthAppInfo(
            version: DiagLog.sanitizedText(input.appVersion, maxLength: 32),
            build: DiagLog.sanitizedText(input.appBuild, maxLength: 32),
            os: DiagLog.sanitizedText(input.osVersion, maxLength: 64),
            device: DiagLog.sanitizedText(input.deviceType, maxLength: 32)
        )
        let canonicalDetails = (try? AppHealthStore.encoder.encode(details)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let canonicalTree = (try? AppHealthStore.encoder.encode(tree)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return AppHealthReport(
            kind: input.kind,
            source: .metricKit,
            recordedAt: input.payloadEnd,
            app: app,
            details: details,
            callStackTree: tree,
            fingerprintSeed: "\(input.payloadEnd.timeIntervalSince1970)|\(app.build)|\(canonicalDetails)|\(canonicalTree)"
        )
    }

    // MARK: - Call stacks

    /// Keeps the allow-listed fields of `MXCallStackTree.jsonRepresentation()`
    /// and flattens each stack.
    ///
    /// MetricKit nests every caller inside the frame it called (`subFrames`),
    /// so a deep stack is JSON nested hundreds of levels deep. Encoding or
    /// decoding that through `DiagnosticsJSONValue` recurses once per level
    /// and overflowed the 512 KB stack of the queue that ingests payloads,
    /// crashing the app at launch while it read the payload again. Each stack
    /// is kept instead as one flat list of frames in depth-first order, each
    /// with its `depth` (0 for a root frame), so a stored report is never
    /// nested more than a few levels whatever the stack's depth.
    static func allowListedCallStackTree(_ data: Data) -> DiagnosticsJSONValue? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return allowListedCallStackTree(root)
    }

    /// The same, from a tree already parsed: MetricKit's own, or one a
    /// report stored in the old nested form.
    static func allowListedCallStackTree(_ root: [String: Any], fromEarlierBuild: Bool = false) -> DiagnosticsJSONValue? {
        guard let stacks = root["callStacks"] as? [[String: Any]] else { return nil }
        var frameBudget = maxFrames
        var keptStacks: [DiagnosticsJSONValue] = []
        for stack in stacks.prefix(maxStacks) {
            var keptStack: [String: DiagnosticsJSONValue] = [:]
            if let attributed = boolValue(stack["threadAttributed"]) {
                keptStack["threadAttributed"] = .bool(attributed)
            }
            let roots = stack["callStackRootFrames"] as? [[String: Any]] ?? []
            keptStack[framesKey] = .array(flattenedFrames(roots, budget: &frameBudget, fromEarlierBuild: fromEarlierBuild))
            keptStacks.append(.object(keptStack))
        }
        var kept: [String: DiagnosticsJSONValue] = ["callStacks": .array(keptStacks)]
        if let perThread = boolValue(root["callStackPerThread"]) {
            kept["callStackPerThread"] = .bool(perThread)
        }
        return .object(kept)
    }

    /// The key that holds a stack's flat frame list.
    static let framesKey = "frames"
    /// The key a stack's nested frames had before they were flattened.
    static let legacyFramesKey = "callStackRootFrames"

    /// Depth-first, with an explicit stack rather than recursion, so the
    /// order matches MetricKit's nesting: a frame, then everything under it,
    /// then its next sibling.
    private static func flattenedFrames(
        _ roots: [[String: Any]], budget: inout Int, fromEarlierBuild: Bool
    ) -> [DiagnosticsJSONValue] {
        var kept: [DiagnosticsJSONValue] = []
        // Each entry is a run of sibling frames still to visit and their depth.
        var pending: [(frames: ArraySlice<[String: Any]>, depth: Int)] = [(roots[...], 0)]
        while budget > 0, let last = pending.indices.last {
            guard let frame = pending[last].frames.first else {
                pending.removeLast()
                continue
            }
            pending[last].frames = pending[last].frames.dropFirst()
            let depth = pending[last].depth
            budget -= 1
            var keptFrame: [String: DiagnosticsJSONValue] = ["depth": .int(depth)]
            if let uuid = frame["binaryUUID"] as? String, isUUID(uuid) {
                keptFrame["binaryUUID"] = .string(uuid.uppercased())
            }
            if let name = frame["binaryName"] as? String {
                keptFrame["binaryName"] = .string(binaryNameToken(name))
            }
            for key in ["offsetIntoBinaryTextSegment", "address", "sampleCount"] {
                if let number = intValue(frame[key]) { keptFrame[key] = .int(number) }
            }
            if let children = frame["subFrames"] as? [[String: Any]] {
                if budget == 0 || depth + 1 == maxDepth {
                    // Earlier builds omitted the key for leaves and wrote
                    // an empty array when the limit cut off all children.
                    if fromEarlierBuild || !children.isEmpty { keptFrame["childrenTruncated"] = .bool(true) }
                } else if !children.isEmpty {
                    pending.append((children[...], depth + 1))
                }
            }
            kept.append(.object(keptFrame))
        }
        return kept
    }

    // MARK: - IDs from earlier builds

    /// The ID an earlier build gave the payload `report` was just made from.
    /// That build kept the stack nested and made the ID from that form, so
    /// the flat stack is put back into the nested form and encoded as that
    /// build encoded it. The ID covers the payload's end time to the
    /// fraction of a second, its details and every frame, so a report that
    /// build stored is matched exactly. Nil for a report with no stack,
    /// whose ID is the same in both builds.
    static func earlierBuildID(of report: AppHealthReport) -> String? {
        guard report.source == .metricKit, let flat = report.callStackTree,
              let details = try? AppHealthStore.encoder.encode(report.details) else { return nil }
        // Encoding the nested form recurses once per JSON level, which is
        // what overflowed the 512 KB stack payloads are read on, so it runs
        // on a thread with room for it. The nested value is released there
        // too.
        guard let tree = onDeepStack({
            guard let nested = nestedCallStackTree(flat),
                  let data = try? AppHealthStore.encoder.encode(nested) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }) else { return nil }
        let seed = "\(report.recordedAt.timeIntervalSince1970)|\(report.app.build)|\(String(decoding: details, as: UTF8.self))|\(tree)"
        return AppHealthReport(
            kind: report.kind, source: report.source, recordedAt: report.recordedAt, app: report.app,
            details: [:], fingerprintSeed: seed
        ).id
    }

    /// A flat call stack tree in the nested form earlier builds kept, or nil
    /// when it isn't a call stack tree.
    static func nestedCallStackTree(_ flat: DiagnosticsJSONValue) -> DiagnosticsJSONValue? {
        guard case .object(var root) = flat, case .array(let stacks)? = root["callStacks"] else { return nil }
        root["callStacks"] = .array(stacks.map { stack in
            guard case .object(var fields) = stack, case .array(let frames)? = fields[framesKey] else { return stack }
            fields[framesKey] = nil
            fields[legacyFramesKey] = .array(nestedFrames(frames))
            return .object(fields)
        })
        return .object(root)
    }

    /// Walks the flat list backwards, so each frame finds the frames under
    /// it already gathered, without recursion.
    private static func nestedFrames(_ frames: [DiagnosticsJSONValue]) -> [DiagnosticsJSONValue] {
        // For each depth, the frames met so far that still wait for their
        // caller, last sibling first.
        var waiting: [[DiagnosticsJSONValue]] = [[]]
        for frame in frames.reversed() {
            guard case .object(var fields) = frame, case .int(let depth)? = fields["depth"], depth >= 0 else { continue }
            fields["depth"] = nil
            while waiting.count <= depth + 1 { waiting.append([]) }
            if fields.removeValue(forKey: "childrenTruncated") == .bool(true) || !waiting[depth + 1].isEmpty {
                fields["subFrames"] = .array(waiting[depth + 1].reversed())
                waiting[depth + 1] = []
            }
            waiting[depth].append(.object(fields))
        }
        return waiting[0].reversed()
    }

    private final class DeepStackResult: @unchecked Sendable {
        var value: String?
    }

    /// Runs `body` on a thread whose stack has room for JSON nested one
    /// level per frame, and waits for it.
    private static func onDeepStack(_ body: @escaping @Sendable () -> String?) -> String? {
        let result = DeepStackResult()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.value = body()
            done.signal()
        }
        thread.stackSize = 16 * 1024 * 1024
        thread.start()
        done.wait()
        return result.value
    }

    private static func isUUID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }

    /// Binary names are image names like `Vivid` or `libsystem_kernel.dylib`.
    /// Anything with characters outside that shape is replaced.
    static func binaryNameToken(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._+- "))
        guard !value.isEmpty, value.count <= 128,
              value.unicodeScalars.allSatisfy(allowed.contains) else { return "[redacted]" }
        return value
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        // Addresses can exceed Int64 on paper; drop rather than wrap.
        let unsigned = number.uint64Value
        guard unsigned <= UInt64(Int.max) else { return nil }
        return Int(unsigned)
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
#endif
