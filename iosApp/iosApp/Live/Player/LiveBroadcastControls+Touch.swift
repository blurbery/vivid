#if os(iOS)
import AVFAudio
import SwiftUI

/// Live TV's controls on iPhone and iPad, in the player's own glass, sizes and
/// symbols. Plain on purpose, until their final look is chosen.
struct LiveBroadcastTouchControls: View {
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
    let onBack: () -> Void

    @State private var state = LiveBroadcastControlsState()
    @State private var panel: Panel?
    @State private var volume = MobilePlayerSystemVolume()
    @State private var pictureInPicture = PictureInPictureCoordinator.shared

    private enum Panel: Hashable { case audio, subtitles, more }

    private var isShown: Bool { state.isShown || tabletop != nil }

    var body: some View {
        ZStack {
            if let failure = player.failure {
                PlaybackFailurePanel(error: failure, onRetry: player.retry, onBack: onBack)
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
            keys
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
        .onChange(of: panel) { _, panel in
            state.isHeld = panel != nil
            state.show(staying: player.isPaused)
            player.showsStats = false
        }
        .onChange(of: player.isPaused) { _, paused in state.show(staying: paused) }
        // They say what's on, and go again by themselves.
        .onAppear { state.show(staying: player.isPaused) }
        .accessibilityAction(.escape, onBack)
    }

    private var overlay: some View {
        ZStack {
            if tabletop == nil {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { state.hide() }
                    .accessibilityHidden(true)
            }
            if !player.isWaiting { playButton }
            HStack {
                MobilePlayerLevelControl(title: "Brightness", systemImage: "sun.max.fill",
                                         value: Binding(get: { brightness.value }, set: { brightness.set($0) }), height: 140)
                Spacer(minLength: 0)
                MobilePlayerLevelControl(title: "Volume", systemImage: volume.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                         value: Binding(get: { volume.value }, set: { volume.set($0) }), height: 140)
                    .disabled(!volume.canAdjust)
            }
            VStack(spacing: 0) {
                top
                    .padding(.leading, camera.topLeading)
                    .padding(.trailing, camera.topTrailing)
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

    private var top: some View {
        VStack(alignment: .leading, spacing: 10) {
            buttons
            if isTall { caption }
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            button("xmark", size: 14, weight: .semibold, action: onBack)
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
        return VStack(alignment: .leading, spacing: 1) {
            if let channel = words.channel {
                Text(verbatim: channel)
                    .textCase(.uppercase)
                    .vividFont(size: 10, weight: .semibold)
                    .tracking(0.8)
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

    private var bottom: some View {
        HStack(spacing: 8) {
            LiveBroadcastPills(player: player)
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(VerticalAlignment.center, computeValue: { LiveBroadcastPills.besideButtons($0) })
            if player.sleepTimer.isActive { sleepChip }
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
            Button("Close Player", action: onBack).keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: Panels

    private func isOpen(_ wanted: Panel) -> Binding<Bool> {
        Binding(get: { panel == wanted }, set: { if !$0, panel == wanted { panel = nil } })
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
