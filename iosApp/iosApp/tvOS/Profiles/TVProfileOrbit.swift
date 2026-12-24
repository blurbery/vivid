#if os(tvOS) || os(iOS)
import ImageIO
import SwiftUI

/// Who's watching's profiles, on a shallow arc that turns to bring the
/// chosen one into the centre. With three or more places the arc wraps
/// around, so there are profiles on both sides. On Apple TV the whole arc is
/// one focus target: Left and Right turn it, centre opens the profile in the
/// middle and holding picks that profile up to arrange it. On iPhone and
/// iPad a swipe turns it, a tap on a profile to the side brings it to the
/// centre, a tap on the centre opens it, and holding the centre profile
/// picks it up.
struct TVProfileOrbit: View {
    /// The arc's sizes: Apple TV's own, or ones fitted to a touch screen.
    var metrics = TVProfileOrbitMetrics.tv
    /// Opens a profile's settings, or Add Profile's.
    let onNavigate: (TVAccountRoute) -> Void
    /// The profile in the centre; nil on Add Profile.
    let onSelectionChange: (TVSavedAccount?) -> Void

    @State private var store = TVSavedAccountStore.shared
    @State private var profileStore = CurrentProfileStore.shared
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @FocusState private var isFocused: Bool
    @State private var hasRequestedInitialFocus = false
    #else
    /// The finger on the arc, from touching down to lifting.
    @State private var touch: OrbitTouch?
    @State private var holdTask: Task<Void, Never>?
    /// How far the profile picked up has followed the finger.
    @State private var heldOffset: CGSize = .zero
    /// Where the arc's centre is on the page, for telling which profile a
    /// tap landed on.
    @State private var ringFrame: CGRect = .zero
    /// Where the centre profile's name and server are drawn, which a tap
    /// opens too even when a long name runs wider than the picture.
    @State private var captionFrame: CGRect = .zero
    @GestureState private var isTouching = false
    #endif
    /// How far the arc has turned, in places. It keeps counting past the
    /// ends when the arc wraps, so a turn always takes the short way.
    @State private var rotation: Double = 0
    @State private var selectedID: String?
    @State private var pinAccount: TVSavedAccount?
    @State private var movingID: String?
    @State private var draftOrder: [String] = []
    /// The main colour of each profile's picture, for the glow, by
    /// ``TVProfileOrbitPlace/glowKey``.
    @State private var glowColours: [String: Color] = [:]
    /// The glow's colour, kept while it fades out on Add Profile.
    @State private var glowColour: Color?

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        touchBody
        #endif
    }

    #if os(tvOS)
    private var tvBody: some View {
        upkeep(tvArc)
            .fullScreenCover(item: $pinAccount) { account in
                SavedAccountPINEntry(account: account) { pinAccount = nil }
            }
    }

    private var tvArc: some View {
        VStack(spacing: metrics.captionGap) {
            Button(action: activate) {
                TVProfileOrbitRing(
                    places: places,
                    rotation: rotation,
                    centreID: movingID,
                    showsFocus: isFocused,
                    isArranging: movingID != nil,
                    metrics: metrics
                )
                .background { glow }
            }
            .buttonStyle(.vividFlat)
            .focusEffectDisabled()
            .focused($isFocused)
            .onMoveCommand { direction in
                switch direction {
                case .left: move(-1)
                case .right: move(1)
                default: break
                }
            }
            .onExitCommand(perform: movingID == nil ? nil : { cancelArrangement() })
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in beginArrangement() })
            .accessibilityLabel(spokenLabel)
            .accessibilityHint(movingID == nil
                ? Text("Move left or right to choose a profile.")
                : Text("Move left or right, then press centre to drop and save."))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(1)
                case .decrement: move(-1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Arrange Profiles") { beginArrangement() }

            caption
        }
        .disabled(store.busy || pinAccount != nil)
        .task {
            await profileStore.refresh(force: true)
            await store.captureCurrent()
        }
        .task(id: canTakeInitialFocus) {
            guard canTakeInitialFocus, !hasRequestedInitialFocus else { return }
            // Enabling the arc and removing the splash must reach the native
            // view tree before it is given focus.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled, canTakeInitialFocus, !hasRequestedInitialFocus else { return }
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if focused { hasRequestedInitialFocus = true }
        }
    }
    #endif

    /// What both platforms keep up while the page shows: the chosen profile
    /// through changes from iCloud, the glow's colours, the iCloud sync and
    /// the error alert.
    private func upkeep(_ content: some View) -> some View {
        content
            .onChange(of: places.map(\.id)) { _, ids in placesChanged(ids) }
            .onAppear { reportSelection() }
            // The centred profile's colour first. Turning the arc runs it
            // again, which retries a picture that couldn't be read before.
            .task(id: [selectedPlace?.glowKey ?? ""] + places.map(\.glowKey)) {
                await loadGlowColours()
            }
            .task(id: scenePhase == .active && movingID == nil) {
                guard scenePhase == .active, movingID == nil else { return }
                while !Task.isCancelled {
                    await VividCloudAccountSync.shared.synchronize(router: router)
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cancelArrangement() }
            }
            .onDisappear { cancelArrangement() }
            .alert("Profile", isPresented: Binding(
                get: { store.error != nil }, set: { if !$0 { store.error = nil } }
            )) {
                Button("OK", role: .cancel) { store.error = nil }
            } message: { Text(store.error ?? "") }
    }

    private func placesChanged(_ ids: [String]) {
        guard movingID == nil else { return }
        // Profiles arriving or leaving through iCloud keep the chosen one in
        // the centre.
        let index = selectedID.flatMap { ids.firstIndex(of: $0) } ?? min(selectedIndex, max(ids.count - 1, 0))
        rotation = Double(index)
        reportSelection()
    }

    private func loadGlowColours() async {
        let centre = selectedPlace.map { [$0] } ?? []
        // The centre first, and only once: a picture that can't load has no
        // colour, so a second place would ask for it again.
        let others = places.filter { $0.id != centre.first?.id }
        for place in centre + others where glowColours[place.glowKey] == nil {
            if let colour = await TVProfileGlow.colour(for: place) { glowColours[place.glowKey] = colour }
            if Task.isCancelled { return }
        }
    }

    // MARK: Places

    private var accounts: [TVSavedAccount] {
        guard movingID != nil else { return store.accounts }
        let ids = VividCloudPreferencePolicy.ordered(store.accounts.map(\.id), preferred: draftOrder)
        let byID = Dictionary(uniqueKeysWithValues: store.accounts.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    private var places: [TVProfileOrbitPlace] {
        var places = accounts.map { account in
            TVProfileOrbitPlace(
                id: account.id, name: account.displayName, account: account,
                profile: displayedProfile(account), avatarURL: avatarURL(account)
            )
        }
        if store.canAddAccount {
            places.append(TVProfileOrbitPlace(
                id: TVProfileOrbitPlace.addID, name: String(localized: "Add Profile"),
                account: nil, profile: nil, avatarURL: nil
            ))
        }
        return places
    }

    private var selectedIndex: Int {
        let count = places.count
        guard count > 0 else { return 0 }
        if let movingID, let index = places.firstIndex(where: { $0.id == movingID }) { return index }
        return ((Int(rotation.rounded()) % count) + count) % count
    }

    private var selectedPlace: TVProfileOrbitPlace? {
        let places = places
        return places.indices.contains(selectedIndex) ? places[selectedIndex] : nil
    }

    /// The others moving past the profile being arranged.
    private var shuffle: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    private var turn: Animation? {
        reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.18)
    }

    private func reportSelection() {
        let place = selectedPlace
        selectedID = place?.id
        onSelectionChange(place?.account)
    }

    // MARK: Glow

    /// A soft light in the centred profile's colour, drawn on the avatar
    /// so it stays centred behind it, and adding light to the posters
    /// rather than tinting them. Add Profile has none; the glow fades out
    /// in the colour it had.
    private var glow: some View {
        let place = selectedPlace
        let colour = place.flatMap { place in
            place.account.map { glowColours[place.glowKey] ?? TVProfileGlow.fallback(for: $0) }
        }
        let shown = colour ?? glowColour ?? .clear
        let size = metrics.avatarSize
        return RadialGradient(
            stops: [
                .init(color: shown.opacity(0.6), location: 0),
                .init(color: shown.opacity(0.22), location: 0.45),
                .init(color: .clear, location: 1)
            ],
            center: .center, startRadius: size * 0.3, endRadius: size * 2
        )
        .frame(width: size * 4, height: size * 4)
        .opacity(colour == nil ? 0 : 1)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.6), value: colour)
        .onChange(of: colour, initial: true) { _, colour in
            if let colour { glowColour = colour }
        }
    }

    // MARK: Caption

    /// The chosen profile's name and server, large under the arc.
    private var caption: some View {
        let place = selectedPlace
        return VStack(spacing: metrics.captionSpacing) {
            Text(verbatim: place?.name ?? " ")
                .font(.system(size: metrics.captionNameSize, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                #if os(iOS)
                .minimumScaleFactor(0.7)
                #endif
            Text(verbatim: captionDetail(place))
                .font(.system(size: metrics.captionDetailSize))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.middle)
                #if os(iOS)
                .minimumScaleFactor(0.8)
                #endif
        }
        #if os(iOS)
        // The text's own bounds, before the frame widens them.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { captionFrame = $0 }
        #endif
        .frame(maxWidth: metrics.captionWidth)
        // The wall is brightest behind the arc, so the text carries its
        // own shade.
        .shadow(color: .black.opacity(0.7), radius: metrics.shadow)
        .id(place?.id)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: place?.id)
        .accessibilityHidden(true)
    }

    private func captionDetail(_ place: TVProfileOrbitPlace?) -> String {
        guard let account = place?.account else { return " " }
        let server = account.serverName ?? account.defaultServerLabel
        #if os(tvOS)
        if movingID != nil { return String(localized: "Move left or right, then press centre to drop and save.") }
        #endif
        if account.requiresLogin { return "\(server) · \(String(localized: "Signed out"))" }
        return server
    }

    private var spokenLabel: Text {
        guard let place = selectedPlace else { return Text("Who’s watching?") }
        guard let account = place.account else { return Text(verbatim: place.name) }
        let name = account.displayName
        let server = account.serverName ?? account.defaultServerLabel
        #if os(tvOS)
        if movingID != nil { return Text("Move \(name). Move left or right, then press centre to drop and save.") }
        #endif
        if account.requiresLogin { return Text("\(name), signed out, \(server)") }
        return Text("\(name), \(server)")
    }

    // MARK: Actions

    #if os(tvOS)
    private var canTakeInitialFocus: Bool {
        isEnabled && scenePhase == .active && !store.busy && !store.showsAnimation
            && store.error == nil && pinAccount == nil && movingID == nil && !places.isEmpty
    }
    #endif

    private func move(_ step: Int) {
        if let movingID {
            withAnimation(shuffle) {
                draftOrder = VividCloudPreferencePolicy.moving(draftOrder, id: movingID, by: step)
            }
            return
        }
        let count = places.count
        guard count > 1 else { return }
        let target: Double
        if count >= TVProfileOrbitArc.wrapCount {
            target = rotation.rounded() + Double(step)
        } else {
            target = Double(min(max(selectedIndex + step, 0), count - 1))
        }
        guard target != rotation else { return }
        withAnimation(turn) { rotation = target }
        reportSelection()
    }

    private func activate() {
        if movingID != nil {
            _ = store.saveAccountOrder(draftOrder)
            endArrangement()
            return
        }
        guard let place = selectedPlace else { return }
        guard let account = place.account else {
            onNavigate(.editor(nil))
            return
        }
        if store.needsLogin(account) {
            onNavigate(.editor(account.id))
        } else if store.hasPIN(account.id) {
            pinAccount = account
        } else {
            Task { await store.select(account, router: router) }
        }
    }

    private func beginArrangement() {
        guard movingID == nil, !store.busy, store.accounts.count > 1,
              let account = selectedPlace?.account else { return }
        draftOrder = store.accounts.map(\.id)
        movingID = account.id
    }

    private func cancelArrangement() {
        guard movingID != nil else { return }
        withAnimation(shuffle) { draftOrder = store.accounts.map(\.id) }
        endArrangement()
    }

    /// Leaves arranging with the moved profile still in the centre.
    private func endArrangement() {
        guard let id = movingID else { return }
        let order = store.accounts.map(\.id)
        movingID = nil
        draftOrder = []
        rotation = Double(order.firstIndex(of: id) ?? 0)
        reportSelection()
    }

    // MARK: Touch

    #if os(iOS)
    nonisolated private static let space = "vivid.profileOrbit"

    /// A finger on the page: where the arc stood when it came down, whether
    /// it has started turning the arc, and how many places it has carried
    /// the profile picked up.
    private struct OrbitTouch {
        let base: Double
        var isTurning = false
        var steps = 0
        /// The order when the profile was picked up. Each step counts from
        /// it, so an order that iCloud sync brings in mid-hold can't change
        /// where the held profile lands.
        var origin: [String]?
    }

    private var touchBody: some View {
        upkeep(touchArc)
            .sheet(item: $pinAccount) { account in
                SavedAccountPINEntry(account: account) { pinAccount = nil }
            }
    }

    private var touchArc: some View {
        VStack(spacing: metrics.captionGap) {
            TVProfileOrbitRing(
                places: places,
                rotation: rotation,
                centreID: movingID,
                showsFocus: true,
                isArranging: movingID != nil,
                metrics: metrics,
                heldOffset: heldOffset,
                heldScale: movingID != nil && !reduceMotion ? 1.06 : 1
            )
            .background { glow }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { ringFrame = $0 }

            caption
        }
        // A swipe anywhere on the page turns the arc.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(arcGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate() }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Move earlier") { moveSelected(by: -1) }
        .accessibilityAction(named: "Move later") { moveSelected(by: 1) }
        .disabled(store.busy || pinAccount != nil)
        .task { await store.captureCurrent() }
        .onChange(of: isTouching) { _, active in
            // A touch the system takes away never reports its end.
            guard !active else { return }
            Task { @MainActor in abandonTouch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { abandonTouch() }
        }
        // Outside the gesture, which measures the touch in it.
        .coordinateSpace(.named(Self.space))
    }

    /// One gesture reads the whole touch, so a tap, a swipe and a hold
    /// never compete: lifting without moving is a tap, moving first turns
    /// the arc, and resting on the centre profile picks it up.
    private var arcGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { touchChanged($0) }
            .onEnded { touchEnded($0) }
    }

    private var arc: TVProfileOrbitArc {
        TVProfileOrbitArc(count: places.count, metrics: metrics)
    }

    private func touchChanged(_ value: DragGesture.Value) {
        if touch == nil {
            guard !store.busy, pinAccount == nil, movingID == nil else { return }
            touch = OrbitTouch(base: rotation)
            holdTask?.cancel()
            holdTask = nil
            if let place = place(at: value.startLocation), place.account != nil, place.id == selectedPlace?.id,
               store.accounts.count > 1 {
                holdTask = Task {
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard let touch, !touch.isTurning, movingID == nil else { return }
                    beginArrangement()
                    if movingID != nil {
                        self.touch?.origin = draftOrder
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                }
            }
        }
        guard var current = touch else { return }
        let moved = value.translation
        if let movingID {
            // Each step along the arc carries the held profile one place,
            // as Left and Right do on Apple TV.
            let stepWidth = max(48, metrics.firstPlace * 0.6)
            let steps = Int((moved.width / stepWidth).rounded())
            if steps != current.steps {
                current.steps = steps
                // From the order at pickup, dropping profiles that have
                // since gone and adding any new ones at the end.
                let ids = store.accounts.map(\.id)
                var order = current.origin.map { origin in
                    origin.filter(ids.contains) + ids.filter { !origin.contains($0) }
                } ?? ids
                for _ in 0..<abs(steps) {
                    order = VividCloudPreferencePolicy.moving(order, id: movingID, by: steps < 0 ? -1 : 1)
                }
                withAnimation(shuffle) { draftOrder = order }
            }
            let limit = metrics.avatarSize * 0.5
            heldOffset = CGSize(
                width: min(max(moved.width * 0.25, -limit), limit),
                height: min(max(moved.height * 0.35, -limit), limit)
            )
        } else {
            if !current.isTurning, hypot(moved.width, moved.height) > 10 {
                current.isTurning = true
                holdTask?.cancel()
                holdTask = nil
            }
            if current.isTurning {
                rotation = bounded(current.base - Double(moved.width / metrics.firstPlace))
                if selectedPlace?.id != selectedID { reportSelection() }
            }
        }
        touch = current
    }

    private func touchEnded(_ value: DragGesture.Value) {
        holdTask?.cancel()
        holdTask = nil
        guard let current = touch else { return }
        touch = nil
        if movingID != nil {
            // Let go well above or below the arc and the order stays as it was.
            if abs(value.location.y - ringFrame.midY) > metrics.avatarSize * 1.5 {
                cancelArrangement()
            } else {
                if draftOrder != store.accounts.map(\.id) { _ = store.saveAccountOrder(draftOrder) }
                endArrangement()
            }
            withAnimation(shuffle) { heldOffset = .zero }
        } else if current.isTurning {
            settle(from: current.base, predicted: value.predictedEndTranslation.width)
        } else if let place = place(at: value.location) {
            if place.id == selectedPlace?.id {
                activate()
            } else if let index = places.firstIndex(of: place) {
                move(Int(arc.offset(of: index, from: rotation).rounded()))
            }
        }
    }

    /// Ends a touch that was interrupted: a profile picked up goes back,
    /// and an arc left between two places turns to the nearer one.
    private func abandonTouch() {
        holdTask?.cancel()
        holdTask = nil
        if heldOffset != .zero { withAnimation(shuffle) { heldOffset = .zero } }
        guard let current = touch else { return }
        touch = nil
        if movingID != nil {
            cancelArrangement()
        } else if current.isTurning {
            settle(from: current.base, predicted: 0)
        }
    }

    /// Lets the arc be pulled a little past its ends when it doesn't wrap.
    private func bounded(_ turn: Double) -> Double {
        let count = places.count
        guard count < TVProfileOrbitArc.wrapCount else { return turn }
        return min(max(turn, -0.35), Double(max(count - 1, 0)) + 0.35)
    }

    /// Turns the arc to the place it was let go nearest, or one further in
    /// the direction of a flick.
    private func settle(from base: Double, predicted: CGFloat) {
        let count = places.count
        let nearest = rotation.rounded()
        var target = predicted == 0 ? nearest : (base - Double(predicted / metrics.firstPlace)).rounded()
        target = min(max(target, nearest - 1), nearest + 1)
        if count < TVProfileOrbitArc.wrapCount {
            target = min(max(target, 0), Double(max(count - 1, 0)))
        }
        withAnimation(turn) { rotation = target }
        reportSelection()
    }

    /// The place drawn under a point on the page: its picture, the name
    /// under it, or for the centre profile the caption.
    private func place(at point: CGPoint) -> TVProfileOrbitPlace? {
        let places = places
        let arc = arc
        let centre = movingID.flatMap { id in places.firstIndex { $0.id == id } }.map(Double.init) ?? rotation
        var found: (place: TVProfileOrbitPlace, distance: Double)?
        for (index, place) in places.enumerated() {
            let offset = arc.offset(of: index, from: centre)
            let distance = abs(offset)
            guard arc.opacity(at: distance) > 0.2 else { continue }
            let scale = CGFloat(arc.scale(at: distance))
            let position = arc.position(at: offset)
            let half = max(22, metrics.avatarSize * scale / 2)
            let below = distance < 0.5
                ? metrics.ringGap + metrics.captionGap + (metrics.captionNameSize + metrics.captionDetailSize) * 1.3
                : (metrics.nameGap + metrics.nameSize * 1.3) * scale
            let frame = CGRect(
                x: ringFrame.midX + position.x - half, y: ringFrame.midY + position.y - half,
                width: half * 2, height: half * 2 + below
            ).insetBy(dx: -8, dy: -8)
            // A long name under the centre profile can run wider than the
            // picture, so the caption's own bounds count as well.
            let onCaption = distance < 0.5 && captionFrame.insetBy(dx: -8, dy: -8).contains(point)
            if frame.contains(point) || onCaption, found.map({ distance < $0.distance }) ?? true {
                found = (place, distance)
            }
        }
        return found?.place
    }

    /// VoiceOver's Move earlier and Move later, for the profile in the
    /// centre.
    private func moveSelected(by step: Int) {
        guard movingID == nil, !store.busy, let account = selectedPlace?.account else { return }
        let ids = store.accounts.map(\.id)
        let moved = VividCloudPreferencePolicy.moving(ids, id: account.id, by: step)
        guard moved != ids, store.saveAccountOrder(moved) else { return }
        rotation = Double(store.accounts.firstIndex { $0.id == account.id } ?? 0)
        reportSelection()
    }
    #endif

    // MARK: Avatars

    private func displayedProfile(_ account: TVSavedAccount) -> UserProfile? {
        if store.isCurrent(account), let profile = profileStore.profile,
           profile.id == AuthService.shared.profileId { return profile }
        return account.profile
    }

    private func avatarURL(_ account: TVSavedAccount) -> String? {
        guard let raw = displayedProfile(account)?.avatarImageUrl else { return nil }
        if raw.hasPrefix("/"), let server = ServerRegistry.shared.route(forServerID: account.serverID) {
            return server + raw
        }
        return raw
    }
}

