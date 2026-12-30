#if os(tvOS)
import SwiftUI

/// Where the list page puts everything, in points on the 1920 by 1080 screen.
/// The page is exactly one screen tall, so it never scrolls past the fold and
/// the logo stays where it settled.
enum TVDetailListLayout {
    /// The screen's top edge is this far above the lower page's.
    static let pageTop: CGFloat = 26
    /// Under the centred logo, or level with the one in the corner.
    static func tabsTop(isCentred: Bool) -> CGFloat { isCentred ? 238 : 124 }
    /// The corner logo's box is deeper than the centred one's, but the tabs
    /// sit beside it rather than under it.
    static func contentTop(isCentred: Bool) -> CGFloat { isCentred ? 330 : 284 }

    static let listWidth: CGFloat = 900
    static let panelWidth: CGFloat = 640
    /// 1280 by 720 pixels on a 4K Apple TV, which is about what most stills
    /// are, so they aren't stretched.
    static let stillSize = CGSize(width: panelWidth, height: 360)
    static let seasonPosterSize = CGSize(width: 240, height: 360)
    static let posterWidth: CGFloat = 290
    static let headHeight: CGFloat = 62
    static let rowHeight: CGFloat = 72
    static let rowStep: CGFloat = 79
    static let roundSize: CGFloat = 68
    /// Kept clear under a list.
    static let bottomMargin: CGFloat = 36
    /// Room around a list for its rows' lift.
    static let liftMargin: CGFloat = 30
}

/// Where focus is on a movie or series page showing the list.
enum TVDetailListArea {
    /// The opening screen.
    case hero
    case tabs
    /// Whatever is under the tabs.
    case content
}

enum TVDetailListTab: Hashable {
    case episodes, trailers, cast, similar, collection, details

    var title: LocalizedStringKey {
        switch self {
        case .episodes: "Episodes"
        case .trailers: "Trailers"
        case .cast: "Cast & Crew"
        case .similar: "More Like This"
        case .collection: "Collection"
        case .details: "Details"
        }
    }
}

/// What a tab's view needs to take focus from the tabs and give it back.
struct TVDetailListFocus {
    let area: TVDetailListArea
    /// Goes up each time Select is pressed on a tab, to move into its view.
    let entries: Int
    let onFocus: () -> Void

    @MainActor static var opensEverything: Bool { UIAccessibility.isVoiceOverRunning }

    /// Coming from the tabs, only the item last used can take focus, so the
    /// focus engine lands on it however the two line up on screen. From then
    /// on everything can. VoiceOver reaches everything at any time.
    @MainActor func canFocus(isCurrent: Bool) -> Bool {
        Self.opensEverything || area == .content || (isCurrent && area == .tabs)
    }
}

/// Everything under the opening screen of a movie or series page, on one
/// screen: tabs over the chosen section. The page's background and logo carry
/// on behind it unchanged.
struct TVDetailListPage<Episodes: View>: View {
    let detail: ItemDetail
    let contentId: String
    let isCentred: Bool
    let isHeroFocused: Bool
    let trailerEntries: [TrailerRailEntry]
    var collection: MovieCollectionRowStore.Row? = nil
    let version: FileVersion?
    var isLoadingVersion = false
    let runtime: Int?
    let tmdbScore: Double?
    let actions: TVDetailPageActions
    /// Something down here has taken focus.
    var onFocused: () -> Void = {}
    /// Back on the tabs: returns to the opening screen's button last used.
    let onLeave: () -> Void
    /// Nil on a movie.
    let episodes: ((TVDetailListFocus) -> Episodes)?

    @FocusState private var focusedTab: TVDetailListTab?
    @State private var area = TVDetailListArea.hero
    /// This and each tab's place last as long as the page does, so going up
    /// to the opening screen and back down returns to where the viewer was.
    @State private var chosen: TVDetailListTab?
    @State private var entries = 0
    @State private var trailerId: String?
    @State private var personId: String?
    @State private var similarId: String?
    @State private var detailsGroup = 0
    @State private var collectionId: String?
    @State private var similar: [SimilarPosterItem] = []
    @State private var similarContext: String?
    @Environment(TVDetailScrollState.self) private var pageScroll: TVDetailScrollState?

    private typealias Layout = TVDetailListLayout

