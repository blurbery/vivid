import SwiftUI

#if !os(tvOS)
/// Version, Audio and Subtitles for the file that will play: tiles under
/// the overview, or circles beside Play in the iPad hero.
///
/// A title with more than one edition names its cut in the tiles. Where the
/// row is wide enough (the Duo, a wide iPad window) Edition is a tile of its
/// own in front of Version. Elsewhere the first tile holds both: the cut's
/// name over the version, with Version a submenu of its menu. Either way
/// Version lists only the chosen cut's files. The iPad hero has room beside
/// Play, so Edition is a circle of its own in front of Version there.
struct MobilePlaybackSelectors: View {
    var seriesID: String? = nil
    let versions: [FileVersion]
    let currentVersion: FileVersion?
    let chosenVersionId: Int?
    let chosenAudioIndex: Int?
    let onChooseVersion: (Int?) -> Void
    let onChooseAudio: (Int?) -> Void
    /// Takes the cut's ID. The page keeps the cut and leaves the file to Auto.
    let onChooseEdition: (String) -> Void
    /// Whether this device has a copy of the cut that can play.
    let isDownloaded: (PlaybackEditions.Edition) -> Bool

    @State private var showsSubtitles = false
    @Environment(\.phoneDetailUsesTVStyle) private var usesTVStyle
    @Environment(\.openSubtitleDetailContext) private var subtitleContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Kind: CaseIterable {
        case edition, version, audio, subtitles

        var title: String {
            switch self {
            case .edition: String(localized: "Edition")
            case .version: String(localized: "Version")
            case .audio: String(localized: "Audio")
            case .subtitles: String(localized: "Subtitles")
            }
        }

        var icon: String {
            switch self {
            case .edition: "film"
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
        case .edition:
            editions.count > 1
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
                if editions.count > 1 {
                    editionControl(.edition, version: version, combined: false)
                    editionControl(.version, version: version, combined: false)
                }
                ForEach(kinds.filter { kind in
                    !(kind == .version && (editions.count > 1 || !canChange(kind, version: version)))
                }, id: \.self) { kind in
                    control(kind, version: version)
                }
            }
        } else if editions.count > 1 {
            // Four tiles where each gets about the width three get on an
            // iPhone, which grows with the text; otherwise the first tile
            // names the cut and holds Version. Decided by the row's width
            // alone, so a fold or a resized window follows it.
            let tileWidth = MobileEditionTiles.minimumWidth(dynamicTypeSize)
            ViewThatFits(in: .horizontal) {
                editionRow([.edition] + kinds, version: version, combined: false)
                    .frame(idealWidth: 4 * tileWidth + 3 * MobileEditionTiles.spacing)
                editionRow(kinds, version: version, combined: true)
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

    /// The tiles of a title with more than one edition, all one height.
    private func editionRow(_ kinds: [Kind], version: FileVersion, combined: Bool) -> some View {
        HStack(spacing: MobileEditionTiles.spacing) {
            ForEach(kinds, id: \.self) { kind in
                Group {
                    if kind == .edition || kind == .version {
                        editionControl(kind, version: version, combined: combined)
                    } else {
                        control(kind, version: version)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.mobileSelectorTilesShareHeight, true)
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
        case .edition:
            return currentEdition(of: version)?.label ?? PlaybackEditions.displayLabel(for: version)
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
        case .edition:
            editionItems(version: version)
        case .version:
            MobileSelectorMenuEntry(
                title: String(localized: "Auto"),
                detail: String(localized: "Best match for this device"),
                isChecked: chosenVersionId == nil
            ) {
                onChooseVersion(nil)
            }
            ForEach(versions, content: versionEntry)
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

// MARK: - More than one edition

extension MobilePlaybackSelectors {
    fileprivate func currentEdition(of version: FileVersion) -> PlaybackEditions.Edition? {
        DetailPlaybackFormatting.currentEdition(versions: versions, currentVersion: version)
    }

    /// Edition, or Version, as a tile of a title with more than one edition,
    /// or as a circle in the iPad hero. `combined` puts both in the first
    /// tile: the cut's name over the version, and Version as a submenu.
    @ViewBuilder
    private func editionControl(_ kind: Kind, version: FileVersion, combined: Bool) -> some View {
        let edition = currentEdition(of: version)
        let name = value(of: .edition, version: version)
        let summary = DetailPlaybackFormatting.mobileVersionSummary(version)
        let isVersionTile = kind == .version && !combined
        Menu {
            if kind == .edition || combined {
                editionItems(version: version)
            }
            if combined {
                Menu {
                    scopedVersionItems(in: edition)
                } label: {
                    Text("Version")
                    Text(verbatim: versionSubtitle(version))
                }
            } else if kind == .version {
                scopedVersionItems(in: edition)
            }
        } label: {
            if combined {
                MobileEditionTile(name: name, version: summary)
            } else if kind == .edition, !usesTVStyle {
                MobileSelectorTile(icon: kind.icon) {
                    MobileEditionName(name: name, size: 12, weight: .semibold)
                }
                .foregroundStyle(.white)
            } else {
                face(kind, value: summary)
            }
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(isVersionTile ? Kind.version.title : Kind.edition.title), \(isVersionTile ? summary : name)"))
        .accessibilityValue(Text(verbatim: combined ? "\(Kind.version.title), \(summary)" : ""))
    }

    fileprivate func editionItems(version: FileVersion) -> some View {
        MobileEditionRows(
            editions: editions, currentId: currentEdition(of: version)?.id,
            isDownloaded: isDownloaded, onChoose: onChooseEdition
        )
    }

    /// Auto and one cut's files. Other cuts' files aren't offered here.
    @ViewBuilder
    fileprivate func scopedVersionItems(in edition: PlaybackEditions.Edition?) -> some View {
        Toggle(isOn: Binding(
            get: { chosenVersionId == nil },
            set: { isOn in if isOn { onChooseVersion(nil) } }
        )) {
            Text("Auto")
            Text("Best match for this device")
        }
        ForEach(edition?.versions ?? []) { file in
            Toggle(isOn: Binding(
                get: { chosenVersionId == file.fileId },
                set: { isOn in if isOn { onChooseVersion(file.fileId) } }
            )) {
                Text(verbatim: DetailPlaybackFormatting.versionPrimaryText(file))
                if let detail = DetailPlaybackFormatting.versionSecondaryText(file) {
                    Text(verbatim: detail)
                }
            }
        }
    }

    /// Under Version in the first tile's menu: "Auto · 4K · DV P8.1", or the
    /// picked file's own summary.
    fileprivate func versionSubtitle(_ version: FileVersion) -> String {
        let summary = DetailPlaybackFormatting.mobileVersionSummary(version)
        return chosenVersionId == nil ? DetailPlaybackFormatting.joined([String(localized: "Auto"), summary]) : summary
    }
}

/// Every cut with its running time, "Downloaded" when a copy is on this
/// device, and the current one ticked. A view of its own, so a download's
/// progress redraws these rows and not the tiles.
private struct MobileEditionRows: View {
    let editions: [PlaybackEditions.Edition]
    let currentId: String?
    let isDownloaded: (PlaybackEditions.Edition) -> Bool
    let onChoose: (String) -> Void

    var body: some View {
        Section {
            ForEach(editions) { edition in
                Toggle(isOn: Binding(
                    get: { edition.id == currentId },
                    set: { isOn in if isOn { onChoose(edition.id) } }
                )) {
                    Text(verbatim: edition.label)
                    if let detail = MobileEditionTiles.detail(of: edition, isDownloaded: isDownloaded(edition)) {
                        Text(verbatim: detail)
                    }
                }
            }
        } header: {
            Text("Edition")
        }
    }
}

/// Sizes and text shared by the tiles of a title with more than one edition.
enum MobileEditionTiles {
    static let spacing: CGFloat = 6

    /// The least width a tile needs for Edition to have one of its own:
    /// 100 points with the default text size, which the Duo's outer screen
    /// just gives, and half as much more as the text has grown. Larger text
    /// so moves the outer screen to the shared tile while the inner screen
    /// keeps four at every size.
    static func minimumWidth(_ dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let value = VividTextStyle(size: 12, weight: .semibold)
        let growth = value.scaledSize(for: dynamicTypeSize) / value.size - 1
        return (100 * (1 + growth / 2)).rounded()
    }

    /// The line under a cut's name in the menu: "3h 48m · Downloaded".
    static func detail(of edition: PlaybackEditions.Edition, isDownloaded: Bool) -> String? {
        let parts = [runtime(of: edition), isDownloaded ? String(localized: "Downloaded") : nil].compactMap { $0 }
        return parts.isEmpty ? nil : DetailPlaybackFormatting.joined(parts)
    }

    /// A cut's running time, from the first of its files that has one.
    static func runtime(of edition: PlaybackEditions.Edition) -> String? {
        for file in edition.versions {
            guard let minutes = PlaybackEditions.runtimeMinutes(version: file, versions: [file], fallback: nil) else { continue }
            return minutes >= 60
                ? String(localized: "\(minutes / 60)h \(minutes % 60)m")
                : String(localized: "\(minutes) min")
        }
        return nil
    }
}

extension EnvironmentValues {
    /// True for the tiles of a title with more than one edition, which
    /// stretch to the tallest one's height.
    @Entry var mobileSelectorTilesShareHeight = false
}

/// A cut's name in a tile: on one line, a little smaller if that makes it
/// fit, else on two lines, smaller again if they need it, and only then
/// with the second line cut short.
private struct MobileEditionName: View {
    let name: String
    let size: CGFloat
    let weight: Font.Weight

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(size)
            line(size * 0.85)
            Text(verbatim: name)
                .vividFont(size: size, weight: weight)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
        }
    }

    private func line(_ size: CGFloat) -> some View {
        Text(verbatim: name)
            .vividFont(size: size, weight: weight)
            .lineLimit(1)
    }
}

/// The first tile where Edition has no tile of its own: the cut's name where
/// the other tiles have their icon, over the version.
private struct MobileEditionTile: View {
    let name: String
    let version: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 4) {
            MobileEditionName(name: name, size: 13, weight: .bold)
            Text(verbatim: version)
                .vividFont(size: 11, weight: .medium)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 52, maxHeight: .infinity)
        .background(shape.fill(Color.white.opacity(0.10)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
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

    @Environment(\.mobileSelectorTilesShareHeight) private var sharesHeight

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 5) {
            Image(systemName: icon)
                .vividFont(size: 15, weight: .bold)
            value()
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 52, maxHeight: sharesHeight ? .infinity : nil)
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
