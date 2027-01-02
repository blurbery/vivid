#if os(iOS)
import SwiftUI

/// Where everything in the guide in the player goes on iPhone, iPad and iPhone
/// Duo. The size Vivid has decides: a row of cards on its side, and a list
/// upright or half folded.
struct LivePlayerGuideLayout: Equatable {
    private let touch: LiveMultiviewLayout.Touch

    init(_ room: LiveMultiviewLayout.Room, isDuo: Bool) { touch = .init(room, isDuo: isDuo) }

    var size: CGSize { touch.room.size }
    /// As multiview has it, and an upright iPad as well: there's only one picture
    /// here, and a row of cards would leave most of the screen empty.
    var hasList: Bool { touch.hasList || isTall }
    /// Wide enough for multiview's pictures at the side, and taller than that.
    private var isTall: Bool { !touch.hasList && size.height > size.width }
    var isShort: Bool { touch.isShort }
    var listTop: CGFloat { isTall ? place.frame.maxY + 12 : touch.listTop(1) }
    /// For the open iPhone Duo's camera, at the end of the cards.
    var cameraRoom: CGFloat { touch.rowRoom }

    /// The same cards as multiview's, higher by the line for what's next.
    var tray: LiveMultiviewLayout.Touch.Tray {
        var tray = touch.tray
        let line: CGFloat = touch.isShort ? 16 : touch.isMiddling ? 18 : 20
        tray.top -= line
        tray.cards -= line
        return tray
    }

    /// The picture's, as large as what's over the channels takes it.
    var place: LiveMultiviewLayout.Place {
        if touch.hasList, let place = touch.places(1, .choosing).first { return place }
        if isTall {
            // From edge to edge, with a good third left for the list.
            let top = max(0, touch.room.top), height = max(1, min(size.width * 9 / 16, (size.height - top) * 0.64))
            return .init(frame: CGRect(x: (size.width - height * 16 / 9) / 2, y: top, width: height * 16 / 9, height: height), cornerRadius: 0)
        }
        let room = touch.room, margin: CGFloat = isShort ? 10 : touch.isMiddling ? 12 : 16
        let left = max(margin, touch.isDuo ? 0 : room.left), right = max(margin, touch.isDuo ? 0 : room.right)
        let top = max(isShort ? 10 : touch.isMiddling ? 14 : 20, room.top)
        let most = max(1, tray.top - (isShort ? 8 : 14) - top), width = max(1, size.width - left - right)
        let height = min(most, width * 9 / 16)
        return .init(frame: CGRect(x: left + (width - height * 16 / 9) / 2, y: top + (most - height) / 2, width: height * 16 / 9, height: height), cornerRadius: 14)
    }
}

/// The guide in the player on iPhone, iPad and iPhone Duo: the picture moves
/// up, with the playlists' categories and channels under it. Each says what's
/// on, how long is left and what's next (approved by blurbery, 2 January 2027).
///
/// The picture isn't in here. `LiveBroadcastHost` moves it while
/// `LiveBroadcastPlayback.showsGuide`. This has what's under it, what stands in
/// its place while there's none, and the tap on it that fills the screen, as the
/// arrow beside the categories does.
struct LivePlayerGuide: View {
    let playback: LiveBroadcastPlayback
    let player: LiveBroadcastPlayer
    let layout: LivePlayerGuideLayout
    /// The app's own. The picture's place never mirrors.
    let direction: LayoutDirection

