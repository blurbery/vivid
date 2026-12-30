#if os(tvOS)
import SwiftUI

struct TVHomeSpotlightCarousel: View {
    let ambience: TVHomeSpotlightAmbience
    let slides: [TVHomeSpotlightSlide]
    let enterRequest: Int
    let onFocusChange: (Bool) -> Void
    let onEnterFirstRow: () -> Void
    @FocusState private var focusedPosition: Int?
    @State private var appliedEnterRequest: Int
    @State private var automaticAdvanceInFlight = false
    @State private var alignmentAttempted = false
    private var focus: FocusState<Int?>.Binding { $focusedPosition }
    let onPositionChange: (Int) -> Void
    let onSelect: (TVHomeSpotlightSlide, Int) -> Void
    /// Play/Pause on a card. `open` opens the card as Select does, for a
    /// series that turns out to have nothing to play.
    let onPlay: (_ slide: TVHomeSpotlightSlide, _ open: @escaping () -> Void) -> Void

    /// The space either side of the centred card.
    nonisolated private static let sideMargin: CGFloat = 60
    /// The gap between cards. As wide as the side margin, so the cards
    /// either side of the centred one rest just off screen and only show
    /// while the carousel slides.
    private static let cardSpacing: CGFloat = sideMargin
    /// The card fills the first screen with the side margin on every edge,
    /// which leaves a small gap under the tab bar.
    static let cardHeight: CGFloat = 1080 - sideMargin * 2
    nonisolated static let topInset: CGFloat = sideMargin
    /// How far the full-screen artwork overhangs the picture's top-left.
    static let artworkInset = CGPoint(x: sideMargin, y: topInset)
    /// The whole screen. Each card draws its artwork at this size and shows
    /// the part behind it, so the card and the backdrop are one picture.
    static let screen = CGSize(width: 1920, height: 1080)
    // MARK: Focus pull
    //
    // Leaving the Spotlight is a focus pull, scrubbed by Home's own scroll
    // to the rows, so it lasts exactly as long as that scroll and runs back
    // on the way up. The picture is held still while the rows rise over it.
    //
    // 1. A copy of the card's picture comes in over the card while it is
    //    still sharp, and the card is hidden. Nothing is seen to fade.
    // 2. The copy blurs and darkens until it matches the blurred backdrop.
    // 3. The copy steps aside and the backdrop blurs on to its far end,
    //    and holds there.
    // 4. Only then, fully out of focus, does it fade into the page.
    //
    // Every change of opacity is under a blur that hides it, so it reads
    // as focus and not as a fade. On the way up the picture arrives fully
    // blurred and then sharpens. The blur is real and continuous, but only
    // ever worked on quarter-size images, and never at rest.

    /// How long the Spotlight takes to fade in once its picture and logo
    /// are ready.
    static let arrival: TimeInterval = 0.4
    /// How far Home scrolls from the Spotlight to the rows.
    nonisolated static let pullTravel: CGFloat = 990
    /// The pictures the pull blurs are drawn at one over this.
    static let pullShrink: CGFloat = 4
    /// The backdrop's blur and shade at rest.
    nonisolated static let restRadius: CGFloat = 18
    nonisolated static let restShade: Double = 0.28
    nonisolated private static let farRadius: CGFloat = 96
    /// The copy over the card is fully in by this share of the scroll.
    nonisolated private static let coverShare: CGFloat = 0.05

    // The pull follows the scroll's position, and Home's scroll starts
    // fast and slows to a stop in both directions. Going up, the picture
    // sharpens over the end of the scroll, so it eases gently into focus.
    // With the same positions going down, the blur would sit at the start
    // of the scroll and snap in. So going down (`down`, from
    // `TVHomeSpotlightAmbience.pullsDown`) it is spread across almost the
    // whole scroll instead, and slows to its far end as the scroll slows.

