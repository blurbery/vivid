#if os(tvOS)
import SwiftUI

/// Live TV's controls on Apple TV, in the player's own type, circles and
/// panel. Plain on purpose, until their final look is chosen.
///
/// With nothing showing, one press sink has the remote: Select and the arrows
/// show what's on, and Down, pressed or swiped, opens the guide. Otherwise
/// every control is a real button and the focus engine moves between them. The
/// last of them going down is the guide's, which opens as focus reaches it.
///
/// A channel whose service keeps its past has a timeline under the circles, one
/// focusable control, and a circle for Past Programmes. Back to Live is there
/// on any channel that's behind. The first of the circles opens multiview, on a
/// device that has it. While its pictures are on screen nothing of this is, and
/// Back from a full screen that was reached from them returns there.
struct LiveBroadcastTVControls: View {
    let playback: LiveBroadcastPlayback
    let player: LiveBroadcastPlayer
    /// To the page, or to the pictures full screen was reached from.
    let onBack: () -> Void
    /// The picture is on its way back to the page, which has the remote next.
    let isLeaving: Bool

    @State private var state = LiveBroadcastControlsState()
    @State private var panel: Panel?
    /// The circle the options were opened from, which has the remote back after.
    @State private var lastCircle = Panel.options
    @State private var picker = TVPlayerInfoHUD.HUDPickerState<Field>()
    /// What has been on the channel, from when its panel was last opened.
    @State private var past: LivePastProgrammes?
    /// The control Down was pressed on, which Up from the timeline returns to.
    @State private var overTimeline: Control?
    /// Goes up with each skip, so the timeline shows one that hasn't gone yet.
    @State private var skips = 0
    @State private var isSkipping = false
    @State private var swipe = TVLivePlayerGuideSwipe()
    @FocusState private var control: Control?
    @FocusState private var field: Field?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private enum Panel: Hashable {
        /// Its circle opens the pictures, and never a panel.
        case multiview
        case past, subtitles, options
    }
    /// What can take focus while the bar shows.
    private enum Control: Hashable { case timeline, backToLive, circle(Panel), guide }
    private enum Field: Hashable { case aspect, delay, sleep, stats, off, track(Int64), pastStatus, past(Date) }

    var body: some View {
        ZStack {
            if isInPictures || playback.showsGuide {
                EmptyView()
            } else if let failure = player.failure {
                PlaybackFailurePanel(error: failure, onRetry: player.retry, onBack: onBack,
                                     onBackToLive: player.isInPast ? { player.backToLive() } : nil)
            } else {
                if !state.isShown, panel == nil {
                    TVPressCaptureView(onArrowTap: { direction in
                        guard !isLeaving else { return }
                        if direction == .down { pressDown() } else { show() }
                    }, onSelect: { if !isLeaving { show() } })
                    .ignoresSafeArea()
                    .background {
                        TVSwipeObserver(isActive: playback.offersGuide && !isLeaving, onSwipeBegan: { swipe = .init() },
                                        onSwipeMoved: { if swipe.move(by: $0) { openGuide() } })
                            .frame(width: 1, height: 1)
                    }
                }
                if state.isShown, panel == nil { transport.transition(.opacity) }
                if let panel { options(panel).transition(.opacity) }
                if player.isWaiting { PlayerBufferingCapsule() }
            }
        }
        .animation(.easeOut(duration: VividTheme.fastDuration), value: panel)
        .animation(.easeOut(duration: VividTheme.fastDuration), value: state.isShown)
        .onPlayPauseCommand { if !isLeaving, !isInPictures, !playback.showsGuide { player.togglePause() } }
        .onExitCommand(perform: back)
        .onChange(of: control) { _, control in
            if control != nil { show() }
            if control == .guide {
                // VoiceOver goes past it, and a press opens it there.
                if !voiceOver { openGuide() }
            } else if control != .timeline, control != nil {
                overTimeline = control
            }
        }
        .onChange(of: player.isPaused) { _, paused in
            if panel == nil { state.show(staying: paused) }
        }
        .onChange(of: player.failure != nil) { _, failed in
            guard failed else { return }
            // What was open isn't there any more, for Back or after Retry.
            _ = picker.close()
            closePast()
            panel = nil
            state.isHeld = false
        }
        // The channel keeps no past any more, so the list goes.
        .onChange(of: player.hasPast) { _, has in if !has, panel == .past { close(.past) } }
        // It says what's on, and goes again by itself.
        .onAppear {
            if TVLiveMultiviewReturn.take() || playback.multiview != nil { lastCircle = .multiview }
            show()
        }
        .onChange(of: isInPictures) { _, isIn in
            if isIn {
                _ = picker.close()
                closePast()
                panel = nil
                state.isHeld = false
                state.hide()
            } else if !isLeaving {
                // Back from them, the remote is on the button that returns.
                _ = TVLiveMultiviewReturn.take()
                lastCircle = .multiview
                show()
            }
        }
        .onChange(of: playback.showsGuide) { _, shows in
            // The picture is by itself again, or still says it's paused.
            if shows || !player.isPaused { state.hide() } else { show() }
        }
        .onDisappear { closePast() }
    }

