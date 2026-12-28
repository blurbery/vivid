#if os(tvOS)
import SwiftUI

/// The words between the poster and the preview: the channel's name over the focused
/// title's logo, its episode or year, its times and its overview. For Add
/// Channel and the picker it describes what's about to be added.
struct TVLiveInfoPanel: View {
    let model: TVLiveModel

    @State private var playback = LivePlayback.shared
    @State private var store = LiveStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 660, height: 405)

    var body: some View {
        let subject = model.subject
        VStack(alignment: .leading, spacing: 0) {
            content(subject)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        // New words arrive dimmed and come up, as in the mock-up.
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? "" : key(subject)) { view, opacity in
            view.opacity(opacity)
        } keyframes: { _ in
            KeyframeTrack {
                MoveKeyframe(0.25)
                CubicKeyframe(1.0, duration: 0.26)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func key(_ subject: TVLiveModel.Subject) -> String {
        switch subject {
        case .none: "none"
        case .programme(let programme): "p.\(programme.id)"
        case .channel(let id, _, let status): "c.\(id).\(status)"
        case .invite: "invite.\(store.channels.count)"
        // What's in it can come a moment later, and comes up the same way.
        case .source(let candidate): "s.\(candidate.id)\(candidate.contents == nil ? "" : "+")"
        }
    }

    @ViewBuilder
    private func content(_ subject: TVLiveModel.Subject) -> some View {
        switch subject {
        case .none:
            EmptyView()
        case .programme(let programme):
            programmeWords(programme)
        case .channel(_, let name, let status):
            big(name)
            paragraph(Self.explanation(for: status), topGap: 14)
        case .invite:
            invite
        case .source(let candidate):
            sourceWords(candidate)
        }
    }

    // MARK: A title

    @ViewBuilder
    private func programmeWords(_ programme: LiveProgramme) -> some View {
        if let who = channelName(for: programme) {
            eyebrow(who)
        }
        logo(programme.title)
        Text(verbatim: TVLiveWords.detail(programme))
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(Color.vividTextPrimary)
            .lineLimit(1)
            .frame(height: 40)
            .padding(.top, 22)
        Text(verbatim: when(programme))
            .font(.system(size: 26, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(1)
            .frame(height: 36)
        if let overview = LiveSpoilers.overview(of: programme), !overview.isEmpty {
            paragraph(overview, topGap: 10)
        }
    }

    /// A series channel that still has its own name is already named by its
    /// logo.
    private func channelName(for programme: LiveProgramme) -> String? {
        guard let channel = store.channel(programme.channelID) else { return nil }
        if LiveGuideText.isOwnSeries(programme), channel.name == programme.title.title { return nil }
        return channel.name
    }

    /// The timetable while the viewer is with it, plain time left once they
    /// aren't.
    private func when(_ programme: LiveProgramme) -> String {
        _ = model.minute
        let now = Date()
        if playback.programme?.id == programme.id, !playback.isWithTimetable {
            if playback.isPaused { return String(localized: "Paused") }
            return LiveGuideText.left(minutes: playback.minutesLeft)
        }
        let range = LiveGuideText.range(programme)
        let tail = programme.isOn(at: now)
            ? LiveGuideText.left(minutes: LiveGuideText.minutesLeft(programme, at: now))
            : LiveGuideText.length(seconds: programme.seconds)
        if let day = LiveGuideText.dayIfAnother(programme.start, than: now) {
            return "\(day), \(range) · \(tail)"
        }
        return "\(range) · \(tail)"
    }

    /// The logo takes the same area whatever its shape, up to a width and a
    /// height that leaves room for the words under it. It
    /// loads only once the box has rested on its title; one already in
    /// memory shows at once.
    @ViewBuilder
    private func logo(_ title: LiveTitle) -> some View {
        let url = title.logoURL.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(string: trimmed)
        }
        if let url {
            VividLazyImage(request: VividImageRequest(url: url), transaction: Transaction(animation: nil),
                           isLoadingEnabled: model.settledTitle?.id == title.id) { state in
                if let image = state.image, let pixels = state.pixelSize, pixels.width > 0, pixels.height > 0 {
                    let size = Self.logoSize(aspect: pixels.width / pixels.height)
                    image
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .accessibilityLabel(Text(verbatim: title.title))
                } else {
                    big(title.title)
                }
            }
        } else {
            big(title.title)
        }
    }

    static func logoSize(aspect: CGFloat, area: CGFloat = 40_000, maxWidth: CGFloat = 560, maxHeight: CGFloat = 130) -> CGSize {
        let width = min(maxWidth, (area * aspect).squareRoot(), maxHeight * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    // MARK: Add Channel

    @ViewBuilder
    private var invite: some View {
        let count = store.channels.count
        if count == 0 {
            big(String(localized: "Nothing on yet", comment: "Heading on the Live page before any channel has been added"))
            paragraph(String(localized: "Add a collection, a TV series, a studio or a person, and it becomes a channel that’s always on."),
                      topGap: 14)
        } else {
            big(String(localized: "Add Channel", comment: "Adds a channel to Live"))
            secondLine(Self.channelCount(count), topGap: 10)
            paragraph(String(localized: "A collection, a TV series, a studio or network, or a person. Its titles play back to back, day and night."),
                      topGap: 10)
        }
    }

    static func channelCount(_ count: Int) -> String {
        String(localized: "\(count) of \(LiveStore.maxChannels) channels",
               comment: "How many Live channels there are out of the most allowed, for example 3 of 10 channels")
    }

    // MARK: Something to make a channel from

    @ViewBuilder
    private func sourceWords(_ candidate: LiveCandidate) -> some View {
        let draft = model.setup?.draft.id == candidate.id ? model.setup?.draft : nil
        eyebrow(Self.kindName(candidate.source.kind))
        let series = candidate.source.kind == .series && model.setup == nil ? candidate.contents?.lead : nil
        if let series {
            logo(series)
        } else {
            big(model.setup?.options.name ?? candidate.name)
        }
        if let size = Self.size(of: candidate, draft: draft, unwatchedOnly: model.setup?.options.unwatchedOnly == true) {
            // As far under a logo as an episode's line is on the guide.
            secondLine(size, topGap: series?.logoURL == nil ? 10 : 22)
        }
        if model.failedCandidateID == candidate.id {
            paragraph(String(localized: "Couldn’t load this. Try again.",
                             comment: "Shown when a collection, series, studio or person couldn't be read to make a Live channel"),
                      topGap: 10)
        } else if let draft, let refusal = model.refusal {
            paragraph(refusal.words(for: draft), topGap: 10)
        } else if let holds = draft.map(Self.contents(of:)) ?? candidate.contents.flatMap(Self.words(for:)) {
            paragraph(holds, topGap: 10)
        }
    }

    static func kindName(_ kind: LiveSource.Kind) -> String {
        switch kind {
        case .collection: String(localized: "Collection")
        case .series: String(localized: "TV Series", comment: "One of the kinds of thing a Live channel can be made from")
        case .studio: String(localized: "Studio or Network", comment: "One of the kinds of thing a Live channel can be made from")
        case .person: String(localized: "Person", comment: "One of the kinds of thing a Live channel can be made from")
        }
    }

    /// "5 titles · 29 hours". The hours show once every title's length is
    /// known, which for some only comes with reading the whole channel.
    static func size(of candidate: LiveCandidate, draft: LiveDraft?, unwatchedOnly: Bool = false) -> String? {
        let counted: String, length: Double?
        if let draft {
            (counted, length) = LiveGuideText.amount(of: draft, unwatchedOnly: unwatchedOnly)
        } else {
            guard let count = candidate.contents?.count ?? candidate.count else { return nil }
            counted = candidate.source.kind == .series ? String(localized: "\(count) episodes") : String(localized: "\(count) titles")
            length = candidate.contents?.seconds
        }
        guard let seconds = length, seconds >= 1800 else { return counted }
        let minutes = seconds / 60
        let long = minutes > 4320
            ? String(localized: "\(Int((minutes / 1440).rounded())) days", comment: "How long a Live channel's titles run for in all")
            : String(localized: "\(Int((minutes / 60).rounded())) hours", comment: "How long a Live channel's titles run for in all")
        return "\(counted) · \(long)"
    }

    /// A series' overview, or the first few titles by name.
    static func contents(of draft: LiveDraft) -> String? {
        if draft.candidate.source.kind == .series { return draft.titles.first?.overview }
        return listing(draft.titles.prefix(4).map(\.title), of: draft.titles.count)
    }

    static func words(for contents: LiveCandidate.Contents) -> String? {
        contents.names.isEmpty ? contents.lead?.overview : listing(contents.names, of: contents.count)
    }

    /// The first few of `total` titles. All of them when there are four or
    /// fewer.
    private static func listing(_ names: [String], of total: Int?) -> String? {
        guard !names.isEmpty else { return nil }
        if let total, total <= 4, names.count >= total { return names.formatted(.list(type: .and, width: .narrow)) }
        // Plain commas: some languages end a list with their own "and".
        let first = names.prefix(3)
        let shown = first.joined(separator: ", ")
        guard let total, total > first.count else {
            return String(localized: "\(shown) and more",
                          comment: "The first few titles in something a Live channel can be made from, when how many more there are isn't known")
        }
        return String(localized: "\(shown) and \(total - first.count) more",
                      comment: "The first few titles on a Live channel, then how many more there are")
    }

    static func explanation(for status: LiveStore.Status) -> String {
        switch status {
        case .ready: ""
        case .loading: String(localized: "Loading…")
        case .failed: String(localized: "Couldn’t load this channel. Press to try again.")
        case .unavailable: String(localized: "This isn’t on the server any more, or this profile can’t see it.")
        case .allWatched: String(localized: "You’ve watched everything on this channel. Turn off Unwatched Only to keep it running.")
        case .empty: String(localized: "Nothing on this channel can play.")
        }
    }

    // MARK: Pieces

    private func eyebrow(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(1)
            .frame(height: 32)
            .padding(.bottom, 18)
    }

    private func big(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 60, weight: .bold))
            .foregroundStyle(Color.vividTextPrimary)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func secondLine(_ text: String, topGap: CGFloat) -> some View {
        Text(verbatim: text)
            .font(.system(size: 30, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.vividTextPrimary)
            .lineLimit(1)
            .frame(height: 40)
            .padding(.top, topGap)
    }

    private func paragraph(_ text: String, topGap: CGFloat) -> some View {
        Text(verbatim: text)
            .font(.system(size: 26))
            .lineSpacing(4)
            .foregroundStyle(Color.vividTextBody)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .frame(width: 640, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, topGap)
    }
}
#endif
