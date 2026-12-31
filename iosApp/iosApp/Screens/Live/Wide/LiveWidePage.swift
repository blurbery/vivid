#if os(iOS)
import SwiftUI

/// Live on iPad and the open iPhone Duo: the preview and what's playing on
/// top, the guide under them with the now line dividing what's on from the
/// rest of the evening.
struct LiveWidePage: View {
    let desk: LiveDesk
    @State private var guide = LiveWideGuideController()
    /// Moves on as the words about what's on need to change.
    @State private var now = Date.now
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoSideStrip) private var duoSideStrip
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let store = LiveStore.shared
        let playing = LivePlayback.shared.programme
        let onNow = playing == nil ? Self.firstOnNow(at: now) : nil
        let subject = (playing ?? onNow).map { LiveWideSubject($0, channel: store.channel($0.channelID)) }
        GeometryReader { proxy in
            let layout = LiveWideLayout(size: proxy.size, safeArea: proxy.safeAreaInsets)
            // The guide runs on under the Duo's side strip.
            let bleed = proxy.safeAreaInsets.trailing
            // Beside that strip the preview stands close to it, exactly where
            // a playlist's does, and the words take the room it gives up.
            let nudge = LiveWideLayout.previewNudge(strip: duoSideStrip, direction: layoutDirection)
            ZStack(alignment: .topLeading) {
                Color.black
                LiveWidePoster(title: subject?.programme.title, size: layout.posterFrame.size)
                    .padding(.leading, layout.posterFrame.minX)
                    .padding(.top, layout.posterFrame.minY)
                LiveWideGuide(
                    content: .current(),
                    pageWidth: layout.size.width,
                    bottomClearance: layout.bottomClearance,
                    controller: guide,
                    onRequest: handle
                )
                .frame(width: max(0, layout.size.width + bleed - LiveWideLayout.guideLeading),
                       height: max(0, layout.size.height - layout.guideTop))
                .padding(.leading, LiveWideLayout.guideLeading)
                .padding(.top, layout.guideTop)
                LiveWideHeadline(subject: subject, hasChannels: !store.channels.isEmpty, layout: layout, now: now, extra: nudge)
                    .padding(.leading, layout.infoFrame.minX)
                    .padding(.top, layout.infoFrame.minY)
                LiveWidePreview(size: layout.previewSize)
                    .padding(.leading, layout.previewOrigin.x + nudge)
                    .padding(.top, layout.previewOrigin.y)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .vertical)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            // The line-up's cards land where the guide says their titles are.
            desk.flight.target = { [guide] id in guide.titleFrame(for: id) }
            desk.reveal = { [guide] channel in guide.reveal(added: channel.id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = .now }
        }
        .onChange(of: playing == nil) { _, stopped in
            // The page's own clock rests while a title plays.
            if stopped { now = .now }
        }
        .task(id: onNow.map { "\($0.id)|\(now.timeIntervalSinceReferenceDate)" }) {
            // Only what's on while nothing plays follows this clock. A
            // title that's playing brings its own minutes.
            guard let onNow else { return }
            let next = LiveWideText.nextChange(for: onNow, after: .now)
            try? await Task.sleep(for: .seconds(max(0.05, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            now = .now
        }
    }

    private func handle(_ request: LiveWideGuideRequest) {
        let store = LiveStore.shared
        switch request {
        case .channel(let id):
            // The first press plays it in the preview, the second opens it
            // full screen. A channel that couldn't load tries again.
            if store.status(id) == .failed { store.retry(id) } else { LivePlayback.shared.press(channel: id) }
        case .programme(let programme):
            desk.sheet = .programme(programme)
        case .edit(let id):
            if let channel = store.channel(id) { desk.sheet = .edit(channel) }
        case .add:
            desk.sheet = .add
        }
    }

    /// What's on the first channel that has a timetable, for the top of the
    /// page while nothing plays.
    private static func firstOnNow(at date: Date) -> LiveProgramme? {
        let store = LiveStore.shared
        for channel in store.channels {
            // Read so a timetable that arrives or changes redraws the page.
            _ = store.revision(channel.id)
            guard store.status(channel.id) == .ready, let programme = store.programme(channel.id, at: date) else { continue }
            return programme
        }
        return nil
    }
}
#endif
