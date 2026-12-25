#if os(tvOS)
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Settings → Diagnostics on Apple TV. Lists the reports kept on this Apple
/// TV, shows each one, and sends them to Vivid's diagnostics service when the
/// person chooses to. A QR code with a short summary remains as a fallback.
struct TVDiagnosticsSettingsPane: View {
    @State private var reports: [AppHealthReport] = []
    @State private var sentIDs: Set<String> = []
    @State private var loaded = false
    @State private var showsDeleteConfirm = false
    @State private var latestPlayback: PlaybackSessionReport?
    @State private var reloadGeneration = 0

    private var groups: [AppHealthReportGroup] { AppHealthReportGroup.grouping(reports) }
    private var unsent: [AppHealthReport] { AppHealthSendState.unsent(in: reports, sentIDs: sentIDs) }
    /// New reports only, or everything again once all have been sent.
    private var toSend: [AppHealthReport] { unsent.isEmpty ? reports : unsent }
    /// With no rows on the page its text takes focus, so Back has somewhere
    /// to start from.
    private var hasNoRows: Bool { loaded && latestPlayback == nil && reports.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(12)) {
            TVSettingsSectionHeader("LATEST PLAYBACK")
            if let latestPlayback {
                TVSettingsGroup {
                    NavigationLink { TVLatestPlaybackPage(report: latestPlayback) } label: {
                        TVSettingsValueLabel(
                            title: Text("Latest Playback"),
                            subtitle: Text(([latestPlayback.startedAt.formatted(date: .abbreviated, time: .shortened)]
                                     + (latestPlayback.headline.isEmpty ? [] : [latestPlayback.headline]))
                                .joined(separator: " · ")), link: true)
                        .tvSettingsControl("Latest Playback", detail: "Details of the last thing you played.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
            } else {
                TVSettingsFooter("No playback recorded yet.")
            }
            TVSettingsFooter("If playback looked choppy, the sound dropped out or something didn't look right, send the latest session so Vivid can see what happened. Only the most recent play is kept.")
            TVSettingsSectionHeader("REPORTS")
            if reports.isEmpty {
                TVSettingsFooter(loaded ? "No reports." : "Loading…")
                    .focusable(hasNoRows)
                    .focusEffectDisabled()
            } else {
                TVSettingsGroup {
                    ForEach(groups) { group in
                        NavigationLink { TVDiagnosticsGroupPage(group: group, reports: $reports, sentIDs: $sentIDs) } label: {
                            TVSettingsValueLabel(title: Text(verbatim: group.displaySummary),
                                                 subtitle: Text(verbatim: groupDetail(group)), link: true)
                        }
                        .buttonStyle(TVSettingsPaneRowStyle())
                    }
                }
            }
            TVSettingsFooter("Reports stay on this Apple TV for up to 14 days and are never uploaded automatically. They contain no titles, account details or server addresses.")
            if !reports.isEmpty {
                TVSettingsGroup {
                    NavigationLink { TVDiagnosticsSendPage(reports: toSend) } label: {
                        TVSettingsValueLabel(title: Text("Send to Vivid"), subtitle: Text(unsent.isEmpty
                            ? "All reports have been sent. Send them again to \(VividAbout.diagnosticsEmail)."
                            : "Send \(unsent.count) new reports to \(VividAbout.diagnosticsEmail)."), link: true)
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    Button { showsDeleteConfirm = true } label: {
                        Text("Delete All Reports").font(.tvSettings(26, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .tvSettingsControl("Delete All Reports", detail: nil)
                    }
                    .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                }
                .padding(.top, 15)
            }
        }
        .tvSystemAlert("Delete All Reports?", isPresented: $showsDeleteConfirm,
                       message: "Remove every diagnostics report from this Apple TV?",
                       buttons: [
                           .destructive("Delete All Reports") {
                               Task.detached(priority: .userInitiated) {
                                   AppHealthSendState.clear()
                                   AppHealthStore.shared.removeAll()
                               }
                           },
                           .cancel("Cancel"),
                       ])
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            Task { await reload() }
        }
        .onAppear { latestPlayback = PlaybackSessionRecorder.shared.latest() }
        .onReceive(NotificationCenter.default.publisher(for: PlaybackSessionRecorder.didChange)) { _ in
            latestPlayback = PlaybackSessionRecorder.shared.latest()
        }
    }

    private func groupDetail(_ group: AppHealthReportGroup) -> String {
        let latest = group.latest.lastOccurredAt.formatted(date: .abbreviated, time: .shortened)
        var parts = [String(localized: "\(group.reports.count) reports"), latest, group.latest.issueID]
        if group.reports.allSatisfy({ sentIDs.contains($0.id) }) { parts.append(String(localized: "Sent")) }
        return parts.joined(separator: " · ")
    }

    /// Reloads can overlap (on appear and after every store change); only the
    /// latest may publish, so an older load can't bring back deleted reports.
    private func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        let (loadedReports, loadedSentIDs) = await Task.detached(priority: .userInitiated) {
            (AppHealthStore.shared.reports(), AppHealthSendState.sentIDs())
        }.value
        guard generation == reloadGeneration else { return }
        reports = loadedReports
        sentIDs = loadedSentIDs
        loaded = true
    }
}

private func reportStatus(_ sent: Bool) -> String {
    sent ? String(localized: "Sent") : String(localized: "Not sent")
}

private struct TVDiagnosticsGroupPage: View {
    let group: AppHealthReportGroup
    @Binding var reports: [AppHealthReport]
    @Binding var sentIDs: Set<String>

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                TVSettingsPageHeader(title: group.displaySummary)
                if let current = AppHealthReportGroup.grouping(reports).first(where: { $0.id == group.id }) {
                    TVSettingsGroup {
                        ForEach(current.reports) { report in
                            NavigationLink {
                                TVDiagnosticsReportPage(reportID: report.id, reports: $reports, sentIDs: $sentIDs)
                            } label: {
                                let date = report.recordedAt.formatted(date: .abbreviated, time: .shortened)
                                let status = reportStatus(sentIDs.contains(report.id))
                                TVSettingsValueLabel(title: Text(verbatim: date),
                                                     subtitle: Text(verbatim: "\(report.issueID) · \(status)"), link: true)
                            }
                            .buttonStyle(TVSettingsPaneRowStyle())
                        }
                    }
                } else {
                    TVSettingsFooter("No reports.")
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.horizontal, 30).padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}

/// Display the same redacted entry the exporter sends. Break it into
/// readable blocks so the remote can scroll through long event lists.
private struct TVDiagnosticsReportPage: View {
    let reportID: String
    @Binding var reports: [AppHealthReport]
    @Binding var sentIDs: Set<String>
    @FocusState private var focusedSection: Int?
    @State private var blocks: [String] = []

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                if let report = reports.first(where: { $0.id == reportID }) {
                    TVSettingsPageHeader(title: report.displaySummary)
                    TVSettingsGroup {
                        TVSettingsInfoRow(title: "Recorded", value: report.recordedAt.formatted(date: .abbreviated, time: .shortened))
                        TVSettingsInfoRow(title: "Issue", value: report.issueID)
                        TVSettingsInfoRow(title: "Status", value: reportStatus(sentIDs.contains(report.id)))
                    }
                    TVSettingsSectionHeader("SENT CONTENT")
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(blocks.indices, id: \.self) { index in
                            TVDiagnosticsReadingSection(index: index, title: "", lines: [blocks[index]],
                                                        focusedSection: $focusedSection)
                        }
                    }
                    .background(TVSettingsPalette.groupFill, in: RoundedRectangle(cornerRadius: 38))
                    .task(id: report) {
                        let content = await Task.detached(priority: .userInitiated) { Self.content(report) }.value
                        if !Task.isCancelled { blocks = content }
                    }
                    TVSettingsFooter("This is exactly what is sent. It has no titles, account details or server addresses.")
                } else {
                    TVSettingsPageHeader(title: "Report")
                    TVSettingsFooter("No reports.")
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.horizontal, 30).padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
        .defaultFocus($focusedSection, 0)
    }

    private nonisolated static func content(_ report: AppHealthReport) -> [String] {
        guard let data = try? AppHealthStore.encoder.encode(AppHealthExport.Entry(report)) else { return [] }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        return stride(from: 0, to: lines.count, by: 8).map { start in
            lines[start..<min(start + 8, lines.count)].joined(separator: "\n")
        }
    }
}

/// One block of a reading page. Each is focusable so the remote can scroll
/// the page, following the Privacy Policy page.
private struct TVDiagnosticsReadingSection: View {
    let index: Int
    let title: String
    let lines: [String]
    var focusedSection: FocusState<Int?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(10)) {
            if !title.isEmpty { Text(title).font(.tvSettings(27, weight: .semibold)) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.tvSettings(20, design: .monospaced)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(TVSettingsLayout.scaled(18))
        .overlay {
            RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(14))
                .strokeBorder(.white.opacity(focusedSection.wrappedValue == index ? 0.85 : 0), lineWidth: 2)
        }
        .focusable()
        .focused(focusedSection, equals: index)
        .focusEffectDisabled()
        .accessibilityElement(children: .combine)
    }
}