    /// A section with nothing in it has no tab. One that is still loading
    /// joins once it has something to show, so a tab never goes from under
    /// the viewer.
    private var tabs: [TVDetailListTab] {
        var tabs: [TVDetailListTab] = []
        if episodes != nil { tabs.append(.episodes) }
        if !trailerEntries.isEmpty { tabs.append(.trailers) }
        if CastCrewGrouping.hasPeople(cast: detail.cast, crew: detail.crew) { tabs.append(.cast) }
        if !similar.isEmpty, similarContext == TVLibrarySimilarityStore.shared.contextKey { tabs.append(.similar) }
        if collection != nil { tabs.append(.collection) }
        return tabs + [.details]
    }

    var body: some View {
        let tabs = tabs
        let selected = chosen.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs[0]
        let focus = TVDetailListFocus(area: area, entries: entries, onFocus: contentFocused)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                // Kept while another tab shows, so its place in the list is too.
                if let episodes {
                    let isShown = selected == .episodes
                    episodes(isShown ? focus : TVDetailListFocus(area: .hero, entries: entries, onFocus: {}))
                        .opacity(isShown ? 1 : 0)
                        .disabled(!isShown)
                        .accessibilityHidden(!isShown)
                }
                section(selected, focus: focus)
                    .id(selected)
                    .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.18), value: selected)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
            .onExitCommand { focusedTab = selected }
            .padding(.top, Layout.contentTop(isCentred: isCentred) - Layout.pageTop)

            tabBar(tabs, selected: selected)
                .padding(.top, Layout.tabsTop(isCentred: isCentred) - Layout.pageTop)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) { TVDetailFocusFloor().frame(height: 2) }
        .onChange(of: focusedTab) { _, tab in
            guard let tab else { return }
            area = .tabs
            chosen = tab
            onFocused()
            pageScroll?.bringToFold()
        }
        .onChange(of: isHeroFocused, initial: true) { _, focused in
            if focused { area = .hero }
        }
        .task(id: "\(contentId)|\(TVLibrarySimilarityStore.shared.contextKey)", priority: .utility) {
            await loadSimilar()
        }
    }

    // MARK: Tabs

    private func tabBar(_ tabs: [TVDetailListTab], selected: TVDetailListTab) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                Button { entries += 1 } label: {
                    Text(tab.title)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                }
                .buttonStyle(TVDetailListTabStyle(isSelected: tab == selected))
                .focused($focusedTab, equals: tab)
                .accessibilityAddTraits(tab == selected ? .isSelected : [])
                // From above or below, focus lands on the tab that is showing.
                .disabled(!(area == .tabs || tab == selected || TVDetailListFocus.opensEverything))
            }
        }
        .padding(5)
        .vividGlass(in: Capsule(), tint: .black.opacity(0.26))
        // Beside the corner logo, long names shrink before they reach it.
        .frame(maxWidth: isCentred ? 1720 : 1030, alignment: isCentred ? .center : .trailing)
        .padding(.horizontal, TVDetailHeroLayout.horizontalInset)
        .frame(maxWidth: .infinity, alignment: isCentred ? .center : .trailing)
        .focusSection()
        .onExitCommand(perform: onLeave)
    }

    private func contentFocused() {
        if area != .content { area = .content }
        onFocused()
        pageScroll?.bringToFold()
    }

    // MARK: Sections

    @ViewBuilder
    private func section(_ tab: TVDetailListTab, focus: TVDetailListFocus) -> some View {
        switch tab {
        case .episodes:
            EmptyView()
        case .trailers:
            TVDetailListTrailers(entries: trailerEntries, focus: focus, currentId: $trailerId, onSelect: actions.selectTrailer)
        case .cast:
            TVDetailListPeople(cast: detail.cast ?? [], crew: detail.crew ?? [], focus: focus, currentId: $personId,
                               onSelect: actions.selectPerson)
        case .similar:
            posters(similar, focus: focus, place: $similarId, offersMenu: true) { actions.selectItem($0.contentId) }
        case .collection:
            if let collection {
                VStack(alignment: .leading, spacing: 18) {
                    TVDetailSectionHeader(verbatim: collection.name)
                        .padding(.leading, TVDetailHeroLayout.horizontalInset)
                    posters(collection.items, focus: focus, place: $collectionId) { item in
                        guard item.contentId != detail.contentId else { return }
                        actions.selectItem(item.contentId)
                    }
                }
            }
        case .details:
            TVDetailListDetails(detail: detail, version: version, isLoadingVersion: isLoadingVersion, runtime: runtime,
                                tmdbScore: tmdbScore, focus: focus, currentGroup: $detailsGroup)
        }
    }

    private func posters(_ items: [SimilarPosterItem], focus: TVDetailListFocus, place: Binding<String?>,
                         offersMenu: Bool = false, onSelect: @escaping (SimilarPosterItem) -> Void) -> some View {
        TVPosterRail(items: items, onSelect: onSelect, onFocusChange: { if $0 { focus.onFocus() } },
                     cardWidth: Layout.posterWidth, posterSize: .standard, place: place, entries: focus.entries,
                     offersMenu: offersMenu)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, TVDetailHeroLayout.horizontalInset)
            .disabled(focus.area == .hero && !TVDetailListFocus.opensEverything)
    }

    private func loadSimilar() async {
        let store = TVLibrarySimilarityStore.shared
        let context = store.contextKey
        guard let items = try? await store.suggestions(contentId: contentId, sourceDetail: detail),
              !Task.isCancelled, store.contextKey == context else { return }
        similar = items
        similarContext = context
    }
}

