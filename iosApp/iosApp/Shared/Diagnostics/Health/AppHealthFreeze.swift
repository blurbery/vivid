#if os(iOS) || os(tvOS)
import Darwin
import Foundation
import MachO

/// Where the main thread was during one freeze, sampled by the watchdog.
/// Holds image names, image UUIDs and offsets only: no addresses, no stack
/// contents and no symbol names.
///
/// Kept apart from a report's `callStackTree`, which is MetricKit's. That one
/// feeds the report's group and issue ID and decides whether a MetricKit
/// crash can still be folded in, none of which a freeze's stack may change.
struct AppHealthFreeze: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable {
        /// How long the main thread had been stuck when this was first seen.
        let afterMs: Int
        /// How many samples in a row were identical. More than one means it
        /// was stuck in one place rather than busy.
        let count: Int
        /// Innermost first. Neighbouring frames in one image share a line,
        /// such as `Vivid +0x1a2b3c +0x1f00`, each the offset from the start
        /// of that image. The first offset is where the thread was; the rest
        /// are return addresses.
        let frames: [String]
        /// The link register, when it isn't already the second frame. The
        /// true caller when the first frame is a system call; otherwise
        /// usually out of date.
        let linkRegister: String?
    }

    let recordedAt: Date
    /// Nil when the app ended before the freeze did.
    let durationMs: Int?
    /// The build whose dSYM matches. A repeat can come from a later build
    /// than the report it is counted on.
    let build: String
    /// UUIDs of the images named in the samples.
    let images: [String: String]
    let samples: [Sample]
    /// Matches freezes stuck in the same place in Vivid's own code.
    let signature: String
}

/// Turns raw samples into an `AppHealthFreeze`. Looking an address up can
/// wait on a dyld lock, so never call it on the watchdog's queue.
enum AppHealthFreezeBuilder {
    struct Image: Equatable {
        let name: String
        let uuid: String
        let base: UInt
        /// Whether it is Vivid's own code or a library shipped inside the app.
        let isInApp: Bool
    }

    /// Different freezes kept on one report.
    static let maxFreezes = 3
    // A deep SwiftUI stack is cut in the middle: the inner end says what was
    // running, the outer end what started it, and Vivid's own frames are kept
    // wherever they are.
    static let innerFrames = 80
    static let outerFrames = 40
    static let middleAppFrames = 40
    private static let offsetsPerLine = 8

    private struct Frame: Equatable {
        /// Nil when the address isn't in any loaded image.
        let image: Image?
        let offset: UInt
    }

    static func freeze(
        from raw: [MainThreadStackSampler.RawSample],
        recordedAt: Date,
        durationMs: Int?,
        build: String,
        locate: (UInt) -> Image? = loadedImage
    ) -> AppHealthFreeze? {
        guard !raw.isEmpty else { return nil }
        var known: [UInt: Frame] = [:]
        func frame(_ address: UInt) -> Frame {
            if let frame = known[address] { return frame }
            let image = locate(address)
            let frame = Frame(image: image, offset: image.map { address >= $0.base ? address - $0.base : 0 } ?? 0)
            known[address] = frame
            return frame
        }
        var names = ImageNames()
        var samples: [AppHealthFreeze.Sample] = []
        var stacks: [[Frame]] = []
        var index = 0
        while index < raw.count {
            let first = raw[index]
            var count = 1
            while index + count < raw.count, first.isSamePlace(as: raw[index + count]) { count += 1 }
            index += count
            let stack = first.addresses.map(frame)
            var lines = lines(for: stack, names: &names)
            if first.isCutShort { lines.append("(more frames not read)") }
            var linkRegister: String?
            var place = stack
            if first.linkRegister != 0, !first.addresses.prefix(2).contains(first.linkRegister) {
                let caller = frame(first.linkRegister)
                if let image = caller.image {
                    linkRegister = "\(names.name(for: image)) \(hex(caller.offset))"
                    // A system call keeps no frame, so the line of Vivid's
                    // that made it is only here. With Vivid's own code
                    // running, it may be left over from an earlier call.
                    if image.isInApp, stack.first?.image?.isInApp != true { place.insert(caller, at: 0) }
                }
            }
            stacks.append(place)
            samples.append(.init(afterMs: first.stalledMs, count: count, frames: lines, linkRegister: linkRegister))
        }
        return AppHealthFreeze(
            recordedAt: recordedAt, durationMs: durationMs, build: build,
            images: names.uuids, samples: samples, signature: signature(of: stacks))
    }

