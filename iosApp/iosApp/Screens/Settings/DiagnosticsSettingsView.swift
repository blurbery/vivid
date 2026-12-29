// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(iOS)
import MessageUI
import SwiftUI

private enum DiagnosticsDisplay {
    static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func status(sent: Bool) -> String {
        sent ? String(localized: "Sent") : String(localized: "Not sent")
    }
}

/// Settings → Diagnostics. Lists the crash, hang and exit reports kept on
/// this device, grouped by problem, shows exactly what is sent, and sends
/// them to Vivid only when the person chooses to.
struct DiagnosticsSettingsView: View {
    @State private var reports: [AppHealthReport] = []
    @State private var sentIDs: Set<String> = []
    @State private var shareURL: URL?
    @State private var loaded = false
    @State private var showsDeleteConfirm = false
    /// Reloads can overlap (on appear and after every store change); only the
    /// latest may publish its export file, and older ones remove their own.
    @State private var reloadGeneration = 0
    @State private var shareGeneration = 0
    @State private var latestPlayback: PlaybackSessionReport?
    @State private var note = ""

    private var groups: [AppHealthReportGroup] { AppHealthReportGroup.grouping(reports) }
    private var unsent: [AppHealthReport] { AppHealthSendState.unsent(in: reports, sentIDs: sentIDs) }
    /// New reports only, or everything again once all have been sent.
    private var toSend: [AppHealthReport] { unsent.isEmpty ? reports : unsent }

