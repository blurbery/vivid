#if os(tvOS)
import SwiftUI

/// Live TV's controls on Apple TV, in the player's own type, circles and
/// panel. Plain on purpose, until their final look is chosen.
///
/// With nothing showing, one press sink has the remote: Select and the arrows
/// show what's on, and Down opens the options. Otherwise every control is a
/// real button and the focus engine moves between them.
struct LiveBroadcastTVControls: View {
    let player: LiveBroadcastPlayer
    let onBack: () -> Void
    /// The picture is on its way back to the page, which has the remote next.
    let isLeaving: Bool

    @State private var state = LiveBroadcastControlsState()
    @State private var panel: Panel?
    /// The circle the options were opened from, which has the remote back after.
    @State private var lastCircle = Panel.options
    @State private var picker = TVPlayerInfoHUD.HUDPickerState<Field>()
    @FocusState private var circle: Panel?
    @FocusState private var field: Field?

    private enum Panel: Hashable { case subtitles, options }
    private enum Field: Hashable { case aspect, delay, sleep, stats, off, track(Int64) }

    var body: some View {
        ZStack {
            if let failure = player.failure {
                PlaybackFailurePanel(error: failure, onRetry: player.retry, onBack: onBack)
            } else {
                if !state.isShown, panel == nil {
                    TVPressCaptureView(onArrowTap: { direction in
                        guard !isLeaving else { return }
                        if direction == .down { open(.options) } else { show() }
                    }, onSelect: { if !isLeaving { show() } })
                    .ignoresSafeArea()
                }
                if state.isShown, panel == nil { transport.transition(.opacity) }
                if let panel { options(panel).transition(.opacity) }
                if player.isWaiting { PlayerBufferingCapsule() }
            }
        }
        .animation(.easeOut(duration: VividTheme.fastDuration), value: panel)
        .animation(.easeOut(duration: VividTheme.fastDuration), value: state.isShown)
        .onPlayPauseCommand { if !isLeaving { player.togglePause() } }
        .onExitCommand(perform: back)
        .onChange(of: circle) { _, circle in if circle != nil { show() } }
        .onChange(of: player.isPaused) { _, paused in
            if panel == nil { state.show(staying: paused) }
        }
        .onChange(of: player.failure != nil) { _, failed in
            guard failed else { return }
            // What was open isn't there any more, for Back or after Retry.
            _ = picker.close()
            panel = nil
            state.isHeld = false
        }
        // It says what's on, and goes again by itself.
        .onAppear { show() }
    }

    private func show() { state.show(staying: player.isPaused) }

    /// Back closes one thing at a time: a list, the options, the bar, and then
    /// full screen. Paused, it leaves rather than hide the bar over a still.
    private func back() {
        if player.failure != nil {
            onBack()
        } else if picker.isPresented {
            field = picker.close()
        } else if let open = panel {
            close(open)
        } else if state.isShown, player.isPlaying {
            state.hide()
        } else {
            onBack()
        }
    }

    // MARK: The bar

    /// The channel and what's on, at the top left.
    private var caption: some View {
        let words = LiveBroadcastCaption(player)
        return VStack(alignment: .leading, spacing: 2) {
            if let channel = words.channel {
                Text(verbatim: channel)
                    .font(.vividSmall.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
            HStack(spacing: 14) {
                if player.isPaused {
                    Image(systemName: "pause.fill").font(.system(size: 22, weight: .bold)).accessibilityLabel("Paused")
                }
                Text(verbatim: words.title).font(.vividHeadline)
            }
            .foregroundStyle(.white)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
        .padding(.horizontal, 80)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var transport: some View {
        ZStack(alignment: .bottom) {
            VStack {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: 300)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).frame(height: 240)
            }
            .ignoresSafeArea()
            caption
            HStack(spacing: 24) {
                LiveBroadcastPills(player: player)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(VerticalAlignment.center, computeValue: { LiveBroadcastPills.besideButtons($0) })
                if player.sleepTimer.isActive {
                    Label(PlayerTimeFormatter.formatCountdown(player.sleepTimer.remainingSeconds), systemImage: "moon.zzz.fill")
                        .font(.vividSmall.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                }
                HStack(spacing: 14) {
                    round(.subtitles) { lit in
                        Image("PlayerSubtitlesIcon").renderingMode(.template).resizable().scaledToFit()
                            .frame(width: 28, height: 28)
                            .foregroundStyle(lit ? .black : .white)
                    }
                    .accessibilityLabel("Subtitles")
                    round(.options) { lit in
                        Image(systemName: "slider.horizontal.3").font(.system(size: 26, weight: .medium))
                            .foregroundStyle(lit ? .black : .white)
                    }
                    .accessibilityLabel("Info and playback options")
                }
                .focusSection()
            }
            .padding(.horizontal, 80)
            .padding(.bottom, 48)
        }
        .defaultFocus($circle, lastCircle)
        .onAppear { circle = lastCircle }
    }

    private func round<Glyph: View>(_ target: Panel, @ViewBuilder glyph: (Bool) -> Glyph) -> some View {
        let lit = circle == target
        return Button { open(target) } label: {
            glyph(lit)
                .frame(width: 52, height: 52)
                .background(lit ? Color.white : Color.white.opacity(0.10), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(lit ? 0 : 0.3), lineWidth: 1) }
        }
        .buttonStyle(CircleStyle())
        .focused($circle, equals: target)
        .animation(.easeOut(duration: 0.18), value: lit)
    }

    /// The circle draws its own focus.
    private struct CircleStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.contentShape(Circle()).focusEffectDisabled()
        }
    }

