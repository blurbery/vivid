#if os(tvOS)
import SwiftUI

/// The channels that can be added: the categories over a row of cards, and why
/// nothing more can be when that's so.
struct TVLiveMultiviewRow: View {
    let model: TVLiveMultiviewModel
    var focus: FocusState<TVLiveMultiviewNavigation.Stop?>.Binding
    let canTake: (TVLiveMultiviewNavigation.Stop) -> Bool

    var body: some View {
        let channels = model.channels, limit = model.limit
        ZStack(alignment: .topLeading) {
            if model.multiview.tiles.count > 1 {
                styles
                    .padding(.top, 628)
                    .transition(.opacity)
            }
            names(channels, isCut: limit != nil)
                .padding(.top, 700)
            if let limit {
                Text(verbatim: LiveMultiviewText.line(limit))
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.vividTextPrimary.opacity(model.isLineLit ? 1 : 0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 660, height: 50, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 90)
                    .padding(.top, 704)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            cards(channels)
                .id(model.deals)
                .modifier(Rising(deal: model.deals))
                .padding(.top, 774)
        }
        .animation(LiveMultiviewTVScreen.fade, value: model.isLineLit)
        .animation(.easeOut(duration: 0.2), value: limit)
        .onChange(of: channels.cards.map(\.id)) { model.cardsChanged() }
        .onChange(of: channels.categories.map(\.kind)) { model.cardsChanged() }
    }

    // MARK: Layouts

    /// In the middle, between the pictures and the categories. They change as
    /// the remote goes from one to the other.
    private var styles: some View {
        HStack(spacing: 14) {
            ForEach(LiveMultiviewLayout.Style.allCases, id: \.self) { style in
                let isLit = focus.wrappedValue == .style(style), isChosen = model.multiview.style == style
                Button { model.press(style) } label: {
                    LiveMultiviewLayoutIcon(style: style, count: model.multiview.tiles.count, height: 24)
                        .foregroundStyle(isLit ? Color.black : isChosen ? Color.white : Color.vividTextPrimary.opacity(0.55))
                        .frame(width: 64, height: 52)
                        .background { Capsule().fill(Color.white.opacity(isLit ? 1 : isChosen ? 0.17 : 0)) }
                        .contentShape(Capsule())
                }
                .buttonStyle(LiveMultiviewTVScreen.Bare())
                .focused(focus, equals: .style(style))
                .disabled(!canTake(.style(style)))
                .accessibilityLabel(Text(verbatim: LiveMultiviewText.style(style)))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .animation(LiveMultiviewTVScreen.fade, value: isLit)
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    // MARK: Categories

    private func names(_ channels: LiveMultiviewChannels, isCut: Bool) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(channels.categories) { category in
                        name(category)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.leading, 66, for: .scrollContent)
            .contentMargins(.trailing, 90, for: .scrollContent)
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    if isCut { LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 90) }
                }
            }
            .padding(.trailing, isCut ? 800 : 0)
            .onAppear {
                // The first few are seen from the start of the row, so it stays
                // there for them.
                let place = channels.categories.firstIndex { $0.kind == channels.chosen } ?? 0
                if place > 3 { reader.scrollTo(channels.chosen, anchor: .center) }
            }
        }
        .frame(height: 58)
        .focusSection()
    }

    private func name(_ category: LiveMultiviewChannels.Category) -> some View {
        let isLit = focus.wrappedValue == .category(category.kind)
        return Button { model.press(category.kind) } label: {
            Text(verbatim: category.title)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(isShown(category.kind) ? Color.white : Color.vividTextPrimary.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 24)
                .frame(height: 50)
                .background { Capsule().fill(Color.white.opacity(isShown(category.kind) ? 0.17 : 0)) }
                .overlay { Capsule().strokeBorder(Color.white, lineWidth: 3.5).opacity(isLit ? 1 : 0) }
                .contentShape(Capsule())
        }
        .buttonStyle(LiveMultiviewTVScreen.Bare())
        .focused(focus, equals: .category(category.kind))
        .disabled(!canTake(.category(category.kind)))
        .id(category.kind)
        .accessibilityAddTraits(category.kind == model.channels.chosen ? .isSelected : [])
    }

    /// The one under the ring, which the cards follow in a moment.
    private func isShown(_ kind: LiveMultiviewChannels.Category.Kind) -> Bool {
        if case .category(let focused) = model.navigation.current { return focused == kind }
        return model.channels.chosen == kind
    }

    // MARK: Cards

    private func cards(_ channels: LiveMultiviewChannels) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 34) {
                    ForEach(channels.cards) { card in
                        TVLiveMultiviewCard(
                            card: card, isOn: model.multiview.isOn(card.id), isOnly: model.multiview.tiles.count == 1,
                            limit: model.multiview.limit(adding: card.channel), isLit: focus.wrappedValue == .card(card.id)
                        ) { model.press(card) }
                        .focused(focus, equals: .card(card.id))
                        .disabled(!canTake(.card(card.id)))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            // The tile, without the words under it.
                            model.cardFrames[card.id] = CGRect(x: frame.minX, y: frame.minY, width: TVLiveMultiviewCard.tile.width, height: TVLiveMultiviewCard.tile.height)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .contentMargins(.horizontal, 90, for: .scrollContent)
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { channels.show($0) }
            .onAppear { channels.show(channels.cards.prefix(6).map(\.id)) }
            .onChange(of: model.claims, initial: true) {
                // A card a long way along doesn't exist until it's reached.
                if case .card(let id) = model.navigation.current { reader.scrollTo(id) }
            }
        }
        .frame(height: 270)
        .focusSection()
        .overlay(alignment: .topLeading) {
            if channels.cards.isEmpty, !channels.isReading {
                Text(verbatim: Self.nothing(in: channels.chosen))
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.vividTextPrimary.opacity(0.55))
                    .frame(height: TVLiveMultiviewCard.tile.height)
                    .padding(.leading, 90)
            }
        }
    }

    private static func nothing(in kind: LiveMultiviewChannels.Category.Kind) -> String {
        switch kind {
        case .liveNow: String(localized: "Nothing Live Now", comment: "Multiview: in place of the channels, when no match or other event is on")
        case .section(.favourites): String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it")
        case .section: LiveGuideText.message(for: .empty) ?? ""
        }
    }

    /// The cards come up into their places as the row opens, and as another
    /// category's take them.
    private struct Rising: ViewModifier {
        let deal: Int
        @State private var risen = -1
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content
                // Nothing that's fully clear can take focus.
                .opacity(risen == deal ? 1 : 0.02)
                .offset(y: risen == deal || reduceMotion ? 0 : 40)
                .onChange(of: deal, initial: true) { _, deal in
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { risen = -1 }
                    DispatchQueue.main.async {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : LiveMultiviewTVScreen.motion) { risen = deal }
                    }
                }
        }
    }
}

