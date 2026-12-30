#if os(tvOS)
import SwiftUI

/// A poster in the More Like This and collection rails. Studios & Networks
/// also saves these to disk, so the stored fields and their coding keys must
/// not change.
struct SimilarPosterItem: Identifiable, Hashable, Codable {
    let contentId: String
    let title: String
    let posterUrl: String?
    let posterThumbhash: String?
    let year: Int?

    /// What the poster's hold menu starts from on Apple TV: the title's type
    /// and lists as the server last gave them, and when that was. It isn't
    /// saved and doesn't make two posters different.
    var listState: ListState? = nil

    struct ListState: Sendable {
        let type: String
        let userState: MediaItemUserState
        let readAt: Date
    }

    private enum CodingKeys: String, CodingKey {
        case contentId, title, posterUrl, posterThumbhash, year
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.contentId == rhs.contentId && lhs.title == rhs.title && lhs.posterUrl == rhs.posterUrl
            && lhs.posterThumbhash == rhs.posterThumbhash && lhs.year == rhs.year
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(contentId)
        hasher.combine(title)
        hasher.combine(posterUrl)
        hasher.combine(posterThumbhash)
        hasher.combine(year)
    }

    var id: String { contentId }

    init(item: BrowseItem) {
        contentId = item.contentId
        title = item.title
        posterUrl = item.posterUrl
        posterThumbhash = item.posterThumbhash
        year = item.year
        listState = item.userState.map { ListState(type: item.type, userState: $0, readAt: Date()) }
    }

    init(detail: ItemDetail) {
        contentId = detail.contentId
        title = detail.title
        posterUrl = detail.posterUrl
        posterThumbhash = detail.posterThumbhash
        year = detail.year
    }
}

/// Library titles like this one. Always present, so it can host its own
/// load. While loading it shows the heading over placeholders; once loaded,
/// the heading and rail show only when there are suggestions.
struct TVMoreLikeThisSection: View {
    let sourceId: String
    let sourceDetail: ItemDetail?
    let onSelect: (String) -> Void
    var onFocusChange: ((Bool) -> Void)? = nil

    @State private var items: [SimilarPosterItem] = []
    @State private var itemsContext: String?
    @State private var isLoading = false

    var body: some View {
        let store = TVLibrarySimilarityStore.shared
        let contextKey = store.contextKey
        VStack(alignment: .leading, spacing: 14) {
            if isLoading {
                TVDetailSectionHeader("More Like This")
                TVPosterRailPlaceholder()
            } else if !items.isEmpty, itemsContext == contextKey {
                TVDetailSectionHeader("More Like This")
                TVPosterRail(items: items, onSelect: { onSelect($0.contentId) }, onFocusChange: onFocusChange, offersMenu: true)
            }
        }
        .task(id: "\(sourceId)|\(contextKey)", priority: .userInitiated) {
            items = []
            isLoading = true
            let context = store.contextKey
            do {
                let result = try await store.suggestions(contentId: sourceId, sourceDetail: sourceDetail)
                guard !Task.isCancelled, store.contextKey == context else { return }
                items = result
                itemsContext = context
            } catch {
                guard !Task.isCancelled, store.contextKey == context else { return }
                items = []
            }
            isLoading = false
        }
    }
}

/// A TMDb collection the movie belongs to, with its library titles.
struct TVCollectionRailSection: View {
    let row: MovieCollectionRowStore.Row
    let currentContentId: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TVDetailSectionHeader(verbatim: row.name)
            TVPosterRail(items: row.items) { item in
                guard item.contentId != currentContentId else { return }
                onSelect(item.contentId)
            }
        }
    }
}

/// A row of library posters with Home's card size and captions.
struct TVPosterRail: View {
    let items: [SimilarPosterItem]
    let onSelect: (SimilarPosterItem) -> Void
    var onFocusChange: ((Bool) -> Void)? = nil
    var cardWidth: CGFloat = VividTheme.Skyline.densePosterCardWidth
    /// Nil follows Home's card size.
    var posterSize: CardPosterSize? = nil
    /// The poster last focused, kept by a page that comes back to it. Nil
    /// starts from the first each time.
    var place: Binding<String?>? = nil
    /// Moves focus to that poster each time it goes up.
    var entries = 0
    /// Gives each poster the ordinary hold menu. Only for titles the server
    /// has just listed: a collection's come from an index up to a day old,
    /// which can't say what's watched or saved now.
    var offersMenu = false

    @State private var homeCards = TVHomeCardPreferences.shared
    @FocusState private var focusedId: String?

    private var entryId: String? {
        let kept = place?.wrappedValue
        return items.contains { $0.contentId == kept } ? kept : items.first?.contentId
    }

    var body: some View {
        ScrollViewReader { proxy in
            rail(posterSize ?? homeCards.presentation.posterSize)
                // Back from another tab, the poster kept may be out of view.
                .onAppear { if let kept = place?.wrappedValue { proxy.scrollTo(kept, anchor: .center) } }
        }
    }

    private func rail(_ posterSize: CardPosterSize) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 44) {
                ForEach(items) { item in
                    let menu = offersMenu ? item.listState : nil
                    TVMediaCard(
                        title: item.title,
                        posterUrl: item.posterUrl ?? "",
                        posterThumbhash: item.posterThumbhash,
                        year: item.year,
                        userState: menu.map { menuState(of: item.contentId, from: $0) },
                        action: { onSelect(item) },
                        cardWidth: cardWidth,
                        posterSize: posterSize,
                        leadingCaption: true,
                        focusBinding: $focusedId,
                        focusContentId: item.contentId,
                        contentId: menu == nil ? nil : item.contentId,
                        mediaType: menu?.type,
                        // These posters have never shown one.
                        showsWatchedTick: false
                    )
                }
            }
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .focusSection()
        // A detail page has its own backdrop, so each poster's ring takes
        // its own colour.
        .environment(\.tvPosterFocusRing, .ownArtwork)
        .defaultFocus($focusedId, entryId, priority: .userInitiated)
        .onChange(of: focusedId) { _, newValue in
            if let newValue { place?.wrappedValue = newValue }
            onFocusChange?(newValue != nil)
        }
        .onChange(of: entries) { _, _ in focusedId = entryId }
    }

    /// The server's answer with what has been changed in Vivid since: the
    /// suggestions are kept for half an hour.
    private func menuState(of contentId: String, from state: SimilarPosterItem.ListState) -> MediaItemUserState {
        let kept = ResponseCache.shared.get(CacheKey.itemUserState(contentId), as: UserItemState.self)
        let lists = kept.flatMap { $0.readAt > state.readAt ? $0 : nil }
        return MediaItemUserState(
            played: CardWatchedMarks.shared.played(contentId, since: state.readAt) ?? state.userState.played,
            isFavorite: lists?.isFavorite ?? state.userState.isFavorite,
            inWatchlist: lists?.inWatchlist ?? state.userState.inWatchlist
        )
    }
}

/// Four empty posters while More Like This loads.
private struct TVPosterRailPlaceholder: View {
    @State private var homeCards = TVHomeCardPreferences.shared

    var body: some View {
        let width = VividTheme.Skyline.densePosterCardWidth * homeCards.presentation.posterSize.scale
        ScrollView(.horizontal) {
            HStack(spacing: 44) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.vividSurfaceElevated)
                        .frame(width: width, height: width * 1.5)
                }
            }
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .allowsHitTesting(false)
    }
}
#endif
