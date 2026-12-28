#if os(tvOS)
import SwiftUI

/// Choosing what to make a channel from, where the guide was: search, the
/// four kinds, and a row of tiles. Its controls are ordinary focus targets
/// that the focus engine moves between.
struct TVLiveAddTray: View {
    let model: TVLiveModel
    var focus: FocusState<TVLivePage.Target?>.Binding

    @State private var store = LiveStore.shared
    @State private var searchRequest = 0

    private var catalogue: LiveCatalogue { model.catalogue }

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            controls
            tray
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand { model.leaveDesk() }
        .onChange(of: described, initial: true) { _, candidate in
            if let candidate { model.focused(candidate) }
        }
    }

    /// The tile the words above are about, as the catalogue has it now: the
    /// one in focus, or the last one while search or a kind has the remote.
    /// What's in a collection can arrive after its tile took focus, and is
    /// only ever looked for on this one.
    private var described: LiveCandidate? {
        let id: String
        if case .tile(let tile)? = focus.wrappedValue {
            id = tile
        } else if case .source(let candidate) = model.subject {
            id = candidate.id
        } else {
            return nil
        }
        return catalogue.candidates.first { $0.id == id }
    }

    // MARK: Search and kinds

    private var controls: some View {
        HStack(spacing: 16) {
            searchField
            if model.query.isEmpty {
                kinds
            } else {
                Button {
                    model.search("")
                } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: "“\(model.query)”")
                        Image(systemName: "xmark").font(.system(size: 22, weight: .bold))
                    }
                    .font(.system(size: 26, weight: .semibold))
                    .padding(.horizontal, 30)
                    .frame(height: 60)
                }
                .buttonStyle(TVLiveGlassStyle(shape: Capsule(), ring: model.ring))
                .focused(focus, equals: .clearSearch)
                .accessibilityLabel(Text("Clear Search"))
            }
            Spacer(minLength: 16)
            Text(verbatim: TVLiveInfoPanel.channelCount(store.channels.count))
                .font(.system(size: 26, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.vividTextTertiary)
                .padding(.trailing, 90)
        }
        .frame(height: 60)
        .focusSection()
        // Coming up from the tiles lands on the kind that's showing, not on
        // whichever control is nearest.
        .defaultFocus(focus, model.query.isEmpty ? .kind(model.kind) : .clearSearch, priority: .userInitiated)
    }

    /// A press on the round search control brings up the system keyboard.
    private var searchField: some View {
        Button { searchRequest &+= 1 } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 25, weight: .semibold))
                .frame(width: 60, height: 60)
        }
        .buttonStyle(TVLiveGlassStyle(shape: Circle(), ring: model.ring))
        .focused(focus, equals: .search)
        .accessibilityLabel(Text("Search"))
        .background {
            TVLiveTextEntry(request: searchRequest, text: model.query, prompt: String(localized: "Search")) { text in
                model.search(text)
            }
            .frame(width: 0, height: 0)
        }
    }

    private var kinds: some View {
        HStack(spacing: 0) {
            ForEach(LiveSource.Kind.allCases) { kind in
                Button { model.choose(kind: kind) } label: {
                    Text(verbatim: Self.name(of: kind))
                }
                .buttonStyle(SegmentStyle(isCurrent: kind == model.kind, ring: model.ring))
                .focused(focus, equals: .kind(kind))
            }
        }
        .padding(5)
        .background {
            Capsule().fill(Color(red: 28 / 255, green: 28 / 255, blue: 31 / 255).opacity(0.7))
            Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
    }

    static func name(of kind: LiveSource.Kind) -> String {
        switch kind {
        case .collection: String(localized: "Collections")
        case .series: String(localized: "TV Series", comment: "One of the kinds of thing a Live channel can be made from")
        case .studio: String(localized: "Studios & Networks")
        case .person: String(localized: "People")
        }
    }

    private struct SegmentStyle: ButtonStyle {
        let isCurrent: Bool
        let ring: Color

        func makeBody(configuration: Configuration) -> some View {
            Segment(label: configuration.label, isCurrent: isCurrent, ring: ring)
        }

        private struct Segment<Content: View>: View {
            let label: Content
            let isCurrent: Bool
            let ring: Color
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(isFocused || isCurrent ? Color.white : Color.vividSecondaryText)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .frame(height: 50)
                    .background {
                        Capsule().fill(Color.white.opacity(isCurrent ? 0.17 : 0))
                        Capsule().strokeBorder(ring, lineWidth: 3.5).opacity(isFocused ? 1 : 0)
                    }
                    .animation(.easeOut(duration: VividTheme.normalDuration), value: isFocused)
            }
        }
    }

    // MARK: Tiles

    @ViewBuilder
    private var tray: some View {
        let candidates = catalogue.candidates
        if candidates.isEmpty {
            switch catalogue.status {
            case .loading:
                HStack(spacing: 34) {
                    ForEach(0..<7, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .frame(width: 176, height: 264)
                    }
                }
                .accessibilityLabel(Text("Loading…"))
            case .failed:
                HStack(spacing: 24) {
                    Text("Couldn’t load these. Check your connection and try again.")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.vividTextBody)
                    Button { catalogue.retry() } label: {
                        Text("Try Again")
                            .font(.system(size: 26, weight: .semibold))
                            .padding(.horizontal, 30)
                            .frame(height: 60)
                    }
                    .buttonStyle(TVLiveGlassStyle(shape: Capsule(), ring: model.ring))
                    .focused(focus, equals: .retry)
                }
                .padding(.top, 40)
            case .ready:
                Text("Nothing found", comment: "Shown when a search for something to make a Live channel from matches nothing")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color.vividTextTertiary)
                    .padding(.top, 40)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 34) {
                        ForEach(candidates) { candidate in
                            tile(candidate)
                                .id(candidate.id)
                                .onAppear { catalogue.reached(candidate) }
                                .task { await catalogue.loadContents(for: candidate) }
                        }
                    }
                    .padding(.trailing, 90)
                    // Room for the focused tile to grow.
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .padding(.vertical, -12)
                .focusSection()
                .onAppear {
                    if let start = model.pickerStart { proxy.scrollTo(start, anchor: .center) }
                }
            }
        }
    }

    private func tile(_ candidate: LiveCandidate) -> some View {
        let kind = candidate.source.kind
        let isInLive = store.contains(candidate.source)
        return Button { model.pick(candidate) } label: {
            TileLabel(candidate: candidate, isInLive: isInLive, isLoading: model.loadingCandidateID == candidate.id, ring: model.ring)
        }
        .buttonStyle(TVLiveGuideFlatStyle())
        .focused(focus, equals: .tile(candidate.id))
        // A collection's posters fan out to its right.
        .padding(.trailing, kind == .collection ? 20 : 0)
        .accessibilityLabel(Text(verbatim: candidate.name))
        .accessibilityValue(isInLive ? Text("In Live", comment: "Marks something that is already a Live channel") : Text(verbatim: ""))
    }

    private struct TileLabel: View {
        let candidate: LiveCandidate
        let isInLive: Bool
        let isLoading: Bool
        let ring: Color
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var kind: LiveSource.Kind { candidate.source.kind }
        private var width: CGFloat { kind == .studio ? 300 : 176 }

        var body: some View {
            VStack(alignment: kind == .person ? .center : .leading, spacing: 0) {
                LiveSourceTile(candidate: candidate)
                    .frame(width: width)
                    .opacity(isInLive ? 0.4 : 1)
                    .overlay { focusRing.opacity(isFocused ? 1 : 0) }
                    .overlay {
                        if isLoading { ProgressView() }
                    }
                    .scaleEffect(isFocused && !reduceMotion ? 1.05 : 1)
                // A studio's tile carries its own name.
                if kind != .studio {
                    Text(verbatim: candidate.name)
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(isFocused ? Color.white : Color.vividTextBody)
                        .lineLimit(kind == .person ? 2 : 1)
                        .multilineTextAlignment(kind == .person ? .center : .leading)
                        .frame(minHeight: 32, alignment: .top)
                        .padding(.top, 18)
                }
                if isInLive {
                    Text("In Live", comment: "Marks something that is already a Live channel")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.vividTextTertiary)
                        .frame(height: 28)
                        .padding(.top, kind == .studio ? 16 : 0)
                }
            }
            .frame(width: width, alignment: kind == .person ? .center : .leading)
            .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3), value: isFocused)
        }

        @ViewBuilder
        private var focusRing: some View {
            if kind == .person {
                Circle().strokeBorder(ring, lineWidth: 4)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ring, lineWidth: 4)
            }
        }
    }
}

/// The label alone, with no pressed look.
struct TVLiveGuideFlatStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// Live's dark glass behind a round or capsule control, with the focus ring
/// in the page's colour.
struct TVLiveGlass<S: InsettableShape>: View {
    let shape: S
    let ring: Color
    let isFocused: Bool

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color(red: 28 / 255, green: 28 / 255, blue: 31 / 255).opacity(0.58))
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            shape.strokeBorder(ring, lineWidth: 3.5).opacity(isFocused ? 1 : 0)
        }
    }
}

struct TVLiveGlassStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    let ring: Color

    func makeBody(configuration: Configuration) -> some View {
        Body(label: configuration.label, shape: shape, ring: ring)
    }

    private struct Body<Content: View>: View {
        let label: Content
        let shape: S
        let ring: Color
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            label
                .foregroundStyle(Color.vividTextPrimary)
                .background { TVLiveGlass(shape: shape, ring: ring, isFocused: isFocused) }
                .scaleEffect(isFocused && !reduceMotion ? 1.06 : 1)
                .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.28), value: isFocused)
        }
    }
}
#endif
