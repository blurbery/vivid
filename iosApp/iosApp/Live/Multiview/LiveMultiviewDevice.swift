import Foundation

/// How many pictures a device shows, as blurbery set them on 1 and 2 January
/// 2027 for Apple TV. iPhone and iPad go by their memory.
enum LiveMultiviewDevice {
    static let limit = limit(model: model, memory: ProcessInfo.processInfo.physicalMemory)
    /// How many may be on once one of them is 4K.
    static let limitWithFourK = limitWithFourK(model: model, limit: limit ?? 1)
    static let isTight = isTight(model: model)

    /// Nil for none at all.
    static func limit(model: String, memory: UInt64) -> Int? {
        if model.hasPrefix("AppleTV") {
            // HD: none. 4K (1st generation): two. The ones since, and any to
            // come: four.
            let number = model.dropFirst("AppleTV".count).split(separator: ",").first.flatMap { Int($0) } ?? 0
            return number < 6 ? nil : number == 6 ? 2 : LiveMultiview.most
        }
        // A 6 GB device says a little less than that of itself.
        return memory >= 5 * 1_073_741_824 ? LiveMultiview.most : 2
    }

    /// A 4K picture takes the room of more than one: one other beside it at
    /// most, and none where two are the most or the device is tight.
    static func limitWithFourK(model: String, limit: Int) -> Int { limit > 2 && !isTight(model: model) ? 2 : 1 }

    /// Apple TV 4K (1st and 2nd generation): their pictures take nearly all
    /// they decode, with less memory than the ones since.
    static func isTight(model: String) -> Bool { model.hasPrefix("AppleTV6,") || model.hasPrefix("AppleTV11,") }

    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
