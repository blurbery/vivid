#if os(iOS)
import SwiftUI

/// The sheets Live opens on iPhone, iPad and iPhone Duo.
enum LiveSheet: Identifiable {
    /// The picker, then a channel's set-up in the same sheet.
    case add
    case edit(LiveChannel)
    /// What pressing and holding a channel shows.
    case channelMenu(LiveChannel)
    /// A later title from the guide, with Watch Now.
    case programme(LiveProgramme)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let channel): "edit.\(channel.id)"
        case .channelMenu(let channel): "menu.\(channel.id)"
        case .programme(let programme): "programme.\(programme.id)"
        }
    }
}

extension View {
    /// `onAdded` runs as a new channel's row should appear, before its titles
    /// fly to it, so the guide can scroll it into view. It runs after an
    /// edit too, whose titles fly to the row again.
    func liveSheets(_ sheet: Binding<LiveSheet?>, flight: LiveLineUpFlight,
                    onAdded: @escaping (LiveChannel) -> Void = { _ in }) -> some View {
        modifier(LiveSheetPresenter(sheet: sheet, flight: flight, onAdded: onAdded))
    }
}

/// Presents one sheet for every `LiveSheet`, so going from the channel menu
/// to Edit Channel, or from the picker to a set-up, changes what the sheet
/// holds without closing it and opening another.
private struct LiveSheetPresenter: ViewModifier {
    @Binding var sheet: LiveSheet?
    let flight: LiveLineUpFlight
    let onAdded: (LiveChannel) -> Void

    @Environment(AppRouter.self) private var router
    /// The sheet last asked for, which stays drawn while it slides away.
    @State private var shown: LiveSheet?
    /// Whether the page is the wide guide, whose sheets are cards in the
    /// middle of the screen.
    @State private var isWide = false

    func body(content: Content) -> some View {
        let wideWidth = LivePage.wideWidth
        return content
            .onGeometryChange(for: Bool.self) { $0.size.width >= wideWidth } action: { isWide = $0 }
            .sheet(isPresented: isPresented) {
                if let current = sheet ?? shown {
                    LiveSheetStage(sheet: $sheet, current: current, isWide: isWide, flight: flight, onAdded: onAdded)
                }
            }
            .onChange(of: sheet?.id, initial: true) { old, new in
                if let sheet { shown = sheet }
                // The shell closes an open tab bar under a tab's own sheet.
                if old == nil, new != nil { router.tabSheetDidPresent() }
            }
    }

    private var isPresented: Binding<Bool> {
        Binding { sheet != nil } set: { if !$0 { sheet = nil } }
    }
}

/// What the sheet holds, and how big that makes it.
private struct LiveSheetStage: View {
    @Binding var sheet: LiveSheet?
    let current: LiveSheet
    let isWide: Bool
    let flight: LiveLineUpFlight
    let onAdded: (LiveChannel) -> Void

    @State private var store = LiveStore.shared
    /// The picker's kind and search, kept while a set-up covers it.
    @State private var search = LiveAddSearch()
    /// The channel being set up, new or edited.
    @State private var draft: LiveDraft?
    /// The candidate or channel whose titles are loading.
    @State private var loading: String?
    @State private var failed: String?
    @State private var load: Task<Void, Never>?
    /// How tall each sheet that fits its contents has measured itself.
    @State private var heights: [String: CGFloat] = [:]
    @State private var detent: PresentationDetent = Self.pickerDetent
    /// A text field in the sheet has the keyboard.
    @State private var isTyping = false
    @State private var isLanding = false

    private static let pickerDetent = PresentationDetent.fraction(0.75)

    private enum Stage: Equatable { case picker, setup, waiting, menu, programme }

    private var stage: Stage {
        if draft != nil { return .setup }
        switch current {
        case .add: return .picker
        case .edit: return .waiting
        case .channelMenu: return .menu
        case .programme: return .programme
        }
    }

    /// Names what's on show, so a height measured for one sheet is never
    /// used for another.
    private var fitKey: String {
        if let draft { return "setup.\(draft.id)" }
        return current.id
    }

    private var fitted: Binding<CGFloat> {
        let key = fitKey
        return Binding { heights[key] ?? 0 } set: { heights[key] = $0 }
    }

    var body: some View {
        content
            .environment(\.liveSheetIsWide, isWide)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .presentationBackground { Color.clear.vividGlass(in: Rectangle()) }
            .presentationDetents(detents, selection: $detent)
            .presentationDragIndicator(.hidden)
            .presentationSizing(LiveSheetSizing(size: cardSize))
            .interactiveDismissDisabled(isLanding)
            .onChange(of: wantedDetent, initial: true) { _, wanted in
                if let wanted { detent = wanted }
            }
            .task(id: current.id) { opened() }
            .onDisappear { load?.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .picker:
            LiveAddSheet(search: search, loading: loading, failed: failed, isTyping: $isTyping,
                         onPick: pick, onClose: { sheet = nil })
        case .setup:
            if let draft {
                LiveSetupSheet(draft: draft, flight: flight, isTyping: $isTyping, isBusy: isLanding, fitted: fitted,
                               returnsToPicker: returnsToPicker, onClose: closeSetup, onDone: land)
                    .id(draft.id)
            }
        case .waiting:
            if case .edit(let channel) = current {
                LiveSetupWaiting(name: channel.name, failed: failed == channel.id, fitted: fitted,
                                 onRetry: { edit(channel) }, onClose: { sheet = nil })
            }
        case .menu:
            if case .channelMenu(let saved) = current {
                let channel = store.channel(saved.id) ?? saved
                LiveChannelMenuSheet(channel: channel, sheet: $sheet, isLoadingEdit: loading == channel.id,
                                     hasFailedEdit: failed == channel.id, fitted: fitted) { edit(channel) }
            }
        case .programme:
            if case .programme(let programme) = current {
                LiveProgrammeSheet(programme: programme, fitted: fitted, onClose: { sheet = nil })
            }
        }
    }

