import SwiftUI

#if !os(tvOS)
/// Version, Audio and Subtitles for the file that will play: tiles under
/// the overview, or circles beside Play in the iPad hero. A title with more
/// than one edition lists its files under each edition in the Version menu,
/// and the hero names the shown edition.
struct MobilePlaybackSelectors: View {
    var seriesID: String? = nil
    let versions: [FileVersion]
    let currentVersion: FileVersion?
    let chosenVersionId: Int?
    let chosenAudioIndex: Int?
    let onChooseVersion: (Int?) -> Void
    let onChooseAudio: (Int?) -> Void

    @State private var showsSubtitles = false
    @Environment(\.phoneDetailUsesTVStyle) private var usesTVStyle
    @Environment(\.openSubtitleDetailContext) private var subtitleContext

    private enum Kind: CaseIterable {
        case version, audio, subtitles

        var title: String {
            switch self {
            case .version: String(localized: "Version")
            case .audio: String(localized: "Audio")
            case .subtitles: String(localized: "Subtitles")
            }
        }

        var icon: String {
            switch self {
            case .version: "square.stack"
            case .audio: "speaker.wave.2"
            case .subtitles: "captions.bubble"
            }
        }
    }

    var body: some View {
        if let currentVersion {
            let kinds = kinds(for: currentVersion)
            if !kinds.isEmpty {
                row(kinds: kinds, version: currentVersion)
                    .task { _ = await ProfilePrefsStore.shared.hydrateIfNeeded() }
                    .task(id: currentVersion.fileId) {
                        await SiloStoredSubtitles.shared.load(fileID: currentVersion.fileId)
                    }
                    .openSubtitlesDetailSearch(
                        fileID: currentVersion.fileId,
                        serverSubtitles: currentVersion.subtitleTracks,
                        automaticSubtitle: DetailPlaybackFormatting.automaticSubtitleOutcome(
                            version: currentVersion,
                            selectedAudioTrackIndex: chosenAudioIndex, seriesID: seriesID
                        ),
                        isPresented: $showsSubtitles
                    )
            }
        }
    }

    private var editions: [PlaybackEditions.Edition] {
        PlaybackEditions.editions(from: versions)
    }

    private func kinds(for version: FileVersion) -> [Kind] {
        var kinds: [Kind] = []
        kinds.append(.version)
        if DetailPlaybackFormatting.shouldShowAudioValue(version: version) { kinds.append(.audio) }
        if DetailPlaybackFormatting.shouldShowSubtitleValue(version: version) { kinds.append(.subtitles) }
        return kinds
    }

    private func canChange(_ kind: Kind, version: FileVersion) -> Bool {
        switch kind {
        case .version:
            DetailPlaybackFormatting.shouldEnableVersionSelector(versions: versions)
        case .audio:
            DetailPlaybackFormatting.shouldEnableAudioSelector(version: version)
        case .subtitles:
            false
        }
    }

