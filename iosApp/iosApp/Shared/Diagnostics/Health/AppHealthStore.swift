#if os(iOS) || os(tvOS)
import Foundation

/// Keeps health reports on this device, capped by count, size and age.
///
/// There is no upload path. Reports leave the device only through the share
/// action in Settings, and Delete All removes every file.
final class AppHealthStore: Sendable {
    struct Limits: Sendable, Equatable {
        let maxReports: Int
        let maxBytes: Int
        let maxAge: TimeInterval
        /// App errors have their own small cap on top of the overall one.
        var maxAppErrors = 5

        #if os(tvOS)
        // tvOS gives apps very little guaranteed local storage, and these
        // files live in Caches, which the system may purge.
        static let platformDefault = Limits(maxReports: 20, maxBytes: 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        #else
        static let platformDefault = Limits(maxReports: 20, maxBytes: 2 * 1024 * 1024, maxAge: 14 * 24 * 60 * 60)
        #endif
    }

    static let didChange = Notification.Name("vividAppHealthReportsChanged")

    static let shared = AppHealthStore(directory: defaultDirectory, limits: .platformDefault)

    static var defaultDirectory: URL {
        #if os(tvOS)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return base.appendingPathComponent("HealthReports", isDirectory: true)
    }

    /// Repeats of the same issue within this window update one report.
    static let repeatWindow: TimeInterval = 24 * 60 * 60

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private let directory: URL
    private let limits: Limits
    private let lock = NSLock()
    private let now: @Sendable () -> Date

    init(directory: URL, limits: Limits, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.limits = limits
        self.now = now
    }

    // MARK: - Reports

    /// Stores a report unless one with the same ID is already kept. A repeat
    /// of a problem already kept is counted on that report instead. Returns
    /// whether a new report was added.
    @discardableResult
    func add(_ report: AppHealthReport) -> Bool {
        let outcome: AddOutcome = lock.withLock {
            guard prepareDirectory() else { return .unchanged }
            if Self.countsRepeats(report), let existing = repeatTarget(for: report), existing.report.id != report.id {
                // The same problem again: count it on the report already kept
                // rather than listing it once per launch.
                guard write(existing.report.repeated(by: report), to: existing.url) else { return .unchanged }
                // A repeat can bring a freeze's stack, so the report grew.
                prune()
                return .counted(id: existing.report.id)
            }
            let url = fileURL(for: report.id)
            guard !FileManager.default.fileExists(atPath: url.path),
                  !isStoredMetricKitDiagnostic(report),
                  write(report, to: url) else { return .unchanged }
            prune()
            return FileManager.default.fileExists(atPath: url.path) ? .added : .unchanged
        }
        switch outcome {
        case .added:
            notifyChange()
            return true
        case .counted(let id):
            // A repeat after the report was sent hasn't been sent itself, so the
            // report counts as new again instead of still showing Sent.
            AppHealthSendState.markUnsent(id: id)
            notifyChange()
            return false
        case .unchanged:
            return false
        }
    }

    private enum AddOutcome {
        case added
        case counted(id: String)
        case unchanged
    }

    /// Problems that can recur on every launch or playback. Crashes, exits
    /// and MetricKit reports stay separate, since each carries its own
    /// details worth keeping.
    static func countsRepeats(_ report: AppHealthReport) -> Bool {
        switch report.kind {
        case .appError, .playbackFailure, .downloadFailure:
            return true
        case .hang:
            return report.source == .watchdog
        default:
            return false
        }
    }

    /// Folds a MetricKit crash into the report the crash capture already made
    /// for the same process. A replay is handled too, so the subscriber
    /// skips its fallback add without notifying observers again.
    func merge(metricKitCrash incoming: AppHealthReport, pid: Int) -> Bool {
        enum Outcome { case merged, replay, unmatched }
        let outcome: Outcome = lock.withLock {
            let matches = loadAll().filter {
                $0.report.source == .exitMarker && $0.report.details["pid"] == .int(pid)
                    && ($0.report.kind == .crash || $0.report.kind == .unexpectedExit)
            }
            if matches.contains(where: { $0.report.containsMetricKitCrash(incoming) }) { return .replay }
            guard let match = matches.first(where: { $0.report.callStackTree == nil }),
                  write(match.report.merging(metricKit: incoming), to: match.url) else { return .unmatched }
            return .merged
        }
        if outcome == .merged { notifyChange() }
        return outcome != .unmatched
    }

