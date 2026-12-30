import Foundation

/// Emby Home. Emby 4.10.0.4 and later list their own Home sections; older
/// servers are read from the user's home section settings, as Emby's web app
/// does. Rows load a few at a time, and rows that are hidden (and not feeding
/// Spotlight or a combined Continue Watching row) aren't fetched at all.
extension EmbyAdapter {
    /// Concurrent Home row requests, small enough not to crowd a home server.
    static let homeRowConcurrency = 3

    /// `@unchecked Sendable`: a child task's closure must be sendable, and
    /// a row's `load` isn't marked `@Sendable`. Each load is handed to one
    /// child task and called once there, as it always has been.
    struct HomeRowLoad: @unchecked Sendable {
        let index: Int
        let load: () async throws -> [String: Any]
    }

    /// `@unchecked Sendable`: a task group's results must be `Sendable`, and
    /// `[String: Any]` can't be. Each result is made by one child task and
    /// read once by the group, never shared.
    struct HomeRowResult: @unchecked Sendable {
        let index: Int
        let result: Result<[String: Any], Error>
    }

    struct HomeSectionRequest {
        let section: [String: Any]
        let load: () async throws -> [String: Any]
    }

    // MARK: - Rules

    nonisolated static func excludesHomeRow(id: String, type: String, title: String) -> Bool {
        // "userviews" is Emby's My Media library tiles section. It lists
        // libraries rather than items, so it would only take up an empty row.
        let excluded: Set<String> = ["featured", "spotlight", "recentlyadded", "recentlyadd", "userviews"]
        return [id, type, title].contains { excluded.contains($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
    }

    /// The Home layout Emby keeps for this kind of device.
    nonisolated static var homeDisplayMode: String {
        #if os(tvOS)
        "tv"
        #else
        "mobile,desktop"
        #endif
    }

    nonisolated static func usesServerHomeSections(version: String) -> Bool {
        isVersion(version, atLeast: [4, 10, 0, 4])
    }

    /// Emby's own client asks 4.8.0.16 and later to list a collection in its
    /// display order.
    nonisolated static func sortsCollectionsByDisplayOrder(version: String) -> Bool {
        isVersion(version, atLeast: [4, 8, 0, 16])
    }

    /// The legacy `homesection0` to `homesection6` settings, with Emby's
    /// defaults for any left empty, minus `none`.
    nonisolated static func legacyHomeSectionTypes(settings: [String: Any]) -> [String] {
        let defaults = ["smalllibrarytiles", "resume", "resumeaudio", "livetv", "none", "latestmedia", "none"]
        return defaults.indices.compactMap { index in
            let saved = (settings["homesection\(index)"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let value = saved ?? defaults[index]
            return value == "none" ? nil : value
        }
    }

    /// The listed rows a saved Spotlight choice names. Without a Continue
    /// Watching row, the combined row is Next Up alone under Vivid's own name.
    private static func chosenHomeSectionIDs(
        _ sections: [[String: Any]], spotlight: [String], combine: Bool
    ) -> Set<String> {
        let namesNextUp = combine && spotlight.contains("continue_watching")
            && !sections.contains { $0["sectionType"] as? String == "continue_watching" }
        return Set(sections.compactMap { section in
            guard let id = section["id"] as? String else { return nil }
            let isNextUp = section["sectionType"] as? String == "next_up"
            return spotlight.contains(id) || (namesNextUp && isNextUp) ? id : nil
        })
    }

    /// The rows that need fetching: every row not hidden, plus Spotlight's
    /// sources. Spotlight with no saved choice fetches every row once so it
    /// can choose; `loadHomeSections` fills in for a missing one. With Next Up
    /// combined into Continue Watching, both feed the combined row while it's
    /// visible or Spotlight uses it. Otherwise neither is fetched while it's
    /// hidden, unless Spotlight uses that one.
    static func requiredHomeSectionIDs(
        _ sections: [[String: Any]], hidden: Set<String>, spotlight: [String]?, combine: Bool
    ) -> Set<String> {
        let available = Set(sections.compactMap { $0["id"] as? String })
        let spotlightIDs = spotlight.map { chosenHomeSectionIDs(sections, spotlight: $0, combine: combine) } ?? available
        var required = available.subtracting(hidden).union(spotlightIDs)
        guard combine else { return required }

        let resume = sections.filter { $0["sectionType"] as? String == "continue_watching" }
        let next = sections.filter { $0["sectionType"] as? String == "next_up" }
        let playbackIDs = Set((resume + next).compactMap { $0["id"] as? String })
        let combinedID = resume.first?["id"] as? String ?? "continue_watching"
        if hidden.contains(combinedID), !spotlightIDs.contains(combinedID) {
            required.subtract(playbackIDs.subtracting(spotlightIDs))
        } else {
            required.formUnion(playbackIDs)
        }
        return required
    }

    // MARK: - Loading

    func home(library: String? = nil) async throws -> [String: Any] {
        if let library {
            let parent = try await libraryID(library)
            let rows = try await latest(parent: parent)
            let title = String(localized: "Latest", comment: "Home row of a library's newest items")
            return ["sections": [section("latest-" + parent, title, ["items": rows, "total": rows.count])]]
        }
        guard Self.usesServerHomeSections(version: try await serverVersion()) else { return try await legacyHome() }

        let response = try await connection.request("GET", "/Users/\(userID)/HomeSections", query: ["displayMode": Self.homeDisplayMode])
        guard let definitions = response as? [[String: Any]] else { throw EmbyError.invalidResponse }
        let requests = definitions.compactMap { definition -> HomeSectionRequest? in
            guard let id = definition["Id"] as? String,
                  !Self.excludesHomeRow(
                      id: id,
                      type: definition["SectionType"] as? String ?? "",
                      title: definition["Name"] as? String ?? ""
                  )
            else { return nil }
            let section = homeSection(definition, catalog: [:])
            return HomeSectionRequest(section: section) {
                let path = try "/Users/\(userID)/Sections/\(EmbyConnection.id(id))/Items"
                let query = ["Limit": "20", "Fields": Self.homeFields]
                guard section["sectionType"] as? String == "next_up" else { return try await items(path, query: query) }
                await NextUpReturns.shared.noteNextUpSection(id, for: storagePrefix)
                return try await withReturningShows(offset: nil) { _ in try await items(path, query: query) }
            }
        }
        return ["sections": try await fetchHomeSections(requests)]
    }

    /// Whether Emby itself puts Next Up inside Continue Watching. The older
    /// Home asks Resume to include Next Up when Next Up isn't one of the
    /// user's own Home sections. Server-defined Home sections give no such
    /// signal, so they report separate rows.
    func serverCombinesNextUp() async throws -> Bool {
        // Only Settings asks, so a refusal leaves Vivid's switch available
        // instead of signing the user out.
        let version: String
        if let cached = await EmbyServerDirectory.shared.version(connection: connection) {
            version = cached
        } else {
            let data = try await connection.data("GET", "/System/Info/Public", expireOnUnauthorized: false)
            version = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["Version"] as? String ?? ""
        }
        guard !Self.usesServerHomeSections(version: version) else { return false }
        return Self.mergesNextUp(try await legacyHomeTypes(expiresSession: false))
    }

    /// `expiresSession` false is for optional reads, such as Settings asking
    /// whether Emby merges Next Up: a refused one mustn't sign the user out.
    private func legacyHomeTypes(expiresSession: Bool = true) async throws -> [String] {
        let read: (String, [String: String]) async throws -> [String: Any] = { path, query in
            if expiresSession { return try await self.connection.object("GET", path, query: query) }
            let data = try await self.connection.data("GET", path, query: query, expireOnUnauthorized: false)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw EmbyError.invalidResponse
            }
            return object
        }
        let settings: [String: Any]
        do {
            settings = try await read("/usersettings/\(userID)", [:])
        } catch HTTPError.http(let status, _) where status == 404 {
            let response = try await read("/DisplayPreferences/usersettings", ["UserId": userID, "Client": "emby"])
            settings = response["CustomPrefs"] as? [String: Any] ?? [:]
        }

        return Self.legacyHomeSectionTypes(settings: settings)
    }

    func legacyHome() async throws -> [String: Any] {
        let types = try await legacyHomeTypes()
        var requests: [HomeSectionRequest] = []
        for type in types {
            switch type {
            case "resume":
                requests.append(HomeSectionRequest(section: section("continue_watching", String(localized: "Continue Watching"), [:])) {
                    try await resume(types: types)
                })
            case "nextup":
                requests.append(HomeSectionRequest(section: section("next_up", String(localized: "Next Up"), [:])) {
                    try await nextUp()
                })
            case "latestmedia":
                requests += try await latestMediaRequests()
            case "collections":
                requests.append(HomeSectionRequest(section: section("collections", String(localized: "Collections"), [:])) {
                    try await collections()
                })
            case "latestmoviereleases":
                requests.append(HomeSectionRequest(section: section(type, String(localized: "Recently Released Movies"), [:])) {
                    try await recentMovieReleases()
                })
            default:
                continue
            }
        }
        // Emby already puts Next Up in Resume here, so Vivid adds none.
        return ["sections": try await fetchHomeSections(requests, serverMerges: Self.mergesNextUp(types))]
    }

    /// The older Home asks Resume to include Next Up when Next Up isn't one
    /// of the user's own Home sections.
    nonisolated static func mergesNextUp(_ types: [String]) -> Bool {
        types.contains("resume") && !types.contains("nextup")
    }

    /// A Latest row for each movie, series or mixed library the user hasn't
    /// excluded from Latest.
    private func latestMediaRequests() async throws -> [HomeSectionRequest] {
        let user = try await connection.object("GET", "/Users/\(userID)")
        let configuration = user["Configuration"] as? [String: Any] ?? [:]
        let excluded = Set(configuration["LatestItemsExcludes"] as? [String] ?? [])
        let views = try await libraryViews()
        return (views["Items"] as? [[String: Any]] ?? []).compactMap { view in
            guard let id = view["Id"] as? String,
                  let name = view["Name"] as? String,
                  ["movies", "tvshows", "mixed", ""].contains(view["CollectionType"] as? String ?? ""),
                  !excluded.contains(id),
                  !excluded.contains(view["Guid"] as? String ?? "")
            else { return nil }
            let title = String(localized: "Latest \(name)", comment: "Home row of a library's newest items; the library name comes from the server")
            return HomeSectionRequest(section: section("latestmedia_" + id, title, [:])) {
                let rows = try await latest(parent: id)
                return ["items": rows, "total": rows.count]
            }
        }
    }

    private func latest(parent: String) async throws -> [[String: Any]] {
        let latest = try await connection.request(
            "GET", "/Users/\(userID)/Items/Latest",
            query: ["ParentId": parent, "Limit": "20", "Fields": Self.homeFields, "EnableUserData": "true"]
        )
        return try convert(latest as? [[String: Any]] ?? [])
    }

    private func collections(offset: String? = nil, limit: String = "20") async throws -> [String: Any] {
        var query = ["IncludeItemTypes": "BoxSet", "Limit": limit, "Fields": Self.homeFields, "SortBy": "SortName"]
        query["StartIndex"] = offset
        return try await items(query: query)
    }

    private func recentMovieReleases(offset: String? = nil, limit: String = "20") async throws -> [String: Any] {
        let since = Calendar(identifier: .gregorian).date(byAdding: .year, value: -1, to: Date()) ?? Date()
        var query = [
            "IncludeItemTypes": "Movie", "Limit": limit, "Fields": Self.homeFields,
            "SortBy": "ProductionYear,PremiereDate,SortName", "SortOrder": "Descending",
            "MinPremiereDate": ISO8601DateFormatter().string(from: since),
        ]
        query["StartIndex"] = offset
        return try await items(query: query)
    }

    private func resume(types: [String], offset: String? = nil, limit: String = "20") async throws -> [String: Any] {
        let load: (String?) async throws -> [String: Any] = { offset in
            var query = [
                "Limit": limit, "Fields": Self.homeFields, "MediaTypes": "Video",
                "IncludeNextUp": types.contains("nextup") ? "false" : "true",
            ]
            query["StartIndex"] = offset
            return try await items("/Users/\(userID)/Items/Resume", query: query)
        }
        // Emby puts Next Up in this row when it isn't a row of its own.
        guard Self.mergesNextUp(types) else { return try await load(offset) }
        return try await withReturningShows(offset: offset, afterStarted: true, load)
    }

    private func nextUp(offset: String? = nil, limit: String = "20") async throws -> [String: Any] {
        try await withReturningShows(offset: offset) { offset in
            var query = ["Limit": limit, "Fields": Self.homeFields, "LegacyNextUp": "true"]
            query["StartIndex"] = offset
            return try await items("/Shows/NextUp", query: query)
        }
    }

    /// The episodes that start a new season of a show the profile had
    /// finished, found as the Calendar finds them, by when each was added.
    private func returningShows() async throws -> [ReturningShow] {
        let page = try await items("/Shows/NextUp", query: [
            "Limit": "200", "Fields": "DateCreated", "EnableImages": "false", "LegacyNextUp": "true",
        ])
        let candidates = NextUpReturnPolicy.candidates(
            try Self.decode(page, as: NextUpReturnPolicy.Page.self).items, now: Date()
        )
        var lastWatched: [String: Date] = [:]
        for show in candidates {
            // The show's last played episode, or nothing if it can't be read.
            var query = CalendarStore.nativeHistoryQuery(.emby, page: 0)
            query["ParentId"] = show.seriesId
            query["Limit"] = "1"
            guard let data = await connection.optionalData("/Users/\(userID)/Items", query: query) else { continue }
            lastWatched[show.seriesId] = CalendarStore.nativeRecentWatches(data).first?.watchedAt
        }
        return NextUpReturnPolicy.returned(candidates, lastWatched: lastWatched)
    }

    /// `load`'s page of Next Up with returning shows first. The search for
    /// them follows Home's first page in the background, for the next time.
    private func withReturningShows(
        offset: String?, afterStarted: Bool = false, _ load: (String?) async throws -> [String: Any]
    ) async throws -> [String: Any] {
        guard connection.identity != nil else { return try await load(offset) }
        let scope = storagePrefix
        let page = try await NextUpReturns.shared.page(
            scope: scope, offset: offset.flatMap { Int($0) } ?? 0, afterStarted: afterStarted,
            load: { try await load($0 == 0 ? offset : String($0)) },
            next: { series in
                try await items("/Shows/NextUp", query: [
                    "SeriesId": series, "Limit": "1", "Fields": Self.homeFields, "LegacyNextUp": "true",
                ])
            }
        )
        if offset == nil, connection.sessionOverride == nil {
            let adapter = self
            Task(priority: .utility) {
                await NextUpReturns.shared.refreshIfDue(scope) { try await adapter.returningShows() }
            }
        }
        return page
    }

    func homePage(id: String, offset: String, limit: String) async throws -> [String: Any] {
        if Self.usesServerHomeSections(version: try await serverVersion()) {
            var sectionID = id
            // The merged Continue Watching and Next Up row asks for its
            // second half by type: the server's own Next Up section, or the
            // Next Up Home supplies when the server has none.
            if id == "continue_watching" || id == "next_up" {
                guard let found = try await serverSectionID(ofType: id) else {
                    if id == "next_up" { return try await nextUp(offset: offset, limit: limit) }
                    return ["items": [], "total": 0]
                }
                sectionID = found
            }
            let path = try "/Users/\(userID)/Sections/\(EmbyConnection.id(sectionID))/Items"
            let load: (String?) async throws -> [String: Any] = { start in
                try await items(path, query: ["StartIndex": start ?? "0", "Limit": limit, "Fields": Self.homeFields])
            }
            let isNextUp: Bool
            if id == "next_up" {
                isNextUp = true
            } else {
                isNextUp = await NextUpReturns.shared.isNextUpSection(sectionID, for: storagePrefix)
            }
            return isNextUp ? try await withReturningShows(offset: offset, load) : try await load(offset)
        }
        switch id {
        case "continue_watching":
            return try await resume(types: legacyHomeTypes(), offset: offset, limit: limit)
        case "next_up":
            return try await nextUp(offset: offset, limit: limit)
        case "collections":
            return try await collections(offset: offset, limit: limit)
        case "latestmoviereleases":
            return try await recentMovieReleases(offset: offset, limit: limit)
        default:
            throw EmbyError.unsupportedFeature
        }
    }

    /// The ID of the server Home section Vivid shows as `type`
    /// (`continue_watching` or `next_up`), if the user's Home has one.
    private func serverSectionID(ofType type: String) async throws -> String? {
        let response = try await connection.request("GET", "/Users/\(userID)/HomeSections", query: ["displayMode": Self.homeDisplayMode])
        guard let definitions = response as? [[String: Any]] else { throw EmbyError.invalidResponse }
        return definitions.first { homeSection($0, catalog: [:])["sectionType"] as? String == type }?["Id"] as? String
    }

    private func fetchHomeSections(_ requests: [HomeSectionRequest], serverMerges: Bool = false) async throws -> [[String: Any]] {
        guard let server = connection.identity?.account.serverId else {
            return try await loadHomeSections(requests, hidden: [], spotlight: nil, combine: false)
        }
        let hidden = await HomeSectionPreferences.hiddenSections(server: server, profile: userID)
        let combine = serverMerges ? false : await HomeSectionPreferences.combinesEmbyNextUp(server: server, profile: userID)
        #if os(iOS) || os(tvOS)
        let spotlight = await TVHomeSpotlightPreferences.savedRowIDs(server: server, profile: userID)
        #else
        let spotlight: [String]? = []
        #endif
        return try await loadHomeSections(requests, hidden: hidden, spotlight: spotlight, combine: combine)
    }

    /// Loads the needed rows, a few at a time, and returns every row in its
    /// original order. A row that wasn't loaded keeps its name and ID (so
    /// Settings can turn it back on) with no count. So does a row the server
    /// answers with an error, unless `HomeRowRecovery` says the failure fails
    /// Home. `shown` is the rows Home has shown before; nil reads them.
    func loadHomeSections(
        _ requests: [HomeSectionRequest], hidden: Set<String>, spotlight: [String]?, combine: Bool,
        shown: HomeRowRecovery.ShownRows? = nil
    ) async throws -> [[String: Any]] {
        var planned = requests
        var suppliedNextUp: Int?
        if combine, !planned.contains(where: { $0.section["sectionType"] as? String == "next_up" }) {
            suppliedNextUp = planned.count
            planned.append(HomeSectionRequest(section: section("next_up", String(localized: "Next Up"), [:])) {
                // Keeps the combined row's rule that a failed Next Up is skipped.
                let rows = try await supplyingCombinedNextUp([], enabled: true)
                return ["items": rows.first?["items"] ?? [], "total": rows.first?["totalCount"] ?? 0]
            })
        }
        let sections = planned.map(\.section)
        let required = Self.requiredHomeSectionIDs(sections, hidden: hidden, spotlight: spotlight, combine: combine)
        try Task.checkCancellation()

        func loads(where isWanted: (String) -> Bool) -> [HomeRowLoad] {
            planned.enumerated().compactMap { index, request in
                guard let id = request.section["id"] as? String, isWanted(id) else { return nil }
                return HomeRowLoad(index: index, load: request.load)
            }
        }
        var results = await Self.load(loads(where: required.contains))
        try Task.checkCancellation()
        // None of the chosen Spotlight rows is listed here, so the first rows
        // with items fill in. Hidden ones help only when too few others can.
        if let spotlight, !spotlight.isEmpty,
           Self.chosenHomeSectionIDs(sections, spotlight: spotlight, combine: combine).isEmpty,
           !Self.fillsSpotlight(results, sections: sections, combine: combine) {
            let hiddenRows = await Self.load(loads { !required.contains($0) })
            results.merge(hiddenRows) { first, _ in first }
            try Task.checkCancellation()
        }

        let failures = planned.enumerated().compactMap { index, request -> HomeRowRecovery.Failure? in
            guard case .failure(let error)? = results[index] else { return nil }
            return HomeRowRecovery.Failure(
                id: request.section["id"] as? String ?? "",
                sectionType: request.section["sectionType"] as? String ?? "",
                error: error
            )
        }
        let scope = storagePrefix
        if !failures.isEmpty {
            // The supplied Next Up skips its own failure, so it can't count
            // towards every row having failed.
            let supplied = suppliedNextUp.map { results[$0] != nil } ?? false
            let shownRows: HomeRowRecovery.ShownRows
            if let shown { shownRows = shown } else { shownRows = await HomeRowRecovery.shownRows(scope: scope) }
            if let failure = HomeRowRecovery.homeFailure(
                in: failures, rowsLoaded: results.count - (supplied ? 1 : 0), shown: shownRows
            ) { throw failure }
            HomeRowRecovery.noteLeftEmpty(failures)
        }

        return planned.enumerated().map { index, request in
            var row = request.section
            if case .success(let catalog)? = results[index] {
                row["items"] = catalog["items"] ?? []
                row["totalCount"] = catalog["total"]
                if let items = row["items"] as? [Any], !items.isEmpty {
                    HomeRowMemory.shared.remember(
                        id: row["id"] as? String ?? "", sectionType: row["sectionType"] as? String ?? "", scope: scope
                    )
                }
            } else {
                // A row that was skipped, or that failed, has an unknown
                // count, not zero.
                row.removeValue(forKey: "totalCount")
            }
            return row
        }
    }

    /// Whether these rows give Spotlight its three sources. True as well once
    /// a failure is going to fail Home, when asking for more is no use.
    private static func fillsSpotlight(
        _ results: [Int: Result<[String: Any], Error>], sections: [[String: Any]], combine: Bool
    ) -> Bool {
        var sources = Set<String>()
        for (index, result) in results {
            switch result {
            case .failure(let error):
                if HomeRowRecovery.failsHome(error) { return true }
            case .success(let catalog):
                guard (catalog["items"] as? [Any])?.isEmpty == false else { continue }
                let type = sections[index]["sectionType"] as? String ?? ""
                let isCombined = combine && (type == "continue_watching" || type == "next_up")
                sources.insert(isCombined ? "continue_watching" : sections[index]["id"] as? String ?? "")
            }
        }
        return sources.count >= 3
    }

    /// Runs the loads, at most `homeRowConcurrency` at once, and files each
    /// result under its row's index. The index travels in a named struct:
    /// optimised builds once lost it when it was returned in a tuple, filing
    /// every result under the first row.
    private static func load(_ loads: [HomeRowLoad]) async -> [Int: Result<[String: Any], Error>] {
        var results: [Int: Result<[String: Any], Error>] = [:]
        await withTaskGroup(of: HomeRowResult.self) { group in
            var pending = loads[...]
            func startNext() {
                guard let row = pending.popFirst() else { return }
                group.addTask {
                    do { return HomeRowResult(index: row.index, result: .success(try await row.load())) }
                    catch { return HomeRowResult(index: row.index, result: .failure(error)) }
                }
            }
            for _ in 0..<homeRowConcurrency { startNext() }
            while let finished = await group.next() {
                results[finished.index] = finished.result
                startNext()
            }
        }
        return results
    }

    /// Adds a Next Up row when combining is on and there isn't one. A failed
    /// Next Up is left out, unless the failure is a cancellation, a changed
    /// sign-in or an expired session.
    func supplyingCombinedNextUp(_ sections: [[String: Any]], enabled: Bool) async throws -> [[String: Any]] {
        guard enabled, !sections.contains(where: { $0["sectionType"] as? String == "next_up" }) else { return sections }
        do {
            return sections + [section("next_up", String(localized: "Next Up"), try await nextUp())]
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            if case HTTPError.requestIdentityChanged = error { throw error }
            if case EmbyError.signInRequired = error { throw error }
            if case EmbyError.accountRestricted = error { throw error }
            return sections
        }
    }

    /// A server Home section as a Vivid row, with resume and Next Up
    /// sections given Vivid's own types.
    func homeSection(_ definition: [String: Any], catalog: [String: Any]) -> [String: Any] {
        let rawType = definition["SectionType"] as? String ?? ""
        var result = section(definition["Id"] as? String ?? "", definition["Name"] as? String ?? "", catalog)
        switch rawType.lowercased().replacingOccurrences(of: "_", with: "") {
        case "resume", "resumemedia", "continuewatching": result["sectionType"] = "continue_watching"
        case "nextup": result["sectionType"] = "next_up"
        default: result["sectionType"] = rawType
        }
        return result
    }

    func section(_ id: String, _ title: String, _ catalog: [String: Any], featured: Bool = false) -> [String: Any] {
        [
            "id": id,
            "sectionType": id,
            "title": title,
            "featured": featured,
            "items": catalog["items"] ?? [],
            "totalCount": catalog["total"] ?? 0,
        ]
    }
}
