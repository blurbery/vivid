#if os(iOS)
import SwiftUI
import UIKit

/// What the words beside the preview are about.
struct LiveWideSubject: Equatable {
    let programme: LiveProgramme
    /// Nil when the logo already names the channel: a series channel that
    /// still has its series' name.
    let channelName: String?

    init(_ programme: LiveProgramme, channel: LiveChannel?) {
        self.programme = programme
        if let channel, channel.source.kind == .series, channel.name == programme.title.title {
            channelName = nil
        } else {
            channelName = channel?.name
        }
    }
}

/// The words between the poster and the preview: the channel's name, the title's logo, its
/// episode or year line, its times and its overview. With no channels it
/// says what Live is for.
///
/// A new title's words wait for its logo, so the lines never show first and
/// jump when it arrives.
struct LiveWideHeadline: View {
    let subject: LiveWideSubject?
    let hasChannels: Bool
    let layout: LiveWideLayout
    /// The page's clock, which moves as the words need to change.
    let now: Date
    /// Room the preview has given up beside the iPhone Duo's side strip.
    var extra: CGFloat = 0

    private struct Resolved: Equatable {
        let subject: LiveWideSubject
        let logo: UIImage?
    }

    /// What the words depend on: all of the title, not only its place in the
    /// timetable, as another episode can take the same place.
    struct Key: Equatable {
        let subject: LiveWideSubject?
        let route: String
    }

    @State private var resolved: Resolved?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the old words stay while a new logo loads.
    private static let logoPatience: Duration = .milliseconds(800)

    var body: some View {
        let wanted = hasChannels ? subject : nil
        // Read here, so a move to another of the server's addresses loads
        // the logo again.
        let key = Key(subject: wanted, route: ServerRegistry.shared.activeServerRoute)
        // Always something to hang the loading on, even before the first
        // words are ready.
        ZStack(alignment: .leading) {
            Color.clear
            if !hasChannels {
                emptyWords
            } else if let resolved {
                words(for: resolved)
            }
        }
        .frame(width: layout.infoFrame.width + extra, height: layout.infoFrame.height, alignment: .leading)
        .task(id: key) { await resolve(wanted) }
    }

    private func resolve(_ wanted: LiveWideSubject?) async {
        guard let wanted else {
            resolved = nil
            return
        }
        if resolved?.subject.programme.title.id == wanted.programme.title.id, resolved?.logo != nil || wanted.programme.title.logoURL == nil {
            // The same title's next episode keeps the logo it has.
            resolved = Resolved(subject: wanted, logo: resolved?.logo)
            return
        }
        guard let raw = wanted.programme.title.logoURL, !raw.isEmpty else {
            show(Resolved(subject: wanted, logo: nil))
            return
        }
        let width = layout.logoMaxWidth * displayScale
        let loading = Task { await LiveWideImage.load(raw, pixelSize: CGSize(width: width, height: width)) }
        let patience = Task {
            try? await Task.sleep(for: Self.logoPatience)
            guard !Task.isCancelled else { return }
            // A slow logo: the title in words stands in until it arrives.
            show(Resolved(subject: wanted, logo: nil))
        }
        let logo = await withTaskCancellationHandler(operation: { await loading.value }, onCancel: { loading.cancel() })
        patience.cancel()
        guard !Task.isCancelled else { return }
        show(Resolved(subject: wanted, logo: logo))
    }

    private func show(_ next: Resolved) {
        guard next != resolved else { return }
        // The first words fade in; later ones swap in one piece.
        let fades = resolved == nil && !reduceMotion
        withAnimation(fades ? .easeOut(duration: VividTheme.slowDuration) : nil) { resolved = next }
    }

    // MARK: Words

    @ViewBuilder
    private func words(for resolved: Resolved) -> some View {
        let compact = layout.isCompact
        // Larger text drops the overview, then the channel's name, before
        // anything is cut off.
        ViewThatFits(in: .vertical) {
            lines(resolved, overviewLines: compact ? 2 : 3, showsChannel: true)
            lines(resolved, overviewLines: 2, showsChannel: true)
            lines(resolved, overviewLines: 1, showsChannel: true)
            lines(resolved, overviewLines: 0, showsChannel: true)
            lines(resolved, overviewLines: 0, showsChannel: false)
        }
        .transition(.opacity)
    }