/// One place on the arc: a saved profile, or Add Profile.
struct TVProfileOrbitPlace: Identifiable, Equatable {
    static let addID = "vivid.add-profile"

    let id: String
    let name: String
    let account: TVSavedAccount?
    let profile: UserProfile?
    let avatarURL: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.account == rhs.account && lhs.avatarURL == rhs.avatarURL
    }

    /// Tells the glow's colours apart: a new picture, from its image URL or
    /// an image stored as the avatar, takes a new colour. So does signing
    /// out, after which the picture's last copy is no longer used.
    var glowKey: String {
        [id, avatarURL ?? "", profile?.avatarEmoji ?? "", account?.requiresLogin == true ? "signed-out" : ""]
            .joined(separator: "|")
    }

    /// A steady colour of the profile's own, for the glow of a profile
    /// whose picture gives none, from 0 to 1.
    static func hue(for account: TVSavedAccount) -> Double {
        let total = account.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }
        return Double(total) / 360
    }
}

/// The arc's sizes. Apple TV's are fixed; iPhone and iPad fit theirs to the
/// page with ``touch(in:)``.
struct TVProfileOrbitMetrics: Equatable {
    /// The centre profile's picture.
    var avatarSize: CGFloat = 210
    /// A place sits `spacing × d − tighten × d²` points from the centre, `d`
    /// places along, and `drop × d²` points lower.
    var spacing: CGFloat = 365
    var tighten: CGFloat = 35
    var drop: CGFloat = 22
    /// How many places from the centre the arc reaches before it has faded
    /// to nothing.
    var reach: Double = 3.5
    var ringWidth: CGFloat = 5
    var ringGap: CGFloat = 12
    var plusSize: CGFloat = 84
    /// The names under the profiles to the sides, before their scale.
    var nameSize: CGFloat = 36
    var nameGap: CGFloat = 18
    /// A name's width, in avatars.
    var nameWidth: CGFloat = 1.5
    /// How far the centre profile rises and falls.
    var float: CGFloat = 7
    var shadow: CGFloat = 14
    var captionGap: CGFloat = 26
    var captionNameSize: CGFloat = 54
    var captionDetailSize: CGFloat = 26
    var captionSpacing: CGFloat = 8
    var captionWidth: CGFloat = 1200

