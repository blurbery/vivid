#if os(iOS)
import SwiftUI
import UIKit
import WidgetKit

// The Continue Watching and Upcoming widgets for the Home Screen and the Lock
// Screen. The app saves what they show (`HomeWidgetSnapshot`) in the App
// Group; this extension reads it and checks the privacy rules again
// (`HomeWidgetTimeline`), so it needs no network access or credentials. The
// one file it writes is `selection.json`, the card each Home Screen widget
// was paged to (`HomeWidgetPageIntent`).

/// One moment of a widget's timeline, with the artwork files it draws.
struct HomeWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let content: HomeWidgetTimeline.Content
    let artwork: [String: URL]
    /// The card the Home Screen widget was last paged to.
    let selection: HomeWidgetStore.Selection?

    static func preview(_ kind: HomeWidgetKind) -> HomeWidgetEntry {
        HomeWidgetEntry(date: Date(), content: .hidden(.noSnapshot), artwork: [:], selection: nil)
    }
}

/// Builds each widget's timeline from the snapshot and the App Group
/// defaults. Reads only; every value is read again on each call.
struct HomeWidgetProvider: TimelineProvider {
    let kind: HomeWidgetKind

    func placeholder(in context: Context) -> HomeWidgetEntry {
        HomeWidgetEntry.preview(kind)
    }

    func getSnapshot(in context: Context, completion: @escaping (HomeWidgetEntry) -> Void) {
        let plan = currentPlan(now: Date())
        completion(plan.entries.first ?? HomeWidgetEntry.preview(kind))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeWidgetEntry>) -> Void) {
        let plan = currentPlan(now: Date())
        completion(Timeline(entries: plan.entries, policy: .after(plan.refreshAt)))
    }

    private func currentPlan(now: Date) -> (entries: [HomeWidgetEntry], refreshAt: Date) {
        let store = HomeWidgetStore.shared
        let snapshot = store.load()
        let viewer = TopShelfAccess.Snapshot.fromSharedDefaults(.shared)
        let plan = HomeWidgetTimeline.plan(kind: kind, snapshot: snapshot, viewer: viewer, now: now)
        var artwork: [String: URL] = [:]
        for name in snapshot?.artworkFiles ?? [] {
            if let url = store.artworkURL(named: name) { artwork[name] = url }
        }
        let selection = store.selection(for: kind)
        let entries = plan.entries.map { entry in
            HomeWidgetEntry(date: entry.date, content: entry.content, artwork: entry.content.isHidden ? [:] : artwork,
                            selection: entry.content.isHidden ? nil : selection)
        }
        return (entries, plan.refreshAt)
    }
}

extension HomeWidgetTimeline.Content {
    var isHidden: Bool {
        if case .hidden = self { return true }
        return false
    }
}

// MARK: - Widgets

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HomeWidgetKind.continueWatching.rawValue,
                            provider: HomeWidgetProvider(kind: .continueWatching)) { entry in
            HomeWidgetView(kind: .continueWatching, entry: entry)
        }
        .configurationDisplayName(Text("Continue Watching"))
        .description(Text("Pick up where you left off in Vivid."))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular])
        .contentMarginsDisabled()
    }
}

struct UpcomingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HomeWidgetKind.upcoming.rawValue,
                            provider: HomeWidgetProvider(kind: .upcoming)) { entry in
            HomeWidgetView(kind: .upcoming, entry: entry)
        }
        .configurationDisplayName(Text("Upcoming"))
        .description(Text("New episodes of the series you watch, from Vivid's Calendar."))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}

// MARK: - Views

/// Vivid's colours, as `VividColours.swift` defines them in the app.
private enum WidgetPalette {
    static let background = Color(.sRGB, red: 0, green: 0, blue: 0)
    static let surface = Color(.sRGB, red: 21 / 255, green: 23 / 255, blue: 28 / 255)
    static let textPrimary = Color(.sRGB, red: 237 / 255, green: 237 / 255, blue: 237 / 255)
    static let textSecondary = Color(.sRGB, red: 237 / 255, green: 237 / 255, blue: 237 / 255, opacity: 153 / 255)
    static let textTertiary = Color(.sRGB, red: 237 / 255, green: 237 / 255, blue: 237 / 255, opacity: 0.5)
}

