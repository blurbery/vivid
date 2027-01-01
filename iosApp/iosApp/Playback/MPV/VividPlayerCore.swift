// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(iOS) || os(tvOS)
import AVFoundation
import UIKit

/// The layer Lucid draws into, passed to mpv as `wid`. One per core.
final class VividSampleBufferLayer: AVSampleBufferDisplayLayer {}

/// Keeps the layer whose address mpv holds as `wid` alive until mpv is gone.
///
/// mpv stores only the address. Lucid's video output takes its own reference
/// when it is created, and mpv creates one on its own threads at file start
/// and after every `vid=auto`, until `mpv_terminate_destroy` returns.
/// `dispose` takes the surface down before that, so without this hold an
/// output created at that moment would use a freed layer.
///
/// `@unchecked Sendable`: the layer is stored once, never used, and cleared
/// once on main after the destroy step.
private final class VividHostLayerHold: @unchecked Sendable {
    private var layer: VividSampleBufferLayer?

    init(_ layer: VividSampleBufferLayer) {
        self.layer = layer
    }

    /// Lets go of the layer on main, where a layer's teardown belongs.
    func releaseOnMain() {
        DispatchQueue.main.async { self.layer = nil }
    }
}

/// The UIKit half of Vivid's Lucid bridge. It owns the video surface and
/// wires it to the engine, Match Content and EDR, external screens and the
/// app lifecycle.
///
/// The adapter calls it on main. Two things are not on main:
/// `preparesDisplayCriteriaEarly` is also read on the event queue, and
/// `deinit` disposes on whichever thread lets go of the core last, which
/// leaves the views to main (`onMain`).
///
/// Restates the base's `@unchecked Sendable`. Its own state is main only,
/// by convention, as the bridge spec's section 5.2 sets out.
class VividPlayerCore: VividPlayerCoreBase, @unchecked Sendable {
    final var isPipActive = false
    final var hdrEnabled: Bool { true }
    final var matchContentEnabled = true
    final var onEnterBackground: (() -> Void)?
    /// Never on an external screen, as other pictures are beside this one.
    final var staysOnDevice = false {
        didSet {
            #if os(iOS)
            guard isInitialised, staysOnDevice != oldValue else { return }
            if staysOnDevice {
                VividExternalDisplay.shared.detach(self)
                refreshPlacement()
            } else {
                VividExternalDisplay.shared.attach(self)
            }
            #endif
        }
    }

    final var sampleBufferDisplayLayer: VividSampleBufferLayer? { surface?.layer }

    private var surface: VividPlayerVideoSurface?
    /// The `wid` layer, held from `initialize` until mpv is destroyed.
    private var layerHold: VividHostLayerHold?
    private var lifecycle: VividPlayerLifecycleObserver?
    private var presentsVideo = false
    private var isInitialised = false

    deinit {
        dispose()
    }

    // MARK: Set-up and teardown

    /// A repeated call only remembers the new host view.
    final func initialize(in window: UIWindow, hostView: UIView) -> Bool {
        guard !isInitialised else {
            surface?.rememberHostView(hostView)
            return true
        }
        // The layer sits in its final parent before mpv exists, so Lucid's
        // video output always finds it there.
        let surface = VividPlayerVideoSurface(window: window, hostView: hostView)
        self.surface = surface
        guard let layer = surface.layer, startContext(wid: holdForWid(layer)) else {
            // A failed start leaves no context that could use the address.
            layerHold = nil
            surface.tearDown()
            return false
        }
        lifecycle = VividPlayerLifecycleObserver(
            window: window,
            didEnterBackground: { [weak self] in self?.didEnterBackground() },
            willEnterForeground: { [weak self] in self?.willEnterForeground() },
            didActivate: { [weak self] in self?.didActivate() },
            displaySwitch: { [weak self] started in
                self?.delegate?.onEvent(name: started ? "display-switch-started" : "display-switch-ended", data: nil)
            })
        #if os(iOS)
        if !staysOnDevice { VividExternalDisplay.shared.attach(self) }
        #endif
        isInitialised = true
        return true
    }

    /// The layer's address, for `wid`. mpv keeps only the address, so from
    /// here the core keeps the layer for it.
    private func holdForWid(_ layer: VividSampleBufferLayer) -> Int64 {
        layerHold = VividHostLayerHold(layer)
        return Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
    }

