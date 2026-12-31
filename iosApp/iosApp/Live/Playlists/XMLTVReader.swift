import Compression
import Foundation
import zlib

/// Unpacks a downloaded guide a piece at a time. What it is comes from its
/// first bytes: services give gzip any name and type they like.
struct XMLTVFile {
    enum Failure: Error, Equatable {
        /// Packed some way Vivid doesn't read, such as zip.
        case unsupported
        /// Unpacks to more than any real guide.
        case tooLarge
    }

    /// Far more than the largest guides unpack to. It stops a small file made
    /// to unpack for ever.
    static let largest = 6_000_000_000

    /// Hands over the file's text in pieces. False when the file ends early
    /// or is damaged, once everything before that has been handed over.
    /// `piece` gives the file a part at a time, and an empty one at its end.
    /// It throws to stop the reading.
    static func read(limit: Int = largest, piece: () throws -> Data, _ take: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        var first = try piece()
        // Enough to see what it is, however small the first part was.
        while first.count < 16 {
            let more = try piece()
            if more.isEmpty { break }
            first.append(more)
        }
        var total = 0
        func count(_ bytes: UnsafeRawBufferPointer) throws {
            total += bytes.count
            guard total <= limit else { throw Failure.tooLarge }
            try take(bytes)
        }
        func starts(_ mark: [UInt8]) -> Bool { first.starts(with: mark) }
        if starts([0x1F, 0x8B]) { return try unpack(piece, first, .gzip, count) }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return try unpack(piece, first, .xz, count) }
        // zip, bzip2, 7z, zstd and rar.
        let others: [[UInt8]] = [[0x50, 0x4B, 0x03, 0x04], [0x42, 0x5A, 0x68], [0x37, 0x7A, 0xBC, 0xAF], [0x28, 0xB5, 0x2F, 0xFD],
                                 [0x52, 0x61, 0x72, 0x21]]
        if others.contains(where: starts) { throw Failure.unsupported }
        var data = first
        while !data.isEmpty {
            try data.withUnsafeBytes(count)
            data = try piece()
        }
        return true
    }

    /// Both can hold several packed parts one after another, which read as one.
    private static func unpack(_ piece: () throws -> Data, _ first: Data, _ packing: XMLTVUnpacker.Packing,
                               _ take: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        var input = first, isAtEnd = false
        func more() throws {
            let data = try piece()
            if data.isEmpty { isAtEnd = true } else { input.append(data) }
        }
        let size = 256 * 1024
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { output.deallocate() }
        let mark: [UInt8] = packing == .gzip ? [0x1F, 0x8B] : [0xFD, 0x37, 0x7A]
        var parts = 0
        while true {
            // The next part's beginning, with whatever pads the last one gone.
            repeat {
                input = Data(input.drop { $0 == 0 })
                if input.count < 16, !isAtEnd { try more() }
            } while input.count < 16 && !isAtEnd
            guard input.starts(with: mark) else { return parts > 0 }
            guard let part = XMLTVUnpacker(packing) else { throw Failure.unsupported }
            parts += 1
            var state = XMLTVUnpacker.State.more
            while state == .more {
                if input.isEmpty, !isAtEnd { try more() }
                let given = input.count
                let step = input.withUnsafeBytes { part.step($0, isLast: isAtEnd, output, size) }
                state = step.state
                input = step.used == given ? Data() : Data(input.dropFirst(step.used))
                if step.made > 0 { try take(UnsafeRawBufferPointer(start: output, count: step.made)) }
                // Nothing in, nothing out: the file stops part-way.
                if state == .more, step.used == 0, step.made == 0, isAtEnd { return false }
            }
            guard state == .done else { return false }
        }
    }
}

/// One packed part. The system reads both: gzip with zlib, which knows exactly
/// where a part ends, and xz with Compression.
private final class XMLTVUnpacker {
    enum Packing { case gzip, xz }
    enum State { case more, done, damaged }

    private let gzip: UnsafeMutablePointer<z_stream>?
    private let xz: UnsafeMutablePointer<compression_stream>?

