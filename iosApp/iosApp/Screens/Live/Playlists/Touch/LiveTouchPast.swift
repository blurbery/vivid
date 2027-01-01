#if os(iOS)
import SwiftUI
import UIKit

/// What a channel's menu offers of its past, in order. Nothing for a channel
/// whose service keeps none.
enum LiveTouchPastOffer: Hashable {
    case startOver(LiveBroadcast)
    case programmes(LiveBroadcast)
    case backToLive(LiveBroadcast)

    /// As the menu opens, so it's the channel as it is then.
    @MainActor
    static func rows(for item: LivePlaylistGuideItem) -> [LiveTouchPastOffer] {
        guard item.kind == .broadcast, let channel = LivePlaylistStore.shared.broadcast(item.id) else { return [] }
        let playback = LiveBroadcastPlayback.shared
        return rows(for: channel, hasPast: playback.hasPast(channel), canStartOver: playback.canStartOver(channel),
                    standing: playback.channelID == channel.id ? playback.player?.standing : nil)
    }

    /// - Parameter standing: where the viewer is on this channel. Nil when it
    ///   isn't the one that's on.
    static func rows(for channel: LiveBroadcast, hasPast: Bool, canStartOver: Bool, standing: LiveStanding?) -> [LiveTouchPastOffer] {
        guard hasPast else { return [] }
        return (canStartOver ? [.startOver(channel)] : []) + [.programmes(channel)] + (standing?.isBehind == true ? [.backToLive(channel)] : [])
    }

    var title: String {
        switch self {
        case .startOver: String(localized: "Start Over")
        case .programmes: LiveTouchPastText.programmes
        case .backToLive: String(localized: "Back to Live", comment: "Live: rejoins a channel at the point its timetable has reached")
        }
    }

    var symbol: String {
        switch self {
        case .startOver: "backward.end.fill"
        case .programmes: LivePlaylistGuideCell.pastSymbol
        case .backToLive: "dot.radiowaves.left.and.right"
        }
    }

    /// The menu may have been open for a while, so each asks again: a channel
    /// that can't do it any more does nothing.
    @MainActor
    func perform() {
        let playback = LiveBroadcastPlayback.shared
        switch self {
        case .startOver(let channel): playback.startOver(channel)
        case .programmes(let channel): if playback.hasPast(channel) { LiveTouchPast.shared.open(channel) }
        case .backToLive(let channel): if playback.channelID == channel.id { playback.backToLive() }
        }
    }
}

/// A guide that knows where its rows are.
@MainActor
protocol LiveTouchPastRows: AnyObject {
    /// In the window. Nil for a channel with no row on screen.
    func rowInWindow(of channelID: String) -> CGRect?
}

/// Past Programmes on the page: which channel's is open, and the row it's
/// for. It belongs to neither layout, so a fold or a resize swaps the guide
/// under an open list and leaves it as it is.
@MainActor
@Observable
final class LiveTouchPast {
    static let shared = LiveTouchPast()

    /// The list that's open. Nil when none is.
    private(set) var list: LivePastProgrammes?
    /// The channel's row in the window, which a popover points at. Once the
    /// row has gone it's where it last was.
    private(set) var row: CGRect?
    @ObservationIgnored private weak var guide: (any LiveTouchPastRows)?
    @ObservationIgnored private let store: LivePlaylistStore
    /// The rows on the screen, and the first of them as the list changes
    /// between a popover and a sheet.
    @ObservationIgnored weak var seen: LiveTouchPastSeen?
    @ObservationIgnored private(set) var browsed: Date?
    /// What to do once the sheet has finished going.
    @ObservationIgnored private var afterwards: (() -> Void)?

    init(store: LivePlaylistStore = .shared) { self.store = store }

    func open(_ channel: LiveBroadcast) {
        close()
        afterwards = nil
        let list = LivePastProgrammes(channel, store: store)
        list.open()
        row = guide?.rowInWindow(of: channel.id)
        self.list = list
    }

    /// `then` waits for the sheet to have gone: the screen turns for a picture
    /// that fills it, which it can't under a sheet.
    func close(then next: (() -> Void)? = nil) {
        guard let list else { return }
        afterwards = next
        list.close()
        self.list = nil
        browsed = nil
    }

    /// The list is about to be made again, in its other shape.
    func keepPlace() { browsed = seen?.topmost ?? browsed }

    /// The list is off the screen.
    func closed() {
        let next = afterwards
        afterwards = nil
        next?()
    }

