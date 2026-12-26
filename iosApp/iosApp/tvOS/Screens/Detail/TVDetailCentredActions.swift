#if os(tvOS)
import SwiftUI

/// Watchlist, then Edition, Shuffle or Watched, Play, Audio & Subtitles, and More, centred
/// under the synopsis. No button changes size: focus lifts one and lights its
/// rim, and the line under the row says what it's set to.
struct TVDetailCentredActionRow<MoreMenu: View>: View {
    let play: TVDetailPlayAction
    /// Nil for a title with one edition, which has no Edition button.
    let edition: TVDetailEditionInputs?
    /// Series only.
    let shuffle: TVDetailShuffleInputs?
    /// Takes Edition's place on a movie with one edition, so there are always
    /// two buttons on each side of Play.
    let watched: TVDetailWatchedInputs?
    let selectors: TVDetailSelectorInputs
    let inWatchlist: Bool
    let onToggleWatchlist: () -> Void
    /// The version chosen in More.
    let versionLabel: String
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let scope: Namespace.ID
    let claimKey: TVDetailFocusClaimKey
    /// Whether Play is where focus belongs when it comes back to the row.
    let prefersPlay: Bool
    let onNewPage: () -> Void
    @ViewBuilder let moreMenu: () -> MoreMenu

    @State private var playSize: CGSize = .zero

    var body: some View {
        // The two sides share what Play leaves, so Play stays in the middle of
        // the screen however many buttons a title has.
        HStack(spacing: 24) {
            HStack(spacing: 24) {
                TVDetailCentredButton(
                    systemImage: inWatchlist ? "bookmark.fill" : "bookmark", target: .watchlist, focus: focus,
                    label: inWatchlist ? Text("Remove from watchlist") : Text("Add to watchlist"), action: onToggleWatchlist
                )
                if let shuffle {
                    TVDetailCentredButton(systemImage: "shuffle", target: .shuffle, focus: focus,
                                          label: Text("Shuffle"), value: shuffle.countLabel, action: shuffle.action)
                } else if let edition {
                    editionMenu(edition)
                } else if let watched {
                    TVDetailCentredButton(
                        systemImage: watched.isWatched ? "checkmark.circle.fill" : "checkmark.circle", target: .watched, focus: focus,
                        label: watched.isWatched ? Text("Mark as Unwatched") : Text("Mark as Watched"), action: watched.action
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

            TVDetailCentredPlayButton(action: play, focus: focus, scope: scope, prefersFocus: prefersPlay)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { playSize = $0 }

            HStack(spacing: 24) {
                // A series has Shuffle in Edition's place, so an episode with
                // more than one edition gets its button here.
                if shuffle != nil, let edition {
                    editionMenu(edition)
                }
                TVDetailTracksButton(inputs: selectors, focus: focus)
                TVDetailCentredMenu(systemImage: "ellipsis", target: .more, focus: focus, label: Text("More options"),
                                    value: String(localized: "Version \(versionLabel)"), items: moreMenu)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .focusSection()
        .modifier(TVDetailPlayClaim(playTitle: play.title, playIsLaidOut: playSize != .zero, focus: focus,
                                    scope: scope, claimKey: claimKey, onNewPage: onNewPage))
    }

    private func editionMenu(_ edition: TVDetailEditionInputs) -> some View {
        TVDetailCentredMenu(
            systemImage: "film", target: .edition, focus: focus,
            label: Text("Edition"), value: edition.current.map(TVDetailEditionInputs.rowText)
        ) {
            TVDetailEditionPicker(inputs: edition)
        }
    }
}

/// The bright edge a glass control takes when it has focus.
enum TVDetailGlassRim {
    static let gradient = LinearGradient(
        stops: [.init(color: .white, location: 0), .init(color: .white.opacity(0.55), location: 0.45),
                .init(color: .white.opacity(0.85), location: 1)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

/// The glass every button in the row is made of. The visible surface follows
/// the focus of an invisible control laid over it, which takes the presses
/// and speaks for it.
struct TVDetailCentredGlass<Control: View>: ViewModifier {
    let isFocused: Bool
    var isPressed = false
    /// How far focus enlarges the button.
    let lift: CGFloat
    @ViewBuilder let control: () -> Control

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color.white)
            .clipShape(Capsule())
            .vividGlass(in: Capsule(), tint: .black.opacity(0.26))
            .overlay {
                Capsule()
                    .strokeBorder(TVDetailGlassRim.gradient, lineWidth: 2.5)
                    .opacity(isFocused ? 1 : 0)
            }
            .shadow(color: .black.opacity(isFocused ? 0.36 : 0), radius: isFocused ? 20 : 0, y: isFocused ? 8 : 0)
            .accessibilityHidden(true)
            .overlay { control() }
            .scaleEffect(isPressed ? 0.95 : isFocused ? lift : 1)
            .animation(.smooth(duration: 0.28, extraBounce: 0), value: isFocused)
            .animation(.easeOut(duration: VividTheme.fastDuration), value: isPressed)
    }
}

/// A round button's symbol.
private struct TVDetailCentredSymbol: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 27, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 78, height: 78)
    }
}

/// A round button that does one thing.
struct TVDetailCentredButton: View {
    let systemImage: String
    let target: TVDetailHeroFocus
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let label: Text
    /// What it's set to, as the line under the row shows it.
    var value: String? = nil
    let action: () -> Void

    @State private var isPressed = false

    var body: some View {
        TVDetailCentredSymbol(systemImage: systemImage)
            .modifier(TVDetailCentredGlass(isFocused: focus.wrappedValue == target, isPressed: isPressed, lift: 1.12) {
                Button(action: action) {
                    TVDetailCircleHitArea()
                }
                .buttonStyle(TVDetailInvisibleControlStyle { isPressed = $0 })
                .focusEffectDisabled()
                .focused(focus, equals: target)
                .accessibilityLabel(label)
                .accessibilityValue(Text(verbatim: value ?? ""))
            })
    }
}

/// A round button that opens a system menu.
struct TVDetailCentredMenu<Items: View>: View {
    let systemImage: String
    let target: TVDetailHeroFocus
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let label: Text
    var value: String? = nil
    @ViewBuilder let items: () -> Items

    var body: some View {
        TVDetailCentredSymbol(systemImage: systemImage)
            .modifier(TVDetailCentredGlass(isFocused: focus.wrappedValue == target, lift: 1.12) {
                Menu(content: items) {
                    TVDetailCircleHitArea()
                }
                .menuStyle(.button)
                .buttonStyle(TVDetailInvisibleControlStyle())
                .focusEffectDisabled()
                .focused(focus, equals: target)
                .accessibilityLabel(label)
                .accessibilityValue(Text(verbatim: value ?? ""))
            })
    }
}

/// Play, or Resume over how far in the viewer is and the time left.
private struct TVDetailCentredPlayButton: View {
    let action: TVDetailPlayAction
    var focus: FocusState<TVDetailHeroFocus?>.Binding
    let scope: Namespace.ID
    let prefersFocus: Bool

    @State private var isPressed = false

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "play.fill")
                .font(.system(size: 27, weight: .semibold))
            label
        }
        .padding(.leading, 34)
        .padding(.trailing, 40)
        .frame(minWidth: 310)
        .frame(height: TVDetailCentredLayout.actionsHeight)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(action.title == nil ? 0.55 : 1)
        .modifier(TVDetailCentredGlass(
            isFocused: focus.wrappedValue == .play, isPressed: isPressed || action.waiting, lift: 1.04
        ) {
            // Play stays focusable while the title loads, as a disabled
            // control can't hold focus. Series pages can keep one press.
            Button {
                if !action.waiting { action.play() }
            } label: {
                TVDetailCircleHitArea()
            }
            .buttonStyle(TVDetailInvisibleControlStyle { isPressed = $0 })
            .focusEffectDisabled()
            .focused(focus, equals: .play)
            .prefersDefaultFocus(prefersFocus, in: scope)
            .accessibilityLabel(spokenLabel)
            .contextMenu {
                if action.offersStartOver {
                    TVDetailMoreMenuRows.startOver(action: action.startOver)
                }
                if let shuffle = action.shuffle {
                    TVDetailMoreMenuRows.shuffle(action: shuffle)
                }
            }
        })
    }

