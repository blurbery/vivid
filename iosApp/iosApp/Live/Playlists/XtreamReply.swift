import Foundation

/// What an account may do, from the sign-in reply.
struct XtreamAccount: Hashable, Sendable {
    /// False once it has run out or been turned off.
    var isActive = true
    var expires: Date?
    /// The reply has no end date, or one that can't be read, which isn't the
    /// same as saying the account never ends.
    var isEndUnknown = false
    var maxConnections: Int?
    /// "ts", "m3u8" and others, in no useful order.
    var formats: [String] = []
    /// What the service says of its own clock, nil when that's nothing.
    var clock: XtreamClock?
    /// It's the viewer's own Dispatcharr server, which can record.
    var isDispatcharr = false
}

struct XtreamGroup: Hashable, Sendable {
    let id: String
    /// Exactly as it came, as is a channel's.
    let name: String
}

struct XtreamChannel: Hashable, Sendable {
    let id: Int
    let name: String
    let groupID: String?
    let logoURL: String?
    /// False when the service says it has no guide for it.
    let hasGuide: Bool
    /// What a guide file calls it (`epg_channel_id`).
    var guideID: String?
    /// See `LiveBroadcast.catchUpDays`.
    var catchUpDays: Int?
}

struct XtreamListing: Hashable, Sendable {
    /// Seconds since 1970.
    var start: Int
    var end: Int
    var title: String
    var overview: String?
}

/// A programme from a channel's whole guide, which may have been on already.
struct XtreamPastListing: Hashable, Sendable, LiveTimed {
    var start: Int
    var end: Int
    /// Empty when the service gives the times and no title.
    var title: String
    var overview: String?
    /// How far ahead of UTC the clock was that its start is written by. Nil
    /// when the text and the stamp don't go together.
    var offset: Int?
    /// What the service says of this one. A few say no of everything they
    /// keep, so one alone means nothing.
    var isKept: Bool?
}

/// Reads what services really send: numbers as text, text as numbers, `null`
/// or `false` or `[]` for nothing, lists sent as objects, and the odd entry
/// that isn't what it should be. One bad entry never costs the rest.
enum XtreamReply {
    static func account(_ data: Data) throws -> XtreamAccount {
        let reply = try decode(AccountReply.self, data)
        guard reply.isAccount else { throw XtreamClient.Failure.notXtream }
        guard let info = reply.info else { throw XtreamClient.Failure.wrongLogin }
        // Some services pad their words, which mustn't hide what they say.
        let auth = info.auth.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let status = info.status.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if info.auth.isFalse || ["0", "false", ""].contains(auth) { throw XtreamClient.Failure.wrongLogin }
        guard auth != nil || status != nil else { throw XtreamClient.Failure.wrongLogin }
        var account = XtreamAccount()
        account.expires = info.expires.int.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        account.isEndUnknown = info.isEndUnknown
        account.maxConnections = info.maxConnections.int.flatMap { $0 > 0 ? $0 : nil }
        account.formats = info.formats.compactMap { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        account.clock = reply.clock
        // It has said so since 0.9. If that ever changes it's a service like
        // any other, which still works.
        account.isDispatcharr = info.message.text?.lowercased().contains("dispatcharr") == true
        // The service's own word comes before the date, as this device's
        // clock may be wrong.
        if let status, !status.isEmpty {
            account.isActive = !["expired", "banned", "disabled"].contains(status)
        } else if let expires = account.expires {
            account.isActive = expires > Date()
        }
        return account
    }

    /// `false` and `null` are how some services say there's nothing, and how
    /// others say they couldn't. With `orNothing` false they're a refusal,
    /// for whoever has something to lose by taking them for an empty list.
    /// So is a list with something in it and not one entry that can be used,
    /// such as an error sent as its only entry.
    static func list<Entry: XtreamEntry>(_ type: Entry.Type, _ data: Data, orNothing: Bool = true) throws -> [Entry] {
        let list = try decode(LooseList<Kept<Entry>>.self, data)
        // A list asked for with the wrong password is answered like a sign-in.
        guard !list.isAccount else { throw XtreamClient.Failure.wrongLogin }
        // Nor is an object with words for names a list: it's the service
        // saying why there isn't one, and what was here before is kept.
        let entries = list.elements.compactMap(\.value)
        guard !list.isNamed, orNothing || (list.isList && (list.elements.isEmpty || !entries.isEmpty)) else { throw XtreamClient.Failure.refused }
        return entries
    }

    static func guide(_ data: Data) throws -> [XtreamListing] {
        if data.isEmpty { return [] }
        let reply = try decode(GuideReply<XtreamListing>.self, data)
        // Asked for with a password that no longer works, or answered with
        // something else altogether: neither says the channel has no guide,
        // so it's a failure, and the row is asked for again before long.
        if reply.isAccount { throw XtreamClient.Failure.wrongLogin }
        if reply.isSomethingElse { throw XtreamClient.Failure.notXtream }
        return reply.listings
    }

    /// The same for a channel's whole guide. A service that doesn't know the
    /// request answers it as it does a sign-in, which is no table and not a
    /// wrong password. Anything else that isn't a table is a refusal.
    static func table(_ data: Data) throws -> [XtreamPastListing] {
        if data.isEmpty { return [] }
        guard let reply = try? decode(GuideReply<XtreamPastListing>.self, data) else { throw XtreamClient.Failure.refused }
        if reply.saysNo { throw XtreamClient.Failure.wrongLogin }
        if reply.isSomethingElse || reply.isUnreadable, !reply.isAccount { throw XtreamClient.Failure.refused }
        return reply.listings
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        // One byte of a name in an old encoding, or a warning printed above
        // the list, makes the whole reply invalid. So does a line break
        // inside a name.
        let tidy = String(decoding: data.map { $0 < 0x20 ? 0x20 : $0 }, as: UTF8.self).utf8.drop { $0 != UInt8(ascii: "[") && $0 != UInt8(ascii: "{") }
        guard let value = try? JSONDecoder().decode(type, from: Data(tidy)) else { throw XtreamClient.Failure.notXtream }
        return value
    }

    private struct AccountReply: Decodable {
        struct Info: Decodable {
            let auth: Loose
            let status: Loose
            let expires: Loose
            let isEndUnknown: Bool
            let maxConnections: Loose
            let formats: [Loose]
            let message: Loose

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Key.self)
                auth = values.loose("auth")
                status = values.loose("status")
                expires = values.loose("exp_date")
                // Nothing, 0 and these words are how services say never.
                let end = expires.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                isEndUnknown = !values.contains("exp_date") || expires.isUnreadable
                    || (expires.int == nil && !["", "null", "none", "false", "never", "unlimited"].contains(end))
                maxConnections = values.loose("max_connections")
                formats = (try? values.decode(LooseList<Loose>.self, forKey: "allowed_output_formats"))?.elements ?? []
                message = values.loose("message")
            }
        }

