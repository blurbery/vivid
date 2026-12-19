#if os(iOS)
import CoreSpotlight
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// One library title as Spotlight keeps it: its name, a short type and year
/// line, and an identifier scoped to the viewer. Never artwork, a link, a
/// server name or address, or a raw account or profile ID.
struct LibrarySpotlightEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case movie, series, other

        /// Servers name the type in different cases ("Movie", "movie").
        init(libraryType: String) {
            switch libraryType.lowercased() {
            case "movie": self = .movie
            case "series", "tvshow", "show": self = .series
            default: self = .other
            }
        }
    }

    /// `<domain>|<content ID>`.
    let uniqueIdentifier: String
    /// The viewer's domain (see `LibrarySpotlightPlan.domain(for:)`).
    let domainIdentifier: String
    let title: String
    let description: String?
    let kind: Kind
}

/// The decisions behind Spotlight's library items, kept free of state so
/// they can be checked on their own.
enum LibrarySpotlightPlan {
    /// How many items go to Spotlight at once. Between batches a run checks
    /// it was cancelled and that the viewer hasn't changed.
    static let batchSize = 500

    /// Bump when the items change shape, so every device reindexes in full.
    ///
    /// v2 came with the saved list (`LibrarySpotlightSnapshot`). Builds
    /// before it write a v1 marker and know nothing of the list, so going
    /// back to one and forward again must not find a marker that vouches
    /// for a list the older build never kept up to date.
    static let markerVersion = "v2"

    /// The active profile's complete library file.
    struct LibraryFile: Equatable, Sendable {
        let server: String
        let profile: String
        let url: URL
        let modified: Date
    }

    /// What one indexing run adds, and the marker saved once it finishes.
    struct Target: Equatable, Sendable {
        let domain: String
        let viewerKey: String
        let marker: String
        let libraryURL: URL
    }

    enum Decision: Equatable, Sendable {
        /// Spotlight may not show this library: remove everything.
        case purge
        /// Spotlight may show this library, as `Target` describes.
        case index(Target)
    }

    /// Whether Spotlight may hold this viewer's library. The library must
    /// belong to the same server and profile as the viewer the Home Screen
    /// rules allow.
    /// The Home Screen rules, plus one of Spotlight's own. A widget hides its
    /// rows when the time-away lock would ask who's watching, but Spotlight
    /// items can't be taken away while Vivid isn't running, so Spotlight
    /// holds nothing while the launch setting asks again after time away.
    static func spotlightViewer(
        _ viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        launchBehavior: ProfileLaunchBehavior
    ) -> Result<HomeScreenViewer, TopShelfAccess.Refusal> {
        if launchBehavior.awayTimeout != nil { return .failure(.awayLock) }
        return viewer
    }

    static func decide(
        isEnabled: Bool,
        viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        library: LibraryFile?
    ) -> Decision {
        guard isEnabled, case .success(let viewer) = viewer, let library,
              library.server == viewer.serverID, library.profile == viewer.profileID
        else { return .purge }
        // The sign-in marker is part of the key, so signing in again
        // reindexes, as does a library read that replaces the file.
        let viewerKey = hash([viewer.serverID, viewer.savedAccountID, viewer.profileID, viewer.accountEpoch])
        let marker = "\(markerVersion)|\(viewerKey)|\(library.modified.timeIntervalSince1970)"
        return .index(Target(domain: domain(for: viewer), viewerKey: viewerKey, marker: marker, libraryURL: library.url))
    }

    /// The viewer's Spotlight domain: a SHA-256 of the server, saved profile
    /// and profile IDs, so no raw ID reaches Spotlight.
    static func domain(for viewer: HomeScreenViewer) -> String {
        hash([viewer.serverID, viewer.savedAccountID, viewer.profileID])
    }