/// One card's text and link, the same for both widgets.
private struct CardModel: Identifiable {
    let id: String
    let name: String
    let detail: String?
    let progress: Double?
    let artwork: URL?
    let link: URL?
}

private struct HomeWidgetView: View {
    let kind: HomeWidgetKind
    let entry: HomeWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if isAccessory { Color.clear } else { WidgetPalette.background }
            }
    }

    private var isAccessory: Bool {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: true
        default: false
        }
    }

    private var cards: [CardModel] {
        switch entry.content {
        case .titles(let titles):
            titles.map { title in
                CardModel(id: title.id, name: title.name, detail: CardText.detail(for: title),
                          progress: title.progress.map { $0.isFinite ? min(max($0, 0), 1) : 0 }, artwork: title.artwork.flatMap { entry.artwork[$0] },
                          link: HomeWidgetLink.url(for: title))
            }
        case .airings(let airings):
            airings.map { airing in
                CardModel(id: airing.id, name: airing.seriesName, detail: CardText.detail(for: airing, now: entry.date),
                          progress: nil, artwork: airing.artwork.flatMap { entry.artwork[$0] },
                          link: HomeWidgetLink.url(for: airing))
            }
        case .hidden:
            []
        }
    }

    private var heading: Text {
        switch kind {
        case .continueWatching: Text("Continue Watching")
        case .upcoming: Text("Upcoming")
        }
    }

    @ViewBuilder
    private var content: some View {
        let cards = cards
        switch family {
        case .accessoryInline:
            inline(cards.first)
        case .accessoryCircular:
            circular(cards.first)
        case .accessoryRectangular:
            rectangular(cards.first)
        default:
            let ids = cards.map(\.id)
            if let page = HomeWidgetTimeline.page(of: ids, selected: entry.selection?.cardID(in: ids)) {
                pager(cards[page.index], page: page, firstID: ids[0])
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            } else {
                placeholder
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
    }

    // MARK: Home Screen

    /// One card filling the widget. With more than one card, tapping the
    /// left or right third pages to the previous or next card, wrapping
    /// around, and the middle opens the card shown.
    private func pager(_ card: CardModel, page: HomeWidgetTimeline.Page, firstID: String) -> some View {
        let isSmall = family == .systemSmall
        let pages = page.count > 1
        return ZStack {
            // The card changes in one step, here and in the caption below.
            // Left to itself, iOS fades the artwork and blurs the old title
            // into the new one, and a second tap during that leaves the
            // widget on the earlier card with its title half blurred.
            CardBackdrop(url: card.artwork)
                .id(card.id)
                .transition(.identity)
            VStack(alignment: .leading, spacing: 0) {
                heading
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.6), radius: 2, x: 0, y: 1)
                Spacer(minLength: 4)
                // With tap zones, the middle one reads the card to VoiceOver.
                Group {
                    CardCaption(card: card, nameLines: isSmall ? 2 : 1, isLarge: !isSmall)
                        .accessibilityHidden(pages)
                    if let progress = card.progress {
                        ResumeBar(value: progress)
                            .padding(.top, 6)
                    }
                    if pages {
                        PageDots(index: page.index, count: page.count)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 7)
                    }
                }
                .id(card.id)
                .transition(.identity)
                // The progress and the number of cards are hidden with the
                // title while the device is locked.
                .privacySensitive()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // Clear of the chevrons at the widget's edges.
            .padding(.horizontal, isSmall ? 14 : 18)
            .padding(.top, isSmall ? 12 : 14)
            .padding(.bottom, pages ? 10 : (isSmall ? 12 : 14))
            if let previousID = page.previousID, let nextID = page.nextID {
                tapZones(card: card, previousID: previousID, nextID: nextID, firstID: firstID)
            }
        }
        // The whole widget with one card, and any tap the zones don't take.
        .widgetURL(card.link ?? HomeWidgetLink.app)
    }

    /// Three equal zones side by side: previous, open, next.
    private func tapZones(card: CardModel, previousID: String, nextID: String, firstID: String) -> some View {
        HStack(spacing: 0) {
            Button(intent: HomeWidgetPageIntent(kind: kind, cardID: previousID, firstID: firstID)) {
                PageZone(symbol: "chevron.compact.left", alignment: .leading, lift: chevronLift)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Previous", comment: "A widget's left side, read by VoiceOver: shows the previous card"))
            Link(destination: card.link ?? HomeWidgetLink.app) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .privacySensitive()
            .accessibilityLabel(Text(verbatim: card.name))
            .accessibilityValue(Text(verbatim: card.detail ?? ""))
            Button(intent: HomeWidgetPageIntent(kind: kind, cardID: nextID, firstID: firstID)) {
                PageZone(symbol: "chevron.compact.right", alignment: .trailing, lift: chevronLift)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Next", comment: "A widget's right side, read by VoiceOver: shows the next card"))
        }
    }

    /// How far the chevrons sit above the middle. The small widget's
    /// two-line title starts at mid-height, so they move up out of its way.
    private var chevronLift: CGFloat { family == .systemSmall ? 18 : 0 }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Image(systemName: kind == .continueWatching ? "play.rectangle" : "calendar")
                .font(.title2)
                .foregroundStyle(WidgetPalette.textTertiary)
            placeholderText
                .font(.footnote)
                .foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(3)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, family == .systemSmall ? 14 : 18)
        .padding(.vertical, family == .systemSmall ? 12 : 14)
        .widgetURL(HomeWidgetLink.app)
    }

    /// Says nothing about why the rows are hidden, so a locked profile looks
    /// the same as no profile.
    private var placeholderText: Text {
        switch entry.content {
        case .hidden: Text("Open Vivid to see your shows here.")
        default:
            switch kind {
            case .continueWatching: Text("Nothing to continue right now.")
            case .upcoming: Text("No new episodes coming up.")
            }
        }
    }

    // MARK: Lock Screen

    @ViewBuilder
    private func inline(_ card: CardModel?) -> some View {
        if let card {
            // Both parts are already a server name and a localised detail.
            Text(verbatim: card.detail.map { "\(card.name) · \($0)" } ?? card.name)
                .privacySensitive()
                .widgetURL(card.link ?? HomeWidgetLink.app)
        } else {
            Text("Vivid")
                .widgetURL(HomeWidgetLink.app)
        }
    }

    @ViewBuilder
    private func circular(_ card: CardModel?) -> some View {
        if let card {
            Gauge(value: card.progress ?? 0) {
                Image(systemName: "play.fill")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
            .privacySensitive()
            .widgetURL(card.link ?? HomeWidgetLink.app)
            .accessibilityLabel(Text(verbatim: card.name))
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "play.rectangle")
                    .font(.title3)
            }
            .widgetURL(HomeWidgetLink.app)
            .accessibilityLabel(Text("Vivid"))
        }
    }

    @ViewBuilder
    private func rectangular(_ card: CardModel?) -> some View {
        if let card {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: card.name)
                    .font(.headline)
                    .widgetAccentable()
                    .lineLimit(1)
                if let detail = card.detail {
                    Text(verbatim: detail)
                        .font(.caption)
                        .lineLimit(1)
                }
                if let progress = card.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .privacySensitive()
            .widgetURL(card.link ?? HomeWidgetLink.app)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                heading
                    .font(.headline)
                    .widgetAccentable()
                Text("Open Vivid")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(HomeWidgetLink.app)
        }
    }
}

