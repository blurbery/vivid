#if os(iOS)
import SwiftUI

/// The More popover on iPhone and iPad: Speed, Sleep Timer and Stats, the
/// player settings Apple TV keeps in its Video and Stats panes.
///
/// It opens on a short list of rows showing each setting's value. A row
/// opens its choices in place, with a back button, and choosing one closes
/// the popover as the Quality and Chapters lists do. Stats stays open, since
/// it's there to be read while the video plays.
struct MobilePlayerMorePopover: View {
    let viewModel: PlayerViewModel
    let onDismiss: () -> Void

    @State private var page: Page = .root
    @State private var openQueueOnDismiss = false
    @Environment(\.showMobileQueue) private var showQueue

    enum Page { case root, speed, sleepTimer, prismVersion, stats }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch page {
                    case .root: rootRows
                    case .speed: speedRows
                    case .sleepTimer: sleepTimerRows
                    case .prismVersion: prismVersionRows
                    case .stats: MobilePlayerStatsPage(viewModel: viewModel)
                    }
                }
            }
            .scrollIndicators(PhoneDuo.isDuo ? .hidden : .visible)
        }
        // The controls outlive this popover when the Duo changes layout.
        // Let the popover go before presenting the queue from those controls.
        .onDisappear {
            if openQueueOnDismiss { showQueue?.wrappedValue = true }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        if page == .root {
            Text("More")
                .font(.headline)
                .padding()
        } else {
            Button {
                page = .root
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    pageTitle
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Goes back to More")
            .accessibilityIdentifier("player.more.back")
        }
    }

    @ViewBuilder
    private var pageTitle: some View {
        switch page {
        case .root: Text("More")
        case .speed: Text("Playback Speed")
        case .sleepTimer: Text("Sleep Timer")
        case .prismVersion: Text("Version")
        case .stats: Text("Stats")
        }
    }

    // MARK: - Root

    @ViewBuilder
    private var rootRows: some View {
        settingRow("Speed", value: PlaybackSpeedOptions.label(viewModel.prismEffectivePlaybackSpeed),
                   identifier: "player.more.speed") { page = .speed }
        if showQueue != nil, viewModel.canPlayQueuedItem {
            settingRow("Queue", value: nil, identifier: "player.more.queue") {
                openQueueOnDismiss = true
                onDismiss()
            }
        }
        // The row shows the choice, not the time left: the chip in the time
        // row counts down.
        settingRow("Sleep Timer", value: viewModel.sleepTimerLabel(viewModel.sleepTimer.choice),
                   identifier: "player.more.sleepTimer") { page = .sleepTimer }
        // During Prism, when the title has more than one version, so a
        // different cut can be swapped for the group's.
        if !prism.switchableVersions.isEmpty {
            settingRow("Version", value: prism.resolution?.version?.name,
                       identifier: "player.more.prismVersion") { page = .prismVersion }
        }
        handoffRow
        if prism.isActive || !viewModel.leavesNoTrace && !viewModel.isPlayingRecording { prismRow }
        settingRow("Stats", value: nil, identifier: "player.more.stats") { page = .stats }
    }

    @ViewBuilder
    private var handoffRow: some View {
        let handoff = DeviceHandoff.shared
        let sending = handoff.isSending
        if sending ? handoff.canCancel : viewModel.canOfferHandoff {
            Button {
                if sending { handoff.cancel() } else { handoff.send(viewModel) }
            } label: {
                HStack(spacing: 12) {
                    if sending {
                        Text("Cancel handoff")
                    } else {
                        Text("Continue on another device")
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "rectangle.on.rectangle")
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .padding(.horizontal)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.more.handoff")
        }
    }

    private var prism: PrismCenter { PrismCenter.shared }

    /// Watch with Prism, or Leave Prism during a session.
    private var prismRow: some View {
        Button {
            if prism.isActive {
                prism.leave()
            } else {
                prism.startWatching(from: viewModel)
            }
            onDismiss()
        } label: {
            HStack(spacing: 12) {
                if prism.isActive {
                    Text("Leave Prism")
                        .foregroundStyle(.primary)
                } else {
                    Text("Watch with Prism")
                        .foregroundStyle(.primary)
                }
                Spacer(minLength: 8)
                Image(systemName: "shareplay")
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .padding(.horizontal)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(prism.isBusy)
        .accessibilityIdentifier(prism.isActive ? "player.more.prism.leave" : "player.more.prism.start")
    }

    private func settingRow(
        _ title: LocalizedStringKey,
        value: String?,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .padding(.horizontal)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Choices

    private var speedRows: some View {
        let current = viewModel.prismEffectivePlaybackSpeed
        return ForEach(PlaybackSpeedOptions.speeds(including: current), id: \.self) { speed in
            choiceRow(
                PlaybackSpeedOptions.label(speed),
                isSelected: PlaybackSpeedOptions.isSame(speed, current),
                identifier: "player.more.speed." + PlaybackSpeedOptions.id(speed)
            ) {
                viewModel.setPlaybackSpeed(speed)
                onDismiss()
            }
        }
    }

    private var sleepTimerRows: some View {
        ForEach(viewModel.sleepTimerChoices, id: \.self) { choice in
            choiceRow(
                viewModel.sleepTimerLabel(choice),
                isSelected: choice == viewModel.sleepTimer.choice,
                identifier: "player.more.sleepTimer." + SleepTimerText.id(choice)
            ) {
                viewModel.setSleepTimer(choice)
                onDismiss()
            }
        }
    }

    private var prismVersionRows: some View {
        let current = prism.resolution?.version?.id
        return ForEach(prism.switchableVersions, id: \.id) { version in
            choiceRow(
                PrismText.versionLabel(version),
                isSelected: version.id == current,
                identifier: "player.more.prismVersion." + version.id
            ) {
                // Closed only when the switch was taken; otherwise the list
                // stays for another try.
                if prism.switchVersion(to: version) { onDismiss() }
            }
        }
    }

    /// A row the size of the Quality rows, with a tick on the current choice.
    private func choiceRow(
        _ title: String,
        isSelected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The live playback stats, in one column. Its own view, so the stats'
/// refreshes redraw this page and not the rest of the popover.
private struct MobilePlayerStatsPage: View {
    let viewModel: PlayerViewModel

    var body: some View {
        let stats = viewModel.playbackStats
        if !stats.hasRows {
            Text("Stats appear once playback starts.")
                .foregroundStyle(.secondary)
                .padding()
        } else {
            PlaybackStatsPanel(stats: stats)
                .padding()
                .accessibilityIdentifier("player.more.stats.panel")
        }
    }
}

/// The Subtitle Delay row at the top of the Subtitles popover: a stepper in
/// 100 ms steps, up to 10 seconds either way. While an OpenSubtitles file is
/// the main subtitle it moves that file's own remembered offset, exactly as
/// the Apple TV control does.
struct MobileSubtitleDelayRow: View {
    let viewModel: PlayerViewModel

    var body: some View {
        let delay = viewModel.subtitleDelayMs
        let range = SubtitleDelayText.range
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Subtitle Delay")
                    .foregroundStyle(.primary)
                Text(SubtitleDelayText.label(delay))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            // The stepper carries the same name and value for VoiceOver.
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            Stepper(
                "Subtitle Delay",
                onIncrement: delay < range.upperBound ? { step(later: true) } : nil,
                onDecrement: delay > range.lowerBound ? { step(later: false) } : nil
            )
            .labelsHidden()
            .accessibilityValue(SubtitleDelayText.label(delay))
            .accessibilityIdentifier("player.subtitles.delay")
        }
        .frame(minHeight: 44)
        .padding(.vertical, 8)
    }

    /// Reads the delay as it is now, not as it was when the row was drawn:
    /// holding the stepper repeats faster than the row redraws.
    private func step(later: Bool) {
        viewModel.setSubtitleSyncMilliseconds(SubtitleDelayText.stepped(viewModel.subtitleDelayMs, later: later))
    }
}
#endif
