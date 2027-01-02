import CoreGraphics

/// Where the pictures go. Plain numbers in and out, so they can be tested.
/// `LiveMultiviewLayout+TV.swift` and `LiveMultiviewLayout+Touch.swift` have
/// the numbers.
enum LiveMultiviewLayout {
    /// How the pictures share the screen. The viewer changes it under them.
    enum Style: CaseIterable, Sendable {
        /// One large, and the others small beside it.
        case large
        /// All the same size, each in a spot it keeps.
        case even
    }

    struct Room: Equatable, Sendable {
        /// The whole screen, or Vivid's part of it.
        var size: CGSize
        /// What the system keeps for itself at each side.
        var top: CGFloat = 0
        var left: CGFloat = 0
        var bottom: CGFloat = 0
        var right: CGFloat = 0
        /// Where a half-folded iPhone Duo folds, across the screen.
        var crease: CGRect?
        /// The large picture is at the right.
        var isRightToLeft = false
    }

    struct Place: Equatable, Sendable {
        var frame: CGRect
        var cornerRadius: CGFloat
    }

    /// Which picture is in front where two overlap on their way: one that a
    /// finger carries, then the large one, as it's the one that grows, then the
    /// small ones in order. None share a depth, so what's drawn over one never
    /// falls on another.
    static func depth(_ place: Int, isCarried: Bool) -> Double { isCarried ? 2 : place == 0 ? 1 : -Double(place) / 100 }
    /// From a picture's depth to what belongs to it, and less than to the next.
    static let overPicture = 0.005

    /// One place for each picture, the large one first, or from the top when
    /// they're even. Every one is 16:9 but full screen's, and then the others
    /// keep the places they'd go back to. `filling` is the one that fills it.
    static func places(_ count: Int, _ stage: LiveMultiview.Stage, _ style: Style = .large, filling: Int = 0, in room: Room) -> [Place] {
        #if os(tvOS)
        tvPlaces(count, stage, style, filling: filling, in: room)
        #else
        touchPlaces(count, stage, style, filling: filling, in: room)
        #endif
    }
}