/// A card's artwork filling the widget, darkened towards the bottom so the
/// caption stays readable.
private struct CardBackdrop: View {
    let url: URL?

    var body: some View {
        WidgetPalette.surface
            .overlay {
                if let url, let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.5), location: 0),
                        .init(color: .black.opacity(0.08), location: 0.3),
                        .init(color: .black.opacity(0.08), location: 0.42),
                        .init(color: .black.opacity(0.6), location: 0.72),
                        .init(color: .black.opacity(0.9), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipped()
            .privacySensitive()
            .accessibilityHidden(true)
    }
}

/// One side of a paging widget: a tap target the full height of the widget,
/// with a faint chevron at its outer edge.
private struct PageZone: View {
    let symbol: String
    let alignment: Alignment
    let lift: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.6))
            .shadow(color: .black.opacity(0.6), radius: 2, x: 0, y: 1)
            .padding(.horizontal, 4)
            .padding(.bottom, lift * 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .contentShape(Rectangle())
    }
}

/// Which card of how many, as small dots.
private struct PageDots: View {
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { dot in
                Circle()
                    .fill(Color.white.opacity(dot == index ? 1 : 0.4))
                    .frame(width: 5, height: 5)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 1.5, x: 0, y: 1)
        .accessibilityElement()
        .accessibilityLabel(Text("\(index + 1) of \(count)", comment: "A paging widget: which card is shown, of how many"))
    }
}

