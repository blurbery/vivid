#if os(iOS)
import SwiftUI

/// The channels that can be added, and what the two ways of listing them
/// share. It's made as multiview opens and lasts as long, so a fold or a turn
/// swaps the row for the list and keeps the category.
@MainActor
@Observable
final class LiveMultiviewTouchDesk {
    /// Nil until the screen has appeared, as making it asks the playlists for
    /// their lists.
    private(set) var channels: LiveMultiviewChannels?
    @ObservationIgnored let logos = LiveChannelLogos(ground: LiveTouchPhoneMetrics.tileGround)
    /// The line that says why was asked for, and lights up for a moment.
    private(set) var flash: LiveMultiview.Limit?
    /// A card on its way up under a finger.
    var ghost: Ghost?
    /// Goes up each minute, as some rows count them down.
    private(set) var minute = LiveMultiviewTouchDesk.minute(of: .now)
    /// Where a channel's tile was as it was added, for its picture to start
    /// from.
    @ObservationIgnored var origins: [String: LiveMultiviewLayout.Place] = [:]
    /// Channels whose tiles are on their way from a card, in front of the
    /// pictures they pass.
    private(set) var arriving: Set<String> = []
    /// How many views have each channel on screen. A row that's swapped for
    /// another arrives before the one it replaces has gone.
    @ObservationIgnored private var onScreen: [String: Int] = [:]
    @ObservationIgnored private var isTelling = false
    @ObservationIgnored private var fading: Task<Void, Never>?

    struct Ghost: Equatable {
        var card: LiveMultiviewChannels.Card
        var frame: CGRect
        var radius: CGFloat
    }

    func prepare() {
        if channels == nil { channels = LiveMultiviewChannels() }
    }

    private static func minute(of date: Date) -> Int { Int((date.timeIntervalSince1970 / 60).rounded(.down)) }

    func say(_ limit: LiveMultiview.Limit) {
        fading?.cancel()
        flash = limit
        UIAccessibility.post(notification: .announcement, argument: LiveMultiviewText.line(limit))
        fading = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.flash = nil
        }
    }

    func sends(_ id: String, from place: LiveMultiviewLayout.Place) {
        origins[id] = place
        arriving.insert(id)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.arriving.remove(id)
        }
    }

    /// Only the cards on screen ask what their channels have on.
    func came(_ id: String) {
        onScreen[id, default: 0] += 1
        tell()
    }

    func went(_ id: String) {
        onScreen[id] = onScreen[id].flatMap { $0 > 1 ? $0 - 1 : nil }
        tell()
    }

    private func tell() {
        guard !isTelling else { return }
        isTelling = true
        Task { [weak self] in
            guard let self else { return }
            self.isTelling = false
            self.channels?.show(Array(self.onScreen.keys))
        }
    }

    func choose(_ kind: LiveMultiviewChannels.Category.Kind) {
        channels?.choose(kind)
        tell()
    }

    /// Words and times, for as long as the channels are up.
    func keepTime() async {
        prepare()
        guard let channels else { return }
        // In order again each time they open, and never while they're up.
        choose(channels.chosen)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { break }
            channels.tick()
            let now = Self.minute(of: .now)
            if now != minute { minute = now }
        }
        channels.stop()
        NotificationCenter.default.post(name: .livePlaylistGuideIsFree, object: nil)
    }
}

extension Notification.Name {
    /// Multiview has stopped asking about its own cards. The playlists' guide
    /// asks about one page's rows at a time, so the Live page says again which
    /// are on screen.
    static let livePlaylistGuideIsFree = Notification.Name("vivid.livePlaylistGuideIsFree")
}

/// What a card or a row needs to know of its channel's place in multiview.
struct LiveMultiviewTouchMark: Equatable {
    var isOn: Bool
    var isOnly: Bool
    var limit: LiveMultiview.Limit?

    var isOff: Bool { !isOn && limit != nil }
    /// Nothing for the only one on, or for one that can't be added.
    var symbol: String? { isOn ? (isOnly ? nil : "minus") : limit == nil ? "plus" : nil }
}