    // MARK: Size

    /// On iPhone the picker takes three quarters of the screen and every
    /// other sheet is as tall as what it holds. Typing opens the sheet up, so
    /// the keyboard doesn't leave it a sliver. Nil until a sheet that fits
    /// has measured itself, so it goes to its height in one move.
    private var wantedDetent: PresentationDetent? {
        if isTyping { return .vividGlassTall }
        if stage == .picker { return Self.pickerDetent }
        guard let height = heights[fitKey], height > 0 else { return nil }
        return .height(height)
    }

    private var detents: Set<PresentationDetent> {
        // The set holds where the sheet is and where it's going, so a change
        // of contents glides from one height to the other.
        var all: Set<PresentationDetent> = [detent]
        if let wantedDetent { all.insert(wantedDetent) }
        if stage == .picker { all.insert(.vividGlassTall) }
        return all
    }

    /// On iPad and the open iPhone Duo the sheet is a card: one size for
    /// choosing and setting up, a narrower one that fits for the rest.
    private var cardSize: CGSize {
        switch stage {
        case .picker, .setup, .waiting: CGSize(width: 760, height: 640)
        case .menu, .programme: CGSize(width: 460, height: max(200, heights[fitKey] ?? 420))
        }
    }

    // MARK: Steps

    private func opened() {
        failed = nil
        if case .edit(let channel) = current {
            if draft?.editing?.id != channel.id { edit(channel) }
        } else {
            draft = nil
        }
    }

    private var returnsToPicker: Bool {
        if case .add = current { return true }
        return false
    }

    private func pick(_ candidate: LiveCandidate) {
        if let channel = store.channel(candidate.id) {
            begin(candidate.id) { try await store.draft(editing: channel) }
        } else if !store.isFull {
            begin(candidate.id) { try await store.draft(for: candidate) }
        }
    }

    private func edit(_ channel: LiveChannel) {
        begin(channel.id) { try await store.draft(editing: channel) }
    }

    private func begin(_ id: String, _ work: @escaping @MainActor () async throws -> LiveDraft) {
        load?.cancel()
        loading = id
        failed = nil
        load = Task {
            let loaded = try? await work()
            guard !Task.isCancelled else { return }
            loading = nil
            if let loaded {
                isTyping = false
                draft = loaded
            } else {
                failed = id
            }
        }
    }

    /// The set-up's close goes back to the picker it came from. An edit that
    /// began on the guide closes the sheet.
    private func closeSetup() {
        isTyping = false
        if returnsToPicker { draft = nil } else { sheet = nil }
    }

    /// Adds or updates the channel as its cards leave for the guide.
    private func land(_ options: LiveOptions) {
        guard let draft, !isLanding else { return }
        isLanding = true
        Task {
            await flight.drop {
                let channel: LiveChannel?
                if let editing = draft.editing {
                    store.update(editing.id, options: options)
                    channel = store.channel(editing.id)
                } else {
                    channel = store.add(draft, options: options)
                }
                sheet = nil
                if let channel { onAdded(channel) }
            }
            isLanding = false
        }
    }
}

private struct LiveSheetSizing: PresentationSizing {
    let size: CGSize

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(size)
    }
}

extension EnvironmentValues {
    /// True in a sheet over the wide guide, which follows iPad's sizes.
    @Entry var liveSheetIsWide = false
}

// MARK: Parts every sheet uses

/// The top of a sheet: a round glass close button and the title, with a
/// small line under it when there's one.
struct LiveSheetHeader: View {
    let title: String
    var subtitle: String?
    /// What VoiceOver calls the button: the set-up's goes back to the picker.
    var closeLabel: LocalizedStringKey = "Close"
    let onClose: () -> Void

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Text(title)
                    .vividFont(size: 17, weight: .semibold)
                    .foregroundStyle(Color.vividTextPrimary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .vividFont(size: 13, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(Color.vividSecondaryText)
                }
            }
            .padding(.horizontal, 60)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .accessibilityHidden(true)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.vividTextPrimary)
                        .frame(width: 44, height: 44)
                        .vividGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closeLabel)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
    }
}

/// Rows on one rounded plate, with a hairline between them.
struct LiveSheetGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)
                    }
                    row
                }
            }
        }
        .padding(.horizontal, 18)
        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// A row of a `LiveSheetGroup`: words on the leading side and whatever
/// belongs to them on the other.
struct LiveSheetRow<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Text(title)
                .vividFont(size: 17, weight: .medium)
                .foregroundStyle(Color.vividTextPrimary)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }
}

/// The symbol at the end of a row that does something.
struct LiveSheetRowIcon: View {
    let symbol: String

    var body: some View {
        Image(vividSymbol: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Color.vividTextBody)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

/// The sheet's main button: bright, as wide as the sheet.
struct LiveSheetMainButtonStyle: ButtonStyle {
    var isBright = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .vividFont(size: 17, weight: .semibold)
            .foregroundStyle(isBright ? Color.black : Color.vividTextPrimary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(isBright ? Color(white: 236 / 255) : Color.white.opacity(0.13), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

extension View {
    /// Reports how tall a sheet's contents are, header included, so a sheet
    /// that fits can be exactly that tall.
    func liveSheetFits(_ fitted: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
            if height > 0, abs(height - fitted.wrappedValue) > 0.5 { fitted.wrappedValue = height }
        }
    }
}
#endif
