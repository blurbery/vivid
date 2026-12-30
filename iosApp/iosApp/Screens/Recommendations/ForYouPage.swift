import SwiftUI

extension EnvironmentValues {
    /// The For You page tabs, handed to whichever list is showing so the tabs
    /// scroll with its content. Nil when the lists shouldn't draw them.
    @Entry var forYouPageTabs: AnyView? = nil
}

/// The lists For You switches between.
enum ForYouList: String, CaseIterable, Hashable {
    case watchlist
    case favourites
    case collections
    case playlists

    var title: LocalizedStringKey {
        switch self {
        case .watchlist: "Watchlist"
        case .favourites: "Favourites"
        case .collections: "Collections"
        case .playlists: "Playlists"
        }
    }

    var filterChoices: PersonalListFilter.Choices {
        switch self {
        case .watchlist: .watchlist
        case .favourites: .lists
        case .collections: .collections
        case .playlists: []
        }
    }

    /// The lists a server offers, in order. Playlists is only on Emby and
    /// Jellyfin.
    static func offered(for provider: MediaServerProvider) -> [ForYouList] {
        allCases.filter { $0 != .playlists || provider.supportsPlaylists }
    }
}

#if os(iOS)
/// The Library tab on iPhone and iPad: the row of libraries under its
/// Libraries heading, then Watchlist,
/// Favourites, Collections and (on Emby and Jellyfin) Playlists, which
/// switch in place under one row of page tabs with a Filter menu beside
/// them.
struct RecommendationsView: View {
    /// The list showing and each list's filter, which the shell keeps while
    /// another tab is open.
    @Binding var selection: ForYouList
    @Binding var filters: [ForYouList: PersonalListFilter]
    /// The libraries in the server's order. The row shows them in the order
    /// the profile arranged.
    var libraries: [Library] = []
    /// Why the libraries couldn't load, shown in the row's place while none
    /// have, with a retry.
    var librariesError: ErrorState? = nil
    var onRetryLibraries: (() -> Void)? = nil