        struct Server: Decodable {
            let clock: XtreamClock?

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Key.self)
                clock = XtreamClock(zone: values.loose("timezone").text, timeNow: values.loose("time_now").text,
                                    timestampNow: values.loose("timestamp_now").int)
            }
        }

        var isAccount = false
        var info: Info?
        var clock: XtreamClock?

        init(from decoder: Decoder) throws {
            guard let values = try? decoder.container(keyedBy: Key.self) else { return }
            isAccount = values.contains("user_info")
            info = try? values.decode(Info.self, forKey: "user_info")
            clock = (try? values.decode(Server.self, forKey: "server_info"))?.clock
        }
    }

    private struct GuideReply<Entry: XtreamEntry>: Decodable {
        var listings: [Entry] = []
        var isAccount = false
        /// It answers for the login, and the answer is no.
        var saysNo = false
        /// It has something in it, and none of that is a guide.
        var isSomethingElse = false
        /// A list with something in it, and none of that is a programme, such
        /// as an error sent as its only entry.
        var isUnreadable = false

        init(from decoder: Decoder) throws {
            guard let values = try? decoder.container(keyedBy: Key.self) else { return }
            let hasGuide = values.contains("epg_listings")
            // Beside a guide, only one that says no in so many words.
            let auth = (try? values.decode(AccountReply.Info.self, forKey: "user_info"))?.auth
            saysNo = auth.map { $0.isFalse || ["0", "false"].contains($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) } ?? false
            isAccount = saysNo || (!hasGuide && values.contains("user_info"))
            let list = try? values.decode(LooseList<Kept<Entry>>.self, forKey: "epg_listings")
            // Words where the programmes should be are the service saying why
            // there are none, as they are where a list should be. `false`,
            // `null` and "" say there are none, and anything else that isn't
            // a list ("busy") says nothing about the guide at all.
            let word = values.loose("epg_listings")
            let isWord = list?.isList != true && !word.isFalse && word.text?.allSatisfy(\.isWhitespace) == false
            isSomethingElse = hasGuide ? list?.isNamed == true || isWord : !values.allKeys.isEmpty
            listings = list?.elements.compactMap(\.value) ?? []
            isUnreadable = list?.isList == true && list?.elements.isEmpty == false && listings.isEmpty
        }
    }

    // MARK: Words

    /// For a programme's title and description, which come with stray spaces,
    /// and some with their web page's marks. Never for a category or channel:
    /// those are shown exactly as the playlist has them.
    static func tidied(_ text: String) -> String {
        var text = text
        if text.contains("&") {
            for (mark, plain) in [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: mark, with: plain)
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "##### SPORT #####" is a heading in the list, not a channel.
    static func isHeading(_ name: String) -> Bool {
        // Called for every channel, so nearly all of them stop at the first
        // letter.
        guard let mark = name.first(where: { !$0.isWhitespace }), !mark.isLetter, !mark.isNumber,
              name.last(where: { !$0.isWhitespace }) == mark else { return false }
        let start = name.drop(while: \.isWhitespace).prefix { $0 == mark }
        let end = name.reversed().drop(while: \.isWhitespace).prefix { $0 == mark }
        return start.count >= 3 && end.count >= 3
    }

    /// Words with spaces between them, which packed text never has.
    static func isProse(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).contains(" ") }

    /// Guide text is meant to be base64, but some services send it plain.
    /// A single word can be read either way: next to other text in plain
    /// words, "Rio" is a title and not base64 for "F*". Anything with a digit,
    /// a mark or padding in it is still unpacked, whatever it's next to.
    static func unwrapped(_ text: String, beside other: String = "") -> String {
        if isProse(other), text.trimmingCharacters(in: .whitespacesAndNewlines).allSatisfy(\.isLetter) { return tidied(text) }
        let packed = text.filter { !$0.isNewline }
        let padded = packed + String(repeating: "=", count: (4 - packed.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded) else { return tidied(text) }
        if let plain = String(data: data, encoding: .utf8), !plain.unicodeScalars.contains(where: { $0.value < 0x20 && !$0.properties.isWhitespace }) {
            return tidied(plain)
        }
        // "News" is base64 for nothing in particular. Something longer was
        // packed from an older encoding, unless it's words run together
        // ("TheBigBangTheory"): those are all letters, and most unpack to
        // bytes that no text has in any encoding.
        let isPacked = packed.hasSuffix("=") || (packed.count >= 16 && packed.contains { !$0.isLetter })
        let isWords = !data.contains { ($0 < 0x20 && ![0x09, 0x0A, 0x0D].contains($0)) || $0 == 0x7F }
        return isPacked && isWords ? tidied(String(decoding: data, as: UTF8.self)) : tidied(text)
    }
}

// MARK: Entries

/// An entry that's nil when it can't be used.
protocol XtreamEntry: Sendable {
    init?(_ values: KeyedDecodingContainer<XtreamReply.Key>)
}

extension XtreamGroup: XtreamEntry {
    init?(_ values: KeyedDecodingContainer<XtreamReply.Key>) {
        guard let id = values.loose("category_id").text, !id.isEmpty else { return nil }
        guard let name = values.loose("category_name").text, !name.allSatisfy(\.isWhitespace) else { return nil }
        self.init(id: id, name: name)
    }
}

extension XtreamChannel: XtreamEntry {
    init?(_ values: KeyedDecodingContainer<XtreamReply.Key>) {
        // Never rounded: 1.6 isn't channel 2, and would take its place.
        guard let id = values.loose("stream_id").whole, id > 0 else { return nil }
        // The live list has only live channels in it. This is for a service
        // that slips something else in.
        if let kind = values.loose("stream_type").text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), ["movie", "series", "vod"].contains(kind) { return nil }
        guard let name = values.loose("name").text, !name.allSatisfy(\.isWhitespace) else { return nil }
        var group = values.loose("category_id").text ?? ""
        if group.isEmpty || group == "0" {
            group = (try? values.decode(XtreamReply.LooseList<XtreamReply.Loose>.self, forKey: "category_ids"))?.elements.first?.text ?? ""
        }
        let logo = values.loose("stream_icon").text ?? ""
        let guideID = values.loose("epg_channel_id").text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        let keepsAny = values.loose("tv_archive").int ?? 0 > 0
        self.init(id: id, name: name, groupID: group.isEmpty ? nil : group, logoURL: logo.isEmpty ? nil : logo,
                  hasGuide: guideID != nil || !values.contains("epg_channel_id"), guideID: guideID,
                  catchUpDays: keepsAny ? max(0, values.loose("tv_archive_duration").int ?? 0) : nil)
    }
}

