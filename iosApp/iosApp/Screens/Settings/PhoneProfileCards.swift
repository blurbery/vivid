#if os(iOS)
import SwiftUI

private struct WallKey: Hashable {
    let account: TVSavedAccount?
    /// A Vivid PIN set while the page is up hides the profile's posters.
    let isLocked: Bool
    let revision: Int
}

/// Who's watching: the saved profiles on this device, shown at launch when
/// the app is asked to choose one. It is Apple TV's page fitted to a touch
/// screen: the profiles on an arc over a drifting wall of the centred
/// profile's library posters.
struct PhoneSavedProfilesScreen: View {
    @State private var store = TVSavedAccountStore.shared
    @State private var editor: EditorTarget?
    @State private var posters = TVPosterWallSet.empty
    @State private var postersGeneration = 0
    @State private var hasLoadedWall = false
    @State private var wall = TVPosterWallStore.revision
    /// The profile in the centre of the arc, whose posters the wall shows;
    /// nil on Add Profile, which keeps the wall it finds.
    @State private var wallAccountID: String?
    /// Read from the saved profiles each time, so a profile filled in or
    /// given a PIN after it reached the centre is the one the wall uses.
    private var wallAccount: TVSavedAccount? {
        wallAccountID.flatMap { id in store.accounts.first { $0.id == id } }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { page in
                let metrics = TVProfileOrbitMetrics.touch(in: page.size)
                // The arc and the centred profile's name sit in the middle
                // of the page, with the title and footer laid over the edges.
                TVProfileOrbit(metrics: metrics) { route in
                    if case .editor(let id) = route { editor = EditorTarget(accountID: id) }
                } onSelectionChange: { account in
                    wallAccountID = account?.id
                }
                .overlay(alignment: .top) {
                    Text("Who’s watching?")
                        .font(.system(size: Self.titleSize(metrics), weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.7), radius: metrics.shadow)
                        .padding(.top, Self.titlePadding(metrics, page: page.size))
                        .accessibilityAddTraits(.isHeader)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    VividCopyrightFooter()
                        .padding(.bottom, Self.footerPadding(metrics, page: page.size))
                        .allowsHitTesting(false)
                }
            }
            // On the Duo the page is centred on the whole screen, not beside
            // the status strip.
            .onDuo { $0.ignoresSafeArea(.container, edges: .horizontal) }
            .background { TVPosterWall(posters: posters.images, generation: postersGeneration) }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $editor) { target in
                AccountEditor(accountID: target.accountID)
            }
        }
        // Again when posters are saved while the page is up.
        .task(id: WallKey(
            account: wallAccount, isLocked: wallAccount.map { store.hasPIN($0.id) } ?? false, revision: wall.value
        )) {
            guard let account = wallAccount else { return }
            if hasLoadedWall {
                // Waits for the arc to settle, so turning past several
                // profiles shuffles the wall once.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            // A load overtaken by a newer one doesn't replace its wall.
            let loaded = await TVPosterWallStore.posters(for: account)
            guard !Task.isCancelled else { return }
            hasLoadedWall = true
            guard loaded != posters else { return }
            posters = loaded
            postersGeneration += 1
        }
    }

    // The title and footer keep Apple TV's places, scaled, and move closer
    // to the edges on a short page so they never meet the arc.

    private static func titleSize(_ metrics: TVProfileOrbitMetrics) -> CGFloat {
        min(32, max(22, 36 * metrics.avatarSize / 210))
    }

    private static func titlePadding(_ metrics: TVProfileOrbitMetrics, page: CGSize) -> CGFloat {
        let free = (page.height - metrics.height) / 2 - metrics.float
        let room = free - titleSize(metrics) * 1.25
        return max(4, min(84 * metrics.avatarSize / 210, room / 2))
    }

    private static func footerPadding(_ metrics: TVProfileOrbitMetrics, page: CGSize) -> CGFloat {
        let free = (page.height - metrics.height) / 2 - metrics.float
        return max(4, min(40 * metrics.avatarSize / 210, (free - 24) / 2))
    }
}

