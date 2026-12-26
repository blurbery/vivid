#if os(tvOS)
import SwiftUI

/// The Audio & Subtitles button. It opens both lists side by side above it.
struct TVDetailTracksButton: View {
    let inputs: TVDetailSelectorInputs
    var focus: FocusState<TVDetailHeroFocus?>.Binding

    @State private var reader = TVDetailSubtitleReader()
    @State private var isOpen = false
    @State private var isPressed = false
    @State private var frame: CGRect = .zero

    var body: some View {
        let isFocused = focus.wrappedValue == .tracks
        Image(systemName: "captions.bubble")
            .font(.system(size: 27, weight: .semibold))
            .frame(width: 78, height: 78)
            .modifier(TVDetailCentredGlass(isFocused: isFocused || isOpen, isPressed: isPressed, lift: 1.12) {
                Button {
                    isOpen = true
                } label: {
                    TVDetailCircleHitArea()
                }
                .buttonStyle(TVDetailInvisibleControlStyle { isPressed = $0 })
                .focusEffectDisabled()
                .disabled(inputs.version == nil)
                .focused(focus, equals: .tracks)
                .accessibilityLabel(Text("Audio & Subtitles"))
                .accessibilityValue(Text(verbatim: inputs.tracksSummary ?? ""))
            })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .modifier(TVDetailSubtitleReading(reader: reader, context: inputs.fileContext,
                                              fileID: inputs.version?.fileId, isFocused: isFocused || isOpen))
            .task(id: inputs.version?.fileId) {
                await SiloStoredSubtitles.shared.load(fileID: inputs.version?.fileId)
            }
            .onAppear { OpenSubtitlesStore.shared.reload() }
            .fullScreenCover(isPresented: $isOpen) {
                TVDetailTracksPanel(inputs: inputs, reader: reader, anchor: frame)
                    .presentationBackground(.clear)
            }
    }
}

/// Audio on the left and subtitles on the right, on one glass panel. Choosing
/// a row closes it, and so does Menu.
private struct TVDetailTracksPanel: View {
    let inputs: TVDetailSelectorInputs
    let reader: TVDetailSubtitleReader
    /// The button the panel stands over.
    let anchor: CGRect

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedRow: String?
    @State private var isShown = false
    @State private var hasReachedSearch = false

    private static let gap: CGFloat = 20
    private static let margin: CGFloat = 60
    private static let headerHeight: CGFloat = 50
    private static let padding: CGFloat = 14

    var body: some View {
        let audio = inputs.audioRows
        let subtitles = reader.rows(inputs: inputs)
        let audioWidth = TVDetailTracksRowLayout.columnWidth(for: audio)
        let subtitleWidth = TVDetailTracksRowLayout.columnWidth(for: subtitles, minimum: 420)
        let width = audioWidth + subtitleWidth + 16 + Self.padding * 2
        GeometryReader { proxy in
            let bottom = anchor.minY - Self.gap
            let available = bottom - Self.margin - Self.headerHeight - Self.padding * 2
            let x = min(max(anchor.midX - width / 2, Self.margin), proxy.size.width - Self.margin - width)
            HStack(alignment: .top, spacing: 16) {
                column("Audio", rows: audio, prefix: "audio", width: audioWidth, available: available) { EmptyView() }
                column("Subtitles", rows: subtitles, prefix: "subtitles", width: subtitleWidth, available: available) {
                    if inputs.fileContext != nil {
                        // Nothing is sent to OpenSubtitles until focus gets here.
                        TVDetailOpenSubtitlesMenu(context: inputs.fileContext, canSearch: hasReachedSearch)
                            .menuStyle(.button)
                            .buttonStyle(TVDetailTracksRowStyle(isSelected: false))
                            .focused($focusedRow, equals: "find")
                    }
                }
            }
            .padding(Self.padding)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 40, y: 24)
            .scaleEffect(isShown || reduceMotion ? 1 : 0.94, anchor: .bottom)
            .opacity(isShown ? 1 : 0)
            .frame(width: width)
            .frame(height: max(0, bottom), alignment: .bottom)
            .padding(.leading, x)
        }
        .ignoresSafeArea()
        .defaultFocus($focusedRow, "audio-" + (audio.first(where: \.isSelected) ?? audio.first)!.id)
        .onAppear { withAnimation(.smooth(duration: 0.26)) { isShown = true } }
        .onChange(of: focusedRow) { _, row in
            if row == "find" { hasReachedSearch = true }
        }
        .onExitCommand { dismiss() }
    }

    private func column(_ title: LocalizedStringKey, rows: [TVDetailTrackRow], prefix: String, width: CGFloat,
                        available: CGFloat, @ViewBuilder footer: () -> some View) -> some View {
        let hasFooter = prefix == "subtitles" && inputs.fileContext != nil
        let content = CGFloat(rows.count + (hasFooter ? 1 : 0)) * TVDetailTracksRowLayout.height
        return VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.vividSecondaryText)
                .padding(.horizontal, 22)
                .frame(height: Self.headerHeight)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if let action = row.action {
                            Button {
                                action()
                                if !row.keepsOpen { dismiss() }
                            } label: {
                                TVDetailTracksRowLabel(row: row)
                            }
                            .buttonStyle(TVDetailTracksRowStyle(isSelected: row.isSelected))
                            .focused($focusedRow, equals: "\(prefix)-\(row.id)")
                            .accessibilityAddTraits(row.isSelected ? .isSelected : [])
                        } else {
                            TVDetailTracksRowLabel(row: row)
                                .foregroundStyle(Color.vividSecondaryText)
                                .frame(height: TVDetailTracksRowLayout.height)
                        }
                    }
                    footer()
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: width, height: min(content, max(TVDetailTracksRowLayout.height, available)))
        }
        .frame(width: width, alignment: .leading)
        .focusSection()
    }
}