/// One channel: its logo on Live's grey, its name, and what's on.
struct TVLiveMultiviewCard: View {
    let card: LiveMultiviewChannels.Card
    /// It's one of the pictures.
    let isOn: Bool
    /// And the only one, which has nothing to take it away with.
    let isOnly: Bool
    /// Why it can't be added. It can still be looked at.
    let limit: LiveMultiview.Limit?
    let isLit: Bool
    let press: () -> Void

    static let tile = CGSize(width: 288, height: 162)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var isOff: Bool { !isOn && limit != nil }

    /// A dimmed one is brighter with Increase Contrast, and under the ring.
    private var strength: Double {
        guard isOff else { return 1 }
        return isLit ? 0.62 : contrast == .increased ? 0.55 : 0.34
    }

    var body: some View {
        Button(action: press) {
            VStack(alignment: .leading, spacing: 0) {
                tile
                name.padding(.top, 17)
                Text(verbatim: card.title ?? " ")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity((isLit ? 1 : 0.9) * (card.isDim ? 0.45 : 1)))
                    .frame(height: 33)
            }
            .lineLimit(1)
            .frame(width: Self.tile.width, alignment: .leading)
            .opacity(strength)
            .animation(.easeOut(duration: 0.2), value: strength)
        }
        .buttonStyle(LiveMultiviewTVScreen.Bare())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(verbatim: isOff || (isOn && isOnly) ? "" : isOn ? String(localized: "Remove") : String(localized: "Add")))
        .accessibilityAction(.default, press)
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            shape.fill(Color.white.opacity(isOn ? 0.2 : 0.085))
            TVLiveChannelLogo(address: card.channel.logoURL, logos: TVLiveMultiviewLook.logos, room: CGSize(width: 200, height: 92), isLoadingEnabled: true)
                .opacity(card.isDim ? 0.45 : 1)
        }
        .frame(width: Self.tile.width, height: Self.tile.height)
        .overlay(alignment: .bottomTrailing) {
            if !isOff, !(isOn && isOnly) {
                Image(systemName: isOn ? "minus" : "plus")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(isLit ? Color.black : Color.white.opacity(isOn ? 1 : 0.6))
                    .frame(width: 40, height: 40)
                    .background { Circle().fill(isLit ? Color.white : Color.black.opacity(isOn ? 0.34 : 0)) }
                    .padding(12)
                    .transition(.opacity)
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
            if let note = card.note { Text(verbatim: note).fontWeight(.medium).fixedSize() }
            if isOn {
                Image(uiImage: LivePlaylistGuideCell.Tile.bars)
                    .resizable()
                    .frame(width: 20, height: 16)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 21))
        .foregroundStyle(.white.opacity(isLit ? 0.8 : 0.56))
        .frame(height: 25)
    }

    private var spoken: String {
        let words = LiveMultiviewText.Words(name: card.name, title: card.title ?? "", isLive: card.isLive)
        let what = card.title == nil ? card.name : words.spoken
        let rest = [card.note, isOn ? LiveMultiviewText.onScreen : nil, isOff ? limit.map(LiveMultiviewText.line) : nil]
        return ([what] + rest.compactMap { $0 }).joined(separator: ". ")
    }
}
#endif
