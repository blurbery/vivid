#if os(iOS)
import SwiftUI

/// Live on iPad and the open iPhone Duo: the preview and what's playing on
/// top, the guide under them with the now line dividing what's on from the
/// rest of the evening.
struct LiveWidePage: View {
    @State private var sheet: LiveSheet?
    @State private var flight = LiveLineUpFlight()
    /// Moves on as the words about what's on need to change.
    @State private var now = Date.now
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let store = LiveStore.shared
        let playing = LivePlayback.shared.programme
        let onNow = playing == nil ? Self.firstOnNow(at: now) : nil
        let subject = (playing ?? onNow).map { LiveWideSubject($0, channel: store.channel($0.channelID)) }
        GeometryReader { proxy in
            let layout = LiveWideLayout(size: proxy.size, safeArea: proxy.safeAreaInsets)
            ZStack(alignment: .topLeading) {
                Color.black
                LiveWideArtwork(title: subject?.programme.title, size: layout.artworkFrame.size)
                    .padding(.leading, layout.artworkFrame.minX)
                LiveWideHeadline(subject: subject, hasChannels: !store.channels.isEmpty, layout: layout, now: now)
                    .padding(.leading, layout.infoFrame.minX)
                    .padding(.top, layout.infoFrame.minY)
                LiveWidePreview(size: layout.previewSize)
                    .padding(.leading, layout.previewOrigin.x)
                    .padding(.top, layout.previewOrigin.y)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .vertical)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .liveSheets($sheet, flight: flight)
        .onChange(of: sheet?.id) { _, shown in
            if shown != nil { router.tabSheetDidPresent() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = .now }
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
