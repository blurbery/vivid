#if os(iOS)
import SwiftUI

/// Who's watching: the saved profiles on this device, shown at launch when
/// the app is asked to choose one.
struct PhoneSavedProfilesScreen: View {
    @State private var store = TVSavedAccountStore.shared
    @State private var editor: EditorTarget?

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                if PhoneDuo.isDuo {
                    duoPage(proxy)
                } else if store.accounts.count > 4 {
                    ScrollView {
                        content().frame(minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else {
                    content().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(VividAppBackdrop())
            .navigationDestination(item: $editor) { target in
                AccountEditor(accountID: target.accountID)
            }
        }
    }

    /// The iPhone Duo's page: the profiles and Add Profile in one centred
    /// row, as on Apple TV, wrapped into more rows when one can't hold them.
    /// It sits on the middle of the whole screen, which the side status bar
    /// strip would otherwise push sideways, and scrolls whenever the screen
    /// is too short, so Add Profile is always within reach.
    private func duoPage(_ proxy: GeometryProxy) -> some View {
        let strip = PhoneDuo.sideStrip(proxy)
        let rowWidth = AccountCards.duoRowWidth(pageWidth: proxy.size.width, stripWidth: strip?.width)
        let places = store.accounts.count + (store.canAddAccount ? 1 : 0)
        let oneRow = AccountCards.duoColumns(places: places, rowWidth: rowWidth) >= places
        return ScrollView {
            content(logoSize: oneRow ? 140 : 100, duoRowWidth: rowWidth)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .offset(x: strip.map { $0.edge == .trailing ? $0.width / 2 : -$0.width / 2 } ?? 0)
    }

    private func content(logoSize: CGFloat? = nil, duoRowWidth: CGFloat? = nil) -> some View {
        VStack(spacing: 28) {
            Spacer()
            VividLogoView(size: logoSize ?? (store.accounts.count > 4 ? 100 : 140))
            Text("Who’s watching?")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            AccountCards(layout: .whosWatching, duoRowWidth: duoRowWidth) { editor = EditorTarget(accountID: $0) }
            Spacer()
            VividCopyrightFooter()
                .padding(.bottom, 24)
        }
    }
}

extension PhoneSavedProfilesScreen {
    /// The account editor to push: an existing account, or a new one.
    struct EditorTarget: Hashable {
        let accountID: String?
    }

    /// The saved profiles as cards. Tapping one switches to it, or opens it
    /// for editing when it's signed out or (in Settings) already in use.
    /// Cards can be held and dragged into a new order.
    struct AccountCards: View {
        enum Layout {
            case whosWatching
            case settings
            case strip
        }

        let layout: Layout
        /// On the iPhone Duo's Who's watching, the width its rows may use.
        var duoRowWidth: CGFloat?
        let openEditor: (String?) -> Void

        /// The Duo's rows: 112-point places 22 points apart, the spacing of
        /// the one-row layout, which puts neighbours about one and a half
        /// avatars apart centre to centre, as on the Apple TV arc.
        static let duoPlaceWidth: CGFloat = 112
        static let duoPlaceSpacing: CGFloat = 22

        /// Rows stay clear of the side status bar strip on both sides of
        /// the centred page when that leaves room for three places.
        static func duoRowWidth(pageWidth: CGFloat, stripWidth: CGFloat?) -> CGFloat {
            guard let stripWidth else { return pageWidth }
            let three = 3 * duoPlaceWidth + 2 * duoPlaceSpacing
            return min(pageWidth, max(pageWidth - stripWidth, three))
        }

        /// How many places each row holds: all of them when they fit, and
        /// otherwise as few rows as fit, filled evenly.
        static func duoColumns(places: Int, rowWidth: CGFloat) -> Int {
            let pitch = duoPlaceWidth + duoPlaceSpacing
            let fitting = max(1, Int((rowWidth + duoPlaceSpacing + 0.5) / pitch))
            guard places > fitting else { return max(1, places) }
            let rows = (places + fitting - 1) / fitting
            return (places + rows - 1) / rows
        }

        @State private var store = TVSavedAccountStore.shared
        @State private var drag: CardDrag?
        @State private var dragEndedAt: Date?
        @State private var frames: [String: CGRect] = [:]
        @State private var settingsRowWidth: CGFloat = 0
        @State private var pinAccount: TVSavedAccount?
        @State private var pin = ""
        @State private var pinError: String?
        @GestureState private var isGesturing = false
        @Environment(AppRouter.self) private var router
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private static let space = "vivid.accountCards"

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

        private var isSettings: Bool { layout != .whosWatching }
        private var avatarSize: CGFloat { isSettings ? 72 : 88 }
        private var tileSpacing: CGFloat { isSettings ? 8 : 12 }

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
                pinSheet(account)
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
            case .whosWatching where duoRowWidth != nil:
                duoRows(width: duoRowWidth ?? 0)
            case .whosWatching where accounts.count < 3:
                GeometryReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 22) {
                            ForEach(accounts) { card($0) }
                            if store.canAddAccount { addTile }
                        }
                        .padding(.vertical, 12)
                        .frame(minWidth: proxy.size.width)
                    }
                }
                .frame(height: 170)
            case .whosWatching where accounts.count >= 5:
                VStack(spacing: 24) {
                    ForEach(Array(entries.profileRows(of: 3).enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(row) { entry in
                                Group {
                                    switch entry {
                                    case .account(let account): card(account)
                                    case .add: addTile
                                    }
                                }
                                .frame(width: 118)
                            }
                        }
                    }
                }
                .frame(maxWidth: 380)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            case .whosWatching:
                VStack(spacing: 24) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                             count: accounts.count == 3 ? 3 : 2),
                              spacing: 24) {
                        ForEach(accounts) { card($0) }
                    }
                    if store.canAddAccount {
                        addTile.frame(width: 112)
                    }
                }
                .frame(maxWidth: 380)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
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

        private func duoRows(width: CGFloat) -> some View {
            let columns = Self.duoColumns(places: entries.count, rowWidth: width)
            return VStack(spacing: 24) {
                ForEach(Array(entries.profileRows(of: columns).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: Self.duoPlaceSpacing) {
                        ForEach(row) { entry in
                            Group {
                                switch entry {
                                case .account(let account): card(account)
                                case .add: addTile
                                }
                            }
                            .frame(width: Self.duoPlaceWidth)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }

        private enum Entry: Identifiable {
            case account(TVSavedAccount)
            case add

            var id: String {
                switch self {
                case .account(let account): account.id
                case .add: "vivid.addProfile"
                }
            }
        }

        private var entries: [Entry] {
            accounts.map(Entry.account) + (store.canAddAccount ? [.add] : [])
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
            let current = isSettings && isCurrent(account)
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
            .frame(width: layout == .whosWatching && store.accounts.count < 3 ? 112 : nil)
            .frame(maxWidth: layout == .whosWatching && store.accounts.count < 3 ? nil : .infinity)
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
                .frame(width: isSettings ? nil : 112)
                .frame(maxWidth: isSettings ? .infinity : nil)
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
            if store.needsLogin(account) || (isSettings && account.id == store.activeID) {
                openEditor(account.id)
            } else if store.hasPIN(account.id) {
                pin = ""
                pinError = nil
                pinAccount = account
            } else {
                Task { await store.select(account, router: router) }
            }
        }

        private func pinSheet(_ account: TVSavedAccount) -> some View {
            NavigationStack {
                Form {
                    SecureField("PIN", text: $pin)
                        .keyboardType(.numberPad)
                    if let pinError {
                        Text(pinError).foregroundStyle(.red)
                    }
                    Button("Unlock") { unlock(account) }
                }
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .navigationTitle(account.displayName)
                .toolbar {
                    VividSheetCloseItem {
                        pinAccount = nil
                        pin = ""
                    }
                }
            }
            .vividGlassSheet()
        }

        private func unlock(_ account: TVSavedAccount) {
            if store.unlock(account.id, pin: pin) {
                pinAccount = nil
                pin = ""
                Task { await store.select(account, router: router) }
            } else {
                pinError = store.error ?? String(localized: "Incorrect PIN")
                pin = ""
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
