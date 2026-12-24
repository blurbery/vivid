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
            let saved = try details(before.map(\.id), signature: Self.lasting(3 * 60))
            XCTAssertEqual(outdated(from: before, to: after, saved: saved), [], first)
        }
    }

    func testAGenuineChangeStillReadsTheDetailsAgain() throws {
        let (first, second) = Self.signatures[0]
        let before = try slide(1, signature: first)
        let saved = try details(["film-1"], signature: Self.lasting(3 * 60))
        let changes: [(String, TVHomeSpotlightSlide)] = [
            ("title", try slide(1, signature: second, title: "Renamed")),
            ("progress", try slide(1, signature: second, position: 60)),
            ("another picture", try slide(1, signature: second, picture: "other")),
            ("a picture replaced at the same address", try slide(1, signature: second, thumbhash: "new")),
            ("another size", try slide(1, signature: second + "&width=500")),
        ]
        for (name, after) in changes {
            XCTAssertEqual(outdated(from: [before], to: [after], saved: saved), ["film-1"], name)
        }
        // A slide that has only just arrived has nothing to compare.
        XCTAssertEqual(outdated(from: [], to: [before], saved: saved), [])
        // An unsigned link is compared whole.
        XCTAssertEqual(outdated(from: [try slide(1, signature: "tag=first")], to: [try slide(1, signature: "tag=second")],
                                saved: saved), ["film-1"])
    }

    func testDetailsAreReadAgainBeforeAnyOfTheirOwnLinksExpire() throws {
        let before = try slide(1, signature: Self.lasting(5 * 60))
        let after = try slide(1, signature: Self.lasting(72 * 60))
        let own = Self.lasting(5 * 60)
        let soon = Self.lasting(59)
        for (name, saved) in [
            ("artwork", try details(["film-1"], signature: soon)),
            ("a cast photo", try details(["film-1"], signature: own, cast: soon)),
            ("a crew photo", try details(["film-1"], signature: own, crew: soon)),
        ] {
            XCTAssertEqual(outdated(from: [before], to: [after], saved: saved), ["film-1"], name)
            // Also when the slide was renewed earlier and has kept its links since.
            XCTAssertEqual(outdated(from: [after], to: [after], saved: saved), ["film-1"], name)
        }
        let lasting = try details(["film-1"], signature: own, cast: Self.lasting(61), crew: Self.lasting(61))
        XCTAssertEqual(outdated(from: [before], to: [after], saved: lasting), [])
    }

    /// Only the photos are signed, so no artwork shows the slide is newer.
    func testExpiredPhotosCountWithoutSignedArtworkToCompare() throws {
        let before = try slide(1, signature: Self.lasting(5))
        let after = try slide(1, signature: Self.lasting(72 * 60))
        for saved in [try details(["film-1"], signature: "tag=unsigned", cast: Self.lasting(-1)),
                      try details(["film-1"], signature: "tag=unsigned", crew: Self.lasting(-1))] {
            XCTAssertEqual(outdated(from: [before], to: [after], saved: saved), ["film-1"])
            XCTAssertEqual(outdated(from: [after], to: [after], saved: saved), ["film-1"])
            XCTAssertEqual(TVHomeMetadataCache.usableDetails(saved, for: [after], now: Self.now).count, 0)
        }
        let lasting = try details(["film-1"], signature: "tag=unsigned", cast: Self.lasting(61))
        XCTAssertEqual(outdated(from: [before], to: [after], saved: lasting), [])
    }

    /// Reading again before a renewal would bring back the same links.
    func testDetailsAsNewAsTheSlideAreNeverReadAgain() throws {
        let slide = try slide(1, signature: Self.lasting(30))
        let saved = try details(["film-1"], signature: Self.lasting(30), cast: Self.lasting(-5))
        XCTAssertEqual(outdated(from: [slide], to: [slide], saved: saved), [])
    }

    func testALaunchLeavesOutExpiredDetailsOnlyWhenTheSlideIsNewer() throws {
        let renewed = try slide(1, signature: Self.lasting(60))
        let expired = try slide(1, signature: Self.lasting(-1))
        func kept(_ details: [String: ItemDetail], _ slide: TVHomeSpotlightSlide) -> [String] {
            Array(TVHomeMetadataCache.usableDetails(details, for: [slide], now: Self.now).keys)
        }
        XCTAssertEqual(kept(try details(["film-1"], signature: Self.lasting(-1)), renewed), [])
        XCTAssertEqual(kept(try details(["film-1"], signature: Self.lasting(30), cast: Self.lasting(-1)), renewed), [])
        XCTAssertEqual(kept(try details(["film-1"], signature: Self.lasting(1)), renewed), ["film-1"])
        // After longer away everything has expired, and the page still opens at once.
        XCTAssertEqual(kept(try details(["film-1"], signature: Self.lasting(-30)), expired), ["film-1"])
        XCTAssertEqual(kept(try details(["film-1"], signature: "tag=unsigned"), renewed), ["film-1"])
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

    /// A signature that works for this many minutes more.
    private static func lasting(_ minutes: Int) -> String {
        "exp=\(1_791_000_000 + minutes * 60)&sig=lasting"
    }

    private func outdated(from before: [TVHomeSpotlightSlide], to after: [TVHomeSpotlightSlide],
                          saved: [String: ItemDetail]) -> [String] {
        TVHomeMetadataCache.outdatedDetailIDs(from: before, to: after, now: Self.now) { saved[$0] }
    }

    private func details(_ ids: [String], signature: String, cast: String? = nil, crew: String? = nil) throws -> [String: ItemDetail] {
        func person(_ signature: String?) -> [[String: String]] {
            [["name": "Person", "photoUrl": "https://media.example.test/person/1.webp?\(signature ?? "tag=unsigned")"]]
        }
        var details: [String: ItemDetail] = [:]
        for id in ids {
            let detail: [String: Any] = [
                "contentId": id, "type": "movie", "title": "Film", "cast": person(cast), "crew": person(crew),
                "backdropUrl": "https://media.example.test/backdrop/\(id).webp?\(signature)",
            ]
            details[id] = try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: detail))
        }
        return details
    }
}