// MARK: - The categories

/// The bar of categories, as Live's bar of times is on iPhone: the chosen one
/// is a near-white capsule that slides to the next, and the bar slides to keep
/// it in view.
struct LiveMultiviewTouchCategories: View {
    let categories: [LiveMultiviewChannels.Category]
    let chosen: LiveMultiviewChannels.Category.Kind
    let height: CGFloat
    let type: CGFloat
    let choose: (LiveMultiviewChannels.Category.Kind) -> Void
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 2) {
                    ForEach(categories) { item($0) }
                }
                .padding(.horizontal, 4)
                .frame(height: height)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(chosen, anchor: .center) }
            .onChange(of: chosen) { _, chosen in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { proxy.scrollTo(chosen, anchor: .center) }
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .background { LiveMultiviewTouchBar() }
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: chosen)
    }

    private func item(_ category: LiveMultiviewChannels.Category) -> some View {
        let isChosen = category.kind == chosen
        return Button { choose(category.kind) } label: {
            Text(verbatim: category.title)
                .vividFont(size: type, weight: .semibold)
                .foregroundStyle(isChosen ? Color.black : Color.white.opacity(0.62))
                .lineLimit(1)
                .padding(.horizontal, type < 15 ? 12 : 14)
                .frame(height: height - 8)
                .background {
                    if isChosen {
                        Capsule().fill(Color.white.opacity(0.93))
                            .matchedGeometryEffect(id: "chosen", in: space)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .id(category.kind)
    }
}

/// The two layouts beside the categories, in the same bar: one large, or all
/// the same size.
struct LiveMultiviewTouchStyles: View {
    let chosen: LiveMultiviewLayout.Style
    let count: Int
    let isUpright: Bool
    let choose: (LiveMultiviewLayout.Style) -> Void
    var height: CGFloat = 40
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func tall(_ height: CGFloat) -> Self {
        var bar = self
        bar.height = height
        return bar
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(LiveMultiviewLayout.Style.allCases, id: \.self) { style in
                let isChosen = style == chosen
                Button { choose(style) } label: {
                    LiveMultiviewLayoutIcon(style: style, count: count, isUpright: isUpright, height: height < 40 ? 14 : 16)
                        .foregroundStyle(isChosen ? Color.black : Color.white.opacity(0.62))
                        .frame(width: height < 40 ? 38 : 42, height: height - 8)
                        .background {
                            if isChosen { Capsule().fill(Color.white.opacity(0.93)).matchedGeometryEffect(id: "chosen", in: space) }
                        }
                        // As tall as the bar, and a little over it.
                        .frame(height: max(44, height))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: LiveMultiviewText.style(style)))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .frame(height: height)
        .background { LiveMultiviewTouchBar() }
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: chosen)
        .fixedSize()
    }
}

/// What the categories and the layouts stand on.
private struct LiveMultiviewTouchBar: View {
    var body: some View {
        if #available(iOS 26, *) {
            Color.clear.vividGlass(in: Capsule())
        } else {
            Capsule().fill(Color.white.opacity(0.09))
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
        }
    }
}

/// Why nothing more can be added, or what each one costs.
struct LiveMultiviewTouchLine: View {
    let text: String
    let size: CGFloat
    let isLit: Bool

    var body: some View {
        Text(verbatim: text)
            .vividFont(size: size, weight: .medium)
            .foregroundStyle(isLit ? Color.white : Color(white: 0.93).opacity(0.55))
            .animation(.easeOut(duration: 0.18), value: isLit)
    }
}

/// As wide as its words are, up to a point, where they take a second line. A
/// frame with a maximum would keep all of it from the categories.
private struct LiveMultiviewTouchWidth: Layout {
    let most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let words = subviews.first else { return .zero }
        let width = min(most, words.sizeThatFits(.unspecified).width.rounded(.up), proposal.width ?? most)
        return CGSize(width: width, height: words.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
    }
}