    /// The guide on the page, each time it's laid out.
    func stand(by guide: any LiveTouchPastRows) {
        // One that's being swapped for another is laid out on its way out.
        guard (guide as? UIView)?.window != nil else { return }
        self.guide = guide
        guard list != nil else { return }
        // Laid out as the page is being drawn, which isn't the time to change
        // what it's drawn from.
        Task { [weak self] in self?.follow() }
    }

    private func follow() {
        guard let list, let row = guide?.rowInWindow(of: list.channel.id), row != self.row else { return }
        self.row = row
    }

    /// Whether the open list's channel still has a past: its playlist may have
    /// gone, or be another profile's.
    var hasItsChannel: Bool { list.map { store.reach(of: $0.channel) != nil } ?? true }
}

// MARK: - On the page

/// Opens Past Programmes: a popover from the channel's row where the guide
/// leaves room beside it, and a sheet on the iPhone's page, whose rows are as
/// wide as the screen.
///
/// As the iPhone Duo folds or a window is made narrower the system turns an
/// open popover into a sheet by itself. Where it wouldn't, as with the open Duo
/// turned upright, one goes and the other opens in its place.
struct LiveTouchPastPresenter: View {
    @State private var past = LiveTouchPast.shared
    @State private var playback = LiveBroadcastPlayback.shared
    /// How the list is shown. It changes only while none is on the screen.
    @State private var shape = Shape.popover
    /// How it should be, for the page as it is now.
    @State private var wanted = Shape.popover
    @State private var isOnScreen = false
    /// The size of the page, nil until it's known.
    @State private var page: CGSize?
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.layoutDirection) private var direction
    @Environment(AppRouter.self) private var router

    enum Shape {
        case popover, sheet

        /// - Parameters:
        ///   - isRegular: the system keeps a popover as one.
        ///   - isWide: the rows end part-way across the page.
        static func next(after shape: Shape, isRegular: Bool, isWide: Bool) -> Shape {
            if isWide { return .popover }
            return isRegular ? .sheet : shape
        }
    }

    private var isRegular: Bool { width == .regular && height == .regular }
    private var fitting: Shape { .next(after: shape, isRegular: isRegular, isWide: (page?.width ?? 0) >= LivePage.wideWidth) }

    private func open(as shape: Shape) -> Binding<LivePastProgrammes?> {
        Binding(get: { self.shape == shape && wanted == shape ? past.list : nil },
                // One that's making way for the other is still open.
                set: { if $0 == nil, self.shape == shape, wanted == shape { past.close() } })
    }

    private func content(_ list: LivePastProgrammes) -> some View {
        LiveTouchPastList(list: list, past: past, isPopover: shape == .popover && isRegular, height: (page?.height ?? 0) < 760 ? 440 : 520) {
            isOnScreen = false
            shape = wanted
        }
        .environment(\.layoutDirection, direction)
        .presentationDetents([.medium, .vividGlassTall])
        .presentationDragIndicator(.visible)
        .presentationCompactAdaptation(.sheet)
        .onAppear { isOnScreen = true }
    }

    var body: some View {
        GeometryReader { proxy in
            let page = proxy.frame(in: .global)
            let row = past.row ?? CGRect(x: page.midX, y: page.midY, width: 1, height: 1)
            let isMirrored = direction == .rightToLeft
            // The row's end at the now line, where the arrow goes. Placed by
            // the window's own sides, which never mirror.
            Color.clear
                .frame(width: 1, height: max(1, row.height))
                .popover(item: open(as: .popover), arrowEdge: isMirrored ? .trailing : .leading) { content($0) }
                .position(x: (isMirrored ? row.minX : row.maxX) - page.minX, y: row.midY - page.minY)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { page = $0 }
        .environment(\.layoutDirection, .leftToRight)
        .sheet(item: open(as: .sheet)) { content($0) }
        .onChange(of: fitting, initial: true) { _, fitting in
            wanted = fitting
            // The one on the screen says when it has gone.
            if isOnScreen { past.keepPlace() } else { shape = fitting }
        }
        // A second press on what's playing opens it full screen, and a channel
        // can be opened from elsewhere too. The list doesn't go with it.
        .onChange(of: playback.fillsScreen) { _, fills in if fills { past.close() } }
        .onChange(of: past.hasItsChannel) { _, has in if !has { past.close() } }
        .onChange(of: past.list?.id) { old, new in
            // The shell closes an open tab bar under a tab's own sheet.
            if old == nil, new != nil { router.tabSheetDidPresent() }
        }
        .onDisappear { past.close() }
    }
}

