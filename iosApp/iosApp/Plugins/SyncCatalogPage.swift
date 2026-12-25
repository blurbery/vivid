#if os(iOS) || os(tvOS)
import Foundation

/// A page of a catalogue listing as tracker sync reads it.
///
/// Emby's and Jellyfin's adapters build a listing's rows and a title's own
/// answer the same way, from the same server values, so a row already says
/// which title it is and whether it's been watched. Sync reads that from the
/// row rather than asking the server for every title again, one at a time.
/// On Silo, titles are still asked for one at a time.
struct SyncCatalogPage: Decodable {
    let items: [Row]
    let hasMore: Bool?
    let total: Int?
    let snapshot: String?

    struct Row: Decodable {
        let contentId: String
        let type: String
        let title: String
        let tmdbId: String?
        let imdbId: String?
        let tvdbId: String?
        /// Nil when the row doesn't say.
        let started: Bool?

        private enum CodingKeys: String, CodingKey { case contentId, type, title, tmdbId, imdbId, tvdbId, userData }
        private struct UserData: Decodable {
            let played: Bool?
            let isInProgress: Bool?
            let positionSeconds: Double?

            var isStarted: Bool {
                if played == true || isInProgress == true { return true }
                return (positionSeconds ?? 0) > 0
            }
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            contentId = try values.decode(String.self, forKey: .contentId)
            type = try values.decode(String.self, forKey: .type)
            title = try values.decode(String.self, forKey: .title)
            // An ID in another form reads as none, so the title is asked for.
            tmdbId = try? values.decode(String.self, forKey: .tmdbId)
            imdbId = try? values.decode(String.self, forKey: .imdbId)
            tvdbId = try? values.decode(String.self, forKey: .tvdbId)
            let userData = try? values.decode(UserData.self, forKey: .userData)
            started = userData?.isStarted
        }
    }

    private enum CodingKeys: String, CodingKey { case items, hasMore, total, snapshot }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decodeIfPresent([Row].self, forKey: .items) ?? []
        hasMore = try values.decodeIfPresent(Bool.self, forKey: .hasMore)
        total = try values.decodeIfPresent(Int.self, forKey: .total)
        snapshot = try values.decodeIfPresent(String.self, forKey: .snapshot)
    }
}
#endif