/// Sizes for the panel's rows.
@MainActor
private enum TVDetailTracksRowLayout {
    static let height: CGFloat = 66
    static let inset: CGFloat = 22
    static let tick: CGFloat = 30
    static let spacing: CGFloat = 16
    static let detailGap: CGFloat = 36
    static let titleFont = UIFont.systemFont(ofSize: 28, weight: .medium)
    static let detailFont = UIFont.systemFont(ofSize: 25)

    /// Wide enough for the longest row, within reason.
    static func columnWidth(for rows: [TVDetailTrackRow], minimum: CGFloat = 340) -> CGFloat {
        let widest = rows.map { row -> CGFloat in
            let title = (row.title as NSString).size(withAttributes: [.font: titleFont]).width
            let detail = row.detail.flatMap { $0.isEmpty ? nil : $0 }
                .map { ($0 as NSString).size(withAttributes: [.font: detailFont]).width + detailGap } ?? 0
            return title + detail
        }.max() ?? 0
        return min(max(minimum, (widest + inset * 2 + tick + spacing + 4).rounded(.up)), 760)
    }
}

private struct TVDetailTracksRowLabel: View {
    let row: TVDetailTrackRow

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: row.title)
                .layoutPriority(1)
            if let detail = row.detail, !detail.isEmpty {
                Spacer(minLength: TVDetailTracksRowLayout.detailGap)
                Text(verbatim: detail)
                    .font(.system(size: 25))
                    .opacity(0.62)
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 28, weight: .medium))
        .lineLimit(1)
        .padding(.leading, row.action == nil ? TVDetailTracksRowLayout.inset + TVDetailTracksRowLayout.tick + TVDetailTracksRowLayout.spacing : 0)
        .padding(.trailing, row.action == nil ? TVDetailTracksRowLayout.inset : 0)
    }
}

/// White with black text while focused, with a tick on the row in use.
private struct TVDetailTracksRowStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, isSelected: isSelected, isPressed: configuration.isPressed)
    }

    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        let isSelected: Bool
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            HStack(spacing: TVDetailTracksRowLayout.spacing) {
                Image(systemName: "checkmark")
                    .font(.system(size: 23, weight: .semibold))
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: TVDetailTracksRowLayout.tick)
                label
                    .font(.system(size: 28, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, TVDetailTracksRowLayout.inset)
            .frame(height: TVDetailTracksRowLayout.height)
            .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white)
                    .opacity(isFocused ? 1 : 0)
            }
            .contentShape(Rectangle())
            .opacity(isPressed ? 0.8 : 1)
            .focusEffectDisabled()
        }
    }
}

extension TVDetailSelectorInputs {
    /// Auto, then every track in the file. Only one is ticked: Auto until a
    /// track is picked.
    @MainActor
    var audioRows: [TVDetailTrackRow] {
        let preference = DetailPlaybackFormatting.audioPreference(for: version, seriesID: seriesID)
        let options: [DetailPlaybackFormatting.AudioOption] = DetailPlaybackFormatting.audioOptions(
            version: version, selectedAudioTrackIndex: audioPick, preferredLanguage: preference
        )
        let auto = TVDetailTrackRow(
            id: "auto", title: String(localized: "Auto"),
            detail: audioPick == nil ? options.first(where: \.isSelected)?.title : nil,
            isSelected: audioPick == nil
        ) { onAudio(nil) }
        return [auto] + options.map { option in
            TVDetailTrackRow(id: "\(option.ordinal)", title: option.title, detail: option.detail,
                             isSelected: audioPick != nil && option.isSelected) { onAudio(option.ordinal) }
        }
    }

    /// The sound of the track that will play: Atmos, 5.1, Stereo.
    @MainActor
    var soundLabel: String? {
        DetailPlaybackFormatting.audioSoundLabel(
            version: version, selectedAudioTrackIndex: audioPick,
            preferredLanguage: DetailPlaybackFormatting.audioPreference(for: version, seriesID: seriesID)
        )
    }

    /// "English Atmos, English subtitles", for the line under the buttons and
    /// for VoiceOver. Nil until the page knows the file.
    @MainActor
    var tracksSummary: String? {
        guard version != nil else { return nil }
        let audio = DetailPlaybackFormatting.audioShortLabel(
            version: version, selectedAudioTrackIndex: audioPick,
            preferredLanguage: DetailPlaybackFormatting.audioPreference(for: version, seriesID: seriesID)
        )
        // The automatic pick is named here without "Auto", which the panel says.
        let subtitles = LucidSubtitleInventory.shared.selectionLabel(
            context: fileContext,
            fallback: subtitlePick == nil
                ? DetailPlaybackFormatting.automaticSubtitleOutcome(version: version, selectedAudioTrackIndex: audioPick, seriesID: seriesID)
                : subtitleFallback
        )
        let isOff = subtitles == String(localized: "Off")
        guard let audio else { return isOff ? String(localized: "Subtitles off") : subtitles }
        return isOff
            ? String(localized: "\(audio), subtitles off", comment: "The audio track a title will play with, and no subtitles, e.g. English Atmos, subtitles off")
            : String(localized: "\(audio), \(subtitles) subtitles", comment: "The audio track and subtitles a title will play with, e.g. English Atmos, English subtitles")
    }
}
#endif
