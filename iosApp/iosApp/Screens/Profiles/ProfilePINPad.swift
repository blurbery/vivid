import SwiftUI

/// The four-digit PIN pad, used wherever Vivid asks for a PIN: a Silo
/// viewing profile's PIN and a saved profile's Vivid PIN. It checks the PIN
/// once all four digits are in. A refused PIN shakes the dots, clears them
/// and shows why, and the pad stays open.
struct PINEntryView: View {
    /// Whose PIN is asked for.
    private enum Subject {
        case profile(UserProfile)
        case account(TVSavedAccount)

        var name: String {
            switch self {
            case .profile(let profile): profile.name
            case .account(let account): account.displayName
            }
        }
    }

    /// Named for the header, which reads its name.
    private let profile: Subject
    private let biometric: PINEntryBiometric?
    private let onCancel: () -> Void
    private let onSubmit: (String) async -> PINEntryOutcome

    @State private var model = PINEntryModel()
    @FocusState private var focusedKey: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pin: String { model.pin }

    private static let length = PINEntryModel.length
    private static let deleteKey = "delete"

    /// Asks for a Silo viewing profile's PIN, which the server checks.
    init(profile: UserProfile, onCancel: @escaping () -> Void, onSubmit: @escaping (String) async -> PINEntryOutcome) {
        self.profile = .profile(profile)
        biometric = nil
        self.onCancel = onCancel
        self.onSubmit = onSubmit
    }

    /// Asks for a saved profile's Vivid PIN. `biometric` adds a Face ID or
    /// Touch ID key that the pad also tries once when it opens.
    init(account: TVSavedAccount, biometric: PINEntryBiometric? = nil, onCancel: @escaping () -> Void,
         onSubmit: @escaping (String) async -> PINEntryOutcome) {
        profile = .account(account)
        self.biometric = biometric
        self.onCancel = onCancel
        self.onSubmit = onSubmit
    }