    /// Kept reports, newest first.
    func reports() -> [AppHealthReport] {
        lock.withLock {
            prune()
            return loadAll().map(\.report)
        }
    }

    func removeAll() {
        lock.withLock {
            try? FileManager.default.removeItem(at: directory)
        }
        notifyChange()
    }

    /// The file that is sent, in the same form the detail screen shows.
    func exportData(_ reports: [AppHealthReport], note: String? = nil) -> Data {
        let export = AppHealthExport(
            format: AppHealthReport.formatVersion,
            exportedAt: now(),
            reports: reports.map(AppHealthExport.Entry.init),
            note: note
        )
        return (try? Self.encoder.encode(export)) ?? Data()
    }

    // MARK: - Files

    private struct StoredReport {
        let url: URL
        let size: Int
        let report: AppHealthReport

        /// Every report read from disk comes through here, so one saved by an
        /// earlier version is shown, exported and counted without the direct
        /// connection key's fingerprint.
        init(url: URL, size: Int, report: AppHealthReport) {
            self.url = url
            self.size = size
            self.report = report.withoutDirectKeyFingerprint
        }
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent(id).appendingPathExtension("json")
    }

    /// Whether the report was written in full.
    private func write(_ report: AppHealthReport, to url: URL) -> Bool {
        guard let data = try? Self.encoder.encode(report) else { return false }
        return (try? data.write(to: url, options: [.atomic])) != nil
    }