/// The latest playback session as a reading page: summary, the minutes
/// that had problems, and what couldn't be measured.
private struct TVLatestPlaybackPage: View {
    let report: PlaybackSessionReport
    @FocusState private var focusedSection: Int?
    @FocusState private var sendFocused: Bool
    @State private var status: DiagnosticsSendStatus = .idle
    @State private var note = ""

    private var videoSummary: String {
        let video = [report.media.videoCodec?.uppercased(), report.media.height.map { "\($0)p" },
                     report.media.sourceDynamicRange.map(PlaybackSessionReport.dynamicRangeLabel)]
            .compactMap { $0 }.joined(separator: " · ")
        return video.isEmpty ? String(localized: "Not measured") : video
    }

    private var audioSummary: String {
        let audio = [report.media.audioCodec?.uppercased(),
                     report.media.audioSourceChannels.map { String(localized: "\($0) ch") }]
            .compactMap { $0 }.joined(separator: " · ")
        return audio.isEmpty ? String(localized: "Not measured") : audio
    }

    private var sections: [(title: String, lines: [String])] {
        var sections: [(String, [String])] = [
            (String(localized: "Summary"), report.summaryRows.map { "\($0.label): \($0.value)" }),
            (String(localized: "App"), [String(localized: "\(report.app.version) (\(report.app.build)) on \(report.app.os), \(report.app.device)")]),
        ]
        // Every minute carries a memory reading; the summary covers those, so
        // this list stays on the minutes that had a problem.
        let minutes = report.timeline.filter { !$0.isQuiet }.map { minute -> String in
            var parts: [String] = []
            if minute.droppedFrames > 0 { parts.append(String(localized: "\(minute.droppedFrames) dropped")) }
            if minute.decoderDroppedFrames > 0 { parts.append(String(localized: "\(minute.decoderDroppedFrames) decoder dropped")) }
            if minute.delayedFrames > 0 { parts.append(String(localized: "\(minute.delayedFrames) late")) }
            if let sync = minute.maxAvSyncMs, sync > 100 { parts.append(String(localized: "A/V sync \(Int(sync)) ms")) }
            if minute.rebufferSeconds > 0 { parts.append(String(localized: "rebuffering \(Int(minute.rebufferSeconds)) s")) }
            if minute.stallSeconds > 0 { parts.append(String(localized: "stalled \(Int(minute.stallSeconds)) s")) }
            for (fault, count) in minute.faults.sorted(by: { $0.key < $1.key }) { parts.append("\(fault) ×\(count)") }
            if let memory = minute.memoryMB { parts.append(String(localized: "memory \(memory) MB")) }
            let problems = parts.joined(separator: ", ")
            return String(localized: "Minute \(minute.minute): \(problems)")
        }
        stride(from: 0, to: minutes.count, by: 8).forEach { start in
            sections.append((start == 0 ? String(localized: "When it happened") : String(localized: "When it happened (continued)"),
                             Array(minutes[start..<min(start + 8, minutes.count)])))
        }
        return sections
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(20)) {
                TVSettingsPageHeader(title: "Latest Playback")
                TVSettingsSectionHeader("SUMMARY", topInset: 0)
                TVSettingsGroup {
                    TVSettingsInfoRow(title: "Played", value: report.startedAt.formatted(date: .abbreviated, time: .shortened))
                    TVSettingsInfoRow(title: "Method", value: report.setup.playMethod ?? String(localized: "Not measured"))
                    TVSettingsInfoRow(title: "Video", value: videoSummary)
                    TVSettingsInfoRow(title: "Audio", value: audioSummary)
                    TVSettingsInfoRow(title: "Stalls", value: report.totals.stalls == 0
                                      ? String(localized: "None") : report.totals.stalls.formatted())
                }
                TVSettingsFooter("Reports contain no titles, account details or server addresses.")
                TVSettingsGroup {
                    TVDiagnosticsNoteRow(text: $note)
                    TVDiagnosticsSendRow(title: "Send Latest Playback", status: status, action: send)
                        .focused($sendFocused)
                }
                TVSettingsFooter("Sends this session to Vivid, where it's emailed to \(VividAbout.diagnosticsEmail) and kept for 30 days. It contains no titles, account details or server addresses. Anything you write in the note is sent as written, so leave out passwords and server addresses.")
                ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                    TVDiagnosticsReadingSection(index: index, title: section.title, lines: section.lines,
                                                focusedSection: $focusedSection)
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.horizontal, TVSettingsLayout.scaled(24)).padding(.vertical, TVSettingsLayout.scaled(48))
            .frame(maxWidth: .infinity)
        }
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
        .defaultFocus($sendFocused, true)
    }

    private func send() {
        var sent = report
        sent.note = DiagnosticsNote.cleaned(note)
        guard !status.isSending, let data = PlaybackSessionRecorder.encode(sent) else { return }
        status = .sending
        Task {
            do {
                status = .sent(reference: try await DiagnosticsUploader.send(data, kind: .playback))
            } catch {
                status = .failed(error as? DiagnosticsUploader.Failure ?? .unavailable)
            }
        }
    }
}

