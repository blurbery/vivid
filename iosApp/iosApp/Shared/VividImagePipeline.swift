// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import os
import SwiftUI
import UIKit

// MARK: - Requests

/// One piece of artwork at one decoded size, owned by one cache scope.
/// Priority only orders the work, so it isn't part of equality or the key.
struct VividImageRequest: Hashable, Sendable {
    enum Priority: Sendable { case low, normal, high }

    /// The decoded size. Fill covers the box; otherwise the image fits inside it.
    struct ThumbnailOptions: Hashable, Sendable {
        enum Unit { case pixels }
        enum ContentMode { case aspectFill, aspectFit }

        let width: Int
        let height: Int
        let fill: Bool

        init(maxPixelSize: Float) {
            width = Int(maxPixelSize)
            height = Int(maxPixelSize)
            fill = false
        }

        init(size: CGSize, unit: Unit, contentMode: ContentMode) {
            width = max(1, Int(size.width.rounded(.up)))
            height = max(1, Int(size.height.rounded(.up)))
            fill = contentMode == .aspectFill
        }
    }

    let url: URL
    let cacheScope: String
    var priority: Priority
    var thumbnail: ThumbnailOptions?
    /// Gaussian blur applied once at decode, as a fraction of the decoded
    /// width, so the cached image is already soft and nothing runs per frame.
    var softening: Float?
    /// Crops transparent margins at decode, so a logo's visible edge sits
    /// where the layout puts the image.
    var trimsTransparentEdges = false
    /// For profile pictures only: a signed link that has expired, or whose
    /// server can't be reached, gives the last copy saved under it. All
    /// other artwork needs the server's word before a stale copy is used.
    var keepsLastCopy = false

    /// Moves a link saved on another of the server's addresses onto the one
    /// in use, so it still loads and shares a cache entry with links made
    /// now. The app sets it once at launch; Top Shelf compiles this file
    /// without the server list, so it keeps links as they are.
    ///
    /// `nonisolated(unsafe)`: written once at launch, before any artwork
    /// loads, then only read, on every request. Checking it would mean
    /// taking a lock to build every request.
    nonisolated(unsafe) static var rebasedURL: (URL) -> URL = { $0 }

    /// A link as it reads at each of its server's addresses, for removing
    /// what was cached while any of them was in use. Set with `rebasedURL`,
    /// and `nonisolated(unsafe)` for the same reason.
    nonisolated(unsafe) static var addressVariants: (URL) -> Set<URL> = { [$0] }

    init(url: URL, priority: Priority = .normal, cacheScope: String = VividCacheScope.artwork) {
        self.init(exactURL: Self.rebasedURL(url), priority: priority, cacheScope: cacheScope)
    }

    /// A request for `url` exactly as given, not moved onto the address in
    /// use: for removing what was cached under another address.
    init(exactURL url: URL, priority: Priority = .normal, cacheScope: String = VividCacheScope.artwork) {
        self.url = url
        self.priority = priority
        self.cacheScope = cacheScope
    }

    /// This request with another URL and every other field kept.
    func replacingURL(_ url: URL) -> Self {
        var copy = Self(exactURL: url, priority: priority, cacheScope: cacheScope)
        copy.thumbnail = thumbnail
        copy.softening = softening
        copy.trimsTransparentEdges = trimsTransparentEdges
        copy.keepsLastCopy = keepsLastCopy
        return copy
    }

    /// This request at its server's address in use now, which can have
    /// changed since the request was built.
    var atAddressInUse: Self { replacingURL(Self.rebasedURL(url)) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url
            && lhs.cacheScope == rhs.cacheScope
            && lhs.thumbnail == rhs.thumbnail
            && lhs.softening == rhs.softening
            && lhs.trimsTransparentEdges == rhs.trimsTransparentEdges
            && lhs.keepsLastCopy == rhs.keepsLastCopy
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(cacheScope)
        hasher.combine(thumbnail)
        hasher.combine(softening)
        hasher.combine(trimsTransparentEdges)
        hasher.combine(keepsLastCopy)
    }

    /// Another size or another signature can stand in while the new request
    /// loads. Never cross scopes or treatments.
    func isSameArtwork(as other: Self) -> Bool {
        guard cacheScope == other.cacheScope, softening == other.softening,
              trimsTransparentEdges == other.trimsTransparentEdges else { return false }
        if url == other.url || ServerArtworkSizing.identity(of: url) == ServerArtworkSizing.identity(of: other.url) {
            return true
        }
        return sharesSignedLink(with: other)
    }

    /// The same picture at the same size, asked for under a new signature.
    /// Another path, version, size, scope or treatment is never a renewal.
    func isRenewal(of other: Self) -> Bool {
        cacheScope == other.cacheScope && thumbnail == other.thumbnail && softening == other.softening
            && trimsTransparentEdges == other.trimsTransparentEdges && sharesSignedLink(with: other)
    }

    /// Whether both are signed links that differ in nothing but their signature.
    private func sharesSignedLink(with other: Self) -> Bool {
        let stored = storageURL
        return stored != url && stored != other.url && stored == other.storageURL
    }

    /// The memory cache key. It keeps the whole link, signature included, so
    /// building it never parses the link; a signed link's new signature
    /// decodes again from the bytes on disk.
    var key: NSString {
        let size = "\(thumbnail?.width ?? 0)x\(thumbnail?.height ?? 0)"
        return "\(cacheScope)|\(url.absoluteString)|\(size)|\(thumbnail?.fill ?? false)|\(softening ?? 0)|\(trimsTransparentEdges ? "trim" : "")\(keepsLastCopy ? "|last" : "")" as NSString
    }

    /// Where this artwork's bytes are kept on disk: the link itself, or a
    /// signed link's storage link (`VividSignedArtwork`).
    var storageURL: URL { VividSignedArtwork.storageURL(for: url) }
}

// MARK: - Signed links

/// Silo signs artwork links, and the link to the same artwork comes back
/// with a new signature every few hours. Its bytes are kept on disk under a
/// storage link made from the link without its signature, so every signature
/// shares one entry.
///
/// Only the three forms `SiloAPICompatibility.artworkExpiry` reads are
/// recognised, each only in the whole shape its signer writes, and only
/// their signing parameters are dropped. Those say when the link was signed,
/// how long for and by whom, never which image it is: Silo signs the path,
/// Amazon the path and the rest of the query, and a Cloudflare token the
/// path. Every other query item stays, in the order and encoding given, so
/// two links share an entry only when they differ in nothing but their
/// signature. A different order can cost a second download, never the wrong
/// image. Any other link is returned as it is.
///
/// A storage link is `vivid-signed-https://<host>/<hash>`: the link's scheme
/// after `storageSchemePrefix`, its host and port, and the SHA-256 of the
/// whole link without its signature. Nothing that can be requested has such
/// a scheme, so a signed link's entry and its shared download are never
/// those of an unsigned link, even one at the same address: a public
/// placeholder there can't stand in for the signed artwork, or the reverse.
/// And the hash keeps the path and the other query items, which can hold
/// secrets of their own, out of the disk cache.
enum VividSignedArtwork {
    static let storageSchemePrefix = "vivid-signed-"

    /// What every Amazon S3 presigned link carries. A session token is there
    /// only for temporary credentials.
    private static let amazonParameters = [
        "X-Amz-Algorithm", "X-Amz-Credential", "X-Amz-Date", "X-Amz-Expires",
        "X-Amz-Signature", "X-Amz-SignedHeaders",
    ]
    private static let amazonSessionToken = "X-Amz-Security-Token"

    static func storageURL(for url: URL) -> URL {
        // Most artwork isn't signed, so look before parsing.
        let link = url.absoluteString
        guard link.contains("sig=") || link.contains("X-Amz-Signature=") || link.contains("verify="),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let items = components.percentEncodedQueryItems
        else { return url }
        /// A parameter given once and not empty. One given twice is nobody's
        /// signature.
        func value(_ name: String) -> String? {
            let values = items.filter { $0.name == name }.map(\.value)
            guard values.count == 1, let value = values[0], !value.isEmpty else { return nil }
            return value
        }

        var signing = Set<String>()
        // Silo: `exp=<unix time>&sig=<signature>`.
        if value("sig") != nil, value("exp").map(isDigits) == true { signing.formUnion(["exp", "sig"]) }
        // An Amazon S3 presigned link, with every parameter one has, and a
        // session token that is whole when there is one.
        let hasSessionToken = items.contains { $0.name == amazonSessionToken }
        if amazonParameters.allSatisfy({ value($0) != nil }), value("X-Amz-Expires").map(isDigits) == true,
           value("X-Amz-Date").map(isAmazonDate) == true,
           !hasSessionToken || value(amazonSessionToken) != nil {
            signing.formUnion(amazonParameters)
            signing.insert(amazonSessionToken)
        }
        // A Cloudflare token as Silo writes it: `verify=<unix time>-<token>`,
        // the token being the Base64 of a SHA-256 HMAC.
        if let verify = value("verify"), let dash = verify.firstIndex(of: "-"),
           isDigits(String(verify[..<dash])), isHMACToken(String(verify[verify.index(after: dash)...])) {
            signing.insert("verify")
        }
        guard !signing.isEmpty else { return url }
        let kept = items.filter { !signing.contains($0.name) }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        components.fragment = nil
        guard let address = components.string else { return url }
        // What is left can hold secrets of its own, a token among the query
        // items say, so the storage link names it only by its hash.
        let hash = SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
        var storage = URLComponents()
        storage.scheme = storageSchemePrefix + scheme
        storage.host = components.host
        storage.port = components.port
        storage.path = "/" + hash
        if let url = storage.url { return url }
        // A host that can't be written back still gets its own entry: the
        // hash covers it.
        storage.host = "signed"
        storage.port = nil
        return storage.url ?? url
    }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// `yyyyMMddTHHmmssZ`, as every presigned link's signing time is
    /// written. Any other form isn't a signature the app can read.
    private static func isAmazonDate(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 16, bytes[8] == UInt8(ascii: "T"), bytes[15] == UInt8(ascii: "Z"),
              (bytes[0..<8] + bytes[9..<15]).allSatisfy({ (48...57).contains($0) })
        else { return false }
        // A real time, not just its shape: no thirteenth month.
        return amazonDateFormatter.date(from: text) != nil
    }

    private static let amazonDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.isLenient = false
        return formatter
    }()

    /// 32 bytes in Base64, percent-encoded or not: 43 characters of either
    /// Base64 alphabet, with or without the `=` that pads them.
    private static func isHMACToken(_ encoded: String) -> Bool {
        guard var token = encoded.removingPercentEncoding?.utf8[...] else { return false }
        if token.last == UInt8(ascii: "=") { token = token.dropLast() }
        return token.count == 43 && token.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "/")
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }
    }
}