/// Why there are no channels. Not while a long playlist is still being read.
private struct LiveMultiviewTouchNothing: View {
    let channels: LiveMultiviewChannels

    var body: some View {
        if channels.cards.isEmpty, !channels.isReading {
            Text(verbatim: LiveMultiviewTouchRules.nothing(in: channels.chosen))
                .vividFont(size: 15, weight: .medium)
                .foregroundStyle(.white.opacity(0.55))
                .allowsHitTesting(false)
        }
    }
}

// MARK: - A row along the bottom

/// With room at the side the channels are cards along the bottom, which come
/// and go: a logo on Live's tile, with the channel's short name and what's on
/// under it.
struct LiveMultiviewTouchTray: View {
    let desk: LiveMultiviewTouchDesk
    let channels: LiveMultiviewChannels
    let tray: LiveMultiviewTouchRules.Tray
    let line: String?
    let styles: LiveMultiviewTouchStyles?
    /// At the end of the row, for the open iPhone Duo's camera.
    let cameraRoom: CGFloat
    let mark: (LiveMultiviewChannels.Card) -> LiveMultiviewTouchMark
    let hand: (LiveMultiviewChannels.Card, LiveMultiviewTouchMark) -> LiveMultiviewTouchHand
    let press: (LiveMultiviewChannels.Card) -> Void
    let hide: () -> Void
    @Environment(\.layoutDirection) private var direction

    private var base: LiveMultiviewLayout.Touch.Tray { tray.base }

    var body: some View {
        ZStack(alignment: .topLeading) {
            header
                .padding(.horizontal, max(16, base.inset - (base.barHeight < 40 ? 0 : 8)))
                .padding(.top, tray.top)
            cards
                .padding(.top, tray.cards)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(tray.typeSize)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                LiveMultiviewTouchCategories(categories: channels.categories, chosen: channels.chosen, height: tray.barHeight,
                                             type: base.nameSize < 12 ? 13 : 15, choose: desk.choose)
                if let line, !tray.lineIsUnder {
                    LiveMultiviewTouchWidth(most: 300) {
                        LiveMultiviewTouchLine(text: line, size: base.nameSize < 12 ? 12 : 14, isLit: desk.flash != nil)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(height: tray.barHeight)
                    .layoutPriority(1)
                }
                styles?.tall(tray.barHeight).transition(.opacity)
                Button(action: hide) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .vividGlass(in: Circle(), interactive: true)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LivePhonePressStyle())
                .padding(-4)
                .accessibilityLabel(Text(verbatim: LiveMultiviewTouchRules.hideChannels))
            }
            if let line, tray.lineIsUnder {
                LiveMultiviewTouchLine(text: line, size: 14, isLit: desk.flash != nil)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
            }
        }
    }

    private var cards: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: base.cardGap) {
                ForEach(channels.cards) { card in
                    let mark = mark(card)
                    LiveMultiviewTouchCard(card: card, mark: mark, tray: tray, logos: desk.logos, isLifted: desk.ghost?.card.id == card.id,
                                           hand: hand(card, mark), press: { press(card) })
                        .onAppear { desk.came(card.id) }
                        .onDisappear { desk.went(card.id) }
                }
            }
            .padding(.horizontal, base.inset)
            .padding(direction == .rightToLeft ? .leading : .trailing, cameraRoom)
        }
        .scrollIndicators(.hidden)
        .overlay(alignment: .topLeading) {
            LiveMultiviewTouchNothing(channels: channels)
                .padding(.horizontal, base.inset)
                .frame(height: base.tile.height)
        }
        // Another category starts at its first card.
        .id(channels.chosen)
        .transition(.opacity)
    }
}