/// Unused since `SavedAccountPINEntry` took over. Kept for now, to be removed.
struct PhoneSavedAccountPINSheet: View {
    let account: TVSavedAccount
    let onClose: () -> Void

    @State private var store = TVSavedAccountStore.shared
    @State private var pin = ""
    @State private var pinError: String?
    @FocusState private var focusedField: Field?
    @Environment(AppRouter.self) private var router

    private enum Field: Hashable {
        case pin
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AuroraTextField(
                        label: "PIN",
                        text: $pin,
                        focus: $focusedField,
                        equals: .pin,
                        isSecure: true,
                        keyboard: .number
                    )
                    if let pinError {
                        AuroraErrorLabel(pinError)
                    }
                    Button("Unlock") { unlock() }
                        .buttonStyle(AuroraPrimaryButtonStyle())
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(account.displayName)
            .toolbar {
                VividSheetCloseItem {
                    pin = ""
                    onClose()
                }
            }
        }
        .vividGlassSheet()
    }

    private func unlock() {
        let router = router
        if store.unlock(account.id, pin: pin) {
            pin = ""
            onClose()
            Task { await store.select(account, router: router) }
        } else {
            pinError = store.error ?? String(localized: "Incorrect PIN")
            pin = ""
        }
    }
}

extension PhoneSavedProfilesScreen {
    /// The account editor to push: an existing account, or a new one.
    struct EditorTarget: Hashable {
        let accountID: String?
    }

    /// The saved profiles as cards. Tapping one switches to it, or opens it
    /// for editing when it's signed out or already in use.
    /// Cards can be held and dragged into a new order.
    struct AccountCards: View {
        enum Layout {
            case settings
            case strip
        }

        let layout: Layout
        let openEditor: (String?) -> Void

        @State private var store = TVSavedAccountStore.shared
        @State private var drag: CardDrag?
        @State private var dragEndedAt: Date?
        @State private var frames: [String: CGRect] = [:]
        @State private var settingsRowWidth: CGFloat = 0
        @State private var pinAccount: TVSavedAccount?
        @GestureState private var isGesturing = false
        @Environment(AppRouter.self) private var router
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        nonisolated private static let space = "vivid.accountCards"

        private struct CardDrag {
            let id: String
            let startFrame: CGRect
            var translation: CGSize = .zero
            var order: [String]
            var lastTarget: String?
        }

        private struct SyncTrigger: Equatable {
            let isActive: Bool
            let isDragging: Bool
        }

        private let avatarSize: CGFloat = 72
        private let tileSpacing: CGFloat = 8

        /// Accounts in the order being dragged, or as saved.
        private var accounts: [TVSavedAccount] {
            guard let drag else { return store.accounts }
            return drag.order.compactMap { id in store.accounts.first { $0.id == id } }
        }

        var body: some View {
            VStack(alignment: .trailing, spacing: 8) {
                arrangement
            }
            .disabled(store.busy)
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) { draggedCopy }
            .task { await store.captureCurrent() }
            .task(id: SyncTrigger(isActive: scenePhase == .active, isDragging: drag != nil)) {
                guard scenePhase == .active, drag == nil else { return }
                while !Task.isCancelled {
                    await VividCloudAccountSync.shared.synchronize(router: router)
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { endDrag(saving: false) }
            }
            .onChange(of: isGesturing) { _, active in
                // A drag the system cancels never reports its end.
                guard !active else { return }
                Task { @MainActor in if drag != nil { endDrag(saving: false) } }
            }
            .onDisappear { endDrag(saving: false) }
            .alert("Profile", isPresented: errorShown) {
                Button("OK", role: .cancel) { store.error = nil }
            } message: {
                Text(store.error ?? "")
            }
            .sheet(item: $pinAccount) { account in
                SavedAccountPINEntry(account: account) { pinAccount = nil }
            }
        }

