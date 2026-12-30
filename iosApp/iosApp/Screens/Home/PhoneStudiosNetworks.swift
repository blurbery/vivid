#if os(iOS)
import SwiftUI

/// Logo tile for the Home row.
private struct PhoneStudioNetworkTile: View {
    let id: String
    let width: CGFloat
    @State private var store = StudiosNetworksStore.shared

    var body: some View {
        StudioNetworkLogo(brand: store.brand(id), url: store.results[id]?.logoURL, fallbackName: id)
            .frame(maxWidth: width * 0.62, maxHeight: width * 9 / 16 * 0.42 * (store.brand(id)?.logoHeightScale ?? 1))
            .frame(width: width, height: width * 9 / 16)
            .background(Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: HomeFeedMetrics.stillRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: HomeFeedMetrics.stillRadius, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 0.5)
            )
    }
}

// MARK: - Home row

/// Pinned under the Spotlight with no header. Scrolls like the other Home
/// rows, with tiles half the width of a Continue Watching still at the
/// Large Home poster size.
struct PhoneStudiosNetworksRow: View {
    @State private var store = StudiosNetworksStore.shared
    @State private var homeCards = TVHomeCardPreferences.shared
    @Environment(AppRouter.self) private var router

    private var tileWidth: CGFloat {
        HomeFeedMetrics.stillWidth * homeCards.presentation.posterSize.scale / 2
    }

    var body: some View {
        if store.showsRow {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: HomeFeedMetrics.cardSpacing) {
                    ForEach(store.picks, id: \.self) { id in
                        Button { router.navigate(to: .studioNetwork(brandId: id)) } label: {
                            PhoneStudioNetworkTile(id: id, width: tileWidth)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.brand(id)?.name ?? id)
                        .addToLiveMenu({ LiveCandidate(brandID: id, name: store.brand(id)?.name ?? id) }) {
                            router.navigate(to: .studioNetwork(brandId: id))
                        }
                    }
                }
            }
            .contentMargins(.horizontal, HomeFeedMetrics.gutter, for: .scrollContent)
        }
    }
}

// MARK: - Brand page

/// One studio's or network's page: its logo, its rails, then every matching
/// title in the library with a filter.
struct PhoneStudioNetworkPage: View {
    let brandId: String
    @State private var store = StudiosNetworksStore.shared
    @State private var filter = StudioNetworkLibraryFilter()
    /// All in Your Library, read from the saved library when the page opens
    /// and again whenever the brand's list changes.
    @State private var all: [BrowseItem] = []
    @State private var filtered: [BrowseItem] = []
    /// When the saved library was read. It can be a day old, so a mark made
    /// since is added to its titles.
    @State private var readAt: Date?
    @Environment(AppRouter.self) private var router
    @Environment(\.duoSideStrip) private var duoSideStrip

