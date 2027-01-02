#if os(iOS)
import AVFAudio
import SwiftUI

/// Live TV's controls on iPhone and iPad, in the player's own glass, sizes and
/// symbols.
///
/// A channel whose past can be played has more of them: a line with the
/// programme's times, a skip either side of Play, and its Past Programmes. Any
/// channel that's behind live says so and offers Back to Live.
struct LiveBroadcastTouchControls: View {
    let playback: LiveBroadcastPlayback
    let player: LiveBroadcastPlayer
    let brightness: MobilePlayerBrightness
    /// The iPhone Duo half folded: the picture is above the crease, and these
    /// stay below it.
    let tabletop: DuoTabletop?
    /// What the top and bottom rows leave for the iPhone Duo's camera. Nothing
    /// on any other device.
    let camera: PlayerCameraInsets
    /// The iPhone Duo upright, where the channel's name has a row of its own
    /// under the buttons, as a film's title does.
    let isTall: Bool
    /// An upright iPhone, and the closed iPhone Duo. The buttons leave too
    /// little beside them for the pills, which are under the channel's name
    /// instead (blurbery, 2 January 2027).
    let isNarrow: Bool
    let onBack: () -> Void

    @State private var state = LiveBroadcastControlsState()
    @State private var panel: Panel?
    @State private var volume = MobilePlayerSystemVolume()
    @State private var pictureInPicture = PictureInPictureCoordinator.shared

    /// What Past Programmes lists, while it's open.
    @State private var past: LivePastProgrammes?
    /// A finger is on the line, and everything else steps back.
    @State private var isDragging = false
    /// How wide the bottom row is, and Back to Live at its own size.
    @State private var rowWidth: CGFloat = 0
    @State private var backWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Panel: Hashable { case past, audio, subtitles, more }

    private var isShown: Bool { state.isShown || tabletop != nil }