    static let tv = TVProfileOrbitMetrics()

    /// How far the first place to either side sits from the centre.
    var firstPlace: CGFloat { spacing - tighten }

    /// The height of the arc with the centre profile's caption under it.
    var height: CGFloat {
        avatarSize + ringGap * 2 + captionGap + captionNameSize * 1.2 + captionSpacing + captionDetailSize * 1.2
    }

    #if os(iOS)
    /// Apple TV's arc scaled to a page this size. The centre picture takes
    /// about a third of the page's width or height, whichever is tighter.
    /// Where the page is wide enough the places keep Apple TV's spacing and
    /// the arc shows as many to each side as fit whole; on a narrow page the
    /// first place to each side is drawn in to the edge and the rest wait
    /// off screen.
    static func touch(in page: CGSize) -> TVProfileOrbitMetrics {
        let avatar = min(180, max(96, min(page.width * 0.34, page.height * 0.3))).rounded()
        let scale = avatar / 210
        var metrics = TVProfileOrbitMetrics()
        metrics.avatarSize = avatar
        metrics.drop = 22 * scale
        metrics.ringWidth = max(3, 5 * scale)
        metrics.ringGap = max(8, 12 * scale)
        metrics.plusSize = 84 * scale
        metrics.nameSize = max(22, 36 * scale)
        metrics.nameGap = 18 * scale
        metrics.float = max(4, 7 * scale)
        metrics.shadow = max(8, 14 * scale)
        metrics.captionGap = max(14, 26 * scale)
        metrics.captionNameSize = max(26, 54 * scale)
        metrics.captionDetailSize = max(14, 26 * scale)
        metrics.captionSpacing = max(4, 8 * scale)
        metrics.captionWidth = max(120, min(1200 * scale, page.width - 32))

        let edge = page.width / 2 - 8
        var whole = 0
        for place in 1...3 {
            let distance = CGFloat(place)
            let centre = (365 * distance - 35 * distance * distance) * scale
            let half = avatar * metrics.nameWidth * CGFloat(TVProfileOrbitArc.scale(at: Double(place))) / 2
            guard centre + half <= edge else { break }
            whole = place
        }
        if whole > 0 {
            metrics.spacing = 365 * scale
            metrics.tighten = 35 * scale
            metrics.reach = Double(whole) + 0.5
        } else {
            metrics.nameWidth = 1.3
            let sideScale = CGFloat(TVProfileOrbitArc.scale(at: 1))
            // Never closer than touching the centre profile's ring.
            let closest = avatar / 2 + metrics.ringGap + avatar * sideScale / 2
            let first = max(closest, edge - avatar * metrics.nameWidth * sideScale / 2)
            metrics.spacing = first * 365 / 330
            metrics.tighten = first * 35 / 330
            metrics.reach = 1.5
        }
        return metrics
    }
    #endif
}