    /// Nil until it has appeared, as making it asks the playlists for their
    /// lists.
    @State private var list: LivePlayerGuideList?
    /// How many views have each channel on screen: a turn swaps the row for the
    /// list, and the new ones come before the old have gone.
    @State private var onScreen: [String: Int] = [:]
    @State private var isTelling = false
    @State private var logos = LiveChannelLogos(ground: LiveTouchPhoneMetrics.tileGround)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let place = layout.place
        ZStack(alignment: .topLeading) {
            picture(place)
                .frame(width: place.frame.width, height: place.frame.height)
                .offset(x: place.frame.minX, y: place.frame.minY)
            if let list {
                Group {
                    if layout.hasList { upright(list) } else { side(list) }
                }
                .environment(\.layoutDirection, direction)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 24)))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)
        .background { keys }
        .accessibilityAction(.escape, playback.closeGuide)
        .onAppear {
            guard list == nil else { return }
            let made = LivePlayerGuideList(playback: playback)
            made.open()
            withAnimation(.easeOut(duration: 0.3)) { list = made }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { list?.tick() }
            }
        }
        .onDisappear {
            list?.close()
            // The Live page says again which of its rows are on screen.
            NotificationCenter.default.post(name: .livePlaylistGuideIsFree, object: nil)
        }
    }

    /// A hardware keyboard's Space and Escape.
    private var keys: some View {
        Group {
            Button("Play") { playback.togglePause() }.keyboardShortcut(.space, modifiers: [])
            Button("Full Screen", action: playback.closeGuide).keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: The picture

    /// Fills the screen, or tries a channel that wouldn't play again.
    private func pressPicture() {
        if player.failure != nil { player.retry() } else { playback.closeGuide() }
    }

    private func picture(_ place: LiveMultiviewLayout.Place) -> some View {
        Button(action: pressPicture) {
            ZStack {
                if !player.hasPicture, player.still == nil {
                    RoundedRectangle(cornerRadius: place.cornerRadius, style: .continuous).fill(Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255))
                    VStack(spacing: place.frame.height * 0.08) {
                        let room = CGSize(width: (place.frame.width * 0.4).rounded(), height: (place.frame.height * 0.3).rounded())
                        LiveMultiviewTouchLogo(address: player.channel?.logoURL, room: room, logos: logos)
                            .frame(width: room.width, height: room.height)
                        if let failure = player.failure {
                            Text(verbatim: failure)
                                .vividFont(size: layout.isShort ? 13 : 15, weight: .semibold)
                                .foregroundStyle(.white.opacity(0.86))
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.7)
                                .padding(.horizontal, 20)
                                .environment(\.layoutDirection, direction)
                        } else {
                            VividLoadingDots(dotDiameter: 6).foregroundStyle(.white)
                        }
                    }
                } else if player.isWaiting {
                    VividLoadingDots(dotDiameter: 6).foregroundStyle(.white)
                }
                if player.isPaused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
                        .padding(14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.failure == nil ? Text("Full Screen") : Text("Try Again"))
        .accessibilityValue(Text(verbatim: player.failure ?? ""))
        .accessibilityIdentifier("live.guide.picture")
    }

    // MARK: The channels

    /// The categories, and the arrow that puts the guide away, as multiview's
    /// does its channels (blurbery, 2 January 2027).
    private func categories(_ list: LivePlayerGuideList, height: CGFloat, type: CGFloat) -> some View {
        HStack(spacing: 12) {
            LiveMultiviewTouchCategories(categories: list.channels.categories, chosen: list.channels.chosen, height: height, type: type) { list.choose($0) }
            Button(action: playback.closeGuide) {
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
            .accessibilityIdentifier("live.guide.hide")
        }
    }

    /// With room at the side: cards along the bottom.
    private func side(_ list: LivePlayerGuideList) -> some View {
        let tray = layout.tray, channels = list.channels
        return ZStack(alignment: .topLeading) {
            categories(list, height: tray.barHeight, type: tray.nameSize < 12 ? 13 : 15)
                .padding(.horizontal, max(16, tray.inset - (tray.barHeight < 40 ? 0 : 8)))
                .padding(.top, tray.top)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: tray.cardGap) {
                        ForEach(list.cards) { card in
                            Button { list.press(card) } label: {
                                LivePlayerGuideCard(card: card, times: list.times[card.id], now: list.now, isOn: card.id == playback.channelID, tray: tray, logos: logos)
                            }
                            .modifier(voice(card, list))
                        }
                    }
                    .padding(.horizontal, tray.inset)
                    .padding(direction == .rightToLeft ? .leading : .trailing, layout.cameraRoom)
                }
                .scrollIndicators(.hidden)
                .modifier(StartsAtTheChannel(reader: reader, id: playback.channelID, cards: list.cards, anchor: .leading, skips: 1))
            }
            .overlay(alignment: .topLeading) { nothing(channels).padding(.horizontal, tray.inset).frame(height: tray.tile.height) }
            .id(channels.chosen)
            .transition(.opacity)
            .padding(.top, tray.cards)
        }
        // The words have the height there is under the tiles.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .animation(.easeOut(duration: 0.2), value: channels.chosen)
    }

    /// Upright, and under the crease of a half-folded iPhone Duo.
    private func upright(_ list: LivePlayerGuideList) -> some View {
        let channels = list.channels, top = layout.listTop
        return VStack(spacing: 0) {
            categories(list, height: LiveTouchPhoneMetrics.barHeight, type: 15)
                .padding(.horizontal, LiveTouchPhoneMetrics.barInset)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(list.cards) { card in
                            Button { list.press(card) } label: {
                                LivePlayerGuideRow(card: card, times: list.times[card.id], now: list.now, isOn: card.id == playback.channelID, logos: logos)
                            }
                            .modifier(voice(card, list))
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .modifier(StartsAtTheChannel(reader: reader, id: playback.channelID, cards: list.cards, anchor: .top, skips: 2))
            }
            .overlay(alignment: .top) { nothing(channels).padding(.top, 36) }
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
        .frame(width: layout.size.width, height: max(0, layout.size.height - top))
        .padding(.top, top)
        .animation(.easeOut(duration: 0.2), value: channels.chosen)
    }

    /// Why there are no channels. Not while a long playlist is still being read.
    @ViewBuilder
    private func nothing(_ channels: LiveMultiviewChannels) -> some View {
        if channels.cards.isEmpty, !channels.isReading {
            Text(verbatim: LivePlayerGuideList.nothing(in: channels.chosen))
                .vividFont(size: 15, weight: .medium)
                .foregroundStyle(.white.opacity(0.55))
                .allowsHitTesting(false)
        }
    }

    private func voice(_ card: LiveMultiviewChannels.Card, _ list: LivePlayerGuideList) -> Pressable {
        Pressable(words: list.spoken(card), isOn: card.id == playback.channelID, came: { came(card.id) }, went: { went(card.id) })
    }

    /// One thing for VoiceOver, and it says when it's on screen.
    private struct Pressable: ViewModifier {
        let words: String
        let isOn: Bool
        let came: () -> Void
        let went: () -> Void

        func body(content: Content) -> some View {
            content
                .buttonStyle(LivePhonePressStyle())
                .accessibilityLabel(Text(verbatim: words))
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .onAppear(perform: came)
                .onDisappear(perform: went)
        }
    }

    /// The channel that's on is in sight as its category comes up, with one or
    /// two before it. One near the start leaves the row as it is.
    private struct StartsAtTheChannel: ViewModifier {
        let reader: ScrollViewProxy
        let id: String?
        let cards: [LiveMultiviewChannels.Card]
        let anchor: UnitPoint
        let skips: Int
        @State private var isDone = false

        func body(content: Content) -> some View {
            content.onChange(of: cards.isEmpty, initial: true) { _, isEmpty in
                guard !isDone, !isEmpty else { return }
                isDone = true
                if let place = cards.firstIndex(where: { $0.id == id }), place > skips { reader.scrollTo(cards[place - skips].id, anchor: anchor) }
            }
        }
    }

    // MARK: What's on screen

    private func came(_ id: String) {
        onScreen[id, default: 0] += 1
        tell()
    }

    private func went(_ id: String) {
        onScreen[id] = onScreen[id].flatMap { $0 > 1 ? $0 - 1 : nil }
        tell()
    }

    /// Once for however many come and go together.
    private func tell() {
        guard !isTelling else { return }
        isTelling = true
        Task {
            isTelling = false
            if playback.showsGuide { list?.show(Array(onScreen.keys)) }
        }
    }
}

