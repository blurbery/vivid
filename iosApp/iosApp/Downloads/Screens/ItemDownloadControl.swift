#if os(iOS)
import SwiftUI

/// The download button in the top chrome of a movie page (and of an episode
/// page without a series), opposite the close or back control and on the
/// same glass. It shows the download's state live, and every download starts
/// from the options sheet. A circle, except while a transfer has a
/// percentage to show, when it widens into a capsule where there's room.
struct DownloadActionButton: View {
    private let contentId: String
    private let isEpisode: Bool
    private let seriesId: String?
    private let displayTitle: String
    private let displaySubtitle: String?
    private let year: Int?
    private let posterThumbhash: String?
    private let versions: [FileVersion]
    private let selectedVersionFileId: Int?
    private let lastVersionFileId: Int?
    @Binding private var showOptions: Bool

    @Environment(\.mobileChromeControl) private var chrome
    @State private var showsUnavailable = false
    @State private var showsCancelConfirmation = false
    @State private var caption: String?
    @State private var startedCount = 0
    @State private var failedCount = 0

    init(
        detail: ItemDetail,
        versions: [FileVersion],
        selectedVersionFileId: Int?,
        showOptions: Binding<Bool>
    ) {
        contentId = detail.contentId
        isEpisode = detail.type == "episode"
        seriesId = detail.seriesId
        displayTitle = detail.title
        displaySubtitle = DownloadScreens.episodeTag(
            season: detail.seasonNumber,
            episode: detail.episodeNumber,
            fallback: detail.seriesTitle
        )
        year = detail.year
        posterThumbhash = detail.posterThumbhash
        self.versions = versions
        self.selectedVersionFileId = selectedVersionFileId
        lastVersionFileId = detail.userData?.resumeFileId
        _showOptions = showOptions
    }

    private var manager: DownloadManager { .shared }

    /// The glyphs match the close or back control's weight.
    private static let glyphSize: CGFloat = 17

    /// Messages show under the button, towards the middle of the screen.
    private var captionAlignment: Alignment {
        chrome?.edge == .leading ? .bottomLeading : .bottomTrailing
    }

    var body: some View {
        control
            .animation(.snappy(duration: 0.3), value: showsPercentage)
            .overlay(alignment: captionAlignment) { startCaption }
            .sensoryFeedback(.success, trigger: startedCount)
            .sensoryFeedback(.error, trigger: failedCount)
            .modifier(DownloadScreens.UnavailableAlert(isPresented: $showsUnavailable))
            .confirmationDialog(cancelTitle, isPresented: $showsCancelConfirmation, titleVisibility: .visible) {
                Button("Discard Download", role: .destructive) {
                    if let record { manager.remove(recordId: record.id) }
                }
                Button("Keep Download", role: .cancel) {}
            }
            .sheet(isPresented: $showOptions) {
                DownloadScreens.OptionsSheet(
                    title: displayTitle,
                    versions: versions,
                    selectedVersionFileId: selectedVersionFileId,
                    lastVersionFileId: lastVersionFileId,
                    isEpisode: isEpisode,
                    seriesId: seriesId,
                    onStart: startDownload
                )
            }
    }

    // MARK: State

    private var record: DownloadRecord? { manager.record(forContentId: contentId) }

    private var isRegistering: Bool {
        manager.hasPendingRequest(contentId: contentId) && record == nil
    }

    private var isOffForAccount: Bool {
        record == nil && manager.downloadsOffForAccount
    }

    /// True while the button is a capsule: a transfer that's running or
    /// paused, anywhere but the Duo's side strip.
    private var showsPercentage: Bool {
        guard chrome?.widens != false, !isRegistering, let record else { return false }
        return record.localStatus == .downloading || record.localStatus == .paused
    }

    // MARK: Control

    @ViewBuilder
    private var control: some View {
        if isRegistering {
            MobileChromeControlFace { spinner }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Registering download")
        } else if isOffForAccount {
            Button {
                showsUnavailable = true
            } label: {
                MobileChromeControlFace { DownloadScreens.CrossedOutGlyph(size: Self.glyphSize) }
            }
            .plainOrDuoPressButtonStyle()
            .accessibilityLabel("Download unavailable")
            .accessibilityHint("Downloads aren't enabled for this account")
        } else if let record {
            recordControl(record)
        } else {
            Button(action: downloadTapped) {
                MobileChromeControlFace { symbol("arrow.down.to.line", colour: .white) }
            }
            .plainOrDuoPressButtonStyle()
            .contextMenu {
                Button("Download Options…", systemImage: "slider.horizontal.3") { showOptions = true }
            }
            .accessibilityLabel("Download")
        }
    }

