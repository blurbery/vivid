#if os(iOS)
import SwiftUI

/// What the picker is showing, and the pick whose titles are loading.
@MainActor
@Observable
final class LiveAddSearch {
    var kind: LiveSource.Kind = .collection {
        didSet { if kind != oldValue { dropPick() } }
    }
    var query = "" {
        didSet { if query.trimmingCharacters(in: .whitespacesAndNewlines) != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { dropPick() } }
    }
    let catalogue: LiveCatalogue

    #if DEBUG
    /// Tests bring lists of their own.
    static var catalogueForTesting: LiveCatalogue?
    #endif

    init() {
        #if DEBUG
        catalogue = Self.catalogueForTesting ?? LiveCatalogue()
        #else
        catalogue = LiveCatalogue()
        #endif
    }

    /// The channel being set up, which the set-up page shows.
    private(set) var draft: LiveDraft?
    var showsSetup = false
    /// The candidate whose titles are loading for its set-up.
    private(set) var loading: String?
    private(set) var failed: String?
    @ObservationIgnored private var load: Task<Void, Never>?

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Loads the titles a set-up needs, then pushes it. Something already in
    /// Live opens as an edit.
    func pick(_ candidate: LiveCandidate, in store: LiveStore) {
        let editing = store.channel(for: candidate.source)
        guard editing != nil || !store.isFull else { return }
        load?.cancel()
        loading = candidate.id
        failed = nil
        load = Task {
            let loaded: LiveDraft?
            if let editing {
                loaded = try? await store.draft(editing: editing)
            } else {
                loaded = try? await store.draft(for: candidate)
            }
            guard !Task.isCancelled else { return }
            loading = nil
            if let loaded {
                draft = loaded
                showsSetup = true
            } else {
                failed = candidate.id
            }
        }
    }

    /// Forgets a pick that's still loading, so its set-up never opens over
    /// something else the viewer has gone on to.
    func dropPick() {
        load?.cancel()
        load = nil
        loading = nil
    }

    /// The set-up has gone, back to the picker or with the sheet.
    func dropSetup(in store: LiveStore) {
        if let draft { store.discard(draft) }
    }
}

/// Add Channel: choosing what to make a channel from, then its set-up pushed
/// on the same sheet. Collections are stacked posters; TV series, studios
/// and networks, and people follow, with a search across all four.
struct LiveAddSheet: View {
    let isWide: Bool
    let flight: LiveLineUpFlight
    let onLanded: (LiveChannel) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var store = LiveStore.shared
    @State private var search = LiveAddSearch()
    @FocusState private var searchHasFocus: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                kinds
                    .padding(.top, 12)
                ScrollView {
                    results
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .navigationTitle("Add Channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                VividSheetCloseItem { dismiss() }
                ToolbarItem(placement: .principal) { title }
            }
            .navigationDestination(isPresented: $search.showsSetup) {
                if let draft = search.draft {
                    LiveSetupPage(draft: draft, isWide: isWide, flight: flight, onLanded: onLanded)
                }
            }
        }
        .vividGlassSheet()
        .task(id: search.kind) { search.catalogue.show(search.kind, query: search.trimmed) }
        .task(id: search.trimmed) {
            // Typing asks once it pauses, not for every letter.
            guard !search.trimmed.isEmpty else {
                search.catalogue.show(search.kind)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            search.catalogue.show(search.kind, query: search.trimmed)
        }
        .onChange(of: search.showsSetup) { _, shows in
            if shows { searchHasFocus = false } else { search.dropSetup(in: store) }
        }
        .onDisappear {
            search.dropPick()
            search.dropSetup(in: store)
            search.catalogue.closed()
        }
    }

