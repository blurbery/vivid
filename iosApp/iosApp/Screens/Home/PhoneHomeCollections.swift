#if os(iOS)
import SwiftUI

/// A collection's poster, or a stack glyph when the server has none. Shared
/// by the Home row, the settings preview and the pick grid.
private struct PhoneHomeCollectionPoster: View {
    let collection: LibraryCollection
    let width: CGFloat
    var cornerRadius: CGFloat = HomeFeedMetrics.posterRadius

    private var height: CGFloat { (width * HomeFeedMetrics.posterAspect).rounded() }

    var body: some View {
        artwork
            .frame(width: width, height: height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // The same hairline as Home's posters, so dark artwork keeps its edge.
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 0.5)
            )
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = collection.posterUrl, !url.isEmpty {
            AsyncImageView(
                url: url,
                thumbhash: collection.posterThumbhash,
                targetSize: CGSize(width: width, height: height),
                contentMode: .fill
            )
        } else {
            ZStack {
                Color.vividSurfaceVariant
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: width * 0.2, weight: .semibold))
                    .foregroundColor(.vividSecondaryText)
            }
        }
    }
}

// MARK: - Home row

/// Always the last row on Home, outside the server's own rows. Posters match
/// the other Home rows and open the collection's page.
struct PhoneHomeCollectionsRow: View {
    @State private var store = HomeCollectionsStore.shared
    @State private var homeCards = TVHomeCardPreferences.shared
    @Environment(AppRouter.self) private var router

