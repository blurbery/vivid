import SwiftUI

/// One library's catalogue, with sort, filter and letter menus above a
/// poster grid. Shown inside the Libraries tab on iPhone and iPad.
struct BrowseView: View {
    private let libraryId: Int?
    private let libraryName: String?
    private let libraryType: String?

    #if os(iOS)
    @State private var model = Model()
    @State private var smartDraft: SmartHomeDraft?
    @Environment(AppRouter.self) private var router
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    init(libraryId: Int?, title: String? = nil, libraryType: String? = nil) {
        self.libraryName = title
        self.libraryId = libraryId
        self.libraryType = libraryType
    }

    #if os(iOS)
    private struct Configuration: Equatable {
        let libraryId: Int?
        let libraryType: String?
    }

    private var isOffline: Bool { ConnectionMonitor.shared.isOffline }

    var body: some View {
        content
            .vividBackground()
            .sheet(item: $smartDraft) { SmartHomeEditor($0) }
            .overlay(alignment: .top) {
                if isOffline && !model.items.isEmpty {
                    ServerUnreachablePill()
                        .padding(.top, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: isOffline)
            .onChange(of: CardWatchedMarks.shared.latest) { _, mark in
                if let mark { model.titleWasMarked(mark.contentId, played: mark.played) }
            }
            .onChange(of: isOffline) { _, offline in
                // The server is back, so the page that failed is asked for again.
                if !offline, model.loadMoreFailed {
                    Task { await model.load(reset: false) }
                }
            }
            .refreshable { await model.load(reset: true) }
            .task(id: Configuration(libraryId: libraryId, libraryType: libraryType)) {
                guard await model.configure(libraryId: libraryId, libraryType: libraryType) else { return }
                await model.load(reset: true)
                await model.loadFacetsIfNeeded()
            }
    }

    @ViewBuilder
    private var content: some View {
        if !model.items.isEmpty {
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    controls
                    CatalogGrid(
                        items: model.items,
                        isLoading: model.isLoading,
                        hasMore: model.hasMore,
                        loadMoreFailed: model.loadMoreFailed,
                        forcesThreeColumnsOnPhone: libraryId != nil,
                        onLoadMore: { Task { await model.load(reset: false) } }
                    )
                    .padding(.horizontal, 16)
                }
            }
            .duoRefreshLayout()
            .reportsPageChromeScroll()
        } else if let error = model.error {
            ErrorView(state: error, onRetry: { Task { await model.load(reset: true) } })
        } else if model.isLoading {
            MobilePageLoadingDots()
        } else {
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    controls
                    emptyState
                        .frame(minHeight: 320)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
            }
            .duoRefreshLayout()
            .reportsPageChromeScroll()
        }
    }

    /// With filters on, the empty state offers Reset filters, the same as
    /// the filter menu: it keeps the sort and letter.
    private var emptyState: EmptyStateView {
        let empty = EmptyStateView(icon: "film", title: "No items found", subtitle: "Try adjusting your filters")
        guard model.filters.hasActiveFilters else { return empty }
        return empty.action("Reset filters", systemImage: "xmark.circle") {
            Task { await model.resetFilters() }
        }
    }

    /// The menus row, and the chips for active filters below it.
    @ViewBuilder
    private var controls: some View {
        LibraryControlsRow {
            sortMenu
            filterMenu
        } search: {
            searchButton
        } letters: {
            letterMenu
        }
        .padding(.horizontal, 16)
        if model.filters.hasActiveFilters {
            chipRow
        }
    }

    // MARK: Menus

    private func capsuleLabel(
        systemImage: String,
        title: LocalizedStringKey,
        detail: String? = nil,
        badge: Int = 0
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .vividFont(size: 13, weight: .semibold)
            Text(title)
                .vividFont(.body)
            if let detail {
                Text(verbatim: detail)
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            if badge > 0 {
                Text("\(badge)")
                    .vividFont(size: 11, weight: .bold, design: .monospaced)
                    .foregroundStyle(Color.vividBackground)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.vividOnSurface))
            }
        }
        .foregroundStyle(Color.vividOnSurface)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .vividGlass(in: .capsule)
    }

    private var sortMenu: some View {
        let filters = model.filters
        return Menu {
            ForEach(CatalogSortKey.available(for: model.mediaType), id: \.self) { key in
                Button {
                    Task { await model.sort(by: key) }
                } label: {
                    if key == filters.sort {
                        Label(key.label, systemImage: filters.effectiveOrder == .asc ? "arrow.up" : "arrow.down")
                    } else {
                        Text(verbatim: key.label)
                    }
                }
            }
        } label: {
            capsuleLabel(
                systemImage: "arrow.up.arrow.down",
                title: "Sort",
                detail: filters.sort.directionLabel(for: filters.effectiveOrder)
            )
        }
    }

    private var filterMenu: some View {
        Menu {
            if model.facetsFailed {
                Text("Couldn’t load filter options")
                Button {
                    Task { await model.loadFacetsIfNeeded() }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                Divider()
            } else if model.isLoadingFacets {
                Text("Loading filter options…")
            }
            if let libraryId, let libraryName {
                Button {
                    smartDraft = SmartHomeDraft(
                        libraryId: libraryId, libraryName: libraryName, mediaType: model.mediaType,
                        filters: model.filters, empty: model.items.isEmpty && !model.isLoading && model.error == nil
                    )
                } label: {
                    Label("Save to Home", systemImage: "house")
                }
                .disabled(model.libraryId != libraryId || !AuthService.shared.hasProfile)
                Divider()
            }
            facetMenus
            Divider()
            if !MediaServerProvider.active.usesNativeUser {
                Toggle("Match all filters", isOn: binding(\.matchAll))
            }
            Toggle("Remember filters", isOn: Binding(
                get: { model.remembersFilters },
                set: { model.remembersFilters = $0 }
            ))
            Button("Reset filters") {
                Task { await model.resetFilters() }
            }
            .disabled(!model.filters.canResetFilters)
        } label: {
            capsuleLabel(
                systemImage: "line.3.horizontal.decrease",
                title: "Filter",
                badge: model.filters.activeFacetCount
            )
        }
    }

    @ViewBuilder
    private var facetMenus: some View {
        let facets = model.facets ?? CatalogFacets()
        let hasProfile = !(AuthService.shared.profileId ?? "").isEmpty
        ForEach(CatalogFacet.available(for: model.mediaType), id: \.self) { facet in
            let options = facets.optionPairs(for: facet, hasProfile: hasProfile)
            if !options.isEmpty {
                Menu(facet.title) {
                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        Toggle(option.label, isOn: Binding(
                            get: { model.filters.isSelected(facet, value: option.value) },
                            set: { _ in
                                var state = model.filters
                                state.toggle(facet, value: option.value)
                                Task { await model.apply(state) }
                            }
                        ))
                    }
                }
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<CatalogFilterState, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.filters[keyPath: keyPath] },
            set: { value in
                var state = model.filters
                state[keyPath: keyPath] = value
                Task { await model.apply(state) }
            }
        )
    }

    /// Opens Search over the page: the tab bar, which holds Search, is
    /// hidden here. A circle as tall as the A–Z pill beside it.
    private var searchButton: some View {
        let symbol = VividTextStyle(size: 13, weight: .semibold)
        let side = (symbol.scaledSize(for: dynamicTypeSize) * 1.2).rounded(.up) + 16
        return Button { router.requestsSearchPage = true } label: {
            Image(systemName: "magnifyingglass")
                .vividFont(symbol)
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .vividGlass(in: Circle())
                // Reaches past the small circle, to about 44 points.
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search")
    }

    /// All, then `#` and A to Z.
    private static let letters: [String?] = [nil, "#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { String($0) }

    private var letterMenu: some View {
        let prefix = model.filters.namePrefix
        return Menu {
            ForEach(Self.letters, id: \.self) { letter in
                Button {
                    var state = model.filters
                    state.namePrefix = letter
                    state.sort = .title
                    state.order = .asc
                    Task { await model.apply(state) }
                } label: {
                    letterLabel(letter, isCurrent: letter == prefix)
                }
            }
        } label: {
            Text(verbatim: prefix ?? String(localized: "A–Z"))
                .vividFont(size: 13, weight: .semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .vividGlass(in: Capsule())
        }
        .accessibilityLabel(Text("A–Z, \(prefix ?? String(localized: "All"))"))
    }

    @ViewBuilder
    private func letterLabel(_ letter: String?, isCurrent: Bool) -> some View {
        let title = letter.map { Text(verbatim: $0) } ?? Text("All")
        if isCurrent {
            Label { title } icon: { Image(systemName: "checkmark") }
        } else {
            title
        }
    }

    // MARK: Chips

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.filters.activeChips) { chip in
                    HStack(spacing: 4) {
                        Text(verbatim: chip.label)
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividOnSurface)
                        Button {
                            Task { await model.remove(chip) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .vividFont(size: 14)
                                .foregroundStyle(Color.vividSecondaryText)
                        }
                        .accessibilityLabel(Text("Remove \(chip.label)"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .vividGlass(in: .capsule)
                }
            }
            .padding(.horizontal, 16)
        }
    }
    #else
    /// Apple TV browses libraries in its own grid; this exists so the
    /// shared routes compile, and draws nothing.
    var body: some View {
        EmptyView()
    }
    #endif
}

#if os(iOS)
/// A library page's menus, with Search beside the letters. Search takes only
/// the room the menus leave: without enough, as with long labels on a narrow
/// iPhone, it isn't offered, so the menus always keep their size and place.
struct LibraryControlsRow<Menus: View, Search: View, Letters: View>: View {
    @ViewBuilder let menus: Menus
    @ViewBuilder let search: Search
    @ViewBuilder let letters: Letters

    var body: some View {
        HStack(spacing: 9) {
            Group { menus }.layoutPriority(1)
            ViewThatFits(in: .horizontal) {
                search.frame(maxWidth: .infinity, alignment: .trailing)
                Spacer(minLength: 0)
            }
            letters.layoutPriority(1)
        }
    }
}
#endif
