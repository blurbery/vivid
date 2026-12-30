#if os(tvOS)
import SwiftUI

/// Next Up on Apple TV: the layout, the episode details, the action row and
/// where focus goes.
extension PlayerNextUpScreen {
    // MARK: Apple TV

    func tvLayout(in size: CGSize) -> some View {
        tvContent
            .frame(width: max(0, size.width - 200), height: max(0, size.height - 180))
            .padding(.horizontal, 100)
            .padding(.top, 100)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusScope(defaultFocusNamespace)
            .transformAnchorPreference(key: PlayerPreviewBoundsKey.self, value: .bounds) {
                $0.viewport = $1
            }
    }

    private var tvContent: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 32) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 22) {
                        // A movie shows its logo and nothing else.
                        if !isMovie || hasNextEpisode {
                            Text(eyebrowText)
                                .font(.system(size: 18, weight: .semibold))
                                .textCase(.uppercase)
                                .foregroundStyle(.white.opacity(0.52))
                        }
                        tvTitleLogo
                        if let episode = nextEpisode, !isMovie {
                            episodeDetails(episode)
                        } else if !isFindingEpisode, !isMovie {
                            Text("End of playback")
                                .font(.system(size: 40, weight: .bold))
                            Text(finishedMessage)
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: 750, alignment: .leading)
                    Spacer(minLength: 0)
                    previewSlot().frame(width: 960, height: 540)
                }
                Spacer(minLength: 40)
                tvActions
                if hasNextEpisode { autoPlayToggle }
            }
            if isFindingEpisode {
                PlayerBufferingCapsule(label: "Finding the next episode")
            }
        }
    }

    private var eyebrowText: String {
        switch (hasNextEpisode || isFindingEpisode, videoEnded) {
        case (false, true):
            String(localized: "Finished", comment: "Next Up screen eyebrow: the title ended and nothing plays next")
        case (false, false):
            String(localized: "More To Watch", comment: "Next Up screen eyebrow")
        case (true, true):
            String(localized: "Playing Next", comment: "Next Up screen eyebrow")
        case (true, false):
            String(localized: "Up Next", comment: "Next Up screen eyebrow")
        }
    }

    /// The series or movie logo, or its name when there's no logo.
    @ViewBuilder
    private var tvTitleLogo: some View {
        if let name = titleName {
            TVDetailLogoTitle(
                logoUrl: player.nextUpTitleArtwork?.logoUrl,
                label: name,
                maxWidth: 560,
                maxHeight: 130,
                alignment: .leading,
                decodesToFit: true
            ) {
                Text(verbatim: name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
    }

    private func episodeDetails(_ episode: PlayerNextUpEpisode) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(episode.episodeLabel)
                    .foregroundStyle(.white.opacity(0.62))
                Text(episode.title)
                    .foregroundStyle(.white)
            }
            .font(.system(size: 25, weight: .semibold))
            .lineLimit(2)
            .multilineTextAlignment(.leading)

            if let missing = episode.missingEpisode {
                Text(verbatim: missing.message)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.65))
            }

            if let facts = Self.factsLine(for: episode) {
                Text(facts)
                    .font(.system(size: Self.captionSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.46))
            }

            if let overview = episode.overview, !overview.isEmpty {
                Text(overview)
                    .font(.system(size: 22))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(maxWidth: 620, alignment: .leading)
            }
        }
    }

    /// Air date and runtime joined by a dot, or nil when neither is known.
    private static func factsLine(for episode: PlayerNextUpEpisode) -> String? {
        var facts: [String] = []
        if let airDate = episode.airDate, !airDate.isEmpty {
            facts.append((try? Date(airDate, strategy: .iso8601))?.formatted(date: .abbreviated, time: .omitted) ?? airDate)
        }
        if let minutes = episode.runtime, minutes > 0 {
            facts.append(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }

    private var tvActions: some View {
        // The spacing leaves room for the primary pill's focus growth and
        // outline so the countdown never runs into it.
        HStack(alignment: .center, spacing: 24) {
            if hasPlayButton {
                // The detail pages' glass Play pill, kept wide. Its bright
                // rim shows focus.
                TVDetailExpandingButton(
                    systemImage: playIcon,
                    isExpanded: true,
                    isFocused: focus == .playNow,
                    isPressed: playNowPressed,
                    isEnabled: !player.isNextUpTransitioning
                ) {
                    Text(playTitle)
                } control: {
                    Button {
                        player.playNextEpisodeNow()
                    } label: {
                        TVDetailCircleHitArea()
                    }
                    .buttonStyle(TVDetailInvisibleControlStyle { playNowPressed = $0 })
                    .focusEffectDisabled()
                    .disabled(player.isNextUpTransitioning)
                    .focused($focus, equals: .playNow)
                    .prefersDefaultFocus(true, in: defaultFocusNamespace)
                    .accessibilityLabel(playTitle)
                }
            }
            countdown

            // The same glass circle as the detail pages' other actions.
            TVDetailCircleButton(
                title: "Close Player",
                systemImage: "xmark",
                isFocused: focus == .close,
                isPressed: closePressed
            ) {
                Button(action: onClose) {
                    TVDetailCircleHitArea()
                }
                .buttonStyle(TVDetailInvisibleControlStyle { closePressed = $0 })
                .focusEffectDisabled()
                .focused($focus, equals: .close)
                .prefersDefaultFocus(!hasPlayButton && videoEnded, in: defaultFocusNamespace)
                .accessibilityLabel("Close Player")
            }
        }
        .onMoveCommand { direction in
            player.noteViewer()
            switch direction {
            case .up:
                // The mini player is above and to the right.
                focus = .preview
            case .down where hasNextEpisode:
                // The auto-play toggle only exists with a next episode.
                focus = .autoPlay
            default:
                break
            }
        }
    }

    /// Play Now when there's a next episode, or Try Again in its place, else
    /// the mini player while the video is still going, else Close.
    private var preferredFocus: Focus {
        if hasPlayButton { return .playNow }
        return videoEnded ? .close : .preview
    }

    /// Where focus lands in the action row when it arrives from elsewhere.
    var actionFocus: Focus {
        hasPlayButton ? .playNow : .close
    }

    /// Moves focus to the preferred action the first time there's something
    /// to show: a next episode, or the end of the search for one.
    func focusFirstActionOnce() {
        guard !initialFocusRequested, hasNextEpisode || !isFindingEpisode else { return }
        initialFocusRequested = true
        Task { @MainActor in
            await Task.yield()
            focus = preferredFocus
        }
    }
}
#endif