    static func hash(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The entry for one library title, or nil for one without a name or ID.
    static func entry(for title: StudioLibraryDatabase.SearchTitle, domain: String) -> LibrarySpotlightEntry? {
        let name = title.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !title.contentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let kind = LibrarySpotlightEntry.Kind(libraryType: title.type)
        return LibrarySpotlightEntry(uniqueIdentifier: "\(domain)|\(title.contentId)", domainIdentifier: domain,
                                     title: name, description: description(for: kind, year: title.year), kind: kind)
    }

    /// "Movie · 2024", "Series · 2019", or the type or year alone.
    static func description(for kind: LibrarySpotlightEntry.Kind, year: Int?) -> String? {
        switch (kind, year) {
        case (.movie, let year?):
            String(localized: "Movie · \(String(year))",
                   comment: "Spotlight description for a movie from the library, with its release year, e.g. Movie · 2024")
        case (.series, let year?):
            String(localized: "Series · \(String(year))",
                   comment: "Spotlight description for a series from the library, with the year it began, e.g. Series · 2019")
        case (.movie, nil):
            String(localized: "Movie")
        case (.series, nil):
            String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        case (.other, let year?):
            String(year)
        case (.other, nil):
            nil
        }
    }

    /// The Spotlight item for an entry: title, description and type only.
    static func searchableItem(for entry: LibrarySpotlightEntry) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: entry.kind == .movie ? .movie : .content)
        attributes.title = entry.title
        attributes.displayName = entry.title
        attributes.contentDescription = entry.description
        let item = CSSearchableItem(uniqueIdentifier: entry.uniqueIdentifier,
                                    domainIdentifier: entry.domainIdentifier,
                                    attributeSet: attributes)
        // Items otherwise expire after a month while the saved marker still
        // says they're there. Vivid removes them itself.
        item.expirationDate = .distantFuture
        return item
    }

    /// `vivid://item/<id>` for a Spotlight item of the current viewer's
    /// domain, and nil for any other, including one left by another viewer.
    static func deepLink(forSpotlightIdentifier identifier: String, currentDomain: String?) -> URL? {
        guard let currentDomain, !currentDomain.isEmpty,
              let separator = identifier.firstIndex(of: "|"),
              identifier[..<separator] == currentDomain
        else { return nil }
        return HomeWidgetLink.link("item", String(identifier[identifier.index(after: separator)...]))
    }

    // MARK: Updating

    /// What a saved list of Spotlight's items must name to be used for
    /// `target` on this device: the item version, the viewer's key (so the
    /// sign-in too) and this device's copy of the index.
    static func snapshotScope(for target: Target, indexToken: String) -> String {
        "\(markerVersion)|\(target.viewerKey)|\(indexToken)"
    }

    /// Whether the marker a complete run saved is for `target`'s viewer, the
    /// current item version and this device's copy of the index, whatever
    /// library file it was for. Only then may the next run change what's
    /// there rather than replace it.
    static func marker(_ stored: String, isForViewerOf target: Target, indexToken: String) -> Bool {
        stored.hasPrefix("\(markerVersion)|\(target.viewerKey)|") && stored.hasSuffix("|\(indexToken)")
    }

    /// A short, stable summary of everything an entry gives Spotlight apart
    /// from its identifier: its name, description and type. Two runs give
    /// the same value for the same entry, on any launch.
    static func fingerprint(of entry: LibrarySpotlightEntry) -> UInt64 {
        // 0xFE and 0xFF never appear in UTF-8, so the parts can't run together.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(entry.title.utf8.count + (entry.description?.utf8.count ?? 0) + 3)
        bytes.append(contentsOf: entry.title.utf8)
        bytes.append(0xFF)
        if let description = entry.description {
            bytes.append(contentsOf: description.utf8)
            bytes.append(0xFF)
        } else {
            bytes.append(0xFE)
        }
        switch entry.kind {
        case .movie: bytes.append(0)
        case .series: bytes.append(1)
        case .other: bytes.append(2)
        }
        return SHA256.hash(data: bytes).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }
}

/// A note on the device that Spotlight asked for items again, or that the
/// saved list couldn't be deleted before Spotlight was changed or emptied,
/// so what Spotlight holds isn't what any marker or list says. A file rather
/// than a default, because it must be on the disk before the request is
/// acknowledged, and defaults get there some time after they're set. It's
/// kept beside the saved list until a run has replaced everything, or a
/// removal is confirmed and the list is gone.
enum LibrarySpotlightLossRecord {
    /// Beside the saved list, so there is none where no list is kept.
    static func url(beside snapshotURL: URL?) -> URL? {
        snapshotURL?.appendingPathExtension("lost")
    }

    /// Writes the record, and says whether it's there. With nowhere to keep
    /// one there's no list to distrust either, and that counts as written,
    /// or Spotlight would ask for ever.
    static func write(at url: URL?) -> Bool {
        guard let url else { return true }
        if FileManager.default.fileExists(atPath: url.path) { return true }
        return (try? Data().write(to: url, options: .atomic)) != nil
    }

