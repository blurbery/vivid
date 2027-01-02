#if os(tvOS)
import SwiftUI

/// The guide in the player: the picture moves up, with the playlists'
/// categories and a row of channels under it. Each says what's on, how long is
/// left and what's next (approved by blurbery, 2 January 2027).
///
/// The picture isn't in here. `LiveBroadcastHost` moves it while
/// `LiveBroadcastPlayback.showsGuide`, and this only has what's under it, and
/// what stands in its place while there's no picture.
struct TVLivePlayerGuide: View {
    let playback: LiveBroadcastPlayback
    let player: LiveBroadcastPlayer

    typealias Stop = TVLivePlayerGuideModel.Stop

    @State private var model: TVLivePlayerGuideModel
    @State private var claiming: Task<Void, Never>?
    @FocusState private var focus: Stop?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(playback: LiveBroadcastPlayback, player: LiveBroadcastPlayer) {
        self.playback = playback
        self.player = player
        _model = State(initialValue: TVLivePlayerGuideModel(playback: playback))
    }

    /// Where the picture is, on a screen of 1920 by 1080, which every Apple TV
    /// lays out at. It's in the middle, so it's the same place read either way.
    static let picture = CGRect(x: 440, y: 32, width: 1040, height: 585)
    static let cornerRadius: CGFloat = 20

    static func place(in screen: CGSize) -> LiveMultiviewLayout.Place {
        let scale = screen.width > 0 ? screen.width / 1920 : 1
        return .init(frame: picture.applying(CGAffineTransform(scaleX: scale, y: scale)), cornerRadius: cornerRadius * scale)
    }

    fileprivate static let fade = Animation.easeOut(duration: 0.18)
    fileprivate static let logos = LiveChannelLogos(ground: LivePlaylistGuideCell.Tile.ground)

    var body: some View {
        let channels = model.channels
        ZStack(alignment: .topLeading) {
            TVLivePlayerGuideStand(player: player)
                .frame(width: Self.picture.width, height: Self.picture.height)
                .frame(maxWidth: .infinity)
                .padding(.top, Self.picture.minY)
            target
            names(channels)
                .modifier(Rising(deal: 0, rise: 0))
                .padding(.top, 640)
            cards(channels)
                .id(model.deals)
                .modifier(Rising(deal: model.deals, rise: 40))
                .padding(.top, 716)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand { playback.closeGuide() }
        .onPlayPauseCommand { model.playPause() }
        .onAppear {
            model.voiceOver = voiceOver
            model.appeared()
        }
        .onDisappear {
            claiming?.cancel()
            model.disappeared()
        }
        .onChange(of: voiceOver) { _, isOn in model.voiceOver = isOn }
        .onChange(of: model.list.cards.map(\.id)) { model.cardsChanged() }
        .onChange(of: channels.categories.map(\.kind)) { model.cardsChanged() }
        .onChange(of: model.claims, initial: true) { claimFocus() }
        .onChange(of: focus) { _, stop in
            if stop == model.current {
                claiming?.cancel()
                claiming = nil
            } else if claiming == nil {
                // While it's being put somewhere, where the focus engine leaves
                // it meanwhile isn't where the viewer went.
                if let stop { model.focused(stop) } else { model.lostFocus() }
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { model.list.tick() }
            }
        }
    }

    /// Puts the remote where the model has it. What takes it has often only
    /// just been made or turned on, so it's offered again for a moment.
    private func claimFocus() {
        claiming?.cancel()
        claiming = Task {
            for wait in [0, 30, 60, 100, 160, 240] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                guard playback.showsGuide, focus != model.current else { break }
                focus = model.current
            }
            claiming = nil
        }
    }

    /// Over the picture, in a section as wide as the screen so Up finds it from
    /// any category. Nothing that's fully clear can take focus.
    private var target: some View {
        Button { playback.closeGuide() } label: { Color.white.opacity(0.001).contentShape(Rectangle()) }
            .buttonStyle(Bare())
            .frame(width: Self.picture.width, height: Self.picture.height)
            .focused($focus, equals: .picture)
            .disabled(!model.canTake(.picture))
            .accessibilityLabel(Text("Full Screen"))
            .frame(maxWidth: .infinity)
            .focusSection()
            .padding(.top, Self.picture.minY)
    }

