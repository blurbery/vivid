#if os(iOS)
import SwiftUI

/// The Apple TVs a title can start on, and starting it there.
@MainActor
@Observable
final class WhereToWatchModel {
    struct Screen: Identifiable, Equatable {
        let id: String
        let name: String
        /// What it plays now. Empty while that's being looked up.
        var playing: String?

        var isFree: Bool { playing == nil }
    }

    private(set) var screens: [Screen] = []
    private(set) var startingID: String?
    private(set) var problem: String?

    @ObservationIgnored private let service: any SiloRemoteService
    @ObservationIgnored private let titleName: @Sendable (String) async -> String?
    @ObservationIgnored private var titles: [String: String] = [:]
    @ObservationIgnored private var revision: Int64?

    init(service: any SiloRemoteService = SiloRemoteClient(controller: SiloRemoteController()),
         titleName: @escaping @Sendable (String) async -> String? = { id in
             let detail = try? await MetadataRequestPool.shared.itemDetail(contentId: id)
             return detail?.seriesTitle ?? detail?.title
         }) {
        self.service = service
        self.titleName = titleName
    }

    /// True when there's an Apple TV to offer.
    func load() async -> Bool {
        guard (try? await service.isAvailable()) == true,
              let snapshot = try? await service.sync(playing: nil, revision: nil) else { return false }
        await show(snapshot)
        return !screens.isEmpty
    }

    /// Keeps the list current while it's on screen. A start asks for itself.
    func follow() async {
        while !Task.isCancelled {
            do {
                guard startingID == nil else {
                    try await Task.sleep(for: .seconds(1))
                    continue
                }
                guard let snapshot = try await service.sync(playing: nil, revision: revision ?? 0) else { return }
                await show(snapshot)
                // The first answer comes at once, and so does one mid-start.
                try await Task.sleep(for: .seconds(1))
            } catch {
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// The panel has closed.
    func end() {
        let service = service
        Task { await service.end() }
    }

    private func show(_ snapshot: SiloRemote.Snapshot) async {
        revision = snapshot.revision
        let devices = snapshot.devices.filter { $0.platform == "tvos" && $0.id != snapshot.selfId }
        for id in Set(devices.compactMap { $0.isPlaying ? $0.contentId : nil }) where titles[id] == nil {
            titles[id] = await titleName(id) ?? ""
        }
        let names = Dictionary(grouping: devices) { PlayOnDevice.plain($0.name) }
        screens = devices.sorted { ($0.name, $0.id) < ($1.name, $1.id) }.map { device in
            // Two TVs that only say "Apple TV" are told apart by number.
            let plain = PlayOnDevice.plain(device.name)
            let twins = names[plain]!.sorted { ($0.name, $0.id) < ($1.name, $1.id) }.map(\.id)
            let name = twins.count > 1 ? "\(plain) \(twins.firstIndex(of: device.id)! + 1)" : plain
            return Screen(id: device.id, name: name, playing: device.isPlaying ? device.contentId.flatMap { titles[$0] } ?? "" : nil)
        }
    }

    /// Starts the title on `screen` and waits until it plays there.
    func start(on screen: Screen, title: @MainActor () async -> SiloRemote.Launch?) async -> Bool {
        guard startingID == nil, screen.isFree else { return false }
        startingID = screen.id
        problem = nil
        defer { startingID = nil }
        let failed = String(localized: "\(screen.name) couldn’t start it. Try again.",
                            comment: "Where to watch: a title didn't start; the argument is an Apple TV's name")
        guard let title = await title(), !Task.isCancelled else {
            if !Task.isCancelled { problem = failed }
            return false
        }
        let id = UUID()
        // Silo gives the TV 90 seconds to show the first picture.
        let deadline = ContinuousClock.now.advanced(by: .seconds(105))
        var isSent = false
        var lost = 0
        while !Task.isCancelled, ContinuousClock.now < deadline {
            do {
                let answer = isSent
                    ? try await service.sync(playing: nil, revision: nil)
                    : try await service.launch(title, on: screen.id, id: id)
                guard let answer else { break }
                isSent = true
                lost = 0
                let state = answer.operations.first { $0.id == id.uuidString.lowercased() }
                switch state?.status {
                case "completed":
                    return true
                case "pending":
                    break
                default:
                    problem = Self.message(reason: state?.reason, screen: screen.name) ?? failed
                    return false
                }
            } catch HTTPError.network where lost < 5 {
                // An answer lost on its way says nothing about the TV, which
                // may well be starting, so Silo is asked how it went.
                isSent = true
                lost += 1
            } catch {
                break
            }
            try? await Task.sleep(for: .seconds(1))
        }
        if Task.isCancelled { return false }
        problem = failed
        return false
    }

    static func message(reason: String?, screen: String) -> String? {
        switch reason {
        case "stream_limit_reached":
            String(localized: "Your account is already playing on as many devices as it can.", comment: "Where to watch: the server's stream limit is reached")
        case "version_unsupported":
            String(localized: "\(screen) can’t play this version.", comment: "Where to watch; the argument is an Apple TV's name")
        default:
            nil
        }
    }
}

/// Offers the Apple TVs with Vivid open when a title's page was opened from
/// a shared link, or from Play on… in the menu that opens when Play is held.
/// From a link, with none open, the page is all there is. The menu's row is
/// left out on a server without Silo Control, or for a profile with a PIN.
struct WhereToWatchPresenter: ViewModifier {
    let contentID: String
    let session: MobileDetailSession

    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: WhereToWatchModel?
    @State private var isShown = false
    @State private var start: Task<Void, Never>?
    /// The server lets this profile start a title on an Apple TV. Asking opens
    /// no sign-in of its own: only the panel does.
    @State private var isSupported = false

    func body(content: Content) -> some View {
        content
            .environment(\.mobilePlayOn, isSupported && session.hasRemoteStart
                ? PlayOnAction(contentID: contentID, open: open) : nil)
            .task(id: session.model.detail?.contentId == contentID) {
                guard session.model.detail?.contentId == contentID, MediaServerProvider.active == .silo else { return }
                isSupported = await PlayOnSupport.shared.check()
            }
            .overlay {
                if isShown, let model {
                    WhereToWatchPanel(model: model, close: close) { screen in
                        start = Task {
                            if await model.start(on: screen, title: launch) { close() }
                        }
                    }
                }
            }
            .task(id: session.model.detail?.contentId == contentID) {
                guard session.model.detail?.contentId == contentID, router.whereToWatchOffer == contentID else { return }
                router.whereToWatchOffer = nil
                let model = WhereToWatchModel()
                guard await model.load(), !Task.isCancelled, router.presentedPlayer == nil, !isShown else {
                    model.end()
                    return
                }
                self.model = model
                withAnimation(motion) { isShown = true }
            }
            // Play on the page itself answers the question.
            .onChange(of: router.presentedPlayer?.id) { _, id in
                if id != nil { close() }
            }
            .onDisappear {
                // A page left before it loaded doesn't offer it another time.
                if router.whereToWatchOffer == contentID { router.whereToWatchOffer = nil }
                close()
            }
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0.18) }

    /// Opens at once, and lists the Apple TVs as Silo names them.
    private func open() {
        guard !isShown, router.presentedPlayer == nil else { return }
        model = WhereToWatchModel()
        withAnimation(motion) { isShown = true }
    }

    /// Also ends a start that hasn't been sent. One the Apple TV has goes on.
    private func close() {
        start?.cancel()
        start = nil
        guard isShown else { return }
        withAnimation(motion) { isShown = false }
        model?.end()
    }

    /// What this page's Play would start: its episode, its cut and its place.
    /// A series page can still be reading its next episode's files.
    private func launch() async -> SiloRemote.Launch? {
        for _ in 0..<40 {
            if let start = session.remoteStart { return start }
            guard session.isLoadingNextUp || session.waitingForEpisodes else { return nil }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return nil }
        }
        return nil
    }
}

/// Whether title pages offer Play on…. The server is asked once a profile and
/// launch, and again only when it couldn't answer.
@MainActor
final class PlayOnSupport {
    static let shared = PlayOnSupport()