/// How long a signed link's stored response may be used without asking the
/// server, read from the response as the session's own cache reads it for
/// every other link.
enum VividArtworkFreshness {
    /// For a response that names no lifetime: about as long as a signed link
    /// lasts, so replaced artwork shows up no later than it did when every
    /// new link was downloaded.
    static let unstatedLifetime: TimeInterval = 4 * 60 * 60
    /// Whatever the response says, the server is asked again after this.
    static let longestLifetime: TimeInterval = 30 * 24 * 60 * 60
    /// A confirmed entry is written again, to restart its lifetime on disk,
    /// only when that lifetime is at least this long. A shorter one is
    /// remembered in memory, so confirming artwork never rewrites it every
    /// few hours.
    static let rewrittenLifetime: TimeInterval = 24 * 60 * 60
    /// How old a profile picture's entry is before `renewSigned` writes it
    /// again.
    static let renewalAge: TimeInterval = 24 * 60 * 60
    /// When the entry was stored, by this device's clock, in Unix seconds.
    /// The pipeline adds it, as a server's `Date` can't be compared with it.
    static let storedAtHeader = "X-Vivid-Stored-At"
    /// A random name for each downloaded body, so an answer about one copy is
    /// never applied to another written in its place, even an identical one
    /// in the same second.
    static let copyHeader = "X-Vivid-Copy"
    /// A metadata rewrite keeps the body ID but gets its own revision so
    /// the disk check can tell it apart from the previous write. On the
    /// original write the body ID itself serves as the revision.
    static let revisionHeader = "X-Vivid-Revision"
    /// The only headers kept with a signed link's bytes: what its lifetime
    /// and a check with the server read, and what describes the bytes.
    /// Anything else a server sends, such as `Content-Location` or
    /// `Set-Cookie`, could leave a signed link or a credential on disk.
    static let keptHeaders = [
        "Age", "Cache-Control", "Content-Length", "Content-Type", "Date", "ETag", "Expires", "Last-Modified", "Vary",
    ]
    /// Those a "not modified" answer replaces.
    static let confirmedHeaders = ["Age", "Cache-Control", "Date", "ETag", "Expires", "Last-Modified", "Vary"]

    /// `names` as `response` has them, under exactly those names.
    static func headers(_ names: [String], of response: HTTPURLResponse) -> [String: String] {
        names.reduce(into: [:]) { $0[$1] = response.value(forHTTPHeaderField: $1) }
    }