extension XtreamListing: XtreamEntry {
    /// Only the stamps are used: the times written out are in the service's
    /// own zone, which it doesn't always say. Nothing is on for more than two
    /// days, so a longer one is a mistake.
    init?(_ values: KeyedDecodingContainer<XtreamReply.Key>) {
        self.init(values, needsTitle: true)
    }

    fileprivate init?(_ values: KeyedDecodingContainer<XtreamReply.Key>, needsTitle: Bool) {
        guard let start = values.loose("start_timestamp").int, let end = values.loose("stop_timestamp").int, start > 0, end > start,
              end - start <= 48 * 3600 else { return nil }
        let packedTitle = values.loose("title").text ?? "", packedOverview = values.loose("description").text ?? ""
        let title = XtreamReply.unwrapped(packedTitle, beside: packedOverview)
        guard !needsTitle || !title.isEmpty else { return nil }
        let overview = XtreamReply.unwrapped(packedOverview, beside: packedTitle)
        self.init(start: start, end: end, title: title, overview: overview.isEmpty ? nil : overview)
    }
}

extension XtreamPastListing: XtreamEntry {
    init?(_ values: KeyedDecodingContainer<XtreamReply.Key>) {
        guard let listing = XtreamListing(values, needsTitle: false) else { return nil }
        let isKept = values.loose("has_archive")
        self.init(start: listing.start, end: listing.end, title: listing.title, overview: listing.overview,
                  offset: values.loose("start").text.flatMap { XtreamClock.offset(of: $0, at: listing.start) },
                  isKept: isKept.isFalse ? false : isKept.int.map { $0 > 0 })
    }
}

