#if os(tvOS)
import SwiftUI

/// Past Programmes where the guide is, with the preview and the words still
/// above it. One focus target over the drawn list, as the guide is over the
/// drawn guide, and it takes the guide's place as the remote's only owner:
/// see "Live's sidebar and playlists" in `docs/apple-tv-focus.md`.
struct TVLivePastView: View {
    let side: TVLivePlaylists
    let list: TVLivePastList
    var focus: FocusState<TVLivePage.Target?>.Binding

    @State private var remote = TVLiveRemote()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static let headerHeight: CGFloat = 58
    private static let fade: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if voiceOver {
                TVLivePastAccessibleList(side: side, list: list, focus: focus)
            } else {
                drawn
            }
        }
        .onExitCommand { side.back() }
        .onPlayPauseCommand { side.playPause() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 30) {
            Text(verbatim: TVLivePastText.title)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Color.white.opacity(LiveGuideTone.primary))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if side.broadcasts.pastSeemsDown(list.channel) {
                Text(verbatim: TVLivePastText.seemsDown)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.white.opacity(LiveGuideTone.tertiary))
            }
        }
        .lineLimit(1)
        .frame(width: TVLivePastCanvas.rowX + TVLivePastCanvas.rowWidth - 60, height: Self.headerHeight)
        .padding(.leading, 30)
    }

    private var drawn: some View {
        Button(action: side.selectPast) {
            TVLivePastCanvasHost(canvas: list.canvas)
        }
        .buttonStyle(Plain())
        .focusEffectDisabled()
        // Only a swipe's move commands step, as on the guide.
        .onMoveCommand { direction in
            if remote.isSwipe(direction) { side.movePast(direction) }
        }
        .background {
            TVLivePlaylistPresses(isActive: focus.wrappedValue == .playlists(.past), watchesSelect: false, remote: remote,
                                  onStep: { side.movePast($0, repeats: $1) }, onSelect: { _ in })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .focused(focus, equals: .playlists(.past))
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
            }
        }
    }

    /// The label alone: the list never shrinks or dims under a press.
    private struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
}

/// Puts the drawn list on the page.
private struct TVLivePastCanvasHost: UIViewRepresentable {
    let canvas: TVLivePastCanvas

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        attach(to: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if canvas.superview !== host { attach(to: host) }
    }

    private func attach(to host: UIView) {
        canvas.frame = host.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(canvas)
    }
}

/// Past Programmes for VoiceOver: a heading for each day and a button for each
/// programme, which says when it was on, what it was and how long it ran.
///
/// While there's nothing to list one button says why, so the remote is never
/// without somewhere to be.
private struct TVLivePastAccessibleList: View {
    let side: TVLivePlaylists
    let list: TVLivePastList
    var focus: FocusState<TVLivePage.Target?>.Binding

    var body: some View {
        // Read so the list follows its rows as they change.
        let _ = list.changes
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if list.rows.isEmpty {
                        button(.init(id: .status, words: list.notice ?? ""), isPlaying: false)
                    }
                    ForEach(list.sections, id: \.day) { section in
                        let title = list.title(of: section)
                        if !title.isEmpty {
                            Text(verbatim: title)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(Color.vividTextBody)
                                .padding(.horizontal, 30)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(list.rows[section.rows]) { row in
                            button(row, isPlaying: list.playing.map { list.rows[$0].id } == row.id)
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            // A row a long way off doesn't exist until it's scrolled to.
            .onAppear { proxy.scrollTo(list.boxID, anchor: .center) }
            .onChange(of: list.rows.isEmpty) { proxy.scrollTo(list.boxID, anchor: .center) }
            .onChange(of: list.rows.first?.id == .status) { proxy.scrollTo(list.boxID, anchor: .center) }
        }
    }

    private func button(_ row: TVLivePastList.Row, isPlaying: Bool) -> some View {
        let programme = row.programme
        let time = programme.map { LiveGuideText.time($0.start) }
        let title = programme.map { $0.title ?? TVLivePastText.unknown } ?? row.words
        let length = programme.map { $0.isKept ? LiveGuideText.length(seconds: $0.end.timeIntervalSince($0.start)) : TVLivePastText.notKept }
        return Button { side.press(listedPast: row.id) } label: {
            HStack(spacing: 24) {
                if let time { Text(verbatim: time).font(.system(size: 24, weight: .medium).monospacedDigit()).opacity(0.7) }
                Text(verbatim: title).font(.system(size: 28, weight: .semibold))
                Spacer(minLength: 12)
                if let length { Text(verbatim: length).font(.system(size: 24, weight: .medium).monospacedDigit()).opacity(0.7) }
            }
        }
        .buttonStyle(TVLivePlaylistAccessibleList.RowStyle())
        .focused(focus, equals: .playlists(.pastRow(row.id)))
        .accessibilityLabel(Text(verbatim: [time, title].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(Text(verbatim: length ?? ""))
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
        .id(row.id)
    }
}
#endif
