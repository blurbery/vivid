#if os(iOS)
import SwiftUI

/// What the picker is showing, kept while a set-up covers it so closing the
/// set-up comes back to the same place.
@MainActor
@Observable
final class LiveAddSearch {
    var kind: LiveSource.Kind = .collection
    var query = ""
    let catalogue = LiveCatalogue()

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Choosing what to make a channel from: collections as stacked posters,
/// TV series, studios and networks, and people, with a search across all
/// four.
struct LiveAddSheet: View {
    @Bindable var search: LiveAddSearch
    /// The candidate whose titles are loading for its set-up.
    let loading: String?
    let failed: String?
    @Binding var isTyping: Bool
    let onPick: (LiveCandidate) -> Void
    let onClose: () -> Void

    @Environment(\.liveSheetIsWide) private var isWide
    @State private var store = LiveStore.shared
    @FocusState private var searchHasFocus: Bool

    var body: some View {
        VStack(spacing: 0) {
            LiveSheetHeader(
                title: String(localized: "Add Channel"),
                subtitle: String(localized: "\(store.channels.count) of \(LiveStore.maxChannels)"),
                onClose: onClose)
            searchField
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            kinds
            ScrollView {
                results
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollIndicators(.hidden)
        }
        .onChange(of: searchHasFocus) { _, focused in isTyping = focused }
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
    }

    // MARK: Search and kinds

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .accessibilityHidden(true)
            TextField("Search your library", text: $search.query)
                .vividFont(size: 16)
                .foregroundStyle(Color.white)
                .tint(Color.white)
                .focused($searchHasFocus)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !search.query.isEmpty {
                Button {
                    search.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .frame(width: 28, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .foregroundStyle(Color.vividSecondaryText)
        .padding(.leading, 14)
        .padding(.trailing, search.query.isEmpty ? 14 : 6)
        .frame(minHeight: 40)
        .background(Color.white.opacity(0.08), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { searchHasFocus = true }
    }

    private var kinds: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(LiveSource.Kind.allCases) { kind in
                        let isCurrent = search.trimmed.isEmpty && kind == search.kind
                        Button {
                            search.query = ""
                            search.kind = kind
                            withAnimation { proxy.scrollTo(kind, anchor: .center) }
                        } label: {
                            Text(kind.plural)
                                .vividFont(size: 14, weight: .semibold)
                                .foregroundStyle(isCurrent ? Color.white : Color.vividSecondaryText)
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 34)
                                .background(Color.white.opacity(isCurrent ? 0.18 : 0), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .id(kind)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.07), in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        let catalogue = search.catalogue
        if catalogue.status == .failed, catalogue.candidates.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your library couldn’t be loaded.")
                    .vividFont(size: 15)
                    .foregroundStyle(Color.vividSecondaryText)
                Button("Try Again") { catalogue.retry() }
                    .buttonStyle(LiveSheetMainButtonStyle(isBright: false))
                    .frame(maxWidth: 220)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if catalogue.status == .loading, catalogue.candidates.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(0..<(columns.count * 2), id: \.self) { _ in
                    LiveSourcePlaceholder(kind: search.kind)
                }
            }
            .accessibilityHidden(true)
        } else if catalogue.candidates.isEmpty {
            Text("Nothing found")
                .vividFont(size: 15)
                .foregroundStyle(Color.vividSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if store.isFull {
                    Text("Live is full. Remove a channel to add another.")
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividTextTertiary)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(catalogue.candidates) { candidate in
                        LiveAddCard(candidate: candidate, isInLive: store.contains(candidate.source),
                                    isLoading: loading == candidate.id, hasFailed: failed == candidate.id,
                                    isOffered: !store.isFull || store.contains(candidate.source)) {
                            onPick(candidate)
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
                    Text(candidate.name)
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
        .buttonStyle(LiveAddCardStyle())
        .disabled(!isOffered || isLoading)
        .accessibilityLabel(Text(verbatim: candidate.name))
        .accessibilityValue(note.map { Text($0) } ?? Text(verbatim: ""))
    }

    private var note: LocalizedStringKey? {
        if hasFailed { return "Couldn’t Load" }
        return isInLive ? "In Live" : nil
    }
}

private struct LiveAddCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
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