        private var errorShown: Binding<Bool> {
            Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
        }

        // MARK: Layouts

        @ViewBuilder
        private var arrangement: some View {
            switch layout {
            case .strip:
                strip
            case .settings where UIDevice.current.userInterfaceIdiom == .pad:
                centredSettingsGrid
            case .settings:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 112), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(accounts) { card($0) }
                    if store.canAddAccount { addTile }
                }
            }
        }

        /// On iPad the Settings cards sit as one centred group, sized as the
        /// adaptive grid would size them: as many 72-point columns as fit,
        /// each grown to share the row, up to 112.
        private var centredSettingsGrid: some View {
            let count = accounts.count + (store.canAddAccount ? 1 : 0)
            let fitting = max(1, Int((settingsRowWidth + 12) / (72 + 12)))
            let width = min(112, (settingsRowWidth - 12 * CGFloat(fitting - 1)) / CGFloat(fitting))
            let columns = settingsRowWidth > 0
                ? Array(repeating: GridItem(.fixed(max(72, width)), spacing: 12, alignment: .top),
                        count: max(1, min(count, fitting)))
                : [GridItem(.adaptive(minimum: 72, maximum: 112), spacing: 12, alignment: .top)]
            return LazyVGrid(columns: columns, alignment: .center, spacing: 16) {
                ForEach(accounts) { card($0) }
                if store.canAddAccount { addTile }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { settingsRowWidth = $0 }
        }

        private var strip: some View {
            VStack(spacing: 10) {
                ForEach(accounts) { account in
                    let current = isCurrent(account)
                    Button { tap(account) } label: {
                        avatar(account, size: 36)
                            .overlay {
                                if current { Circle().strokeBorder(.white, lineWidth: 2) }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(current ? Text("\(account.displayName), current account") : Text(account.displayName))
                }
                if store.canAddAccount {
                    Button { openEditor(nil) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.12), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add Profile")
                }
            }
            .padding(.vertical, 7)
            .frame(width: 50)
            .vividGlass(in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1).allowsHitTesting(false))
        }

        // MARK: Cards

        private func card(_ account: TVSavedAccount) -> some View {
            Button { tap(account) } label: {
                tile(account)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .opacity(drag?.id == account.id ? 0 : 1)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[account.id] = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Hold and drag onto another profile to reorder. Release to save.")
            .accessibilityAction(named: "Move earlier") { move(account.id, by: -1) }
            .accessibilityAction(named: "Move later") { move(account.id, by: 1) }
            .simultaneousGesture(reorderGesture(for: account))
        }

        private func tile(_ account: TVSavedAccount) -> some View {
            let current = isCurrent(account)
            return VStack(spacing: tileSpacing) {
                avatar(account, size: avatarSize)
                    .overlay {
                        if current { Circle().strokeBorder(.white, lineWidth: 3) }
                    }
                    .accessibilityLabel(current ? Text("Current account") : Text(account.displayName))
                VStack(spacing: 4) {
                    Text(account.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(account.serverName ?? account.defaultServerLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if store.needsLogin(account) {
                        Text("Signed out")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }

        private var addTile: some View {
            Button { openEditor(nil) } label: {
                VStack(spacing: tileSpacing) {
                    Image(systemName: "plus")
                        .font(.system(size: 32))
                        .frame(width: avatarSize, height: avatarSize)
                        .background(.white.opacity(0.12), in: Circle())
                    Text("Add Profile")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }

        private func avatar(_ account: TVSavedAccount, size: CGFloat) -> some View {
            let profile = account.profile
            return ProfileAvatarView(avatar: profile?.avatarEmoji, imageUrl: imageURL(for: account),
                                     name: account.displayName, size: size,
                                     cacheScope: profile.map {
                                         VividCacheScope.key(serverID: account.serverID, accountID: account.userID, profileID: $0.id)
                                     })
        }

        /// A server-relative image path is joined to the address in use for
        /// the account's server.
        private func imageURL(for account: TVSavedAccount) -> String? {
            guard let url = account.profile?.avatarImageUrl else { return nil }
            guard url.hasPrefix("/"), let server = ServerRegistry.shared.route(forServerID: account.serverID) else { return url }
            let base = server.hasSuffix("/") ? String(server.dropLast()) : server
            return base + url
        }

        private func isCurrent(_ account: TVSavedAccount) -> Bool {
            account.id == store.activeID
                && !account.requiresLogin
                && AuthService.shared.isLoggedIn
                && account.serverID == ServerRegistry.shared.activeServerId
        }

        // MARK: Selecting

        private func tap(_ account: TVSavedAccount) {
            guard drag == nil, !store.busy else { return }
            if let ended = dragEndedAt, Date().timeIntervalSince(ended) < 0.2 { return }
            if store.needsLogin(account) || account.id == store.activeID {
                openEditor(account.id)
            } else if store.hasPIN(account.id) {
                pinAccount = account
            } else {
                Task { await store.select(account, router: router) }
            }
        }

        // MARK: Reordering

        private func move(_ id: String, by offset: Int) {
            let ids = store.accounts.map(\.id)
            let moved = VividCloudPreferencePolicy.moving(ids, id: id, by: offset)
            if moved != ids { store.saveAccountOrder(moved) }
        }

        private func reorderGesture(for account: TVSavedAccount) -> some Gesture {
            LongPressGesture(minimumDuration: 0.35)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
                .updating($isGesturing) { _, state, _ in state = true }
                .onChanged { value in
                    guard case .second(true, let moved?) = value else { return }
                    dragChanged(account, moved)
                }
                .onEnded { value in
                    guard case .second(true, let moved?) = value else { return }
                    endDrag(saving: frames.values.contains { $0.insetBy(dx: -6, dy: -6).contains(moved.location) })
                }
        }

        private var cardAnimation: Animation? {
            reduceMotion ? nil : .easeInOut(duration: 0.18)
        }

        private func dragChanged(_ account: TVSavedAccount, _ value: DragGesture.Value) {
            if drag == nil {
                guard !store.busy, store.accounts.count > 1, let frame = frames[account.id] else { return }
                drag = CardDrag(id: account.id, startFrame: frame, order: store.accounts.map(\.id))
            }
            guard var current = drag, current.id == account.id else { return }
            current.translation = value.translation
            if let last = current.lastTarget,
               frames[last]?.insetBy(dx: -6, dy: -6).contains(value.location) == true {
                drag = current
                return
            }
            let target = frames.first { id, frame in
                id != current.id && frame.insetBy(dx: -6, dy: -6).contains(value.location)
            }?.key
            guard let target, let to = current.order.firstIndex(of: target),
                  let from = current.order.firstIndex(of: current.id) else {
                drag = current
                return
            }
            current.order.remove(at: from)
            current.order.insert(current.id, at: to)
            current.lastTarget = target
            withAnimation(cardAnimation) { drag = current }
        }

        private func endDrag(saving: Bool) {
            guard let finished = drag else { return }
            if saving { store.saveAccountOrder(finished.order) }
            dragEndedAt = Date()
            withAnimation(cardAnimation) { drag = nil }
        }

        @ViewBuilder
        private var draggedCopy: some View {
            if let drag, let account = store.accounts.first(where: { $0.id == drag.id }) {
                tile(account)
                    .foregroundStyle(.white)
                    .frame(width: drag.startFrame.width, height: drag.startFrame.height)
                    .scaleEffect(reduceMotion ? 1 : 1.04)
                    .position(x: drag.startFrame.midX + drag.translation.width,
                              y: drag.startFrame.midY + drag.translation.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
#endif