    /// Whether `headers` carry `Vary: *`: the answer is for the request that
    /// got it and no other.
    static func variesOnEverything(_ headers: [String: String]) -> Bool {
        headers["Vary"]?.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "*" }) == true
    }

    /// A different signature is a different request, even for the same image.
    static func forbidsReuse(_ headers: [String: String], directives: [String]? = nil) -> Bool {
        variesOnEverything(headers) || (directives ?? cacheControlDirectives(of: headers)).contains("no-store")
    }

    /// The seconds a response with `headers` stays fresh from `receivedAt`,
    /// when it arrived: zero when the server must be asked every time, and
    /// nil when it mustn't be stored at all.
    static func lifetime(of headers: [String: String], receivedAt: Date) -> TimeInterval? {
        let directives = cacheControlDirectives(of: headers)
        if forbidsReuse(headers, directives: directives) { return nil }
        if directives.contains(where: { $0 == "no-cache" || $0.hasPrefix("no-cache=") }) { return 0 }
        var lifetime = unstatedLifetime
        if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }) {
            lifetime = Int(maxAge.dropFirst("max-age=".count)).map(TimeInterval.init) ?? 0
        } else if let expires = headers["Expires"] {
            // Measured from the server's own `Date`, or from the arrival
            // when it sent none. Never from the time of asking, which would
            // take the time already spent off the lifetime.
            let sentAt = headers["Date"].flatMap(date(fromHeader:)) ?? receivedAt
            lifetime = date(fromHeader: expires)?.timeIntervalSince(sentAt) ?? 0
        }
        if let age = headers["Age"].flatMap({ Int($0) }), age >= 0 { lifetime -= TimeInterval(age) }
        return min(max(0, lifetime), longestLifetime)
    }

    /// The `Cache-Control` directives `headers` name, without their values,
    /// so a server's usual answer, whose `max-age` changes with every link,
    /// reads the same each time while a new `no-cache` doesn't.
    static func directiveNames(of headers: [String: String]) -> Set<String> {
        Set(cacheControlDirectives(of: headers).compactMap { directive in
            let name = directive.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) }
            return name.flatMap { $0.isEmpty ? nil : $0 }
        })
    }

    /// `Cache-Control`'s directives, lowercased and trimmed, split on the
    /// commas between them but not on those inside a quoted value, as in
    /// `private="X-A, X-B"`.
    static func cacheControlDirectives(of headers: [String: String]) -> [String] {
        var directives: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for character in headers["Cache-Control"]?.lowercased() ?? "" {
            if escaped {
                escaped = false
            } else if inQuotes, character == "\\" {
                escaped = true
            } else if character == "\"" {
                inQuotes.toggle()
            } else if character == ",", !inQuotes {
                directives.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(character)
        }
        directives.append(current.trimmingCharacters(in: .whitespaces))
        return directives.filter { !$0.isEmpty }
    }

    /// Whether a response received at `receivedAt` can still be used at
    /// `now` without asking the server. A clock set back to before it
    /// arrived makes it stale, never fresh for longer.
    static func isFresh(_ headers: [String: String], receivedAt: Date, now: Date) -> Bool {
        guard let lifetime = lifetime(of: headers, receivedAt: receivedAt), lifetime > 0 else { return false }
        let elapsed = now.timeIntervalSince(receivedAt)
        return elapsed >= 0 && elapsed < lifetime
    }

    /// An entity tag without its weak marker, for telling whether a "not
    /// modified" is about the version that was asked about.
    static func opaqueTag(_ tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("W/") ? String(trimmed.dropFirst(2)) : trimmed
    }

    /// The request header that asks the server whether a response with
    /// `headers` has changed.
    static func validator(of headers: [String: String]) -> (field: String, value: String)? {
        if let tag = headers["ETag"], !tag.isEmpty { return ("If-None-Match", tag) }
        if let modified = headers["Last-Modified"], !modified.isEmpty { return ("If-Modified-Since", modified) }
        return nil
    }

    /// An HTTP date. Only read for a response without `max-age`, so the
    /// formatter is made when it's needed.
    private static func date(fromHeader text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}

final class VividImageContainer: Sendable {
    let image: UIImage
    init(_ image: UIImage) { self.image = image }
}

// MARK: - Cache

/// Decoded images in memory, and downloaded bytes on disk in one URL cache
/// per scope. The session fills that cache under each link; the pipeline
/// fills it for signed links, under their storage links
/// (`VividSignedArtwork`).
///
/// `@unchecked Sendable`: `NSCache` is thread-safe but not marked
/// `Sendable`, and its scope caches and generation are guarded by its locks.
final class VividImageCache: @unchecked Sendable {
    enum Caches { case memory }

    /// A signed link's bytes as they were last stored, with the headers that
    /// now describe them: the stored ones, or the server's latest "not
    /// modified".
    struct SignedEntry {
        let data: Data
        let headers: [String: String]
        /// This copy's `copyHeader`, so an answer about it is never applied
        /// to another copy written in its place.
        let copy: String
        /// False when the server has to be asked before the bytes are used.
        let isFresh: Bool
    }

    /// Taken when a signed download starts, and handed back with its answer.
    /// The answer is written only if its artwork wasn't removed in between,
    /// by itself, with its scope or by an account switch, so a removal that
    /// lands after the answer arrived can't have its artwork put back.
    /// Removing other artwork in the scope doesn't stop it. Nor is it
    /// written over the answer to a download that started later.
    // The key is an immutable string created by confirmationKey.
    struct WriteToken: @unchecked Sendable {
        fileprivate let key: NSString
        fileprivate let everywhere: Int
        fileprivate let inScope: Int
        fileprivate let ofArtwork: Int
        /// Where this download falls among all signed downloads, by start.
        fileprivate let order: Int
    }

    /// What is kept about one artwork while downloads of it are under way.
    private struct Downloads {
        var underWay = 0
        /// Removals of this artwork alone since the first of them started.
        var removals = 0
        /// The `order` of the latest download whose answer was applied.
        var answered = 0
    }

    /// The server's latest "not modified" for a signed entry: the headers it
    /// left the entry with, and when it arrived.
    private final class Confirmation {
        let copy: String
        let headers: [String: String]
        let receivedAt: Date

        init(copy: String, headers: [String: String], receivedAt: Date) {
            self.copy = copy
            self.headers = headers
            self.receivedAt = receivedAt
        }
    }

    private static let diskCapacityLimit = 256 * 1024 * 1024
    private static let folder = "com.vivid.app.artwork/v2/"

    private let memory = NSCache<NSString, VividImageContainer>()
    private let diskCapacity: Int
    fileprivate let now: @Sendable () -> Date
    private let responseLock = NSLock()
    private var responseCaches: [String: URLCache] = [:]
    /// What the server last confirmed about signed entries whose lifetime is
    /// too short to write again. Each is for an entry that is stale on disk,
    /// so losing one only means asking the server again.
    private let confirmations = NSCache<NSString, Confirmation>()
    /// Held for every removal and every write of a signed entry, so the two
    /// never interleave, and guards the counts behind `WriteToken`.
    private let writeLock = NSLock()
    private var removalsEverywhere = 0
    /// Removals of everything in a scope.
    private var removals: [String: Int] = [:]
    /// Each artwork with a signed download under way, and no other, so this
    /// never outgrows the downloads in flight.
    private var downloads: [NSString: Downloads] = [:]
    private var downloadsStarted = 0
    /// The profile pictures `renewSigned` has written again in this run.
    private var renewed = Set<NSString>()
    /// The profile pictures `discardRemovedPicture` has seen in this run and
    /// that haven't been stored again since.
    private var removedPictures = Set<NSString>()
    /// Bumped whenever memory is cleared, so a decode that started before the
    /// clear can't put its image back.
    private let generationLock = NSLock()
    private var generation = 0

    init(costLimit: Int, countLimit: Int, diskCapacity: Int, now: @escaping @Sendable () -> Date = { Date() }) {
        memory.totalCostLimit = costLimit
        memory.countLimit = countLimit
        confirmations.countLimit = 4096
        self.diskCapacity = diskCapacity
        self.now = now
    }

    /// The scope's disk cache. Pre-login (`unowned-`) scopes get none.
    func responses(for scope: String) -> URLCache {
        responseLock.lock()
        defer { responseLock.unlock() }
        if let cache = responseCaches[scope] { return cache }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Self.folder + scope, isDirectory: true)
        let cache = URLCache(
            memoryCapacity: 0,
            diskCapacity: scope.hasPrefix("unowned-") ? 0 : min(diskCapacity, Self.diskCapacityLimit),
            directory: directory
        )
        responseCaches[scope] = cache
        return cache
    }

    subscript(request: VividImageRequest) -> VividImageContainer? {
        get { memory.object(forKey: request.key) }
        set {
            guard let newValue else {
                memory.removeObject(forKey: request.key)
                return
            }
            let cost = newValue.image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
            memory.setObject(newValue, forKey: request.key, cost: cost)
        }
    }

    #if os(tvOS)
    func setMemoryLimits(cost: Int, count: Int) {
        memory.totalCostLimit = cost
        memory.countLimit = count
    }
    #endif

    var currentGeneration: Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }

    /// Stores the image only if memory hasn't been cleared since `expected`.
    func store(_ image: VividImageContainer, for request: VividImageRequest, generation expected: Int) {
        generationLock.lock()
        defer { generationLock.unlock() }
        guard generation == expected else { return }
        self[request] = image
    }

    func removeAll(caches: Caches) {
        generationLock.lock()
        defer { generationLock.unlock() }
        generation &+= 1
        memory.removeAllObjects()
    }

    /// Whether the artwork's bytes are on disk, under any signature of a
    /// signed link.
    func containsData(for request: VividImageRequest) -> Bool {
        storedResponse(at: request.storageURL, scope: request.cacheScope) != nil
    }

    /// Removes the artwork's bytes from disk, whichever signature of a signed
    /// link stored them, and stops a download of it already under way from
    /// writing its answer. Downloads of other artwork in the scope keep
    /// theirs.
    func removeCachedData(for request: VividImageRequest, unlessCancelled: Bool = false) {
        writeLock.lock()
        defer { writeLock.unlock() }
        // A Home replacement may have been superseded while waiting for a write.
        if unlessCancelled && Task.isCancelled { return }
        downloads[Self.confirmationKey(request.storageURL, scope: request.cacheScope)]?.removals &+= 1
        discard(request.storageURL, scope: request.cacheScope)
    }

    /// Removes everything on disk for `scope`.
    func removeAllData(inScope scope: String) {
        writeLock.lock()
        defer { writeLock.unlock() }
        removals[scope, default: 0] &+= 1
        // Nothing still settling in the scope is given to the disk again.
        let prefix = "\(scope)|"
        settling = settling.filter { !($0.key as String).hasPrefix(prefix) }
        responses(for: scope).removeAllCachedResponses()
        confirmations.removeAllObjects()
    }

    /// Stops every signed download already under way from writing its
    /// answer: for an account switch, which cancels them all.
    func invalidateWrites() {
        writeLock.lock()
        defer { writeLock.unlock() }
        removalsEverywhere &+= 1
    }

    /// A signed download of the artwork at `storageURL` is starting. Each
    /// call is matched by one to `endSignedDownload`, once the download has
    /// stored its answer or given up.
    func beginSignedDownload(at storageURL: URL, scope: String) -> WriteToken {
        writeLock.lock()
        defer { writeLock.unlock() }
        let key = Self.confirmationKey(storageURL, scope: scope)
        downloadsStarted &+= 1
        var artwork = downloads[key] ?? Downloads()
        artwork.underWay += 1
        downloads[key] = artwork
        return WriteToken(key: key, everywhere: removalsEverywhere, inScope: removals[scope, default: 0],
                          ofArtwork: artwork.removals, order: downloadsStarted)
    }

    func checkSignedRequest(_ token: WriteToken, scope: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCurrent(token, scope: scope) else { throw CancellationError() }
    }

    func endSignedDownload(_ token: WriteToken) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard var artwork = downloads[token.key] else { return }
        artwork.underWay -= 1
        downloads[token.key] = artwork.underWay > 0 ? artwork : nil
    }

    /// Whether nothing has removed the token's artwork since its download
    /// started. Call with `writeLock` held.
    private func isCurrent(_ token: WriteToken, scope: String) -> Bool {
        token.everywhere == removalsEverywhere && token.inScope == removals[scope, default: 0]
            && token.ofArtwork == downloads[token.key]?.removals
    }

    /// Whether a download that started later has already had its answer
    /// applied. Call with `writeLock` held.
    private func isSuperseded(_ token: WriteToken) -> Bool {
        (downloads[token.key]?.answered ?? 0) > token.order
    }

    /// Call with `writeLock` held.
    private func currentCopy(at storageURL: URL, scope: String) -> String? {
        (current(at: storageURL, scope: scope)?.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: VividArtworkFreshness.copyHeader)
    }

    private static func revision(of stored: CachedURLResponse?) -> String? {
        guard let response = stored?.response as? HTTPURLResponse else { return nil }
        return response.value(forHTTPHeaderField: VividArtworkFreshness.revisionHeader)
            ?? response.value(forHTTPHeaderField: VividArtworkFreshness.copyHeader)
    }

    /// Call with `writeLock` held.
    private func discard(_ storageURL: URL, scope: String) {
        apply(nil, at: storageURL, scope: scope)
        confirmations.removeObject(forKey: Self.confirmationKey(storageURL, scope: scope))
    }

    // MARK: Settling

    /// A change to a signed entry that `URLCache` may not hold yet.
    ///
    /// `URLCache` writes to disk after its call returns, and until an
    /// entry's write has got there it drops another write to the same entry
    /// without a word: the earlier one stays, for good. A removal is applied
    /// later too, so the entry can still be read for a moment, and a write
    /// that follows it closely can be removed with it. On a slow disk that
    /// window is long enough for an entry stored, checked with the server
    /// and written again in quick succession to keep the older answer.
    ///
    /// So the cache keeps the latest state of an entry it has just changed
    /// and answers from that, and a change that came close behind another
    /// is checked once `URLCache` has had time to take the first, and given
    /// to it again if it holds something else.
    private struct Settling {
        enum State {
            /// The first change in a while: `URLCache` takes it as it comes
            /// and already answers with it.
            case taken
            /// Close behind another change, so `URLCache` may have dropped
            /// it.
            case stored(CachedURLResponse)
            case removed
        }

        let id: Int
        let state: State
        let storageURL: URL
        let scope: String
        /// Whether another change to the entry came just before this one.
        let followsAnother: Bool
        var attempts = 0
    }

    /// How long `URLCache` is given to take a change before one that
    /// followed it is checked.
    static let settleInterval: TimeInterval = 1
    private static let settleAttempts = 3
    private let settleQueue = DispatchQueue(label: "com.vivid.app.artwork.settle", qos: .utility)
    /// Guarded by `writeLock`. Each entry is gone within a few seconds.
    private var settling: [NSString: Settling] = [:]
    private var settlingCount = 0

    /// Gives `URLCache` a signed entry's new state, `nil` to remove it, and
    /// keeps it here until the disk can be trusted to have it. Any other
    /// link is the session's own to store, and is only removed. Call with
    /// `writeLock` held.
    private func apply(_ response: CachedURLResponse?, at storageURL: URL, scope: String) {
        Self.give(response, to: responses(for: scope), at: storageURL)
        guard storageURL.scheme?.hasPrefix(VividSignedArtwork.storageSchemePrefix) == true else { return }
        let key = Self.confirmationKey(storageURL, scope: scope)
        let followsAnother = settling[key] != nil
        let state: Settling.State
        if let response {
            state = followsAnother ? .stored(response) : .taken
        } else {
            state = .removed
        }
        settlingCount &+= 1
        let id = settlingCount
        settling[key] = Settling(id: id, state: state, storageURL: storageURL, scope: scope, followsAnother: followsAnother)
        settle(key, id: id, after: Self.settleInterval)
    }

    private static func give(_ response: CachedURLResponse?, to disk: URLCache, at storageURL: URL) {
        if let response {
            disk.storeCachedResponse(response, for: URLRequest(url: storageURL))
        } else {
            disk.removeCachedResponse(for: URLRequest(url: storageURL))
        }
    }

    private func settle(_ key: NSString, id: Int, after delay: TimeInterval) {
        settleQueue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.settle(key, id: id) }
    }

    private func settle(_ key: NSString, id: Int) {
        writeLock.lock()
        defer { writeLock.unlock() }
        // A later change to the entry has its own check.
        guard var entry = settling[key], entry.id == id else { return }
        let expected: CachedURLResponse?
        switch entry.state {
        case .taken:
            settling[key] = nil
            return
        case .stored(let response): expected = response
        case .removed: expected = nil
        }
        let disk = responses(for: entry.scope)
        guard entry.followsAnother, entry.attempts < Self.settleAttempts,
              Self.revision(of: disk.cachedResponse(for: URLRequest(url: entry.storageURL))) != Self.revision(of: expected)
        else {
            settling[key] = nil
            return
        }
        // The disk holds something else, so the change was dropped or
        // undone. By now the change before it has been taken.
        Self.give(expected, to: disk, at: entry.storageURL)
        entry.attempts += 1
        settling[key] = entry
        settle(key, id: id, after: Self.settleInterval * Double(1 << entry.attempts))
    }

    /// What the cache holds for a signed entry: the state it was last given
    /// while that settles, and the disk's otherwise. Call with `writeLock`
    /// held.
    private func current(at storageURL: URL, scope: String) -> CachedURLResponse? {
        switch settling[Self.confirmationKey(storageURL, scope: scope)]?.state {
        case .stored(let response): return response
        case .removed: return nil
        case .taken, nil: return responses(for: scope).cachedResponse(for: URLRequest(url: storageURL))
        }
    }

    /// The stored response at `storageURL`, as the cache would read it now.
    /// The disk is read without the lock, as it always was.
    func storedResponse(at storageURL: URL, scope: String) -> CachedURLResponse? {
        writeLock.lock()
        let state = settling[Self.confirmationKey(storageURL, scope: scope)]?.state
        writeLock.unlock()
        switch state {
        case .stored(let response): return response
        case .removed: return nil
        case .taken, nil: return responses(for: scope).cachedResponse(for: URLRequest(url: storageURL))
        }
    }

    func removeCachedImage(for request: VividImageRequest, caches: Caches) {
        memory.removeObject(forKey: request.key)
    }

    // MARK: Signed links

    func signedEntry(at storageURL: URL, scope: String) -> SignedEntry? {
        guard let stored = storedResponse(at: storageURL, scope: scope) else { return nil }
        return signedEntry(from: stored, scope: scope)
    }

    /// The body may have been replaced and its replacement confirmed since
    /// this read took its copy of the stored response.
    func signedEntry(from stored: CachedURLResponse, scope: String) -> SignedEntry? {
        guard let response = stored.response as? HTTPURLResponse, response.statusCode == 200,
              let storageURL = response.url,
              let stamp = response.value(forHTTPHeaderField: VividArtworkFreshness.storedAtHeader).flatMap({ TimeInterval($0) })
        else { return nil }
        var headers = VividArtworkFreshness.headers(VividArtworkFreshness.keptHeaders, of: response)
        var receivedAt = Date(timeIntervalSince1970: stamp)
        let copy = response.value(forHTTPHeaderField: VividArtworkFreshness.copyHeader) ?? ""
        if let confirmation = confirmations.object(forKey: Self.confirmationKey(storageURL, scope: scope)),
           confirmation.copy == copy {
            headers = confirmation.headers
            receivedAt = confirmation.receivedAt
        }
        let isFresh = VividArtworkFreshness.isFresh(headers, receivedAt: receivedAt, now: now())
        return SignedEntry(data: stored.data, headers: headers, copy: copy, isFresh: isFresh)
    }

    /// Keeps a signed link's bytes under its storage link, with `headers`
    /// (already cut down to `VividArtworkFreshness.keptHeaders`) and a stamp
    /// of when they arrived. An answer the server says not to store, or one
    /// that could neither be reused nor checked, replaces nothing and clears
    /// what was there. Nothing is written if the artwork was removed after
    /// `token` was taken, or if a download that started later has already
    /// had its answer applied: the later answer is the newer one, whichever
    /// arrives first. `copy` is the `SignedEntry.copy` the download found
    /// when it started, if it found one.
    @discardableResult
    func storeSigned(
        _ data: Data, headers: [String: String], at storageURL: URL, scope: String, unlessRemovedSince token: WriteToken,
        replacing copy: String? = nil
    ) -> String? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard isCurrent(token, scope: scope) else {
            // Not written, but an answer the server says not to keep still
            // takes away the copy it was asked over, if that is still the
            // one there. A copy stored in its place since isn't this
            // answer's to remove.
            if VividArtworkFreshness.lifetime(of: headers, receivedAt: now()) == nil, let copy, !copy.isEmpty,
               currentCopy(at: storageURL, scope: scope) == copy {
                discard(storageURL, scope: scope)
            }
            return nil
        }
        guard !isSuperseded(token) else { return nil }
        downloads[token.key]?.answered = token.order
        removedPictures.remove(token.key)
        return write(data, headers: headers, at: storageURL, scope: scope)
    }

    /// A slow decode can finish after another signature has replaced the body.
    func discardUndecodableCopy(_ copy: String, for request: VividImageRequest) {
        let url = request.storageURL
        writeLock.lock()
        defer { writeLock.unlock() }
        guard currentCopy(at: url, scope: request.cacheScope) == copy else { return }
        discard(url, scope: request.cacheScope)
    }

    /// The server no longer has a profile picture: its `copy` on disk goes,
    /// then what is decoded. That can be at any size and under an older
    /// signature, so all of memory is cleared, as for any other removal, which
    /// also keeps out a decode already under way. A picture still refused
    /// later has nothing left to clear.
    func discardRemovedPicture(_ copy: String?, for request: VividImageRequest) {
        if let copy { discardUndecodableCopy(copy, for: request) }
        let key = Self.confirmationKey(request.storageURL, scope: request.cacheScope)
        writeLock.lock()
        let isFirst = removedPictures.insert(key).inserted
        // The removal takes its turn among the downloads, so an answer still
        // on its way to an earlier request isn't stored.
        downloadsStarted &+= 1
        downloads[key]?.answered = downloadsStarted
        writeLock.unlock()
        if isFirst || copy != nil { removeAll(caches: .memory) }
    }

    /// Writes a profile picture's entry again as it is, at most once a run.
    /// `URLCache` drops the entries written longest ago once a scope is full,
    /// however often they are read, so a profile's own posters would push
    /// out its picture. The entry keeps its age, so the server is asked
    /// about it no later than before. Nothing is written if the picture was
    /// removed after `token` was taken.
    func renewSigned(_ copy: String, for request: VividImageRequest, unlessRemovedSince token: WriteToken) {
        let storageURL = request.storageURL
        let key = Self.confirmationKey(storageURL, scope: request.cacheScope)
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !renewed.contains(key), isCurrent(token, scope: request.cacheScope),
              let stored = current(at: storageURL, scope: request.cacheScope),
              let response = stored.response as? HTTPURLResponse,
              response.value(forHTTPHeaderField: VividArtworkFreshness.copyHeader) == copy,
              let stamp = response.value(forHTTPHeaderField: VividArtworkFreshness.storedAtHeader).flatMap({ TimeInterval($0) }),
              now().timeIntervalSince1970 - stamp >= VividArtworkFreshness.renewalAge
        else { return }
        var headers = VividArtworkFreshness.headers(
            VividArtworkFreshness.keptHeaders + [VividArtworkFreshness.storedAtHeader, VividArtworkFreshness.copyHeader], of: response)
        headers[VividArtworkFreshness.revisionHeader] = UUID().uuidString
        guard let kept = HTTPURLResponse(url: storageURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        renewed.insert(key)
        apply(CachedURLResponse(response: kept, data: stored.data), at: storageURL, scope: request.cacheScope)
    }

    /// The server answered "not modified" for `entry`. Its bytes stay as they
    /// are, and its lifetime, directives and validators are now the answer's,
    /// over those it had.
    ///
    /// The entry is written again when the answer gives it a long lifetime,
    /// and whenever what is on disk would otherwise say more than the server
    /// now does: a longer lifetime than the answer leaves it, or a validator
    /// the answer replaced. A later launch has only the disk to go on, and
    /// must not get back a month the server has since withdrawn. Any other
    /// answer, the usual few more hours, is remembered in memory, so artwork
    /// confirmed every few hours isn't rewritten each time.
    func confirmSigned(
        _ entry: SignedEntry, headers confirmed: [String: String], at storageURL: URL, scope: String,
        unlessRemovedSince token: WriteToken
    ) {
        writeLock.lock()
        defer { writeLock.unlock() }
        // Only for the body it checked, even if its headers changed. A
        // removal of this artwork since, or a newer download stored in its
        // place, leaves nothing to confirm; a removal of other artwork in the
        // scope doesn't, so a stricter answer is never lost to an unrelated
        // eviction. An account switch stops it whatever the entry.
        guard token.everywhere == removalsEverywhere,
              !entry.copy.isEmpty, let response = current(at: storageURL, scope: scope)?.response as? HTTPURLResponse,
              response.value(forHTTPHeaderField: VividArtworkFreshness.copyHeader) == entry.copy
        else { return }
        // A later request wins for metadata, but cannot keep this same
        // body reusable after the server has forbidden it.
        if isSuperseded(token) {
            if VividArtworkFreshness.forbidsReuse(confirmed) { discard(storageURL, scope: scope) }
            return
        }
        downloads[token.key]?.answered = token.order
        let now = self.now()
        // An answer that says nothing about caching leaves the entry's own
        // headers standing, apart from those of the earlier transfer.
        func standing(_ headers: [String: String]) -> [String: String] {
            headers.filter { $0.key != "Age" && $0.key != "Date" }
        }
        let headers = standing(entry.headers).merging(confirmed) { $1 }
        guard let lifetime = VividArtworkFreshness.lifetime(of: headers, receivedAt: now) else {
            discard(storageURL, scope: scope)
            return
        }
        // What the disk and the answer each promise, both without the time a
        // transfer had already spent (`Age`), so an unchanged answer reads
        // as unchanged however old its copy was.
        // A concurrent confirmation may already have rewritten the headers.
        let stored = standing(VividArtworkFreshness.headers(VividArtworkFreshness.keptHeaders, of: response))
        let storedLifetime = VividArtworkFreshness.lifetime(of: stored, receivedAt: now) ?? 0
        let answeredLifetime = VividArtworkFreshness.lifetime(of: standing(headers), receivedAt: now) ?? 0
        let replacedValidator = stored["ETag"] != headers["ETag"] || stored["Last-Modified"] != headers["Last-Modified"]
        // A directive the answer added or dropped, such as `no-cache`, is
        // written even when neither lifetime says anything: an entry whose
        // `Expires` has passed leaves both at zero.
        let changedDirectives = VividArtworkFreshness.directiveNames(of: stored)
            != VividArtworkFreshness.directiveNames(of: headers)
        if lifetime >= VividArtworkFreshness.rewrittenLifetime || storedLifetime > answeredLifetime || replacedValidator
            || changedDirectives {
            write(entry.data, headers: headers, at: storageURL, scope: scope, preserving: entry.copy)
        } else {
            confirmations.setObject(Confirmation(copy: entry.copy, headers: headers, receivedAt: now),
                                    forKey: Self.confirmationKey(storageURL, scope: scope))
        }
    }

    /// Call with `writeLock` held.
    @discardableResult
    private func write(
        _ data: Data, headers: [String: String], at storageURL: URL, scope: String, preserving copy: String? = nil
    ) -> String? {
        let now = self.now()
        confirmations.removeObject(forKey: Self.confirmationKey(storageURL, scope: scope))
        var stamped = headers
        stamped[VividArtworkFreshness.storedAtHeader] = String(Int(now.timeIntervalSince1970))
        stamped[VividArtworkFreshness.copyHeader] = copy ?? UUID().uuidString
        if copy != nil { stamped[VividArtworkFreshness.revisionHeader] = UUID().uuidString }
        // `Vary` is read above, to refuse `Vary: *`, but not stored: the
        // cache would match it against the lookup's own request headers and
        // never return the entry.
        stamped["Vary"] = nil
        // Built on the storage link, so no signature is written to disk.
        guard let lifetime = VividArtworkFreshness.lifetime(of: headers, receivedAt: now),
              lifetime > 0 || VividArtworkFreshness.validator(of: headers) != nil,
              let kept = HTTPURLResponse(url: storageURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: stamped)
        else {
            discard(storageURL, scope: scope)
            return nil
        }
        apply(CachedURLResponse(response: kept, data: data), at: storageURL, scope: scope)
        return stamped[VividArtworkFreshness.copyHeader]
    }

    private static func confirmationKey(_ storageURL: URL, scope: String) -> NSString {
        "\(scope)|\(storageURL.absoluteString)" as NSString
    }
}