extension LivePastProgrammes: Identifiable {}

/// Which programmes' rows a list has on the screen.
@MainActor
final class LiveTouchPastSeen {
    var rows: Set<Date> = []
    /// The newest is the first.
    var topmost: Date? { rows.max() }
}

/// Past Programmes for one channel: whose it is, then what has been on.
private struct LiveTouchPastList: View {
    let list: LivePastProgrammes
    let past: LiveTouchPast
    let isPopover: Bool
    let height: CGFloat
    let onGone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: LiveTouchPastText.programmes)
                        .vividFont(size: 17, weight: .semibold)
                        .foregroundStyle(Color.vividTextPrimary)
                    Text(verbatim: LiveBroadcastCaption.channelAlone(list.channel))
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividSecondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if !isPopover {
                    LivePhoneRoundButton(symbol: "xmark") { past.close() }
                        .accessibilityLabel(Text("Close"))
                }
            }
            .padding(.leading, LiveTouchPastRowList.inset)
            .padding(.trailing, isPopover ? LiveTouchPastRowList.inset : 14)
            .padding(.top, isPopover ? 16 : 20)
            .padding(.bottom, isPopover ? 10 : 8)
            if isPopover { Divider() }
            LiveTouchPastRowList(list: list, playback: .shared, past: past, onPress: press)
        }
        .frame(width: isPopover ? 350 : nil, height: isPopover ? height : nil)
        .accessibilityAction(.escape) { past.close() }
        .onDisappear {
            past.closed()
            onGone()
        }
    }

    /// The first press plays it in the preview, and a second opens it full
    /// screen. A sheet goes, so the preview can be seen. A popover leaves the
    /// preview in sight, and stays for another press.
    private func press(_ programme: LivePastProgramme, isPlaying: Bool) {
        let among = list.days.flatMap(\.programmes), channel = list.channel
        let play = { LiveBroadcastPlayback.shared.press(programme, among: among, on: channel) }
        if isPopover { return play() }
        // Something else may have covered the page and stopped it meanwhile.
        guard !isPlaying else { return past.close { if LiveBroadcastPlayback.shared.channelID == channel.id { play() } } }
        past.close()
        play()
    }
}

private struct LiveTouchPastPlaying: View {
    @Binding var playing: Date?
    let find: () -> Date?

    var body: some View {
        Color.clear.onChange(of: find(), initial: true) { _, now in playing = now }
    }
}

/// What has been on a channel, newest first under each day, on the page and
/// over the picture alike.
struct LiveTouchPastRowList: View {
    let list: LivePastProgrammes
    let playback: LiveBroadcastPlayback
    /// On the page, where the list can change its shape. Nil over the picture.
    var past: LiveTouchPast?
    /// Over the picture, where there's less room.
    var isOverPicture = false
    /// One was pressed, and whether it's what's playing already.
    let onPress: (_ programme: LivePastProgramme, _ isPlaying: Bool) -> Void

    static let inset: CGFloat = 24
    private static let space = "live.past"
    @State private var hasOpened = false
    @State private var seen = LiveTouchPastSeen()
    /// The row that's playing.
    @State private var playing: Date?
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The times' column, which grows with them so the titles stay in line.
    static func timeWidth(_ typeSize: DynamicTypeSize) -> CGFloat {
        82 * VividTextStyle(size: 15, weight: .medium).scaledSize(for: typeSize) / 15
    }

    /// The programme that's on, when it's one of these. By the moment on the
    /// screen, as a press goes: an hour nothing is known about can begin and
    /// end at other times than the guide says.
    static func playing(in days: [LivePastDay], at moment: Date?) -> Date? {
        guard let moment else { return nil }
        return days.lazy.flatMap(\.programmes).first { $0.start <= moment && moment < $0.end }?.id
    }

    private var moment: Date? {
        guard playback.channelID == list.channel.id, let player = playback.player, player.isInPast else { return nil }
        return player.standing?.moment ?? player.moment
    }

