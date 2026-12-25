import Foundation

/// Which of the saved Home row rules (`CatalogFacet.homeRules`) a server runs.
///
/// Emby and Jellyfin filter by a minimum score and neither of the others.
/// Every Silo takes "added in the last N days". Its runtime and TMDb score
/// rules arrived together on 8 October 2026, and
/// `GET /api/v2/catalog/search/capabilities` says so with
/// `extended_query_rules`. An older Silo refuses such a rule rather than
/// ignoring it. Asking first keeps a choice that can't work out of the menu,
/// and `SmartHomeQuery` still handles the refusal.
enum SiloCatalogRules {
    static let capabilityPath = "/api/v2/catalog/search/capabilities"

    private struct Capability: Decodable {
        let extendedQueryRules: Bool?
    }

    static func alwaysOffered(by provider: MediaServerProvider) -> Set<CatalogFacet> {
        provider == .silo ? [.dateAdded] : [.score]
    }

    /// Without an answer, or from a server that only speaks v1, Silo's two
    /// newer rules stay out until the next visit.
    static func offered(by provider: MediaServerProvider = .active, http: HTTPClient = .shared) async -> Set<CatalogFacet> {
        guard provider == .silo,
              let reply = try? await http.optionalSiloV2Request(
                  method: "GET", path: capabilityPath, quietStatuses: [404, 405, 501]
              ),
              let capability = try? HTTPClient.makeJSONDecoder().decode(Capability.self, from: reply.data),
              capability.extendedQueryRules == true
        else { return alwaysOffered(by: provider) }
        return Set(CatalogFacet.homeRules)
    }
}