    /// Down with nothing showing. Beside multiview there's no guide, and it
    /// opens the options as it always has there.
    private func pressDown() {
        if playback.offersGuide { openGuide() } else { open(.options) }
    }

    private func openGuide() {
        if !isLeaving { playback.openGuide() }
    }

    /// Multiview has the screen and the remote.
    private var isInPictures: Bool { playback.multiview.map { $0.stage != .fullScreen } ?? false }

    private func openMultiview() {
        lastCircle = .multiview
        if let multiview = playback.multiview, multiview.tiles.count > 1 { multiview.returnToPictures() } else { playback.openMultiview() }
    }

    private func show() { state.show(staying: player.isPaused) }

    /// Back closes one thing at a time: a list, the options, the bar, and then
    /// full screen. Paused, it leaves rather than hide the bar over a still.
    private func back() {
        guard !isInPictures, !playback.showsGuide else { return }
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
        let shown = shown, words = words(for: shown)
        // Where the viewer is goes after the channel, once that isn't live.
        let small = [words.channel, TVLivePastText.Place(player, showing: shown)?.words].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 2) {
            if !small.isEmpty {
                Text(verbatim: small.joined(separator: " · "))
                    .monospacedDigit()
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

    /// The player's own, or the same over another programme, which a skip that
    /// hasn't gone yet has got to.
    private func words(for shown: LiveProgramme?) -> (channel: String?, title: String) {
        guard let shown, shown != player.programme else {
            let words = LiveBroadcastCaption(player)
            return (words.channel, words.title)
        }
        let name = player.channel?.shownName(shown.eventChannel) ?? ""
        // What the channel is named for wasn't on then.
        return shown.isFiller ? (nil, player.channel.map(LiveBroadcastCaption.channelAlone) ?? name) : (name, shown.title.title)
    }

    /// What's on at the place reached, or at the one a skip has got to.
    private var shown: LiveProgramme? {
        guard let moment = player.standing?.moment, let programme = player.programme, !programme.isOn(at: moment) else { return player.programme }
        // Times are in whole seconds here, so a programme that has only just
        // begun is still the one.
        if moment < programme.start, programme.start.timeIntervalSince(moment) < 1 { return programme }
        return playback.programme(at: moment) ?? programme
    }

    /// Kept while it has focus, until that has gone to something else.
    private var showsTimeline: Bool { player.hasPast || control == .timeline }
    private var isBehind: Bool { TVLivePastText.Place(player, showing: nil)?.isBehind ?? false }
    private var showsBackToLive: Bool { isBehind || control == .backToLive }
    /// Past Programmes goes with the channel's past.
    private var firstCircle: Control {
        switch lastCircle {
        case .past where !player.hasPast, .multiview where !playback.offersMultiview: .circle(.options)
        default: .circle(lastCircle)
        }
    }
    /// Up from the timeline.
    private var controlOverTimeline: Control {
        switch overTimeline {
        case .backToLive? where !showsBackToLive, .circle(.past)? where !player.hasPast, .timeline?, .guide?, nil: firstCircle
        case let known?: known
        }
    }

    private var transport: some View {
        ZStack(alignment: .bottom) {
            VStack {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: 300)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(showsTimeline ? 0.62 : 0.55)], startPoint: .top, endPoint: .bottom)
                    .frame(height: showsTimeline ? 320 : 240)
            }
            .ignoresSafeArea()
            caption
            // The buttons over the line, as they are over a film's. There's room
            // between them for the time over the puck.
            VStack(spacing: 24) {
                buttons
                if showsTimeline { timeline }
            }
            .padding(.horizontal, 80)
            .padding(.bottom, 48)
            if playback.offersGuide { guideHint }
        }
        .defaultFocus($control, firstCircle)
        .onAppear {
            overTimeline = nil
            control = firstCircle
        }
        // What had focus stays until focus has somewhere else.
        .onChange(of: isBehind) { _, isBehind in
            if !isBehind, control == .backToLive { control = .circle(.options) }
        }
        .onChange(of: player.hasPast) { _, hasPast in
            if !hasPast, control == .timeline || control == .circle(.past) { control = .circle(.options) }
        }
    }

    /// Under everything else. It's as wide as the screen to the focus engine,
    /// so Down finds it from any circle and from the timeline.
    private var guideHint: some View {
        Button(action: openGuide) {
            VStack(spacing: 7) {
                Text("Guide", comment: "Live TV at full screen: opens the channel guide under the picture")
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold))
            }
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(.white.opacity(0.72))
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
        }
        .buttonStyle(CircleStyle())
        .focused($control, equals: .guide)
        // Never where focus starts.
        .disabled(control == nil)
        .frame(maxWidth: .infinity)
        .focusSection()
        .padding(.bottom, 42)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
    }

    private var buttons: some View {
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
                if showsBackToLive { backToLive }
                if playback.offersMultiview {
                    round(.multiview) { lit in
                        Image(systemName: "rectangle.grid.2x2").font(.system(size: 24, weight: .medium))
                            .foregroundStyle(lit ? .black : .white)
                    }
                    .accessibilityLabel(Text(verbatim: LiveMultiviewText.title))
                }
                if player.hasPast || control == .circle(.past) {
                    round(.past) { lit in
                        Image(systemName: TVLivePastText.symbol).font(.system(size: 26, weight: .medium))
                            .foregroundStyle(lit ? .black : .white)
                    }
                    .accessibilityLabel(Text(verbatim: TVLivePastText.title))
                }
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
            // Up from the timeline lands where Down left from.
            .defaultFocus($control, controlOverTimeline, priority: .userInitiated)
        }
    }

    private var timeline: some View {
        LiveBroadcastTVTimeline(player: player, programme: shown, isFocused: control == .timeline, isSkipping: isSkipping)
            .contentShape(Rectangle())
            .focusable(true)
            .focused($control, equals: .timeline)
            .onTapGesture(perform: pressTimeline)
            .background {
                // The buttons only: a thumb brushing the clickpad isn't a skip.
                TVSideArrowObserver(isActive: control == .timeline && !isLeaving, onArrowTap: { skip($0 == .left ? -10 : 30) },
                                    onArrowHoldBegin: { skip($0 == .left ? -10 : 30) })
                    .frame(width: 1, height: 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scrubber")
            .accessibilityValue(Text(verbatim: TVLivePastText.Place(player, showing: shown)?.spoken ?? ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, pressTimeline)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: skip(30)
                case .decrement: skip(-30)
                @unknown default: break
                }
            }
            .task(id: skips) {
                guard skips > 0 else { return }
                // A little longer than the player waits for another press.
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { isSkipping = false }
            }
    }

    /// Presses add up in the player, which goes half a second after the last.
    private func skip(_ seconds: TimeInterval) {
        guard !isLeaving else { return }
        // There's nothing after live.
        if seconds < 0 || !player.isLive {
            player.skip(by: seconds)
            isSkipping = true
            skips += 1
        }
        show()
    }

    /// Pauses or plays. A skip that hasn't gone yet goes at once instead.
    private func pressTimeline() {
        guard !isLeaving else { return }
        if let pressed = player.pressed {
            player.jump(to: pressed)
            isSkipping = false
        } else {
            player.togglePause()
        }
        show()
    }

    private var backToLive: some View {
        let lit = control == .backToLive
        return Button {
            guard !isLeaving else { return }
            // Focus first: the button goes as soon as the channel is live.
            control = .circle(.options)
            player.backToLive()
            show()
        } label: {
            Text(verbatim: LiveChannelMenu.Action.backToLive.title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(lit ? .black : .white)
                .fixedSize()
                .padding(.horizontal, 24)
                .frame(height: 52)
                .background(lit ? Color.white : Color.white.opacity(0.10), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(lit ? 0 : 0.3), lineWidth: 1) }
        }
        .buttonStyle(CircleStyle())
        .focused($control, equals: .backToLive)
        .animation(.easeOut(duration: 0.18), value: lit)
    }

    private func round<Glyph: View>(_ target: Panel, @ViewBuilder glyph: (Bool) -> Glyph) -> some View {
        let lit = control == .circle(target)
        return Button { open(target) } label: {
            glyph(lit)
                .frame(width: 52, height: 52)
                .background(lit ? Color.white : Color.white.opacity(0.10), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(lit ? 0 : 0.3), lineWidth: 1) }
        }
        .buttonStyle(CircleStyle())
        .focused($control, equals: .circle(target))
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
        if wanted == .multiview { return openMultiview() }
        if wanted == .past {
            guard let channel = player.channel, player.hasPast else { return }
            let list = LivePastProgrammes(channel)
            list.open()
            past = list
        }
        state.isHeld = true
        lastCircle = wanted
        panel = wanted
    }

    private func close(_ open: Panel) {
        closePast()
        lastCircle = open
        panel = nil
        state.isHeld = false
        show()
    }

    /// Stops asking. What's listed stays while the panel fades.
    private func closePast() { past?.close() }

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
                case .multiview: EmptyView()
                case .past:
                    if let past { pastColumn(past) }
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
        .onAppear {
            switch panel {
            case .multiview: break
            case .past: field = firstPast
            case .subtitles: field = player.subtitleID.map { .track($0) } ?? .off
            case .options: field = .aspect
            }
        }
    }

    // MARK: Past Programmes

    /// The newest programme, or the row that says why there are none.
    private var firstPast: Field {
        guard let past, pastStatus(past) == nil, let first = past.days.first?.programmes.first else { return .pastStatus }
        return .past(first.start)
    }

    /// What the first row says while there's something to say: what it's
    /// waiting for, that there's nothing, or Try Again over what went wrong.
    private func pastStatus(_ past: LivePastProgrammes) -> (words: String, detail: String, canRetry: Bool)? {
        switch past.state {
        case .loading: (String(localized: "Loading…"), "", false)
        case .listed: nil
        case .empty: (String(localized: "Nothing to Play", comment: "A Live channel with no titles that can play"), "", false)
        case .failed: (String(localized: "Try Again"), String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded"), true)
        }
    }

    private func pastColumn(_ past: LivePastProgrammes) -> some View {
        let now = Date(), status = pastStatus(past)
        return TVPlayerInfoHUD.PaneColumn(TVLivePastText.title) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    // It keeps its row while it has focus, until the list does.
                    if status != nil || field == .pastStatus {
                        Button { if status?.canRetry == true { past.tryAgain() } } label: {
                            PastLabel(time: nil, title: status?.words ?? "", detail: status?.detail ?? "")
                        }
                        .buttonStyle(TVPlayerInfoHUD.HUDRowButtonStyle())
                        .focused($field, equals: .pastStatus)
                    }
                    ForEach(past.days) { day in
                        let heading = TVLivePastText.heading(day.date, now: now)
                        ForEach(day.programmes) { programme in
                            pastRow(programme, heading: heading, in: past)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 26)
                }
            }
        }
        .focusSection()
        .onChange(of: past.state) { _, state in
            if state == .listed, field == .pastStatus || field == nil { field = firstPast }
        }
    }

    private func pastRow(_ programme: LivePastProgramme, heading: String, in past: LivePastProgrammes) -> some View {
        let time = LiveGuideText.time(programme.start), title = programme.title ?? TVLivePastText.unknown
        let detail = programme.isKept ? heading : TVLivePastText.notKept
        return Button {
            guard programme.isKept, !isLeaving else { return }
            let list = past.days.flatMap(\.programmes)
            close(.past)
            playback.press(programme, among: list, on: past.channel)
        } label: {
            PastLabel(time: time, title: title, detail: detail, isPlaying: isPlaying(programme, on: past.channel))
        }
        .buttonStyle(TVPlayerInfoHUD.HUDRowButtonStyle())
        .accessibilityAddTraits(isPlaying(programme, on: past.channel) ? .isSelected : [])
        .opacity(programme.isKept || field == .past(programme.start) ? 1 : 0.35)
        .focused($field, equals: .past(programme.start))
        .accessibilityLabel(Text(verbatim: "\(time), \(title)"))
        .accessibilityValue(Text(verbatim: "\(detail), \(LiveGuideText.length(seconds: programme.end.timeIntervalSince(programme.start)))"))
    }

    /// By the Live page's own rule for its list.
    private func isPlaying(_ programme: LivePastProgramme, on channel: LiveBroadcast) -> Bool {
        guard player.channel?.id == channel.id, player.isInPast, let moment = player.moment else { return false }
        return programme.start <= moment && moment < programme.end
    }

    private struct PastLabel: View {
        let time: String?
        let title: String
        let detail: String
        var isPlaying = false
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            HStack(spacing: 0) {
                if let time {
                    Text(verbatim: time)
                        .monospacedDigit()
                        .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.55))
                        .frame(width: 130, alignment: .leading)
                }
                Text(verbatim: title).foregroundStyle(isFocused ? .black : .white)
                if isPlaying {
                    Image(uiImage: LivePlaylistGuideCell.Tile.bars)
                        .renderingMode(.template)
                        .resizable()
                        .frame(width: 17, height: 14)
                        .foregroundStyle(isFocused ? .black.opacity(0.78) : .white)
                        .padding(.leading, 14)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 18)
                Text(verbatim: detail).fontWeight(.semibold).foregroundStyle(isFocused ? .black.opacity(0.78) : .white.opacity(0.72))
            }
            .font(.system(size: 22, weight: .medium))
            .lineLimit(1)
        }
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

