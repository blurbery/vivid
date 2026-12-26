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

    var id: String { contentId }

    init(item: BrowseItem) {
        contentId = item.contentId
        title = item.title
        posterUrl = item.posterUrl
        posterThumbhash = item.posterThumbhash
        year = item.year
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
                TVPosterRail(items: items, onSelect: { onSelect($0.contentId) }, onFocusChange: onFocusChange)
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
                    TVMediaCard(
                        title: item.title,
                        posterUrl: item.posterUrl ?? "",
                        posterThumbhash: item.posterThumbhash,
                        year: item.year,
                        action: { onSelect(item) },
                        cardWidth: cardWidth,
                        posterSize: posterSize,
                        leadingCaption: true,
                        focusBinding: $focusedId,
                        focusContentId: item.contentId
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
