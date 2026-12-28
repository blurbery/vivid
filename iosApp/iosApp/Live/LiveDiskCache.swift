import Foundation

/// Live's saved line-ups, so the guide shows at once and without the server.
/// No timetable is ever saved: what's on comes from the clock. They sit
/// compressed in Caches, which the system can clear, and are read again from
/// the server when it has.
struct LiveDiskCache: Sendable {
    /// Nil keeps nothing.
    let folder: URL?

    static let shared = LiveDiskCache(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Live", isDirectory: true))

    /// Reads, writes and removals run in order, so a save still under way
    /// can't put back what removing an account just deleted.
    private static let queue = DispatchQueue(label: "vivid.live.cache", qos: .userInitiated)

    private func folder(_ scope: LiveScope) -> URL? {
        folder?.appendingPathComponent(Self.token("\(scope.server)|\(scope.profile)"), isDirectory: true)
    }

    private func file(_ channelID: String, _ scope: LiveScope) -> URL? {
        folder(scope)?.appendingPathComponent("lineup-v1-\(Self.token(channelID))")
    }

    private func blockedFile(_ scope: LiveScope) -> URL? { folder(scope)?.appendingPathComponent("blocked-v1") }

    private static func token(_ text: String) -> String { String(LiveHash.of(text), radix: 16) }

    func readLineup(_ channelID: String, _ scope: LiveScope) async -> LiveLineup? {
        await Self.read(LiveLineup.self, file(channelID, scope))
    }

    func writeLineup(_ lineup: LiveLineup, _ channelID: String, _ scope: LiveScope) { Self.write(lineup, file(channelID, scope)) }

    func readBlocked(_ scope: LiveScope) async -> [String: Date] {
        await Self.read([String: Date].self, blockedFile(scope)) ?? [:]
    }

    func writeBlocked(_ blocked: [String: Date], _ scope: LiveScope) { Self.write(blocked, blockedFile(scope)) }

    /// A watched mark made in Vivid, kept until Home's studio index, which is
    /// read once a day, must have it too.
    struct SavedMark: Codable, Sendable {
        let watched: Bool
        let at: Date
    }

    private static let markLifetime: TimeInterval = 3 * 24 * 3600

    private func marksFile(_ scope: LiveScope) -> URL? { folder(scope)?.appendingPathComponent("marks-v1") }

    func readMarks(_ scope: LiveScope) async -> [String: SavedMark] {
        await Self.read([String: SavedMark].self, marksFile(scope)) ?? [:]
    }

    func noteMark(_ contentID: String, watched: Bool, _ scope: LiveScope, now: Date = Date()) {
        guard let url = marksFile(scope) else { return }
        Self.queue.async(qos: .utility) {
            var marks = (try? Data(contentsOf: url)).flatMap { try? Self.unpack([String: SavedMark].self, $0) } ?? [:]
            marks = marks.filter { now.timeIntervalSince($0.value.at) < Self.markLifetime }
            marks[contentID] = SavedMark(watched: watched, at: now)
            Self.save(marks, url)
        }
    }

    func remove(_ channelID: String, _ scope: LiveScope) {
        guard let file = file(channelID, scope) else { return }
        Self.queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Clears every line-up but these channels'.
    func removeAll(_ scope: LiveScope, except channelIDs: [String]) {
        guard let folder = folder(scope) else { return }
        let kept = Set(channelIDs.compactMap { file($0, scope)?.lastPathComponent })
        Self.queue.async(qos: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("lineup-") && !kept.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll(_ scope: LiveScope) {
        guard let folder = folder(scope) else { return }
        Self.queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    static func removeAll(server: String, profile: String) {
        shared.removeAll(LiveScope(server: server, profile: profile))
    }

    private static func read<Value: Decodable & Sendable>(_ type: Value.Type, _ url: URL?) async -> Value? {
        guard let url else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                let value = (try? Data(contentsOf: url)).flatMap { try? unpack(type, $0) }
                continuation.resume(returning: value)
            }
        }
    }

    static func pack<Value: Encodable>(_ value: Value) throws -> Data {
        try (JSONEncoder().encode(value) as NSData).compressed(using: .lzfse) as Data
    }

    static func unpack<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: (data as NSData).decompressed(using: .lzfse) as Data)
    }

    private static func write<Value: Encodable & Sendable>(_ value: Value, _ url: URL?) {
        guard let url else { return }
        queue.async(qos: .utility) { save(value, url) }
    }

    private static func save<Value: Encodable>(_ value: Value, _ url: URL) {
        guard let data = try? pack(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
