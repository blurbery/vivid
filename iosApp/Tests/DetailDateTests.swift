import XCTest
@testable import Vivid

/// Release and air dates read as the calendar day the server wrote, in every
/// time zone, whether it sent a plain date or a date-time.
final class DetailDateTests: XCTestCase {
    private func formatter(_ style: DateFormatter.Style) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .gmt
        formatter.dateStyle = style
        formatter.timeStyle = .none
        return formatter
    }

    func testPlainDateKeepsItsDay() {
        // 1 May 2024, 00:00 GMT.
        let day = Date(timeIntervalSince1970: 1_714_521_600)
        XCTAssertEqual(DetailDateFormatting.longDate("2024-05-01"), formatter(.long).string(from: day))
        XCTAssertEqual(DetailDateFormatting.abbreviatedDate(" 2024-05-01 "), formatter(.medium).string(from: day))
    }

    func testDateTimeKeepsItsWrittenDay() {
        // 1 May 2024, 00:00 GMT.
        let day = Date(timeIntervalSince1970: 1_714_521_600)
        XCTAssertEqual(DetailDateFormatting.longDate("2024-05-01T23:30:00Z"), formatter(.long).string(from: day))
        XCTAssertEqual(DetailDateFormatting.longDate("2024-05-01T00:00:00.0000000Z"), formatter(.long).string(from: day))
    }

    func testUnreadableTextIsShownTrimmed() {
        XCTAssertEqual(DetailDateFormatting.longDate("  Spring 2024 "), "Spring 2024")
        XCTAssertNil(DetailDateFormatting.longDate("   "))
    }

    @MainActor
    func testTabletHeroShowsTheAirDateOrYearThenTheSelectedCutsRuntimeAndEdition() throws {
        func facts(_ type: String, airDate: String, year: Int? = 2023, file: Int = 2) throws -> [String] {
            let json = """
            {"contentId":"test","type":"\(type)","title":"Test","airDate":"\(airDate)",
             "year":\(year.map(String.init) ?? "null"),"runtime":50,
             "versions":[{"fileId":1,"duration":3000,"editionRaw":"Original"},
                         {"fileId":2,"duration":3300,"editionRaw":"Extended"}]}
            """
            let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
            let session = MobileDetailSession()
            session.movieVersionId = file
            return MobileMoviePage(
                contentId: detail.contentId, detail: detail, session: session, scrollState: PhoneDetailScrollState(),
                navigation: MobileDetailNavigation(openPerson: { _ in }, openItem: { _ in })
            ).heroContent.releaseFacts
        }
        let day = Date(timeIntervalSince1970: 1_714_521_600)
        XCTAssertEqual(try facts("episode", airDate: "2024-05-01"), [formatter(.medium).string(from: day), "55m", "Extended"])
        XCTAssertEqual(try facts("episode", airDate: " ", file: 1), ["2023", "50m", "Original"])
        XCTAssertEqual(try facts("movie", airDate: "2024-05-01"), ["2023", "55m", "Extended"])
        XCTAssertEqual(try facts("movie", airDate: "", year: nil), ["55m", "Extended"])
        XCTAssertEqual(try facts("movie", airDate: "", year: 0), ["55m", "Extended"])
    }
}