    var body: some View {
        ZStack {
            if playback.showsGuide {
                // The guide has the screen, and its own way back.
                EmptyView()
            } else if let failure = player.failure {
                PlaybackFailurePanel(error: failure, onRetry: player.retry, onBack: leave,
                                     onBackToLive: player.isInPast ? { player.backToLive() } : nil)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { state.toggle(staying: player.isPaused) }
                    .accessibilityElement()
                    .accessibilityLabel("Player controls")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHidden(isShown)
                if isShown { overlay.transition(.opacity) }
                if player.isWaiting { PlayerBufferingCapsule() }
            }
            if !playback.showsGuide { keys }
        }
        .animation(.easeOut(duration: 0.18), value: isShown)
        .environment(\.mobilePlayerControlPressChanged) { pressed in
            state.isPressed = pressed
            if !pressed { state.show(staying: player.isPaused) }
        }
        .background(MobilePlayerScreenReader { brightness.attach(to: $0) })
        .background {
            MobilePlayerSystemVolumeReader(volume: volume)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in brightness.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in volume.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in volume.refresh() }
        // iOS can take a moment to say that the volume can be changed. A film
        // hears it as its sound starts, but a channel is already playing by
        // the time it fills the screen, so it's asked until it says so.
        .task(id: isShown) {
            guard isShown else { return }
            for wait in [0.1, 0.2, 0.4, 0.8, 1.6, 3] {
                volume.refresh()
                if volume.canAdjust { return }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            volume.refresh()
        }
        .onChange(of: panel) { old, panel in
            if old == .past {
                past?.close()
                past = nil
            }
            state.isHeld = panel != nil
            state.show(staying: player.isPaused)
            player.showsStats = false
        }
        .onChange(of: player.isPaused) { _, paused in state.show(staying: paused) }
        // Its button has gone, and the list with it.
        .onChange(of: player.hasPast && player.failure == nil) { _, has in if !has, panel == .past { panel = nil } }
        .onChange(of: playback.showsGuide) { _, shows in
            if shows {
                panel = nil
                state.hide()
            } else if player.isPaused {
                state.show(staying: true)
            }
        }
        .onDisappear { past?.close() }
        // They say what's on, and go again by themselves.
        .onAppear { state.show(staying: player.isPaused) }
        .accessibilityAction(.escape, leave)
    }

    private var overlay: some View {
        ZStack {
            // Outside the controls' own margins, so it reaches every edge as a
            // film's does.
            if tabletop == nil {
                Color.black.opacity(isDragging ? 0.55 : 0.4)
                    .ignoresSafeArea()
                    .onTapGesture { state.hide() }
                    .accessibilityHidden(true)
            }
            ZStack {
                middle.opacity(receding)
                HStack {
                    MobilePlayerLevelControl(title: "Brightness", systemImage: "sun.max.fill",
                                             value: Binding(get: { brightness.value }, set: { brightness.set($0) }), height: 140)
                    Spacer(minLength: 0)
                    MobilePlayerLevelControl(title: "Volume", systemImage: volume.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                             value: Binding(get: { volume.value }, set: { volume.set($0) }), height: 140)
                        .disabled(!volume.canAdjust)
                }
                .opacity(receding)
                VStack(spacing: 0) {
                    top
                        .padding(.leading, camera.topLeading)
                        .padding(.trailing, camera.topTrailing)
                        .opacity(receding)
                    Spacer(minLength: 0)
                    bottom
                        .padding(.leading, camera.bottomLeading)
                        .padding(.trailing, camera.bottomTrailing)
                }
                .padding(.top)
                .padding(.bottom, 2)
            }
            .padding(.horizontal)
            .padding(.top, tabletop?.crease.maxY ?? 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isDragging)
    }

    private var receding: Double { isDragging ? 0.12 : 1 }

    private var top: some View {
        VStack(alignment: .leading, spacing: 10) {
            buttons
            if isTall { caption }
            if isNarrow { LiveBroadcastPills(player: player) }
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            button("xmark", size: 14, weight: .semibold, action: leave)
                .accessibilityLabel("Close Player")
                .accessibilityIdentifier("player.close")
            if !isTall { caption }
            Spacer(minLength: 0)
            if pictureInPicture.isSupported {
                button(pictureInPicture.isActive ? "pip.exit" : "pip.enter", size: 20, weight: .medium) { pictureInPicture.toggle() }
                    .disabled(!pictureInPicture.hasSource || (!pictureInPicture.isPossible && !pictureInPicture.isActive))
                    .accessibilityLabel(pictureInPicture.isActive ? "Stop Picture in Picture" : "Start Picture in Picture")
            }
            if tabletop == nil {
                MobilePlayerRotationControls(orientationCoordinator: .shared, isVisible: true) { state.show(staying: player.isPaused) }
            }
        }
    }

    private var caption: some View {
        let words = LiveBroadcastCaption(player)
        let behind = LiveBehindText.words(player)
        return VStack(alignment: .leading, spacing: 1) {
            if words.channel != nil || behind != nil {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let channel = words.channel {
                        Text(verbatim: channel)
                            .textCase(.uppercase)
                            .vividFont(size: 10, weight: .semibold)
                            .tracking(0.8)
                    }
                    if let behind {
                        Text(verbatim: behind)
                            .vividFont(size: 11, weight: .medium)
                            .monospacedDigit()
                            .layoutPriority(1)
                            .accessibilityLabel(Text(verbatim: LiveBehindText.words(player, isSpoken: true) ?? behind))
                    }
                }
                .foregroundStyle(.white.opacity(0.65))
            }
            Text(verbatim: words.title)
                .vividFont(size: 13, weight: .semibold)
                .foregroundStyle(.white)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.5), radius: 6, y: 1)
        .layoutPriority(-1)
    }

    /// Play with a skip either side, where there's a past to skip in. Each
    /// button's target is its circle and the gap beside it, so they meet and
    /// the circles stand 36 points apart.
    @ViewBuilder
    private var middle: some View {
        if player.hasPast {
            HStack(spacing: 0) {
                skip("gobackward.10", by: -10).accessibilityLabel("Skip Back 10 Seconds")
                // The skips stay while it opens again, as presses add up.
                playButton
                    .opacity(player.isWaiting ? 0 : 1)
                    .disabled(player.isWaiting)
                    .accessibilityHidden(player.isWaiting)
                skip("goforward.30", by: 30)
                    .accessibilityLabel("Skip Forward 30 Seconds")
                    .opacity(isBehind ? 1 : 0.4)
                    .disabled(!isBehind)
            }
        } else if !player.isWaiting {
            playButton
        }
    }

    private var isBehind: Bool { player.standing?.isBehind == true }

    private func skip(_ symbol: String, by seconds: TimeInterval) -> some View {
        Button { player.skip(by: seconds) } label: {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle(hitSize: VividTheme.topBarIconHitSize + 36))
    }

    private var playButton: some View {
        Button(action: player.togglePause) {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .offset(x: player.isPlaying ? 0 : 1.5)
                .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle(hitSize: VividTheme.topBarIconHitSize + 36))
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
    }