    var body: some View {
        List {
            SettingsPageHeader(title: "Diagnostics",
                               subtitle: "Playback, crash and problem reports kept on this device.",
                               systemImage: "stethoscope")
                .settingsPageHeaderRow()
            Group {
                latestPlaybackSection
                reportsSection
                if !reports.isEmpty {
                    sendSection
                    Section {
                        Button(role: .destructive) { showsDeleteConfirm = true } label: {
                            Text("Delete All Reports").frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .settingsFormRows()
        }
        .settingsFormChrome()
        .confirmationDialog("Delete All Reports?", isPresented: $showsDeleteConfirm, titleVisibility: .visible) {
            Button("Delete All Reports", role: .destructive) {
                Task.detached(priority: .userInitiated) {
                    AppHealthSendState.clear()
                    AppHealthStore.shared.removeAll()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove every diagnostics report from this \(HomeSettingsCopy.device)?")
        }
        .task { await reload() }
        .task(id: note) {
            // Share File carries the note too; rebuild it once typing pauses.
            guard loaded else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await rebuildShareFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: PlaybackSessionRecorder.didChange)) { _ in
            latestPlayback = PlaybackSessionRecorder.shared.latest()
        }
        .onAppear { latestPlayback = PlaybackSessionRecorder.shared.latest() }
        .onDisappear { DiagnosticsExportFile.remove(shareURL); shareURL = nil }
    }

    private var latestPlaybackSection: some View {
        Section {
            if let latestPlayback {
                NavigationLink { LatestPlaybackView(report: latestPlayback) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Send Latest Playback")
                            if !latestPlayback.headline.isEmpty {
                                Text(latestPlayback.headline)
                                    .font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Text(DiagnosticsDisplay.date.string(from: latestPlayback.startedAt))
                            .foregroundStyle(SettingsStagePalette.secondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(1)
                    }
                }
            } else {
                Text("No playback recorded yet").foregroundStyle(.secondary)
            }
        } header: { PhoneSettingsSectionHeader("Latest Playback") }
            footer: {
                Text("If playback looked choppy, the sound dropped out or something didn't look right, send the latest session so Vivid can see what happened. Only the most recent play is kept.")
            }
    }

    /// One row per problem, newest first.
    private var reportsSection: some View {
        Section {
            if reports.isEmpty {
                Text(loaded ? "No reports" : "Loading…").foregroundStyle(.secondary)
            } else {
                ForEach(groups) { group in
                    NavigationLink { DiagnosticsReportGroupView(group: group, reports: $reports) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.displaySummary)
                            Text(groupDetail(group)).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                        }
                    }
                }
            }
        } header: { PhoneSettingsSectionHeader("Reports") }
            footer: {
                Text("Reports stay on this \(HomeSettingsCopy.device) for up to 14 days and are never uploaded automatically. They contain no titles, account details or server addresses.")
            }
    }

    /// The note, Send and Other Options, all carrying the same reports.
    @ViewBuilder
    private var sendSection: some View {
        Section {
            DiagnosticsNoteField(text: $note)
            DiagnosticsSendButton(title: sendTitle, reports: toSend, note: DiagnosticsNote.cleaned(note))
        } footer: {
            Text("Sends the reports to Vivid, where they’re emailed to \(VividAbout.diagnosticsEmail) and kept for 30 days. Open a report to send it on its own. Anything you write in the note is sent as you wrote it.")
        }
        DiagnosticsOtherOptions(subject: "Vivid Diagnostics", shareURL: shareURL,
                                file: { [reports = toSend, note] in
                                    DiagnosticsExportFile.write(AppHealthStore.shared.exportData(reports, note: DiagnosticsNote.cleaned(note)))
                                },
                                onMailSent: { [reports = toSend] in AppHealthSendState.markSent(reports) })
    }

    private var sendTitle: String {
        unsent.isEmpty ? String(localized: "Send All Again") : String(localized: "Send \(unsent.count) New Reports")
    }

    private func groupDetail(_ group: AppHealthReportGroup) -> String {
        let latest = DiagnosticsDisplay.date.string(from: group.latest.lastOccurredAt)
        var parts = [String(localized: "\(group.reports.count) reports"), latest, group.latest.issueID]
        if group.reports.allSatisfy({ sentIDs.contains($0.id) }) { parts.append(String(localized: "Sent")) }
        return parts.joined(separator: " · ")
    }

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
        await rebuildShareFile()
    }

    /// Other Options shares exactly what the send button would, note included.
    private func rebuildShareFile() async {
        shareGeneration += 1
        let generation = shareGeneration
        let subset = toSend
        let cleanedNote = DiagnosticsNote.cleaned(note)
        let url = subset.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
            DiagnosticsExportFile.write(AppHealthStore.shared.exportData(subset, note: cleanedNote))
        }.value
        guard generation == shareGeneration else {
            DiagnosticsExportFile.remove(url)
            return
        }
        let previous = shareURL
        shareURL = url
        if previous != url { DiagnosticsExportFile.remove(previous) }
    }
}

private struct DiagnosticsReportGroupView: View {
    let group: AppHealthReportGroup
    @Binding var reports: [AppHealthReport]
    @State private var sentIDs: Set<String> = []

    var body: some View {
        List {
            SettingsPageHeader(title: group.displaySummary,
                               subtitle: [group.kind.title, group.latest.technicalCode, group.latest.issueID]
                                   .compactMap { $0 }.joined(separator: " · "),
                               systemImage: "doc.text")
                .settingsPageHeaderRow()
            Group {
                if let current = AppHealthReportGroup.grouping(reports).first(where: { $0.id == group.id }) {
                    Section {
                        ForEach(current.reports) { report in
                            NavigationLink { DiagnosticsReportDetailView(report: report, reports: $reports) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(DiagnosticsDisplay.date.string(from: report.recordedAt))
                                    Text("\(report.issueID) · \(DiagnosticsDisplay.status(sent: sentIDs.contains(report.id)))")
                                        .font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                                }
                            }
                        }
                    }
                    Section {
                        DiagnosticsSendButton(
                            title: current.reports.count == 1 ? "Send This Report" : "Send These Reports",
                            reports: current.reports
                        )
                    }
                } else {
                    Text("No reports").foregroundStyle(.secondary)
                }
            }
            .settingsFormRows()
        }
        .settingsFormChrome()
        .onAppear { sentIDs = AppHealthSendState.sentIDs() }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            sentIDs = AppHealthSendState.sentIDs()
        }
    }
}

private struct DiagnosticsReportDetailView: View {
    let report: AppHealthReport
    @Binding var reports: [AppHealthReport]
    @State private var sent = false

