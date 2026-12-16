#if os(iOS)
import SwiftUI

/// The badge and Skip buttons over a cinema intro, where the Skip Intro pill
/// sits.
extension MobilePlayerControls {
    func cinemaIntroPill(_ prompt: PlayerViewModel.CinemaIntroPrompt) -> some View {
        skipPillPlacement {
            VStack(alignment: .trailing, spacing: 10) {
                cinemaIntroBadge(prompt)
                HStack(spacing: 10) {
                    if prompt.offersSkipAll {
                        Button {
                            viewModel.skipCinemaIntro(all: true)
                        } label: {
                            Text("Skip All")
                                .cinemaIntroPillLabel()
                        }
                        .buttonStyle(MobilePlayerGlassButtonStyle())
                    }
                    Button {
                        viewModel.skipCinemaIntro()
                    } label: {
                        Label("Skip", systemImage: "forward.end.fill")
                            .cinemaIntroPillLabel()
                    }
                    .buttonStyle(MobilePlayerGlassButtonStyle())
                }
            }
        }
    }

    /// What is playing and the movie it leads to.
    private func cinemaIntroBadge(_ prompt: PlayerViewModel.CinemaIntroPrompt) -> some View {
        let plate = RoundedRectangle(cornerRadius: VividTheme.smallCornerRadius, style: .continuous)
        return HStack(spacing: 8) {
            Text(prompt.kindLabel)
                .font(.system(size: 11, weight: .bold))
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize()
            if let upNext = prompt.upNextLabel {
                Text(upNext)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(plate.fill(.black.opacity(0.46)))
        .overlay(plate.stroke(.white.opacity(0.24), lineWidth: 1))
        .frame(maxWidth: 420, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func cinemaIntroPillLabel() -> some View {
        font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: VividTheme.topBarIconHitSize)
    }
}
#endif