/// The optional "What happened?" note, sent with the report. Kept in the
/// page's state so the system text entry screen can't clear it.
private struct TVDiagnosticsNoteRow: View {
    @Binding var text: String

    var body: some View {
        TVSettingsInlineField(title: "What happened?", detail: "Optional. Describe what you saw, in a sentence or two.") {
            TextField("Optional", text: $text)
                .onChange(of: text) { _, new in
                    let limited = DiagnosticsNote.limited(new)
                    if limited != new { text = limited }
                }
        }
    }
}

/// A send row whose detail shows progress and the result.
private struct TVDiagnosticsSendRow: View {
    private let title: Text
    let status: DiagnosticsSendStatus
    let action: () -> Void

    init(title: LocalizedStringKey, status: DiagnosticsSendStatus, action: @escaping () -> Void) {
        self.title = Text(title)
        self.status = status
        self.action = action
    }

    /// Shown verbatim. Disfavoured so literals take the localised init, as with `Text`.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, status: DiagnosticsSendStatus, action: @escaping () -> Void) {
        self.title = Text(title)
        self.status = status
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            TVSettingsRowLabel(title: retryable ? Text("Try Again") : title, detail: status.detail.map { Text($0) })
        }
        // Stays enabled while sending: a disabled control can't hold focus on
        // tvOS, so focus would jump away. The send actions ignore repeats.
        .buttonStyle(TVSettingsPaneRowStyle())
    }

    private var retryable: Bool { if case .failed(let failure) = status { return failure.canRetry } else { return false } }
}