// MARK: - A channel

/// How far what's on has got.
private struct LivePlayerGuideProgress: View {
    let times: LivePlayerGuideList.Times
    let now: Date

    var body: some View {
        Capsule().fill(Color.white.opacity(0.18))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in Rectangle().fill(Color.white.opacity(0.86)).frame(width: proxy.size.width * times.part(at: now)) }
            }
            .clipShape(Capsule())
            .frame(height: 3)
    }
}

/// The channel's name, with LIVE and the bars of the one that's on, and how
/// long is left at the far end.
private struct LivePlayerGuideName: View {
    let card: LiveMultiviewChannels.Card
    let times: LivePlayerGuideList.Times?
    let now: Date
    let isOn: Bool
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: card.name).vividFont(size: size, weight: .semibold)
            if card.isLive { LiveMultiviewTouchLive(size: size).layoutPriority(1) }
            if isOn { LiveMultiviewTouchBars().layoutPriority(1) }
            Spacer(minLength: 0)
            if let note = card.note ?? times?.left(at: now) {
                Text(verbatim: note).vividFont(size: size, weight: .medium).monospacedDigit().layoutPriority(1)
            }
        }
        .foregroundStyle(.white.opacity(0.56))
        .lineLimit(1)
    }
}

/// When the next title starts, and what it is.
private struct LivePlayerGuideNext: View {
    let times: LivePlayerGuideList.Times?
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let times, let next = times.next {
                Text(verbatim: LiveGuideText.time(times.end)).vividFont(size: size, weight: .semibold).monospacedDigit().layoutPriority(1)
                Text(verbatim: next).vividFont(size: size, weight: .medium)
            } else {
                // Keeps the line, so the cards are all as tall.
                Text(verbatim: " ").vividFont(size: size, weight: .medium)
            }
        }
        .foregroundStyle(.white.opacity(0.5))
        .lineLimit(1)
    }
}