/// The programme on the screen, from its start to its end: what has been
/// broadcast of it, and how far the viewer has got. It only shows; the
/// controls have the remote.
private struct LiveBroadcastTVTimeline: View {
    let player: LiveBroadcastPlayer
    let programme: LiveProgramme?
    let isFocused: Bool
    /// A skip is still being added up.
    let isSkipping: Bool

    private static let height: CGFloat = 56

    var body: some View {
        // Nothing is known to be on for a moment as a channel opens.
        let now = Date(), moment = player.standing?.moment ?? now
        let line = LiveBroadcastTVLine(start: programme?.start ?? now, end: programme?.end ?? now, moment: moment, now: player.standing?.now ?? now)
        HStack(spacing: 24) {
            time(line.start)
            bar(line)
            // Nothing says when an event ends, so that's a guess and isn't shown.
            time(line.end).opacity(programme?.eventChannel == nil ? 1 : 0)
        }
        .opacity(programme == nil ? 0 : 1)
        .frame(height: Self.height)
        // Time runs left to right wherever it's shown, as the arrows do.
        .environment(\.layoutDirection, .leftToRight)
        .animation(.easeOut(duration: VividTheme.fastDuration), value: isFocused)
        .animation(.easeOut(duration: VividTheme.fastDuration), value: isSkipping)
    }