    static func exists(at url: URL?) -> Bool {
        guard let url else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func remove(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// What the last complete run left in Spotlight: each item's content ID and
/// the fingerprint of its entry. The next run compares a new library with
/// it, and changes only the titles that were added, changed or removed.
///
/// Saved as one file in Caches, beside the index token and for the same
/// reason: backups leave Caches out, and a restored device's Spotlight
/// starts empty. It holds no title, description, artwork, link or server
/// detail.
///
/// The file is the proof that Spotlight holds what it lists. It's deleted
/// before anything in Spotlight changes and written only once a run has
/// finished, so a run that failed, was cancelled or was cut short by Vivid
/// quitting leaves none, and a missing file always means everything is
/// replaced.
struct LibrarySpotlightSnapshot: Equatable, Sendable {
    /// Names this list. The indexer saves the same value in its defaults
    /// when the run that wrote the list is marked done, so a list written by
    /// a run that was replaced before then is never taken for what Spotlight
    /// holds.
    let stamp: String
    /// See `LibrarySpotlightPlan.snapshotScope(for:indexToken:)`.
    let scope: String
    /// Fingerprint by content ID.
    let items: [String: UInt64]

    /// No larger file is read, and no larger list is saved. A library of
    /// 150,000 titles takes 2 to 7 MB.
    static let maximumBytes = 32 * 1024 * 1024
    /// No list of more items is read or saved.
    static let maximumItems = 1_000_000

    private static let magic: [UInt8] = Array("VSLS".utf8) + [1]
    private static let checksumLength = 32
    /// Set in an ID's length when it's saved as packed hex.
    private static let packedFlag: UInt16 = 0x8000

    /// The file's bytes: a format mark, the stamp, the scope, the IDs, the
    /// fingerprints, then a SHA-256 of all of it. An ID made only of an even
    /// number of `0-9a-f`, as Emby's and Jellyfin's 32-character IDs are,
    /// takes half the room. Nil when a value is too long for the format, or
    /// the list is larger than will be read back.
    func encoded() -> Data? {
        guard items.count <= Self.maximumItems else { return nil }
        var data = Data(Self.magic)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        for text in [stamp, scope] {
            guard let length = UInt16(exactly: text.utf8.count) else { return nil }
            append(length)
            data.append(contentsOf: text.utf8)
        }
        guard let count = UInt32(exactly: items.count) else { return nil }
        append(count)
        data.reserveCapacity(data.count + items.count * 28 + Self.checksumLength)
        var fingerprints: [UInt64] = []
        fingerprints.reserveCapacity(items.count)
        // The fingerprints and checksum still to come, so a list that would
        // end up too large stops as soon as it's known.
        let trailer = items.count * MemoryLayout<UInt64>.size + Self.checksumLength
        for (id, fingerprint) in items {
            if let packed = Self.packedHex(id) {
                append(UInt16(packed.count) | Self.packedFlag)
                data.append(contentsOf: packed)
            } else {
                guard let length = UInt16(exactly: id.utf8.count), length & Self.packedFlag == 0 else { return nil }
                append(length)
                data.append(contentsOf: id.utf8)
            }
            fingerprints.append(fingerprint)
            guard data.count + trailer <= Self.maximumBytes else { return nil }
        }
        for fingerprint in fingerprints { append(fingerprint) }
        data.append(contentsOf: SHA256.hash(data: data))
        return data.count <= Self.maximumBytes ? data : nil
    }

    /// The stamp and scope at the start of the list saved at `url`, read
    /// without the rest of the file, or nil when they can't be read. The
    /// checksum isn't checked: these only decide whether to trust a marker,
    /// and the stamp is random.
    static func header(at url: URL) -> (stamp: String, scope: String)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_096), data.count >= magic.count,
              data.prefix(magic.count).elementsEqual(magic)
        else { return nil }
        var offset = magic.count
        func text() -> String? {
            guard data.count - offset >= 2 else { return nil }
            let length = Int(data[data.startIndex + offset]) | Int(data[data.startIndex + offset + 1]) << 8
            offset += 2
            guard length & Int(packedFlag) == 0, data.count - offset >= length else { return nil }
            defer { offset += length }
            let start = data.startIndex + offset
            return String(bytes: data[start..<start + length], encoding: .utf8)
        }
        guard let stamp = text(), let scope = text() else { return nil }
        return (stamp, scope)
    }

    /// Nil for anything `encoded()` didn't write in full, and for anything
    /// larger than the limits, which is turned away before it's read through.
    init?(
        encoded data: Data,
        maximumBytes: Int = LibrarySpotlightSnapshot.maximumBytes,
        maximumItems: Int = LibrarySpotlightSnapshot.maximumItems
    ) {
        let bodyLength = data.count - Self.checksumLength
        guard data.count <= maximumBytes, bodyLength >= Self.magic.count,
              data.prefix(Self.magic.count).elementsEqual(Self.magic),
              SHA256.hash(data: data.prefix(bodyLength)).elementsEqual(data.suffix(Self.checksumLength))
        else { return nil }
        let parsed: (stamp: String, scope: String, items: [String: UInt64])? = data.withUnsafeBytes { raw in
            let bytes = UnsafeRawBufferPointer(rebasing: raw[..<bodyLength])
            var offset = Self.magic.count
            func integer<T: FixedWidthInteger>(_: T.Type) -> T? {
                guard bytes.count - offset >= MemoryLayout<T>.size else { return nil }
                defer { offset += MemoryLayout<T>.size }
                return T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            func slice(_ length: Int) -> UnsafeRawBufferPointer? {
                guard bytes.count - offset >= length else { return nil }
                defer { offset += length }
                return UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + length])
            }
            // Nil for bytes that aren't UTF-8, rather than a repaired string.
            func text(_ length: Int) -> String? {
                slice(length).flatMap { String(bytes: $0, encoding: .utf8) }
            }
            guard let stampLength = integer(UInt16.self), let stamp = text(Int(stampLength)),
                  let scopeLength = integer(UInt16.self), let scope = text(Int(scopeLength)),
                  let count = integer(UInt32.self), count <= maximumItems,
                  // Each item takes at least its length and its fingerprint.
                  Int(count) <= (bytes.count - offset) / 10
            else { return nil }
            var ids: [String] = []
            ids.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let length = integer(UInt16.self) else { return nil }
                let packed = length & Self.packedFlag != 0
                let stored = Int(length & ~Self.packedFlag)
                guard let id = packed ? slice(stored).map(Self.hex) : text(stored) else { return nil }
                ids.append(id)
            }
            var items = [String: UInt64](minimumCapacity: ids.count)
            for id in ids {
                guard let fingerprint = integer(UInt64.self) else { return nil }
                items[id] = fingerprint
            }
            guard offset == bytes.count, items.count == ids.count else { return nil }
            return (stamp, scope, items)
        }
        guard let parsed else { return nil }
        self.init(stamp: parsed.stamp, scope: parsed.scope, items: parsed.items)
    }

    init(stamp: String, scope: String, items: [String: UInt64]) {
        self.stamp = stamp
        self.scope = scope
        self.items = items
    }

    /// The saved list, or nil when there's none or it can't be read. A file
    /// over the limit isn't opened.
    static func load(
        from url: URL,
        maximumBytes: Int = LibrarySpotlightSnapshot.maximumBytes
    ) -> LibrarySpotlightSnapshot? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maximumBytes,
              let data = try? Data(contentsOf: url)
        else { return nil }
        return LibrarySpotlightSnapshot(encoded: data, maximumBytes: maximumBytes)
    }

    /// Deletes the saved list, and says whether none is left.
    @discardableResult
    static func discard(at url: URL?) -> Bool {
        guard let url else { return true }
        try? FileManager.default.removeItem(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// Whether the list was saved, in place of any other.
    func save(to url: URL) -> Bool {
        guard let data = encoded() else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// The bytes an ID of lowercase hex stands for, or nil for any other ID.
    private static func packedHex(_ id: String) -> [UInt8]? {
        let digits = id.utf8
        guard !digits.isEmpty, digits.count % 2 == 0, digits.count / 2 < Int(packedFlag) else { return nil }
        var packed: [UInt8] = []
        packed.reserveCapacity(digits.count / 2)
        var high: UInt8?
        for digit in digits {
            let value: UInt8
            switch digit {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = digit - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): value = digit - UInt8(ascii: "a") + 10
            default: return nil
            }
            if let first = high {
                packed.append(first << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return packed
    }

    private static func hex(_ bytes: UnsafeRawBufferPointer) -> String {
        var digits: [UInt8] = []
        digits.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            digits.append(hexDigits[Int(byte >> 4)])
            digits.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: digits, as: UTF8.self)
    }
}
#endif