    /// Only the first call does anything, and only it calls `completion`, on
    /// the event queue once mpv is destroyed. Nothing here may capture the
    /// core, because `deinit` disposes too.
    final func dispose(preserveDisplayCriteria: Bool = false, completion: (@Sendable () -> Void)? = nil) {
        guard beginDisposal() else { return }
        let surface = surface
        #if os(tvOS)
        if !preserveDisplayCriteria {
            // The adapter lets go of the core as soon as this returns, so the
            // TV leaves the title's mode now, while the container is still in
            // its window.
            Self.onMain { VividPlayerDisplayCriteria.clear(in: surface?.displayWindow) }
        }
        #endif
        lifecycle?.stop()
        lifecycle = nil
        #if os(iOS)
        // Off main this is `deinit`, and the coordinator's weak reference to
        // the core is already gone.
        if Thread.isMainThread { VividExternalDisplay.shared.detach(self) }
        #endif
        // mpv can still create a video output from the layer's address until
        // the destroy step has run, so the layer is let go only after it. The
        // surface comes out of the view tree now, as before.
        let hold = layerHold
        layerHold = nil
        shutDownEngine {
            hold?.releaseOnMain()
            completion?()
        }
        Self.onMain { surface?.tearDown() }
        isInitialised = false
    }

    /// Now on main, which is where the adapter disposes. A core nobody
    /// disposed can be let go of on another thread, where UIKit crashes the
    /// app if a view is removed.
    private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    // MARK: Surface

    final func setVisible(_ visible: Bool) {
        guard let surface, surface.hasContainer else { return }
        presentsVideo = visible
        refreshPlacement()
        surface.showContainer(visible)
    }

    final func updateFrame(_ frame: CGRect? = nil) {
        guard surface?.updateGeometry() == true else { return }
        #if os(iOS)
        applyExtendedDynamicRange(signalPeak: displayCriteria.signalPeak)
        #endif
    }

    final func externalDisplayDidChange() {
        refreshPlacement()
    }

    /// Picture in Picture shows only the pictures, so on iOS subtitles are
    /// burned into them while it runs. Sent on every call; Apple TV has no
    /// Picture in Picture.
    final func setPipSubtitleCompositing(_ enabled: Bool) {
        #if os(iOS)
        setProperty("avfoundation-pip-composite-osd", value: enabled ? "yes" : "no")
        #endif
    }

    /// External screens take the video only while it is visible and Picture
    /// in Picture is not running; Picture in Picture shows the device's layer.
    private func refreshPlacement() {
        guard let surface, surface.hasContainer else { return }
        #if os(iOS)
        let externalTarget = presentsVideo && !isPipActive && !staysOnDevice ? VividExternalDisplay.shared.externalRootView : nil
        #else
        let externalTarget: UIView? = nil
        #endif
        surface.place(externalTarget: externalTarget, visible: presentsVideo)
        updateFrame()
    }

    // MARK: Display

    final override var preparesDisplayCriteriaEarly: Bool {
        #if os(tvOS)
        return matchContentEnabled
        #else
        return false
        #endif
    }

    final override func commitDisplayCriteria(_ request: VividPlayerDisplayCriteria.Request) -> Bool {
        VividPlayerDisplayCriteria.commit(request, matchContentEnabled: matchContentEnabled,
                                          window: surface?.displayWindow)
    }

    #if os(tvOS)
    /// Puts Match Content off while the picture doesn't fill the screen, or
    /// writes what the stream now asks for, once, with no reload.
    final func setDisplayMatchingDeferred(_ deferred: Bool) {
        displayCriteria.setDeferred(deferred)
        if !deferred { scheduleCachedDisplayApply() }
    }
    #endif

    final override func applyExtendedDynamicRange(signalPeak: Double) {
        #if os(iOS)
        VividPlayerDisplayCriteria.applyExtendedDynamicRange(to: surface?.layer, signalPeak: signalPeak)
        #endif
    }

    // MARK: App lifecycle

    private func didEnterBackground() {
        // First, so the adapter's hook sees the state before the bridge changes it.
        onEnterBackground?()
        isBackgrounded = true
        // Deselecting video tears down Lucid's video output; audio carries on.
        if !isPipActive { setProperty("vid", value: "no") }
    }

    private func willEnterForeground() {
        isBackgrounded = false
        if !isPipActive { setProperty("vid", value: "auto") }
    }

    /// iOS only. Also fires for returns that never reached the background,
    /// such as Control Centre or an alert.
    private func didActivate() {
        isBackgrounded = false
        guard !isPipActive else { return }
        setProperty("vid", value: "auto")
        refreshPlacement()
        #if os(iOS)
        surface?.recoverLayerIfNeeded()
        #endif
        applyExtendedDynamicRange(signalPeak: displayCriteria.signalPeak)
        // A seek keeps the current picture until the next is ready, so this
        // redraws a paused frame without a black flash.
        if pauseTracker.showsPaused { command(["seek", "0", "relative+exact"]) }
    }
}
#endif