    @ViewBuilder
    private var label: some View {
        if let progress = action.progress {
            VStack(alignment: .leading, spacing: 1) {
                title
                    .frame(height: 34)
                HStack(spacing: 12) {
                    Capsule()
                        .fill(Color.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(Color.white)
                                .frame(width: 92 * min(max(progress.fraction, 0), 1))
                        }
                        .frame(width: 92, height: 6)
                        .clipShape(Capsule())
                    Text(Self.timeLeft(progress.minutesRemaining))
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Color.vividTextBody)
                        .monospacedDigit()
                }
                .frame(height: 26)
            }
        } else {
            title
        }
    }

    private var title: some View {
        Text(verbatim: shownTitle)
            .font(.system(size: 31, weight: .semibold))
            .lineLimit(1)
    }

    /// The bar under a movie's Resume already shows where it resumes from.
    private var shownTitle: String {
        if let progress = action.progress, progress.episodeLabel == nil { return String(localized: "Resume") }
        return action.title ?? String(localized: "Play")
    }

    private var spokenLabel: Text {
        guard let progress = action.progress else { return Text(verbatim: shownTitle) }
        return Text(verbatim: "\(shownTitle), \(Self.timeLeft(progress.minutesRemaining))")
    }

    private static func timeLeft(_ minutes: Int) -> String {
        minutes >= 60
            ? String(localized: "\(minutes / 60) hr \(minutes % 60) min left")
            : String(localized: "\(minutes) min left")
    }
}
#endif