    init?(_ packing: Packing) {
        switch packing {
        case .gzip:
            let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
            stream.initialize(to: z_stream())
            // The largest window, and 16 more for gzip's own header.
            guard inflateInit2_(stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                stream.deallocate()
                return nil
            }
            gzip = stream
            xz = nil
        case .xz:
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
                stream.deallocate()
                return nil
            }
            xz = stream
            gzip = nil
        }
    }

    deinit {
        if let gzip {
            inflateEnd(gzip)
            gzip.deallocate()
        }
        if let xz {
            compression_stream_destroy(xz)
            xz.deallocate()
        }
    }

    func step(_ input: UnsafeRawBufferPointer, isLast: Bool, _ output: UnsafeMutablePointer<UInt8>, _ size: Int) -> (used: Int, made: Int, state: State) {
        let bytes = input.bindMemory(to: UInt8.self).baseAddress
        if let gzip {
            gzip.pointee.next_in = UnsafeMutablePointer(mutating: bytes)
            gzip.pointee.avail_in = UInt32(input.count)
            gzip.pointee.next_out = output
            gzip.pointee.avail_out = UInt32(size)
            let result = inflate(gzip, Z_NO_FLUSH)
            // A step that could do nothing isn't damage.
            let state: State = result == Z_STREAM_END ? .done : result == Z_OK || result == Z_BUF_ERROR ? .more : .damaged
            return (input.count - Int(gzip.pointee.avail_in), size - Int(gzip.pointee.avail_out), state)
        }
        guard let xz else { return (0, 0, .damaged) }
        xz.pointee.src_ptr = bytes ?? UnsafePointer(output)
        xz.pointee.src_size = input.count
        xz.pointee.dst_ptr = output
        xz.pointee.dst_size = size
        let result = compression_stream_process(xz, isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
        let state: State = result == COMPRESSION_STATUS_END ? .done : result == COMPRESSION_STATUS_OK ? .more : .damaged
        return (input.count - xz.pointee.src_size, size - xz.pointee.dst_size, state)
    }
}

/// Finds the channels and programmes in an XMLTV guide as it goes by.
///
/// It looks for the few elements it needs and takes each by itself, so a stray
/// "&", a missing end or a stretch of rubbish costs one programme and not the
/// rest, which it would with the system's strict parser. It never holds more
/// than the piece it's on.
struct XMLTVScanner {
    struct Programme {
        let start: Int
        /// Nil when the guide leaves it out: it ends as the next one starts.
        let end: Int?
        let title: String
        let overview: String?
    }

    /// A channel's ID and every name it goes by.
    var channel: (_ id: String, _ names: [String]) -> Void
    /// Whether a channel's programmes are wanted. Asked before a programme is
    /// read, as nearly all of them belong to channels nobody has.
    var wants: (_ channelID: String, _ start: Int, _ end: Int?) -> Bool
    var programme: (_ channelID: String, Programme) throws -> Void

    /// It has held something only a guide has.
    private(set) var isGuide = false
    /// Between "<tv>" and "</tv>". Still true at the end of a guide that was
    /// cut short.
    private(set) var isOpen = false

    private let languages: [String]
    private var encoding = String.Encoding.utf8
    /// The guide's first bytes, kept until its encoding is known: they can
    /// come a few at a time, with the declaration cut anywhere.
    private var head: [UInt8]? = []
    private var buffer: [UInt8] = []
    private var looked = 0
    /// The last programme's channel, as they mostly come in runs.
    private var last: (raw: [UInt8], id: String) = ([], "")

    /// No element of a real guide is longer than this.
    private static let longest = 1024 * 1024

    /// `languages` are the viewer's, best first, for titles in several.
    init(languages: [String] = Locale.preferredLanguages, channel: @escaping (String, [String]) -> Void,
         wants: @escaping (String, Int, Int?) -> Bool, programme: @escaping (String, Programme) throws -> Void) {
        self.languages = languages.map { Self.language($0) }
        self.channel = channel
        self.wants = wants
        self.programme = programme
    }