// MARK: - Transfer priority

/// On-screen artwork shares two connections per host with prefetching. Each
/// shared transfer holds one priority, taken from its first request and
/// raised when a more urgent request joins, so a poster that was being
/// prefetched is promoted once it's visible. Also forwards diagnostics metrics.
///
/// `@unchecked Sendable`: URLSession calls it on its delegate queue while
/// the flight actors raise it; its task and value are guarded by
/// `lock`.
final class VividTransferPriority: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var storedValue: Float

    /// Read under `lock`, as `raise(to:)` can change it from another thread.
    var value: Float {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    init(_ priority: VividImageRequest.Priority) {
        storedValue = Self.value(for: priority)
    }

    static func value(for priority: VividImageRequest.Priority) -> Float {
        switch priority {
        case .low: URLSessionTask.lowPriority
        case .normal: URLSessionTask.defaultPriority
        case .high: URLSessionTask.highPriority
        }
    }

    /// Never lowers the priority.
    func raise(to priority: VividImageRequest.Priority) {
        let wanted = Self.value(for: priority)
        lock.lock()
        defer { lock.unlock() }
        guard wanted > storedValue else { return }
        storedValue = wanted
        task?.priority = wanted
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
        task.priority = storedValue
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        VividImageMetricsDelegate.shared.urlSession(session, task: task, didFinishCollecting: metrics)
    }

    /// Follows redirects as before, except from HTTPS down to plain HTTP on a
    /// public host, which App Transport Security used to refuse.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(PlainHTTPRedirectGuard.allows(from: response.url, to: request.url) ? request : nil)
    }
}

