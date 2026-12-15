import Foundation

/// One person Search found by name. The ID is the one the person page opens
/// (`AppRoute.personDetail`, `VividAPI.person(id:)`).
struct PersonSearchResult: Decodable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let photoUrl: String?
    let photoThumbhash: String?

    init(id: Int, name: String, photoUrl: String? = nil, photoThumbhash: String? = nil) {
        self.id = id
        self.name = name
        self.photoUrl = photoUrl
        self.photoThumbhash = photoThumbhash
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, photoUrl, photoThumbhash
    }

    /// Silo v2 sends the ID as text and the adapters as a number; both read
    /// as the number.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? container.decode(Int.self, forKey: .id) {
            id = number
        } else {
            let text = try container.decode(String.self, forKey: .id)
            guard let number = Int(text) else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Person ID isn't a number: \(text)")
            }
            id = number
        }
        name = try container.decode(String.self, forKey: .name)
        photoUrl = try container.decodeIfPresent(String.self, forKey: .photoUrl)
        photoThumbhash = try container.decodeIfPresent(String.self, forKey: .photoThumbhash)
    }

    /// The same person as a cast member, so Search's People row can use the
    /// Cast & Crew cards.
    var castMember: CastMember {
        CastMember(
            name: name, character: nil, order: nil, personId: String(id),
            tmdbId: nil, tvdbId: nil, imdbId: nil,
            photoUrl: photoUrl, photoThumbhash: photoThumbhash
        )
    }
}

/// The people search reply: Silo v2's `listPeople` collection, and the shape
/// the Emby and Jellyfin adapters answer `/api/v1/people` with.
struct PersonSearchPage: Decodable, Sendable {
    let items: [PersonSearchResult]
}

/// People search for Search's People row.
///
/// Silo answers through `GET /api/v2/catalog/people` (`listPeople`), sent
/// with `optionalSiloV2Request`, so it's empty, with nothing sent, on a
/// v1-only Silo server, and a server without the route answers 404, which
/// reads as no people. Its IDs are the ones `GET /api/v2/catalog/people/{id}`
/// (Vivid's `/api/v1/people/{id}`) reads. Emby and Jellyfin accounts ask
/// their adapters for `/api/v1/people`, which search the server's own
/// `/Persons`.
extension VividAPI {
    /// The most people one search shows.
    static let peopleSearchLimit = 20

    func searchPeople(_ query: String) async throws -> [PersonSearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let limit = String(Self.peopleSearchLimit)
        if MediaServerProvider.active.usesNativeUser {
            let page: PersonSearchPage = try await http.get("/api/v1/people", query: ["q": text, "limit": limit])
            return Array(page.items.prefix(Self.peopleSearchLimit))
        }
        // `video` keeps to people credited on movies and series, the titles
        // a person page lists.
        guard let response = try await http.optionalSiloV2Request(
            method: "GET",
            path: "/api/v2/catalog/people",
            query: ["q": String(text.prefix(200)), "limit": limit, "media_scope": "video"],
            quietStatuses: [401, 403, 404]
        ) else { return [] }
        return try Self.siloPeople(from: response.data, serverURL: response.serverURL)
    }

    /// Silo's `listPeople` reply as people, with root-relative photo paths
    /// made absolute on the server that answered. A person whose ID isn't a
    /// number is left out rather than failing the rest.
    nonisolated static func siloPeople(from data: Data, serverURL: String) throws -> [PersonSearchResult] {
        struct Page: Decodable {
            let items: [FailableDecodable<PersonSearchResult>]
        }
        let page: Page
        do {
            page = try HTTPClient.makeJSONDecoder().decode(Page.self, from: data)
        } catch {
            throw HTTPError.decodingFailed(type: String(describing: PersonSearchPage.self), underlying: error)
        }
        let server = URL(string: serverURL)
        return page.items.compactMap(\.value).prefix(peopleSearchLimit).map { person in
            let photo = person.photoUrl.flatMap { raw -> String? in
                guard !raw.isEmpty else { return nil }
                return SiloAPICompatibility.artworkURL(raw, relativeTo: server)?.absoluteString
            }
            return PersonSearchResult(id: person.id, name: person.name, photoUrl: photo, photoThumbhash: person.photoThumbhash)
        }
    }
}

/// A value that decodes as nil instead of failing the list around it.
private struct FailableDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
