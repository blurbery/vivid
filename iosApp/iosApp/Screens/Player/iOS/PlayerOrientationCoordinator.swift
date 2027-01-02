#if os(iOS)
import CoreMotion
import ObjectiveC
import Observation
import UIKit

/// SwiftUI's app delegate. Here it only answers UIKit's question about the
/// allowed orientations, from the shared coordinator.
final class VividAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PlayerOrientationCoordinator.shared.supportedOrientations
    }
}

enum PlayerScreenOrientation: Equatable {
    case portrait
    case landscape

    init?(interfaceOrientation: UIInterfaceOrientation) {
        switch interfaceOrientation {
        case .landscapeLeft, .landscapeRight:
            self = .landscape
        case .portrait, .portraitUpsideDown:
            self = .portrait
        default:
            return nil
        }
    }

    var toggled: Self {
        switch self {
        case .portrait: .landscape
        case .landscape: .portrait
        }
    }

    var title: String {
        switch self {
        case .portrait: String(localized: "Portrait")
        case .landscape: String(localized: "Landscape")
        }
    }

    /// The accessibility label of the button that turns the screen to this
    /// orientation.
    var rotateAccessibilityLabel: String {
        switch self {
        case .portrait: String(localized: "Rotate to Portrait")
        case .landscape: String(localized: "Rotate to Landscape")
        }
    }

    var mask: UIInterfaceOrientationMask {
        switch self {
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }
}

/// The rotation lock for one player session. A lock holds the exact
/// orientation it was set in, landscape side included, and the rotate button
/// moves a lock instead of releasing it. A landscape lock is saved as
/// `player.orientation_mode`, so the next session opens locked as well,
/// except on the iPhone Duo, which neither saves the lock nor opens from it.
struct PlayerRotationState {
    private(set) var isPlayerActive = false
    private(set) var lockedOrientation: UIInterfaceOrientationMask? {
        didSet { isUprightForFailure = false }
    }
    /// Portrait only because the video failed before its first picture. Any
    /// other change to the lock, the viewer's own included, ends it.
    private(set) var isUprightForFailure = false

    var isLocked: Bool { lockedOrientation != nil }

    /// The saved mode for this state: unlocked is `rotateFreely` and a lock
    /// on either landscape side is `landscapeLocked`. A portrait lock has no
    /// saved form, so it leaves the setting alone.
    var persistedOrientationMode: PlayerOrientationMode? {
        switch lockedOrientation {
        case nil:
            .rotateFreely
        case let lock? where lock.isSubset(of: .landscape):
            .landscapeLocked
        default:
            nil
        }
    }

    mutating func activate(lockedOrientation: UIInterfaceOrientationMask? = nil) {
        isPlayerActive = true
        self.lockedOrientation = lockedOrientation
    }

    mutating func deactivate() {
        isPlayerActive = false
        lockedOrientation = nil
    }

    mutating func toggleLock(at orientation: UIInterfaceOrientationMask) {
        if !isPlayerActive { return }
        lockedOrientation = lockedOrientation == nil ? orientation : nil
    }

    /// Drops the lock without ending the session.
    mutating func releaseLock() {
        lockedOrientation = nil
    }

    mutating func manuallyRotate(to orientation: UIInterfaceOrientationMask) {
        if !isPlayerActive || !isLocked { return }
        lockedOrientation = orientation
    }

    /// Moves a landscape lock to portrait for a video that failed before its
    /// first picture. False when there was no landscape lock to move.
    mutating func stayUprightForFailure() -> Bool {
        guard isPlayerActive, let lock = lockedOrientation, lock.isSubset(of: .landscape) else { return false }
        lockedOrientation = .portrait
        isUprightForFailure = true
        return true
    }

    /// Puts the landscape lock back once a later try has a picture.
    mutating func pictureArrived(landscapeSide: UIInterfaceOrientationMask) {
        if isUprightForFailure { lockedOrientation = landscapeSide }
    }
}

/// Which orientations the iPhone and iPad app allows, during browsing and in
/// the player. Playback code doesn't know about it: the coordinator only sets
/// UIKit's orientation masks and, while the full-screen player is up, asks
/// the scene to turn. Main actor only: SwiftUI views, the app delegate and
/// main-queue callbacks are its only callers.
@MainActor
@Observable
final class PlayerOrientationCoordinator {
    static let shared = PlayerOrientationCoordinator()

