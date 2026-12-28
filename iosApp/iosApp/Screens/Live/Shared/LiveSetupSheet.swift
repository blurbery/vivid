#if os(iOS)
import SwiftUI

/// Setting up a channel, new or already in Live: its name, its options and
/// the line-up, which shows what each choice does to the order. The main
/// button sends the line-up's cards to the guide.
struct LiveSetupSheet: View {
    let draft: LiveDraft
    let flight: LiveLineUpFlight
    @Binding var isTyping: Bool
    /// The cards are on their way to the guide.
    let isBusy: Bool
    @Binding var fitted: CGFloat
    /// True when closing goes back to the picker.
    let returnsToPicker: Bool
    let onClose: () -> Void
    let onDone: (LiveOptions) -> Void

    @Environment(\.liveSheetIsWide) private var isWide
    @State private var options: LiveOptions
    @State private var name: String
    @State private var contentHeight: CGFloat = 0
    @FocusState private var nameHasFocus: Bool

    init(draft: LiveDraft, flight: LiveLineUpFlight, isTyping: Binding<Bool>, isBusy: Bool, fitted: Binding<CGFloat>,
         returnsToPicker: Bool, onClose: @escaping () -> Void, onDone: @escaping (LiveOptions) -> Void) {
        self.draft = draft
        self.flight = flight
        _isTyping = isTyping
        self.isBusy = isBusy
        _fitted = fitted
        self.returnsToPicker = returnsToPicker
        self.onClose = onClose
        self.onDone = onDone
        _options = State(initialValue: draft.editing?.options ?? LiveOptions())
        _name = State(initialValue: draft.editing?.name ?? draft.candidate.name)
    }

    private var isSeries: Bool { draft.candidate.source.kind == .series }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var shownName: String { trimmedName.isEmpty ? draft.candidate.name : trimmedName }

    /// The room the main button takes under the scrolling part on iPhone.
    private static let buttonBlock: CGFloat = 4 + 52 + 6