/// Brings focus back to the opening screen's button last used, whichever one
/// the focus engine finds nearest on the way up from the tabs.
struct TVDetailLastButton: ViewModifier {
    let isEnabled: Bool
    /// The button last used, or Play when that has gone.
    let target: TVDetailHeroFocus
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    @Binding var lastAction: TVDetailHeroFocus

    func body(content: Content) -> some View {
        content.onChange(of: focus.wrappedValue) { old, new in
            guard isEnabled, let new, new.isActionRow else { return }
            // From nowhere on the opening screen is from the tabs, or from a
            // menu, which gives focus back to the button that opened it.
            if old == nil, new != target {
                focus.wrappedValue = target
            } else {
                lastAction = new
            }
        }
    }
}

/// The bottom of the list page, which Down stops at. SwiftUI puts an
/// invisible focus stop past the end of a scroll view's content, and with
/// nothing else below, Down from the last control would land on it and leave
/// nothing lit. This sits just above that, and turns the move down.
private struct TVDetailFocusFloor: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Floor() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Floor: UIView {
        override var canBecomeFocused: Bool { true }
        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            context.nextFocusedView !== self
        }
    }
}

// MARK: - Surfaces

private struct TVDetailListTabStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tab(label: configuration.label, isSelected: isSelected)
    }

    private struct Tab: View {
        let label: ButtonStyleConfiguration.Label
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            label
                .foregroundStyle(isSelected || isFocused ? Color.white : Color.vividSecondaryText)
                .background(.white.opacity(isFocused ? 0.2 : isSelected ? 0.15 : 0), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(TVDetailGlassRim.gradient, lineWidth: 2.5)
                        .opacity(isFocused ? 1 : 0)
                }
                .contentShape(Capsule())
                .focusEffectDisabled()
                .animation(.easeOut(duration: VividTheme.fastDuration), value: isFocused)
                .animation(.easeOut(duration: VividTheme.fastDuration), value: isSelected)
        }
    }
}

/// A row, or a person in Cast & Crew: clear until it has focus, then the same
/// dark glass and bright rim as the buttons. The current one keeps a faint
/// fill while focus is beside it or above it.
struct TVDetailListItemStyle: ButtonStyle {
    let isCurrent: Bool
    var cornerRadius: CGFloat = TVDetailListLayout.rowHeight / 2

    func makeBody(configuration: Configuration) -> some View {
        Item(configuration: configuration, isCurrent: isCurrent, cornerRadius: cornerRadius)
    }

    private struct Item: View {
        let configuration: ButtonStyleConfiguration
        let isCurrent: Bool
        let cornerRadius: CGFloat
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            configuration.label
                .foregroundStyle(isFocused ? Color.white : Color.vividTextStrong)
                .background {
                    if isFocused {
                        Color.clear.vividGlass(in: shape, tint: .black.opacity(0.26))
                    } else if isCurrent {
                        shape.fill(.white.opacity(0.1))
                    }
                }
                .overlay {
                    shape
                        .strokeBorder(TVDetailGlassRim.gradient, lineWidth: 2.5)
                        .opacity(isFocused ? 1 : 0)
                }
                .shadow(color: .black.opacity(isFocused ? 0.36 : 0), radius: isFocused ? 20 : 0, y: isFocused ? 8 : 0)
                .contentShape(shape)
                .scaleEffect(configuration.isPressed ? 0.98 : isFocused ? 1.02 : 1)
                .focusEffectDisabled()
                .animation(.smooth(duration: 0.24, extraBounce: 0), value: isFocused)
                .animation(.easeOut(duration: VividTheme.fastDuration), value: configuration.isPressed)
        }
    }
}

