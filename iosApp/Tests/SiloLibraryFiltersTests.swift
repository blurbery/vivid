import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A library's Resolution, Audio Language and Subtitle Language filters, from
/// Silo's reply to the menu and back to the rule the server gets.
final class SiloLibraryFiltersTests: XCTestCase {
    private static let libraryFacets = """
        "genres": ["Crime"], "studios": [], "networks": [], "countries": [],
        "original_languages": ["ja", "en"], "content_ratings": ["R"],
        "authors": ["Frank Herbert"], "narrators": [], "series": []
        """

    // MARK: Replies

    func testSiloV2FiltersInsideTechnicalReachTheirMenus() async throws {
        let filters = try await filters(from: """
            {\(Self.libraryFacets), "technical": {
                "resolutions": ["2160p", "1080p"], "audio_languages": ["en", "ja"], "subtitle_languages": ["en"]
            }}
            """)
        XCTAssertEqual(filters.resolutions, ["2160p", "1080p"])
        XCTAssertEqual(filters.audioLanguages, ["en", "ja"])
        XCTAssertEqual(filters.subtitleLanguages, ["en"])
        XCTAssertEqual(filters.genres, ["Crime"])
        XCTAssertEqual(filters.contentRatings, ["R"])

        let facets = CatalogFacets(filters: filters)
        XCTAssertEqual(values(of: .resolution, in: facets), ["2160p", "1080p"])
        XCTAssertEqual(Set(values(of: .audioLanguage, in: facets)), ["en", "ja"])
        XCTAssertEqual(values(of: .subtitleLanguage, in: facets), ["en"])
    }

    func testAReplyWithoutTechnicalKeepsItsOtherFilters() async throws {
        let unreadable = #""technical": {"resolutions": null, "audio_languages": [1], "subtitle_languages": "en"}"#
        for reply in ["{\(Self.libraryFacets)}", "{\(Self.libraryFacets), \(unreadable)}"] {
            let filters = try await filters(from: reply)
            XCTAssertNil(filters.resolutions, reply)
            XCTAssertNil(filters.audioLanguages, reply)
            XCTAssertNil(filters.subtitleLanguages, reply)
            XCTAssertEqual(filters.genres, ["Crime"], reply)
        }
    }

    func testFlatRepliesAreUnchanged() async throws {
        let flat = """
            {\(Self.libraryFacets), "resolutions": ["1080p"], "audio_languages": ["eng"], "subtitle_languages": []}
            """
        for legacy in [true, false] {
            let filters = try await filters(from: flat, legacy: legacy)
            XCTAssertEqual(filters.resolutions, ["1080p"])
            XCTAssertEqual(filters.audioLanguages, ["eng"])
            XCTAssertEqual(filters.subtitleLanguages, [])
        }
    }

    // MARK: Rules

    func testAChoiceSendsTheServersOwnValue() throws {
        var state = CatalogFilterState.none
        state.toggle(.resolution, value: "2160p")
        state.toggle(.audioLanguage, value: "eng")
        state.toggle(.audioLanguage, value: "pt-br")
        state.toggle(.subtitleLanguage, value: "und")
        // What a saved filter or a custom Home row reads back.
        state = try JSONDecoder().decode(CatalogFilterState.self, from: JSONEncoder().encode(state))

        var components = try XCTUnwrap(URLComponents(string: "http://silo-filters.invalid/api/v1/catalog"))
        components.queryItems = CatalogQueryBuilder.build(
            state, libraryId: 1, mediaType: .movie, offset: 0, limit: 60, provider: .silo
        ).map { URLQueryItem(name: $0.key, value: $0.value) }
        let mapped = try SiloAPICompatibility.request(URLRequest(url: try XCTUnwrap(components.url)))
        let query = try URLComponents(url: XCTUnwrap(mapped.url), resolvingAgainstBaseURL: false)?.queryItems
        let groups = try XCTUnwrap(query?.first { $0.name == "groups" }?.value)
        let decoded = try JSONDecoder().decode([RuleGroup].self, from: Data(groups.utf8))
        XCTAssertEqual(decoded, [
            RuleGroup(match: "any", rules: [.init(field: "resolution", op: "is", value: "2160p")]),
            RuleGroup(match: "any", rules: [
                .init(field: "audio_language", op: "is", value: "eng"),
                .init(field: "audio_language", op: "is", value: "pt-br"),
            ]),
            RuleGroup(match: "any", rules: [.init(field: "subtitle_language", op: "is", value: "und")]),
        ])
    }

    // MARK: Names

