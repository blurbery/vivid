import Foundation

/// Where downloads live: `<Application Support>/VividDownloads`.
enum DownloadFilePaths {
    /// Where the downloads root is, whether or not it's there yet.
    static var rootLocation: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VividDownloads", isDirectory: true)
    }

    /// The downloads root, made when missing and kept out of backups. Every
    /// download file lives under it.
    static func rootDirectory() -> URL {
        let root = rootLocation
        DownloadEngine.Disk.makeFolder(root, excludedFromBackup: true)
        return root
    }
}

extension DownloadEngine {
    /// Folder layout: `<root>/<server>/<profile>/<download id>/`, plus
    /// `<root>/staging/` for finished transfers waiting to be moved.
    enum Disk {
        static let storeFileName = "store.json"
        static let manifestFileName = "manifest.json"
        static let posterFileName = "poster.jpg"
        static let backdropFileName = "backdrop.jpg"
        static let logoFileName = "logo.png"
        static let resumeFileName = "resume.bin"

        /// Makes a folder when it's missing. A folder that can't be made is
        /// logged; the write that follows then fails on its own.
        static func makeFolder(_ url: URL, excludedFromBackup: Bool = false) {
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                log.error("Couldn't create a downloads folder: \(error.localizedDescription, privacy: .private)")
            }
            guard excludedFromBackup else { return }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var marked = url
            try? marked.setResourceValues(values)
        }

        static func stagingDirectory() -> URL {
            let staging = DownloadFilePaths.rootDirectory().appendingPathComponent("staging", isDirectory: true)
            makeFolder(staging, excludedFromBackup: true)
            return staging
        }

        static func stagedFile(taskIdentifier: Int) -> URL {
            stagingDirectory().appendingPathComponent("task-\(taskIdentifier).bin", isDirectory: false)
        }

        /// Deletes videos an earlier launch staged and never placed, such as
        /// one whose profile's file couldn't be read before Vivid closed.
        /// Only that launch knew whose they were, and they download again.
        /// Called before the session can stage a new one.
        static func clearStaging(_ folder: URL = stagingDirectory()) {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("task-") && file.pathExtension == "bin" { remove(file) }
        }

        static func scopeDirectory(_ scope: DownloadScope) -> URL {
            let folder = scopeLocation(scope, in: DownloadFilePaths.rootDirectory())
            makeFolder(folder)
            return folder
        }

        private static func scopeLocation(_ scope: DownloadScope, in root: URL) -> URL {
            root.appendingPathComponent(folderName(scope.serverId), isDirectory: true)
                .appendingPathComponent(folderName(scope.profileId), isDirectory: true)
        }

        static func storeFile(_ scope: DownloadScope) -> URL {
            scopeDirectory(scope).appendingPathComponent(storeFileName, isDirectory: false)
        }

        static func downloadDirectory(_ scope: DownloadScope, downloadId: String) -> URL {
            let folder = scopeDirectory(scope).appendingPathComponent(folderName(downloadId), isDirectory: true)
            makeFolder(folder)
            return folder
        }

        /// A file to write, with its folder made.
        static func file(_ name: String, scope: DownloadScope, downloadId: String) -> URL {
            downloadDirectory(scope, downloadId: downloadId).appendingPathComponent(name, isDirectory: false)
        }