private struct LiveMultiviewTouchCard: View {
    let card: LiveMultiviewChannels.Card
    let mark: LiveMultiviewTouchMark
    let tray: LiveMultiviewTouchRules.Tray
    let logos: LiveChannelLogos
    /// Its tile is under a finger, and its place waits.
    let isLifted: Bool
    let hand: LiveMultiviewTouchHand
    let press: () -> Void
    @State private var isPressed = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var base: LiveMultiviewLayout.Touch.Tray { tray.base }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveMultiviewTouchTile(card: card, size: base.tile, radius: base.tileRadius, tone: mark.isOn ? 0.2 : 0.085, logos: logos)
                .overlay(alignment: .bottomTrailing) {
                    if let symbol = mark.symbol {
                        let isSmall = base.tile.height < 80, side: CGFloat = isSmall ? 22 : 26
                        Image(systemName: symbol)
                            .font(.system(size: isSmall ? 10 : 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: side, height: side)
                            .background(.black.opacity(0.34), in: Circle())
                            .contentTransition(.symbolEffect(.replace))
                            .padding(isSmall ? 5 : 7)
                            .transition(.opacity)
                    }
                }
                .opacity(isLifted ? 0.34 : 1)
            LiveMultiviewTouchName(card: card, isOn: mark.isOn, size: base.nameSize)
                .padding(.top, LiveMultiviewTouchRules.Tray.underTile)
            Text(verbatim: card.title ?? " ")
                .vividFont(size: base.titleSize, weight: .semibold)
                .foregroundStyle(.white.opacity(0.93))
                .lineLimit(tray.titleLines)
                .opacity(card.isDim ? 0.45 : 1)
        }
        .frame(width: base.tile.width, alignment: .leading)
        .opacity(mark.isOff ? (contrast == .increased ? 0.55 : 0.34) : isPressed ? 0.75 : 1)
        .animation(.easeOut(duration: 0.2), value: mark)
        .overlay { pressing }
        .modifier(LiveMultiviewTouchCardVoice(card: card, mark: mark, press: press))
        .accessibilityShowsLargeContentViewer { Text(verbatim: [card.name, card.title].compactMap { $0 }.joined(separator: ", ")) }
    }

    private var pressing: some View {
        var hand = hand
        hand.onPress = { isPressed = $0 }
        return hand
    }
}

/// A logo on Live's tile.
struct LiveMultiviewTouchTile: View {
    let card: LiveMultiviewChannels.Card
    let size: CGSize
    let radius: CGFloat
    /// How much white is over the black.
    let tone: Double
    let logos: LiveChannelLogos

    var body: some View {
        // The most a logo takes of a tile is the same share as in the guide.
        let room = CGSize(width: (size.width * 0.7).rounded(), height: (size.height * 0.71).rounded())
        LiveMultiviewTouchLogo(address: card.channel.logoURL, room: room, logos: logos)
            .frame(width: room.width, height: room.height)
            .opacity(card.isDim ? 0.45 : 1)
            .frame(width: size.width, height: size.height)
            .background(Color.white.opacity(tone))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// The channel's short name, with LIVE, when it starts, and the bars of one
/// that's on.
private struct LiveMultiviewTouchName: View {
    let card: LiveMultiviewChannels.Card
    let isOn: Bool
    let size: CGFloat
    /// The list says when under the event.
    var saysWhen = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: card.name)
                .vividFont(size: size, weight: .semibold)
            if card.isLive { LiveMultiviewTouchLive(size: size).layoutPriority(1) }
            if saysWhen, let note = card.note {
                Text(verbatim: note)
                    .vividFont(size: size, weight: .semibold)
                    .monospacedDigit()
                    .layoutPriority(0.5)
            }
            if isOn { LiveMultiviewTouchBars().layoutPriority(1) }
        }
        .foregroundStyle(.white.opacity(0.56))
        .lineLimit(1)
    }
}

/// Live's still bars, for a channel that's on.
struct LiveMultiviewTouchBars: View {
    var body: some View {
        let size = LivePlaylistGuideCell.Tile.barsSize
        Image(uiImage: LivePlaylistGuideCell.Tile.bars)
            .resizable()
            .frame(width: size.width, height: size.height)
            .accessibilityHidden(true)
    }
}