    fileprivate struct Bare: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.focusEffectDisabled() }
    }

    // MARK: Categories

    private func names(_ channels: LiveMultiviewChannels) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(channels.categories) { name($0) }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.leading, 66, for: .scrollContent)
            .contentMargins(.trailing, 90, for: .scrollContent)
            .onChange(of: channels.chosen, initial: true) { _, chosen in
                // The first few are seen from the start of the row, so it stays
                // there for them. Later moves are the focus engine's.
                guard focus == nil, let place = channels.categories.firstIndex(where: { $0.kind == chosen }), place > 3 else { return }
                reader.scrollTo(chosen, anchor: .center)
            }
        }
        .frame(height: 58)
        .focusSection()
    }

    private func name(_ category: LiveMultiviewChannels.Category) -> some View {
        let stop = Stop.category(category.kind), isLit = focus == stop, isShown = isShown(category.kind)
        return Button { model.press(category.kind) } label: {
            Text(verbatim: category.title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(isShown ? Color.white : Color.vividTextPrimary.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 24)
                .frame(height: 50)
                .background { Capsule().fill(Color.white.opacity(isShown ? 0.17 : 0)) }
                .overlay { Capsule().strokeBorder(Color.white, lineWidth: 3.5).opacity(isLit ? 1 : 0) }
                .contentShape(Capsule())
        }
        .buttonStyle(Bare())
        .focused($focus, equals: stop)
        .disabled(!model.canTake(stop))
        .id(category.kind)
        .accessibilityAddTraits(category.kind == model.channels.chosen ? .isSelected : [])
    }

    /// The one under the ring, which the cards follow in a moment.
    private func isShown(_ kind: TVLivePlayerGuideModel.Kind) -> Bool {
        if case .category(let focused) = model.current { return focused == kind }
        return model.channels.chosen == kind
    }

    // MARK: Cards

    private func cards(_ channels: LiveMultiviewChannels) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 34) {
                    ForEach(model.list.cards) { card in
                        TVLivePlayerGuideCard(card: card, times: model.list.times[card.id], now: model.list.now, spoken: model.list.spoken(card),
                                              isOn: card.id == playback.channelID, isLit: focus == .card(card.id)) { model.press(card) }
                            .focused($focus, equals: .card(card.id))
                            .disabled(!model.canTake(.card(card.id)))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .contentMargins(.horizontal, 90, for: .scrollContent)
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { model.list.show($0) }
            .onAppear { model.list.show(model.list.cards.prefix(6).map(\.id)) }
            .onChange(of: model.claims, initial: true) {
                // A card a long way along doesn't exist until it's reached.
                if case .card(let id) = model.current { reader.scrollTo(id) }
            }
        }
        .frame(height: 300)
        .focusSection()
        .overlay(alignment: .topLeading) {
            if model.list.cards.isEmpty, !channels.isReading {
                Text(verbatim: LivePlayerGuideList.nothing(in: channels.chosen))
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.vividTextPrimary.opacity(0.55))
                    .frame(height: TVLivePlayerGuideCard.tile.height)
                    .padding(.leading, 90)
            }
        }
    }

    /// The cards come up into their places as the guide opens, and as another
    /// category's take them.
    private struct Rising: ViewModifier {
        let deal: Int
        let rise: CGFloat
        @State private var risen = -1
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content
                // Nothing that's fully clear can take focus.
                .opacity(risen == deal ? 1 : 0.02)
                .offset(y: risen == deal || reduceMotion ? 0 : rise)
                .onChange(of: deal, initial: true) { _, deal in
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { risen = -1 }
                    DispatchQueue.main.async {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.56)) { risen = deal }
                    }
                }
        }
    }
}