// MARK: Loose values

extension XtreamReply {
    struct Key: CodingKey, ExpressibleByStringLiteral {
        let stringValue: String
        var intValue: Int? { Int(stringValue) }

        init(stringLiteral value: String) { stringValue = value }
        init(stringValue: String) { self.stringValue = stringValue }
        init(intValue: Int) { stringValue = String(intValue) }
    }

    /// Text or a number, whichever it came as.
    struct Loose: Decodable {
        var text: String?
        private(set) var isFalse = false
        /// A list or an object, which says nothing here.
        private(set) var isUnreadable = false
        private var number: Int?
        /// It came as a number with a fraction, which `number` has rounded,
        /// or as `true`, which is no number at all.
        private var isRounded = false

        init() {}

        init(from decoder: Decoder) {
            guard let value = try? decoder.singleValueContainer(), !value.decodeNil() else { return }
            if let text = try? value.decode(String.self) {
                self.text = text
            } else if let number = try? value.decode(Int.self) {
                self.number = number
                text = String(number)
            } else if let number = try? value.decode(Double.self) {
                self.number = Int(exactly: number.rounded())
                isRounded = number != number.rounded()
                text = String(number)
            } else if let isOn = try? value.decode(Bool.self) {
                // `false` is how some say there's nothing.
                text = isOn ? "1" : nil
                isRounded = isOn
                isFalse = !isOn
            } else {
                isUnreadable = true
            }
        }

        var int: Int? {
            if let number { return number }
            guard let text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
            return Int(text) ?? Double(text).flatMap { Int(exactly: $0.rounded()) }
        }

        /// The number when it's a whole one, as 3 and "3.0" are and 1.6
        /// and `true` aren't. For what names something, where nearly isn't the
        /// same.
        var whole: Int? {
            if isRounded { return nil }
            if let number { return number }
            guard let text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
            return Int(text) ?? Double(text).flatMap { Int(exactly: $0) }
        }
    }

    fileprivate struct Kept<Entry: XtreamEntry>: Decodable {
        let value: Entry?

        init(from decoder: Decoder) { value = (try? decoder.container(keyedBy: Key.self)).flatMap(Entry.init) }
    }

    /// A list, or the object some services send when its numbering has a hole
    /// in it. Anything else is an empty list. `Element` must never throw, as
    /// a list can't get past an entry that does.
    fileprivate struct LooseList<Element: Decodable>: Decodable {
        var elements: [Element] = []
        var isAccount = false
        /// An object whose names aren't all numbers, which a list with a hole
        /// in its numbering never is.
        var isNamed = false
        /// A list or an object, with or without anything in it, and not
        /// `false`, `null` or some other single thing.
        var isList = false

        init(from decoder: Decoder) {
            if var list = try? decoder.unkeyedContainer() {
                isList = true
                elements.reserveCapacity(list.count ?? 0)
                while !list.isAtEnd {
                    if (try? list.decodeNil()) == true { continue }
                    guard let element = try? list.decode(Element.self) else { return }
                    elements.append(element)
                }
            } else if let object = try? decoder.container(keyedBy: Key.self) {
                isList = true
                isAccount = object.contains("user_info")
                isNamed = object.allKeys.contains { $0.intValue == nil }
                let keys = object.allKeys.sorted { ($0.intValue ?? .max, $0.stringValue) < ($1.intValue ?? .max, $1.stringValue) }
                elements = keys.compactMap { try? object.decode(Element.self, forKey: $0) }
            }
        }
    }
}

extension KeyedDecodingContainer<XtreamReply.Key> {
    fileprivate func loose(_ key: XtreamReply.Key) -> XtreamReply.Loose { (try? decode(XtreamReply.Loose.self, forKey: key)) ?? .init() }
}
