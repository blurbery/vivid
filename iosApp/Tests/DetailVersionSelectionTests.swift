import XCTest
import Foundation
@testable import Vivid

final class DetailVersionSelectionTests: XCTestCase {

    func testSourceColorRangeIsNotAppliedToTranscodedOutput() {
        XCTAssertTrue(PlaybackDeliveryStrategy.direct.preservesSourceVideoMetadata)
        XCTAssertTrue(PlaybackDeliveryStrategy.remux.preservesSourceVideoMetadata)
        XCTAssertFalse(PlaybackDeliveryStrategy.transcode.preservesSourceVideoMetadata)
    }

    private func decodedVersions(_ json: String) -> [FileVersion] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode([FileVersion].self, from: Data(json.utf8))
    }

    /// A 1440x1080 size ranks as 1080p, inside a 1080p cap; a 1440p label
    /// ranks above it.
    func testSizesRankByHeightAndLabelsKeepTheirTier() {
        XCTAssertEqual(DetailVersionSelection.resolutionTier("1440x1080"), DetailVersionSelection.resolutionTier("1080p"))
        XCTAssertGreaterThan(DetailVersionSelection.resolutionTier("1440p"), DetailVersionSelection.resolutionTier("1080p"))
        XCTAssertEqual(DetailVersionSelection.resolutionTier("3840x2160"), DetailVersionSelection.resolutionTier("4K"))
        let versions = try! JSONDecoder().decode([FileVersion].self, from: Data(#"[{"fileId":1,"resolution":"1440x1080"},{"fileId":2,"resolution":"720p"}]"#.utf8))
        XCTAssertEqual(DetailVersionSelection.displayVersion(versions: versions, selectedFileId: nil, lastFileId: nil,
                                                            preferredQualityId: "1080p")?.fileId, 1)
    }

    /// The 4K setting keeps an 8K file out, as the player does. Auto and
    /// Original still take the highest.
    func testTheFourKSettingPrefersA4KFileOverAn8KOne() throws {
        let versions = decodedVersions(#"[{"file_id":1,"resolution":"4320p"},{"file_id":2,"resolution":"2160p"},{"file_id":3,"resolution":"1080p"}]"#)
        func shown(_ quality: String?) -> Int? {
            DetailVersionSelection.displayVersion(
                versions: versions, selectedFileId: nil, lastFileId: nil, preferredQualityId: quality
            )?.fileId
        }
        for quality in ["2160p", "vivid-2160p", "4k", "UHD"] { XCTAssertEqual(shown(quality), 2, quality) }
        for quality in [nil, "auto", "original"] { XCTAssertEqual(shown(quality), 1, quality ?? "none") }
        XCTAssertEqual(shown("1080p"), 3)
    }

    func testFileVersionDecodesServerEditionFields() {
        let versions = decodedVersions("""
        [
          {
            "file_id": 10,
            "edition_raw": "Final Cut",
            "edition_key": "final_cut",
            "edition": "Legacy Cut",
            "resolution": "4K"
          }
        ]
        """)

        let version = versions[0]

        XCTAssertTrue(version.editionRaw == "Final Cut")
        XCTAssertTrue(version.editionKey == "final_cut")
        XCTAssertTrue(version.edition == "Legacy Cut")
        XCTAssertTrue(version.editionDisplayLabel == "Final Cut")
    }

    func testFileVersionDecodesIntroAndCreditsMarkers() {
        let json = """
        {
          "file_id": 42,
          "file_name": "Episode.mkv",
          "intro": { "start": 12.5, "end": 74.25 },
          "credits": { "start": 1440.0, "end": 1500.0 }
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let version = try! decoder.decode(FileVersion.self, from: Data(json.utf8))

        XCTAssertTrue(version.fileId == 42)
        XCTAssertTrue(version.intro?.start == 12.5)
        XCTAssertTrue(version.intro?.end == 74.25)
        XCTAssertTrue(version.credits?.start == 1440.0)
        XCTAssertTrue(version.credits?.end == 1500.0)
    }

    func testLibrariesResponseDecodesBareArray() {
        let json = """
        [
          { "id": 1, "name": "Movies", "type": "movies" },
          { "id": 10, "name": "Series", "type": "series" }
        ]
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let response = try! decoder.decode(LibrariesResponse.self, from: Data(json.utf8))

        XCTAssertTrue(response.libraries.count == 2)
        XCTAssertTrue(response.libraries[1].isSeriesLibrary)
    }
}