    private var brand: StudioNetworkBrand? { store.brand(brandId) }
    private var result: StudioNetworkResult { store.results[brandId] ?? StudioNetworkResult() }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HomeFeedMetrics.sectionSpacing) {
                StudioNetworkLogo(brand: brand, url: result.logoURL, fallbackName: brandId)
                    .frame(maxWidth: 220, maxHeight: 70)
                    .frame(maxWidth: .infinity)
                    .onDuo { $0.offset(x: logoScreenCentringOffset) }
                    .padding(.top, 12)
                    .accessibilityElement()
                    .accessibilityLabel(brand?.name ?? brandId)
                    .accessibilityAddTraits(.isHeader)

                ForEach(store.pageRows(for: brandId), id: \.title) { row in
                    rail(title: row.title, items: row.items)
                }

                if !all.isEmpty {
                    VStack(alignment: .leading, spacing: HomeFeedMetrics.headerGap) {
                        libraryHeader(all)
                        CatalogGrid(
                            items: filtered,
                            isLoading: false,
                            hasMore: false,
                            forcesThreeColumnsOnPhone: true,
                            onLoadMore: {}
                        )
                        .padding(.horizontal, VividTheme.padding)
                    }
                }
            }
            .padding(.bottom, HomeFeedMetrics.bottomRunway)
        }
        .vividBackground()
        // The logo is the title, as on Apple TV.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadIfNeeded() }
        .task(id: store.libraryGridKey(for: brandId)) {
            let titles = await store.libraryTitles(for: brandId)
            guard !Task.isCancelled else { return }
            readAt = store.libraryReadAt
            all = titles.map { title in
                var title = title
                title.userState = CardWatchedMarks.shared.state(of: title, readAt: readAt)
                return title
            }
            filtered = filter.apply(to: all)
        }
        .onChange(of: filter) { _, newFilter in
            filtered = newFilter.apply(to: all)
        }
        .onReceive(CardWatchedMarks.shared.made) { mark in
            // For cards built later, further down or once the filter changes.
            if let index = all.firstIndex(where: { $0.contentId == mark.contentId }) {
                all[index].userState = CardWatchedMarks.shared.state(of: all[index], readAt: readAt)
            }
            if let index = filtered.firstIndex(where: { $0.contentId == mark.contentId }) {
                filtered[index].userState = CardWatchedMarks.shared.state(of: filtered[index], readAt: readAt)
            }
        }
    }

    /// In landscape on the iPhone Duo the side status bar strip narrows the
    /// page, so move the logo onto the middle of the whole screen.
    private var logoScreenCentringOffset: CGFloat {
        guard let strip = duoSideStrip, strip.isInnerScreen else { return 0 }
        return strip.edge == .trailing ? strip.width / 2 : -strip.width / 2
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .vividFont(size: 20, weight: .bold)
            .padding(.horizontal, HomeFeedMetrics.gutter)
            .accessibilityAddTraits(.isHeader)
    }

    /// The heading with the filter menu at the end of its row, in the
    /// library's Sort and Filter chip style.
    private func libraryHeader(_ items: [BrowseItem]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("All in Your Library")
                .vividFont(size: 20, weight: .bold)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Menu {
                StudioNetworkFilterMenuContent(filter: $filter, items: items)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .vividFont(size: 13, weight: .semibold)
                    Text(filter.label)
                        .vividFont(.body)
                        .lineLimit(1)
                }
                .foregroundColor(.vividOnSurface)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .vividGlass(in: .capsule)
            }
            .accessibilityLabel(Text("Filter"))
            .accessibilityValue(filter.label)
        }
        .padding(.horizontal, HomeFeedMetrics.gutter)
    }

    private func rail(title: String, items: [BrowseItem]) -> some View {
        VStack(alignment: .leading, spacing: HomeFeedMetrics.headerGap) {
            header(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: HomeFeedMetrics.cardSpacing) {
                    ForEach(items) { item in
                        MediaCard(
                            title: item.title,
                            posterUrl: item.posterUrl ?? "",
                            thumbhash: item.posterThumbhash,
                            year: item.year,
                            userState: CardWatchedMarks.shared.state(of: item, readAt: readAt),
                            action: { router.navigate(to: .itemDetail(browseItem: item)) },
                            contentId: item.contentId,
                            mediaType: item.type,
                            cardWidthOverride: HomeFeedMetrics.posterWidth,
                            liveSource: .series(type: item.type, id: item.contentId)
                        )
                    }
                }
            }
            .contentMargins(.horizontal, HomeFeedMetrics.gutter, for: .scrollContent)
        }
    }
}

// MARK: - Settings editor

/// Chooses and orders the brands on the Home row.
struct PhoneStudiosNetworksSettingsView: View {
    @State private var store = StudiosNetworksStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var statusText: String {
        switch store.status {
        case .needsAccount: String(localized: "Studios & Networks needs TMDb, which isn’t available.")
        case .loading, .idle: String(localized: "Matching your library with TMDb…")
        case .failed: String(localized: "Couldn’t load from TMDb or your server. Check your connection and try again.")
        case .ready where store.needsMorePicks:
            String(localized: "Choose \(store.missingPicks) more to finish, or turn off Show on Home.")
        case .ready: String(localized: "Pinned under the Spotlight on Home. \(store.picks.count) of \(StudiosNetworksStore.maxPicks) chosen.")
        }
    }