/// What's over the picture: the channel's logo while it opens or when it won't
/// play, and that it's paused.
private struct TVLivePlayerGuideStand: View {
    let player: LiveBroadcastPlayer

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TVLivePlayerGuide.cornerRadius, style: .continuous)
        ZStack {
            if !player.hasPicture, player.still == nil {
                shape.fill(Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255))
                VStack(spacing: 44) {
                    TVLiveChannelLogo(address: player.channel?.logoURL, logos: TVLivePlayerGuide.logos, room: CGSize(width: 420, height: 176), isLoadingEnabled: true)
                        .frame(height: 176)
                    if let failure = player.failure {
                        VStack(spacing: 10) {
                            Text(verbatim: failure).font(.system(size: 32, weight: .semibold)).foregroundStyle(.white.opacity(0.86))
                            Text("Try Again").font(.system(size: 27, weight: .medium)).foregroundStyle(.white.opacity(0.56))
                        }
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 60)
                    } else {
                        VividLoadingDots(dotDiameter: 12).foregroundStyle(.white)
                    }
                }
            } else if player.isWaiting {
                VividLoadingDots(dotDiameter: 12).foregroundStyle(.white)
            }
            if player.isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
                    .padding(26)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .animation(TVLivePlayerGuide.fade, value: player.hasPicture)
        .animation(TVLivePlayerGuide.fade, value: player.isPaused)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One channel: its logo over how far what's on has got, then its name and how
/// long is left, what's on, and what's next.
private struct TVLivePlayerGuideCard: View {
    let card: LiveMultiviewChannels.Card
    let times: LivePlayerGuideList.Times?
    let now: Date
    let spoken: String
    /// It's the channel in the picture.
    let isOn: Bool
    let isLit: Bool
    let press: () -> Void

    static let tile = CGSize(width: 288, height: 162)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var left: String? { times?.left(at: now) }

    var body: some View {
        Button(action: press) {
            VStack(alignment: .leading, spacing: 0) {
                tile
                name.padding(.top, 17)
                Text(verbatim: card.title ?? " ")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity((isLit ? 1 : 0.9) * (card.isDim ? 0.45 : 1)))
                    .frame(height: 33)
                next.padding(.top, 2)
            }
            .lineLimit(1)
            .frame(width: Self.tile.width, alignment: .leading)
        }
        .buttonStyle(TVLivePlayerGuide.Bare())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, press)
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            shape.fill(Color.white.opacity(isOn ? 0.2 : 0.085))
            TVLiveChannelLogo(address: card.channel.logoURL, logos: TVLivePlayerGuide.logos, room: CGSize(width: 200, height: 92), isLoadingEnabled: true)
                .opacity(card.isDim ? 0.45 : 1)
        }
        .frame(width: Self.tile.width, height: Self.tile.height)
        .overlay(alignment: .bottom) {
            if let times {
                let width = Self.tile.width - 32
                Capsule().fill(Color.white.opacity(0.18))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.86)).frame(width: width * times.part(at: now)) }
                    .clipShape(Capsule())
                    .frame(width: width, height: 5)
                    .padding(.bottom, 13)
            }
        }
        .overlay { shape.strokeBorder(Color.white, lineWidth: 4).opacity(isLit ? 1 : 0) }
        .scaleEffect(isLit && !reduceMotion ? 1.05 : 1)
        .animation(.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3), value: isLit)
        .animation(.easeOut(duration: 0.2), value: isOn)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: card.name).fontWeight(.semibold)
            if card.isLive { TVLiveMultiviewMark(size: 21) }
            if isOn {
                Image(uiImage: LivePlaylistGuideCell.Tile.bars)
                    .resizable()
                    .frame(width: 20, height: 16)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            if let note = card.note ?? left { Text(verbatim: note).fontWeight(.medium).monospacedDigit().fixedSize() }
        }
        .font(.system(size: 21))
        .foregroundStyle(.white.opacity(isLit ? 0.8 : 0.56))
        .frame(height: 25)
    }

    @ViewBuilder
    private var next: some View {
        if let times, let next = times.next {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: LiveGuideText.time(times.end)).fontWeight(.semibold).monospacedDigit().fixedSize()
                Text(verbatim: next).fontWeight(.medium)
            }
            .font(.system(size: 21))
            .foregroundStyle(.white.opacity(isLit ? 0.74 : 0.5))
            .frame(height: 30)
        } else {
            Color.clear.frame(height: 30)
        }
    }

}
#endif
