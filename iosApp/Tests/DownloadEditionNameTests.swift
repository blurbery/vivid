import XCTest
@testable import Vivid

/// The cut a downloaded film names in Downloads, when it has more than one.
@MainActor
final class DownloadEditionNameTests: XCTestCase {
    // MARK: Fixtures

    /// Silo's shape: the page names the cuts, the download's manifest doesn't.
    private func versions(_ json: String = """
        [{"fileId":42,"editionRaw":"Theatrical","editionKey":"theatrical"},
         {"fileId":50,"editionRaw":"Extended","editionKey":"extended"}]
        """) throws -> [FileVersion] {
        try JSONDecoder().decode([FileVersion].self, from: Data(json.utf8))
    }

    private func record(file: Int = 50, revision: Int? = 1, subtitle: String? = "2003") -> DownloadRecord {
        DownloadRecord(
            id: "edition-name-tests", contentId: "film", episodeId: nil, mediaFileId: file, format: "original",
            revision: revision, serverStatus: "ready", localStatus: .queued, fileSize: 100, bytesDownloaded: 0,
            title: "Film", subtitle: subtitle, type: "movie", registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func named(file: Int = 50, revision: Int? = 1) throws -> DownloadRecord {
        var record = record(file: file, revision: revision)
        record.nameEdition(from: try versions())
        return record
    }

    private func row(file: Int, revision: Int?) throws -> ServerDownloadRow {
        let revision = revision.map { #","revision":\#($0)"# } ?? ""
        return try JSONDecoder().decode(ServerDownloadRow.self, from: Data("""
            {"id":"edition-name-tests","contentId":"film","mediaFileId":\(file),"status":"ready","quality":"original"\(revision)}
            """.utf8))
    }

    private func manifest(file: Int, revision: Int?) throws -> OfflineManifest {
        let revision = revision.map { #","revision":\#($0)"# } ?? ""
        return try JSONDecoder().decode(OfflineManifest.self, from: Data("""
            {"downloadId":"edition-name-tests","contentId":"film","type":"movie","quality":"original","title":"Film",
             "mediaFileId":\(file)\(revision)}
            """.utf8))
    }

    // MARK: Naming

    func testAFilmWithSeveralCutsNamesTheOneTheServerChose() throws {
        XCTAssertEqual(try named(file: 50).filmDetail, "2003 · Extended")
        XCTAssertEqual(try named(file: 42).filmDetail, "2003 · Theatrical")
        XCTAssertNil(try named(file: 99).editionName, "a file the page didn't list could be either")

        var undated = record(subtitle: nil)
        undated.nameEdition(from: try versions())
        XCTAssertEqual(undated.filmDetail, "Extended")
    }

    /// The player needs an episode's cut. Its rows read as before.
    func testAnEpisodeKeepsItsCutWithoutNamingIt() throws {
        var episode = record(file: 50, subtitle: "S1 · E1")
        episode.type = "episode"
        episode.nameEdition(from: try versions())
        XCTAssertEqual(episode.edition, "extended")
        XCTAssertNil(episode.editionName)
        XCTAssertEqual(episode.filmDetail, "S1 · E1")
    }

    func testAFilmWithOneCutReadsAsBefore() throws {
        for json in [
            #"[{"fileId":50}]"#,
            #"[{"fileId":50,"editionRaw":"Extended","editionKey":"extended"}]"#,
            #"[{"fileId":42,"editionRaw":"Extended","editionKey":"extended"},{"fileId":50,"editionRaw":"Extended","editionKey":"extended"}]"#,
        ] {
            var record = record()
            record.nameEdition(from: try versions(json))
            XCTAssertNil(record.editionName)
            XCTAssertEqual(record.filmDetail, "2003")
        }
        XCTAssertNil(record(subtitle: nil).filmDetail)
    }

    func testAskingAgainNamesTheNewFile() throws {
        var record = try named(file: 50)
        DownloadManager.shared.merge(try row(file: 42, revision: 2), into: &record)
        record.nameEdition(from: try versions())
        XCTAssertEqual(record.editionName, "Theatrical")
        // A page that lists no files says nothing new.
        record.nameEdition(from: [])
        XCTAssertEqual(record.editionName, "Theatrical")
    }

    // MARK: Saved records

    func testTheNameIsSavedAndAnOlderFileStillLoads() throws {
        var state = DownloadStoreFile.empty
        state.records = ["edition-name-tests": try named()]
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(DownloadStoreFile.self, from: data).records, state.records)

        // As saved before the name was kept.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var records = try XCTUnwrap(object["records"] as? [String: Any])
        var saved = try XCTUnwrap(records["edition-name-tests"] as? [String: Any])
        XCTAssertNotNil(saved.removeValue(forKey: "editionName"))
        records["edition-name-tests"] = saved
        object["records"] = records
        let older = try JSONDecoder().decode(DownloadStoreFile.self, from: JSONSerialization.data(withJSONObject: object))
        let loaded = try XCTUnwrap(older.records["edition-name-tests"])
        XCTAssertNil(loaded.editionName)
        XCTAssertEqual(loaded.filmDetail, "2003")
    }

    // MARK: Replaced files

    func testTheServersRowKeepsTheNameOnlyForTheSameFile() throws {
        func name(file: Int, revision: Int?, from old: Int?) throws -> String? {
            var record = try named(revision: old)
            DownloadManager.shared.merge(try row(file: file, revision: revision), into: &record)
            return record.editionName
        }
        XCTAssertEqual(try name(file: 50, revision: 1, from: 1), "Extended", "the same row again")
        XCTAssertEqual(try name(file: 50, revision: nil, from: nil), "Extended")
        XCTAssertNil(try name(file: 42, revision: 2, from: 1))
        XCTAssertNil(try name(file: 50, revision: 2, from: 1))
        XCTAssertNil(try name(file: 42, revision: 1, from: 1), "another file without a newer revision")
        XCTAssertNil(try name(file: 42, revision: nil, from: nil))
    }

    /// A retry can hear of the new file from the manifest first.
    func testTheManifestKeepsTheNameOnlyForTheSameFile() throws {
        func name(file: Int, revision: Int?, from old: Int?) throws -> String? {
            var record = try named(revision: old)
            XCTAssertEqual(record.edition, "extended")
            DownloadManager.copyDisplayFields(from: try manifest(file: file, revision: revision), into: &record)
            // The cut itself goes with its name. Silo's manifest names neither.
            XCTAssertEqual(record.edition, record.editionName == nil ? nil : "extended")
            return record.editionName
        }
        XCTAssertEqual(try name(file: 50, revision: 1, from: 1), "Extended")
        XCTAssertEqual(try name(file: 50, revision: nil, from: nil), "Extended")
        XCTAssertNil(try name(file: 42, revision: 2, from: 1))
        XCTAssertNil(try name(file: 50, revision: 2, from: 1))
        XCTAssertNil(try name(file: 42, revision: nil, from: nil))
    }
}