    private func prepareDirectory() -> Bool {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: directory.path) else { return true }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }
        #if os(iOS)
        // Reports describe this device only; keep them out of backups.
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
        return true
    }

    /// The kept report for the same issue, first seen within the repeat
    /// window. Caller holds `lock`.
    private func repeatTarget(for report: AppHealthReport) -> StoredReport? {
        let issueID = report.issueID
        return loadAll().first {
            $0.report.issueID == issueID
                && $0.report.source == report.source
                && report.recordedAt.timeIntervalSince($0.report.recordedAt) < Self.repeatWindow
        }
    }

    /// Newest first. Unreadable files are removed rather than kept forever.
    private func loadAll() -> [StoredReport] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var stored: [StoredReport] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            if Self.mayHaveNestedCallStack(data) {
                switch Self.readNestedCallStackReport(data) {
                case .flattened(let report):
                    // Rewritten in the flat form so it is converted only
                    // once. If the write fails (a full disk), the original
                    // file is kept and converted again next time.
                    let size = write(report, to: url)
                        ? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? data.count
                        : data.count
                    stored.append(StoredReport(url: url, size: size, report: report))
                    continue
                case .unreadable:
                    // Never handed to the decoder below, which would recurse
                    // once per level of a nested stack.
                    try? FileManager.default.removeItem(at: url)
                    continue
                case .notNested:
                    break
                }
            }
            guard let report = try? Self.decoder.decode(AppHealthReport.self, from: data) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            stored.append(StoredReport(url: url, size: data.count, report: report))
        }
        return stored.sorted { $0.report.recordedAt > $1.report.recordedAt }
    }

    // MARK: - Nested call stacks from earlier builds

    /// Earlier builds stored MetricKit call stacks nested one JSON level per
    /// frame, and decoding a deep one recursed far enough to overflow a
    /// background thread's stack. Those reports are read with
    /// `JSONSerialization`, which only builds Foundation objects, and their
    /// stack is flattened before anything is decoded into Swift types.
    ///
    /// A quick check on the raw bytes. A flat report can match too, when a
    /// text field holds the key's name, so `decodeNestedCallStackReport`
    /// confirms it.
    static func mayHaveNestedCallStack(_ data: Data) -> Bool {
        data.range(of: Data("\"\(MetricKitReportSummariser.legacyFramesKey)\"".utf8)) != nil
    }

    /// What a file that names the old key holds.
    enum NestedCallStackReading {
        /// A report from an earlier build, with its stack now flat.
        case flattened(AppHealthReport)
        /// No stack in it is nested, so it decodes as usual.
        case notNested
        /// It can't be parsed without recursion, as when it is nested past
        /// what `JSONSerialization` takes, or its stack is nested and the
        /// rest of it doesn't decode. Either way it must not reach
        /// `JSONDecoder`, which would recurse through the nested stack.
        case unreadable
    }

    static func readNestedCallStackReport(_ data: Data) -> NestedCallStackReading {
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unreadable }
        guard let nestedTree = object["callStackTree"] as? [String: Any],
              let stacks = nestedTree["callStacks"] as? [[String: Any]],
              stacks.contains(where: { $0[MetricKitReportSummariser.legacyFramesKey] != nil }) else { return .notNested }
        object.removeValue(forKey: "callStackTree")
        let tree = MetricKitReportSummariser.allowListedCallStackTree(nestedTree, fromEarlierBuild: true)
        guard JSONSerialization.isValidJSONObject(object),
              let shallow = try? JSONSerialization.data(withJSONObject: object),
              let report = try? decoder.decode(AppHealthReport.self, from: shallow) else { return .unreadable }
        return .flattened(report.flatteningNestedCallStack(to: tree))
    }

    /// The report with its stack flattened, or nil when no stack in it is
    /// nested or it can't be read.
    static func decodeNestedCallStackReport(_ data: Data) -> AppHealthReport? {
        if case .flattened(let report) = readNestedCallStackReport(data) { return report }
        return nil
    }

    /// Whether an earlier build already kept this MetricKit diagnostic.
    /// Report IDs come from the call stack's stored form, so a payload
    /// MetricKit hands over again after the stack form changed gets a new ID.
    /// The ID the earlier build would have given it is worked out instead,
    /// only while a flattened report is kept, and matched against those
    /// reports alone. A payload that can't be matched exactly is kept.
    /// Caller holds `lock`.
    private func isStoredMetricKitDiagnostic(_ report: AppHealthReport) -> Bool {
        guard report.source == .metricKit else { return false }
        let flattened = loadAll().filter { $0.report.flattenedFromNestedStack == true }
        guard !flattened.isEmpty, let earlierID = MetricKitReportSummariser.earlierBuildID(of: report) else { return false }
        return flattened.contains { $0.report.isEarlierBuildCopy(ofPayloadWithID: earlierID) }
    }

    /// Drops reports past the age limit and app errors beyond their cap, then,
    /// while over the count or byte limit, the oldest report of the lowest
    /// retention priority. Caller holds `lock`.
    private func prune() {
        let cutoff = now().addingTimeInterval(-limits.maxAge)
        var kept: [StoredReport] = []
        var appErrors = 0
        for stored in loadAll() {
            var fits = stored.report.recordedAt >= cutoff
            if fits, stored.report.kind == .appError {
                appErrors += 1
                fits = appErrors <= limits.maxAppErrors
            }
            if fits {
                kept.append(stored)
            } else {
                try? FileManager.default.removeItem(at: stored.url)
            }
        }
        var bytes = kept.reduce(0) { $0 + $1.size }
        while kept.count > limits.maxReports || bytes > limits.maxBytes {
            // `kept` is newest first, so the last match is the oldest.
            guard let lowest = kept.map(\.report.kind.retentionPriority).min(),
                  let index = kept.lastIndex(where: { $0.report.kind.retentionPriority == lowest }) else { break }
            let removed = kept.remove(at: index)
            bytes -= removed.size
            try? FileManager.default.removeItem(at: removed.url)
        }
    }

    private func notifyChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
}

/// The file sent to Vivid: the chosen reports, and the tester's note.
struct AppHealthExport: Codable {
    /// One report as sent: its plain title and issue ID alongside the data.
    struct Entry: Codable {
        let issueID: String
        let title: String
        let report: AppHealthReport

        init(_ report: AppHealthReport) {
            self.issueID = report.issueID
            self.title = report.groupSummary
            self.report = report.withoutStoreMarkers
        }
    }

    let format: Int
    let exportedAt: Date
    let reports: [Entry]
    /// The tester's own "What happened?" text, when they wrote one.
    var note: String? = nil
}
#endif
