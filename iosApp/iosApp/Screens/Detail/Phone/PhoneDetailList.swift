import SwiftUI

#if os(iOS)
enum MobileDetailListTab: Hashable {
    case episodes, trailers, cast, similar, collection, details

    func title(isShort: Bool) -> LocalizedStringResource {
        switch self {
        case .episodes: "Episodes"
        case .trailers: "Trailers"
        case .cast: isShort ? "Cast" : "Cast & Crew"
        case .similar:
            isShort ? LocalizedStringResource("detailList.similar", defaultValue: "Similar",
                                              comment: "Short iPhone tab name for More Like This, titles like this one. Keep it to one short word if you can.")
                : "More Like This"
        case .collection: "Collection"
        case .details: "Details"
        }
    }
}

/// Everything under the opening screen of a movie or series page when
/// Episodes & Extras is set to List: tabs over the chosen section. The tabs
/// pin near the top of the screen, and changing tab never moves them.
struct MobileDetailList<Episodes: View>: View {
    let detail: ItemDetail
    let contentId: String
    let scroller: MobileDetailListScroller
    let scrollState: PhoneDetailScrollState
    let similarTitles: MobileSimilarTitles
    var collection: MovieCollectionRowStore.Row? = nil
    let version: FileVersion?
    var isLoadingVersion = false
    let runtime: Int?
    let tmdbScore: Double?
    let navigation: MobileDetailNavigation
    /// Tests turn it off, so they ask no server.
    var loadsTrailers = true
    /// Nil on a movie.
    let episodes: (() -> Episodes)?

    /// Lasts as long as the page does; nothing is saved.
    @State private var chosen: MobileDetailListTab?
    @State private var trailers = MobileTrailerList()
    @State private var tabBarWidth: CGFloat = 0
    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPinned: Bool { scroller.isPinned }

    /// A section with nothing in it has no tab. One that is still loading
    /// joins once it has something to show, so a tab never goes from under
    /// the viewer.
    private var tabs: [MobileDetailListTab] {
        var tabs: [MobileDetailListTab] = []
        if episodes != nil { tabs.append(.episodes) }
        if !trailers.entries.isEmpty || trailers.didFail { tabs.append(.trailers) }
        if CastCrewGrouping.hasPeople(cast: detail.cast, crew: detail.crew) { tabs.append(.cast) }
        if !similarTitles.items.isEmpty { tabs.append(.similar) }
        if collection != nil { tabs.append(.collection) }
        return tabs + [.details]
    }

