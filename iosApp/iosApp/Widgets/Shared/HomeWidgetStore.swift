#if os(iOS)
import Foundation

/// The widget snapshot's files in the App Group container:
/// `Library/Application Support/HomeWidgets/snapshot.json` and an `artwork`
/// folder of downscaled JPEGs. The app writes and clears them; the extension
/// only reads.
///
/// Files are protected until the first unlock after a restart, because
/// widgets draw on the Lock Screen, and are left out of backups.
struct HomeWidgetStore: Sendable {
    /// Nil when the App Group can't be opened, as in a Personal Team build:
    /// nothing is written and the widgets keep their placeholder.
    let folder: URL?

    init(folder: URL?) {
        self.folder = folder
    }

    /// The store in the shared App Group container.
    static var shared: HomeWidgetStore {
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedStorage.appGroupIdentifier
        )
        return HomeWidgetStore(folder: container?
            .appendingPathComponent("Library/Application Support/HomeWidgets", isDirectory: true))
    }

    private var snapshotURL: URL? { folder?.appendingPathComponent("snapshot.json") }
    var artworkFolder: URL? { folder?.appendingPathComponent("artwork", isDirectory: true) }

    // MARK: Reading

    /// The saved snapshot, or nil when there's none or it can't be read.
    func load() -> HomeWidgetSnapshot? {
        guard let snapshotURL, let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? Self.decoder.decode(HomeWidgetSnapshot.self, from: data),
              snapshot.version == HomeWidgetSnapshot.currentVersion
        else { return nil }
        return snapshot
    }

    /// The file for an artwork name from the snapshot. Nil for a name that
    /// isn't a plain file name, so a damaged snapshot can't point outside
    /// the folder.
    func artworkURL(named name: String?) -> URL? {
        guard let name, Self.isPlainFileName(name), let artworkFolder else { return nil }
        let url = artworkFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Writing (the app only)

    /// Saves the snapshot and removes artwork it no longer names.
    @discardableResult
    func save(_ snapshot: HomeWidgetSnapshot) -> Bool {
        guard let snapshotURL, let data = try? Self.encoder.encode(snapshot) else { return false }
        do {
            try prepareFolder()
            try data.write(to: snapshotURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return false
        }
        removeArtwork(except: snapshot.artworkFiles)
        return true
    }

    /// Saves one artwork file under `name`.
    @discardableResult
    func saveArtwork(_ data: Data, named name: String) -> Bool {
        guard Self.isPlainFileName(name), let artworkFolder else { return false }
        do {
            try prepareFolder()
            try FileManager.default.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
            try data.write(to: artworkFolder.appendingPathComponent(name),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    func hasArtwork(named name: String) -> Bool {
        artworkURL(named: name) != nil
    }

    /// Removes the snapshot and every artwork file. True when nothing is left.
    @discardableResult
    func clear() -> Bool {
        guard let folder else { return true }
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return true }
        do {
            try manager.removeItem(at: folder)
            return true
        } catch {
            // Leave no readable rows behind even if the folder stays, but
            // report that artwork may remain so the caller tries again.
            if let snapshotURL { try? manager.removeItem(at: snapshotURL) }
            return false
        }
    }

    /// Removes every file the saved snapshot doesn't name, and everything
    /// when there's no readable snapshot. It keeps no state of its own, so a
    /// clear that failed, even before a restart, is finished the next time
    /// this runs. True when nothing stray is left.
    @discardableResult
    func removeStrayFiles() -> Bool {
        guard let snapshot = load() else { return clear() }
        return removeArtwork(except: snapshot.artworkFiles)
    }

    /// Whether a snapshot file is present, whatever it holds.
    var hasSnapshot: Bool {
        guard let snapshotURL else { return false }
        return FileManager.default.fileExists(atPath: snapshotURL.path)
    }

    @discardableResult
    private func removeArtwork(except kept: Set<String>) -> Bool {
        guard let artworkFolder, FileManager.default.fileExists(atPath: artworkFolder.path) else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: artworkFolder.path) else { return false }
        var removedAll = true
        for name in names where !kept.contains(name) {
            do {
                try FileManager.default.removeItem(at: artworkFolder.appendingPathComponent(name))
            } catch {
                removedAll = false
            }
        }
        return removedAll
    }

    private func prepareFolder() throws {
        guard var folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
#endif
