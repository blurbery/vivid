#if os(iOS)
import SwiftUI

/// What the page knows of its guide. The guide draws itself; this changes
/// only when the page has something to show for it.
@MainActor
@Observable
final class LivePhoneGuideModel {
    /// The clock is turned to a later time.
    var isTurned = false
    /// What's on the first channel, for the page before anything plays.
    var lead: LiveProgramme?
    var leadMinutes = 0
    @ObservationIgnored weak var view: LivePhoneGuideView?

    func goHome() { view?.goHome() }
    func arrive(_ channel: LiveChannel) { view?.arrive(channel) }
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? { view?.titleRect(id) }
}

struct LivePhoneGuide: View {
    let model: LivePhoneGuideModel
    let metrics: LivePhoneGuideMetrics
    let bottomRoom: CGFloat
    let restingTop: CGFloat
    let perform: (LivePhoneGuideAction) -> Void
    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared
    @State private var settings = PlayerSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        LivePhoneGuideBridge(
            model: model,
            input: LivePhoneGuideInput(
                rows: LivePhoneGuideRowState.all(in: store),
                playing: playback.channelID,
                metrics: metrics,
                spoilers: "\(settings.episodeSpoilerScope) \(settings.hidesEpisodeTitles)",
                bottomRoom: bottomRoom,
                restingTop: restingTop,
                isActive: scenePhase == .active,
                isCovered: playback.phase == .fullScreen
            ),
            perform: perform
        )
    }
}

private struct LivePhoneGuideBridge: UIViewRepresentable {
    let model: LivePhoneGuideModel
    let input: LivePhoneGuideInput
    let perform: (LivePhoneGuideAction) -> Void

    func makeUIView(context: Context) -> LivePhoneGuideView { LivePhoneGuideView(model: model) }

    func updateUIView(_ view: LivePhoneGuideView, context: Context) {
        view.perform = perform
        view.apply(input)
    }
}
#endif