// MARK: - Pipeline

/// `@unchecked Sendable`: its sessions are guarded by `sessionLock`, and its
/// session-configuration closure, called from any thread, isn't `Sendable`.
final class VividImagePipeline: @unchecked Sendable {
    /// The app replaces it once at launch, before any artwork loads, with one
    /// built from the platform's decoded-image budget (fixed on iOS, set by
    /// the device's memory on tvOS). Read from any thread, so it's behind a
    /// lock.
    static var shared: VividImagePipeline {
        get { sharedStorage.withLock { $0 } }
        set {
            // Hands back the pipeline it replaces, so that one is released
            // after the lock, not while it's held.
            _ = sharedStorage.withLock { current in
                let replaced = current
                current = newValue
                return replaced
            }
        }
    }
    private static let sharedStorage = OSAllocatedUnfairLock(initialState: VividImagePipeline())

    private static let maxDownloadBytes = 32 * 1024 * 1024
    private static let maxDecodedEdge = 4096.0

    private struct SessionKey: Hashable {
        let scope: String
        let storesResponses: Bool
    }

    let cache: VividImageCache
    private let sessionConfiguration: () -> URLSessionConfiguration
    private let sessionLock = NSLock()
    private var sessions: [SessionKey: URLSession] = [:]
    private let decoding = OperationQueue()
    private let flights = VividImageFlights()
    private let dataFlights = VividImageDataFlights()

    init(
        costLimit: Int = 96 * 1024 * 1024,
        countLimit: Int = 180,
        diskCapacity: Int = 1_024 * 1024 * 1024,
        now: @escaping @Sendable () -> Date = { Date() },
        sessionConfiguration: @escaping () -> URLSessionConfiguration = { .default }
    ) {
        self.sessionConfiguration = sessionConfiguration
        cache = VividImageCache(costLimit: costLimit, countLimit: countLimit, diskCapacity: diskCapacity, now: now)
        decoding.maxConcurrentOperationCount = 2
        #if os(tvOS)
        decoding.qualityOfService = .utility
        #else
        decoding.qualityOfService = .userInitiated
        #endif
    }

    // MARK: Images

    func image(for request: VividImageRequest) async throws -> UIImage {
        let diagnostics = VividImageDiagnostics.shared
        if let cached = cache[request] {
            diagnostics.count("memory.hit")
            return cached.image
        }
        diagnostics.count("memory.miss")
        let generation = cache.currentGeneration
        let result = try await flights.load(request) { [self] priority in
            let dataStart = diagnostics.timestamp
            let answer = try await imageData(for: request, imagePriority: priority)
            diagnostics.duration("dataWait", since: dataStart)
            try Task.checkCancellation()
            return try await decoded(answer, for: request, generation: generation, priority: priority)
        }
        try Task.checkCancellation()
        return result.image
    }

