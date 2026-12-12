import SwiftUI
#if os(iOS)
import UIKit
#endif

extension View {
    /// Liquid Glass behind the view in `shape`. Before iOS 26 the view sits on
    /// ultra-thin material instead, and the tint and interactivity are ignored.
    /// On iPhone and iPad every glass surface uses the glass first made for
    /// the iPhone Duo, shaded towards the platter behind its status icons,
    /// and the tint is ignored; see `duoPlatterGlass(in:interactive:)`.
    @ViewBuilder
    func vividGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if os(tvOS)
        glassEffect(GlassRecipe.make(tint: tint, interactive: interactive), in: shape)
        #else
        if #available(iOS 26, *) {
            if PhoneDuo.usesPlatterGlass {
                duoPlatterGlass(in: shape, interactive: interactive)
            } else {
                glassEffect(GlassRecipe.make(tint: tint, interactive: interactive), in: shape)
            }
        } else {
            background(.ultraThinMaterial, in: shape)
        }
        #endif
    }

    /// Glass for surfaces over live video. iOS 18 to 25, and Apple TV models
    /// that can't sample video smoothly, get a flat dark fill instead.
    @ViewBuilder
    func vividPlayerGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if os(tvOS)
        if AppleTVPerformanceClass.isLowPower {
            background(GlassRecipe.flatPlayerFill, in: shape)
        } else {
            vividGlass(in: shape, tint: tint, interactive: interactive)
        }
        #else
        if #available(iOS 26, *) {
            vividGlass(in: shape, tint: tint, interactive: interactive)
        } else {
            background(GlassRecipe.flatPlayerFill, in: shape)
        }
        #endif
    }

    /// The emphasised glass of a menu's main action, with a bright rim on
    /// Apple TV. iPhone and iPad leave the rim off, matching the platter
    /// glass.
    func vividPrimaryGlass(in shape: some InsettableShape) -> some View {
        vividGlass(in: shape, tint: .black.opacity(0.26), interactive: true)
            .overlay {
                shape.strokeBorder(LinearGradient.vividPrimaryRim, lineWidth: 1)
                    .opacity(PhoneDuo.usesPlatterGlass ? 0 : 1)
            }
    }
}

#if os(iOS)
extension View {
    /// Glass close to what iOS draws behind the iPhone Duo's camera and status
    /// icons: UIKit's regular Liquid Glass under a 30% black shade, which
    /// brings it down towards the platter's darker body. Every glass surface
    /// on iPhone and iPad uses this. Colour tints are left out, so the surfaces
    /// stay as neutral as the platter.
    @available(iOS 26, *)
    func duoPlatterGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        let corners = DuoPlatterGlass.Corners(shape)
        return background {
            Group {
                if corners == .clipped {
                    DuoPlatterGlass(corners: corners, interactive: interactive)
                        .clipShape(shape)
                } else {
                    DuoPlatterGlass(corners: corners, interactive: interactive)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

@available(iOS 26, *)
private struct DuoPlatterGlass: UIViewRepresentable {
    /// The shape's corners in UIKit's terms. Shapes UIKit can't describe are
    /// clipped by SwiftUI instead.
    enum Corners: Equatable {
        case capsule
        case radius(CGFloat)
        case clipped

        init(_ shape: some Shape) {
            switch shape {
            case is Capsule, is Circle: self = .capsule
            case let rounded as RoundedRectangle: self = .radius(rounded.cornerSize.width)
            case is Rectangle: self = .radius(0)
            default: self = .clipped
            }
        }
    }

    let corners: Corners
    let interactive: Bool

    private static let platterShade = UIColor.black.withAlphaComponent(0.3)

    /// What the view was last set up with. SwiftUI updates this view every
    /// time the surface in front of it redraws, and the glass only needs
    /// setting up again when its shape or interactivity changes.
    final class Coordinator {
        var applied: (corners: Corners, interactive: Bool)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView()
        view.isUserInteractionEnabled = false
        // Keep the glass under the SwiftUI content drawn in front of it.
        view.layer.zPosition = -1
        apply(to: view)
        context.coordinator.applied = (corners, interactive)
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        if let applied = context.coordinator.applied, applied == (corners, interactive) { return }
        apply(to: view)
        context.coordinator.applied = (corners, interactive)
    }

    private func apply(to view: UIVisualEffectView) {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = interactive
        view.effect = effect
        let configuration: UICornerConfiguration = switch corners {
        case .capsule: .capsule()
        case .radius(let radius): .uniformCorners(radius: .fixed(radius))
        case .clipped: .uniformCorners(radius: .fixed(0))
        }
        view.cornerConfiguration = configuration
        // The platter's body is darker than regular glass and has no bright
        // rim: on a flat dark page it disappears. This shade over the glass
        // brings Vivid's surfaces down to it.
        view.contentView.backgroundColor = Self.platterShade
        view.contentView.cornerConfiguration = configuration
        view.contentView.clipsToBounds = true
    }
}

/// The system glass button style, redrawn on the platter glass: the
/// label padded in a capsule, dimming while pressed.
@available(iOS 26, *)
struct DuoPlatterGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .duoPlatterGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
#endif

extension LinearGradient {
    /// The bright rim of primary glass: strongest at the top-leading and
    /// bottom-trailing corners.
    static let vividPrimaryRim = LinearGradient(
        colors: [.white.opacity(0.65), .white.opacity(0.14), .white.opacity(0.38)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

private enum GlassRecipe {
    static let flatPlayerFill = Color(.sRGB, white: 0.10, opacity: 0.88)

    @available(iOS 26, tvOS 26, *)
    static func make(tint: Color?, interactive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

#if os(tvOS)
/// Apple TV models before the Apple TV 4K (3rd generation) report a machine
/// string of `AppleTV13,x` or lower. A simulator reports the Mac's own string,
/// so it never counts as low power.
private enum AppleTVPerformanceClass {
    static let isLowPower: Bool = {
        var info = utsname()
        guard uname(&info) == 0 else { return false }
        let machine = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return isLowPower(machine: machine)
    }()

    static func isLowPower(machine: String) -> Bool {
        let prefix = "AppleTV"
        guard machine.hasPrefix(prefix) else { return false }
        let generation = machine.dropFirst(prefix.count).prefix { $0.isASCII && $0.isNumber }
        let number = Int(generation) ?? 0
        return (1...13).contains(number)
    }
}
#endif