    var body: some View {
        let tabs = tabs
        let selected = chosen.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs[0]
        ZStack(alignment: .top) {
            section(selected)
                .id(selected)
                .transition(.opacity)
                // The tabs name the section on screen. This is its heading
                // for VoiceOver's rotor.
                .overlay(alignment: .top) {
                    Color.clear
                        .frame(height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(Text(selected.title(isShort: false)))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilitySortPriority(1)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .contain)
                .padding(.leading, metrics.leading)
                .padding(.trailing, metrics.trailing)
                .padding(.top, metrics.tabBarHeight + metrics.contentGap)
                // Tall enough for the tabs to pin however short the section.
                .frame(maxWidth: .infinity, minHeight: max(0, metrics.size.height - metrics.pin), alignment: .top)
            MobileDetailListBackdrop(detail: detail, scrollState: scrollState, isPinned: isPinned, tabBarWidth: tabBarWidth)
            MobileDetailListTabBar(tabs: tabs, selected: selected, width: $tabBarWidth) { select($0, current: selected) }
        }
        // Always the page's own width. Pictures here are sized from the
        // screen's measurements, and one still at an old size, as when the
        // Duo folds, would widen the page and what is measured from it.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
        .onGeometryChange(for: Bool.self) { [pin = metrics.pin] proxy in
            proxy.frame(in: .named(MobileDetailListSpace.scroll)).minY <= pin + 0.5
        } action: { pinned in
            scroller.isPinned = pinned
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MobileDetailListSpace.content)).minY
        } action: { top in
            scroller.tabsTop = top
        }
        // The iPad's opening screen already ends in a margin.
        .padding(.top, metrics.screen == .pad ? -18 : 0)
        // Trailers can arrive after the viewer has started on the first tab,
        // which then stays the one that's showing.
        // One that goes takes its choice with it, so it can't come back later
        // and take the reader from the tab they were given instead.
        .onChange(of: tabs) { old, new in
            if let chosen, !new.contains(chosen) {
                self.chosen = new.first
            } else if chosen == nil, scroller.offset > 1 {
                chosen = old.first
            }
        }
        .background { shortcuts(tabs, selected: selected) }
        .environment(scroller)
        .loadsTrailers(trailers, contentId: contentId, isEnabled: loadsTrailers)
    }

    @ViewBuilder
    private func section(_ tab: MobileDetailListTab) -> some View {
        switch tab {
        case .episodes:
            if let episodes { episodes() }
        case .trailers:
            MobileDetailListTrailers(trailers: trailers)
        case .cast:
            MobileDetailListPeople(cast: detail.cast ?? [], crew: detail.crew ?? [], onSelect: navigation.openPerson)
        case .similar:
            MobileDetailListPosters(items: similarTitles.items) { navigation.openItem($0.contentId) }
        case .collection:
            if let collection {
                MobileDetailListPosters(items: collection.items, title: collection.name) { item in
                    // The movie being viewed is already open.
                    if item.contentId != detail.contentId { navigation.openItem(item.contentId) }
                }
            }
        case .details:
            MobileDetailListDetails(detail: detail, version: version, isLoadingVersion: isLoadingVersion,
                                    runtime: runtime, tmdbScore: tmdbScore)
        }
    }

    private func select(_ tab: MobileDetailListTab, current: MobileDetailListTab) {
        guard tab != current else {
            // The tab that's showing goes back to its top.
            chosen = tab
            guard isPinned else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.35, extraBounce: 0)) {
                scroller.scrollToTabs(pin: metrics.pin)
            }
            return
        }
        scroller.startAtTop(pin: metrics.pin)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3, extraBounce: 0)) { chosen = tab }
    }

    /// Left and Right on an iPad's keyboard, once the page has reached the tabs.
    @ViewBuilder
    private func shortcuts(_ tabs: [MobileDetailListTab], selected: MobileDetailListTab) -> some View {
        if metrics.isPad, let index = tabs.firstIndex(of: selected) {
            ForEach([-1, 1], id: \.self) { step in
                Button("") {
                    if tabs.indices.contains(index + step) { select(tabs[index + step], current: selected) }
                }
                .keyboardShortcut(step < 0 ? .leftArrow : .rightArrow, modifiers: [])
            }
            .disabled(!isPinned)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }
}

/// What the pinned tabs stand on: the title bar's own glass, grown to take
/// them in, on iPhone, and a soft dark edge everywhere else.
private struct MobileDetailListBackdrop: View {
    let detail: ItemDetail
    let scrollState: PhoneDetailScrollState
    let isPinned: Bool
    let tabBarWidth: CGFloat

    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let logoLeading: CGFloat = 68
    /// What the tabs leave beside the X. Longer names, as in French, or
    /// larger text can leave too little for a logo to be worth showing.
    private var logoWidth: CGFloat? {
        guard metrics.screen == .pad, metrics.size.width >= 1000, tabBarWidth > 0 else { return nil }
        let room = (metrics.size.width - tabBarWidth) / 2 - Self.logoLeading - 16
        return room >= 80 ? min(room, 150) : nil
    }

    var body: some View {
        Color.clear
            .frame(height: 0)
            .overlay(alignment: .top) {
                Group {
                    if metrics.joinsTitleBar {
                        MobileTitleBarGlass(
                            scrollState: scrollState,
                            height: metrics.safeTop + MobileDetailListMetrics.titleBarHeight
                                + (isPinned ? metrics.titleBarGrowth : 0)
                        )
                    } else {
                        softEdge.opacity(isPinned ? 1 : 0)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isPinned)
                .allowsHitTesting(false)
                // Held at the top of the screen as the page scrolls.
                .visualEffect { content, proxy in
                    content.offset(y: -proxy.frame(in: .named(MobileDetailListSpace.scroll)).minY)
                }
            }
    }

    private var softEdge: some View {
        let height = metrics.pin + metrics.tabBarHeight + 24
        return Rectangle()
            .fill(reduceTransparency ? AnyShapeStyle(Color.black) : AnyShapeStyle(.ultraThinMaterial))
            .overlay {
                LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            }
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.62), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(height: height)
            .overlay(alignment: .topLeading) { logo }
            .accessibilityHidden(true)
    }