    /// `kept` with `new` added, unless the same place in the app is already
    /// there or there are enough already.
    static func adding(_ new: [AppHealthFreeze]?, to kept: [AppHealthFreeze]?) -> [AppHealthFreeze]? {
        guard let new else { return kept }
        var result = kept ?? []
        for freeze in new where result.count < maxFreezes {
            if !result.contains(where: { $0.signature == freeze.signature && $0.build == freeze.build }) {
                result.append(freeze)
            }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Frames

    private static func lines(for stack: [Frame], names: inout ImageNames) -> [String] {
        var lines: [String] = []
        var lineImage: Image?
        var lineOffsets = 0
        var omitted = 0
        var middleKept = 0
        func closeGap() {
            guard omitted > 0 else { return }
            lines.append("(\(omitted) frames left out)")
            omitted = 0
            lineOffsets = 0
        }
        for (index, frame) in stack.enumerated() {
            if index >= innerFrames, index < stack.count - outerFrames {
                guard frame.image?.isInApp == true, middleKept < middleAppFrames else {
                    omitted += 1
                    continue
                }
                middleKept += 1
            }
            closeGap()
            guard let image = frame.image else {
                lines.append("(unknown)")
                lineOffsets = 0
                continue
            }
            if lineOffsets > 0, lineOffsets < offsetsPerLine, lineImage == image {
                lines[lines.count - 1] += " \(hex(frame.offset))"
                lineOffsets += 1
            } else {
                lines.append("\(names.name(for: image)) \(hex(frame.offset))")
                lineImage = image
                lineOffsets = 1
            }
        }
        return lines
    }

    /// Made from the app's own frames, because the system frames under them
    /// differ from one look to the next. The outermost run is the app's
    /// `main`, which every stack has. With nothing else of the app's on the
    /// stack, every frame counts.
    private static func signature(of stacks: [[Frame]]) -> String {
        var places = Set<String>()
        for stack in stacks {
            var rest = stack[...]
            while let last = rest.last, last.image?.isInApp != true { rest.removeLast() }
            while let last = rest.last, last.image?.isInApp == true { rest.removeLast() }
            let own = rest.filter { $0.image?.isInApp == true }
            places.insert((own.isEmpty ? stack : own).map { "\($0.image?.name ?? "")\(hex($0.offset))" }.joined(separator: " "))
        }
        return DiagnosticsSHA256.shortHex(data: Data(places.sorted().joined(separator: "|").utf8), count: 12)
    }

    private static func hex(_ offset: UInt) -> String { "+0x" + String(offset, radix: 16) }

    /// One name per image, so a second image with the same name can't be
    /// read as the first.
    private struct ImageNames {
        private(set) var uuids: [String: String] = [:]

        mutating func name(for image: Image) -> String {
            var name = image.name
            var copy = 1
            while let uuid = uuids[name], uuid != image.uuid {
                copy += 1
                name = "\(image.name) (\(copy))"
            }
            uuids[name] = image.uuid
            return name
        }
    }

    // MARK: - Images

    private static let appPath = withoutPrivate(Bundle.main.bundlePath) + "/"

    /// `/var` is a link to `/private/var`, and the bundle and dyld needn't
    /// use the same one.
    private static func withoutPrivate(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    static func loadedImage(containing address: UInt) -> Image? {
        var info = Dl_info()
        guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0,
              let base = info.dli_fbase, let path = info.dli_fname.map({ String(cString: $0) }) else { return nil }
        return Image(
            name: MetricKitReportSummariser.binaryNameToken(path.split(separator: "/").last.map(String.init) ?? ""),
            uuid: uuid(ofImageAt: base) ?? "unknown",
            base: UInt(bitPattern: base),
            isInApp: withoutPrivate(path).hasPrefix(appPath))
    }

    private static func uuid(ofImageAt base: UnsafeMutableRawPointer) -> String? {
        let header = base.load(as: mach_header_64.self)
        guard header.magic == MH_MAGIC_64 else { return nil }
        var offset = MemoryLayout<mach_header_64>.size
        let end = offset + Int(header.sizeofcmds)
        for _ in 0..<header.ncmds {
            guard offset + MemoryLayout<load_command>.size <= end else { return nil }
            let command = base.load(fromByteOffset: offset, as: load_command.self)
            guard command.cmdsize >= UInt32(MemoryLayout<load_command>.size) else { return nil }
            if command.cmd == UInt32(LC_UUID), offset + MemoryLayout<uuid_command>.size <= end {
                return UUID(uuid: base.load(fromByteOffset: offset, as: uuid_command.self).uuid).uuidString
            }
            offset += Int(command.cmdsize)
        }
        return nil
    }
}

private extension MainThreadStackSampler.RawSample {
    /// The same stack, whenever it was taken.
    func isSamePlace(as other: Self) -> Bool {
        addresses == other.addresses && linkRegister == other.linkRegister
    }
}
#endif