    @ViewBuilder
    private func recordControl(_ record: DownloadRecord) -> some View {
        switch record.localStatus {
        case .downloading, .paused:
            let paused = record.localStatus == .paused
            Menu {
                if paused {
                    Button("Resume", systemImage: "play") { manager.resumeTransfer(recordId: record.id) }
                } else {
                    Button("Pause", systemImage: "pause") { manager.pauseTransfer(recordId: record.id) }
                }
                cancelItem
            } label: {
                MobileChromeControlFace { progress(fraction: record.progressFraction, paused: paused) }
            }
            .accessibilityLabel(paused ? Text("Download paused") : Text("Downloading"))
            .accessibilityValue(Text(verbatim: String(localized: "\(Self.percent(record.progressFraction)) percent")))
        case .registering, .preparing, .queued, .fetchingAssets, .waiting:
            Menu {
                cancelItem
            } label: {
                MobileChromeControlFace { spinner }
            }
            .accessibilityLabel("Preparing download")
        case .completed, .revoked:
            let revoked = record.localStatus == .revoked
            Menu {
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    manager.remove(recordId: record.id)
                }
            } label: {
                MobileChromeControlFace {
                    if revoked {
                        symbol("checkmark.circle", colour: .yellow)
                    } else {
                        symbol("checkmark.circle.fill", colour: .green)
                    }
                }
            }
            .accessibilityLabel(revoked ? Text("Downloaded (re-download no longer allowed)") : Text("Downloaded"))
        case .failed:
            Menu {
                Button("Retry With Options", systemImage: "arrow.clockwise") { showOptions = true }
                Button("Remove", systemImage: "trash", role: .destructive) {
                    manager.remove(recordId: record.id)
                }
            } label: {
                MobileChromeControlFace { symbol("exclamationmark.triangle", colour: .orange) }
            }
            .accessibilityLabel("Download failed")
        }
    }

    private var cancelItem: some View {
        Button("Cancel Download", systemImage: "xmark.circle", role: .destructive) {
            showsCancelConfirmation = true
        }
    }

    private var cancelTitle: String {
        let downloaded = record?.bytesDownloaded ?? 0
        guard downloaded > 0 else { return String(localized: "Cancel this download?") }
        let size = ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)
        return String(localized: "Discard \(size) of downloaded data?")
    }

    // MARK: Drawing

    private func symbol(_ name: String, colour: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: Self.glyphSize, weight: .semibold))
            .foregroundStyle(colour)
            .contentTransition(.symbolEffect(.replace.magic(fallback: .replace)))
    }

    private var spinner: some View {
        ZStack {
            Image(systemName: "arrow.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white)
            DownloadScreens.ActivityArc(diameter: 27, lineWidth: 2)
        }
    }

    /// A transfer's ring, with its percentage beside it in the capsule. A
    /// paused one is dimmer, with a pause mark in its ring. The text keeps
    /// the width of three digits, so the capsule holds still as it counts.
    /// In the Duo's side strip the ring stands alone in the circle.
    private func progress(fraction: Double, paused: Bool) -> some View {
        let showsPercentage = showsPercentage
        let ring: CGFloat = showsPercentage ? 18 : 22
        return HStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0.02), 1))
                    .stroke(paused ? Color.white.opacity(0.55) : Color.white,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.8))
                }
            }
            .frame(width: ring, height: ring)
            if showsPercentage {
                Text(verbatim: Self.percentText(1))
                    .hidden()
                    .overlay(alignment: .trailing) {
                        Text(verbatim: Self.percentText(fraction))
                            .contentTransition(.numericText(value: fraction))
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(Color.white.opacity(paused ? 0.6 : 1))
            }
        }
        .padding(.leading, showsPercentage ? 11 : 0)
        .padding(.trailing, showsPercentage ? 13 : 0)
        .animation(.snappy(duration: 0.3), value: Self.percent(fraction))
    }

    @ViewBuilder
    private var startCaption: some View {
        if let caption {
            Text(verbatim: caption)
                .vividFont(.caption)
                .foregroundStyle(Color.vividOnSurface)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .fixedSize()
                .offset(y: 36)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .allowsHitTesting(false)
        }
    }

    private static func percent(_ fraction: Double) -> Int {
        Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    /// "42%", written the way the user's region writes a percentage.
    private static func percentText(_ fraction: Double) -> String {
        (Double(percent(fraction)) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    // MARK: Actions

    private func downloadTapped() {
        guard !manager.hasPendingRequest(contentId: contentId), record == nil else { return }
        guard manager.hasDownloadAnswer, !manager.hasFailedCheck else {
            let serverId = ServerRegistry.shared.activeServerId
            Task { @MainActor in
                let ready = await manager.prepareForDownload()
                guard ServerRegistry.shared.activeServerId == serverId else { return }
                guard ready else {
                    if manager.downloadsOffForAccount {
                        showsUnavailable = true
                    } else {
                        announceFailure()
                    }
                    return
                }
                downloadTapped()
            }
            return
        }
        showOptions = true
    }

    private func startDownload(fileId: Int?, quality: String) {
        Task { @MainActor in
            do {
                if isEpisode {
                    try await manager.downloadEpisode(
                        seriesId: seriesId ?? contentId,
                        episodeId: contentId,
                        displayTitle: displayTitle,
                        displaySubtitle: displaySubtitle,
                        posterThumbhash: posterThumbhash,
                        fileId: fileId,
                        versions: versions,
                        quality: quality
                    )
                } else {
                    try await manager.requestMovie(
                        contentId: contentId,
                        title: displayTitle,
                        year: year,
                        posterThumbhash: posterThumbhash,
                        fileId: fileId,
                        versions: versions,
                        quality: quality
                    )
                }
                announceStart()
            } catch DownloadError.registrationAlreadyInFlight {
                // The first request owns the in-progress state.
            } catch {
                announceFailure()
            }
        }
    }

    private func announceStart() {
        startedCount += 1
        showCaption(String(localized: "Download started"))
    }

    private func announceFailure() {
        failedCount += 1
        showCaption(String(localized: "Couldn't start download"))
    }

    /// Each caption clears itself after two seconds, so a second one inside
    /// that window goes when the first one's timer fires.
    private func showCaption(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { caption = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeIn(duration: 0.3)) { caption = nil }
        }
    }
}
#endif