    private var answers: [String: Bool] = [:]
    private let scope: @MainActor () -> String?
    private let canOpen: @MainActor () async -> Bool
    private let isAvailable: @MainActor () async throws -> Bool

    init(scope: @escaping @MainActor () -> String? = { VividCacheScope.current },
         canOpen: @escaping @MainActor () async -> Bool = { await SiloRemoteController().canOpen() },
         isAvailable: @escaping @MainActor () async throws -> Bool = { try await SiloRemoteClient(controller: nil).isAvailable() }) {
        self.scope = scope
        self.canOpen = canOpen
        self.isAvailable = isAvailable
    }

    /// A PIN is checked for every time, and nothing is asked with one.
    func check() async -> Bool {
        guard await canOpen(), let asked = scope() else { return false }
        if let known = answers[asked] { return known }
        guard let answer = try? await isAvailable(), scope() == asked else { return false }
        answers[asked] = answer
        return answer
    }
}

/// Opens Where to watch from Play's menu. The same page's is the same one, so
/// Play isn't drawn again for it.
struct PlayOnAction: Equatable {
    let contentID: String
    let open: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.contentID == rhs.contentID }
}

extension EnvironmentValues {
    /// Nil leaves the row out.
    @Entry var mobilePlayOn: PlayOnAction? = nil
}

extension MobileDetailSession {
    /// Whether the page's Play has something to start. `remoteStart` can still
    /// be waiting for an episode's files.
    var hasRemoteStart: Bool {
        guard let detail = model.detail else { return false }
        if VividMediaType.isSeries(detail.type) { return playbackEpisode(isSeries: true) != nil }
        if detail.type == "season" { return playbackEpisode(isSeries: false) != nil }
        return effectiveMovieVersion(detail) != nil
    }