    /// The buttons over the line, as a film has them (blurbery, 1 January 2027).
    private var bottom: some View {
        VStack(spacing: 10) {
            if backNeedsItsOwnLine {
                HStack(spacing: 8) { pillsAndBack }
                    .opacity(receding)
            }
            row
                .opacity(receding)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
                .background {
                    if playback.offersGuide || playback.offersMultiview {
                        LiveTouchBackToLive {}
                            .fixedSize()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { backWidth = $0 }
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }
            if player.hasPast {
                LiveBroadcastTimeline(player: player, isDeck: tabletop != nil, isDragging: $isDragging) { held in
                    state.isPressed = held
                    if !held { state.show(staying: player.isPaused) }
                }
            }
        }
    }

    /// On an upright iPhone a channel with a past has six round buttons, which
    /// leave too little beside them for its words.
    private var backNeedsItsOwnLine: Bool {
        isBehind && Self.backNeedsItsOwnLine(row: rowWidth, back: backWidth, buttons: 3 + (playback.offersGuide ? 1 : 0) + (playback.offersMultiview ? 1 : 0) + (player.hasPast ? 1 : 0))
    }

    static func backNeedsItsOwnLine(row: CGFloat, back: CGFloat, buttons: Int) -> Bool {
        // Each button has a gap before it, and so does Back to Live.
        row > 0 && back > 0 && back + 8 + CGFloat(buttons) * (VividTheme.topBarIconHitSize + 8) > row
    }

    @ViewBuilder
    private var pillsAndBack: some View {
        // Back to Live needs the room more, so the pills go where they don't
        // fit beside it in one line.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if !isNarrow { LiveBroadcastPills(player: player).fixedSize() }
                Spacer(minLength: 0)
                if player.sleepTimer.isActive { sleepChip.fixedSize() }
            }
            if player.sleepTimer.isActive { sleepChip.fixedSize().frame(maxWidth: .infinity, alignment: .trailing) }
            Color.clear.frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        LiveTouchBackToLive { player.backToLive() }
            // Before the space beside it, or its words are cut.
            .layoutPriority(1)
    }

    private var row: some View {
        HStack(spacing: 8) {
            if backNeedsItsOwnLine {
                Spacer(minLength: 0)
            } else if isBehind {
                pillsAndBack
            } else {
                if isNarrow {
                    Spacer(minLength: 0)
                } else {
                    LiveBroadcastPills(player: player)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(VerticalAlignment.center, computeValue: { LiveBroadcastPills.besideButtons($0) })
                }
                if player.sleepTimer.isActive { sleepChip }
            }
            if playback.offersGuide {
                button("list.bullet", size: 17, weight: .medium, action: playback.openGuide)
                    .accessibilityLabel(Text("Guide", comment: "Live TV at full screen: opens the channel guide under the picture"))
                    .accessibilityIdentifier("live.guide")
            }
            if playback.offersMultiview {
                button("rectangle.grid.2x2", size: 17, weight: .medium, action: openMultiview)
                    .accessibilityLabel(Text(verbatim: LiveMultiviewText.title))
                    .accessibilityIdentifier("live.multiview")
            }
            if player.hasPast {
                button(LivePlaylistGuideCell.pastSymbol, size: 19, weight: .medium, action: openPast)
                    .accessibilityLabel(Text(verbatim: LiveTouchPastText.programmes))
                    .popover(isPresented: isOpen(.past), arrowEdge: .bottom) { pastList }
            }
            button("speaker.wave.2", size: 18, weight: .semibold) { panel = .audio }
                .disabled(player.audioTracks.isEmpty)
                .accessibilityLabel("Audio")
                .popover(isPresented: isOpen(.audio), arrowEdge: .bottom) { audio.modifier(PanelFrame(title: "Audio")) }
            button("captions.bubble", size: 18, weight: .semibold) { panel = .subtitles }
                .accessibilityLabel("Subtitles")
                .popover(isPresented: isOpen(.subtitles), arrowEdge: .bottom) { subtitles.modifier(PanelFrame(title: "Subtitles")) }
            button("ellipsis", size: 18, weight: .semibold) { panel = .more }
                .accessibilityLabel("More")
                .popover(isPresented: isOpen(.more), arrowEdge: .bottom) { more.modifier(PanelFrame(title: "More")) }
        }
    }