/// A round button beside the panel's title, in the opening screen's glass.
struct TVDetailListRound<Control: View>: View {
    let systemImage: String
    let isFocused: Bool
    var isPressed = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 24, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: TVDetailListLayout.roundSize, height: TVDetailListLayout.roundSize)
            .modifier(TVDetailCentredGlass(isFocused: isFocused, isPressed: isPressed, lift: 1.12, control: control))
    }
}

/// The picture at the top of the panel, in its own frame.
struct TVDetailListPicture<Art: View>: View {
    var size = TVDetailListLayout.stillSize
    @ViewBuilder let art: () -> Art

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Color.vividSurfaceElevated
            .overlay { art() }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            .accessibilityHidden(true)
    }
}

/// Fades whatever scrolls under a list's top and bottom edges. The content
/// keeps the same margins, so nothing at rest is faded.
struct TVDetailListEdges: ViewModifier {
    static let lead: CGFloat = 12
    static let tail: CGFloat = 46

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.lead)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.tail)
            }
        }
    }
}

/// A scroll view of equal rows that is only ever moved from here: the current
/// row keeps the same place on screen once there is enough above it, so its
/// neighbours always show. The system's own scrolling is off, as it isn't
/// needed and would pull against this.
struct TVDetailListScroll<Rows: View>: View {
    let count: Int
    let current: Int
    let step: CGFloat
    /// How many rows stay above the current one.
    let lead: Int
    @ViewBuilder let rows: () -> Rows

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition()

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ScrollView(.vertical) {
                rows()
                    .padding(.top, TVDetailListEdges.lead)
                    .padding(.bottom, TVDetailListEdges.tail)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .scrollDisabled(true)
            .modifier(TVDetailListEdges())
            .onAppear { position.scrollTo(y: offset(height)) }
            .onChange(of: current) { _, _ in
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.32, extraBounce: 0)) {
                    position.scrollTo(y: offset(height))
                }
            }
        }
    }

    private func offset(_ height: CGFloat) -> CGFloat {
        let content = CGFloat(count) * step + TVDetailListEdges.lead + TVDetailListEdges.tail
        return min(max(0, CGFloat(current - lead) * step), max(0, content - height))
    }
}

/// The left column's list: single rows, the current one in fourth place.
struct TVDetailListRows<Rows: View>: View {
    let count: Int
    let currentIndex: Int
    /// The list starts under the season button, or at the top.
    var topInset: CGFloat = 0
    @ViewBuilder let rows: () -> Rows

    private typealias Layout = TVDetailListLayout

    var body: some View {
        TVDetailListScroll(count: count, current: currentIndex, step: Layout.rowStep, lead: 3) {
            LazyVStack(spacing: Layout.rowStep - Layout.rowHeight, content: rows)
                .padding(.horizontal, Layout.liftMargin)
        }
        .frame(width: Layout.listWidth + Layout.liftMargin * 2)
        // Before the padding: a section reaching up over the season button
        // would hide it from a move up out of the list.
        .focusSection()
        .padding(.top, topInset - TVDetailListEdges.lead)
        .padding(.bottom, Layout.bottomMargin)
        .padding(.leading, TVDetailHeroLayout.horizontalInset - Layout.liftMargin)
    }
}

/// The panel beside a list, against the page's trailing margin.
struct TVDetailListPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(width: TVDetailListLayout.panelWidth, alignment: .leading)
            .focusSection()
            // A long summary under a two-line title gives way here.
            .padding(.bottom, 60)
            .padding(.trailing, TVDetailHeroLayout.horizontalInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// The facts and the title under the panel's picture.
struct TVDetailListHeading: View {
    let facts: String
    /// The round button in focus, which the line names instead.
    var button: Text? = nil
    let title: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let button {
                    button.fontWeight(.semibold).foregroundStyle(Color.white)
                } else {
                    Text(verbatim: facts).fontWeight(.medium).foregroundStyle(Color.vividSecondaryText)
                }
            }
            .font(.system(size: 25))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: 34)
            title
                .font(.system(size: 37, weight: .bold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