    /// A library card is being held, so the page holds still under it.
    @State private var isHoldingLibrary = false
    /// Keeps the row where it was scrolled to when the list under it changes.
    @State private var libraryRowScroll = PhoneLibraryRowScrollMemory()
    @State private var libraryOrder = LibraryRowOrderStore.shared
    @Environment(AppRouter.self) private var router
    @State private var chromeScroll = PageChromeScrollState()
    @Environment(\.usesDuoSideTabBar) private var usesDuoSideTabBar
    @Environment(\.duoTabBarLength) private var duoTabBarLength
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        selectedList
            .id(selection)
            .scrollDisabled(isHoldingLibrary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.forYouPageTabs, AnyView(pageHeader))
            .onDuo { $0.duoBottomPageTabs(isActive: usesDuoSideTabBar) { pageTabs } }
            .environment(chromeScroll)
            .modifier(MobileTopScrollEdgeModifier())
            .background(VividAppBackdrop())
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                // Playlists still selected from an Emby or Jellyfin account, now on Silo.
                if !offeredLists.contains(selection) { selection = .watchlist }
            }
    }

    private var offeredLists: [ForYouList] { ForYouList.offered(for: MediaServerProvider.active) }

    @ViewBuilder
    private var selectedList: some View {
        switch selection {
        case .watchlist:
            SavedTitlesList(kind: .watchlist, filter: filter(for: .watchlist), onClearFilters: clearFilters)
        case .favourites:
            SavedTitlesList(kind: .favourites, filter: filter(for: .favourites), onClearFilters: clearFilters)
        case .collections:
            ForYouCollectionsGrid(libraries: libraries, filter: filter(for: .collections), onClearFilters: clearFilters)
        case .playlists:
            ForYouCollectionsGrid(libraries: libraries, filter: filter(for: .playlists), showsPlaylists: true, onClearFilters: clearFilters)
        }
    }

    /// The same as Clear filters in the filter menu.
    private func clearFilters() {
        selectedFilter.wrappedValue = PersonalListFilter()
    }

    private func filter(for list: ForYouList) -> PersonalListFilter {
        (filters[list] ?? PersonalListFilter()).limited(to: list.filterChoices)
    }

    private var selectedFilter: Binding<PersonalListFilter> {
        Binding(
            get: { filter(for: selection) },
            set: { value in
                filters[selection] = value
                chromeScroll.reset()
            }
        )
    }

    // MARK: Library row

    /// What scrolls at the top of whichever list is showing: the Libraries
    /// heading and the library row, then the page tabs unless the Duo keeps
    /// them at the bottom.
    private var pageHeader: some View {
        let shown = libraryOrder.ordered(libraries)
        return VStack(spacing: 4) {
            if !shown.isEmpty {
                // Titled like a Home row, which VoiceOver reads as a heading.
                Group {
                    if shown.contains(where: { $0.isMovieLibrary || $0.isSeriesLibrary || $0.isMixedLibrary }) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 0) {
                                HomeSectionHeader(title: String(localized: "Libraries"))
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 0)
                                chooseMovieButton.fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                HomeSectionHeader(title: String(localized: "Libraries"))
                                chooseMovieButton.padding(.leading, HomeFeedMetrics.gutter)
                            }
                        }
                    } else {
                        HomeSectionHeader(title: String(localized: "Libraries"))
                    }
                }
                .padding(.top, 8)
                PhoneLibraryCardRow(
                    libraries: shown,
                    isHolding: $isHoldingLibrary,
                    scrollMemory: libraryRowScroll,
                    onOpen: { router.navigate(to: .library(libraryId: $0.id, title: $0.name)) },
                    onMove: { library, offset in libraryOrder.move(library, by: offset, in: shown) }
                )
                .padding(.top, 8)
            } else if let librariesError {
                ErrorView(state: librariesError, onRetry: onRetryLibraries)
                    .frame(maxWidth: .infinity)
            }
            if !usesDuoSideTabBar { pageTabs }
        }
    }

    private var chooseMovieButton: some View {
        Button { router.navigate(to: .movieChoice) } label: {
            Label("Choose for me", systemImage: "die.face.5")
                .vividFont(size: 14, weight: .semibold)
                .foregroundStyle(Color.vividOnSurface)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .vividGlass(in: Capsule())
        }
        .padding(.trailing, HomeFeedMetrics.gutter)
    }

    // MARK: Page tabs

    private var pageTabs: some View {
        HStack(spacing: 8) {
            segments
            // Always offered: every list has at least the A–Z choice.
            filterMenu
        }
        .onDuo { $0.frame(maxWidth: PhoneDuo.pageTabsMaxWidth(horizontalSizeClass)) }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    /// The segments split the row evenly while every label fits whole in an
    /// even share, as on iPad and the Duo's inner screen. Otherwise, as can
    /// happen on iPhone, the row scrolls sideways with each label at its full width,
    /// keeping the selected segment in view.
    private var segments: some View {
        ViewThatFits(in: .horizontal) {
            EvenPageTabSegments(spacing: 4) {
                segmentButtons(fillsShare: true)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        segmentButtons(fillsShare: false)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                // Segments slide under the glass's rounded ends.
                .clipShape(Capsule())
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
                .onChange(of: selection) {
                    withAnimation { proxy.scrollTo(selection, anchor: .center) }
                }
            }
        }
        .padding(5)
        // A tap in the gaps stops here. On the Duo the tabs float over the
        // list, and it would otherwise open the poster behind them.
        .contentShape(Capsule())
        .vividGlass(in: Capsule())
        .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 520 : .infinity)
        .frame(maxWidth: duoTabBarLength)
    }

    private func segmentButtons(fillsShare: Bool) -> some View {
        ForEach(offeredLists, id: \.self) { list in
            let isSelected = list == selection
            Button {
                selection = list
                chromeScroll.reset()
            } label: {
                Text(list.title)
                    .vividFont(size: 14, weight: .semibold)
                    .lineLimit(1)
                    .frame(maxWidth: fillsShare ? .infinity : nil)
                    // A scrolling segment is as wide as its label, with room
                    // for the selected capsule around it.
                    .padding(.horizontal, fillsShare ? 0 : 16)
                    .padding(.vertical, PhoneDuo.isDuo ? 0 : 12)
                    .frame(height: PhoneDuo.isDuo ? PhoneDuo.pageTabSegmentHeight : nil)
                    .foregroundStyle(isSelected ? Color.black : Color.white)
                    .background(Capsule().fill(isSelected ? Color.white : Color.clear))
                    // The whole segment takes the tap, not only its title.
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .id(list)
        }
    }

    private var filterMenu: some View {
        let filter = filter(for: selection)
        return Menu {
            PersonalListFilterMenuContent(
                filter: selectedFilter,
                showsAlphabet: true,
                choices: selection.filterChoices
            )
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 50, height: 50)
                .vividGlass(in: Circle())
                .overlay(alignment: .topTrailing) {
                    if filter.isActive {
                        Text("\(filter.activeCount)")
                            .vividFont(size: 11, weight: .bold, design: .monospaced)
                            .foregroundStyle(Color.vividBackground)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.vividOnSurface))
                    }
                }
        }
        .accessibilityLabel(filter.isActive ? Text("Filter, \(filter.activeCount) on") : Text("Filter"))
    }
}

/// The page tabs' even row: every segment gets the same share of the width.
/// Its ideal width gives each segment the widest label's width, so
/// `ViewThatFits` only picks it when no label would be cut short.
private struct EvenPageTabSegments: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = ideals.map(\.height).max() ?? 0
        let gaps = spacing * CGFloat(subviews.count - 1)
        let idealWidth = CGFloat(subviews.count) * (ideals.map(\.width).max() ?? 0) + gaps
        guard let width = proposal.width, width.isFinite else { return CGSize(width: idealWidth, height: height) }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let share = max(0, (bounds.width - gaps) / CGFloat(subviews.count))
        var x = bounds.minX
        for subview in subviews {
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: share, height: bounds.height)
            )
            x += share + spacing
        }
    }
}

#else
/// Apple TV's For You lives in its own tab view. This exists so the shared
/// tab shell compiles, and draws nothing.
struct RecommendationsView: View {
    var body: some View {
        EmptyView()
    }
}
#endif