    private func time(_ date: Date) -> some View {
        Text(verbatim: LiveGuideText.time(date))
            .font(.system(size: 22, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(isFocused ? 1 : 0.75))
            .fixedSize()
    }

    private func bar(_ line: LiveBroadcastTVLine) -> some View {
        let thickness: CGFloat = isSkipping ? 7 : 5
        return GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(isFocused ? 0.3 : 0.2)).frame(height: thickness)
                Capsule().fill(.white.opacity(isFocused ? 0.4 : 0.34)).frame(width: width * line.aired, height: thickness)
                Capsule().fill(.white).frame(width: width * line.reached, height: thickness)
            }
            .frame(height: Self.height)
            .overlay(alignment: .topLeading) {
                if isFocused {
                    Ellipse()
                        .fill(.white)
                        .frame(width: isSkipping ? 36 : 30, height: isSkipping ? 20 : 17)
                        .shadow(color: .black.opacity(0.48), radius: 8, y: 3)
                        .position(x: width * line.reached, y: Self.height / 2)
                    Text(verbatim: LiveGuideText.time(line.moment))
                        .font(.system(size: 26, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 5, y: 1)
                        .fixedSize()
                        .position(x: width * line.reached, y: -10)
                }
            }
        }
        .frame(height: Self.height)
    }
}

/// The timeline's own sums.
struct LiveBroadcastTVLine: Equatable {
    let start: Date
    let end: Date
    let moment: Date
    let now: Date

    /// How much of the programme has been broadcast, from 0 to 1.
    var aired: Double { share(now) }
    /// How far the viewer is through it. Never past what has been broadcast.
    var reached: Double { min(share(moment), aired) }

    private func share(_ date: Date) -> Double {
        let length = end.timeIntervalSince(start)
        return length > 0 ? min(1, max(0, date.timeIntervalSince(start) / length)) : 0
    }
}
#endif