    /// Beside the X on a wide iPad, where the tabs leave room for it.
    @ViewBuilder
    private var logo: some View {
        if let logoWidth {
            Group {
                if let url = detail.logoUrl, !url.isEmpty {
                    CachedAsyncImage(url: url, contentMode: .fit, alignment: .leading, placeholderStyle: .clear)
                } else {
                    Text(verbatim: detail.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
            .frame(width: logoWidth, height: 26, alignment: .leading)
            .padding(.leading, Self.logoLeading)
            .padding(.top, metrics.pin + 9)
        }
    }
}

/// One glass bar with a lighter capsule on the current tab. Where the names
/// don't fit, they scroll inside it.
private struct MobileDetailListTabBar: View {
    let tabs: [MobileDetailListTab]
    let selected: MobileDetailListTab
    /// How wide the bar came out, for what stands beside it.
    @Binding var width: CGFloat
    let onSelect: (MobileDetailListTab) -> Void

    @State private var fades = Fades()
    @Namespace private var capsule
    @Environment(\.mobileDetailListMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Fades: Equatable {
        var leading = false
        var trailing = false
    }

    var body: some View {
        let metrics = metrics
        Group {
            if metrics.isPhoneWidth {
                scrollingBar(minWidth: metrics.contentWidth - 2 * metrics.tabPadding)
                    .frame(width: metrics.contentWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, metrics.leading)
            } else {
                ViewThatFits(in: .horizontal) {
                    bar { names }
                    scrollingBar(minWidth: 0)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .frame(maxWidth: widestBar)
                .frame(maxWidth: .infinity)
            }
        }
        .visualEffect { [pin = metrics.pin] content, proxy in
            content.offset(y: max(0, pin - proxy.frame(in: .named(MobileDetailListSpace.scroll)).minY))
        }
    }

    /// Clear of the X on one side and Share and Download on the other. Both
    /// sides keep as much, so the bar stays in the middle of the screen.
    private var widestBar: CGFloat {
        switch metrics.screen {
        case .pad: metrics.size.width - 2 * 106
        case .duoInner where metrics.stripEdge != nil: metrics.size.width - 2 * (metrics.stripWidth + 16)
        default: metrics.contentWidth
        }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(metrics.tabPadding)
            .frame(height: metrics.tabBarHeight)
            .background {
                Color.clear.vividGlass(in: Capsule(), tint: .black.opacity(0.26))
            }
            .contentShape(Capsule())
            .accessibilityElement(children: .contain)
    }

    private var names: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                name(tab).id(tab)
            }
        }
    }

    private func scrollingBar(minWidth: CGFloat) -> some View {
        bar {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    names.frame(minWidth: max(0, minWidth))
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onScrollGeometryChange(for: Fades.self) { geometry in
                    Fades(leading: geometry.contentOffset.x > 4,
                          trailing: geometry.contentOffset.x < geometry.contentSize.width - geometry.containerSize.width - 4)
                } action: { _, new in
                    fades = new
                }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [fades.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 34)
                        Color.black
                        LinearGradient(colors: [.black, fades.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 34)
                    }
                }
                .clipShape(Capsule())
                .onChange(of: selected) { _, tab in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3, extraBounce: 0)) {
                        proxy.scrollTo(tab, anchor: .center)
                    }
                }
            }
        }
    }

    private func name(_ tab: MobileDetailListTab) -> some View {
        let isSelected = tab == selected
        let height = metrics.tabBarHeight - 2 * metrics.tabPadding
        return Button { onSelect(tab) } label: {
            Text(tab.title(isShort: metrics.usesShortTabNames))
                .vividFont(size: 15, weight: .semibold)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isSelected ? Color.white : Color.vividSecondaryText)
                .padding(.horizontal, metrics.usesShortTabNames ? 9 : 14)
                .frame(maxWidth: metrics.usesShortTabNames ? .infinity : nil, minHeight: height, maxHeight: height)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.white.opacity(0.15))
                            .matchedGeometryEffect(id: "current", in: capsule)
                    }
                }
                // The bar's own height, 44 points or more, and no wider, so
                // neighbours never share an edge.
                .padding(.vertical, metrics.tabPadding)
                .contentShape(Rectangle())
                .padding(.vertical, -metrics.tabPadding)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