    func testLanguagesShowTheirNamesInNameOrder() async throws {
        let codes = ["de", "en", "es", "ja", "nl", "pt", "pt-br", "und"]
        let options = try await audioOptions(codes)
        XCTAssertEqual(Set(options.map(\.value)), Set(codes))
        XCTAssertEqual(options.first { $0.value == "en" }?.label,
                       Locale.current.localizedString(forLanguageCode: "en")?.capitalized)
        for option in options {
            XCTAssertEqual(option.label, PlaybackLanguageOption.label(forCode: option.value))
            XCTAssertNotEqual(option.label.lowercased(), option.value)
        }
        XCTAssertEqual(Set(options.map(\.label)).count, codes.count)
        XCTAssertEqual(options.map(\.label), options.map(\.label).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
    }

    /// Silo matches the exact code, so every code stays a choice of its own.
    func testSpellingsOfOneLanguageStayApart() async throws {
        let codes = ["en", "eng", "he", "iw", "no", "nor", "por-br", "pt-br", "tgl", "tl", "gom", "kok"]
        let options = try await audioOptions(codes)
        XCTAssertEqual(Set(options.map(\.value)), Set(codes))
        XCTAssertEqual(Set(options.map(\.label)).count, codes.count)
        let english = PlaybackLanguageOption.label(forCode: "en")
        XCTAssertEqual(options.first { $0.value == "en" }?.label, english)
        XCTAssertEqual(options.first { $0.value == "eng" }?.label, "\(english) (eng)")
        XCTAssertEqual(options.first { $0.value == "tl" }?.label, PlaybackLanguageOption.label(forCode: "tl"))
        // A chosen filter and a saved Home row name each one as the menu does.
        var state = CatalogFilterState.none
        for code in codes { state.toggle(.audioLanguage, value: code) }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: state.activeChips.map { ($0.value, $0.label) }),
                       Dictionary(uniqueKeysWithValues: options.map { ($0.value, $0.label) }))
    }

    func testAValueWithoutANameShowsAsItIs() async throws {
        for value in ["qaa", "xx", "english"] {
            let options = try await audioOptions([value])
            XCTAssertEqual(options.map(\.label), [value])
        }
    }

    @MainActor
    func testChosenLanguagesAndSavedRowsShowTheMenusName() {
        var state = CatalogFilterState.none
        for value in ["en", "eng"] { state.toggle(.audioLanguage, value: value) }
        state.toggle(.subtitleLanguage, value: "ja")
        let expected = ["en", "eng", "ja"].map(CatalogFilterState.languageLabel)
        XCTAssertEqual(state.activeChips.map(\.label), expected)
        XCTAssertEqual(state.activeChips.map(\.value), ["en", "eng", "ja"])
        XCTAssertTrue(SmartHomeDraft.suggestion("Movies", state)
            .hasPrefix((["Movies"] + expected).joined(separator: " · ")))
    }

    func testOtherFiltersKeepTheServersText() async throws {
        let facets = CatalogFacets(filters: try await filters(from: "{\(Self.libraryFacets)}"))
        for facet in [CatalogFacet.genre, .contentRating] {
            let options = facets.optionPairs(for: facet, hasProfile: true)
            XCTAssertFalse(options.isEmpty)
            XCTAssertEqual(options.map(\.label), options.map(\.value))
        }
    }

    func testOriginalLanguageShowsNamesToo() async throws {
        let facets = CatalogFacets(filters: try await filters(from: "{\(Self.libraryFacets)}"))
        let options = facets.optionPairs(for: .originalLanguage, hasProfile: true)
        XCTAssertEqual(Set(options.map(\.value)), ["ja", "en"])
        for option in options { XCTAssertEqual(option.label, PlaybackLanguageOption.label(forCode: option.value)) }
        var state = CatalogFilterState.none
        state.toggle(.originalLanguage, value: "ja")
        XCTAssertEqual(state.activeChips.map(\.label), [PlaybackLanguageOption.label(forCode: "ja")])
        XCTAssertEqual(state.activeChips.map(\.value), ["ja"])
    }

    // MARK: Helpers

    private struct RuleGroup: Decodable, Equatable {
        struct Rule: Decodable, Equatable {
            let field: String
            let op: String
            let value: String
        }

        let match: String
        let rules: [Rule]
    }

    private func values(of facet: CatalogFacet, in facets: CatalogFacets) -> [String] {
        facets.optionPairs(for: facet, hasProfile: true).map(\.value)
    }

    private func audioOptions(_ codes: [String]) async throws -> [(value: String, label: String)] {
        let list = String(decoding: try JSONEncoder().encode(codes), as: UTF8.self)
        let reply = """
            {\(Self.libraryFacets), "technical": {"resolutions": [], "audio_languages": \(list), "subtitle_languages": []}}
            """
        return CatalogFacets(filters: try await filters(from: reply)).optionPairs(for: .audioLanguage, hasProfile: true)
    }

    /// `reply` as the app reads it: through the client, the v2 mapping and
    /// the model's decoder.
    private func filters(from reply: String, legacy: Bool = false) async throws -> CatalogFilters {
        LibraryFiltersStub.answer(with: reply)
        let name = "SiloLibraryFiltersTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-filters.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryFiltersStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            let items: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(items as CFDictionary)
        }
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(legacyOnly: legacy), session: session, tokenStore: tokens)
        return try await VividAPI(http: http).catalogFilters(libraryId: 1)
    }
}

/// A Silo server that answers the filters request, on both of its APIs.
private final class LibraryFiltersStub: URLProtocol {
    private static let reply = Mutex("{}")

    static func answer(with json: String) {
        reply.withLock { $0 = json }
    }

    private static func answer(to request: URLRequest) -> (Int, String) {
        switch request.url?.path {
        case "/api/v2/system/info": (200, #"{"api_major":2}"#)
        case "/api/v1/catalog/filters", "/api/v2/catalog/filters": (200, reply.withLock { $0 })
        default: (404, "{}")
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.answer(to: request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