    @ViewBuilder
    private func row(kinds: [Kind], version: FileVersion) -> some View {
        if usesTVStyle {
            HStack(spacing: 14) {
                ForEach(kinds.filter { kind in
                    !(kind == .version && !canChange(kind, version: version))
                }, id: \.self) { kind in
                    control(kind, version: version)
                }
            }
        } else {
            HStack(spacing: 6) {
                ForEach(kinds, id: \.self) { kind in
                    control(kind, version: version)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func control(_ kind: Kind, version: FileVersion) -> some View {
        let value = value(of: kind, version: version)
        if kind == .subtitles {
            Button {
                showsSubtitles = true
            } label: {
                face(kind, value: value)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Subtitles, \(value)"))
        } else if canChange(kind, version: version) {
            Menu {
                menuItems(kind, version: version)
            } label: {
                face(kind, value: value)
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(kind.title), \(value)"))
        } else {
            face(kind, value: value)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(kind.title), \(value)"))
        }
    }

    @ViewBuilder
    private func face(_ kind: Kind, value: String) -> some View {
        if usesTVStyle {
            MobileActionCircle(icon: kind.icon, isActive: false)
        } else {
            MobileSelectorTile(icon: kind.icon) {
                Text(verbatim: value)
                    .vividFont(size: 12, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
        }
    }

    private func value(of kind: Kind, version: FileVersion) -> String {
        switch kind {
        case .version:
            return DetailPlaybackFormatting.mobileVersionSummary(version)
        case .audio:
            return DetailPlaybackFormatting.audioTechnicalSummary(
                version: version,
                selectedAudioTrackIndex: chosenAudioIndex,
                preferredLanguage: DetailPlaybackFormatting.audioPreference(for: version, seriesID: seriesID)
            ) ?? String(localized: "Auto")
        case .subtitles:
            var context = subtitleContext
            context?.fileID = version.fileId
            return LucidSubtitleInventory.shared.selectionLabel(
                context: context,
                fallback: DetailPlaybackFormatting.automaticSubtitleLabel(
                    version: version,
                    selectedAudioTrackIndex: chosenAudioIndex, seriesID: seriesID
                )
            )
        }
    }

    @ViewBuilder
    private func menuItems(_ kind: Kind, version: FileVersion) -> some View {
        switch kind {
        case .version:
            MobileSelectorMenuEntry(
                title: String(localized: "Auto"),
                detail: String(localized: "Best match for this device"),
                isChecked: chosenVersionId == nil
            ) {
                onChooseVersion(nil)
            }
            if editions.count > 1 {
                ForEach(editions) { edition in
                    Section(edition.label) {
                        ForEach(edition.versions, content: versionEntry)
                    }
                }
            } else {
                ForEach(versions, content: versionEntry)
            }
        case .audio:
            MobileSelectorMenuEntry(
                title: String(localized: "Auto"),
                detail: String(localized: "Use your Playback audio preference"),
                isChecked: chosenAudioIndex == nil
            ) {
                onChooseAudio(nil)
            }
            let options = DetailPlaybackFormatting.audioOptions(version: version, selectedAudioTrackIndex: chosenAudioIndex, preferredLanguage: DetailPlaybackFormatting.audioPreference(for: version, seriesID: seriesID))
            if options.isEmpty {
                MobileSelectorMenuEntry(
                    title: String(localized: "Unknown"),
                    detail: String(localized: "No audio metadata"),
                    isChecked: false
                ) {}
                .disabled(true)
            } else {
                ForEach(options) { option in
                    MobileSelectorMenuEntry(
                        title: option.title,
                        detail: option.detail,
                        isChecked: option.ordinal == chosenAudioIndex
                    ) {
                        onChooseAudio(option.ordinal)
                    }
                }
            }
        case .subtitles:
            EmptyView()
        }
    }
}

extension MobilePlaybackSelectors {
    fileprivate func versionEntry(_ file: FileVersion) -> some View {
        MobileSelectorMenuEntry(
            title: DetailPlaybackFormatting.versionPrimaryText(file),
            detail: DetailPlaybackFormatting.versionSecondaryText(file),
            isChecked: chosenVersionId == file.fileId
        ) {
            onChooseVersion(file.fileId)
        }
    }
}

/// One menu row: title and detail on a line, with a check when chosen.
private struct MobileSelectorMenuEntry: View {
    let title: String
    let detail: String?
    let isChecked: Bool
    let action: () -> Void

    var body: some View {
        let text = [title, detail ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        Button(action: action) {
            if isChecked {
                Label(text, systemImage: "checkmark")
            } else {
                Text(verbatim: text)
            }
        }
    }
}

/// A selector tile: the kind's icon over its value.
private struct MobileSelectorTile<Value: View>: View {
    let icon: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 5) {
            Image(systemName: icon)
                .vividFont(size: 15, weight: .bold)
            value()
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 52)
        .background(shape.fill(Color.white.opacity(0.10)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
    }
}

/// Grey tiles that hold the selectors' place while a new episode's
/// playback options load.
struct MobileSelectorSkeleton: View {
    @Environment(\.phoneDetailUsesTVStyle) private var usesTVStyle

    var body: some View {
        if !usesTVStyle {
            HStack(spacing: 6) {
                ForEach(["square.stack", "speaker.wave.2", "captions.bubble"], id: \.self) { icon in
                    MobileSelectorTile(icon: icon) {
                        Text("\u{2014}")
                            .vividFont(size: 12, weight: .regular)
                    }
                }
            }
            .foregroundStyle(Color.white.opacity(0.40))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
#endif
