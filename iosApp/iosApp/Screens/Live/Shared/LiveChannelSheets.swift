#if os(iOS)
import SwiftUI

/// What pressing and holding a channel shows: starting its title again,
/// rejoining it, changing it, moving it and removing it.
struct LiveChannelMenuSheet: View {
    let channel: LiveChannel
    @Binding var sheet: LiveSheet?
    /// Edit Channel's titles are loading.
    let isLoadingEdit: Bool
    let hasFailedEdit: Bool
    @Binding var fitted: CGFloat
    let onEdit: () -> Void

    @Environment(\.liveSheetIsWide) private var isWide
    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared

    private var index: Int? { store.channels.firstIndex { $0.id == channel.id } }
    /// Playing here, and no longer where the timetable is.
    private var isBehind: Bool { playback.channelID == channel.id && !playback.isWithTimetable }
    private var playsInOrder: Bool { channel.source.kind == .series && channel.options.playsInOrder }

    var body: some View {
        VStack(spacing: 0) {
            LiveSheetHeader(title: channel.name, onClose: { sheet = nil })
            LiveSheetGroup {
                row("Start Over", "arrow.counterclockwise") {
                    sheet = nil
                    playback.startOver(channel: channel.id)
                }
                if isBehind {
                    row("Back to Live", VividSymbol.live) {
                        sheet = nil
                        playback.backToLive(channel: channel.id)
                    }
                }
                Button(action: onEdit) {
                    LiveSheetRow(title: hasFailedEdit ? "Couldn’t Load. Try Again" : "Edit Channel") {
                        if isLoadingEdit {
                            ProgressView().tint(.white).frame(width: 24)
                        } else {
                            LiveSheetRowIcon(symbol: isWide ? "ellipsis" : "gearshape")
                        }
                    }
                }
                .buttonStyle(LiveSheetRowStyle())
                .disabled(isLoadingEdit)
                if !playsInOrder {
                    row("Shuffle Again", "shuffle") {
                        sheet = nil
                        store.shuffleAgain(channel.id)
                        // What was playing has no place in the new order.
                        if playback.channelID == channel.id { playback.backToLive(channel: channel.id) }
                    }
                }
                if let index, index > 0 {
                    row("Move Up", "chevron.up") {
                        sheet = nil
                        store.move(channel.id, by: -1)
                    }
                }
                if let index, index < store.channels.count - 1 {
                    row("Move Down", "chevron.down") {
                        sheet = nil
                        store.move(channel.id, by: 1)
                    }
                }
                row("Remove", "trash") {
                    sheet = nil
                    if playback.channelID == channel.id { playback.stop() }
                    store.remove(channel.id)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, isWide ? 24 : 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .liveSheetFits($fitted)
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LiveSheetRow(title: title) { LiveSheetRowIcon(symbol: symbol) }
        }
        .buttonStyle(LiveSheetRowStyle())
    }
}

/// A title that's on later, with Watch Now to play it from its beginning.
struct LiveProgrammeSheet: View {
    let programme: LiveProgramme
    @Binding var fitted: CGFloat
    let onClose: () -> Void

    @Environment(\.liveSheetIsWide) private var isWide
    @State private var store = LiveStore.shared

    var body: some View {
        VStack(spacing: 0) {
            LiveSheetHeader(title: store.channel(programme.channelID)?.name ?? "", onClose: onClose)
            VStack(alignment: .leading, spacing: 0) {
                picture
                    .padding(.bottom, 16)
                Text(verbatim: programme.title.title)
                    .vividFont(size: 24, weight: .bold)
                    .foregroundStyle(Color.vividTextPrimary)
                    .lineLimit(2)
                Group {
                    Text(verbatim: about)
                    Text(verbatim: when).monospacedDigit()
                }
                .vividFont(size: 15, weight: .medium)
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .padding(.top, 2)
                if let overview = LiveSpoilers.overview(of: programme), !overview.isEmpty {
                    Text(verbatim: overview)
                        .vividFont(size: 15)
                        .foregroundStyle(Color.vividTextBody)
                        .lineLimit(4)
                        .padding(.top, 10)
                }
                Button {
                    onClose()
                    LivePlayback.shared.play(programme)
                } label: {
                    Label("Watch Now", systemImage: "play.fill")
                }
                .buttonStyle(LiveSheetMainButtonStyle(isBright: isWide))
                .padding(.top, 20)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, isWide ? 24 : 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .liveSheetFits($fitted)
    }

    /// iPhone shows the episode itself, softened if the viewer hides
    /// spoilers. The wide guide keeps to the title's backdrop, as its top
    /// does.
    private var picture: some View {
        let still = isWide ? nil : programme.episode?.stillURL
        let isCovered = still != nil && (programme.episode.map { LiveSpoilers.coversPicture(of: $0) } ?? false)
        let url = still ?? programme.title.backdropURL
        let hash = still == nil ? programme.title.backdropThumbhash : programme.episode?.stillThumbhash
        return Color.white.opacity(0.06)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let url {
                    AsyncImageView(
                        url: url, thumbhash: hash, placeholderStyle: .clear,
                        decodeSize: isCovered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : nil,
                        softening: isCovered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
    }

    /// An episode's number and name, or a film's year and genres.
    private var about: String {
        if let episode = programme.episode {
            let number = String(localized: "S\(String(episode.season)):E\(String(episode.number))",
                                comment: "Season and episode number, for example S1:E3")
            return String(localized: "\(number) · \(LiveSpoilers.title(of: programme))")
        }
        let genres = programme.title.genres.prefix(2).formatted(.list(type: .and, width: .narrow))
        return [programme.title.year.map { String($0) }, genres.isEmpty ? nil : genres].compactMap { $0 }.joined(separator: " · ")
    }

    /// Its times, with the day when that isn't today.
    private var when: String {
        let start = programme.start.formatted(date: .omitted, time: .shortened)
        let end = programme.end.formatted(date: .omitted, time: .shortened)
        let range = String(localized: "\(start) to \(end)", comment: "A time range in Live, for example 8:43 pm to 11:29 pm")
        if Calendar.current.isDate(programme.start, inSameDayAs: .now) { return range }
        return programme.start.formatted(.dateTime.weekday(.wide)) + ", " + range
    }
}
#endif
