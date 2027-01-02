import Foundation

/// Who a key belongs to. The reply has that user's other credentials in it
/// too, which are never read.
struct DispatcharrUser: Hashable, Sendable {
    var name: String
    var access: LiveRecordingAccess
    /// Its key can change the whole server.
    var isAdmin: Bool
}

/// Reads what a Dispatcharr server answers. One recording that can't be read
/// never costs the rest.
enum DispatcharrReply {
    private typealias Key = XtreamReply.Key
    private typealias Loose = XtreamReply.Loose
    private typealias Values = KeyedDecodingContainer<XtreamReply.Key>

    static func isJSON(_ data: Data) -> Bool {
        data.first { $0 > 0x20 }.map { [UInt8(ascii: "{"), UInt8(ascii: "["), UInt8(ascii: "\"")].contains($0) } ?? false
    }

    /// Whether a refusal is about that field.
    static func names(_ data: Data, _ field: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?[field] != nil
    }

    private struct Object: Decodable {
        let values: Values
        init(from decoder: Decoder) throws { values = try decoder.container(keyedBy: Key.self) }
    }

    private static func object(_ data: Data) -> Values? { (try? JSONDecoder().decode(Object.self, from: data))?.values }
    private static func text(_ values: Values, _ key: Key) -> String? {
        let text = (try? values.decode(Loose.self, forKey: key))?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
    private static func isTrue(_ values: Values, _ key: Key) -> Bool? { try? values.decode(Bool.self, forKey: key) }

    static func version(_ data: Data) -> String? { object(data).flatMap { text($0, "version") } }
    static func token(_ data: Data) -> String? { object(data).flatMap { text($0, "access") } }
    /// Nil for a user who has none.
    static func key(_ data: Data) throws -> String? {
        guard let values = object(data), values.contains("key") else { throw LiveRecordingError.notDispatcharr }
        if (try? values.decodeNil(forKey: "key")) == true { return nil }
        // Anything but a word isn't taken for none: asking for a new key takes
        // away the one another app may be using.
        guard let key = try? values.decode(String.self, forKey: "key") else { throw LiveRecordingError.notDispatcharr }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func user(_ data: Data) throws -> DispatcharrUser {
        guard let values = object(data), let level = (try? values.decode(Loose.self, forKey: "user_level"))?.int else { throw LiveRecordingError.notDispatcharr }
        let custom = try? values.nestedContainer(keyedBy: Key.self, forKey: "custom_properties")
        return DispatcharrUser(name: text(values, "username") ?? "", access: access(level, custom.flatMap { text($0, "dvr_access") }), isAdmin: level >= 10)
    }

    /// An admin may do anything and a streamer nothing. In between it's what
    /// the admin chose, and watching until they have. A word this version
    /// doesn't know is tried, and the server's answer believed.
    private static func access(_ level: Int, _ word: String?) -> LiveRecordingAccess {
        if level >= 10 { return .record }
        guard level >= 1 else { return .none }
        switch word?.lowercased() {
        case "none": return .none
        case nil, "view": return .watch
        default: return .record
        }
    }

    // MARK: Recordings

    static func recordings(_ data: Data, now: Date) throws -> [LiveRecording] {
        struct List: Decodable {
            var items: [Kept] = []
            struct Kept: Decodable {
                let values: Values?
                init(from decoder: Decoder) { values = try? decoder.container(keyedBy: Key.self) }
            }
            init(from decoder: Decoder) throws {
                // A plain list today. In pages, should it ever be.
                if let list = try? decoder.singleValueContainer().decode([Kept].self) { items = list } else {
                    items = try decoder.container(keyedBy: Key.self).decode([Kept].self, forKey: "results")
                }
            }
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw LiveRecordingError.notDispatcharr }
        return list.items.compactMap { $0.values.flatMap { recording($0, now: now) } }
    }

    static func recording(_ data: Data, now: Date) throws -> LiveRecording? { object(data).flatMap { recording($0, now: now) } }

    private static func recording(_ values: Values, now: Date) -> LiveRecording? {
        guard let id = (try? values.decode(Loose.self, forKey: "id"))?.whole, let channel = (try? values.decode(Loose.self, forKey: "channel"))?.whole,
              let start = date(text(values, "start_time")), let end = date(text(values, "end_time")), end > start else { return nil }
        let custom = try? values.nestedContainer(keyedBy: Key.self, forKey: "custom_properties")
        let programme = (try? custom?.nestedContainer(keyedBy: Key.self, forKey: "program")).flatMap { values -> LiveRecordedProgramme? in
            guard let title = text(values, "title") else { return nil }
            // Without times of its own it has the recording's.
            return LiveRecordedProgramme(title: title, subtitle: text(values, "sub_title"), overview: text(values, "description"),
                                         start: date(text(values, "start_time")) ?? start, end: date(text(values, "end_time")) ?? end)
        }
        let word = custom.flatMap { text($0, "status") }?.lowercased(), isMade = custom.flatMap { isTrue($0, "remux_success") }
        return LiveRecording(id: id, channel: channel, start: start, end: end, programme: programme, state: state(word, isMade, start, end, now))
    }

    /// `isMade` is whether its file is ready, nil while nobody has said.
    private static func state(_ word: String?, _ isMade: Bool?, _ start: Date, _ end: Date, _ now: Date) -> LiveRecording.State {
        switch word {
        case "recording": return now < end ? .recording : isMade == true ? .recorded : .finishing
        case "completed": return isMade == true ? .recorded : isMade == false ? .failed : .finishing
        case "stopped": return isMade == true ? .stoppedEarly : isMade == false ? .failed : .finishing
        case "interrupted":
            if isMade == true { return .stoppedEarly }
            // The server picks one up again after a restart, if there's any
            // of it left.
            return .failed
        case "failed": return .failed
        // Nobody has said anything of it yet, which is how one that has only
        // just begun comes back. One that should be over by now never was.
        default: return now < start ? .scheduled : now < end ? .recording : .failed
        }
    }

    /// As Django writes a moment: with or without parts of a second, in UTC or
    /// with the server's own offset.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? {
                // Parts of a second down to the millionth, which that won't read.
                guard let dot = text.firstIndex(of: "."), let rest = text[dot...].dropFirst().firstIndex(where: { !$0.isNumber }) else { return nil }
                return try? Date(String(text[..<dot] + text[rest...]), strategy: .iso8601)
            }()
    }
}
