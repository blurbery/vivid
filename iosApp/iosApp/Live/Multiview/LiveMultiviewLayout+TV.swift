#if os(tvOS)
import CoreGraphics

/// DESIGN's own numbers for a 1920 by 1080 screen, which every Apple TV lays
/// out at. There are 18 points between pictures and 23 at each side, and the
/// small ones together are always as tall as the large one.
extension LiveMultiviewLayout {
    static func tvPlaces(_ count: Int, _ stage: LiveMultiview.Stage, in room: Room) -> [Place] {
        guard count > 0 else { return [] }
        let count = min(count, LiveMultiview.most)
        var frames = stage == .choosing ? choosing[count - 1] : watching[count - 1]
        let fills = stage == .fullScreen || (stage == .watching && count == 1)
        if fills { frames[0] = CGRect(x: 0, y: 0, width: 1920, height: 1080) }
        let scale = room.size.width > 0 ? room.size.width / 1920 : 1
        return frames.enumerated().map { place, frame in
            var frame = frame
            if room.isRightToLeft { frame.origin.x = 1920 - frame.maxX }
            return Place(frame: scale == 1 ? frame : frame.applying(CGAffineTransform(scaleX: scale, y: scale)),
                         cornerRadius: (place > 0 ? 14 : fills ? 0 : 20) * scale)
        }
    }

    private static let watching: [[CGRect]] = [
        [CGRect(x: 0, y: 0, width: 1920, height: 1080)],
        [CGRect(x: 23, y: 189, width: 1248, height: 702), CGRect(x: 1289, y: 369, width: 608, height: 342)],
        [CGRect(x: 23, y: 189, width: 1248, height: 702), CGRect(x: 1289, y: 189, width: 608, height: 342), CGRect(x: 1289, y: 549, width: 608, height: 342)],
        [CGRect(x: 23, y: 144, width: 1408, height: 792), CGRect(x: 1449, y: 144, width: 448, height: 252),
         CGRect(x: 1449, y: 414, width: 448, height: 252), CGRect(x: 1449, y: 684, width: 448, height: 252)]
    ]

    /// The large one is always 1120 by 630.
    private static let choosing: [[CGRect]] = [
        [CGRect(x: 400, y: 40, width: 1120, height: 630)],
        [CGRect(x: 119, y: 40, width: 1120, height: 630), CGRect(x: 1257, y: 202, width: 544, height: 306)],
        [CGRect(x: 119, y: 40, width: 1120, height: 630), CGRect(x: 1257, y: 40, width: 544, height: 306), CGRect(x: 1257, y: 364, width: 544, height: 306)],
        [CGRect(x: 215, y: 40, width: 1120, height: 630), CGRect(x: 1353, y: 40, width: 352, height: 198),
         CGRect(x: 1353, y: 256, width: 352, height: 198), CGRect(x: 1353, y: 472, width: 352, height: 198)]
    ]
}
#endif