/// Home's resume bar: white over a 35% white track, in a capsule.
private struct ResumeBar: View {
    let value: Double

    var body: some View {
        let share = value.isFinite ? min(max(value, 0), 1) : 0
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.35))
                Rectangle().fill(Color.white).frame(width: proxy.size.width * share)
            }
            .clipShape(Capsule())
        }
        .frame(height: 3)
        .shadow(color: .black.opacity(0.7), radius: 2, x: 0, y: 1)
    }
}

private struct CardCaption: View {
    let card: CardModel
    let nameLines: Int
    var isLarge = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: card.name)
                .contentTransition(.identity)
                .font((isLarge ? Font.subheadline : Font.caption).weight(.semibold))
                .foregroundStyle(WidgetPalette.textPrimary)
                .lineLimit(nameLines)
                .minimumScaleFactor(0.85)
            if let detail = card.detail {
                Text(verbatim: detail)
                    .contentTransition(.identity)
                    .font(isLarge ? .caption : .caption2)
                    .foregroundStyle(WidgetPalette.textSecondary)
                    // The small widget wraps a long air time rather than
                    // cutting off the episode after it.
                    .lineLimit(isLarge ? 1 : 2)
                    .minimumScaleFactor(0.8)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
        .privacySensitive()
    }
}

/// The second line under a card's name.
enum CardText {
    /// "S2 E4" for an episode, the year for anything else.
    static func detail(for title: HomeWidgetSnapshot.Title) -> String? {
        if let code = episodeCode(season: title.season, episode: title.episode) { return code }
        return title.year.map { String($0) }
    }

    /// When it airs, then its episode: "Tomorrow · S2 E4".
    static func detail(for airing: HomeWidgetSnapshot.Airing, now: Date, calendar: Calendar = .current) -> String {
        let day = airDay(airing, now: now, calendar: calendar)
        guard let code = episodeCode(season: airing.season, episode: airing.episode) else { return day }
        return String(localized: "\(day) · \(code)", comment: "An Upcoming widget card: when an episode airs, then its season and episode")
    }

    static func episodeCode(season: Int?, episode: Int?) -> String? {
        switch (season, episode) {
        case let (season?, episode?):
            String(localized: "S\(String(season)) E\(String(episode))", comment: "Season and episode numbers on a widget card")
        case let (nil, episode?):
            String(localized: "E\(String(episode))", comment: "An episode number on a widget card, when the season isn't known")
        default:
            nil
        }
    }

    /// Today, Tomorrow or the date, with the time when it's known.
    static func airDay(_ airing: HomeWidgetSnapshot.Airing, now: Date, calendar: Calendar) -> String {
        let day: String
        if calendar.isDate(airing.day, inSameDayAs: now) {
            day = String(localized: "Today", comment: "An Upcoming widget card: the episode airs today")
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  calendar.isDate(airing.day, inSameDayAs: tomorrow) {
            day = String(localized: "Tomorrow", comment: "An Upcoming widget card: the episode airs tomorrow")
        } else {
            day = airing.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
        guard let airsAt = airing.airsAt else { return day }
        let time = airsAt.formatted(date: .omitted, time: .shortened)
        return String(localized: "\(day), \(time)", comment: "An Upcoming widget card: the day an episode airs, then its time")
    }
}
#endif