    var body: some View {
        let locked = store.status == .ready && store.needsMorePicks
        HomeSettingsContent(header: SettingsPageHeader(title: "Studios & Networks", subtitle: "",
                                                       systemImage: "square.grid.3x1.below.line.grid.1x2")) {
            Text(verbatim: statusText)
                .font(.footnote)
                .foregroundStyle(SettingsStagePalette.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            switch store.status {
            case .ready:
                readyContent
            case .loading, .idle:
                HomeSettingsGroup(footer: StudiosNetworksStore.firstLoadNotice) {
                    VStack(spacing: 12) {
                        ProgressView()
                        if let progress = store.progressText {
                            Text(verbatim: progress).font(.subheadline.weight(.semibold)).monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
            case .failed:
                HomeSettingsGroup {
                    Button { Task { await store.loadIfNeeded(retrying: true) } } label: {
                        Text("Try Again").homeSettingsRow()
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                }
            case .needsAccount:
                EmptyView()
            }
        }
        .settingsHomeStage(rowsAt: .studios)
        .navigationBarBackButtonHidden(locked)
        .environment(\.duoStripBackHidden, locked)
        .interactiveDismissDisabled(locked)
        .onAppear { store.beginEditing() }
        .onDisappear { store.endEditing() }
        .task { await store.loadIfNeeded() }
    }

    @ViewBuilder
    private var readyContent: some View {
        HomeSettingsGroup {
            Toggle("Show on Home", isOn: Binding(get: { store.isEnabled }, set: { store.setEnabled($0) }))
                .homeSettingsRow()
        }
        HomePicksPreview(
            picks: store.picks, columns: StudiosNetworksStore.visibleTiles,
            minimumSlots: StudiosNetworksStore.minimumPicks,
            hint: "Tap a tile to remove it.", arrangingHint: "Drag tiles to reorder. Tap − to remove.",
            name: { store.brand($0)?.name ?? $0 }, remove: store.toggle, move: store.move, place: store.place
        ) { id, width in
            brandTile(store.brand(id)?.name ?? id, compact: true).frame(width: width)
        }

        pickSection(title: "Networks", kind: .network)
        pickSection(title: "Studios", kind: .studio)

        HomeSettingsGroup(footer: HomeSettingsCopy.footer(
            String(localized: "Counts are titles in your library from each network or studio. Brands need at least \(StudiosNetworksStore.minimumCount)."),
            HomeSettingsCopy.synced
        )) {
            Button { store.resetToAutomatic() } label: { Text("Reset to Automatic").homeSettingsRow() }
                .buttonStyle(SettingsPanelRowStyle())
        }
    }

    private func pickSection(title: LocalizedStringKey, kind: StudioNetworkBrand.Kind) -> some View {
        HomeSettingsGroup(heading: PhoneSettingsSectionHeader(title)) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3),
                      spacing: 12) {
                ForEach(StudiosNetworksStore.catalogue.filter { $0.kind == kind }) { brand in
                    pickTile(brand)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
        }
    }

    private func brandTile(_ name: String, compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Text(verbatim: name)
            .font(compact ? .caption2.bold() : .footnote.bold())
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, compact ? 4 : 8)
            .padding(.vertical, compact ? 4 : 6)
            .frame(maxWidth: .infinity, minHeight: compact ? 40 : 52)
            .background(.white.opacity(0.07), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08)))
    }

    private func pickTile(_ brand: StudioNetworkBrand) -> some View {
        let picked = store.picks.contains(brand.id)
        let count = store.count(brand.id)
        let eligible = store.isEligible(brand.id)
        let unavailable = !eligible || (store.picks.count >= StudiosNetworksStore.maxPicks && !picked)
        return Button {
            withAnimation(reduceMotion ? nil : .default) { store.toggle(brand.id) }
        } label: {
            VStack(spacing: 5) {
                brandTile(brand.name, compact: false)
                    .homePickSelection(picked, radius: 12)
                Text(eligible ? "\(count) titles" : count == 0 ? "None in library" : "Only \(count) titles")
                    .font(.caption)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .opacity(unavailable ? 0.4 : 1)
        .accessibilityLabel(picked ? "\(brand.name), \(count) titles, chosen" : "\(brand.name), \(count) titles")
    }
}

extension View {
    func homePickSelection(_ picked: Bool, radius: CGFloat) -> some View {
        overlay(alignment: .topTrailing) {
            if picked {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(SettingsStagePalette.ink, lineWidth: 2)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 20, height: 20)
                    .background(SettingsStagePalette.ink, in: Circle())
                    .offset(x: 3, y: -5)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Both Home pickers keep the drag local until the user drops the tile.
struct HomePicksPreview<Tile: View>: View {
    let picks: [String]
    let columns: Int
    var minimumSlots = 0
    var emptyHint: LocalizedStringKey?
    var hint: LocalizedStringKey?
    let arrangingHint: LocalizedStringKey
    let name: (String) -> String
    let remove: (String) -> Void
    let move: (String, Int) -> Void
    let place: (String, Int) -> Void
    @ViewBuilder let tile: (String, CGFloat) -> Tile

    @State private var isArranging = false
    // Drag state, as in the saved profile cards: a floating copy follows the
    // finger while a draft order previews the drop and saves on release.
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var draftOrder: [String] = []
    @State private var movingID: String?
    @State private var dragStartFrame: CGRect = .zero
    @State private var dragOffset: CGSize = .zero
    @State private var previewWidth: CGFloat = 0
    @GestureState private var reorderGestureActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var previewSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneSettingsSectionHeader("Preview")
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if isArranging {
                        Button("Done") { isArranging = false }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 16)
            SettingsPanel {
                if picks.isEmpty, let emptyHint {
                    Text(emptyHint).font(.subheadline).foregroundStyle(SettingsStagePalette.secondary)
                        .homeSettingsRow()
                } else {
                    preview.padding(12)
                }
            }
            if let footer = isArranging ? arrangingHint : hint {
                Text(footer).font(.footnote).foregroundStyle(SettingsStagePalette.secondary)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 24)
        .onChange(of: picks) { _, picks in
            if picks.isEmpty { isArranging = false }
            if let movingID, !picks.contains(movingID) { resetDrag() }
        }
    }

    private var preview: some View {
        let spacing: CGFloat = 8
        let width = max(0, (previewWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let displayed = movingID == nil ? picks : draftOrder
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: columns),
                         alignment: .leading, spacing: spacing) {
            ForEach(displayed, id: \.self) { id in
                slot(id, width: width)
            }
            ForEach(0..<max(0, minimumSlots - displayed.count), id: \.self) { _ in
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: width, height: 40)
                    .accessibilityLabel("Empty slot")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: picks)
        .coordinateSpace(name: previewSpace)
        .onPreferenceChange(HomePickFrames.self) { tileFrames = $0 }
        .overlay(alignment: .topLeading) {
            if let movingID {
                tile(movingID, dragStartFrame.width)
                    .scaleEffect(reduceMotion ? 1 : 1.08)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    .position(x: dragStartFrame.midX + dragOffset.width,
                              y: dragStartFrame.midY + dragOffset.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: reorderGestureActive) { _, active in
            if !active { resetDrag() }
        }
        .onDisappear { resetDrag() }
    }

    private func slot(_ id: String, width: CGFloat) -> some View {
        tile(id, width)
            .modifier(ProfileArrangeWobble(active: isArranging))
            .opacity(movingID == id ? 0 : 1)
            .overlay(alignment: .topLeading) {
                if isArranging && movingID == nil {
                    Image(systemName: "minus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .gray)
                        .font(.system(size: 18))
                        .offset(x: -4, y: -4)
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: HomePickFrames.self,
                        value: [id: geometry.frame(in: .named(previewSpace))])
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(reorderGesture(for: id).exclusively(before: TapGesture().onEnded {
                if picks.contains(id) { remove(id) }
            }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Remove \(name(id))")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { remove(id) }
            .accessibilityAction(named: "Move earlier") { move(id, -1) }
            .accessibilityAction(named: "Move later") { move(id, 1) }
    }

    /// Hold to start wiggling, then keep dragging to move the tile. Once
    /// wiggling, a shorter hold picks a tile up so it can be dragged again.
    private func reorderGesture(for id: String) -> some Gesture {
        LongPressGesture(minimumDuration: isArranging ? 0.15 : 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(previewSpace)))
            .updating($reorderGestureActive) { value, active, _ in
                if case .second(true, _) = value { active = true }
            }
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if !isArranging { isArranging = true }
                if movingID == nil {
                    dragStartFrame = tileFrames[id] ?? .zero
                    draftOrder = picks
                    movingID = id
                }
                guard movingID == id, let drag else { return }
                dragOffset = drag.translation
                previewReorder(at: drag.location, moving: id)
            }
            .onEnded { value in
                defer { resetDrag() }
                // Letting go away from the tiles cancels, as with saved
                // profile cards.
                guard movingID == id, case .second(true, let drag?) = value,
                      tileFrames.values.contains(where: { $0.insetBy(dx: -6, dy: -6).contains(drag.location) }),
                      let index = draftOrder.firstIndex(of: id),
                      draftOrder != picks else { return }
                place(id, index)
            }
    }

    private func previewReorder(at point: CGPoint, moving id: String) {
        guard let target = draftOrder.first(where: {
            $0 != id && tileFrames[$0]?.contains(point) == true
        }), let from = draftOrder.firstIndex(of: id),
              let to = draftOrder.firstIndex(of: target) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            draftOrder.remove(at: from)
            draftOrder.insert(id, at: to)
        }
    }

    private func resetDrag() {
        movingID = nil
        draftOrder = []
        dragOffset = .zero
        dragStartFrame = .zero
    }

}

private struct HomePickFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
#endif