        /// The same file only to read or show. Makes and marks no folder, so
        /// it can be asked for on every draw.
        static func savedFile(_ name: String, scope: DownloadScope, downloadId: String) -> URL {
            scopeLocation(scope, in: DownloadFilePaths.rootLocation)
                .appendingPathComponent(folderName(downloadId), isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
        }

        /// An id as a folder name, one Unicode scalar at a time: letters and
        /// numbers of any script and `-`, `_`, `.` stay, anything else becomes
        /// `_`. Existing folders depend on this, so it never changes.
        static func folderName(_ raw: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in raw.unicodeScalars {
                let character = Character(scalar)
                let kept = character.isLetter || character.isNumber || scalar == "-" || scalar == "_" || scalar == "."
                scalars.append(kept ? scalar : "_")
            }
            let name = String(scalars)
            return name.isEmpty || name.allSatisfy({ $0 == "." }) ? "_" : name
        }

        /// `media.<ext>` from the container's name.
        static func mediaFileName(container: String?) -> String {
            let ext: String
            switch container?.lowercased() {
            case "mkv", "matroska": ext = "mkv"
            case let known? where ["mov", "m4v", "webm", "avi", "ts", "m2ts"].contains(known): ext = known
            default: ext = "mp4"
            }
            return "media.\(ext)"
        }

        static func fileSize(at url: URL) -> Int64 {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            return size ?? 0
        }

        /// Every regular file under a folder, recursively.
        static func bytesUnder(_ folder: URL) -> Int64 {
            guard let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
            ) else { return 0 }
            var total: Int64 = 0
            for case let url as URL in walker {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
            return total
        }

        /// The videos, by download id, that are certainly gone from a scope's
        /// folder: the system says there is no such file, and the scope's
        /// store, saved beside the downloads, can be read right now. Before
        /// the device is unlocked, while storage isn't ready or in a folder
        /// that can't be opened, one of the two fails and nothing counts.
        static func missingMedia(_ videos: [String: String], in scopeFolder: URL) -> [String: String] {
            let gone = videos.filter { id, name in
                let video = scopeFolder.appendingPathComponent(folderName(id), isDirectory: true)
                    .appendingPathComponent(name, isDirectory: false)
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: video.path)
                    return false
                } catch CocoaError.fileReadNoSuchFile {
                    return true
                } catch {
                    return false
                }
            }
            guard !gone.isEmpty,
                  let store = try? FileHandle(forReadingFrom: scopeFolder.appendingPathComponent(storeFileName)),
                  let firstByte = try? store.read(upToCount: 1), !firstByte.isEmpty else { return [:] }
            return gone
        }

        /// Replaces whatever is at `destination` with the file at `source`.
        static func move(_ source: URL, to destination: URL) throws {
            let files = FileManager.default
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.moveItem(at: source, to: destination)
        }

        static func remove(_ url: URL) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Reads and writes scope files and manifests off the main actor.
    actor Store {
        static let shared = Store()

        private let decoder = JSONDecoder()
        private let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return encoder
        }()

        private let writeData: @Sendable (Data, URL) throws -> Void
        private let readData: @Sendable (URL) throws -> Data

        init(writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
             readData: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
            self.writeData = writeData
            self.readData = readData
        }

        private func read(_ scope: DownloadScope) throws -> DownloadStoreFile {
            do {
                let data = try readData(Disk.storeFile(scope))
                var state = try decoder.decode(DownloadStoreFile.self, from: data)
                state.version = 1
                return state
            } catch CocoaError.fileReadNoSuchFile {
                return .empty
            }
        }

        /// The stop must survive a restart even when store.json cannot be
        /// updated. Keep only a scoped flag outside the download file.
        private func stopKey(_ scope: DownloadScope) -> String {
            "vivid.downloads.pendingStop.\(scope.serverId.utf8.count).\(scope.serverId).\(scope.profileId)"
        }

        /// The scope's saved state, empty when it has no file yet. Nil when
        /// its file can't be read, or still awaits a pause: nothing may then
        /// be saved for the scope, as that would replace a file whose
        /// records and unsent progress were never seen.
        func loadForActivation(_ scope: DownloadScope) -> DownloadStoreFile? {
            guard !scope.serverId.isEmpty, !scope.profileId.isEmpty else { return .empty }
            let pending = UserDefaults.standard.bool(forKey: stopKey(scope))
            do {
                guard pending else { return try read(scope) }
                var tasks = Set<Int>()
                return try finishStop(scope, tasks: &tasks)
            } catch {
                log.error("Couldn't load the downloads store: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        /// Stop only this scope's queue, even if another profile is loaded.
        /// Return legacy task IDs even when the write fails.
        func stopForSignOut(_ scope: DownloadScope) -> Set<Int> {
            guard !scope.serverId.isEmpty, !scope.profileId.isEmpty else { return [] }
            var tasks = Set<Int>()
            do {
                _ = try finishStop(scope, tasks: &tasks)
            } catch {
                UserDefaults.standard.set(true, forKey: stopKey(scope))
                log.error("Couldn't pause downloads: \(error.localizedDescription, privacy: .public)")
            }
            return tasks
        }

        private func finishStop(_ scope: DownloadScope, tasks: inout Set<Int>) throws -> DownloadStoreFile {
            var state = try read(scope)
            if state.waitingDownloads?.isEmpty == false || state.records.values.contains(where: { $0.localStatus.isActive }) {
                tasks = state.stopForSignOut()
                try writeData(encoder.encode(state), Disk.storeFile(scope))
            }
            UserDefaults.standard.removeObject(forKey: stopKey(scope))
            return state
        }

        /// Writes the scope's state, logging a failure. True when written.
        @discardableResult
        func save(_ state: DownloadStoreFile, to scope: DownloadScope) -> Bool {
            do {
                try write(state, to: scope)
                return true
            } catch {
                log.error("Couldn't save the downloads store: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }

        /// The same write, throwing its failure.
        func write(_ state: DownloadStoreFile, to scope: DownloadScope) throws {
            guard !scope.serverId.isEmpty, !scope.profileId.isEmpty else { throw HTTPError.requestIdentityChanged }
            guard !UserDefaults.standard.bool(forKey: stopKey(scope)) else { throw HTTPError.requestIdentityChanged }
            try writeData(encoder.encode(state), Disk.storeFile(scope))
        }

        func writeManifest(_ manifest: OfflineManifest, to url: URL) {
            guard let data = try? encoder.encode(manifest) else { return }
            try? data.write(to: url, options: .atomic)
        }

        func readManifest(at url: URL) -> OfflineManifest? {
            guard let data = try? readData(url) else { return nil }
            return try? decoder.decode(OfflineManifest.self, from: data)
        }
    }
}