    /// The share of the scroll by which the blur has reached its far end,
    /// and the shares across which it then fades into the page.
    nonisolated private static func blurShare(down: Bool) -> CGFloat { down ? 0.9 : 0.5 }
    nonisolated private static func fadeShare(down: Bool) -> CGFloat { down ? 0.66 : 0.6 }
    nonisolated private static let goneShare: CGFloat = 0.97

    /// The blur at this point in the scroll.
    nonisolated static func pullRadius(travelled: CGFloat, down: Bool) -> CGFloat {
        let span = pullTravel * (blurShare(down: down) - coverShare)
        let u = min(1, max(0, (travelled - pullTravel * coverShare) / span))
        // Going down the scroll's own slowing shapes it; a little extra
        // ease keeps the first frames, over the still-sharp card, gentle.
        // Going up it eases away from the far end and into sharp.
        return farRadius * (down ? u * (0.35 + 0.65 * u) : u * u * (3 - 2 * u))
    }
    /// The backdrop is already blurred to `restRadius`. Blurs add as the
    /// root of the sum of their squares, so this is the extra it needs.
    nonisolated static func backdropExtraRadius(travelled: CGFloat, down: Bool) -> CGFloat {
        let radius = pullRadius(travelled: travelled, down: down)
        guard radius > restRadius else { return 0 }
        return (radius * radius - restRadius * restRadius).squareRoot()
    }
    /// The copy over the card: in at once, gone the moment it matches the
    /// backdrop, which carries on from there.
    nonisolated static func pullOpacity(travelled: CGFloat, down: Bool) -> Double {
        guard travelled > 0, pullRadius(travelled: travelled, down: down) < restRadius else { return 0 }
        return Double(min(1, travelled / (pullTravel * coverShare)))
    }
    /// Its shade, reaching the backdrop's as its blur does.
    nonisolated static func pullShade(travelled: CGFloat, down: Bool) -> Double {
        restShade * Double(min(1, pullRadius(travelled: travelled, down: down) / restRadius))
    }
    /// The card: there until the copy has covered it, then not drawn.
    nonisolated static func cardOpacity(travelled: CGFloat) -> Double {
        travelled < pullTravel * coverShare ? 1 : 0
    }
    /// The logo, details and overview: they stay sharp and go up with the
    /// page while the picture is held behind them and goes out of focus,
    /// then fade before they reach the top.
    nonisolated static func textOpacity(travelled: CGFloat) -> Double {
        let start = pullTravel * 0.3
        let u = Double(min(1, max(0, (travelled - start) / (pullTravel * 0.55 - start))))
        return 1 - u * u * (3 - 2 * u)
    }
    /// The text comes towards the screen as it goes up.
    nonisolated static func advance(travelled: CGFloat) -> CGFloat {
        1 + 0.1 * min(1, travelled / (pullTravel * 0.55))
    }
    /// The backdrop fading into the page, once it is well out of focus.
    nonisolated static func leavingOpacity(travelled: CGFloat, down: Bool) -> Double {
        let start = pullTravel * fadeShare(down: down)
        return Double(1 - min(1, max(0, (travelled - start) / (pullTravel * goneShare - start))))
    }