/// One thing for VoiceOver: the channel, what's on it, whether it's on screen,
/// and what a press does.
private struct LiveMultiviewTouchCardVoice: ViewModifier {
    let card: LiveMultiviewChannels.Card
    let mark: LiveMultiviewTouchMark
    let press: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: LiveMultiviewTouchVoice.label(card)))
            .accessibilityValue(Text(verbatim: LiveMultiviewTouchVoice.value(mark)))
            .accessibilityHint(Text(verbatim: mark.symbol == nil ? "" : mark.isOn ? LiveMultiviewTouchRules.remove : LiveMultiviewText.add))
            .accessibilityAddTraits(mark.isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, press)
    }
}

enum LiveMultiviewTouchVoice {
    /// "Pitwall 01, The Headland 200, live".
    static func label(_ card: LiveMultiviewChannels.Card) -> String {
        [card.name, card.title, card.isLive ? LiveMultiviewText.live : card.note].compactMap { $0 }.joined(separator: ", ")
    }

    /// "On screen", or why it can't be added.
    @MainActor
    static func value(_ mark: LiveMultiviewTouchMark) -> String {
        mark.isOn ? LiveMultiviewText.onScreen : mark.limit.map(LiveMultiviewText.line) ?? ""
    }
}

// MARK: - A list

/// Upright the channels are Live's own rows under the pictures. They're always
/// there, as putting them away wouldn't make any picture bigger.
struct LiveMultiviewTouchList: View {
    let desk: LiveMultiviewTouchDesk
    let channels: LiveMultiviewChannels
    let width: CGFloat
    let line: String?
    let styles: LiveMultiviewTouchStyles?
    let mark: (LiveMultiviewChannels.Card) -> LiveMultiviewTouchMark
    let hand: (LiveMultiviewChannels.Card, LiveMultiviewTouchMark) -> LiveMultiviewTouchHand
    let press: (LiveMultiviewChannels.Card) -> Void
    let motion: Animation?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let metrics = LiveTouchPhoneMetrics(page: LivePhoneGuideMetrics(width: width, leading: 0, timeStart: 190, isShort: false,
                                                                        typeSize: typeSize, isRightToLeft: false))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LiveMultiviewTouchCategories(categories: channels.categories, chosen: channels.chosen, height: LiveTouchPhoneMetrics.barHeight,
                                             type: 15, choose: desk.choose)
                styles?.tall(LiveTouchPhoneMetrics.barHeight).transition(.opacity)
            }
            .padding(.horizontal, LiveTouchPhoneMetrics.barInset)
            if let line {
                LiveMultiviewTouchLine(text: line, size: 13, isLit: desk.flash != nil)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(channels.cards) { card in
                        let mark = mark(card)
                        LiveMultiviewTouchRow(card: card, mark: mark, rowHeight: metrics.rowHeight, logos: desk.logos, minute: desk.minute,
                                              hand: hand(card, mark), press: { press(card) })
                            .onAppear { desk.came(card.id) }
                            .onDisappear { desk.went(card.id) }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .overlay(alignment: .top) { LiveMultiviewTouchNothing(channels: channels).padding(.top, 36) }
            .mask {
                // Rows fade as they pass under the bar.
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .id(channels.chosen)
            .transition(.opacity)
        }
        .animation(motion, value: line)
    }
}