    var body: some View {
        VStack(spacing: 0) {
            LiveSheetHeader(
                title: draft.editing == nil ? String(localized: "New Channel") : String(localized: "Edit Channel"),
                closeLabel: returnsToPicker ? "Back" : "Close",
                onClose: onClose)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: shownName)
                        .vividFont(size: isWide ? 22 : 24, weight: .bold)
                        .foregroundStyle(Color.vividTextPrimary)
                        .lineLimit(2)
                    Text(verbatim: size)
                        .vividFont(size: isWide ? 14 : 15, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(Color.vividSecondaryText)
                        .padding(.top, 1)
                        .padding(.bottom, isWide ? 20 : 18)
                    LiveLineUpView(draft: draft, options: options, style: isWide ? .touchWide : .touch, flight: flight)
                        .padding(.horizontal, isWide ? 3 : 2)
                        .padding(.bottom, isWide ? 18 : 14)
                    LiveSheetGroup { nameRow }
                        .padding(.bottom, 14)
                    LiveSheetGroup { optionRows }
                        .padding(.bottom, 14)
                    if isWide { mainButton.padding(.top, 4).padding(.bottom, 40) }
                }
                .padding(.horizontal, 16)
                .padding(.top, isWide ? 2 : 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            if !isWide {
                mainButton
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
        }
        .onChange(of: contentHeight, initial: true) { _, height in
            if height > 0 { fitted = (76 + height + (isWide ? 0 : Self.buttonBlock)).rounded(.up) }
        }
        .onChange(of: nameHasFocus) { _, focused in isTyping = focused }
        .allowsHitTesting(!isBusy)
    }

    // MARK: Name

    private var nameRow: some View {
        HStack(spacing: 14) {
            Text("Name")
                .vividFont(size: 17, weight: .medium)
                .foregroundStyle(Color.vividTextPrimary)
            TextField(draft.candidate.name, text: $name)
                .vividFont(size: 16)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(isWide ? Color.vividTextBody : Color.vividSecondaryText)
                .tint(Color.white)
                .focused($nameHasFocus)
                .submitLabel(.done)
                .accessibilityLabel("Channel name")
        }
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
        .onTapGesture { nameHasFocus = true }
    }

    // MARK: Options

    @ViewBuilder
    private var optionRows: some View {
        if isSeries {
            orderRow("Shuffle", inOrder: false)
            orderRow("In Order", inOrder: true)
        }
        toggleRow("Unwatched Only", isOn: $options.unwatchedOnly)
        if draft.hasFilms {
            toggleRow("Tonight’s Film", isOn: $options.tonightsFilm)
        }
    }

    private func orderRow(_ title: LocalizedStringKey, inOrder: Bool) -> some View {
        let isChosen = options.playsInOrder == inOrder
        return Button {
            options.playsInOrder = inOrder
        } label: {
            LiveSheetRow(title: title) {
                if isChosen { LiveSheetRowIcon(symbol: "checkmark") }
            }
        }
        .buttonStyle(LiveSheetRowStyle())
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func toggleRow(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .vividFont(size: 17, weight: .medium)
                .foregroundStyle(Color.vividTextPrimary)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 54)
    }

    private var mainButton: some View {
        Button {
            nameHasFocus = false
            var chosen = options
            // A name left as the source's own follows it if that's renamed.
            chosen.name = trimmedName.isEmpty || trimmedName == draft.candidate.name ? nil : trimmedName
            onDone(chosen)
        } label: {
            Text(draft.editing == nil ? "Add to Live" : "Done")
        }
        .buttonStyle(LiveSheetMainButtonStyle())
        .disabled(isBusy)
    }

    // MARK: How much there is

    /// "8 titles · 21 hours", counting only what Unwatched Only leaves.
    private var size: String {
        let amount: String
        let seconds: Double?
        if isSeries {
            let unwatched = draft.episodes.filter { !$0.isWatched }
            if options.unwatchedOnly, !unwatched.isEmpty, unwatched.count < draft.episodes.count {
                amount = String(localized: "\(unwatched.count) episodes")
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) episodes")
                seconds = draft.totalSeconds
            }
        } else {
            let unwatched = draft.titles.filter { !$0.isWatched }
            if options.unwatchedOnly, !unwatched.isEmpty, unwatched.count < draft.titles.count {
                amount = String(localized: "\(unwatched.count) titles")
                // A series' length isn't known here, so a mix shows no total.
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) titles")
                seconds = draft.totalSeconds
            }
        }
        guard let seconds, seconds >= 1800 else { return amount }
        let hours = (seconds / 3600).rounded()
        let length: String
        if hours > 72 {
            length = Duration.seconds((hours / 24).rounded() * 86400).formatted(.units(allowed: [.days], width: .wide))
        } else {
            length = Duration.seconds(hours * 3600).formatted(.units(allowed: [.hours], width: .wide))
        }
        return String(localized: "\(amount) · \(length)")
    }

    private static func total(_ lengths: [Double?]) -> Double? {
        var sum = 0.0
        for length in lengths {
            guard let length else { return nil }
            sum += length
        }
        return sum
    }
}

/// A row that's a button dims a little under the finger.
struct LiveSheetRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Stands in for the set-up while a channel opened straight into Edit
/// Channel loads its titles, and says so when they can't be loaded.
struct LiveSetupWaiting: View {
    let name: String
    let failed: Bool
    @Binding var fitted: CGFloat
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            LiveSheetHeader(title: String(localized: "Edit Channel"), onClose: onClose)
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: name)
                    .vividFont(size: 24, weight: .bold)
                    .foregroundStyle(Color.vividTextPrimary)
                    .lineLimit(2)
                if failed {
                    Text("This channel couldn’t be loaded.")
                        .vividFont(size: 15)
                        .foregroundStyle(Color.vividSecondaryText)
                    Button("Try Again", action: onRetry)
                        .buttonStyle(LiveSheetMainButtonStyle(isBright: false))
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .fixedSize(horizontal: false, vertical: true)
        .liveSheetFits($fitted)
    }
}
#endif