    /// How far down each card's picture goes.
    @AppStorage(TVSpotlightStyle.storageKey) private var style = TVSpotlightStyle.defaultValue
    @State private var visualPosition = 0
    @State private var scrollPosition = ScrollPosition(id: 0, anchor: .center)
    @State private var scrollGeometry = TVSpotlightScrollGeometry()
    @State private var lowerPosition: Int
    @State private var upperPosition: Int
    @State private var pendingPosition: Int?
    /// Set when a card is pressed, so an automatic advance can't start under
    /// the zoom and play back the other way on Back.
    @State private var holdsForSelection = false
    /// Whether the press being held for opened a page, so only its flight
    /// back releases the hold.
    @State private var holdOpenedPage = false
    /// The title Play/Pause was pressed on, while its player is on the way.
    /// The carousel stays on it: finding a series' episode can take a moment,
    /// and moving focus would cancel that.
    @State private var playingID: String?
    @State private var isOnScreen = false
    @State private var initialCardPresented = false
    @State private var centredPosition: Int?
    @Namespace private var carouselSpace
    @State private var scrollIsMoving = false
    @State private var cycleElapsed: TimeInterval = 0
    @State private var cycleResumedAt: Date?
    @State private var readyPositions: [Int: String] = [:]
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.tvHomeScrollDiagnostics) private var diagnostics

    init(
        ambience: TVHomeSpotlightAmbience,
        slides: [TVHomeSpotlightSlide],
        enterRequest: Int,
        initialPosition: Int,
        onPositionChange: @escaping (Int) -> Void,
        onFocusChange: @escaping (Bool) -> Void,
        onEnterFirstRow: @escaping () -> Void,
        onSelect: @escaping (TVHomeSpotlightSlide, Int) -> Void,
        onPlay: @escaping (_ slide: TVHomeSpotlightSlide, _ open: @escaping () -> Void) -> Void
    ) {
        self.ambience = ambience
        self.slides = slides
        self.enterRequest = enterRequest
        _appliedEnterRequest = State(initialValue: enterRequest)
        self.onFocusChange = onFocusChange
        self.onEnterFirstRow = onEnterFirstRow
        let startPosition = initialPosition
        self.onPositionChange = onPositionChange
        self.onSelect = onSelect
        self.onPlay = onPlay
        _visualPosition = State(initialValue: startPosition)
        _scrollPosition = State(initialValue: ScrollPosition(id: startPosition, anchor: .center))
        let span = max(1, slides.count * 3)
        _lowerPosition = State(initialValue: startPosition - span)
        _upperPosition = State(initialValue: startPosition + span + 1)
    }

    private var index: Int {
        guard !slides.isEmpty else { return 0 }
        return ((visualPosition % slides.count) + slides.count) % slides.count
    }
    private func slide(at position: Int) -> TVHomeSpotlightSlide {
        slides[((position % slides.count) + slides.count) % slides.count]
    }
    private var homeIsOpen: Bool {
        scenePhase == .active && router.authState == .authenticated
            && router.path.isEmpty && router.presentedPlayer == nil
            && !TVSavedAccountStore.shared.busy
            && !TVSavedAccountStore.shared.showsSelector
            && !TVLoginPreparation.shared.isPresented
    }
    private var canRotate: Bool {
        initialCardPresented && homeIsOpen && !holdsForSelection && playingID == nil && isOnScreen && slides.count > 1 && !scrollIsMoving
            && !ambience.recessed
            && !voiceOverEnabled && centredPosition == visualPosition
            && readyPositions[visualPosition] == slide(at: visualPosition).id
    }
    private var rotationKey: String {
        "\(slides.map(\.id).joined(separator: "|"))#\(visualPosition)#\(canRotate)"
    }
    private var renderedPositions: Range<Int> {
        guard !slides.isEmpty else { return 0..<0 }
        return slides.count == 1 ? visualPosition..<(visualPosition + 1) : lowerPosition..<upperPosition
    }

    private func updatePositionWindow(around position: Int, isIdle: Bool = false) {
        guard slides.count > 1 else { return }
        let margin = slides.count
        let span = slides.count * 3
        // Keep a runway in both directions without changing card identities.
        if position - lowerPosition < margin || upperPosition - position <= margin {
            diagnostics?.event("spotlight.recycle", values: [Double(position), Double(lowerPosition)])
            if focus.wrappedValue == nil || isIdle {
                // Automatic movement recycles after its animation has finished.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    lowerPosition = position - span
                    upperPosition = position + span + 1
                    scrollPosition.scrollTo(id: position, anchor: .center)
                }
            } else {
                // Preserve the exact visible offset, including a partial slide,
                // when removing copies changes the content coordinate origin.
                let shift = CGFloat(position - span - lowerPosition) * scrollGeometry.cardStride
                let offset = scrollGeometry.offset - shift
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                transaction.scrollPositionUpdatePreservesVelocity = true
                withTransaction(transaction) {
                    lowerPosition = position - span
                    upperPosition = position + span + 1
                    scrollPosition.scrollTo(x: offset)
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 22) {
            GeometryReader { geometry in
                let cardWidth = max(1, geometry.size.width - Self.sideMargin * 2)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.cardSpacing) {
                        ForEach(renderedPositions, id: \.self) { position in
                            let slide = slide(at: position)
                            // The centring check below reads the reader's size
                            // when SwiftUI measures, as before. GeometryProxy
                            // isn't Sendable; this is the same proxy that check
                            // captured before, so nothing about it changes.
                            nonisolated(unsafe) let geometry = geometry
                            Button { selectCard(slide, at: position) } label: {
                                Group {
                                    if abs(position - visualPosition) <= 3 {
                                        TVHomeSpotlightArtwork(slide: slide, zoomSourceID: tvSpotlightZoomSourceID(position: position),
                                                               // Only the card on show and the focused
                                                               // card carry an outline. They differ while
                                                               // an automatic advance slides the focused
                                                               // card away, before focus catches up.
                                                               focusRing: position == visualPosition || focusedPosition == position
                                                                   ? focusedPosition == position : nil,
                                                               // The focus pull is drawn inside the card on
                                                               // show, over its picture and under its text.
                                                               focusPull: position == visualPosition
                                                                   ? TVHomeSpotlightFocusPull(ambience: ambience, slides: slides,
                                                                                              initialPosition: visualPosition)
                                                                   : nil,
                                                               onReady: {
                                            readyPositions[position] = slide.id
                                            if position == visualPosition, !ambience.ready { ambience.ready = true }
                                            revealPendingSlide()
                                        })
                                        .id(slide.id)
                                        .onDisappear {
                                            if readyPositions[position] == slide.id {
                                                readyPositions.removeValue(forKey: position)
                                            }
                                        }
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(width: cardWidth, height: Self.cardHeight)
                                .overlay {
                                    // On the card itself, so it slides with it,
                                    // and held and hidden with the picture.
                                    // Tucked under the picture's bottom-right
                                    // corner, in line with its edge, so it
                                    // belongs to the picture.
                                    ZStack(alignment: .topTrailing) {
                                        Color.clear
                                        if slides.count > 1, !voiceOverEnabled, !ambience.recessed, ambience.ready, abs(position - visualPosition) <= 1 {
                                            cycleProgressPill(at: position)
                                                .padding(.top, style.pictureHeight + 20)
                                                .padding(.trailing, 26)
                                                .modifier(TVSpotlightHeldPicture())
                                        }
                                    }
                                }
                            }
                            .buttonStyle(TVSpotlightButtonStyle())
                            .focused(focus, equals: position)
                            .onPlayPauseCommand { playCard(slide, at: position) }
                            .onGeometryChange(for: Bool.self) { [carouselSpace] proxy in
                                let frame = proxy.frame(in: .named(carouselSpace))
                                return abs(frame.midX - geometry.size.width / 2) <= 2
                            } action: { centred in
                                if centred { centredPosition = position }
                                else if centredPosition == position { centredPosition = nil }
                                finishAutomaticAdvanceIfReady()
                                completeInitialPresentationIfReady()
                            }
                            .accessibilityLabel(slide.content.title)
                            .accessibilityValue("Slide \(((position % slides.count) + slides.count) % slides.count + 1) of \(slides.count)")
                            .accessibilityHint("Press to open. Swipe left or right to change the spotlight.")
                            .id(position)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, Self.sideMargin, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .defaultScrollAnchor(.center, for: .initialOffset)
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.x + $0.contentInsets.leading
                } action: { _, offset in
                    scrollGeometry.offset = offset
                    scrollGeometry.cardStride = cardWidth + Self.cardSpacing
                    if focus.wrappedValue == visualPosition {
                        updatePositionWindow(around: visualPosition)
                    }
                }
                .coordinateSpace(name: carouselSpace)
                .defaultFocus(focus, visualPosition)
                .scrollClipDisabled()
                .onScrollPhaseChange { _, phase in
                    diagnostics?.event("spotlight.phase.\(phase)")
                    scrollIsMoving = phase != .idle
                    if ambience.sliding != scrollIsMoving { ambience.sliding = scrollIsMoving }
                    if phase == .idle {
                        finishAutomaticAdvanceIfReady()
                        if focusedPosition == nil { updatePositionWindow(around: visualPosition) }
                    }
                    // A recycled origin can leave a fractional offset after
                    // native deceleration. At most one correction per selection:
                    // another idle callback must not start an animation loop.
                    let target = CGFloat(visualPosition - lowerPosition) * scrollGeometry.cardStride
                    if phase == .idle, initialCardPresented,
                       automaticAdvanceInFlight || focus.wrappedValue == nil || focus.wrappedValue == visualPosition,
                       !alignmentAttempted, abs(scrollGeometry.offset - target) > 2 {
                        alignmentAttempted = true
                        diagnostics?.event("spotlight.align", values: [Double(scrollGeometry.offset), Double(target)])
                        let residual = abs(scrollGeometry.offset - target)
                        var transaction = Transaction(animation: reduceMotion || residual < scrollGeometry.cardStride - Self.cardSpacing
                            ? nil : .easeOut(duration: 0.12))
                        transaction.disablesAnimations = transaction.animation == nil
                        withTransaction(transaction) {
                            scrollPosition.scrollTo(id: visualPosition, anchor: .center)
                        }
                    }
                }
                .focusSection()
                .onMoveCommand { direction in
                    guard direction == .down, focusedPosition != nil else { return }
                    // The destination makes the single focus claim. Clearing
                    // this binding first would invite an intermediate repair.
                    onEnterFirstRow()
                }
            }
            .frame(height: Self.cardHeight)
        }
        .onChange(of: enterRequest, initial: true) { _, request in
            guard request > appliedEnterRequest else { return }
            appliedEnterRequest = request
            focusedPosition = visualPosition
        }
        .onChange(of: focusedPosition) { previous, position in
            alignmentAttempted = false
            // Moving off the card gives up its Play, as on a poster.
            stopWaitingToPlay()
            if (previous != nil) != (position != nil) { onFocusChange(position != nil) }
            if let position, position != visualPosition {
                automaticAdvanceInFlight = false
                pendingPosition = nil
                selectPosition(position)
            }
            completeInitialPresentationIfReady()
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            isOnScreen = visible
            if visible { completeInitialPresentationIfReady() }
        }
        .onDisappear {
            if ambience.sliding { ambience.sliding = false }
            isOnScreen = false
            stopWaitingToPlay()
            pauseCycle()
            onFocusChange(false)
            automaticAdvanceInFlight = false
            pendingPosition = nil
        }
        .onChange(of: homeIsOpen, initial: true) { _, open in
            // Only a page on the stack counts as the press having opened one;
            // backgrounding or the profile picker also close Home.
            if !open, holdsForSelection, !router.path.isEmpty { holdOpenedPage = true }
            if open {
                // Home is back as Back starts; the hold lasts until the flight
                // back has landed, so the carousel can't move under it. Home
                // back without a page keeps the two-second release.
                if holdsForSelection {
                    let delay = holdOpenedPage ? TVSpotlightLogoFlight.totalDuration + 0.1 : 2
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(delay))
                        if homeIsOpen, holdsForSelection {
                            holdsForSelection = false
                            holdOpenedPage = false
                        }
                    }
                }
                completeInitialPresentationIfReady()
            }
        }
        .task(id: holdsForSelection) {
            // Lets go if the press never opened a page.
            guard holdsForSelection else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if homeIsOpen, !holdOpenedPage { holdsForSelection = false }
        }
        .task(id: playingID) {
            // Until the player opens, or the wait for a series ends.
            guard let playingID else { return }
            repeat {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            } while TVSeriesPosterPlay.shared.waitingID == playingID
            self.playingID = nil
        }
        .onChange(of: canRotate, initial: true) { _, running in
            if running {
                if cycleResumedAt == nil { cycleResumedAt = Date() }
                revealPendingSlide()
            } else {
                pauseCycle()
            }
        }
        .onChange(of: ambience.recessed) { _, recessed in
            guard recessed else { return }
            cycleElapsed = 0
            cycleResumedAt = nil
        }
        .onChange(of: slides.map(\.id)) { _, ids in
            pendingPosition = nil
            readyPositions = readyPositions.filter { ids.contains($0.value) }
            // A refresh can put another title on the card.
            if let playingID, slides.isEmpty || slide(at: visualPosition).id != playingID { stopWaitingToPlay() }
        }
        // Slides can come from rows Home hides, so look up their series
        // backgrounds here as well as in the rows.
        .task(id: slides.map(\.id)) {
            await HomeSeriesBackdrops.shared.keepPrepared(slides.map(\.item))
        }
        .task(id: rotationKey) {
            guard canRotate else { return }
            let remaining = max(0, 6 - elapsedCycle(at: Date()))
            // Scrolling only recycles while focus is already on the new
            // card, and focus catches up after an automatic scroll ends, so
            // a focused Spotlight never recycled and stalled once it ran out
            // of rendered copies. Recycle while the carousel is still, well
            // clear of the focus update and the next scroll.
            let recycleDelay = min(1, remaining / 2)
            do { try await Task.sleep(for: .seconds(recycleDelay)) } catch { return }
            guard !Task.isCancelled else { return }
            updatePositionWindow(around: visualPosition, isIdle: true)
            do { try await Task.sleep(for: .seconds(remaining - recycleDelay)) } catch { return }
            guard !Task.isCancelled else { return }
            pendingPosition = visualPosition + 1
            revealPendingSlide()
        }
    }

    /// A small pill under each card's picture, at its bottom-right corner, that fills over the
    /// slide's six seconds, so it's clear the Spotlight moves on by itself.
    /// Cards before the current one show it full and cards after it show
    /// it empty, so moving forward the old card leaves full and the new one
    /// arrives empty.
    private func cycleProgressPill(at position: Int) -> some View {
        TVSpotlightCyclePill(
            isCurrent: position == visualPosition,
            restsFull: position < visualPosition,
            elapsed: cycleElapsed,
            resumedAt: cycleResumedAt
        )
    }

    /// Opens a card. Rotation stops at once, and a slide already on its way
    /// to the next card snaps back to the pressed one without animation, so
    /// the zoom leaves from and returns to the card that was chosen.
    private func selectCard(_ slide: TVHomeSpotlightSlide, at position: Int) {
        stopWaitingToPlay()
        holdsForSelection = true
        settle(on: position)
        onSelect(slide, position)
    }

    /// Play/Pause does what it does on the title's poster. The card holds
    /// still as it does for Select, and nothing drawn changes.
    private func playCard(_ slide: TVHomeSpotlightSlide, at position: Int) {
        let type = slide.item.type
        guard VividMediaType.isSeries(type) || VividMediaType.isDirectlyPlayable(type) else { return }
        playingID = slide.id
        settle(on: position)
        onPlay(slide) { selectCard(slide, at: position) }
    }

    private func stopWaitingToPlay() {
        guard let playingID else { return }
        TVSeriesPosterPlay.shared.cancel(playingID)
        self.playingID = nil
    }

    /// Keeps the carousel on the pressed card, back from a slide already on
    /// its way to the next one.
    private func settle(on position: Int) {
        pendingPosition = nil
        // The card gets its full six seconds once Home is back.
        cycleElapsed = 0
        cycleResumedAt = nil
        guard visualPosition != position else { return }
        automaticAdvanceInFlight = false
        selectPosition(position)
        var snap = Transaction(animation: nil)
        snap.disablesAnimations = true
        withTransaction(snap) {
            scrollPosition.scrollTo(id: position, anchor: .center)
        }
    }

    private func selectPosition(_ position: Int) {
        guard !slides.isEmpty, position != visualPosition else { return }
        let previousIndex = index
        alignmentAttempted = false
        visualPosition = position
        // The backdrop, shading and pill follow the card now on show: if
        // its picture or logo isn't in yet, they wait with it and come in
        // together, as on first opening Home.
        let ready = readyPositions[position] == slide(at: position).id
        if ambience.ready != ready { ambience.ready = ready }
        // The parent restores this exact native card after leaving the spotlight.
        onPositionChange(position)
        if index != previousIndex {
            cycleElapsed = 0
            cycleResumedAt = canRotate ? Date() : nil
        }
    }

    private func completeInitialPresentationIfReady() {
        guard homeIsOpen, isOnScreen, !initialCardPresented,
              centredPosition == visualPosition else { return }
        // Artwork readiness can precede initial placement when Home is cached.
        // It cannot consume any of the first card's six-second countdown.
        pendingPosition = nil
        cycleElapsed = 0
        cycleResumedAt = nil
        initialCardPresented = true
    }

    private func elapsedCycle(at date: Date) -> TimeInterval {
        cycleElapsed + (cycleResumedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    private func pauseCycle() {
        // Leaving for the rows starts the slide's time again, so it gets its
        // full six seconds when focus comes back.
        cycleElapsed = ambience.recessed ? 0 : elapsedCycle(at: Date())
        cycleResumedAt = nil
    }

    private func finishAutomaticAdvanceIfReady() {
        guard automaticAdvanceInFlight, !scrollIsMoving,
              centredPosition == visualPosition else { return }
        automaticAdvanceInFlight = false
        // Never steal focus from a shelf after an interrupted auto-advance.
        if focusedPosition != nil { focusedPosition = visualPosition }
    }

    private func revealPendingSlide() {
        guard canRotate, let position = pendingPosition, !slides.isEmpty,
              readyPositions[position] == slide(at: position).id else { return }
        pendingPosition = nil
        // Move the artwork first. Moving focus to an off-centre future
        // slide gives native Down the wrong horizontal origin.
        automaticAdvanceInFlight = true
        selectPosition(position)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) {
            scrollPosition.scrollTo(id: position, anchor: .center)
        }

    }
}

/// The Spotlight's countdown pill. One linear animation runs each stretch
/// of the wait, so nothing is recomputed per frame and the carousel isn't
/// invalidated while it fills.
private struct TVSpotlightCyclePill: View {
    let isCurrent: Bool
    let restsFull: Bool
    /// Time already counted before the current stretch.
    let elapsed: TimeInterval
    /// When the current stretch started; nil while rotation is paused.
    let resumedAt: Date?

    @State private var progress: Double = 0
    @State private var run = 0

    private static let width: CGFloat = 80
    private static let cycle: TimeInterval = 6

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.22))
            .overlay {
                // Moved, not resized, so the fill is a plain transform.
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .offset(x: -Self.width * (1 - progress))
            }
            .clipShape(Capsule())
            .frame(width: Self.width, height: 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: isCurrent, initial: true) { sync() }
            .onChange(of: restsFull) { sync() }
            .onChange(of: elapsed) { sync() }
            .onChange(of: resumedAt) { sync() }
    }

    /// Jumps to where the wait stands now, then runs the rest of it.
    private func sync() {
        run += 1
        let token = run
        let counted = isCurrent
            ? elapsed + (resumedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0)
            : (restsFull ? Self.cycle : 0)
        let current = min(1, max(0, counted / Self.cycle))
        var snap = Transaction(animation: nil)
        snap.disablesAnimations = true
        withTransaction(snap) { progress = current }
        guard isCurrent, resumedAt != nil, current < 1 else { return }
        // In its own update, so it animates from the snapped value.
        DispatchQueue.main.async {
            guard token == run else { return }
            withAnimation(.linear(duration: Self.cycle * (1 - current))) { progress = 1 }
        }
    }
}

/// A native button for the large hero card. The card draws its own outline.
private struct TVSpotlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Scroll measurements do not invalidate artwork or the Home view on each frame.
private final class TVSpotlightScrollGeometry {
    var offset: CGFloat = 0
    var cardStride: CGFloat = 1
}

#endif