    var body: some View {
        if store.showsRow {
            VStack(alignment: .leading, spacing: HomeFeedMetrics.headerGap) {
                HomeSectionHeader(title: String(localized: "Collections"))

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: HorizontalMediaRailLayout.cardAlignment, spacing: HomeFeedMetrics.cardSpacing) {
                        ForEach(store.rowCollections) { entry in
                            card(entry)
                        }
                    }
                    .scrollTargetLayout()
                    .phoneMediaRailBounds()
                }
                .scrollTargetBehavior(HorizontalMediaRailLayout.targetBehavior)
                .contentMargins(.horizontal, HomeFeedMetrics.gutter, for: .scrollContent)
                .scrollClipDisabled()
            }
        }
    }

    private func card(_ entry: HomeCollection) -> some View {
        let width = HomeFeedMetrics.posterWidth * homeCards.presentation.posterSize.scale
        return Button {
            router.navigate(to: .libraryCollection(
                libraryId: entry.libraryID, collectionId: entry.id,
                title: entry.collection.name, kind: entry.collection.kind ?? .regular
            ))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                PhoneHomeCollectionPoster(collection: entry.collection, width: width)
                caption(entry.collection)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(libraryCollectionAccessibilityLabel(entry.collection))
        .addToLiveMenu({ LiveCandidate(collection: entry.collection, libraryID: entry.libraryID) }) {
            router.navigate(to: .libraryCollection(
                libraryId: entry.libraryID, collectionId: entry.id,
                title: entry.collection.name, kind: entry.collection.kind ?? .regular
            ))
        }
    }

    /// The name, and the title count when captions show metadata, following
    /// the Home caption setting.
    @ViewBuilder
    private func caption(_ collection: LibraryCollection) -> some View {
        let caption = homeCards.presentation.caption
        if caption.showsTitle {
            VStack(alignment: .leading, spacing: 1) {
                Text(collection.name)
                    .vividFont(size: 13, weight: .semibold)
                    .foregroundStyle(Color.vividOnSurface)
                    .vividLineLimit(1, reservesGrownSpace: true)
                    .truncationMode(.tail)
                if caption.showsMetadata, let count = collection.itemCount.map({ String(localized: "\($0) titles") }) {
                    Text(count)
                        .vividFont(size: 11, weight: .regular)
                        .foregroundStyle(Color.vividOnSurface.opacity(0.5))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Settings

struct PhoneHomeCollectionsSettingsView: View {
    @State private var store = HomeCollectionsStore.shared
    @State private var catalogue: [HomeCollection] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var statusText: String {
        switch store.status {
        case .needsAccount: String(localized: "Sign in to a server and choose a profile to use Collections.")
        case .loading, .idle: String(localized: "Loading your server’s collections…")
        case .failed: String(localized: "Couldn’t load your server’s collections. Check your connection and try again.")
        case .ready where store.collections.isEmpty: String(localized: "This server has no collections yet.")
        case .ready: String(localized: "The last row on Home. \(store.picks.count) of \(HomeCollectionsStore.maxPicks) chosen.")
        }
    }

    var body: some View {
        HomeSettingsContent(header: SettingsPageHeader(title: "Collections", subtitle: "", systemImage: "square.stack.3d.up")) {
            Text(verbatim: statusText)
                .font(.footnote)
                .foregroundStyle(SettingsStagePalette.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            switch store.status {
            case .ready:
                readyContent
            case .loading, .idle:
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
            case .failed:
                HomeSettingsGroup {
                    Button { Task { await store.loadIfNeeded(force: true) } } label: {
                        Text("Try Again").homeSettingsRow()
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                }
            case .needsAccount:
                EmptyView()
            }
        }
        .settingsHomeStage(rowsAt: .collections)
        .task { await store.loadIfNeeded(force: true) }
        .onChange(of: store.collections, initial: true) { _, entries in
            // Interleave personal and server collections once per refresh.
            catalogue = entries.sorted {
                let order = TitleSortOrder.compare($0.collection.name, $1.collection.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        HomeSettingsGroup {
            Toggle("Show on Home", isOn: Binding(get: { store.isEnabled }, set: { store.setEnabled($0) }))
                .homeSettingsRow()
        }

        if !store.collections.isEmpty {
            HomePicksPreview(
                picks: store.picks, columns: 5,
                emptyHint: "Choose collections below to show them on Home.",
                arrangingHint: "Drag posters to reorder. Tap − to remove.",
                name: { store.collection($0)?.collection.name ?? $0 },
                remove: store.toggle, move: store.move, place: store.place
            ) { id, width in
                if let entry = store.collection(id) {
                    PhoneHomeCollectionPoster(collection: entry.collection, width: width, cornerRadius: 10)
                }
            }

            HomeSettingsGroup(
                heading: PhoneSettingsSectionHeader("All Collections"),
                footer: String(localized: "Tap a collection to add it to Home or remove it. Up to \(HomeCollectionsStore.maxPicks) can be chosen.")
            ) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10, alignment: .top)], spacing: 12) {
                    ForEach(catalogue) { entry in
                        pickTile(entry)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }

            HomeSettingsGroup(footer: HomeSettingsCopy.footer(
                String(localized: "Automatic shows the \(HomeCollectionsStore.maxPicks) server collections with the most titles."),
                HomeSettingsCopy.synced
            )) {
                Button { store.resetToAutomatic() } label: { Text("Reset to Automatic").homeSettingsRow() }
                    .buttonStyle(SettingsPanelRowStyle())
            }
        }
    }

    private func pickTile(_ entry: HomeCollection) -> some View {
        let picked = store.isPicked(entry.id)
        let unavailable = !picked && store.picks.count >= HomeCollectionsStore.maxPicks
        let name = entry.collection.name
        return Button {
            withAnimation(reduceMotion ? nil : .default) { store.toggle(entry.id) }
        } label: {
            VStack(spacing: 5) {
                GeometryReader { proxy in
                    PhoneHomeCollectionPoster(collection: entry.collection, width: proxy.size.width, cornerRadius: 10)
                        .homePickSelection(picked, radius: 10)
                }
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                Text(verbatim: name)
                    .font(.caption)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .multilineTextAlignment(.center)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .opacity(unavailable ? 0.4 : 1)
        .accessibilityLabel(picked ? Text("\(name), chosen") : Text(verbatim: name))
    }
}
#endif
