#if os(tvOS)
import CoreGraphics

/// DESIGN's own numbers for a 1920 by 1080 screen, which every Apple TV lays
/// out at. There are 18 points between pictures. With a large one there are 23
/// at each side, and the small ones together are as tall as it is.
extension LiveMultiviewLayout {
    static func tvPlaces(_ count: Int, _ stage: LiveMultiview.Stage, _ style: Style, filling: Int, in room: Room) -> [Place] {
        guard count > 0 else { return [] }
        let count = min(count, LiveMultiview.most), isEven = style == .even && count > 1
        let all = switch (stage == .choosing, isEven) {
        case (true, false): choosing
        case (false, false): watching
        case (true, true): evenChoosing
        case (false, true): evenWatching
        }
        var frames = all[count - 1]
        let fills = stage == .fullScreen || (stage == .watching && count == 1), full = fills && frames.indices.contains(filling) ? filling : nil
        if let full { frames[full] = CGRect(x: 0, y: 0, width: 1920, height: 1080) }
        let scale = room.size.width > 0 ? room.size.width / 1920 : 1
        return frames.enumerated().map { place, frame in
            var frame = frame
            if room.isRightToLeft { frame.origin.x = 1920 - frame.maxX }
            return Place(frame: scale == 1 ? frame : frame.applying(CGAffineTransform(scaleX: scale, y: scale)),
                         cornerRadius: (place == full ? 0 : place > 0 || isEven ? 14 : 20) * scale)
        }
    }

    private static let watching: [[CGRect]] = [
        [CGRect(x: 0, y: 0, width: 1920, height: 1080)],
        [CGRect(x: 23, y: 189, width: 1248, height: 702), CGRect(x: 1289, y: 369, width: 608, height: 342)],
        [CGRect(x: 23, y: 189, width: 1248, height: 702), CGRect(x: 1289, y: 189, width: 608, height: 342), CGRect(x: 1289, y: 549, width: 608, height: 342)],
        [CGRect(x: 23, y: 144, width: 1408, height: 792), CGRect(x: 1449, y: 144, width: 448, height: 252),
         CGRect(x: 1449, y: 414, width: 448, height: 252), CGRect(x: 1449, y: 684, width: 448, height: 252)]
    ]

    /// With the layouts to choose from under them, the large one is always
    /// 1024 by 576.
    private static let choosing: [[CGRect]] = [
        [CGRect(x: 400, y: 40, width: 1120, height: 630)],
        [CGRect(x: 191, y: 24, width: 1024, height: 576), CGRect(x: 1233, y: 172.5, width: 496, height: 279)],
        [CGRect(x: 191, y: 24, width: 1024, height: 576), CGRect(x: 1233, y: 24, width: 496, height: 279), CGRect(x: 1233, y: 321, width: 496, height: 279)],
        [CGRect(x: 279, y: 24, width: 1024, height: 576), CGRect(x: 1321, y: 24, width: 320, height: 180),
         CGRect(x: 1321, y: 222, width: 320, height: 180), CGRect(x: 1321, y: 420, width: 320, height: 180)]
    ]

    /// Three or four fill the screen from top to bottom, and the name and the
    /// button show over the lowest.
    private static let evenWatching: [[CGRect]] = [
        watching[0],
        [CGRect(x: 23, y: 279, width: 928, height: 522), CGRect(x: 969, y: 279, width: 928, height: 522)],
        [CGRect(x: 39, y: 18, width: 912, height: 513), CGRect(x: 969, y: 18, width: 912, height: 513), CGRect(x: 504, y: 549, width: 912, height: 513)],
        [CGRect(x: 39, y: 18, width: 912, height: 513), CGRect(x: 969, y: 18, width: 912, height: 513),
         CGRect(x: 39, y: 549, width: 912, height: 513), CGRect(x: 969, y: 549, width: 912, height: 513)]
    ]

    private static let evenChoosing: [[CGRect]] = [
        choosing[0],
        [CGRect(x: 119, y: 78, width: 832, height: 468), CGRect(x: 969, y: 78, width: 832, height: 468)],
        [CGRect(x: 455, y: 24, width: 496, height: 279), CGRect(x: 969, y: 24, width: 496, height: 279), CGRect(x: 712, y: 321, width: 496, height: 279)],
        [CGRect(x: 455, y: 24, width: 496, height: 279), CGRect(x: 969, y: 24, width: 496, height: 279),
         CGRect(x: 455, y: 321, width: 496, height: 279), CGRect(x: 969, y: 321, width: 496, height: 279)]
    ]
}
#endif