/// A channel as Live's own page has it on iPhone, with a plus or a minus.
private struct LiveMultiviewTouchRow: View {
    let card: LiveMultiviewChannels.Card
    let mark: LiveMultiviewTouchMark
    let rowHeight: CGFloat
    let logos: LiveChannelLogos
    /// Only so that what counts down is read again.
    let minute: Int
    let hand: LiveMultiviewTouchHand
    let press: () -> Void
    @State private var isPressed = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            LiveMultiviewTouchTile(card: card, size: LiveTouchPhoneMetrics.tileSize, radius: LiveTouchPhoneMetrics.tileRadius, tone: mark.isOn ? 0 : 0.085,
                                   logos: logos)
                .background {
                    // Darker than the row it's on, as in the guide.
                    RoundedRectangle(cornerRadius: LiveTouchPhoneMetrics.tileRadius, style: .continuous)
                        .fill(Color(uiColor: LiveTouchPhoneMetrics.tilePlayingTone))
                        .opacity(mark.isOn ? 1 : 0)
                }
                .padding(.leading, LiveTouchPhoneMetrics.tileInset)
                .padding(.trailing, LiveTouchPhoneMetrics.textGap)
            words
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: mark.symbol ?? "plus")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.12), in: Circle())
                .opacity(mark.symbol == nil ? 0 : 1)
                .padding(.leading, 12)
                .padding(.trailing, 22)
        }
        .frame(height: rowHeight)
        .background {
            RoundedRectangle(cornerRadius: LiveTouchPhoneMetrics.playingRadius, style: .continuous)
                .fill(Color(uiColor: LiveTouchPhoneMetrics.playingTone))
                .padding(.horizontal, LiveTouchPhoneMetrics.playingInset)
                .opacity(mark.isOn ? 1 : 0)
        }
        .opacity(mark.isOff ? (contrast == .increased ? 0.55 : 0.34) : isPressed ? 0.75 : 1)
        .animation(.easeOut(duration: 0.2), value: mark)
        .overlay { pressing }
        .modifier(LiveMultiviewTouchCardVoice(card: card, mark: mark, press: press))
    }

    private var pressing: some View {
        var hand = hand
        hand.onPress = { isPressed = $0 }
        return hand
    }

    /// Three lines at most. With nothing on, the name is the main one.
    private var words: some View {
        VStack(alignment: .leading, spacing: LiveTouchPhoneMetrics.lineGap) {
            if let title = card.title {
                LiveMultiviewTouchName(card: card, isOn: mark.isOn, size: LiveTouchPhoneMetrics.name.size, saysWhen: false)
                Text(verbatim: title)
                    .vividFont(LiveTouchPhoneMetrics.title)
                    .foregroundStyle(.white)
                    .opacity(card.isDim ? 0.45 : 1)
            } else {
                HStack(spacing: 6) {
                    Text(verbatim: card.name)
                        .vividFont(LiveTouchPhoneMetrics.title)
                        .foregroundStyle(.white)
                    if mark.isOn { LiveMultiviewTouchBars().layoutPriority(1) }
                }
            }
            later.opacity(card.isDim ? 0.45 : 1)
        }
        .lineLimit(1)
    }

    /// When an event is, or what follows what's on.
    @ViewBuilder
    private var later: some View {
        let next = LiveMultiviewTouchNext(card.channel, minute: minute)
        if let line = next.line {
            Text(verbatim: line)
                .vividFont(LiveTouchPhoneMetrics.next)
                .foregroundStyle(Color(uiColor: LiveTouchPhoneMetrics.nextTone))
        } else if let programme = next.programme {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: LivePhoneText.time(programme.start))
                    .vividFont(size: LiveTouchPhoneMetrics.next.size, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(Color(uiColor: LiveTouchPhoneMetrics.nextTimeTone))
                    .layoutPriority(1)
                Text(verbatim: programme.title.title)
                    .vividFont(LiveTouchPhoneMetrics.next)
                    .foregroundStyle(Color(uiColor: LiveTouchPhoneMetrics.nextTone))
            }
        }
    }
}

/// The third line of a row, as Live's page says it: "Started 7:30 pm" of an
/// event, and what's next on any other channel.
@MainActor
struct LiveMultiviewTouchNext {
    private(set) var line: String?
    private(set) var programme: LiveProgramme?

    init(_ channel: LiveBroadcast, minute: Int, guide: LivePlaylistGuide = LivePlaylistStore.shared.guide) {
        let now = Date.now
        if let event = guide.event(channel.id) {
            // A channel with none says so as its title.
            line = event.title == nil ? nil : LiveEventText.line(event, at: now)
        } else {
            programme = LiveTouchNowNext(guide.programmes(channel.id, from: now, to: now.addingTimeInterval(12 * 3600)), at: now).next
        }
    }
}
#endif