    // MARK: Options

    private func open(_ wanted: Panel) {
        guard !isLeaving else { return }
        state.isHeld = true
        lastCircle = wanted
        panel = wanted
    }

    private func close(_ open: Panel) {
        lastCircle = open
        panel = nil
        state.isHeld = false
        show()
    }

    private func options(_ panel: Panel) -> some View {
        VStack(spacing: 24) {
            rowsPanel(panel)
            if player.showsStats, player.stats.hasRows {
                PlaybackStatsPanel(stats: player.stats, usesTVTypography: true, usesThreeColumnLayout: true)
                    .modifier(PanelGlass())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
    }

    /// The options panel's glass, as the player's own has it.
    private struct PanelGlass: ViewModifier {
        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            content
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 1280)
                .vividPlayerGlass(in: shape)
                .overlay { shape.stroke(Color.white.opacity(0.14), lineWidth: 1) }
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
        }
    }

    private func rowsPanel(_ panel: Panel) -> some View {
        ZStack {
            HStack(alignment: .top, spacing: 48) {
                switch panel {
                case .subtitles:
                    TVPlayerInfoHUD.PaneColumn("Subtitles") {
                        rows {
                            TVPlayerInfoHUD.HUDTrackRow(name: String(localized: "Off"), attributes: nil,
                                                        isSelected: player.subtitleID == nil) { player.selectSubtitle(nil) }
                                .focused($field, equals: .off)
                            ForEach(player.subtitleTracks) { track in
                                TVPlayerInfoHUD.HUDTrackRow(name: track.languageFirstPrimaryLabel, attributes: LiveBroadcastText.detail(track),
                                                            isSelected: track.trackId == player.subtitleID) { player.selectSubtitle(track) }
                                    .focused($field, equals: .track(track.trackId))
                            }
                        }
                    }
                    .focusSection()
                    TVPlayerInfoHUD.PaneColumn("Sync") { delayRow }.focusSection()
                case .options:
                    TVPlayerInfoHUD.PaneColumn("Playback") {
                        VStack(spacing: 2) {
                            aspectRow
                            sleepRow
                            TVPlayerInfoHUD.HUDToggleRow(label: "Stats", isOn: player.showsStats) { player.showsStats = $0 }
                                .focused($field, equals: .stats)
                        }
                    }
                    .focusSection()
                    TVPlayerInfoHUD.PaneColumn("Audio") {
                        rows {
                            ForEach(player.audioTracks) { track in
                                TVPlayerInfoHUD.HUDTrackRow(name: track.languageFirstPrimaryLabel, attributes: LiveBroadcastText.detail(track),
                                                            isSelected: track.trackId == player.audioID) { player.selectAudio(track) }
                            }
                        }
                    }
                    .focusSection()
                }
            }
            .disabled(picker.isPresented)
            .opacity(picker.isPresented ? 0.28 : 1)
            if let list = picker.presentation {
                TVPlayerInfoHUD.HUDPickerDialog(list) { field = picker.close() }
            }
        }
        .frame(height: 256, alignment: .top)
        .modifier(PanelGlass())
        .onAppear { field = panel == .options ? .aspect : player.subtitleID.map { .track($0) } ?? .off }
    }

    private func rows<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { VStack(spacing: 2) { content() } }
    }

    private var aspectRow: some View {
        TVPlayerInfoHUD.HUDSettingRow(label: "Aspect", value: player.settings.videoGravity.label) {
            picker.present(.init(title: "Aspect", options: VideoGravity.allCases.map { .init(id: $0.rawValue, label: $0.label) },
                                 selection: player.settings.videoGravity.rawValue) { id in
                if let gravity = VideoGravity(rawValue: id) { player.setGravity(gravity) }
            }, returningTo: .aspect)
        }
        .focused($field, equals: .aspect)
    }

    private var sleepRow: some View {
        TVPlayerInfoHUD.HUDSettingRow(label: "Sleep timer", value: SleepTimerText.label(player.sleepTimer.choice)) {
            picker.present(.init(title: "Sleep Timer",
                                 options: LiveBroadcastText.sleepChoices.map { .init(id: SleepTimerText.id($0), label: SleepTimerText.label($0)) },
                                 selection: SleepTimerText.id(player.sleepTimer.choice)) { id in
                if let choice = SleepTimerText.choice(id: id) { player.sleepTimer.set(choice) }
            }, returningTo: .sleep)
        }
        .focused($field, equals: .sleep)
    }

    private var delayRow: some View {
        TVPlayerInfoHUD.HUDSettingRow(label: "Subtitle delay", value: TVPlayerInfoHUD.HUDPickerOptions.delayLabel(player.subtitleDelayMs)) {
            picker.present(.init(title: "Subtitle Delay",
                                 options: TVPlayerInfoHUD.HUDPickerOptions.subtitleDelayOptions(including: player.subtitleDelayMs),
                                 selection: String(player.subtitleDelayMs)) { id in
                if let delay = Int(id) { player.setSubtitleDelay(delay) }
            }, returningTo: .delay)
        }
        .focused($field, equals: .delay)
    }
}
#endif
