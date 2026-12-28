#if os(iOS)
import SwiftUI

/// The words and round buttons that go with the preview.
struct LivePhoneInfo: View {
    let isShort: Bool
    let guide: LivePhoneGuideModel
    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared

    nonisolated static let who = VividTextStyle(size: 13, weight: .semibold)
    nonisolated static let title = VividTextStyle(size: 22, weight: .bold)
    nonisolated static let titleShort = VividTextStyle(size: 18, weight: .bold)
    nonisolated static let detail = VividTextStyle(size: 15, weight: .medium)
    nonisolated static let detailShort = VividTextStyle(size: 13, weight: .medium)
    nonisolated static let when = VividTextStyle(size: 14, weight: .medium)
    nonisolated static let button: CGFloat = 44

    /// The words, with 14 points above them and as much below.
    nonisolated static func height(_ typeSize: DynamicTypeSize) -> CGFloat {
        line(who, 18, typeSize) + line(title, 27, typeSize) + line(detail, 21, typeSize) + line(when, 20, typeSize) + 42
    }

    /// Beside the preview: a title on two lines, then the buttons.
    nonisolated static func shortHeight(_ typeSize: DynamicTypeSize) -> CGFloat {
        let words = line(who, 18, typeSize) + 2 * line(titleShort, 22, typeSize)
        return words + line(detailShort, 19, typeSize) + line(detailShort, 18, typeSize) + 2 + 8 + button
    }

    /// The design's own line height, or what larger text needs.
    nonisolated static func line(_ style: VividTextStyle, _ height: CGFloat, _ typeSize: DynamicTypeSize) -> CGFloat {
        max(height, style.lineHeight(for: typeSize))
    }

    var body: some View {
        if store.channels.isEmpty {
            LivePhoneNothingOn(isShort: isShort)
        } else if let programme = playback.airing ?? playback.programme {
            LivePhoneProgrammeInfo(isShort: isShort, programme: programme, minutes: playback.minutesLeft, playback: playback)
        } else if isShort, let lead = guide.lead {
            LivePhoneProgrammeInfo(isShort: true, programme: lead, minutes: guide.leadMinutes, playback: nil)
        }
    }
}

private struct LivePhoneNothingOn: View {
    let isShort: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing on yet", comment: "Live with no channels")
                .vividFont(isShort ? LivePhoneInfo.titleShort : LivePhoneInfo.title)
                .foregroundStyle(Color.vividTextPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Choose a collection, series, studio or person, and it plays around the clock like a channel of your own.")
                .vividFont(size: isShort ? 13 : 15)
                .foregroundStyle(Color.vividTextBody)
                .lineSpacing(isShort ? 2 : 2.25)
                .lineLimit(isShort ? 6 : 4)
                .minimumScaleFactor(0.8)
        }
        .padding(.top, isShort ? 0 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct LivePhoneProgrammeInfo: View {
    let isShort: Bool
    let programme: LiveProgramme
    let minutes: Int
    /// Nil while this is only what's on, with nothing playing.
    let playback: LivePlayback?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if isShort {
            VStack(alignment: .leading, spacing: 0) {
                words
                Spacer(minLength: 0)
                buttons
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            HStack(alignment: .top, spacing: 8) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                buttons.padding(.top, 10)
            }
            .padding(.top, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LiveStore.shared.channel(programme.channelID)?.name ?? "")
                .vividFont(LivePhoneInfo.who)
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .frame(height: LivePhoneInfo.line(LivePhoneInfo.who, 18, typeSize))
            Text(programme.title.title)
                .vividFont(isShort ? LivePhoneInfo.titleShort : LivePhoneInfo.title)
                .foregroundStyle(Color.vividTextPrimary)
                .lineLimit(isShort ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: isShort ? LivePhoneInfo.line(LivePhoneInfo.titleShort, 22, typeSize) : LivePhoneInfo.line(LivePhoneInfo.title, 27, typeSize))
            Text(LivePhoneText.detail(programme))
                .vividFont(isShort ? LivePhoneInfo.detailShort : LivePhoneInfo.detail)
                .foregroundStyle(Color.vividTextStrong)
                .lineLimit(1)
                .frame(height: isShort ? LivePhoneInfo.line(LivePhoneInfo.detailShort, 19, typeSize) : LivePhoneInfo.line(LivePhoneInfo.detail, 21, typeSize))
                .padding(.top, isShort ? 2 : 0)
            when
                .vividFont(isShort ? LivePhoneInfo.detailShort : LivePhoneInfo.when)
                .monospacedDigit()
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .frame(height: isShort ? LivePhoneInfo.line(LivePhoneInfo.detailShort, 18, typeSize) : LivePhoneInfo.line(LivePhoneInfo.when, 20, typeSize))
        }
        .accessibilityElement(children: .combine)
    }

    /// When it's on while the viewer is with the channel, and plain time left
    /// once they aren't.
    @ViewBuilder
    private var when: some View {
        let left = LivePhoneText.left(minutes: minutes)
        if playback?.isPaused == true {
            Text("Paused")
        } else if isShort || playback?.isWithTimetable == false {
            Text(left)
        } else {
            ViewThatFits(in: .horizontal) {
                Text("\(LivePhoneText.range(programme)) · \(left)")
                Text(left)
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if let playback {
            if playback.isWithTimetable {
                HStack(spacing: 8) {
                    LivePhoneRoundButton(symbol: "arrow.counterclockwise") { playback.startOver(channel: programme.channelID) }
                        .accessibilityLabel("Start Over")
                    AirPlayRoutePicker(onPresentingRoutes: { _ in }, onEscape: { false })
                        .frame(width: LivePhoneInfo.button, height: LivePhoneInfo.button)
                        .vividGlass(in: Circle())
                }
            } else {
                Button { playback.backToLive(channel: programme.channelID) } label: {
                    Text("Back to Live")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.vividTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, isShort ? 14 : 18)
                        .frame(height: LivePhoneInfo.button)
                        .vividGlass(in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(LivePhonePressStyle())
                .fixedSize(horizontal: !isShort, vertical: false)
            }
        }
    }
}

struct LivePhoneRoundButton: View {
    let symbol: String
    var isOverVideo = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.vividTextPrimary)
                .frame(width: LivePhoneInfo.button, height: LivePhoneInfo.button)
                .contentShape(Circle())
            if isOverVideo {
                icon.vividPlayerGlass(in: Circle())
            } else {
                icon.vividGlass(in: Circle())
            }
        }
        .buttonStyle(LivePhonePressStyle())
    }
}

/// Dims while it's held, as every button on the page does.
struct LivePhonePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}
#endif