    /// Nil until the page knows the file its Play would open.
    var remoteStart: SiloRemote.Launch? {
        guard let detail = model.detail else { return nil }
        let isSeries = VividMediaType.isSeries(detail.type)
        if isSeries || detail.type == "season" {
            guard let episode = playbackEpisode(isSeries: isSeries), nextUpDetail?.contentId == episode.contentId,
                  let file = effectiveNextUpVersion else { return nil }
            return .init(contentId: episode.contentId, fileId: file.fileId, position: resumePosition(episode) ?? 0)
        }
        guard let file = effectiveMovieVersion(detail) else { return nil }
        return .init(contentId: detail.contentId, fileId: file.fileId, position: resumePosition(detail) ?? 0)
    }
}

/// The glass panel over a title's artwork: this device, then each Apple TV.
struct WhereToWatchPanel: View {
    let model: WhereToWatchModel
    let close: () -> Void
    let start: (WhereToWatchModel.Screen) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGFloat = 0

    private static let edge: CGFloat = 8

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
                .transition(.opacity)
            panel
                // The whole width on iPhone and the Duo's closed screen, and
                // a centred card where there's more room.
                .frame(maxWidth: 480)
                .padding(.horizontal, Self.edge)
                .padding(.bottom, Self.edge)
                .padding(.top, 60)
                .offset(y: max(0, drag))
                .gesture(
                    DragGesture()
                        .updating($drag) { value, state, _ in state = value.translation.height }
                        .onEnded { if $0.predictedEndTranslation.height > 120 { close() } }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        // To the screen's edges: on the closed Duo the panel sits below the
        // controls in the side strip, so it covers none of them.
        .ignoresSafeArea()
        .task { await model.follow() }
    }

    /// Laid out as Vivid's other glass sheets are: a glass X, the title, and
    /// one grouped card of rows with the tick on the current choice. It isn't
    /// a sheet, which the closed Duo would keep beside its side strip.
    private var panel: some View {
        VStack(spacing: 14) {
            Capsule()
                .fill(.white.opacity(0.3))
                .frame(width: 36, height: 5)
                .accessibilityHidden(true)
            Text("Where to watch")
                .vividFont(size: 17, weight: .semibold)
                .foregroundStyle(Color.vividOnSurface)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 52)
                .accessibilityAddTraits(.isHeader)
                .overlay(alignment: .leading) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.vividOnSurface)
                            .frame(width: 44, height: 44)
                            .vividGlass(in: Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .plainOrDuoPressButtonStyle()
                    .accessibilityLabel("Close")
                }
            // Many Apple TVs, or large text, scroll instead of leaving the screen.
            ViewThatFits(in: .vertical) {
                card
                ScrollView { card }
                    .scrollBounceBehavior(.basedOnSize)
            }
            Text(model.problem ?? String(localized: "Open Vivid on an Apple TV to see it here."))
                .vividFont(.caption)
                .foregroundStyle(model.problem == nil ? Color.vividSecondaryText : .orange)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
        .vividGlass(in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: model.screens)
        .sensoryFeedback(.error, trigger: model.problem) { _, problem in problem != nil }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private var card: some View {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        return VStack(spacing: 0) {
            row(symbol: isPad ? "ipad" : "iphone",
                name: isPad ? String(localized: "This iPad") : String(localized: "This iPhone"),
                detail: nil, isCurrent: model.startingID == nil, action: close)
                .disabled(model.startingID != nil)
            ForEach(model.screens) { screen in
                Divider().padding(.leading, 56)
                row(symbol: "appletv", name: screen.name, detail: detail(of: screen), isCurrent: false,
                    isStarting: model.startingID == screen.id) {
                    start(screen)
                }
                .disabled(!screen.isFree || model.startingID != nil)
                .opacity(screen.isFree ? 1 : 0.45)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func detail(of screen: WhereToWatchModel.Screen) -> String? {
        if model.startingID == screen.id { return String(localized: "Starting…") }
        if let playing = screen.playing {
            return playing.isEmpty ? String(localized: "Playing") : String(localized: "Playing \(playing)", comment: "Where to watch: what an Apple TV plays now; the argument is a title")
        }
        return screen.name.hasPrefix("Apple TV") ? nil : "Apple TV"
    }

    /// The sheets' row (`DownloadScreens.OptionRow`), with their tick.
    private func row(symbol: String, name: String, detail: String?, isCurrent: Bool, isStarting: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name)
                        .vividFont(size: 16, weight: .semibold)
                        .lineLimit(1)
                    if let detail {
                        Text(verbatim: detail)
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if isStarting {
                    ProgressView().controlSize(.small)
                } else {
                    DownloadScreens.SelectionCircle(isSelected: isCurrent)
                }
            }
            .foregroundStyle(Color.vividOnSurface)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
#endif
