import SwiftUI

/// Search's row of collections, playlists, studios and networks, on the cards
/// their own pages and Home already use. A card opens the existing page.
struct SearchGroupsRow: View {
    let groups: [SearchGroup]
    let onOpen: (SearchGroup) -> Void

    @State private var studios = StudiosNetworksStore.shared
    @State private var homeCards = TVHomeCardPreferences.shared

    /// Named for what it holds; a mix is still collections of titles.
    private var title: LocalizedStringKey {
        var kinds = Set<LibraryCollectionKind?>()
        for group in groups {
            if case .collection(let entry) = group {
                kinds.insert(entry.collection.kind == .playlist ? .playlist : .regular)
            } else {
                kinds.insert(nil)
            }
        }
        if kinds == [.playlist] { return "Playlists" }
        if kinds == [nil] { return "Studios & Networks" }
        return "Collections"
    }

    private var hasPosters: Bool {
        groups.contains { if case .collection = $0 { true } else { false } }
    }

    private func logo(_ brand: StudioNetworkBrand, width: CGFloat) -> some View {
        let height = width * 9 / 16
        return StudioNetworkLogo(brand: brand, url: studios.results[brand.id]?.logoURL, fallbackName: brand.name)
            .frame(maxWidth: width * 0.62, maxHeight: height * 0.42 * brand.logoHeightScale)
            .frame(width: width, height: height)
            .background(Color.white.opacity(0.06))
    }

    #if os(iOS)
    private var posterWidth: CGFloat { HomeFeedMetrics.posterWidth * homeCards.presentation.posterSize.scale }
    private var tileWidth: CGFloat { HomeFeedMetrics.stillWidth * homeCards.presentation.posterSize.scale / 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MobileSectionHeader(title: Text(title))
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: HomeFeedMetrics.cardSpacing) {
                    ForEach(groups) { card($0) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .phoneMediaRailBounds()
            }
        }
        // Steps out of the page's margin, as the People row does.
        .padding(.horizontal, -16)
    }

    @ViewBuilder
    private func card(_ group: SearchGroup) -> some View {
        switch group {
        case .collection(let entry):
            Button { onOpen(group) } label: {
                ForYouCollectionCard(collection: entry.collection, width: posterWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(libraryCollectionAccessibilityLabel(entry.collection))
            .addToLiveMenu({ LiveCandidate(collection: entry.collection, libraryID: entry.libraryID) }) { onOpen(group) }
        case .brand(let brand):
            let shape = RoundedRectangle(cornerRadius: HomeFeedMetrics.stillRadius, style: .continuous)
            Button { onOpen(group) } label: {
                logo(brand, width: tileWidth)
                    .clipShape(shape)
                    .overlay(shape.stroke(.white.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(brand.name)
            .addToLiveMenu({ LiveCandidate(brandID: brand.id, name: brand.name) }) { onOpen(group) }
            // Level with the posters beside it.
            .frame(height: hasPosters ? posterWidth * VividTheme.posterCardHeight / VividTheme.posterCardWidth : nil)
        }
    }
    #else
    private static let posterWidth = VividTheme.Skyline.densePosterCardWidth
    private static let tileWidth = TVStudiosNetworksRow.tileWidth(screenWidth: 1920)

    var body: some View {
        TVDetailSection(title: title) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(groups) { card($0) }
                }
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            // Keeps the focused card's lift from being cut off.
            .scrollClipDisabled()
            .focusSection()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func card(_ group: SearchGroup) -> some View {
        switch group {
        case .collection(let entry):
            CollectionPosterCard(
                collection: entry.collection,
                cardWidth: Self.posterWidth,
                loadsArtwork: true,
                prefersDefaultFocus: false,
                namespace: nil,
                onFocus: {},
                action: { onOpen(group) },
                libraryID: entry.libraryID
            )
        case .brand(let brand):
            Button { onOpen(group) } label: {
                logo(brand, width: Self.tileWidth)
                    .overlay { TVFocusRing() }
            }
            .buttonStyle(.card)
            .accessibilityLabel(brand.name)
            .addToLiveMenu({ LiveCandidate(brandID: brand.id, name: brand.name) }) { onOpen(group) }
            // Level with the posters beside it.
            .frame(height: hasPosters ? posterHeight : nil)
        }
    }

    private var posterHeight: CGFloat {
        Self.posterWidth * UICustomizationPreferences.shared.cardPresentation.posterSize.scale * 1.5
    }
    #endif
}
