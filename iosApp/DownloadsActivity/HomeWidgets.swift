#if os(iOS)
import SwiftUI
import UIKit
import WidgetKit

// The Continue Watching and Upcoming widgets for the Home Screen and the Lock
// Screen. The app saves what they show (`HomeWidgetSnapshot`) in the App
// Group; this extension only reads it and checks the privacy rules again
// (`HomeWidgetTimeline`), so it needs no network access or credentials.

/// One moment of a widget's timeline, with the artwork files it draws.
struct HomeWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let content: HomeWidgetTimeline.Content
    let artwork: [String: URL]

    static func preview(_ kind: HomeWidgetKind) -> HomeWidgetEntry {
        HomeWidgetEntry(date: Date(), content: .hidden(.noSnapshot), artwork: [:])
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
        let entries = plan.entries.map { entry in
            HomeWidgetEntry(date: entry.date, content: entry.content, artwork: entry.content.isHidden ? [:] : artwork)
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
        case .systemMedium:
            if cards.isEmpty { placeholder } else { medium(Array(cards.prefix(2))) }
        default:
            if let first = cards.first { small(first) } else { placeholder }
        }
    }

    // MARK: Home Screen

    private func small(_ card: CardModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CardArtwork(url: card.artwork, progress: card.progress)
            CardCaption(card: card, nameLines: 2)
            Spacer(minLength: 0)
        }
        .padding(12)
        .widgetURL(card.link ?? HomeWidgetLink.app)
    }

    private func medium(_ cards: [CardModel]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetPalette.textSecondary)
            HStack(alignment: .top, spacing: 12) {
                ForEach(cards) { card in
                    Link(destination: card.link ?? HomeWidgetLink.app) {
                        VStack(alignment: .leading, spacing: 6) {
                            CardArtwork(url: card.artwork, progress: card.progress)
                            CardCaption(card: card, nameLines: 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if cards.count == 1 { Color.clear.frame(maxWidth: .infinity) }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .widgetURL(HomeWidgetLink.app)
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetPalette.textSecondary)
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
        .padding(14)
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

/// A card's 16:9 artwork with Home's resume bar along its bottom edge.
private struct CardArtwork: View {
    let url: URL?
    let progress: Double?

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .background(WidgetPalette.surface)
            .overlay {
                if let url, let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay(alignment: .bottom) {
                if let progress { ResumeBar(value: progress) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .privacySensitive()
            .accessibilityHidden(true)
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
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .shadow(color: .black.opacity(0.7), radius: 2, x: 0, y: 1)
    }
}

private struct CardCaption: View {
    let card: CardModel
    let nameLines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: card.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetPalette.textPrimary)
                .lineLimit(nameLines)
            if let detail = card.detail {
                Text(verbatim: detail)
                    .font(.caption2)
                    .foregroundStyle(WidgetPalette.textSecondary)
                    .lineLimit(1)
            }
        }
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
