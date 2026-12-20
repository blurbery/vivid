import SwiftUI

/// A centred symbol, title and optional subtitle for a page with nothing to
/// show, with an optional button that fixes it, such as Clear filters.
/// Fills the space it's offered.
struct EmptyStateView: View {
    private struct Action {
        let title: LocalizedStringKey
        let systemImage: String
        let perform: () -> Void
    }

    private let icon: String
    private let title: Text
    private let subtitle: Text?
    private var buttonAction: Action?

    init(icon: String, title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) {
        self.icon = icon
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
    }

    /// Shows the text as it is. Disfavoured so literals stay localised.
    @_disfavoredOverload
    init<S: StringProtocol>(icon: String, title: S, subtitle: String? = nil) {
        self.icon = icon
        self.title = Text(verbatim: String(title))
        self.subtitle = subtitle.map { Text(verbatim: $0) }
    }

    init(icon: String, title: Text, subtitle: Text? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(Color.vividOnSurface.opacity(0.3))
            title
                .vividFont(.subheadline)
                .foregroundStyle(Color.vividOnSurface)
            if let subtitle {
                subtitle
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, VividTheme.largePadding)
            }

            if let buttonAction {
                Button(action: buttonAction.perform) {
                    Label(buttonAction.title, systemImage: buttonAction.systemImage)
                        .vividFont(size: 16, weight: .semibold)
                        .padding(.horizontal, VividTheme.smallPadding)
                        .frame(minHeight: 36)
                }
                .buttonBorderShape(.capsule)
                .vividGlassButtonStyle()
                .tint(.white)
                .padding(.top, VividTheme.smallPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Adds a button under the text, styled like the error panel's.
    func action(_ title: LocalizedStringKey, systemImage: String, perform: @escaping () -> Void) -> EmptyStateView {
        var view = self
        view.buttonAction = Action(title: title, systemImage: systemImage, perform: perform)
        return view
    }
}

#if os(iOS)
/// Only the indicator extends under the status strip and page controls.
struct MobilePageLoadingDots: View {
    var body: some View {
        VividLoadingDots()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container)
            .allowsHitTesting(false)
    }
}
#endif

/// The full-page loading screen: the animated mark over the page backdrop.
struct LoadingView: View {
    var usesPageBackground: Bool = false

    var body: some View {
        ZStack {
            VividPageBackdrop()
            VStack(spacing: 20) {
                VividGlideLogo(size: 132)
                ProgressView()
                    .tint(Color.vividOnSurface)
                    #if os(iOS)
                    .scaleEffect(1.2)
                    #endif
            }
        }
    }
}