    var body: some View {
        let days = list.days
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    message
                    ForEach(days) { day in
                        Section {
                            ForEach(day.programmes) { programme in
                                row(programme)
                                    .onAppear { seen.rows.insert(programme.id) }
                                    .onDisappear { seen.rows.remove(programme.id) }
                            }
                        } header: {
                            LiveTouchPastHeading(title: LiveTouchPastText.heading(day.date, now: .now), space: Self.space)
                        }
                    }
                }
                // The first heading isn't at the top until something has
                // passed under it.
                .padding(.top, 2)
                .padding(.bottom, 24)
            }
            .coordinateSpace(.named(Self.space))
            .onChange(of: days.isEmpty, initial: true) { _, isEmpty in
                // At the most recent, or at what's playing.
                guard !isEmpty, !hasOpened else { return }
                hasOpened = true
                past?.seen = seen
                // Or where the viewer was, in its other shape.
                if let browsed = past?.browsed { return scroller.scrollTo(browsed, anchor: UnitPoint(x: 0.5, y: 0.08)) }
                guard let playing = Self.playing(in: days, at: moment) else { return }
                scroller.scrollTo(playing, anchor: UnitPoint(x: 0.5, y: 0.35))
            }
            // Read apart from the rows, as the moment changes every second.
            .background { LiveTouchPastPlaying(playing: $playing) { Self.playing(in: list.days, at: moment) } }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in list.regroup() }
        }
    }

    /// Over the rows when there's something to say. Without it the list is
    /// only the rows.
    @ViewBuilder
    private var message: some View {
        switch list.state {
        case .loading:
            VividLoadingDots(compact: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Loading…"))
        case .listed:
            if playback.pastSeemsDown(list.channel) { line(LiveTouchPastText.seemsDown) }
        case .empty:
            line(String(localized: "Nothing to Play", comment: "A Live channel with no titles that can play"))
        case .failed:
            VStack(alignment: .leading, spacing: 10) {
                line(String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded"))
                Button { list.tryAgain() } label: {
                    Text("Try Again")
                        .vividFont(size: 15, weight: .semibold)
                        .foregroundStyle(Color.vividTextPrimary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Color.white.opacity(0.1), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(LivePhonePressStyle())
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 8)
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .vividFont(size: 15)
            .foregroundStyle(Color.vividSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.inset)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }

    private func row(_ programme: LivePastProgramme) -> some View {
        let isPlaying = programme.id == playing
        let title = programme.title ?? LivePlaylistGuideRow(state: .listed).words
        return Button { onPress(programme, isPlaying) } label: {
            HStack(spacing: 0) {
                Text(verbatim: LiveGuideText.time(programme.start))
                    .vividFont(size: isOverPicture ? 14 : 15, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(programme.isKept ? 0.46 : 0.3))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.trailing, 8)
                    .frame(minWidth: Self.timeWidth(typeSize), alignment: .leading)
                Text(verbatim: title)
                    .vividFont(size: isOverPicture ? 16 : 17, weight: .medium)
                    .foregroundStyle(Color.white.opacity(!programme.isKept ? 0.35 : programme.title == nil ? 0.6 : 0.95))
                    .lineLimit(1)
                if isPlaying {
                    Image(uiImage: LivePlaylistGuideCell.Tile.bars)
                        .resizable()
                        .frame(width: LivePlaylistGuideCell.Tile.barsSize.width, height: LivePlaylistGuideCell.Tile.barsSize.height)
                        .padding(.leading, 9)
                }
                Spacer(minLength: 0)
                if !programme.isKept {
                    Text("Unavailable")
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividTextTertiary)
                        .lineLimit(1)
                        .padding(.leading, 8)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, Self.inset)
            .frame(minHeight: isOverPicture ? 44 : 48)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(isPlaying ? 0.11 : 0))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LivePhonePressStyle())
        .disabled(!programme.isKept)
        .id(programme.id)
        .accessibilityLabel(Text(verbatim: "\(LiveGuideText.time(programme.start)), \(title)"))
        .accessibilityValue(programme.isKept ? Text(verbatim: LiveTouchPastText.spokenLength(programme.end.timeIntervalSince(programme.start))) : Text("Unavailable"))
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
    }
}

/// A day's name, which holds at the top while its rows pass under it. Only
/// then does it need something behind it.
private struct LiveTouchPastHeading: View {
    let title: String
    let space: String
    @State private var isStuck = false

    var body: some View {
        Text(verbatim: title)
            .vividFont(size: 13, weight: .semibold)
            .foregroundStyle(Color.vividSecondaryText)
            .lineLimit(1)
            .padding(.horizontal, LiveTouchPastRowList.inset)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if isStuck { Rectangle().fill(.ultraThinMaterial) } }
            .onGeometryChange(for: Bool.self) { $0.frame(in: .named(space)).minY < 1 } action: { isStuck = $0 }
            .accessibilityAddTraits(.isHeader)
    }
}
#endif
