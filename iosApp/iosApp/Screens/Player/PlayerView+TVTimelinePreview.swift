#if os(tvOS)
import SwiftUI

/// The timeline preview a light touch on the Siri Remote shows over the
/// video, and its time display mode.
extension PlayerView {
    // MARK: Apple TV timeline preview

    func toggleTimeDisplayModeAnimated() {
        withAnimation(.easeOut(duration: VividTheme.fastDuration)) {
            timeReadout.toggle()
        }
    }

    func peekTouchBegan() {
        player.noteViewer()
        let mayPreview = player.isPlaying
            && !player.showControls
            && !player.isHUDPresented
            && !player.isHoldSeeking
        guard mayPreview else { return }

        peekHideTask?.cancel()
        peekHideTask = nil
        // A touch that lands while the preview is already up may switch the
        // time display when it lifts.
        touchMayToggleReadout = showsTimelinePeek
        withAnimation(.easeOut(duration: VividTheme.fastDuration)) {
            if !showsTimelinePeek {
                showsTimelinePeek = true
            }
        }
    }

    func peekTouchEnded() {
        guard showsTimelinePeek else { return }
        if touchMayToggleReadout {
            toggleTimeDisplayModeAnimated()
        }
        touchMayToggleReadout = false
        schedulePeekHide()
    }

    func peekTouchCancelled() {
        touchMayToggleReadout = false
        schedulePeekHide()
    }

    private func schedulePeekHide() {
        guard showsTimelinePeek else { return }
        peekHideTask?.cancel()
        peekHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                hidePeek()
            }
        }
    }

    func hidePeek(immediately: Bool = false) {
        peekHideTask?.cancel()
        peekHideTask = nil
        touchMayToggleReadout = false
        guard showsTimelinePeek else { return }
        guard !immediately else {
            // Handing over to the HUD with Select keeps the display mode.
            showsTimelinePeek = false
            return
        }
        withAnimation(.easeOut(duration: VividTheme.fastDuration)) {
            showsTimelinePeek = false
        }
        // The next light touch after a dismissed preview starts again in
        // duration mode.
        timeReadout = .elapsedRemaining
    }
}
#endif