    /// Whether what has gone by so far can't be a guide.
    var isHopeless: Bool { !isGuide && looked > 2 * Self.longest }

    mutating func take(_ bytes: UnsafeRawBufferPointer) throws { try take(bytes, isLast: false) }

    mutating func finish() throws { try take(UnsafeRawBufferPointer(start: nil, count: 0), isLast: true) }

    private mutating func take(_ bytes: UnsafeRawBufferPointer, isLast: Bool) throws {
        if head != nil { readEncoding(bytes) }
        buffer.append(contentsOf: bytes)
        looked += bytes.count
        // Out of `self` while it's read, so what's found can be handed over
        // without a copy.
        let held = buffer
        buffer = []
        let used = try held.withUnsafeBytes { try scan(XMLTVBytes($0), isLast: isLast) }
        buffer = Array(held[used...])
    }

    /// Looks at the first 200 bytes, however many pieces they come in, and
    /// stops looking once the declaration has ended. Nothing is read as text
    /// before then, as a guide's first element comes after its declaration.
    private mutating func readEncoding(_ bytes: UnsafeRawBufferPointer) {
        var kept = head ?? []
        kept.append(contentsOf: bytes.prefix(200 - kept.count))
        let text = String(decoding: kept, as: UTF8.self)
        head = kept.count >= 200 || text.contains("?>") ? nil : kept
        guard text.contains("<?xml"), let mark = text.range(of: "encoding=") else { return }
        let rest = text[mark.upperBound...].dropFirst(), name = rest.prefix { $0 != "\"" && $0 != "'" }
        // Without its closing quote there may be more of the name to come.
        guard name.endIndex < rest.endIndex || head == nil else { return }
        let code = CFStringConvertIANACharSetNameToEncoding(String(name) as CFString)
        guard code != kCFStringEncodingInvalidId else { return }
        encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))
    }

    /// Reads every whole element and says how far it got.
    private mutating func scan(_ text: XMLTVBytes, isLast: Bool) throws -> Int {
        var at = 0
        /// What to do about something that isn't all here yet: wait for the
        /// rest, or step past it when there is none.
        func waits(_ start: Int) -> Bool { !isLast && text.count - start < Self.longest }

        while let mark = text.find(UInt8(ascii: "<"), from: at) {
            at = mark + 1
            if text.count - mark < 12, waits(mark) { return mark }
            switch text[at] {
            case UInt8(ascii: "!"):
                let close: StaticString = text.starts("!--", at: at) ? "-->" : text.starts("![CDATA[", at: at) ? "]]>" : ">"
                guard let end = text.find(close, from: at) else {
                    if waits(mark) { return mark }
                    continue
                }
                at = end
            case UInt8(ascii: "/"):
                if text.isName("tv", at: at + 1) { isOpen = false }
            case UInt8(ascii: "t"):
                if text.isName("tv", at: at) {
                    isGuide = true
                    isOpen = true
                }
            case UInt8(ascii: "c") where text.isName("channel", at: at):
                guard let tag = text.tagEnd(from: at) else {
                    if waits(mark) { return mark }
                    continue
                }
                isGuide = true
                guard let body = text.body(of: "channel", after: tag) else {
                    if waits(mark) { return mark }
                    continue
                }
                if let id = text.attribute("id", from: at + 7, to: tag) {
                    let names = text.children("display-name", in: body).map { string($0.text) }
                    channel(string(id), names.filter { !$0.isEmpty })
                }
                at = body.upperBound
            case UInt8(ascii: "p") where text.isName("programme", at: at):
                guard let tag = text.tagEnd(from: at) else {
                    if waits(mark) { return mark }
                    continue
                }
                isGuide = true
                guard let raw = text.attribute("channel", from: at + 9, to: tag), let start = text.time("start", from: at + 9, to: tag) else { continue }
                let end = text.time("stop", from: at + 9, to: tag)
                if !text.equals(raw, last.raw) { last = (text.array(raw), string(raw)) }
                guard end ?? .max > start, wants(last.id, start, end) else {
                    at = tag
                    continue
                }
                guard let body = text.body(of: "programme", after: tag) else {
                    if waits(mark) { return mark }
                    continue
                }
                let title = best(text.children("title", in: body), text)
                if !title.isEmpty {
                    let overview = best(text.children("desc", in: body), text)
                    try programme(last.id, Programme(start: start, end: end, title: title, overview: overview.isEmpty ? nil : overview))
                }
                at = body.upperBound
            default:
                break
            }
        }
        return text.count
    }

    /// The one in the viewer's language, or the first, which is the channel's
    /// own.
    private func best(_ children: [XMLTVBytes.Child], _ text: XMLTVBytes) -> String {
        guard children.count > 1 else { return children.first.map { string($0.text) } ?? "" }
        for language in languages {
            if let child = children.first(where: { $0.language.map { Self.language(string($0)) } == language }) {
                let words = string(child.text)
                if !words.isEmpty { return words }
            }
        }
        return children.lazy.map { string($0.text) }.first { !$0.isEmpty } ?? ""
    }

    /// "en-AU" and "en_AU" are both "en".
    private static func language(_ code: String) -> String {
        String(code.lowercased().prefix { $0 != "-" && $0 != "_" })
    }

    private func string(_ bytes: UnsafeRawBufferPointer) -> String {
        // Nearly every title is plain words with nothing to undo, and there
        // can be millions.
        var isPlain = true, wasSpace = true
        for byte in bytes {
            if byte == UInt8(ascii: "&") || byte == UInt8(ascii: "<") || byte < 0x20 || (byte == 0x20 && wasSpace) {
                isPlain = false
                break
            }
            wasSpace = byte == 0x20
        }
        if isPlain, !wasSpace || bytes.isEmpty { return decoded(bytes) }
        var text = ""
        // Inside CDATA nothing is a mark, so those parts are taken as they are.
        let all = XMLTVBytes(bytes)
        var at = 0
        while at < all.count {
            guard let open = all.find("<![CDATA[", from: at) else {
                text += XMLTVText.plain(decoded(all.slice(at..<all.count)))
                break
            }
            text += XMLTVText.plain(decoded(all.slice(at..<(open - 9))))
            let close = all.find("]]>", from: open) ?? all.count + 3
            text += decoded(all.slice(open..<min(all.count, close - 3)))
            at = close
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func decoded(_ bytes: UnsafeRawBufferPointer) -> String {
        encoding == .utf8 ? String(decoding: bytes, as: UTF8.self) : String(bytes: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
    }
}

/// The looking a guide needs, over bytes that stay where they are.
struct XMLTVBytes {
    private let bytes: UnsafeRawBufferPointer

    init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    /// One title or description, with its language if it says.
    struct Child {
        let text: UnsafeRawBufferPointer
        let language: UnsafeRawBufferPointer?
    }

    var count: Int { bytes.count }
    subscript(place: Int) -> UInt8 { place < bytes.count ? bytes[place] : 0 }
    func slice(_ range: Range<Int>) -> UnsafeRawBufferPointer { UnsafeRawBufferPointer(rebasing: bytes[range]) }
    func array(_ slice: UnsafeRawBufferPointer) -> [UInt8] { Array(slice) }

    func equals(_ slice: UnsafeRawBufferPointer, _ other: [UInt8]) -> Bool {
        slice.count == other.count && (slice.isEmpty || other.withUnsafeBytes { memcmp(slice.baseAddress!, $0.baseAddress!, slice.count) == 0 })
    }

    func find(_ byte: UInt8, from start: Int) -> Int? {
        guard start < bytes.count, let base = bytes.baseAddress, let hit = memchr(base + start, Int32(byte), bytes.count - start) else { return nil }
        return base.distance(to: UnsafeRawPointer(hit))
    }

    /// Where the bytes after `mark` begin.
    func find(_ mark: StaticString, from start: Int) -> Int? {
        guard start < bytes.count, let base = bytes.baseAddress,
              let hit = memmem(base + start, bytes.count - start, mark.utf8Start, mark.utf8CodeUnitCount) else { return nil }
        return base.distance(to: UnsafeRawPointer(hit)) + mark.utf8CodeUnitCount
    }

    func starts(_ mark: StaticString, at start: Int) -> Bool {
        guard start >= 0, start + mark.utf8CodeUnitCount <= bytes.count, let base = bytes.baseAddress else { return false }
        return memcmp(base + start, mark.utf8Start, mark.utf8CodeUnitCount) == 0
    }

    /// Whether an element's name is exactly this.
    func isName(_ name: StaticString, at start: Int) -> Bool {
        guard starts(name, at: start) else { return false }
        let next = self[start + name.utf8CodeUnitCount]
        return next <= 0x20 || next == UInt8(ascii: ">") || next == UInt8(ascii: "/")
    }

    /// Past the ">" that ends a tag, whatever its quotes hold.
    func tagEnd(from start: Int) -> Int? {
        var at = start, quote: UInt8 = 0
        let end = min(bytes.count, start + 16 * 1024)
        while at < end {
            let byte = bytes[at]
            at += 1
            if quote != 0 {
                if byte == quote { quote = 0 }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                return at
            }
        }
        return nil
    }

    func attribute(_ name: StaticString, from start: Int, to end: Int) -> UnsafeRawBufferPointer? {
        var at = start
        while at < end {
            while at < end, bytes[at] <= 0x20 { at += 1 }
            let nameStart = at
            while at < end, bytes[at] > 0x20, bytes[at] != UInt8(ascii: "=") { at += 1 }
            let isWanted = at - nameStart == name.utf8CodeUnitCount && starts(name, at: nameStart)
            while at < end, bytes[at] <= 0x20 { at += 1 }
            guard at < end, bytes[at] == UInt8(ascii: "=") else {
                at += 1
                continue
            }
            at += 1
            while at < end, bytes[at] <= 0x20 { at += 1 }
            guard at < end else { return nil }
            let quote = bytes[at]
            guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") else { continue }
            guard let close = find(quote, from: at + 1), close < end else { return nil }
            if isWanted { return slice((at + 1)..<close) }
            at = close + 1
        }
        return nil
    }

    /// From the start tag's end to past the end tag. When the end tag is
    /// missing, it stops at the next channel or programme. Nil when it isn't
    /// all here.
    func body(of name: StaticString, after tag: Int) -> Range<Int>? {
        if bytes[tag - 2] == UInt8(ascii: "/") { return tag..<tag }
        var at = tag
        while let mark = find(UInt8(ascii: "<"), from: at) {
            at = mark + 1
            if self[at] == UInt8(ascii: "/"), isName(name, at: at + 1) { return tag..<mark }
            if isName("programme", at: at) || isName("channel", at: at) { return tag..<mark }
            if self[at] == UInt8(ascii: "/"), isName("tv", at: at + 1) { return tag..<mark }
            if starts("![CDATA[", at: at) {
                guard let end = find("]]>", from: at) else { return nil }
                at = end
            }
        }
        return nil
    }

    /// The text of each child of one name.
    func children(_ name: StaticString, in body: Range<Int>) -> [Child] {
        var found: [Child] = [], at = body.lowerBound
        while let mark = find(UInt8(ascii: "<"), from: at), mark < body.upperBound {
            at = mark + 1
            if starts("![CDATA[", at: at) {
                at = find("]]>", from: at) ?? body.upperBound
                continue
            }
            guard isName(name, at: at), let tag = tagEnd(from: at), tag <= body.upperBound else { continue }
            let language = attribute("lang", from: at + name.utf8CodeUnitCount, to: tag)
            if bytes[tag - 2] == UInt8(ascii: "/") {
                at = tag
                continue
            }
            // Up to its own end tag. Text doesn't hold tags outside CDATA.
            var end = tag
            while let next = find(UInt8(ascii: "<"), from: end), next < body.upperBound {
                guard starts("![CDATA[", at: next + 1), let close = find("]]>", from: next) else {
                    end = next
                    break
                }
                end = close
            }
            if end == tag, self[tag] != UInt8(ascii: "<") { end = body.upperBound }
            found.append(Child(text: slice(tag..<min(end, body.upperBound)), language: language))
            at = max(end, at)
        }
        return found
    }

    /// A time as guides write it: "20261231183000 +1100", with the seconds
    /// left out by some and the zone by others, which then means GMT. Nil when
    /// it isn't one, or its zone isn't known: an hour out is worse than none.
    func time(_ name: StaticString, from start: Int, to end: Int) -> Int? {
        guard let text = attribute(name, from: start, to: end) else { return nil }
        return XMLTVText.time(text)
    }
}

enum XMLTVText {
    static func time(_ text: UnsafeRawBufferPointer) -> Int? {
        var at = 0
        while at < text.count, text[at] <= 0x20 { at += 1 }
        let first = at
        while at < text.count, text[at] >= 0x30, text[at] <= 0x39 { at += 1 }
        let digits = at - first
        guard digits == 14 || digits == 12 else { return nil }
        func number(_ place: Int, _ length: Int) -> Int {
            (0..<length).reduce(0) { $0 * 10 + Int(text[first + place + $1]) - 0x30 }
        }
        let year = number(0, 4), month = number(4, 2), day = number(6, 2), hour = number(8, 2), minute = number(10, 2)
        let second = digits == 14 ? number(12, 2) : 0
        guard (1970...2200).contains(year), (1...12).contains(month), (1...31).contains(day), hour < 25, minute < 60, second < 61 else { return nil }
        while at < text.count, text[at] <= 0x20 { at += 1 }
        guard let offset = offset(String(decoding: UnsafeRawBufferPointer(rebasing: text[at...]), as: UTF8.self)) else { return nil }
        // Days since 1970, counting years from March so the leap day is last.
        let from = month > 2 ? year : year - 1, shifted = (month + 9) % 12
        let days = from * 365 + from / 4 - from / 100 + from / 400 + (shifted * 153 + 2) / 5 + day - 1 - 719_468
        return days * 86_400 + hour * 3600 + minute * 60 + second - offset
    }

    /// Names with one meaning. The system reads "BST" as London's time today,
    /// which is another thing in winter.
    private static let zones = ["BST": 1, "WET": 0, "WEST": 1, "CET": 1, "CEST": 2, "EET": 2, "EEST": 3, "EST": -5, "EDT": -4, "PST": -8, "PDT": -7]

    /// Seconds ahead of GMT: "+1100", "-03:30", "Z" or "BST".
    private static func offset(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty || text == "Z" || text == "UTC" || text == "GMT" { return 0 }
        guard let sign = text.first, sign == "+" || sign == "-" else { return zones[text].map { $0 * 3600 } }
        var digits = text.dropFirst().filter { $0 != ":" }
        if digits.count == 2 { digits += "00" }
        guard digits.count == 4, let number = Int(digits), number % 100 < 60, number <= 1400 else { return nil }
        let seconds = number / 100 * 3600 + number % 100 * 60
        return sign == "-" ? -seconds : seconds
    }

    /// With its marks read. An "&" that isn't one stays as it is.
    static func plain(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var plain = "", rest = Substring(text)
        while let mark = rest.firstIndex(of: "&") {
            plain += rest[..<mark]
            rest = rest[mark...]
            guard let end = rest.prefix(12).firstIndex(of: ";"), let character = character(rest[rest.index(after: mark)..<end]) else {
                plain += "&"
                rest = rest.dropFirst()
                continue
            }
            plain += character
            rest = rest[rest.index(after: end)...]
        }
        return plain + rest
    }

    private static func character(_ name: Substring) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            guard name.first == "#" else { return nil }
            let digits = name.dropFirst()
            let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
    }
}