    var body: some View {
        #if os(tvOS)
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
            VStack(spacing: 28) {
                header(avatarSize: 84)
                entryStatus(dots(size: 24, spacing: 24))
                numberPad
                cancelButton
                    .disabled(model.isChecking)
            }
            .padding(.horizontal, 56)
            .padding(.vertical, 44)
            .frame(width: 620)
            .background(
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(Color.vividSurfaceElevated.opacity(0.98))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 36, y: 18)
            .focusSection()
        }
        .onExitCommand {
            // Menu waits for a PIN that is being checked.
            guard !model.isChecking else { return }
            if pin.isEmpty { onCancel() } else { deleteDigit() }
        }
        .task {
            await Task.yield()
            focusedKey = "5"
        }
        #else
        ZStack {
            VividPageBackdrop()
            VStack(spacing: 32) {
                // Room for the sheet's drag indicator above the header.
                header(avatarSize: 64)
                    .padding(.top, 48)
                entryStatus(dots(size: 20, spacing: 20))
                Spacer()
                numberPad
                    .padding(.horizontal, 24)
                cancelButton
                    .disabled(model.isChecking)
                    .padding(.bottom, 24)
            }
        }
        .sensoryFeedback(.error, trigger: model.rejections)
        // A sheet can't be swiped away while its PIN, or Face ID, is being
        // checked: the answer would arrive with nothing left to show it.
        .interactiveDismissDisabled(model.isChecking)
        .task {
            guard let biometric else { return }
            await model.check(biometric.unlock)
        }
        #endif
    }

    private func header(avatarSize: CGFloat) -> some View {
        VStack(spacing: 10) {
            avatar(size: avatarSize)
            Text("Enter PIN for \(profile.name)")
                .font(.vividSubheadline)
                .foregroundStyle(Color.vividOnSurface)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private func avatar(size: CGFloat) -> some View {
        switch profile {
        case .profile(let profile):
            ProfileAvatarView(avatar: profile.avatarEmoji, imageUrl: profile.avatarImageUrl, name: profile.name, size: size)
        case .account(let account):
            SavedAccountAvatar(account: account, size: size)
        }
    }

    /// The dots, which shake when a PIN is refused, over a line that says
    /// why or shows that the PIN is being checked. The line keeps its
    /// height, so the pad never moves.
    private func entryStatus(_ dots: some View) -> some View {
        VStack(spacing: Self.statusGap) {
            dots
                .modifier(PINShake(shakes: CGFloat(model.rejections), travel: Self.shakeTravel))
                .animation(reduceMotion ? nil : .linear(duration: 0.4), value: model.rejections)
            ZStack {
                // The last refusal stays while the next PIN is typed, and
                // gives way to the spinner once that PIN is being checked.
                if model.isChecking {
                    ProgressView()
                } else if let message = model.message {
                    Text(message)
                        .font(Self.statusFont)
                        .foregroundStyle(Color.vividOnSurface)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.statusHeight)
            .padding(.horizontal, 24)
        }
        .onChange(of: model.rejections) {
            guard let message = model.message else { return }
            AccessibilityNotification.Announcement(message).post()
        }
    }

    #if os(tvOS)
    private static let statusGap: CGFloat = 20
    private static let statusHeight: CGFloat = 60
    private static let statusFont = Font.vividCaption
    private static let shakeTravel: CGFloat = 16
    #else
    private static let statusGap: CGFloat = 14
    private static let statusHeight: CGFloat = 36
    private static let statusFont = Font.footnote
    private static let shakeTravel: CGFloat = 10
    #endif

    private func dots(size: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(0..<Self.length, id: \.self) { index in
                Circle()
                    .fill(index < pin.count ? Color.vividPrimary : Color.vividSurfaceVariant)
                    .frame(width: size, height: size)
            }
        }
        // One element that says how many digits are in, rather than four
        // unlabelled circles.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("PIN", comment: "The profile PIN pad's four dots, read by VoiceOver"))
        .accessibilityValue(Text("\(pin.count) of \(Self.length) digits"))
    }

    private var numberPad: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
            ForEach(1...9, id: \.self) { digit in
                digitKey(String(digit))
            }
            biometricKey
            digitKey("0")
            Button(action: deleteDigit) {
                Image(systemName: "delete.backward")
                    .font(.system(size: KeyStyle.symbolSize, weight: .semibold))
            }
            .buttonStyle(KeyStyle())
            .modifier(KeyFocus(binding: $focusedKey, value: Self.deleteKey))
            .accessibilityLabel(Text("Delete"))
        }
        #if os(tvOS)
        .frame(width: 360)
        #endif
    }

    private func digitKey(_ digit: String) -> some View {
        Button {
            add(digit)
        } label: {
            Text(verbatim: digit)
                .font(.vividPIN)
        }
        .buttonStyle(KeyStyle())
        .modifier(KeyFocus(binding: $focusedKey, value: digit))
    }

    private var cancelButton: some View {
        Button("Cancel") {
            onCancel()
        }
        #if os(tvOS)
        .vividTextButton()
        #else
        .buttonStyle(AuroraGhostButtonStyle())
        #endif
    }

    private func add(_ digit: String) {
        guard let complete = model.add(digit) else { return }
        Task { model.finish(await onSubmit(complete)) }
    }

    private func deleteDigit() {
        model.delete()
    }

    /// The Face ID or Touch ID key, in the corner the pad otherwise leaves
    /// empty.
    @ViewBuilder
    private var biometricKey: some View {
        if let biometric {
            Button {
                Task { await model.check(biometric.unlock) }
            } label: {
                Image(systemName: biometric.kind.symbol)
                    .font(.system(size: KeyStyle.symbolSize + 4, weight: .regular))
            }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(Text(biometric.kind.unlockTitle))
        } else {
            Color.clear
                .frame(height: KeyStyle.size)
        }
    }

    /// Moves the dots from side to side three times for each refused PIN.
    private struct PINShake: GeometryEffect {
        var shakes: CGFloat
        let travel: CGFloat

        var animatableData: CGFloat {
            get { shakes }
            set { shakes = newValue }
        }

        func effectValue(size: CGSize) -> ProjectionTransform {
            ProjectionTransform(CGAffineTransform(translationX: travel * sin(shakes * .pi * 6), y: 0))
        }
    }

    /// A round key on iPhone and iPad; a rounded square on Apple TV that
    /// fills and grows when focused.
    private struct KeyStyle: ButtonStyle {
        #if os(tvOS)
        static let size: CGFloat = 96
        static let symbolSize: CGFloat = 34
        #else
        static let size: CGFloat = 64
        static let symbolSize: CGFloat = 20
        #endif

        func makeBody(configuration: Configuration) -> some View {
            Key(configuration: configuration)
        }

        private struct Key: View {
            let configuration: ButtonStyleConfiguration
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                configuration.label
                    .foregroundStyle(isFocused ? Color.vividBackground : Color.vividOnSurface)
                    .frame(width: KeyStyle.size, height: KeyStyle.size)
                    .background(background)
                    .overlay(border)
                    .scaleEffect(isFocused ? 1.08 : 1)
                    .opacity(configuration.isPressed ? 0.75 : 1)
                    .animation(.easeOut(duration: 0.12), value: isFocused)
            }

            @ViewBuilder
            private var background: some View {
                #if os(tvOS)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isFocused ? Color.vividOnSurface : Color.white.opacity(0.1))
                #else
                Circle()
                    .fill(Color.vividSurfaceVariant)
                #endif
            }

            @ViewBuilder
            private var border: some View {
                #if os(tvOS)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isFocused ? Color.clear : Color.white.opacity(0.18), lineWidth: 1)
                #endif
            }
        }
    }

    /// Binds a key to the pad's focus; on Apple TV it also drops the system
    /// focus effect, since the key style draws its own.
    private struct KeyFocus: ViewModifier {
        let binding: FocusState<String?>.Binding
        let value: String

        func body(content: Content) -> some View {
            #if os(tvOS)
            content
                .focused(binding, equals: value)
                .focusEffectDisabled()
            #else
            content
                .focused(binding, equals: value)
            #endif
        }
    }
}

#if os(iOS)
extension View {
    /// How the PIN pad is shown as a sheet: full height, because the pad
    /// doesn't fit a half-height sheet on iPhone.
    func pinEntrySheet() -> some View {
        presentationDetents([.large])
            .presentationDragIndicator(.visible)
    }
}
#endif
