#if os(iOS)
import SwiftUI

/// Sizes shared by the rows on iPhone and iPad Home.
enum HomeFeedMetrics {
    static let posterAspect: CGFloat = 3 / 2
    static let posterWidth: CGFloat = 132
    static let stillWidth: CGFloat = 240
    static let bottomRunway: CGFloat = 96
    static let posterRadius: CGFloat = 10
    static let stillRadius: CGFloat = 12
    static let gutter: CGFloat = 16
    static let cardSpacing: CGFloat = 10
    static let sectionSpacing: CGFloat = 30
    static let headerGap: CGFloat = 12
}

/// The short text Home cards show under their artwork.
enum HomeFeedMeta {
    /// "1h 5m", "2h" or "45m"; nil for no runtime.
    static func runtime(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let hours = minutes / 60
        let leftover = minutes % 60
        if hours > 0, leftover > 0 {
            return String(localized: "\(hours)h \(leftover)m")
        }
        if hours > 0 {
            return String(localized: "\(hours)h")
        }
        return String(localized: "\(leftover)m")
    }

    static func remaining(position: Double?, duration: Double?) -> String? {
        guard let resume = ResumePresentation(position: position, duration: duration),
              let time = runtime(minutes: resume.minutesRemaining) else { return nil }
        return String(localized: "\(time) left")
    }

    /// How far through the item is, from 0 to 1, once it has been started.
    static func progress(of item: SectionItem) -> Double? {
        guard let position = item.positionSeconds, let duration = item.durationSeconds,
              duration > 0, position > 0 else { return nil }
        return min(max(position / duration, 0), 1)
    }

    static func secondLine(for item: SectionItem) -> String? {
        EpisodeCardCaption.line(for: item) ?? item.year.map { String($0) }
    }

    static func resumeCaption(for item: SectionItem) -> String? {
        if let remaining = remaining(position: item.positionSeconds, duration: item.durationSeconds) {
            return remaining
        }
        guard let fraction = progress(of: item) else { return nil }
        let percent = Int((fraction * 100).rounded())
        return String(localized: "\(percent)% watched")
    }

    /// Episodes are titled by their series.
    static func title(for item: SectionItem) -> String {
        if item.type.lowercased() == "episode", let series = item.seriesTitle {
            return series
        }
        return item.title
    }

    static func isResumeRow(_ sectionType: String) -> Bool {
        let type = sectionType.lowercased()
        return type == "continue_watching" || type == "in_progress"
    }

    /// Whether a row draws landscape stills rather than posters: Continue
    /// Watching, and Next Up when it holds episodes.
    static func usesStills(_ section: ResolvedSection) -> Bool {
        usesStills(sectionType: section.sectionType, items: section.items)
    }

    static func usesStills(sectionType: String, items: [SectionItem]) -> Bool {
        isResumeRow(sectionType)
            || (sectionType.lowercased().contains("next") && items.contains { $0.type.lowercased() == "episode" })
    }
}

/// A Home row's title.
struct HomeSectionHeader: View {
    let title: String
    var request: HomeRowPageRequest?

    var body: some View {
        if let request {
            HomeRowPageButton(request: request) { heading }
                .padding(.horizontal, HomeFeedMetrics.gutter)
        } else {
            HStack(spacing: 7) {
                heading
                Spacer(minLength: 8)
            }
            .padding(.horizontal, HomeFeedMetrics.gutter)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var heading: some View {
        Text(verbatim: title)
            .vividFont(size: 17, weight: .semibold)
            .tracking(-0.3)
            .foregroundStyle(Color.vividOnSurface)
            .vividLineLimit(1)
    }
}

private struct HomeRowPageButton<Heading: View>: View {
    let request: HomeRowPageRequest
    @ViewBuilder let heading: () -> Heading
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button {
            router.navigate(to: .homeRow(request))
        } label: {
            HStack(spacing: 7) {
                heading()
                Image(systemName: "chevron.right")
                    .vividFont(size: 13, weight: .semibold)
                    .foregroundStyle(Color.vividSecondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, HomeFeedMetrics.headerGap)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.vividFlat)
        .accessibilityLabel(Text(verbatim: request.title))
        .accessibilityHint(Text("Shows all titles in this row", comment: "VoiceOver hint for a Home row heading that opens the full list."))
        .accessibilityAddTraits(.isHeader)
        // Borrow the gaps above and below the heading for the tap target.
        .padding(.vertical, -HomeFeedMetrics.headerGap)
    }
}

extension View {
    /// The title under a Home poster.
    func homePosterTitleStyle() -> some View {
        vividFont(size: 13, weight: .semibold)
            .foregroundStyle(Color.vividTextStrong)
            .vividLineLimit(1, reservesGrownSpace: true)
            .truncationMode(.tail)
    }

    /// The year or episode line under a Home poster's title.
    func homePosterSecondLineStyle() -> some View {
        vividFont(size: 11, weight: .regular)
            .foregroundStyle(Color.vividSecondaryText)
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
#endif