    private func lines(_ resolved: Resolved, overviewLines: Int, showsChannel: Bool) -> some View {
        let compact = layout.isCompact
        let programme = resolved.subject.programme
        return VStack(alignment: .leading, spacing: 0) {
            if showsChannel, let name = resolved.subject.channelName {
                LiveWideLine(text: name, style: VividTextStyle(size: 16, weight: .semibold), colour: .vividSecondaryText)
                    .padding(.bottom, compact ? 8 : 12)
            }
            LiveWideLogo(title: programme.title.title, image: resolved.logo, area: layout.logoArea,
                         maxWidth: layout.logoMaxWidth, compact: compact)
            LiveWideLine(text: LiveGuideText.detail(programme),
                         style: VividTextStyle(size: compact ? 16 : 18, weight: .semibold), colour: .vividTextStrong)
                .padding(.top, compact ? 10 : 14)
            LiveWideWhen(programme: programme, now: now, style: VividTextStyle(size: compact ? 14 : 16, weight: .medium))
                .padding(.top, 2)
            if overviewLines > 0, let overview = LiveWideText.overview(programme) {
                LiveWideParagraph(text: overview, lines: overviewLines)
                    .frame(maxWidth: 420, alignment: .leading)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var emptyWords: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nothing on yet", comment: "Heading on the Live page before any channel has been added")
                .vividFont(size: 40, weight: .bold)
                .foregroundStyle(Color.vividTextPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            LiveWideParagraph(
                text: String(localized: "Add a collection, a TV series, a studio or a person, and it becomes a channel that’s always on."),
                lines: 3
            )
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The title's times and how long is left, or where the viewer is in it
/// once they've left the timetable. Its own view, so the minute going by
/// redraws one line.
private struct LiveWideWhen: View {
    let programme: LiveProgramme
    let now: Date
    let style: VividTextStyle

    var body: some View {
        LiveWideLine(text: text, style: style, colour: .vividSecondaryText)
            .monospacedDigit()
    }

    private var text: String {
        let playback = LivePlayback.shared
        guard playback.programme?.id == programme.id else {
            // Nothing is playing: this is what's on.
            let left = LiveGuideText.left(minutes: LiveGuideText.minutesLeft(programme, at: now))
            return "\(LiveGuideText.range(programme)) · \(left)"
        }
        if playback.isPaused { return String(localized: "Paused") }
        let left = LiveGuideText.left(minutes: playback.minutesLeft)
        return playback.isWithTimetable ? "\(LiveGuideText.range(playback.airing ?? programme)) · \(left)" : left
    }
}

/// One line of text in a line box 1.35 times its size, which is how the
/// design spaces its lines. The box grows with the viewer's text size.
private struct LiveWideLine: View {
    let text: String
    let style: VividTextStyle
    let colour: Color
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(verbatim: text)
            .vividFont(style)
            .foregroundStyle(colour)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: (style.scaledSize(for: dynamicTypeSize) * 1.35).rounded(), alignment: .center)
    }
}

/// Body text at 16 points with the design's 1.4 line height.
private struct LiveWideParagraph: View {
    let text: String
    let lines: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let style = VividTextStyle(size: 16)

    var body: some View {
        let size = Self.style.scaledSize(for: dynamicTypeSize)
        let natural = UIFont.systemFont(ofSize: size).lineHeight
        let extra = max(0, size * 1.4 - natural)
        Text(verbatim: text)
            .vividFont(Self.style)
            .foregroundStyle(Color.vividTextBody)
            .lineSpacing(extra)
            .lineLimit(lines)
            .multilineTextAlignment(.leading)
            // Half the extra above the first line and under the last, as a
            // line box has.
            .padding(.vertical, extra / 2)
    }
}
#endif