/// Where the arc puts each place for a given turn.
struct TVProfileOrbitArc {
    /// From this many places the arc wraps around.
    static let wrapCount = 3

    let count: Int
    let metrics: TVProfileOrbitMetrics

    var wraps: Bool { count >= Self.wrapCount }

    /// How many places a profile sits from the centre, negative to the left.
    func offset(of index: Int, from centre: Double) -> Double {
        let raw = Double(index) - centre
        guard wraps else { return raw }
        let count = Double(count)
        return raw - count * (raw / count).rounded()
    }

    static func scale(at distance: Double) -> Double {
        max(0.4, 1 - 0.45 * min(distance, 1) - 0.07 * max(0, distance - 1))
    }

    func scale(at distance: Double) -> Double { Self.scale(at: distance) }

    /// Where a place's picture is centred, from the centre of the arc.
    func position(at offset: Double) -> CGPoint {
        let distance = CGFloat(abs(offset))
        return CGPoint(
            x: (offset < 0 ? -1 : 1) * (metrics.spacing * distance - metrics.tighten * distance * distance),
            y: metrics.drop * distance * distance
        )
    }

    /// Fades with distance, and to nothing at the far side of a wrapping
    /// arc, where a place crosses from one end to the other.
    func opacity(at distance: Double) -> Double {
        var value = max(0.3, 1 - 0.22 * distance) * min(1, max(0, (metrics.reach - distance) / 0.5))
        if wraps {
            value *= min(1, max(0, (Double(count) / 2 - distance) / 0.5))
        }
        return value
    }
}