    /// The title with how many of the ten places are taken under it.
    private var title: some View {
        VStack(spacing: 0) {
            Text("Add Channel")
                .font(.headline)
            Text("\(store.channels.count) of \(LiveStore.maxChannels)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Color.vividSecondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Search and kinds

    /// Search's own field.
    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search your library", text: $search.query)
                .focused($searchHasFocus)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !search.query.isEmpty {
                Button {
                    search.query = ""
                    searchHasFocus = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.1), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { searchHasFocus = true }
    }

    /// Search's type tabs, with the four kinds. They're as wide as their
    /// names and scroll when a phone can't fit them all.
    private var kinds: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(LiveSource.Kind.allCases) { kind in
                        let isSelected = search.trimmed.isEmpty && kind == search.kind
                        Button {
                            searchHasFocus = false
                            search.query = ""
                            search.kind = kind
                            withAnimation { proxy.scrollTo(kind, anchor: .center) }
                        } label: {
                            Text(kind.plural)
                                .vividFont(size: 14, weight: .semibold)
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .foregroundStyle(isSelected ? Color.black : Color.white)
                                .background(Capsule().fill(isSelected ? Color.white : Color.clear))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(kind)
                    }
                }
                .padding(5)
                .contentShape(Capsule())
                .vividGlass(in: Capsule())
                .overlay(
                    // The platter glass has no rim.
                    Capsule()
                        .strokeBorder(Color.white.opacity(PhoneDuo.usesPlatterGlass ? 0 : 0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            // Kept out of the iPhone Duo's side strip, where the sheet's
            // close button stands.
            .clipped()
        }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        let catalogue = search.catalogue
        if catalogue.status == .failed, catalogue.candidates.isEmpty {
            ContentUnavailableView {
                Label("Your library couldn’t be loaded.", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Try Again") { catalogue.retry() }
            }
        } else if catalogue.status == .loading, catalogue.candidates.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(0..<(columns.count * 2), id: \.self) { _ in
                    LiveSourcePlaceholder(kind: search.kind)
                }
            }
            .accessibilityHidden(true)
        } else if catalogue.candidates.isEmpty {
            Text("Nothing found")
                .foregroundStyle(Color.vividSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if store.isFull {
                    Text("Live is full. Remove a channel to add another.")
                        .font(.footnote)
                        .foregroundStyle(Color.vividSecondaryText)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(catalogue.candidates) { candidate in
                        LiveAddCard(candidate: candidate, isInLive: store.contains(candidate.source),
                                    isLoading: search.loading == candidate.id, hasFailed: search.failed == candidate.id,
                                    isOffered: !store.isFull || store.contains(candidate.source)) {
                            search.pick(candidate, in: store)
                        }
                        .onAppear { catalogue.reached(candidate) }
                        .task { await catalogue.loadPosters(for: candidate) }
                    }
                }
            }
        }
    }

    /// Three across on iPhone and five on the wide guide. Studios and
    /// networks are wider, so they take two and three.
    private var columns: [GridItem] {
        let studios = search.trimmed.isEmpty && search.kind == .studio
        let count = isWide ? (studios ? 3 : 5) : (studios ? 2 : 3)
        return Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: count)
    }
}

extension LiveSource.Kind {
    /// The picker's name for this kind of source.
    var plural: LocalizedStringKey {
        switch self {
        case .collection: "Collections"
        case .series: "TV Series"
        case .studio: "Studios & Networks"
        case .person: "People"
        }
    }
}

/// One thing to make a channel from, with its name under it.
private struct LiveAddCard: View {
    let candidate: LiveCandidate
    let isInLive: Bool
    let isLoading: Bool
    let hasFailed: Bool
    let isOffered: Bool
    let action: () -> Void

    private var kind: LiveSource.Kind { candidate.source.kind }

    var body: some View {
        Button(action: action) {
            VStack(alignment: kind == .person ? .center : .leading, spacing: 0) {
                LiveSourceTile(candidate: candidate)
                    // Dimmed as one picture, so a deck's lower posters don't
                    // show through the one on top.
                    .compositingGroup()
                    .opacity(isInLive || !isOffered ? 0.4 : 1)
                    .overlay {
                        if isLoading { ProgressView().tint(.white) }
                    }
                // A studio's tile is its name already.
                if kind != .studio {
                    Text(verbatim: candidate.name)
                        .vividFont(size: 14, weight: .semibold)
                        .foregroundStyle(Color.vividTextPrimary)
                        .multilineTextAlignment(kind == .person ? .center : .leading)
                        .lineLimit(2)
                        .padding(.top, 8)
                }
                if let note {
                    Text(note)
                        .vividFont(size: 12)
                        .foregroundStyle(Color.vividTextTertiary)
                        .padding(.top, kind == .studio ? 8 : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: kind == .person ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOffered || isLoading)
        .accessibilityLabel(Text(verbatim: candidate.name))
        .accessibilityValue(note.map { Text($0) } ?? Text(verbatim: ""))
    }

    private var note: LocalizedStringKey? {
        if hasFailed { return "Couldn’t Load" }
        return isInLive ? "In Live" : nil
    }
}

/// A tile's shape while the library loads.
private struct LiveSourcePlaceholder: View {
    let kind: LiveSource.Kind

    var body: some View {
        let fill = Color.white.opacity(0.06)
        switch kind {
        case .collection:
            // The front poster of a deck, at the width a deck draws it.
            Color.clear
                .aspectRatio(2 / (3 * 0.88), contentMode: .fit)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: LiveSourceTile.cornerRadius, style: .continuous)
                            .fill(fill)
                            .frame(width: proxy.size.width * 0.88)
                    }
                }
        case .series:
            RoundedRectangle(cornerRadius: LiveSourceTile.cornerRadius, style: .continuous)
                .fill(fill)
                .aspectRatio(2 / 3, contentMode: .fit)
        case .studio:
            RoundedRectangle(cornerRadius: LiveSourceTile.cornerRadius, style: .continuous)
                .fill(fill)
                .aspectRatio(16 / 9, contentMode: .fit)
        case .person:
            Circle().fill(fill).aspectRatio(1, contentMode: .fit)
        }
    }
}
#endif
