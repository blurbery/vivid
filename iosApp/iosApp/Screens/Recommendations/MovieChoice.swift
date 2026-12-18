import Foundation

/// One run through the current profile's filtered catalogue. Discard this
/// value when the profile, source or filters change.
struct MovieChoice {
    let maxMinutes: Int?
    let genre: String?
    let unwatched: Bool
    private var tried = Set<String>()

    init(maxMinutes: Int? = nil, genre: String? = nil, unwatched: Bool = false) {
        self.maxMinutes = maxMinutes
        self.genre = genre
        self.unwatched = unwatched
    }

    /// The catalogue query filters by watched status. Some responses omit
    /// user state, but a known played title must never slip through.
    func matches(_ item: BrowseItem) -> Bool {
        guard item.type == "movie", !item.contentId.isEmpty,
              item.status == nil || item.status == "available",
              !unwatched || item.userState?.played != true else { return false }
        if let genre, item.genres?.contains(genre) != true { return false }
        if let maxMinutes {
            guard let minutes = item.runtime, minutes > 0, minutes <= maxMinutes else { return false }
        }
        return true
    }

    /// A failed detail lookup mustn't keep handing back the same candidate.
    mutating func take(from items: [BrowseItem]) -> BrowseItem? {
        let candidates = items.filter { !tried.contains($0.contentId) && matches($0) }
        guard let candidate = candidates.randomElement() else { return nil }
        tried.insert(candidate.contentId)
        return candidate
    }

    /// Check the actual cut that Play will start. Catalogue minutes can
    /// round down and a different edition may run longer.
    func version(in detail: ItemDetail) -> FileVersion? {
        guard detail.type == "movie", !detail.contentId.isEmpty,
              detail.status == nil || detail.status == "available",
              !unwatched || detail.userData?.played != true else { return nil }
        if let genre, detail.genres?.contains(genre) != true { return nil }
        guard let version = DetailVersionSelection.displayVersion(
            versions: detail.versions ?? [],
            selectedFileId: nil,
            lastFileId: detail.userData?.resumeFileId,
            preferredQualityId: PlayerSettings.shared.preferredQuality
        ) else { return nil }
        if let maxMinutes {
            guard let seconds = version.duration, seconds > 0, seconds <= Double(maxMinutes) * 60 else { return nil }
        }
        return version
    }
}

/// Recheck the chosen file when the player has fresh watch metadata.
struct MoviePlaybackLimit: Equatable, Sendable {
    let contentId: String
    let fileId: Int
    let minutes: Int

    func allows(contentId: String, version: FileVersion) -> Bool {
        guard self.contentId == contentId, fileId == version.fileId,
              let seconds = version.duration else { return false }
        return seconds > 0 && seconds <= Double(minutes) * 60
    }
}