    /// The orientations browsing starts with: portrait only on iPhone, and
    /// everything the Info.plist lists on iPad, so its split view and detail
    /// deck can turn. The iPhone Duo's inner screen turns too, but that's
    /// decided at runtime through `rotatesBrowsing`.
    static var appDefaultOrientations: UIInterfaceOrientationMask {
        browsingOrientations(isPad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    static func browsingOrientations(
        isPad: Bool,
        portraitPagePresented: Bool = false
    ) -> UIInterfaceOrientationMask {
        if portraitPagePresented || !isPad { return .portrait }
        return .allButUpsideDown
    }

    static func orientationMask(
        isPlayerActive: Bool, lockedOrientation: UIInterfaceOrientationMask? = nil,
        browsingOrientations: UIInterfaceOrientationMask = appDefaultOrientations
    ) -> UIInterfaceOrientationMask {
        // The Info.plist has to keep listing landscape for the video's sake;
        // pages outside the player are held to their own orientations here.
        // In the player, only the lock button limits turning with the device.
        isPlayerActive ? (lockedOrientation ?? .allButUpsideDown) : browsingOrientations
    }

    static func geometryMask(
        isPlayerActive: Bool, preferredOrientation: UIInterfaceOrientationMask?,
        lockedOrientation: UIInterfaceOrientationMask? = nil,
        browsingOrientations: UIInterfaceOrientationMask = appDefaultOrientations
    ) -> UIInterfaceOrientationMask {
        let permitted = orientationMask(
            isPlayerActive: isPlayerActive,
            lockedOrientation: lockedOrientation,
            browsingOrientations: browsingOrientations
        )
        guard let preferredOrientation else { return permitted }
        // A landscape request still queued when the video closes falls back
        // to what the page allows, so it can't turn the page.
        let overlap = preferredOrientation.intersection(permitted)
        return overlap.isEmpty ? permitted : overlap
    }

    /// Whether a change to the browsing orientations, from Search or Settings
    /// opening or closing or from the player closing, also asks the scene to
    /// turn. Not on the iPhone Duo: iOS keeps the last request and replays it
    /// after the next unfold, which pins the inner screen in portrait. There
    /// the orientations are only queried again, and iOS holds the cover
    /// screen in portrait by itself.
    static func browsingChangeRequestsGeometry(isDuo: Bool) -> Bool {
        !isDuo
    }

    /// Whether a player session opens locked to landscape. Never on the
    /// iPhone Duo: its player opens the way the device is held, so a video
    /// started on the cover screen in portrait stays portrait, and unfolding
    /// shows it on the inner screen the way that screen then faces.
    static func playerOpensLandscapeLocked(mode: PlayerOrientationMode, isDuo: Bool) -> Bool {
        mode.isLandscapeLocked && !isDuo
    }

    /// Whether the player asks the scene to turn when it opens, when the
    /// device turns and when its lock changes. Not on the iPhone Duo: iOS
    /// replays the last request after the next fold or unfold, which would
    /// hold the other screen the wrong way up. There the player only has the
    /// orientations queried again and iOS turns the screen with the device.
    static func playerFollowsDeviceWithGeometryRequests(isDuo: Bool) -> Bool {
        !isDuo
    }

    /// Whether the player has a rotate button. Not on the iPhone Duo, where
    /// the button could only work by asking the scene to turn. A request
    /// made on the cover screen held the inner screen that way after the
    /// next unfold, against the device, through closing the player, until
    /// the app was quit. The inner screen takes no requests at all (iOS
    /// reports its orientation mode as `alwaysAll`), so the button did
    /// nothing there and nothing sent there could undo the hold. The Duo's
    /// screens turn with the device.
    static func playerHasRotateButton(isDuo: Bool) -> Bool {
        !isDuo
    }

    /// The orientation gravity says the device is held in, or `nil` when it's
    /// lying flat, upside down or somewhere in between.
    static func physicalOrientation(gravityX x: Double, y: Double, z: Double) -> UIInterfaceOrientationMask? {
        guard [x, y, z].allSatisfy(\.isFinite), abs(z) < 0.85 else { return nil }
        let sideways = abs(x)
        let upright = abs(y)
        if sideways > 0.5, sideways > upright + 0.15 {
            return x > 0 ? .landscapeLeft : .landscapeRight
        }
        if y < -0.5, upright > sideways + 0.15 {
            return .portrait
        }
        return nil
    }

    private var rotationState = PlayerRotationState()
    private(set) var isPortraitPagePresented = false
    /// The iPhone Duo is half folded like a laptop under the player, which
    /// then stays portrait with the video on the top half.
    private(set) var isDuoTabletop = false
    private(set) var observedOrientation: PlayerScreenOrientation = .portrait

    private let motionManager = CMMotionManager()
    @ObservationIgnored private var motionSettling = MotionSettling()
    /// A retry got its first picture in the background and still has to turn.
    @ObservationIgnored private var turnsOnReturn = false
    @ObservationIgnored private var appStateObservers: [NSObjectProtocol] = []

    var isPlayerActive: Bool { rotationState.isPlayerActive }
    var isRotationLocked: Bool { rotationState.isLocked }

    /// iPad and the iPhone Duo's unfolded inner screen browse in every
    /// orientation. The Duo's cover screen stays portrait like any iPhone.
    var rotatesBrowsing: Bool {
        if UIDevice.current.userInterfaceIdiom == .pad { return true }
        guard PhoneDuo.isDuo else { return false }
        return liveScenes.contains { scene in
            PhoneDuo.isInnerScreen(scene.coordinateSpace.bounds.size)
        }
    }

    var supportedOrientations: UIInterfaceOrientationMask {
        if isPlayerActive, isDuoTabletop { return .portrait }
        return Self.orientationMask(
            isPlayerActive: isPlayerActive,
            lockedOrientation: rotationState.lockedOrientation,
            browsingOrientations: currentBrowsingOrientations
        )
    }

    var nextPlayerOrientation: PlayerScreenOrientation {
        observedOrientation.toggled
    }

    /// Whether the player's lock asks iOS to hold the scene's orientation.
    /// The iPhone Duo's inner screen ignores the supported orientations, as
    /// an iPad window does (iOS reports its orientation mode as `alwaysAll`),
    /// so a lock there has to go through
    /// `UIViewController.prefersInterfaceOrientationLocked`.
    ///
    /// Half folded counts as a lock too: the player holds portrait there,
    /// which only happens on the inner screen.
    static func prefersSceneOrientationLocked(
        isDuo: Bool, isPlayerActive: Bool, isLocked: Bool, isTabletop: Bool
    ) -> Bool {
        isDuo && isPlayerActive && (isLocked || isTabletop)
    }

    var prefersSceneOrientationLocked: Bool {
        Self.prefersSceneOrientationLocked(
            isDuo: PhoneDuo.isDuo, isPlayerActive: isPlayerActive,
            isLocked: isRotationLocked, isTabletop: isDuoTabletop
        )
    }

    private var currentBrowsingOrientations: UIInterfaceOrientationMask {
        Self.browsingOrientations(
            isPad: rotatesBrowsing,
            portraitPagePresented: isPortraitPagePresented
        )
    }

    private init() {
        let center = NotificationCenter.default
        // The SDK types these blocks as `@Sendable`, so they aren't main-actor
        // isolated, but `queue: .main` always runs them on the main thread.
        // `assumeIsolated` states that without adding a hop.
        appStateObservers.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.endMotionTracking() }
            }
        )
        appStateObservers.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.beginMotionTracking()
                    self?.turnAfterReturning()
                }
            }
        )
        if PhoneDuo.isDuo { answerOrientationLockPreference() }
    }

    /// Makes every view controller that doesn't override
    /// `prefersInterfaceOrientationLocked` answer with the player's lock.
    /// iOS asks a view controller for that preference and SwiftUI has no
    /// modifier for it; the player's view controllers are SwiftUI's own, so
    /// the only place to answer is `UIViewController`'s default getter. A
    /// view controller class that overrides the getter keeps its own answer,
    /// so if SwiftUI's hosting controllers ever do, this stops holding the
    /// inner screen. Installed on the iPhone Duo only, last in `init`.
    private func answerOrientationLockPreference() {
        guard #available(iOS 26, *) else { return }
        let getter = #selector(getter: UIViewController.prefersInterfaceOrientationLocked)
        guard let method = class_getInstanceMethod(UIViewController.self, getter) else { return }
        let answer: @convention(block) (UIViewController) -> Bool = { [weak self] _ in
            // UIKit reads view controller preferences on the main thread.
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { self?.prefersSceneOrientationLocked ?? false }
        }
        method_setImplementation(method, imp_implementationWithBlock(answer))
    }

    // MARK: - Player sessions

    /// The side `activatePlayer` is about to turn an upright iPhone to, for
    /// a picture that turns by itself first (Live). Nil when the screen stays
    /// as it is.
    var openingSide: UIInterfaceOrientationMask? {
        guard interfaceOrientation?.isPortrait == true, Self.playerOpensLandscapeLocked(
            mode: PlayerSettings.shared.playerOrientationMode, isDuo: PhoneDuo.isDuo
        ), UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        return landscapeSideToUse()
    }

    /// The side the screen lies on now, when closing the player will stand it
    /// up again: iPhone, and iPhone Duo's cover screen.
    var sideToStandUpFrom: UIInterfaceOrientationMask? {
        guard currentBrowsingOrientations == .portrait,
              let current = interfaceOrientation, current.isLandscape else { return nil }
        return current.exactMask
    }

    /// `side` is the one already asked for with `openingSide`, so the screen
    /// can't choose another in between.
    func activatePlayer(turningTo side: UIInterfaceOrientationMask? = nil) {
        refreshInterfaceOrientation()
        // `player.orientation_mode` is the saved lock. A landscape lock opens
        // the session locked to the preferred landscape side; rotate freely
        // opens it unlocked. The iPhone Duo always opens unlocked.
        let opensLocked = Self.playerOpensLandscapeLocked(
            mode: PlayerSettings.shared.playerOrientationMode,
            isDuo: PhoneDuo.isDuo
        )
        turnsOnReturn = false
        let savedLock = opensLocked ? side ?? landscapeSideToUse() : nil
        rotationState.activate(lockedOrientation: savedLock)
        guard requestsGeometryToFollowDevice else {
            invalidateAllScenes()
            return
        }
        beginMotionTracking()
        applyPolicy(preferring: savedLock ?? currentDeviceMask())
    }

    /// Live's multiview has a layout for each way up, so the screen follows the
    /// device there whatever lock full screen opens with. It stays as it is
    /// until the device is turned, and the saved lock is left alone.
    func followDevice() {
        refreshInterfaceOrientation()
        if isPlayerActive {
            rotationState.releaseLock()
        } else {
            turnsOnReturn = false
            rotationState.activate()
        }
        guard requestsGeometryToFollowDevice else {
            invalidateAllScenes()
            return
        }
        beginMotionTracking()
        applyPolicy(preferring: interfaceOrientation?.exactMask ?? currentDeviceMask())
    }

    /// The player's lock as it is now, which may not be the saved one.
    var currentLock: UIInterfaceOrientationMask? { rotationState.lockedOrientation }

    /// Puts back a lock `followDevice` released, now that what needed the
    /// screen to turn has gone.
    func restoreLock(_ lock: UIInterfaceOrientationMask) {
        guard isPlayerActive, currentLock == nil else { return }
        refreshInterfaceOrientation()
        rotationState.activate(lockedOrientation: lock)
        guard requestsGeometryToFollowDevice else {
            invalidateAllScenes()
            return
        }
        applyPolicy(preferring: lock)
    }

    func deactivatePlayer() {
        if !isPlayerActive { return }
        rotationState.deactivate()
        endMotionTracking()
        // The iPhone Duo replays a geometry request after its next unfold, so
        // there the orientations are only queried again: the cover screen
        // goes back to portrait and the inner screen keeps the video's way up.
        if !Self.browsingChangeRequestsGeometry(isDuo: PhoneDuo.isDuo) {
            UIView.performWithoutAnimation { invalidateAllScenes() }
            return
        }
        let browsing = currentBrowsingOrientations
        let preferred: UIInterfaceOrientationMask = browsing.contains(.portrait) ? .portrait : browsing
        // iPhone snaps back to portrait without the rotation animation.
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        guard isPhone else {
            applyPolicy(preferring: preferred)
            return
        }
        UIView.performWithoutAnimation { applyPolicy(preferring: preferred) }
    }

    /// Search and settings open as full-window pages. Callers pass
    /// `!rotatesBrowsing`, so the pages stay portrait on iPhone and turn on
    /// iPad and the Duo's inner screen. An active player takes priority;
    /// closing it puts this policy back before the page shows again.
    ///
    /// On the Duo the orientations are only queried again. A portrait
    /// request made for a page on the cover screen would be replayed after
    /// the next unfold and pin the inner screen in portrait, even once the
    /// page has closed.
    func setPortraitPagePresented(_ isPresented: Bool) {
        guard isPresented != isPortraitPagePresented else { return }
        isPortraitPagePresented = isPresented
        if isPlayerActive { return }
        if !Self.browsingChangeRequestsGeometry(isDuo: PhoneDuo.isDuo) {
            invalidateAllScenes()
            return
        }
        applyPolicy(preferring: isPresented ? .portrait : currentBrowsingOrientations)
    }

    /// Folding or unfolding the iPhone Duo moves the scene to the other
    /// screen, under the player too. The orientations are only queried again: iOS turns the cover
    /// screen to portrait by itself and the inner screen follows the device.
    /// A geometry request here would be replayed after the next unfold and
    /// pin the inner screen in portrait.
    func duoScreenDidChange(portraitPagePresented: Bool) {
        guard PhoneDuo.isDuo else { return }
        isPortraitPagePresented = portraitPagePresented
        // Under the player a lock belongs to the screen it was set on, so a
        // fold releases it and the video comes up the way the other screen
        // faces: landscape after opening from portrait, and portrait again
        // after closing.
        if isPlayerActive { rotationState.releaseLock() }
        invalidateAllScenes()
    }

    /// Queries the orientations again only, for the same reason as a fold.
    func setDuoTabletop(_ isTabletop: Bool) {
        guard PhoneDuo.isDuo, isTabletop != isDuoTabletop else { return }
        isDuoTabletop = isTabletop
        invalidateAllScenes()
    }

    /// The video failed before its first picture. iOS holds the landscape turn
    /// asked for in `activatePlayer` until the player has finished opening, so
    /// one that fails at once would show its message upright and then flip it
    /// on its side. This takes the turn back. A screen that has already turned
    /// stays as it is. The iPhone Duo and iPad never turn for the player.
    func playbackFailedBeforePicture() {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              requestsGeometryToFollowDevice,
              interfaceOrientation?.isPortrait == true,
              rotationState.stayUprightForFailure() else { return }
        UIView.performWithoutAnimation { applyPolicy(preferring: .portrait) }
    }

    /// The player's first picture. Turns to landscape if an earlier failure
    /// kept the screen upright; otherwise the turn was made on opening.
    func firstPictureArrived() {
        guard rotationState.isUprightForFailure else { return }
        // No scene can turn while the app is in the background, so a retry
        // that works there turns when the viewer comes back.
        guard !liveScenes.isEmpty else {
            turnsOnReturn = true
            return
        }
        let side = landscapeSideToUse()
        rotationState.pictureArrived(landscapeSide: side)
        applyPolicy(preferring: side)
    }

    private func turnAfterReturning() {
        guard turnsOnReturn else { return }
        turnsOnReturn = false
        firstPictureArrived()
    }

    func refreshInterfaceOrientation() {
        if let shown = interfaceOrientation.flatMap(PlayerScreenOrientation.init(interfaceOrientation:)) {
            observedOrientation = shown
        }
    }

    /// The rotate button. It reads the real interface orientation on every
    /// tap, works whether or not the lock is on, and never touches the
    /// video session. The iPhone Duo has no rotate button.
    func togglePlayerOrientation() {
        if !isPlayerActive || !Self.playerHasRotateButton(isDuo: PhoneDuo.isDuo) { return }
        refreshInterfaceOrientation()
        let target: UIInterfaceOrientationMask =
            nextPlayerOrientation == .landscape ? landscapeSideToUse() : .portrait
        rotationState.manuallyRotate(to: target)
        motionSettling.lastSettled = sampledPhysicalOrientation
        saveRotationLock()
        applyPolicy(preferring: target)
    }

    func toggleRotationLock() {
        if !isPlayerActive { return }
        refreshInterfaceOrientation()
        let lockAt = interfaceOrientation?.exactMask ?? observedOrientation.mask
        rotationState.toggleLock(at: lockAt)
        saveRotationLock()
        // The lock holds the orientation the screen already has, so the Duo
        // needs no request for it.
        guard requestsGeometryToFollowDevice else {
            invalidateAllScenes()
            return
        }
        applyPolicy(preferring: rotationState.lockedOrientation ?? currentDeviceMask())
    }

    private var requestsGeometryToFollowDevice: Bool {
        Self.playerFollowsDeviceWithGeometryRequests(isDuo: PhoneDuo.isDuo)
    }

    /// Writes the lock back to `player.orientation_mode`, so it outlasts the
    /// session and matches Android and the settings contract. Not on the
    /// iPhone Duo.
    private func saveRotationLock() {
        // The Duo's player never opens from the saved lock, so it doesn't
        // change it for the other devices either.
        if PhoneDuo.isDuo { return }
        guard let wanted = rotationState.persistedOrientationMode else { return }
        if PlayerSettings.shared.playerOrientationMode != wanted {
            PlayerSettings.shared.setPlayerOrientationMode(wanted)
        }
    }

    // MARK: - Motion

    private var sampledPhysicalOrientation: UIInterfaceOrientationMask? {
        guard let gravity = motionManager.deviceMotion?.gravity else { return nil }
        return Self.physicalOrientation(gravityX: gravity.x, y: gravity.y, z: gravity.z)
    }

    private func beginMotionTracking() {
        guard isPlayerActive,
              requestsGeometryToFollowDevice,
              motionManager.isDeviceMotionAvailable,
              !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 0.2
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion, self.isPlayerActive else { return }
            self.handleMotion(motion)
        }
    }

    private func handleMotion(_ motion: CMDeviceMotion) {
        let gravity = motion.gravity
        let physical = Self.physicalOrientation(gravityX: gravity.x, y: gravity.y, z: gravity.z)
        guard let settled = motionSettling.settle(on: physical, at: motion.timestamp) else { return }
        // A settled turn still waits for an unlocked, flat-screen player in
        // the foreground that isn't already showing that way.
        guard !isRotationLocked,
              !isDuoTabletop,
              UIApplication.shared.applicationState == .active,
              interfaceOrientation?.exactMask != settled else { return }
        applyPolicy(preferring: settled)
    }

    private func endMotionTracking() {
        motionManager.stopDeviceMotionUpdates()
        motionSettling.reset()
    }

    // MARK: - Applying the policy

    private func applyPolicy(preferring preferred: UIInterfaceOrientationMask) {
        if Thread.isMainThread {
            commitPolicy(preferring: preferred)
            return
        }
        DispatchQueue.main.async { [weak coordinator = self] in
            coordinator?.commitPolicy(preferring: preferred)
        }
    }

    private func commitPolicy(preferring preferred: UIInterfaceOrientationMask) {
        let scenes = liveScenes
        for scene in scenes {
            invalidateOrientations(in: scene)
        }
        let mask = Self.geometryMask(
            isPlayerActive: isPlayerActive,
            preferredOrientation: preferred,
            lockedOrientation: rotationState.lockedOrientation,
            browsingOrientations: currentBrowsingOrientations
        )
        guard let target = scenes.first else { return }
        // The handler only runs when the request fails: read back where the
        // screen ended up and have the scene query the orientations again.
        // UIKit doesn't say which thread it calls the handler on.
        target.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { @Sendable [weak self, weak target] _ in
            Task { @MainActor in
                guard let self, let target else { return }
                self.geometryRequestFailed(in: target)
            }
        }
    }

    private func geometryRequestFailed(in scene: UIWindowScene) {
        refreshInterfaceOrientation()
        invalidateOrientations(in: scene)
    }

    private func invalidateAllScenes() {
        for scene in liveScenes {
            invalidateOrientations(in: scene)
        }
    }

    private func invalidateOrientations(in scene: UIWindowScene) {
        for root in scene.windows.compactMap(\.rootViewController) {
            invalidateOrientations(from: root)
        }
    }

    /// Asks a controller, and everything it shows, to read the supported
    /// orientations again.
    private func invalidateOrientations(from controller: UIViewController) {
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        if PhoneDuo.isDuo, #available(iOS 26, *) {
            controller.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        }
        (controller as? UINavigationController)?.visibleViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
        (controller as? UITabBarController)?.selectedViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
        if let presented = controller.presentedViewController {
            invalidateOrientations(from: presented)
        }
        for child in controller.children {
            invalidateOrientations(from: child)
        }
    }

    // MARK: - Reading the screen and device

    /// Window scenes in the foreground, active or not.
    private var liveScenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { scene -> UIWindowScene? in
            guard let windowScene = scene as? UIWindowScene else { return nil }
            switch windowScene.activationState {
            case .foregroundActive, .foregroundInactive:
                return windowScene
            default:
                return nil
            }
        }
    }

    private var interfaceOrientation: UIInterfaceOrientation? {
        liveScenes
            .map { $0.effectiveGeometry.interfaceOrientation }
            .first { $0 != .unknown }
    }

    /// The landscape side to use: the screen's own when it's already
    /// landscape, otherwise the side the device is turned to, otherwise
    /// landscape right.
    private func landscapeSideToUse() -> UIInterfaceOrientationMask {
        if let current = interfaceOrientation, current.isLandscape, let exact = current.exactMask {
            return exact
        }
        if let deviceSide = UIDevice.current.orientation.matchingInterfaceMask, deviceSide != .portrait {
            return deviceSide
        }
        return .landscapeRight
    }

    private func currentDeviceMask() -> UIInterfaceOrientationMask {
        if motionManager.isDeviceMotionAvailable {
            return sampledPhysicalOrientation
                ?? interfaceOrientation?.exactMask
                ?? observedOrientation.mask
        }
        return UIDevice.current.orientation.matchingInterfaceMask
            ?? interfaceOrientation?.exactMask
            ?? .portrait
    }
}