    /// Decodes on the decode queue and stores the result in memory.
    private func decoded(
        _ answer: VividImageDataFlights.Answer, for request: VividImageRequest, generation: Int, priority: VividImagePriority
    ) async throws -> VividImageContainer {
        let diagnostics = VividImageDiagnostics.shared
        let queuedAt = diagnostics.timestamp
        let qos = request.priority == .low ? "utility" : "demand"
        let cancellation = VividImageDecodeCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let operation = BlockOperation { [self] in
                    diagnostics.duration("decodeQueue.\(qos)", since: queuedAt)
                    let decodeStart = diagnostics.timestamp
                    defer { diagnostics.duration("decode.\(qos)", since: decodeStart) }
                    do {
                        // A cancelled operation still runs, so the continuation
                        // is always resumed, but it skips the decode.
                        try cancellation.check()
                        let image = try Self.decode(answer.data, request: request) {
                            if let copy = answer.copy { cache.discardUndecodableCopy(copy, for: request) }
                        }
                        try cancellation.check()
                        let container = VividImageContainer(image)
                        cache.store(container, for: request, generation: generation)
                        continuation.resume(returning: container)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                priority.attach(operation)
                decoding.addOperation(operation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    // MARK: Bytes

    func data(for request: VividImageRequest) async throws -> Data {
        try await imageData(for: request).data
    }

    private func imageData(for request: VividImageRequest, imagePriority: VividImagePriority? = nil) async throws -> VividImageDataFlights.Answer {
        guard request.keepsLastCopy, request.storageURL != request.url else {
            return try await checkedData(for: request, imagePriority: imagePriority)
        }
        return try await lastingData(for: request, imagePriority: imagePriority)
    }

    /// `checkedData` for a `keepsLastCopy` request. A saved profile keeps the
    /// picture link from when it was last open, and the link expires long
    /// before the profile is opened again. The storage link leaves out only
    /// the signature, so the copy under it is the picture the link names; a
    /// changed picture has a link, and so an entry, of its own.
    ///
    /// Outside the shared download, so a strict request that shares it never
    /// gets the last copy.
    private func lastingData(for request: VividImageRequest, imagePriority: VividImagePriority?) async throws -> VividImageDataFlights.Answer {
        try Task.checkCancellation()
        let token = cache.beginSignedDownload(at: request.storageURL, scope: request.cacheScope)
        defer { cache.endSignedDownload(token) }
        /// Every copy shown is kept from eviction, wherever it came from.
        func renewed(_ answer: VividImageDataFlights.Answer) -> VividImageDataFlights.Answer {
            if let copy = answer.copy { cache.renewSigned(copy, for: request, unlessRemovedSince: token) }
            return answer
        }
        func lastCopy() -> VividImageDataFlights.Answer? {
            cache.signedEntry(at: request.storageURL, scope: request.cacheScope).map { .init(data: $0.data, copy: $0.copy) }
        }
        let expiry = SiloAPICompatibility.artworkExpiry(request.url.absoluteString)
        func hasExpired() -> Bool { expiry.map { $0 <= cache.now() } ?? false }
        let saved = lastCopy()
        // The server can only refuse an expired link, so it isn't asked.
        if let saved, hasExpired() { return renewed(saved) }
        do {
            return renewed(try await checkedData(for: request, imagePriority: imagePriority))
        } catch let error as VividImageHTTPError
            where VividImageHTTPError.rejectedLinkStatuses.contains(error.statusCode) && !hasExpired() {
            // The link is still good, so a missing picture has been removed
            // from the server, and its copies go too. A 403 may be about
            // something else: the copy stays, unused.
            if error.statusCode != 403 { cache.discardRemovedPicture(saved?.copy, for: request) }
            throw error
        } catch where error is VividImageHTTPError || (error as? URLError).map({ $0.code != .cancelled }) == true {
            // Expired on the way, or no answer about the picture at all.
            try Task.checkCancellation()
            guard let last = lastCopy() else { throw error }
            return renewed(last)
        }
    }

    private func checkedData(for request: VividImageRequest, imagePriority: VividImagePriority?) async throws -> VividImageDataFlights.Answer {
        try Task.checkCancellation()
        if request.url.isFileURL {
            return .init(data: try Data(contentsOf: request.url, options: .mappedIfSafe))
        }
        // Display, crop, palette and disk warming share a download only for the
        // same artwork in the same scope: the identical URL, or any signature
        // of a signed link. Each size keeps its own decode.
        let storageURL = request.storageURL
        // Keep this artwork's removal count alive across both flights, even
        // while no transfer owns it. Each transfer still gets its own order.
        let original = storageURL == request.url ? nil : cache.beginSignedDownload(at: storageURL, scope: request.cacheScope)
        defer { if let original { cache.endSignedDownload(original) } }
        do {
            let shared = try await dataFlights.answer(
                storageURL, scope: request.cacheScope, priority: request.priority, imagePriority: imagePriority
            ) { [self] transfer in
                try await download(request, storageURL: storageURL, original: original, transfer: transfer)
            }
            // Unless the server said the bytes answer the link that asked
            // for them and no other (`no-store` or `Vary: *`), and that was another
            // signature of this artwork.
            if shared.onlyFor == nil || shared.onlyFor == request.url { return shared }
        } catch let rejection as VividSignedLinkRejection {
            // The shared download used another signature of this artwork, and
            // the server turned that one down: an older link still loading as
            // its replacement arrives, say. This link may still be good.
            guard rejection.url != request.url else { throw rejection.error }
        }
        // Either way this link gets its own try, shared only with the same
        // signature.
        #if DEBUG
        await debugBeforeSignedRetry?()
        #endif
        try Task.checkCancellation()
        if let original { try cache.checkSignedRequest(original, scope: request.cacheScope) }
        do {
            return try await dataFlights.answer(
                request.url, scope: request.cacheScope, priority: request.priority, imagePriority: imagePriority
            ) { [self] transfer in
                try await download(request, storageURL: storageURL, original: original, transfer: transfer)
            }
        } catch let rejection as VividSignedLinkRejection {
            throw rejection.error
        }
    }

    private func download(
        _ request: VividImageRequest, storageURL: URL, original: VividImageCache.WriteToken?, transfer: VividTransferPriority
    ) async throws -> VividImageDataFlights.Answer {
        guard let original else {
            let data = try await answer(to: URLRequest(url: request.url), for: request, storesResponse: true, transfer: transfer).data
            return .init(data: data)
        }
        // A signed link. Its bytes are read and stored here, under its
        // storage link, so the next signature finds them.
        let diagnostics = VividImageDiagnostics.shared
        let writeToken = cache.beginSignedDownload(at: storageURL, scope: request.cacheScope)
        defer { cache.endSignedDownload(writeToken) }
        // Invalidation can land while the flight is being scheduled.
        try cache.checkSignedRequest(original, scope: request.cacheScope)
        let stored = cache.signedEntry(at: storageURL, scope: request.cacheScope)
        if let stored, stored.isFresh {
            diagnostics.count("signed.diskHit")
            return .init(data: stored.data, copy: stored.copy)
        }
        // Stale, so the server is asked whether it has changed. "Not
        // modified" costs no body and no write.
        var urlRequest = URLRequest(url: request.url)
        let validator = stored.flatMap { VividArtworkFreshness.validator(of: $0.headers) }
        if let validator { urlRequest.setValue(validator.value, forHTTPHeaderField: validator.field) }
        func fetch(_ urlRequest: URLRequest, acceptsNotModified: Bool) async throws -> (Data, HTTPURLResponse) {
            do {
                return try await answer(
                    to: urlRequest, for: request, storesResponse: false, transfer: transfer, acceptsNotModified: acceptsNotModified)
            } catch let error as VividImageHTTPError where VividImageHTTPError.rejectedLinkStatuses.contains(error.statusCode) {
                throw VividSignedLinkRejection(url: request.url, error: error)
            }
        }
        var (data, response) = try await fetch(urlRequest, acceptsNotModified: validator != nil)
        // A "not modified" that names another version than the one asked
        // about doesn't vouch for the stored bytes, so they aren't relabelled
        // with it: the image itself is asked for instead.
        if response.statusCode == 304, let validator, validator.field == "If-None-Match",
           let tag = response.value(forHTTPHeaderField: "ETag"),
           VividArtworkFreshness.opaqueTag(tag) != VividArtworkFreshness.opaqueTag(validator.value) {
            diagnostics.count("signed.mismatchedNotModified")
            try Task.checkCancellation()
            (data, response) = try await fetch(URLRequest(url: request.url), acceptsNotModified: false)
        }
        // Removing the artwork cancels its download, which mustn't then put
        // the entry back. A removal can still land after this check, so the
        // write itself is refused once anything has been removed from the
        // scope since the download started.
        try Task.checkCancellation()
        #if DEBUG
        await debugBeforeSignedStore?()
        #endif
        let names = response.statusCode == 304 ? VividArtworkFreshness.confirmedHeaders : VividArtworkFreshness.keptHeaders
        let headers = VividArtworkFreshness.headers(names, of: response)
        // no-store and Vary: * restrict both a new image and a confirmation of the stored
        // image to the signature that asked for it.
        let onlyFor = VividArtworkFreshness.forbidsReuse(headers) ? request.url : nil
        if response.statusCode == 304, let stored {
            diagnostics.count("signed.notModified")
            cache.confirmSigned(stored, headers: headers, at: storageURL, scope: request.cacheScope, unlessRemovedSince: writeToken)
            return .init(data: stored.data, onlyFor: onlyFor, copy: stored.copy)
        }
        diagnostics.count("signed.download")
        if response.statusCode == 200 {
            // Some servers send binary images without a specific MIME type.
            let type = response.mimeType?.lowercased()
            guard !data.isEmpty, type == nil || type == "application/octet-stream" || type?.hasPrefix("image/") == true else {
                if let stored { cache.discardUndecodableCopy(stored.copy, for: request) }
                throw URLError(.cannotDecodeContentData)
            }
            let copy = cache.storeSigned(data, headers: headers, at: storageURL, scope: request.cacheScope,
                                         unlessRemovedSince: writeToken, replacing: stored?.copy)
            return .init(data: data, onlyFor: onlyFor, copy: copy)
        }
        return .init(data: data, onlyFor: onlyFor)
    }

    /// One request and its answer. Anything outside 200 to 299 is an error,
    /// reported for the link that was asked for when the server turned it
    /// down, except a "not modified" the caller asked for.
    private func answer(
        to urlRequest: URLRequest,
        for request: VividImageRequest,
        storesResponse: Bool,
        transfer: VividTransferPriority,
        acceptsNotModified: Bool = false
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await VividImageRetry.load {
            try await session(for: request.cacheScope, storesResponses: storesResponse).data(for: urlRequest, delegate: transfer)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode),
           !(acceptsNotModified && http.statusCode == 304) {
            if VividImageHTTPError.rejectedLinkStatuses.contains(http.statusCode) {
                NotificationCenter.default.post(name: .vividArtworkLinkRejected, object: request.url)
            }
            throw VividImageHTTPError(statusCode: http.statusCode)
        }
        guard let http = response as? HTTPURLResponse, data.count <= Self.maxDownloadBytes else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    /// The scope's session. With `storesResponses` it keeps every answer in
    /// the scope's disk cache under the link asked for, as it always has.
    /// Signed links use one without a cache, since the pipeline stores their
    /// bytes itself: the session would otherwise keep a second copy under
    /// each signature, which no request cache policy prevents, and
    /// `willCacheResponse` isn't called for `data(for:)`. Each session has
    /// its own two connections per host.
    private func session(for scope: String, storesResponses: Bool) -> URLSession {
        let key = SessionKey(scope: scope, storesResponses: storesResponses)
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let session = sessions[key] { return session }
        let configuration = sessionConfiguration()
        configuration.urlCache = storesResponses ? cache.responses(for: scope) : nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        let session = URLSession(configuration: configuration)
        sessions[key] = session
        return session
    }

    private func sessionSnapshot() -> [URLSession] {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return Array(sessions.values)
    }

    private func cancelAllTransfers() async {
        for session in sessionSnapshot() {
            for task in await session.allTasks { task.cancel() }
        }
    }

    // MARK: Clearing

    func removeCachedArtwork(for urls: Set<URL>, scope: String = VividCacheScope.artwork) async {
        // At every address of the server, since each was stored under the
        // address in use when it was fetched, and under any signature of a
        // signed link.
        let urls = urls.reduce(into: Set<URL>()) { stored, url in
            stored.formUnion(VividImageRequest.addressVariants(url).map(VividSignedArtwork.storageURL(for:)))
        }
        cache.removeAll(caches: .memory)
        await flights.cancel(urls: urls, scope: scope)
        await dataFlights.cancel(urls: urls, scope: scope)
        for url in urls {
            cache.removeCachedData(for: VividImageRequest(exactURL: url, cacheScope: scope))
        }
    }

    /// Removes everything cached in `scope`, on disk and in memory, and
    /// cancels its work in flight: for a profile being deleted, whichever
    /// addresses its artwork came from.
    func removeAllArtwork(inScope scope: String) async {
        cache.removeAll(caches: .memory)
        await flights.cancel(scope: scope)
        await dataFlights.cancel(scope: scope)
        cache.removeAllData(inScope: scope)
    }

    /// Called before the next account is published. Cancels the shared work,
    /// not just its waiters, and stops earlier decodes refilling memory.
    func cancelForAccountSwitch() async {
        cache.invalidateWrites()
        cache.removeAll(caches: .memory)
        await flights.cancelAll()
        await dataFlights.cancelAll()
        await cancelAllTransfers()
    }

    #if os(iOS)
    /// The iPad app on a Mac is killed with 0xdead10cc if it's suspended while
    /// an artwork response cache holds its SQLite write lock. On the Mac only,
    /// stop artwork transfers as the app goes to the background and keep a
    /// short window for cache writes to finish. Failed artwork retries on return.
    @MainActor
    func prepareForMacSuspension() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        let window = SuspensionWindow()
        window.id = UIApplication.shared.beginBackgroundTask(withName: "Vivid artwork cache") {
            MainActor.assumeIsolated { window.end() }
        }
        Task { @MainActor [self] in
            await cancelAllTransfers()
            try? await Task.sleep(for: .seconds(2))
            window.end()
        }
    }

    @MainActor
    private final class SuspensionWindow {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
    #endif

    // MARK: Diagnostics and tests

    /// [total, userInitiated, utility, executing] decode operations.
    func diagnosticDecodeOperations() -> [Double] {
        guard VividImageDiagnostics.shared.enabled else { return [] }
        let operations = decoding.operations
        return [
            Double(operations.count),
            Double(operations.filter { $0.qualityOfService == .userInitiated }.count),
            Double(operations.filter { $0.qualityOfService == .utility }.count),
            Double(operations.filter(\.isExecuting).count),
        ]
    }

    #if DEBUG
    /// Read-only synchronisation for tests with a held synthetic response.
    func debugDataFlightWaiterCount(for request: VividImageRequest) async -> Int {
        await dataFlights.debugWaiterCount(for: request.storageURL, scope: request.cacheScope)
    }

    func debugImageFlightWaiterCount(for request: VividImageRequest) async -> Int {
        await flights.debugWaiterCount(for: request)
    }

    /// Runs after leaving a shared flight, before retrying with another signature.
    var debugBeforeSignedRetry: (@Sendable () async -> Void)?

    /// Runs between a signed link's answer and its write to disk, for tests
    /// of what happens in that window. Set before any artwork loads.
    var debugBeforeSignedStore: (@Sendable () async -> Void)?

    /// Stands in for `VividImageRetry.recoveryDelays`, so a test of artwork on
    /// screen needn't sit through them. Only for loads that start afterwards,
    /// and only on this pipeline: a test sets it on one of its own.
    @MainActor var debugRecoveryDelays: [Duration]?

    func debugSuspendDecoding(_ suspended: Bool) { decoding.isSuspended = suspended }
    var debugPendingDecodeCount: Int { decoding.operationCount }
    #endif

    // MARK: Decoding

    private static func decode(_ data: Data, request: VividImageRequest, invalidImage: () -> Void) throws -> UIImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            invalidImage()
            throw URLError(.cannotDecodeContentData)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize(of: source, for: request.thumbnail),
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            invalidImage()
            throw URLError(.cannotDecodeContentData)
        }
        if request.trimsTransparentEdges, let trimmed = trimTransparentEdges(image) {
            image = trimmed
        }
        guard let softening = request.softening, softening > 0 else {
            return UIImage(cgImage: image)
        }
        // A covered still must never fall back to the sharp decode; the view
        // shows its placeholder instead.
        guard let softened = soften(image, fraction: softening) else {
            throw URLError(.cannotDecodeContentData)
        }
        return UIImage(cgImage: softened)
    }

    /// The longest decoded edge: the source's own, or what the thumbnail box
    /// needs, never upscaled and never over 4096 pixels.
    private static func maxPixelSize(of source: CGImageSource, for thumbnail: VividImageRequest.ThumbnailOptions?) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 1
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 1
        let longest = max(width, height)
        guard let thumbnail else { return min(longest, maxDecodedEdge) }
        let widthScale = Double(thumbnail.width) / max(1, width)
        let heightScale = Double(thumbnail.height) / max(1, height)
        let scale = thumbnail.fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
        return min(maxDecodedEdge, max(1, ceil(longest * min(1, scale))))
    }

    /// The image cropped to its visible pixels, or nil when it has no
    /// transparent margin to remove (or nothing visible at all).
    private static func trimTransparentEdges(_ image: CGImage) -> CGImage? {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipFirst, image.alphaInfo != .noneSkipLast else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                // Swift requires a colour space here; Core Graphics ignores it
                // for an alpha-only bitmap and creates the context.
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // Faint anti-aliasing and stray specks don't count as the edge.
        let threshold: UInt8 = 12
        // The left edge is where the logo turns solid, so a soft shadow or
        // glow baked into the image doesn't push it off the left edge it
        // lines up with.
        let leadingThreshold: UInt8 = 128
        var minX = width, minY = height, maxX = -1, maxY = -1
        var solidMinX = width
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where alpha[row + x] > threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x < solidMinX, alpha[row + x] > leadingThreshold { solidMinX = x }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Only a margin: a logo whose left part is meant to be faint (a
        // faded word, a ghosted emblem) keeps it.
        let visibleWidth = maxX - minX + 1
        if solidMinX <= maxX, solidMinX - minX <= visibleWidth * 15 / 100 { minX = solidMinX }
        if minX == 0, minY == 0, maxX == width - 1, maxY == height - 1 { return nil }
        // The alpha buffer's rows run top to bottom, matching CGImage cropping.
        let rect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        return image.cropping(to: rect)
    }

    private static let softeningContext = CIContext(options: [.cacheIntermediates: false])

    /// One Gaussian blur over the decoded bitmap. Callers pair it with a small
    /// thumbnail, so it's a few thousand pixels, done once per image.
    private static func soften(_ image: CGImage, fraction: Float) -> CGImage? {
        let input = CIImage(cgImage: image)
        let sigma = Double(Float(image.width) * fraction)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        return softeningContext.createCGImage(blurred, from: input.extent)
    }
}

/// A signed link the server turned down, with the link that was asked for:
/// a request sharing the download under another signature can tell the
/// refusal wasn't for its own link. `data(for:)` turns it back into the
/// plain HTTP error before it leaves the pipeline.
private struct VividSignedLinkRejection: Error {
    let url: URL
    let error: VividImageHTTPError
}

// MARK: - Shared flights

/// The waiter bookkeeping behind both flight actors. Each actor owns one
/// table and only uses it from its own isolation.
///
/// A flight is one shared task with a set of waiters. When the last waiter
/// leaves, the flight is forgotten; its task is cancelled only if that waiter
/// left because it was cancelled.
private struct FlightTable<Key: Hashable, Value: Sendable, Context> {
    struct Flight {
        let id: UUID
        let task: Task<Value, Error>
        let context: Context
        var waiters: Set<UUID>
    }

    private var flights: [Key: Flight] = [:]

    /// Adds `waiter` to the running flight for `key`, if there is one.
    mutating func join(_ key: Key, waiter: UUID) -> Flight? {
        guard var flight = flights[key] else { return nil }
        flight.waiters.insert(waiter)
        flights[key] = flight
        return flight
    }

    mutating func start(_ key: Key, id: UUID, task: Task<Value, Error>, context: Context, waiter: UUID) -> Flight {
        let flight = Flight(id: id, task: task, context: context, waiters: [waiter])
        flights[key] = flight
        return flight
    }

    mutating func release(_ key: Key, id: UUID, waiter: UUID, cancelled: Bool) {
        guard var flight = flights[key], flight.id == id,
              flight.waiters.remove(waiter) != nil
        else { return }
        if flight.waiters.isEmpty {
            flights.removeValue(forKey: key)
            // An abandoned warmer mustn't hold a connection until it times out.
            // Other waiters keep the task alive while they need it.
            if cancelled { flight.task.cancel() }
        } else {
            flights[key] = flight
        }
    }

    mutating func cancelAll() {
        let outgoing = flights.values
        flights.removeAll()
        for flight in outgoing { flight.task.cancel() }
    }

    mutating func cancel(where matches: (Key) -> Bool) {
        for key in Array(flights.keys) where matches(key) {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    func waiterCount(for key: Key) -> Int {
        flights[key]?.waiters.count ?? 0
    }
}

/// Waits for a flight's task as one waiter, through the diagnostics helper
/// when it's on. Awaiting a task's value doesn't end early on cancellation,
/// so `onCancel` lets the owning actor drop the waiter straight away.
private func awaitFlight<Value: Sendable>(
    _ task: Task<Value, Error>,
    id: UUID,
    utility: Bool,
    onCancel: @escaping @Sendable () -> Void
) async throws -> Value {
    let diagnostics = VividImageDiagnostics.shared
    let value = try await withTaskCancellationHandler {
        guard diagnostics.enabled else { return try await task.value }
        return try await diagnostics.value(of: task, id: id, token: diagnostics.join(id, utility: utility))
    } onCancel: {
        onCancel()
    }
    try Task.checkCancellation()
    return value
}

/// Shares in-flight artwork bytes across sizes and platforms, keyed by the
/// artwork's storage link, so two signatures of one signed link share a
/// download. Transport retries stay inside the shared download; finished
/// bytes go to the URL cache.
actor VividImageDataFlights {
    private struct Key: Hashable {
        let url: URL
        let scope: String
    }

    /// What a flight hands every waiter. `onlyFor` is set when the server
    /// said the bytes answer the link that asked for them and no other, so
    /// a waiter that joined with another signature of the artwork doesn't
    /// take them as its own.
    struct Answer: Sendable {
        let data: Data
        var onlyFor: URL?
        var copy: String?
    }

    private var table = FlightTable<Key, Answer, VividTransferPriority>()

    func load(
        _ url: URL,
        scope: String = "",
        priority: VividImageRequest.Priority = .normal,
        operation: @escaping @Sendable (VividTransferPriority) async throws -> Data
    ) async throws -> Data {
        try await answer(url, scope: scope, priority: priority) { Answer(data: try await operation($0)) }.data
    }

    func answer(
        _ url: URL,
        scope: String = "",
        priority: VividImageRequest.Priority = .normal,
        imagePriority: VividImagePriority? = nil,
        operation: @escaping @Sendable (VividTransferPriority) async throws -> Answer
    ) async throws -> Answer {
        try Task.checkCancellation()
        let key = Key(url: url, scope: scope)
        let waiter = UUID()
        let flight: FlightTable<Key, Answer, VividTransferPriority>.Flight
        if let joined = table.join(key, waiter: waiter) {
            joined.context.raise(to: priority)
            flight = joined
        } else {
            let id = UUID()
            let diagnostics = VividImageDiagnostics.shared
            diagnostics.created(id, kind: "dataFlight", utility: false)
            let transfer = VividTransferPriority(priority)
            let task = Task {
                defer { diagnostics.completed(id, cancelled: Task.isCancelled) }
                let data = try await operation(transfer)
                try Task.checkCancellation()
                return data
            }
            flight = table.start(key, id: id, task: task, context: transfer, waiter: waiter)
        }
        imagePriority?.attach(flight.context)
        let id = flight.id
        defer { table.release(key, id: id, waiter: waiter, cancelled: false) }
        return try await awaitFlight(flight.task, id: id, utility: false) {
            Task { await self.release(key, id: id, waiter: waiter) }
        }
    }

    func cancelAll() {
        table.cancelAll()
    }

    /// `urls` are storage links: a signed link without its signature.
    func cancel(urls: Set<URL>, scope: String) {
        table.cancel { $0.scope == scope && urls.contains(VividSignedArtwork.storageURL(for: $0.url)) }
    }

    func cancel(scope: String) {
        table.cancel { $0.scope == scope }
    }

    #if DEBUG
    func debugWaiterCount(for url: URL, scope: String) -> Int {
        table.waiterCount(for: Key(url: url, scope: scope))
    }
    #endif

    private func release(_ key: Key, id: UUID, waiter: UUID) {
        table.release(key, id: id, waiter: waiter, cancelled: true)
    }
}

/// A visible request can join before the download starts, during a shared
/// transfer or after the decode queues. The lock serialises attachment with
/// promotion across the two flight actors and the decoding task.
final class VividImagePriority: @unchecked Sendable {
    private let lock = NSLock()
    private var priority: VividImageRequest.Priority
    private weak var transfer: VividTransferPriority?
    private weak var decode: Operation?

    init(_ priority: VividImageRequest.Priority) {
        self.priority = priority
    }

    func raise(to requested: VividImageRequest.Priority) {
        lock.lock()
        defer { lock.unlock() }
        guard VividTransferPriority.value(for: requested) > VividTransferPriority.value(for: priority) else { return }
        priority = requested
        transfer?.raise(to: requested)
        if let decode { configure(decode) }
    }

    func attach(_ transfer: VividTransferPriority) {
        lock.lock()
        defer { lock.unlock() }
        self.transfer = transfer
        transfer.raise(to: priority)
    }

    func attach(_ decode: Operation) {
        lock.lock()
        defer { lock.unlock() }
        self.decode = decode
        configure(decode)
    }

    private func configure(_ operation: Operation) {
        operation.queuePriority = priority == .low ? .low : priority == .high ? .high : .normal
        #if os(tvOS)
        operation.qualityOfService = priority == .low ? .utility : .userInitiated
        #endif
    }
}

/// Requests for the same size share the decode as well as the bytes. The
/// byte download is only cancelled once its last image waiter has gone.
actor VividImageFlights {
    private var table = FlightTable<VividImageRequest, VividImageContainer, VividImagePriority>()

    func load(
        _ request: VividImageRequest,
        operation: @escaping @Sendable (VividImagePriority) async throws -> VividImageContainer
    ) async throws -> VividImageContainer {
        try Task.checkCancellation()
        let waiter = UUID()
        let utility = request.priority == .low
        let flight: FlightTable<VividImageRequest, VividImageContainer, VividImagePriority>.Flight
        if let joined = table.join(request, waiter: waiter) {
            joined.context.raise(to: request.priority)
            flight = joined
        } else {
            let id = UUID()
            let diagnostics = VividImageDiagnostics.shared
            diagnostics.created(id, kind: "flight", utility: utility)
            let createdAt = diagnostics.timestamp
            let priority = VividImagePriority(request.priority)
            let task = Task(priority: utility ? .utility : .userInitiated) {
                diagnostics.duration("flightStartWait", since: createdAt)
                defer { diagnostics.completed(id, cancelled: Task.isCancelled) }
                let result = try await operation(priority)
                try Task.checkCancellation()
                return result
            }
            flight = table.start(request, id: id, task: task, context: priority, waiter: waiter)
        }
        let id = flight.id
        defer { table.release(request, id: id, waiter: waiter, cancelled: false) }
        return try await awaitFlight(flight.task, id: id, utility: utility) {
            Task { await self.release(request, id: id, waiter: waiter) }
        }
    }

    func cancelAll() {
        table.cancelAll()
    }

    /// `urls` are storage links: a signed link without its signature.
    func cancel(urls: Set<URL>, scope: String) {
        table.cancel { $0.cacheScope == scope && urls.contains($0.storageURL) }
    }

    func cancel(scope: String) {
        table.cancel { $0.cacheScope == scope }
    }

    #if DEBUG
    func debugWaiterCount(for request: VividImageRequest) -> Int {
        table.waiterCount(for: request)
    }
    #endif

    private func release(_ request: VividImageRequest, id: UUID, waiter: UUID) {
        table.release(request, id: id, waiter: waiter, cancelled: true)
    }
}

/// OperationQueue doesn't see Swift task cancellation. This flag lets a
/// queued decode resume its continuation without doing abandoned work.
private final class VividImageDecodeCancellation: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    func cancel() {
        cancelled.withLock { $0 = true }
    }

    func check() throws {
        if cancelled.withLock({ $0 }) { throw CancellationError() }
    }
}

// MARK: - Prefetching

/// Warms artwork into memory or onto disk, a few requests at a time, in the
/// order asked. Failures are ignored.
///
/// `@unchecked Sendable`: its priority, queue of requests and running tasks
/// are guarded by `lock`, which they share.
final class VividImagePrefetcher: @unchecked Sendable {
    enum Destination { case memoryCache, diskCache }

    private struct Running {
        let id: UUID
        let task: Task<Void, Never>
    }

    private let pipeline: VividImagePipeline
    private let destination: Destination
    private let limit: Int
    private let lock = NSLock()
    private var storedPriority: VividImageRequest.Priority = .normal
    private var pending: [VividImageRequest] = []
    private var active: [VividImageRequest: Running] = [:]

    /// The priority given to requests built from plain URLs.
    var priority: VividImageRequest.Priority {
        get { locked { storedPriority } }
        set { locked { storedPriority = newValue } }
    }

    init(pipeline: VividImagePipeline, destination: Destination, maxConcurrentRequestCount: Int = 2) {
        self.pipeline = pipeline
        self.destination = destination
        limit = max(1, maxConcurrentRequestCount)
    }

    deinit {
        for running in active.values { running.task.cancel() }
    }

    func startPrefetching(with urls: [URL]) {
        let priority = self.priority
        startPrefetching(with: urls.map { VividImageRequest(url: $0, priority: priority) })
    }

    func startPrefetching(with requests: [VividImageRequest]) {
        locked {
            for request in requests where active[request] == nil && !pending.contains(request) {
                pending.append(request)
            }
            launchPending()
        }
    }

    #if os(tvOS)
    /// Reorders the upcoming Home work without detaching shared downloads
    /// that are already running.
    func replacePendingPrefetching(with requests: [VividImageRequest]) {
        locked {
            var seen = Set<VividImageRequest>()
            pending = requests.filter { active[$0] == nil && seen.insert($0).inserted }
            launchPending()
        }
    }
    #endif

    func stopPrefetching(with urls: [URL]) {
        stopPrefetching(with: urls.map { VividImageRequest(url: $0) })
    }

    func stopPrefetching(with requests: [VividImageRequest]) {
        // A request started before the server moved to another of its
        // addresses still names the old one; it matches once moved too,
        // with every other field still compared.
        let targets = Set(requests)
        let matches = { (request: VividImageRequest) in
            targets.contains(request) || targets.contains(request.replacingURL(VividImageRequest.rebasedURL(request.url)))
        }
        locked {
            pending.removeAll(where: matches)
            for request in active.keys where matches(request) { active.removeValue(forKey: request)?.task.cancel() }
            launchPending()
        }
    }

    func stopPrefetching() {
        let running = locked {
            pending.removeAll()
            defer { active.removeAll() }
            return Array(active.values)
        }
        for item in running { item.task.cancel() }
    }

    #if DEBUG
    /// The requests waiting their turn and those started, for tests.
    var debugRequests: (waiting: [VividImageRequest], running: [VividImageRequest]) {
        locked { (pending, Array(active.keys)) }
    }
    #endif

    /// Call with the lock held.
    private func launchPending() {
        while active.count < limit, !pending.isEmpty {
            let request = pending.removeFirst()
            let id = UUID()
            let task = Task { [weak self, pipeline, destination] in
                switch destination {
                case .diskCache: _ = try? await pipeline.data(for: request)
                case .memoryCache: _ = try? await pipeline.image(for: request)
                }
                self?.finished(request, id: id)
            }
            active[request] = Running(id: id, task: task)
        }
    }

    private func finished(_ request: VividImageRequest, id: UUID) {
        locked {
            if active[request]?.id == id { active.removeValue(forKey: request) }
            launchPending()
        }
    }

    private func locked<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - Recovery for on-screen artwork

extension VividImagePipeline {
    /// The waits `recoveredImage` uses.
    @MainActor
    var recoveryDelays: [Duration] {
        #if DEBUG
        if let debugRecoveryDelays { return debugRecoveryDelays }
        #endif
        return VividImageRetry.recoveryDelays
    }

    /// `image(for:)` with retries, for artwork on screen. `onFirstFailure`
    /// runs once, as soon as a first try fails, so a view with something else
    /// to show can settle on that before a later try brings the image.
    ///
    /// `makeRequest` runs again for each try, so a retry goes to the server's
    /// address in use by then. An image is only returned while the request it
    /// came from is still the one to make: after a move to another address it
    /// is asked for there, and after a change of account not at all.
    /// `trustsFirstTry` leaves that check out until something has failed.
    @MainActor
    func recoveredImage(
        for makeRequest: @MainActor () -> VividImageRequest,
        trustsFirstTry: Bool = false,
        onFirstFailure: @MainActor () -> Void = {}
    ) async throws -> UIImage {
        let scope = makeRequest().cacheScope
        var hasFailed = false
        return try await VividImageRetry.recover(delays: recoveryDelays) {
            while true {
                do {
                    let request = makeRequest()
                    guard request.cacheScope == scope else { throw CancellationError() }
                    let image = try await self.image(for: request)
                    if trustsFirstTry, !hasFailed { return image }
                    let current = makeRequest()
                    guard current.cacheScope == scope else { throw CancellationError() }
                    if current == request { return image }
                } catch {
                    if !hasFailed, !Task.isCancelled {
                        hasFailed = true
                        onFirstFailure()
                    }
                    throw error
                }
            }
        }
    }
}

extension View {
    /// Runs `action` when artwork that failed for a passing reason is worth
    /// asking for again: the app came back to the front, or the connection
    /// returned. Both can follow one outage, so `action` must clear the
    /// failure it acts on.
    func onArtworkRetrySignal(_ action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in action() }
            .onReceive(NotificationCenter.default.publisher(for: .vividConnectionReturned)) { _ in action() }
    }
}

// MARK: - Lazy image view

struct VividImageState {
    let image: Image?
    let error: Error?
    /// The pixel size of the bitmap behind `image`.
    var pixelSize: CGSize? = nil
    /// The bitmap behind `image`, for a view that measures it. The memory
    /// cache may have dropped it while it's still on screen.
    var bitmap: UIImage? = nil
}

/// Shows artwork from the pipeline. A bitmap already in memory shows at once;
/// otherwise it loads while `isLoadingEnabled`, retrying short outages.
struct VividLazyImage<Content: View>: View {
    let request: VividImageRequest?
    let transaction: Transaction
    var isLoadingEnabled = true
    /// Keep the bitmap across size changes too while the new request loads,
    /// or if it fails. A renewed signature alone always keeps it.
    var keepsImageAcrossSizes = false
    /// The request to make for `request` at the time of each try. The view
    /// doesn't observe the server's address, so a move redraws nothing.
    var currentRequest: @MainActor (VividImageRequest) -> VividImageRequest = { $0.atAddressInUse }
    @ViewBuilder let content: (VividImageState) -> Content

    private struct LoadedImage {
        let request: VividImageRequest
        let image: UIImage
    }

    private struct LoadKey: Hashable {
        let request: VividImageRequest?
        let canPresentOrLoad: Bool
        let retryGeneration: Int
    }

    @SwiftUI.State private var loaded: LoadedImage?
    @SwiftUI.State private var failure: Error?
    @SwiftUI.State private var retryGeneration = 0

    var body: some View {
        let diagnostics = VividImageDiagnostics.shared
        let _ = diagnostics.count("leaf.VividLazyImage.body")
        let retained = loaded?.request == request ? loaded?.image : nil
        let available = retained ?? request.flatMap { VividImagePipeline.shared.cache[$0]?.image }
        // A shown bitmap keeps the task identity stable when the gate changes.
        // A missing image still restarts when permission to load changes.
        let key = LoadKey(
            request: request,
            canPresentOrLoad: isLoadingEnabled || available != nil,
            retryGeneration: retryGeneration
        )
        // Never counted as available: the new request still has to load.
        let shown = available ?? request.flatMap(standIn(for:))
        content(VividImageState(
            image: shown.map(Image.init(uiImage:)),
            error: failure,
            pixelSize: shown.map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) },
            bitmap: shown
        ))
            .task(id: key) {
                diagnostics.count(request == nil ? "lazy.nilTask" : "lazy.taskStarted")
                failure = nil
                guard let request else {
                    loaded = nil
                    return
                }
                if let available {
                    if loaded?.request != request {
                        loaded = LoadedImage(request: request, image: available)
                    }
                    return
                }
                if standIn(for: request) == nil { loaded = nil }
                // Checked here rather than inferred from an earlier cache hit,
                // so a disabled row can never start a cache-miss load.
                guard isLoadingEnabled else {
                    diagnostics.count("lazy.gatedTask")
                    return
                }
                do {
                    let image = try await withTaskCancellationHandler {
                        // Kept under the view's own request, whichever
                        // address it came from.
                        try await VividImagePipeline.shared.recoveredImage(
                            for: { currentRequest(request) }, trustsFirstTry: retryGeneration == 0
                        )
                    } onCancel: {
                        diagnostics.count("lazy.taskCancelled")
                    }
                    try Task.checkCancellation()
                    withTransaction(transaction) { loaded = LoadedImage(request: request, image: image) }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Kept only while its renewed link loads: a picture from
                    // an address left meanwhile isn't shown after a failure.
                    if !keepsImageAcrossSizes, currentRequest(request) != request { loaded = nil }
                    failure = error
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                if !isLoadingEnabled { loaded = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // A shown error has used up its retries. Try again when the app
                // comes back, as the connection may have changed.
                if failure != nil, isLoadingEnabled { retry() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .vividConnectionReturned)) { _ in
                // The same while the app stays open, for an error an outage
                // can cause. A load still going has retries of its own.
                if let failure, isLoadingEnabled, VividImageRetry.isRecoverable(failure) { retry() }
            }
            .onDisappear {
                diagnostics.count("lazy.disappear")
                // Out of sight there is nothing to retry: the load starts
                // again by itself when the view is back.
                if failure != nil { failure = nil }
            }
    }

    /// Clears the error now, not when the new load starts, so a foreground
    /// and a reconnect that arrive together start only one.
    private func retry() {
        failure = nil
        retryGeneration &+= 1
    }

    /// The bitmap held for the same artwork. The new one takes its place, so
    /// a view never holds more than one.
    private func standIn(for request: VividImageRequest) -> UIImage? {
        guard let loaded, loaded.request != request,
              keepsImageAcrossSizes ? loaded.request.isSameArtwork(as: request) : request.isRenewal(of: loaded.request)
        else { return nil }
        return loaded.image
    }
}
