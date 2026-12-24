import XCTest
@testable import Vivid

/// Which Spotlight slides have their details read again on iPhone and iPad.
/// Every slide is a film, so nothing here depends on the active server.
@MainActor
final class SpotlightDetailsReuseTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_791_000_000)

    /// Each way Silo signs a link, under two signatures.
    private static let signatures: [(String, String)] = [
        ("exp=1791010000&sig=first", "exp=1791020000&sig=second"),
        ("X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key&X-Amz-SignedHeaders=host&X-Amz-Date=20261003T010000Z&X-Amz-Expires=14400&X-Amz-Signature=1a",
         "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key&X-Amz-SignedHeaders=host&X-Amz-Date=20261003T020000Z&X-Amz-Expires=14400&X-Amz-Signature=2b"),
        ("verify=1791000000-dpLDrTVAu4A8Ags67mbNiIcSMjTqDG5xQ8Ct1z%2F0Me0%3D",
         "verify=1791003600-%2BDeD0YQ2gB060KUt5qyQ2Kd3Bjbr%2BgOMjGFvozotm1M%3D"),
    ]

    func testRenewedSignaturesReadNoDetailsAgain() throws {
        for (first, second) in Self.signatures {
            let before = try (0..<10).map { try slide($0, signature: first) }
            let after = try (0..<10).map { try slide($0, signature: second) }
            // The whole items differ, which used to drop and read all ten.
            XCTAssertEqual(zip(before, after).filter { $0.item != $1.item }.count, 10)

            XCTAssertEqual(TVHomeMetadataCache.changedSlides(from: before, to: after), [], first)
            let saved = try details(before.map(\.id), signature: "exp=1791010000&sig=first")
            XCTAssertEqual(TVHomeMetadataCache.detailIDsToRead(for: after, saved: saved, now: Self.now), [], first)
        }
    }

    func testAGenuineChangeStillReadsTheDetailsAgain() throws {
        let (first, second) = Self.signatures[0]
        let before = try slide(1, signature: first)
        let changes: [(String, TVHomeSpotlightSlide)] = [
            ("title", try slide(1, signature: second, title: "Renamed")),
            ("progress", try slide(1, signature: second, position: 60)),
            ("another picture", try slide(1, signature: second, picture: "other")),
            ("a picture replaced at the same address", try slide(1, signature: second, thumbhash: "new")),
            ("another size", try slide(1, signature: second + "&width=500")),
        ]
        for (name, after) in changes {
            XCTAssertEqual(TVHomeMetadataCache.changedSlides(from: [before], to: [after]).map(\.id), ["film-1"], name)
        }
        // A slide that has only just arrived has nothing saved to drop.
        XCTAssertEqual(TVHomeMetadataCache.changedSlides(from: [], to: [before]), [])
    }

    func testAnUnsignedLinkIsComparedWhole() throws {
        let before = try slide(1, signature: "tag=first")
        let after = try slide(1, signature: "tag=second")
        XCTAssertEqual(TVHomeMetadataCache.changedSlides(from: [before], to: [after]).map(\.id), ["film-1"])
    }

    func testOnlyMissingDetailsAndExpiredLinksAreRead() throws {
        let slides = try (0..<4).map { try slide($0, signature: "exp=1791020000&sig=new") }
        var saved = try details(["film-0"], signature: "exp=1791000001&sig=valid")
        saved.merge(try details(["film-1"], signature: "exp=1791000000&sig=expired")) { $1 }
        saved.merge(try details(["film-2"], signature: "tag=unsigned")) { $1 }
        XCTAssertEqual(TVHomeMetadataCache.detailIDsToRead(for: slides + slides, saved: saved, now: Self.now),
                       ["film-1", "film-3"])
    }

    // MARK: Fixture

    private func slide(_ index: Int, signature: String, title: String = "Film", position: Double = 0,
                       picture: String = "art", thumbhash: String = "old") throws -> TVHomeSpotlightSlide {
        func link(_ kind: String) -> String { "https://media.example.test/\(kind)/\(picture)-\(index).webp?\(signature)" }
        let item: [String: Any] = [
            "contentId": "film-\(index)", "type": "movie", "title": title, "positionSeconds": position,
            "posterUrl": link("poster"), "backdropUrl": link("backdrop"), "logoUrl": link("logo"),
            "seriesBackdropUrl": link("series"), "backdropThumbhash": thumbhash,
        ]
        return TVHomeSpotlightSlide(
            item: try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: item)),
            rowID: "row", rowTitle: "Row"
        )
    }

    private func details(_ ids: [String], signature: String) throws -> [String: ItemDetail] {
        var details: [String: ItemDetail] = [:]
        for id in ids {
            let detail = ["contentId": id, "type": "movie", "title": "Film",
                          "backdropUrl": "https://media.example.test/backdrop/\(id).webp?\(signature)"]
            details[id] = try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: detail))
        }
        return details
    }
}
