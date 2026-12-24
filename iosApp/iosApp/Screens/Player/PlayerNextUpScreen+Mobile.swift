#if os(iOS)
import SwiftUI

/// Next Up on iPhone and iPad: the episode panel beside or under the mini
/// player, and the layout for a half-folded iPhone Duo.
extension PlayerNextUpScreen {
    // MARK: iPhone and iPad

    func mobileNextUpPanel(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // On short landscape screens every action has to stay clear of
            // the space kept for the rotation buttons, so there's no eyebrow.
            VStack(alignment: .leading, spacing: 8) {
                mobileTitleLogo(compact: compact)
                if let episode = nextEpisode, !isMovie {
                    Text("\(episode.episodeLabel) · \(episode.title)")
                        .vividFont(size: 16, weight: .semibold)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                    if let missing = episode.missingEpisode {
                        Text(verbatim: missing.message)
                            .vividFont(.caption)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(2)
                    }
                }
            }
            // A movie shows its logo and nothing else.
            if nextEpisode == nil, !isMovie {
                if isFindingEpisode {
                    Text("Finding the next episode")
                        .font(.callout)
                        .foregroundStyle(.white)
                } else {
                    Text(player.nextUpScreenVideoEnded ? "End of playback" : "Almost finished")
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
            mobileActions
            if hasNextEpisode {
                autoPlayToggle
            } else if !isFindingEpisode, !isMovie {
                Text(finishedMessage)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(2)
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// Half folded on the iPhone Duo, the video keeps filling the top half
    /// (drawn there by `PlayerSurfaceLayout`), which is Keep Watching, and the
    /// episode panel sits below the crease.
    func tabletopLayout(_ tabletop: DuoTabletop, in proxy: GeometryProxy) -> some View {
        let top = proxy.frame(in: .global).minY
        return ZStack(alignment: .topLeading) {
            // The video starts at the top of the screen, above this view's
            // safe area, so Keep Watching does too.
            previewSlot(fillsFrame: true)
                .frame(width: proxy.size.width, height: max(0, tabletop.crease.minY))
                .offset(y: -top)
            mobileNextUpPanel()
                .anchorPreference(key: PlayerPreviewBoundsKey.self, value: .bounds) { .init(actions: $0) }
                .frame(maxWidth: 360, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.top, max(0, tabletop.crease.maxY - top) + 16)
        }
    }

    /// The series or movie logo, or its name when there's no logo.
    @ViewBuilder
    private func mobileTitleLogo(compact: Bool) -> some View {
        if let name = titleName {
            if let logoUrl = player.nextUpTitleArtwork?.logoUrl {
                NextUpMobileTitleLogo(logoUrl: logoUrl, name: name, height: compact ? 44 : 64)
            } else {
                Text(verbatim: name)
                    .vividFont(size: 22, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
        }
    }

    private var mobileActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if hasPlayButton {
                    // The Apple TV detail pages' glass Play pill.
                    Button {
                        player.playNextEpisodeNow()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: playIcon)
                                .vividFont(size: 17, weight: .bold)
                            Text(playTitle)
                                .vividFont(size: 17, weight: .semibold)
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .frame(height: 52)
                        .vividPrimaryGlass(in: Capsule())
                        .contentShape(Capsule())
                    }
                    .plainOrDuoPressButtonStyle()
                    .disabled(player.isNextUpTransitioning)
                    .accessibilityIdentifier(triesAgain ? "next-up-try-again" : "next-up-play-now")
                }
                countdown
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
                }
                .buttonStyle(MobilePlayerGlassButtonStyle())
                .accessibilityLabel("Close Player")
                .accessibilityIdentifier("next-up-close")
            }
        }
    }
}

/// The title logo on iPhone and iPad. The name shows until the logo has
/// drawn, so a logo that never loads still leaves a title.
private struct NextUpMobileTitleLogo: View {
    let logoUrl: String
    let name: String
    let height: CGFloat
    @State private var loadedLogoUrl: String?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if loadedLogoUrl != logoUrl {
                // Two lines fit the portrait slot; the landscape one takes one.
                Text(verbatim: name)
                    .vividFont(size: 22, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(height >= 60 ? 2 : 1)
            }
            CachedAsyncImage(
                url: logoUrl,
                contentMode: .fit,
                alignment: .bottomLeading,
                placeholderStyle: .clear,
                onImageLoaded: { loadedLogoUrl = logoUrl }
            )
        }
        .frame(maxWidth: 240, alignment: .bottomLeading)
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
    }
}
#endif