/// Draws the arc for a given turn. The turn is animatable, so every place
/// follows the curve on its way round rather than cutting straight across.
struct TVProfileOrbitRing: View, Animatable {
    let places: [TVProfileOrbitPlace]
    var rotation: Double
    /// While arranging, the profile held in the centre whatever the turn.
    let centreID: String?
    let showsFocus: Bool
    let isArranging: Bool
    var metrics = TVProfileOrbitMetrics.tv
    /// On iPhone and iPad, how far the profile held in the centre has
    /// followed the finger, and how much it is lifted.
    var heldOffset: CGSize = .zero
    var heldScale: CGFloat = 1

    nonisolated var animatableData: Double {
        get { rotation }
        set { rotation = newValue }
    }

    var body: some View {
        let centre = centreID.flatMap { id in places.firstIndex { $0.id == id } }.map(Double.init) ?? rotation
        let arc = TVProfileOrbitArc(count: places.count, metrics: metrics)
        ZStack {
            ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                let offset = arc.offset(of: index, from: centre)
                let distance = abs(offset)
                let position = arc.position(at: offset)
                let isHeld = place.id == centreID
                TVProfileOrbitAvatar(
                    place: place,
                    isCentre: distance < 0.5,
                    showsFocus: showsFocus && distance < 0.5,
                    isArranging: isArranging,
                    labelOpacity: min(1, distance),
                    metrics: metrics
                )
                .scaleEffect(CGFloat(arc.scale(at: distance)) * (isHeld ? heldScale : 1))
                .offset(
                    x: position.x + (isHeld ? heldOffset.width : 0),
                    y: position.y + (isHeld ? heldOffset.height : 0)
                )
                .opacity(arc.opacity(at: distance))
                .zIndex(10 - distance)
            }
        }
        .frame(maxWidth: .infinity)
        // The centre avatar and its focus ring; the names hang below.
        .frame(height: metrics.avatarSize + metrics.ringGap * 2)
    }
}