    var body: some View {
        List {
            if let current = reports.first(where: { $0.id == report.id }) {
                SettingsPageHeader(title: Text(current.displaySummary), subtitle: Text(verbatim: ""), systemImage: "doc.text")
                    .settingsPageHeaderRow()
                Group {
                    Section {
                        LabeledContent("Recorded", value: DiagnosticsDisplay.date.string(from: current.recordedAt))
                        LabeledContent("Issue", value: current.issueID)
                        LabeledContent("Status", value: DiagnosticsDisplay.status(sent: sent))
                    }
                    Section {
                        Text(verbatim: json(current)).font(.caption.monospaced()).textSelection(.enabled)
                    } header: { PhoneSettingsSectionHeader("Sent Content") }
                        footer: { Text("This is exactly what is sent. It has no titles, account details or server addresses.") }
                    Section {
                        DiagnosticsSendButton(title: "Send This Report", reports: [current])
                    }
                }
                .settingsFormRows()
            } else {
                SettingsPageHeader(title: "Report", subtitle: "", systemImage: "doc.text")
                    .settingsPageHeaderRow()
                Text("No reports").foregroundStyle(.secondary).settingsFormRows()
            }
        }
        .settingsFormChrome()
        .onAppear { sent = AppHealthSendState.sentIDs().contains(report.id) }
        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
            sent = AppHealthSendState.sentIDs().contains(report.id)
        }
    }

    private func json(_ current: AppHealthReport) -> String {
        (try? AppHealthStore.encoder.encode(AppHealthExport.Entry(current))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// The latest playback session: a readable summary, then the send actions,
/// then exactly what is sent.
private struct LatestPlaybackView: View {
    let report: PlaybackSessionReport
    @State private var shareURL: URL?
    @State private var status: DiagnosticsSendStatus = .idle
    @State private var note = ""
    /// The "Sent Content" text, refreshed shortly after typing pauses so a
    /// long record isn't re-encoded and laid out on every keystroke.
    @State private var json = ""

    var body: some View {
        List {
            SettingsPageHeader(title: Text("Latest Playback"),
                               subtitle: Text(report.startedAt.formatted(date: .abbreviated, time: .shortened)),
                               systemImage: "play.rectangle")
                .settingsPageHeaderRow()
            Group {
                Section {
                    ForEach(Array(report.summaryRows.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.label, value: row.value)
                    }
                } header: { PhoneSettingsSectionHeader("Summary") }
                    footer: { Text("Reports contain no titles, account details or server addresses.") }
                Section {
                    DiagnosticsNoteField(text: $note)
                    DiagnosticsSendRow(title: "Send Latest Playback", status: status, disabled: json.isEmpty, action: send)
                } footer: {
                    Text("Sends this session to Vivid, where it's emailed to \(VividAbout.diagnosticsEmail) and kept for 30 days. It contains no titles, account details or server addresses. Anything you write in the note is sent as written, so leave out passwords and server addresses.")
                }
                DiagnosticsOtherOptions(subject: "Vivid Playback Report", shareURL: shareURL,
                                        file: { [report, note] in
                                            Self.encoded(report, note: note).flatMap { DiagnosticsExportFile.write($0, name: "Vivid-Playback") }
                                        })
                Section {
                    Text(json).font(.caption.monospaced()).textSelection(.enabled)
                } header: { PhoneSettingsSectionHeader("Sent Content") }
                    footer: { Text("This is exactly what is sent.") }
            }
            .settingsFormRows()
        }
        .settingsFormChrome()
        .task(id: note) {
            if !json.isEmpty {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            }
            let data = Self.encoded(report, note: note)
            json = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            // Share File is the same bytes as Send, note included.
            let previous = shareURL
            shareURL = data.flatMap { DiagnosticsExportFile.write($0, name: "Vivid-Playback") }
            DiagnosticsExportFile.remove(previous)
        }
        .onDisappear { DiagnosticsExportFile.remove(shareURL); shareURL = nil }
    }

    /// Exactly what is sent: the record, plus the note when there is one.
    private static func encoded(_ report: PlaybackSessionReport, note: String) -> Data? {
        var sent = report
        sent.note = DiagnosticsNote.cleaned(note)
        return PlaybackSessionRecorder.encode(sent)
    }

    private func send() {
        guard !status.isSending, let data = Self.encoded(report, note: note) else { return }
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

/// Sends the given reports to Vivid and marks them sent only when the
/// diagnostics service confirms it has them.
private struct DiagnosticsSendButton: View {
    private let title: Text
    let reports: [AppHealthReport]
    var note: String? = nil
    @State private var status: DiagnosticsSendStatus = .idle

    init(title: LocalizedStringKey, reports: [AppHealthReport], note: String? = nil) {
        self.title = Text(title)
        self.reports = reports
        self.note = note
    }

    /// Shown verbatim. Disfavoured so literals take the localised init, as with `Text`.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, reports: [AppHealthReport], note: String? = nil) {
        self.title = Text(title)
        self.reports = reports
        self.note = note
    }

    var body: some View {
        DiagnosticsSendRow(title: title, status: status, disabled: reports.isEmpty, action: send)
            // A finished result describes what was sent. It goes once there's
            // something new and unsent, or the note changes. The refresh after
            // a successful send only adds reports that are already sent, so the
            // reference stays to quote. A send in flight keeps its status and
            // its guard until it finishes.
            .onChange(of: reports) { _, new in
                if !AppHealthSendState.unsent(in: new).isEmpty { clearFinishedStatus() }
            }
            .onChange(of: note) { clearFinishedStatus() }
    }

    private func clearFinishedStatus() {
        if !status.isSending { status = .idle }
    }

    private func send() {
        guard !reports.isEmpty, !status.isSending else { return }
        status = .sending
        let reports = reports
        let note = note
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

/// The optional "What happened?" note, sent with the report.
private struct DiagnosticsNoteField: View {
    @Binding var text: String

    var body: some View {
        LabeledContent("What happened?") {
            TextField("What happened? (optional)", text: $text, prompt: Text("Optional"), axis: .vertical)
                .multilineTextAlignment(.trailing)
                .lineLimit(1...5)
                .onChange(of: text) { _, new in
                    let limited = DiagnosticsNote.limited(new)
                    if limited != new { text = limited }
                }
        }
    }
}

/// A send button with its progress and result underneath.
private struct DiagnosticsSendRow: View {
    private let title: Text
    let status: DiagnosticsSendStatus
    let disabled: Bool
    let action: () -> Void

    init(title: LocalizedStringKey, status: DiagnosticsSendStatus, disabled: Bool, action: @escaping () -> Void) {
        self.init(title: Text(title), status: status, disabled: disabled, action: action)
    }

    init(title: Text, status: DiagnosticsSendStatus, disabled: Bool, action: @escaping () -> Void) {
        self.title = title
        self.status = status
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                failedRetryable ? Text("Try Again") : title
                Spacer()
                if status.isSending { ProgressView() }
            }
        }
        // Enabled while sending, matching Apple TV; the send actions ignore repeats.
        .disabled(disabled)
        if let detail = status.detail, !status.isSending {
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var failedRetryable: Bool { if case .failed(let failure) = status { return failure.canRetry } else { return false } }
}

/// Mail and the share sheet, for anyone who would rather send the file
/// themselves.
private struct DiagnosticsOtherOptions: View {
    let subject: String
    let shareURL: URL?
    let file: () -> URL?
    var onMailSent: () -> Void = {}
    @State private var attachment: MailAttachment?
    @State private var mailUnavailable = false

    private struct MailAttachment: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        Section {
            Button("Send with Mail", action: mail)
            if let shareURL {
                ShareLink(item: shareURL) { Text("Share File") }
            } else {
                Text("Share File").opacity(0.45).accessibilityAddTraits(.isButton).disabled(true)
            }
        } header: { PhoneSettingsSectionHeader("Other Options") }
        .alert("Mail unavailable", isPresented: $mailUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Set up Mail, or use Share File to send it to \(VividAbout.diagnosticsEmail).")
        }
        .sheet(item: $attachment) { item in
            DiagnosticsMailComposer(attachment: item.url, subject: subject) { sent in
                if sent { onMailSent() }
                DiagnosticsExportFile.remove(item.url)
                attachment = nil
            }.ignoresSafeArea()
        }
    }

    private func mail() {
        guard MFMailComposeViewController.canSendMail() else { mailUnavailable = true; return }
        attachment = file().map(MailAttachment.init)
    }
}

private struct DiagnosticsMailComposer: UIViewControllerRepresentable {
    let attachment: URL
    var subject = "Vivid Diagnostics"
    let completion: (Bool) -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.setToRecipients([VividAbout.diagnosticsEmail])
        composer.setSubject(subject)
        composer.setMessageBody("", isHTML: false)
        if let data = try? Data(contentsOf: attachment) {
            composer.addAttachmentData(data, mimeType: "application/json", fileName: attachment.lastPathComponent)
        }
        composer.mailComposeDelegate = context.coordinator
        return composer
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let completion: (Bool) -> Void
        init(completion: @escaping (Bool) -> Void) { self.completion = completion }
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            completion(result == .sent)
        }
    }
}

/// Temporary files for Mail and the share sheet, removed once used.
private enum DiagnosticsExportFile {
    static func write(_ data: Data, name: String = "Vivid-Diagnostics") -> URL? {
        let stamp = Date().formatted(.iso8601.year().month().day())
        // A fresh folder per export keeps the attached file name clean.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticsExport-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent("\(name)-\(stamp)").appendingPathExtension("json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    static func remove(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
#endif