private struct LivePlayerGuideCard: View {
    let card: LiveMultiviewChannels.Card
    let times: LivePlayerGuideList.Times?
    let now: Date
    let isOn: Bool
    let tray: LiveMultiviewLayout.Touch.Tray
    let logos: LiveChannelLogos

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveMultiviewTouchTile(card: card, size: tray.tile, radius: tray.tileRadius, tone: isOn ? 0.2 : 0.085, logos: logos)
                .overlay(alignment: .bottom) {
                    if let times { LivePlayerGuideProgress(times: times, now: now).padding(.horizontal, tray.tile.width * 0.1).padding(.bottom, tray.tile.height * 0.07) }
                }
            LivePlayerGuideName(card: card, times: times, now: now, isOn: isOn, size: tray.nameSize)
                .padding(.top, LiveMultiviewTouchRules.Tray.underTile)
            Text(verbatim: card.title ?? " ")
                .vividFont(size: tray.titleSize, weight: .semibold)
                .foregroundStyle(.white.opacity(card.isDim ? 0.42 : 0.93))
                .lineLimit(1)
            LivePlayerGuideNext(times: times, size: tray.nameSize)
        }
        .frame(width: tray.tile.width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct LivePlayerGuideRow: View {
    let card: LiveMultiviewChannels.Card
    let times: LivePlayerGuideList.Times?
    let now: Date
    let isOn: Bool
    let logos: LiveChannelLogos

    var body: some View {
        HStack(spacing: 12) {
            LiveMultiviewTouchTile(card: card, size: CGSize(width: 92, height: 54), radius: 10, tone: isOn ? 0.2 : 0.085, logos: logos)
            VStack(alignment: .leading, spacing: 1) {
                LivePlayerGuideName(card: card, times: times, now: now, isOn: isOn, size: 12)
                Text(verbatim: card.title ?? " ")
                    .vividFont(size: 16, weight: .semibold)
                    .foregroundStyle(.white.opacity(card.isDim ? 0.42 : 0.93))
                    .lineLimit(1)
                LivePlayerGuideNext(times: times, size: 12)
                if let times { LivePlayerGuideProgress(times: times, now: now).padding(.top, 4) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }
}
#endif