/// What will be sent, the Send button, and the QR code as a fallback.
private struct TVDiagnosticsSendPage: View {
    /// Fixed when the page opens, so marking them sent can't swap the list.
    @State private var reports: [AppHealthReport]
    @State private var status: DiagnosticsSendStatus = .idle
    @State private var note = ""
    @FocusState private var sendFocused: Bool

    init(reports: [AppHealthReport]) { _reports = State(initialValue: reports) }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(20)) {
                TVSettingsPageHeader(title: "Send to Vivid")
                TVSettingsFooter("\(reports.count) reports")
                TVSettingsGroup {
                    TVDiagnosticsNoteRow(text: $note)
                    TVDiagnosticsSendRow(title: "Send", status: status, action: send)
                        .focused($sendFocused)
                    NavigationLink { TVDiagnosticsQRPage(reports: reports) } label: {
                        TVSettingsValueLabel(title: Text("Show QR Code"),
                                             subtitle: Text("Scan with your phone to email a short summary instead."))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
                TVSettingsFooter("Sends these reports to Vivid, where they're emailed to \(VividAbout.diagnosticsEmail) and kept for 30 days. Open a report in Diagnostics to see exactly what it contains. Anything you write in the note is sent as written, so leave out passwords and server addresses.")
                TVSettingsSectionHeader("WHAT IS SENT")
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    ForEach(AppHealthReportGroup.grouping(reports)) { group in
                        Text(TVDiagnosticsQRCode.summaryLine(for: group))
                            .font(.tvSettings(20, design: .monospaced)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .padding(.horizontal, TVSettingsLayout.scaled(24)).padding(.vertical, TVSettingsLayout.scaled(48))
            .frame(maxWidth: .infinity)
        }
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
        .defaultFocus($sendFocused, true)
    }

    private func send() {
        guard !status.isSending, !reports.isEmpty else { return }
        status = .sending
        let reports = reports
        let note = DiagnosticsNote.cleaned(note)
        Task {
            let data = await Task.detached(priority: .userInitiated) { AppHealthStore.shared.exportData(reports, note: note) }.value
            do {
                let reference = try await DiagnosticsUploader.send(data, kind: .problems)
                AppHealthSendState.markSent(reports)
                status = .sent(reference: reference)
            } catch {
                status = .failed(error as? DiagnosticsUploader.Failure ?? .unavailable)
            }
        }
    }
}

private struct TVDiagnosticsQRPage: View {
    let reports: [AppHealthReport]

    var body: some View {
        let code = TVDiagnosticsQRCode.make(for: reports)
        VStack(spacing: TVSettingsLayout.scaled(28)) {
            Text("Send by QR Code").font(.tvSettings(42, weight: .bold, design: .rounded))
            if let image = code.image {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                    .frame(width: TVSettingsLayout.scaled(420), height: TVSettingsLayout.scaled(420)).padding(TVSettingsLayout.scaled(24))
                    .background(.white, in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(20)))
                    .accessibilityLabel("Scan to email a diagnostics summary to Vivid")
            }
            Text("Scan with your phone to open an email with a summary of these reports. Review it before sending.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: TVSettingsLayout.scaled(900))
            if code.omittedGroups > 0 {
                Text("\(code.omittedGroups) older problems didn’t fit in the code.")
                    .font(.tvSettings(20)).foregroundStyle(.secondary)
            }
            Text(VividAbout.diagnosticsEmail)
        }
        // Nothing here is a control, and Back needs something in focus.
        .focusable()
        .focusEffectDisabled()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}

/// A `mailto:` link small enough for a scannable QR code, summarising each
/// group of reports in one line.
enum TVDiagnosticsQRCode {
    /// Low error correction holds about 2.9 KB; stay well under it so the
    /// code stays scannable from across a room.
    static let maxURLBytes = 1_800

    struct Result {
        let image: UIImage?
        let omittedGroups: Int
    }

    static func make(for reports: [AppHealthReport]) -> Result {
        let (url, omitted) = mailURL(for: reports)
        guard let url else { return Result(image: nil, omittedGroups: omitted) }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else {
            return Result(image: nil, omittedGroups: omitted)
        }
        return Result(image: UIImage(cgImage: cgImage), omittedGroups: omitted)
    }

    /// The most recent app events added for each problem when they fit.
    static let maxEventLines = 12

    /// Each problem gets its summary line and a line of facts (what was
    /// happening, memory use, cause). Whatever room is left goes to the
    /// app events that led up to the newest problems, latest events first.
    static func mailURL(for reports: [AppHealthReport]) -> (URL?, omitted: Int) {
        let groups = AppHealthReportGroup.grouping(reports)
        let app = AppHealthAppInfo.current
        let header = "Vivid diagnostics from Apple TV\nApp \(app.version) (\(app.build)) · \(app.os) · \(app.device)\n"
        func url(_ blocks: [[String]]) -> URL? {
            VividAbout.mailURL(
                subject: "Vivid Diagnostics",
                message: header + blocks.map { $0.joined(separator: "\n") }.joined(separator: "\n\n"),
                to: VividAbout.diagnosticsEmail
            )
        }
        func fits(_ blocks: [[String]]) -> Bool {
            url(blocks).map { $0.absoluteString.utf8.count <= maxURLBytes } ?? false
        }

        var blocks: [[String]] = []
        for group in groups {
            let summary = summaryLine(for: group)
            let facts = factsLine(for: group.latest)
            if let facts, fits(blocks + [[summary, facts]]) {
                blocks.append([summary, facts])
            } else if fits(blocks + [[summary]]) {
                blocks.append([summary])
            } else {
                break
            }
        }
        for (index, group) in groups.prefix(blocks.count).enumerated() {
            let events = Array((group.latest.recentEvents ?? []).suffix(maxEventLines))
            guard !events.isEmpty else { continue }
            var count = 0
            while count < events.count {
                var candidate = blocks
                candidate[index] = blocks[index] + ["Events:"] + events.suffix(count + 1)
                guard fits(candidate) else { break }
                count += 1
            }
            if count > 0 { blocks[index] += ["Events:"] + events.suffix(count) }
        }
        return (url(blocks), groups.count - blocks.count)
    }

    static func summaryLine(for group: AppHealthReportGroup) -> String {
        let date = group.latest.lastOccurredAt.formatted(.iso8601.year().month().day())
        return [group.latest.issueID, group.summary, group.latest.technicalCode, "x\(group.occurrenceCount)", date]
            .compactMap { $0 }
            .joined(separator: " | ")
    }

    /// The report's context and details as compact `key=value` pairs, without
    /// the process ID and timestamps that only matter on the device.
    static func factsLine(for report: AppHealthReport) -> String? {
        let skipped: Set<String> = ["pid", "session_started"]
        let values = (report.context ?? [:]).merging(report.details) { context, _ in context }
        let pairs = values.keys.sorted().filter { !skipped.contains($0) }.compactMap { key -> String? in
            switch values[key] {
            case .string(let text): return "\(key)=\(text)"
            case .int(let number): return "\(key)=\(number)"
            case .double(let number): return "\(key)=\(number)"
            case .bool(let flag): return "\(key)=\(flag)"
            default: return nil
            }
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: " ")
    }
}
#endif