    private var sleepChip: some View {
        Label(PlayerTimeFormatter.formatCountdown(player.sleepTimer.remainingSeconds), systemImage: "moon.zzz.fill")
            .vividFont(size: 11, weight: .bold)
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(0.45)))
    }

    private func button(_ symbol: String, size: CGFloat, weight: Font.Weight, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(.white)
                .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle())
    }

    /// A hardware keyboard's Space and Escape.
    private var keys: some View {
        Group {
            Button("Play") { player.togglePause() }.keyboardShortcut(.space, modifiers: [])
            Button("Close Player", action: leave).keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: Panels

    private func isOpen(_ wanted: Panel) -> Binding<Bool> {
        Binding(get: { panel == wanted }, set: { if !$0, panel == wanted { panel = nil } })
    }

    /// Back to the pictures, for a channel that was opened full screen from
    /// them, and to the Live page for any other.
    private func leave() {
        if let multiview = playback.multiview, multiview.stage == .fullScreen { multiview.returnToPictures() } else { onBack() }
    }

    private func openMultiview() {
        if let multiview = playback.multiview, multiview.stage == .fullScreen { multiview.returnToPictures() } else { playback.openMultiview() }
    }

    private func openPast() {
        guard let channel = player.channel else { return }
        let list = LivePastProgrammes(channel)
        list.open()
        past?.close()
        past = list
        panel = .past
    }

    @ViewBuilder
    private var pastList: some View {
        if let past {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: LiveTouchPastText.programmes)
                    .vividFont(size: 17, weight: .semibold)
                    .padding(.horizontal, LiveTouchPastRowList.inset)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .accessibilityAddTraits(.isHeader)
                Divider()
                LiveTouchPastRowList(list: past, playback: playback, isOverPicture: true) { programme, _ in
                    playback.press(programme, among: past.days.flatMap(\.programmes), on: past.channel)
                    panel = nil
                }
            }
            .frame(width: 320, height: 300)
            .presentationCompactAdaptation(.popover)
        }
    }

    private var audio: some View {
        ForEach(player.audioTracks) { track in
            TrackSelectionRow(name: track.languageFirstPrimaryLabel, attributes: LiveBroadcastText.detail(track),
                              isSelected: track.trackId == player.audioID) {
                player.selectAudio(track)
                panel = nil
            }
        }
    }

    @ViewBuilder
    private var subtitles: some View {
        TrackSelectionRow(name: String(localized: "Off"), attributes: nil, isSelected: player.subtitleID == nil) {
            player.selectSubtitle(nil)
            panel = nil
        }
        ForEach(player.subtitleTracks) { track in
            TrackSelectionRow(name: track.languageFirstPrimaryLabel, attributes: LiveBroadcastText.detail(track),
                              isSelected: track.trackId == player.subtitleID) {
                player.selectSubtitle(track)
                panel = nil
            }
        }
        if !player.subtitleTracks.isEmpty {
            Stepper(value: Binding(get: { player.subtitleDelayMs }, set: { player.setSubtitleDelay($0) }),
                    in: SubtitleDelayText.range, step: 100) {
                LabeledContent("Subtitle Delay") { Text(verbatim: SubtitleDelayText.label(player.subtitleDelayMs)) }
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private var more: some View {
        LabeledContent("Aspect") {
            Picker("Aspect", selection: Binding(get: { player.settings.videoGravity }, set: { player.setGravity($0) })) {
                ForEach(VideoGravity.allCases, id: \.self) { Text(verbatim: $0.label).tag($0) }
            }
            .labelsHidden()
        }
        .frame(minHeight: 44)
        LabeledContent("Sleep Timer") {
            Picker("Sleep Timer", selection: Binding(get: { player.sleepTimer.choice }, set: { player.sleepTimer.set($0) })) {
                ForEach(LiveBroadcastText.sleepChoices, id: \.self) { Text(verbatim: SleepTimerText.label($0)).tag($0) }
            }
            .labelsHidden()
        }
        .frame(minHeight: 44)
        Toggle("Stats", isOn: Binding(get: { player.showsStats }, set: { player.showsStats = $0 }))
            .frame(minHeight: 44)
        if player.showsStats, player.stats.hasRows { PlaybackStatsPanel(stats: player.stats) }
    }

    /// A popover the size of the player's own.
    private struct PanelFrame: ViewModifier {
        let title: LocalizedStringKey

        func body(content: Content) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).padding()
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { content }
                        .padding(.horizontal)
                }
            }
            .tint(.vividAccent)
            .frame(width: 320, height: 300)
            .presentationCompactAdaptation(.popover)
        }
    }
}
#endif