/// A profile's avatar on the arc with its name underneath. The one in the
/// centre floats, wears the focus ring and leaves its name to the caption.
private struct TVProfileOrbitAvatar: View {
    let place: TVProfileOrbitPlace
    let isCentre: Bool
    let showsFocus: Bool
    let isArranging: Bool
    let labelOpacity: Double
    let metrics: TVProfileOrbitMetrics

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRising = false

    private var size: CGFloat { metrics.avatarSize }
    private var floats: Bool { isCentre && !isArranging && !reduceMotion }

    var body: some View {
        avatar
            .overlay {
                Circle().strokeBorder(.white, lineWidth: metrics.ringWidth)
                    .padding(-metrics.ringGap)
                    .opacity(showsFocus ? 1 : 0)
            }
            // Only the float rides the repeating animation. Applied to the
            // whole avatar, a size change (the iPhone page measuring itself,
            // turning or folding) would repeat forever too, and the ring
            // would keep shrinking and growing.
            .animation(
                floats ? .easeInOut(duration: 2.4).repeatForever(autoreverses: true) : .easeOut(duration: 0.3)
            ) { content in
                content.offset(y: floats ? (isRising ? -metrics.float : metrics.float) : 0)
            }
            .modifier(ProfileArrangeWobble(active: isArranging && !isCentre))
            // The name hangs under the avatar without taking room, so the
            // centre avatar's caption can sit right beneath it.
            .overlay(alignment: .top) {
                Text(verbatim: place.name)
                    .font(.system(size: metrics.nameSize, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(width: size * metrics.nameWidth)
                    .shadow(color: .black.opacity(0.7), radius: metrics.shadow)
                    .opacity(labelOpacity)
                    .offset(y: size + metrics.nameGap)
            }
        .onChange(of: floats, initial: true) { _, floats in isRising = floats }
        #if os(iOS)
        // A page that turns or folds changes how far the profile floats,
        // which would leave it still; this sets it floating again.
        .onChange(of: metrics.float) {
            guard floats else { return }
            isRising = false
            Task { @MainActor in
                // After the still profile has been drawn.
                try? await Task.sleep(for: .milliseconds(50))
                isRising = floats
            }
        }
        #endif
    }

    @ViewBuilder
    private var avatar: some View {
        if let account = place.account {
            ProfileAvatarView(
                avatar: place.profile?.avatarEmoji,
                imageUrl: place.avatarURL, name: account.displayName, size: size,
                cacheScope: place.profile.map {
                    VividCacheScope.key(serverID: account.serverID, accountID: account.userID, profileID: String($0.id))
                },
                keepsLastPicture: !account.requiresLogin
            )
        } else {
            Image(systemName: "plus")
                .font(.system(size: metrics.plusSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.white.opacity(0.14), in: Circle())
        }
    }
}

/// The glow's colour for a profile: the main colour of its picture, lifted
/// to a bright light, or a steady colour of its own when it has an emoji or
/// initial instead.
enum TVProfileGlow {
    static func fallback(for account: TVSavedAccount) -> Color {
        Color(hue: TVProfileOrbitPlace.hue(for: account), saturation: 0.6, brightness: 0.9)
    }

    /// Reads the picture the avatar already loaded; nil without one.
    static func colour(for place: TVProfileOrbitPlace) async -> Color? {
        guard let account = place.account else { return nil }
        let avatar = place.profile?.avatarEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = ProfileAvatarResolver.serverResolvedImageURL(place.avatarURL)
            ?? (ProfileAvatarResolver.isImage(avatar) ? ProfileAvatarResolver.imageURL(for: avatar) : nil)
        guard let raw, let url = URL(string: raw) else { return nil }
        let scope = place.profile.map {
            VividCacheScope.key(serverID: account.serverID, accountID: account.userID, profileID: String($0.id))
        } ?? VividCacheScope.artwork
        var request = VividImageRequest(url: url, cacheScope: scope)
        // As the avatar asks, so the glow matches the picture shown.
        request.keepsLastCopy = !account.requiresLogin
        guard let data = try? await VividImagePipeline.shared.data(for: request) else { return nil }
        return await Task.detached(priority: .utility) { () -> Color? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 48
                  ] as CFDictionary),
                  let tint = HeroBackdropPalette.dominantTint(of: thumbnail) else { return nil }
            return bright(tint)
        }.value
    }

    /// The sampled colour is dimmed for gradients, so this keeps its hue
    /// and raises it to a light. A picture with little colour glows white.
    private static func bright(_ tint: Color) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(tint).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        guard saturation > 0.15 else { return Color(white: 0.85) }
        return Color(hue: hue, saturation: min(max(saturation, 0.45), 0.8), brightness: 0.95)
    }
}
#endif
