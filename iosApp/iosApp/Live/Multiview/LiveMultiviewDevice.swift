import Foundation

/// How many pictures a device shows, as blurbery set them on 1 January 2027
/// for Apple TV. iPhone and iPad go by their memory.
enum LiveMultiviewDevice {
    static let limit = limit(model: model, memory: ProcessInfo.processInfo.physicalMemory)

    /// Nil for none at all.
    static func limit(model: String, memory: UInt64) -> Int? {
        if model.hasPrefix("AppleTV") {
            // HD and 4K (1st generation): none. 4K (2nd generation): two. The
            // ones since, and any to come: four.
            let number = model.dropFirst("AppleTV".count).split(separator: ",").first.flatMap { Int($0) } ?? 0
            return number < 11 ? nil : number == 11 ? 2 : LiveMultiview.most
        }
        // A 6 GB device says a little less than that of itself.
        return memory >= 5 * 1_073_741_824 ? LiveMultiview.most : 2
    }

    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
