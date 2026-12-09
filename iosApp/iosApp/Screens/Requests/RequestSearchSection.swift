import SwiftUI

/// Requestable titles (from Silo's own requests or Seerr) matching the Search
/// page's query that aren't in the library yet.
@MainActor
@Observable
final class RequestSearchSectionViewModel {
    private(set) var results: [RequestMediaResult] = []
    /// The query that found `results`, which Search keeps as a recent
    /// search when one of them is opened.
    @ObservationIgnored private(set) var resultsQuery = ""

    @ObservationIgnored private var search: Task<Void, Never>?

    private static let delay: Duration = .milliseconds(300)
    private static let minimumQueryLength = 2
    private static let maximumResults = 12

    init() {}

    /// Clears the shown results and, after a short pause, searches the
    /// account's request service for the query. Only the latest call can
    /// change the results.
    func onQueryChanged(_ query: String, mediaType: RequestMediaType = .all) {
        search?.cancel()
        search = nil
        results = []
        resultsQuery = ""

        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard MediaRequestsSource.isAvailable, trimmed.count >= Self.minimumQueryLength else { return }

        search = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            guard let page = try? await MediaRequestsSource.search(trimmed, mediaType: mediaType) else { return }
            guard !Task.isCancelled, let self else { return }
            self.results = Self.shown(page.results, mediaType: mediaType)
            self.resultsQuery = trimmed
        }
    }

    func apply(_ record: MediaRequest) {
        results = RequestRecordPatch.apply(record, to: results)
    }

    private static func shown(_ results: [RequestMediaResult], mediaType: RequestMediaType) -> [RequestMediaResult] {
        let kept = results.filter { result in
            guard result.availability != .available, result.mediaType != .unknown else { return false }
            return mediaType == .all || result.mediaType == mediaType
        }
        return Array(kept.prefix(maximumResults))
    }
}

/// The "Available to request" section below the library results on Search.
struct RequestSearchSectionView: View {
    let viewModel: RequestSearchSectionViewModel
    /// Called as a result opens its request page.
    var onOpen: () -> Void = {}

    #if os(tvOS)
    /// Kept here so emptying and refilling the results keeps the last measured width.
    @State private var gridWidth: CGFloat = 1600
    #endif

    var body: some View {
        if !viewModel.results.isEmpty {
            content
                .onChange(of: RequestsEventBus.shared.latest) { _, record in
                    guard let record else { return }
                    viewModel.apply(record)
                }
        }
    }

    private var content: some View {
        #if os(tvOS)
        RequestSearchSectionContent(viewModel: viewModel, gridWidth: $gridWidth, onOpen: onOpen)
        #else
        RequestSearchSectionContent(viewModel: viewModel, onOpen: onOpen)
        #endif
    }
}

private struct RequestSearchSectionContent: View {
    let viewModel: RequestSearchSectionViewModel

    #if os(tvOS)
    @Binding var gridWidth: CGFloat
    let onOpen: () -> Void
    private let sectionSpacing: CGFloat = 20
    #else
    let onOpen: () -> Void
    private let sectionSpacing: CGFloat = 10
    #endif

    var body: some View {
        #if os(tvOS)
        stack
            .focusSection()
        #else
        stack
        #endif
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            header
            #if os(tvOS)
            RequestResultGrid(results: viewModel.results, gridWidth: $gridWidth, onOpen: onOpen)
            #else
            RequestResultRail(results: viewModel.results, onOpen: onOpen)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.vividCaption)
                Text("Available to request")
                    .font(.vividHeadline)
            }
            .foregroundStyle(Color.vividOnSurface)
            Text("Not in the library yet · tap to request")
                .font(.vividSmall)
                .foregroundStyle(Color.vividSecondaryText)
        }
    }
}

#if os(tvOS)
/// Columns of result cards that exactly fill the grid's width, as many
/// across as the library results above them.
private struct RequestResultGrid: View {
    let results: [RequestMediaResult]
    @Binding var gridWidth: CGFloat
    let onOpen: () -> Void

    private let columnCount = VividTheme.Skyline.posterGridColumns
    private let columnSpacing: CGFloat = 40

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: columnCount)
    }

    private var cardWidth: CGFloat {
        let gaps = columnSpacing * CGFloat(columnCount - 1)
        return max(1, (gridWidth - gaps) / CGFloat(columnCount))
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 60) {
            ForEach(results) { result in
                RequestResultCard(result: result, width: cardWidth, onOpen: onOpen)
            }
        }
        .padding(.vertical, 24)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            gridWidth = width
        }
    }
}
#endif