/// Waits for the device to hold a new physical orientation before it counts,
/// and lets each settled orientation through only once.
private struct MotionSettling {
    private var candidate: UIInterfaceOrientationMask?
    private var candidateSince: TimeInterval = 0
    /// The last orientation let through. The rotate button also sets it, so
    /// motion doesn't turn the screen straight back.
    var lastSettled: UIInterfaceOrientationMask?

    /// Feeds one sample. Returns the orientation once it has held for 0.35
    /// seconds, if it isn't the one let through last.
    mutating func settle(
        on orientation: UIInterfaceOrientationMask?,
        at time: TimeInterval
    ) -> UIInterfaceOrientationMask? {
        guard let orientation else {
            candidate = nil
            return nil
        }
        guard candidate == orientation else {
            candidate = orientation
            candidateSince = time
            return nil
        }
        guard time - candidateSince >= 0.35, lastSettled != orientation else { return nil }
        lastSettled = orientation
        return orientation
    }

    mutating func reset() {
        candidate = nil
        lastSettled = nil
    }
}

private extension UIInterfaceOrientation {
    /// The mask holding just this orientation, for the three the player uses.
    var exactMask: UIInterfaceOrientationMask? {
        switch self {
        case .portrait: .portrait
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }
}

private extension UIDeviceOrientation {
    /// The interface orientation mask that shows upright for this device
    /// orientation. The landscape sides are swapped, because the device's
    /// left is the interface's right.
    var matchingInterfaceMask: UIInterfaceOrientationMask? {
        switch self {
        case .portrait: .portrait
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        default: nil
        }
    }
}
#endif
