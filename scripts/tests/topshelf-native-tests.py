#!/usr/bin/env python3
"""Exercise the production Top Shelf clients and layout without an Apple TV or account."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
swift = r'''
import Foundation

final class Stub: URLProtocol {
    static var handler: ((URLRequest) -> (Int, [String:Any]))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, object) = Self.handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
final class Requests: @unchecked Sendable {
    let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String) { lock.lock(); defer { lock.unlock() }; paths.append(path) }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return paths }
}
@main struct Check {
    static func main() async throws {
        let account: [String: Any] = ["id":"saved", "serverID":"server", "requiresLogin":false]
        let other: [String: Any] = ["id":"other", "serverID":"elsewhere", "requiresLogin":true, "pinEnabled":true]
        func saved(_ rows: [[String:Any]], active: String? = "saved", server: String = "server", pin: Bool = false) -> TopShelfAccess.Refusal? {
            TopShelfAccess.savedProfileRefusal(accountsData:try! JSONSerialization.data(withJSONObject:rows),
                activeAccountID:active, serverID:server, hasStoredPIN:{_ in pin})
        }
        assert(saved([account]) == nil)
        // Other saved profiles don't matter, whatever state they're in.
        assert(saved([other, account, account.merging(["id":"third"]) {_,v in v}]) == nil)
        assert(saved([account.merging(["name":"ignored", "extra":["nested":1]]) {_,v in v}]) == nil)
        assert(saved([]) == .savedProfileMissing)
        assert(saved([account], active:"missing") == .savedProfileMissing)
        assert(saved([account], active:nil) == .savedProfileMissing)
        assert(saved([account], server:"other") == .savedProfileMissing)
        assert(saved([account.merging(["requiresLogin":true]) {_,v in v}]) == .savedProfileSignedOut)
        assert(saved([account], pin:true) == .savedProfileLocked)
        assert(saved([account.merging(["pinEnabled":true]) {_,v in v}]) == .savedProfileLocked)
        assert(saved([account.merging(["pinEnabled":false]) {_,v in v}]) == nil)
        for data in [nil, Data("invalid".utf8)] {
            assert(TopShelfAccess.savedProfileRefusal(accountsData:data, activeAccountID:"saved", serverID:"server",
                hasStoredPIN:{_ in false}) == .savedProfileMissing)
        }

        let records = try JSONSerialization.data(withJSONObject:["server":
            ["accountEpoch":"epoch", "profileIDs":["one","two","three"], "lockedProfileIDs":["two"]]])
        func viewing(_ data: Data?, server: String = "server", profile: String = "one", epoch: String? = "epoch") -> TopShelfAccess.Refusal? {
            TopShelfAccess.viewingProfileRefusal(recordsData:data, serverID:server, profileID:profile, accountEpoch:epoch)
        }
        // Any number of viewing profiles is fine, as long as this one has no PIN.
        assert(viewing(records) == nil && viewing(records, profile:"three") == nil)
        assert(viewing(records, profile:"two") == .viewingProfileLocked)
        assert(viewing(records, profile:"unknown") == .viewingProfilesUnknown)
        assert(viewing(records, server:"other") == .viewingProfilesUnknown)
        assert(viewing(records, epoch:"newer") == .viewingProfilesUnknown)
        assert(viewing(records, epoch:nil) == .viewingProfilesUnknown)
        assert(viewing(nil) == .viewingProfilesUnknown)
        assert(viewing(Data("invalid".utf8)) == .viewingProfilesUnknown)
        // Emby and Jellyfin have no Silo viewing profiles to check.
        assert(TopShelfAccess.isNativeServer("emby:one") && TopShelfAccess.isNativeServer("jellyfin:one"))
        assert(!TopShelfAccess.isNativeServer("server"))
        assert(viewing(nil, server:"emby:one", epoch:nil) == nil && viewing(nil, server:"jellyfin:one", epoch:nil) == nil)
        for count in 0...9 { assert(AccountLimitCheck(accounts:Array(repeating:0,count:count)).canAddAccount == (count < 8)) }
        print("PASS saved profiles (several allowed, missing, other server, signed out, PINs, corrupt data), viewing profiles and eight-profile capacity")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let episode: [String:Any] = ["Id":"episode-version", "Type":"Episode", "Name":"Episode",
            "SeriesId":"series", "SeriesName":"Show", "ParentIndexNumber":2, "IndexNumber":3,
            "RunTimeTicks":20_000_000_000, "UserData":["PlaybackPositionTicks":5_000_000_000],
            "ImageTags":["Primary":"still"], "SeriesPrimaryImageTag":"poster", "Overview":"  What happens.\n",
            "ParentBackdropItemId":"series", "ParentBackdropImageTags":["wide"]]
        for provider in [TopShelfNativeClient.Provider.emby, .jellyfin] {
            let client = TopShelfNativeClient(provider:provider, serverURL:"https://media.example.test/base",
                userID:"user-one", token:"test-token", session:session)
            let requests = Requests()
            Stub.handler = { request in
                let url = request.url!
                requests.add(url.path)
                let q = URLComponents(url:url, resolvingAgainstBaseURL:false)!.queryItems!
                assert(q.first { $0.name == "UserId" }?.value == "user-one")
                assert(q.first { $0.name == "EnableUserData" }?.value == "true")
                assert(q.first { $0.name == "Limit" }?.value == "12")
                assert(q.first { $0.name == "Fields" }?.value == "Overview")
                assert(!url.absoluteString.contains("test-token"))
                assert(request.value(forHTTPHeaderField:"X-Profile-Token") == nil)
                if provider == .emby {
                    assert(url.path.hasPrefix("/base/emby/"))
                    assert(request.value(forHTTPHeaderField:"X-Emby-Token") == "test-token")
                    assert(request.value(forHTTPHeaderField:"Authorization") == nil)
                    if url.path.hasSuffix("/NextUp") { assert(q.first { $0.name == "LegacyNextUp" }?.value == "true") }
                    else { assert(q.first { $0.name == "IncludeNextUp" }?.value == "false") }
                } else {
                    assert(!url.path.contains("/emby/"))
                    assert(request.value(forHTTPHeaderField:"Authorization")?.hasPrefix("MediaBrowser ") == true)
                    assert(request.value(forHTTPHeaderField:"X-Emby-Token") == nil)
                    if url.path.hasSuffix("/NextUp") { assert(q.first { $0.name == "EnableResumable" }?.value == "false") }
                    assert(q.first { $0.name == "EnableTotalRecordCount" }?.value == "false")
                }
                return (200,["Items":[episode]])
            }
            let feed = try await client.fetchHomeSections()
            assert(feed.resume.count == 1 && feed.upNext.count == 1)
            assert(requests.snapshot().count == 2)
            let entry = feed.resume[0]
            assert(entry.id == "episode-version" && entry.kind == .episode && entry.title == "Episode")
            assert(entry.seriesID == "series" && entry.seriesTitle == "Show" && entry.season == 2 && entry.episode == 3)
            assert(entry.progress == 0.25)
            assert(feed.upNext[0] == entry)
            assert(entry.remainingSeconds == 1500 && entry.durationSeconds == 2000 && entry.summary == "What happens.")
            // One picture at the two sizes tvOS asks for: 1x for an Apple TV HD, 2x for a 4K.
            func parts(_ url: URL) -> (path: String, width: String?, tag: String?) {
                let q = URLComponents(url:url, resolvingAgainstBaseURL:false)!.queryItems!
                return (url.path, q.first { $0.name == "maxWidth" }?.value, q.first { $0.name == "tag" }?.value)
            }
            let poster = (parts(entry.poster!.standard), parts(entry.poster!.large))
            assert(poster.0.path.hasSuffix("/Items/series/Images/Primary") && poster.1.path == poster.0.path)
            assert(poster.0.width == "404" && poster.1.width == "808" && poster.0.tag == "poster" && poster.1.tag == "poster")
            // An episode's background is its series', full screen at each scale.
            let backdrop = (parts(entry.backdrop!.standard), parts(entry.backdrop!.large))
            assert(backdrop.0.path.hasSuffix("/Items/series/Images/Backdrop") && backdrop.1.path == backdrop.0.path)
            assert(backdrop.0.width == "1920" && backdrop.1.width == "3840" && backdrop.0.tag == "wide" && backdrop.1.tag == "wide")
            for url in [entry.poster!.standard, entry.poster!.large, entry.backdrop!.standard, entry.backdrop!.large] {
                assert(!url.absoluteString.contains("test-token"))
            }
            // Without a series background the episode's own still is wide enough; its own background wins over both.
            var plain = episode
            plain["ParentBackdropItemId"] = nil; plain["ParentBackdropImageTags"] = nil
            let still = parts(try client.item(plain).backdrop!.standard)
            assert(still.path.hasSuffix("/Items/episode-version/Images/Primary") && still.tag == "still" && still.width == "1920")
            let own = parts(try client.item(episode.merging(["BackdropImageTags":["mine"]]) {_,v in v}).backdrop!.large)
            assert(own.path.hasSuffix("/Items/episode-version/Images/Backdrop") && own.tag == "mine" && own.width == "3840")
            // A background is only used when the server names one. A film has no still to fall back on.
            // Nor does it take a parent's, which would be its collection's or library folder's.
            let boxed: [String:Any] = ["ParentBackdropItemId":"box", "ParentBackdropImageTags":["art"]]
            let none = try [["ImageTags":["Primary":"own"]], ["ParentBackdropItemId":"box"], boxed].map {
                try client.item(["Id":"film", "Type":"Movie", "Name":"Film"].merging($0) {_,v in v}).backdrop
            }
            assert(none == [nil, nil, nil])
            let filmOwn = try client.item(boxed.merging(["Id":"film", "Type":"Movie", "Name":"Film", "BackdropImageTags":["mine"]]) {_,v in v})
            assert(parts(filmOwn.backdrop!.standard).path.hasSuffix("/Items/film/Images/Backdrop"))
            let unstarted = try client.item(["Id":"film", "Type":"Movie", "Name":"Film", "RunTimeTicks":20_000_000_000, "Overview":" \n"])
            assert(unstarted.remainingSeconds == nil && unstarted.durationSeconds == 2000 && unstarted.summary == nil)
            do { _ = try client.item(["Id":"../invalid", "Name":"Bad"]); fatalError("Invalid ID accepted") }
            catch TopShelfNativeClient.Failure.invalidItem {}
            print("PASS", provider, "native routes, auth, both rows, exact episode, progress, time left, summary, sized series poster and backdrop")
        }
        let jellyfin = TopShelfNativeClient(provider:.jellyfin,serverURL:"https://media.example.test/base",userID:"user-one",token:"test-token",session:session)
        let legacyRequests = Requests()
        Stub.handler = { request in
            legacyRequests.add(request.url!.path)
            if request.url!.path == "/base/UserItems/Resume" { return (404,[:]) }
            return (200,["Items":[]])
        }
        let legacy = try await jellyfin.fetchHomeSections()
        assert(legacy.isEmpty)
        assert(legacyRequests.snapshot().contains("/base/Users/user-one/Items/Resume"))
        let failedRequests = Requests()
        Stub.handler = { request in failedRequests.add(request.url!.path); return (401,[:]) }
        do { _ = try await jellyfin.fetchHomeSections(); fatalError("Unauthorised response accepted") }
        catch TopShelfNativeClient.Failure.status(let code) { assert(code == 401) }
        assert(!failedRequests.snapshot().contains { $0.contains("/Users/") })
        // A film keeps its own poster, and rows keep the server's order, including entries never played.
        func film(_ id: String, watched: String?) -> [String:Any] {
            var data: [String:Any] = ["PlaybackPositionTicks":30_000_000_000]
            if let watched { data["LastPlayedDate"] = watched }
            return ["Id":id, "Type":"Movie", "Name":id, "RunTimeTicks":20_000_000_000, "UserData":data, "ImageTags":["Primary":"own"]]
        }
        Stub.handler = { _ in (200,["Items":[film("never",watched:nil), film("older",watched:"2026-01-01T00:00:00Z"),
            film("newer",watched:"2026-02-01T00:00:00Z"), film("never-too",watched:nil), ["Id":"trailer", "Type":"Trailer", "Name":"Trailer"]]]) }
        let films = try await jellyfin.fetchHomeSections().resume
        assert(films.map(\.id) == ["never", "older", "newer", "never-too", "trailer"])
        assert(films[2].kind == .movie && films[2].progress == 1 && films[4].kind == .other && films[4].progress == nil)
        assert(films[2].poster!.large.path.hasSuffix("/Items/newer/Images/Primary") && films[2].poster!.large.query!.contains("tag=own"))
        // Past the end there is nothing left to count, and nothing without a length.
        assert(films[2].remainingSeconds == nil && films[4].remainingSeconds == nil && films[4].durationSeconds == nil)
        assert(ShelfEntry.remaining(positionSeconds:0, durationSeconds:10) == nil && ShelfEntry.remaining(positionSeconds:10, durationSeconds:10) == nil)
        assert(ShelfEntry.remaining(positionSeconds:4, durationSeconds:10) == 6 && ShelfEntry.remaining(positionSeconds:.nan, durationSeconds:10) == nil)
        assert(ShelfEntry.progress(positionSeconds:10, durationSeconds:0) == nil && ShelfEntry.progress(positionSeconds:nil, durationSeconds:10) == nil)
        let emby = TopShelfNativeClient(provider:.emby,serverURL:"https://media.example.test/base/emby/",userID:"one",token:"secret")
        let embyURL = try emby.url("/Shows/NextUp",query:[:])
        assert(embyURL.path == "/base/emby/Shows/NextUp")
        print("PASS Jellyfin legacy fallback, empty rows, no auth fallback, server order, Emby base path")

        // The layout: a carousel of backgrounds when there are any, and the poster rows otherwise.
        let strings = ShelfStrings(bundle:.main, locale:Locale(identifier:"en_US"))
        let wide = ShelfArtwork(standard:URL(string:"https://media.example.test/wide-1x")!, large:URL(string:"https://media.example.test/wide-2x")!)
        let tall = ShelfArtwork(URL(string:"https://media.example.test/poster")!)
        func entry(_ id: String, kind: ShelfEntry.Kind = .movie, remaining: Double? = nil, backdrop: ShelfArtwork? = wide) -> ShelfEntry {
            ShelfEntry(id:id, kind:kind, title:"Title " + id, seriesID:kind == .episode ? "series" : nil,
                seriesTitle:kind == .episode ? "Show" : nil, season:kind == .episode ? 2 : nil, episode:kind == .episode ? 3 : nil,
                progress:remaining == nil ? nil : 0.5, remainingSeconds:remaining, durationSeconds:3000, summary:"About " + id,
                poster:tall, backdrop:backdrop)
        }
        let mixed = ShelfFeed(resume:[entry("a", remaining:1500), entry("no art", backdrop:nil), entry("b/c", kind:.episode), entry("")],
            upNext:[entry("a"), entry("d", kind:.episode, remaining:60)])
        guard case .carousel(let slides)? = ShelfPlan(feed:mixed, strings:strings) else { fatalError("Expected a carousel") }
        // Continue Watching first, each ID once, and nothing without a background or a link.
        assert(slides.map(\.id) == ["a", "b/c", "d"])
        assert(slides[0].context == "Continue Watching · 25 min left" && slides[1].context == "Continue Watching" && slides[2].context == "Next Up")
        assert(slides[0].title == "Title a" && slides[1].title == "Show · S2E3" && slides[0].summary == "About a")
        assert(slides.allSatisfy { $0.artwork == wide && $0.progress == nil && $0.durationSeconds == 3000 })
        assert(slides[0].open.absoluteString == "vivid://item/a" && slides[0].play.absoluteString == "vivid://play/a")
        // An ID stays one path segment, so the app reads it back whole.
        assert(slides[1].open.absoluteString == "vivid://item/b%2Fc" && slides[1].play.absoluteString == "vivid://play/b%2Fc")
        let many = ShelfFeed(resume:(1...8).map { entry("r\($0)") }, upNext:(1...8).map { entry("n\($0)") })
        guard case .carousel(let capped)? = ShelfPlan(feed:many, strings:strings) else { fatalError("Expected a carousel") }
        assert(capped.count == ShelfPlan.carouselLimit && capped.map(\.id) == (1...8).map { "r\($0)" } + ["n1", "n2"])
        // No backgrounds at all: the poster rows, as before, with their progress bars.
        let bare = ShelfFeed(resume:[entry("a", remaining:1500, backdrop:nil), entry("", backdrop:nil)], upNext:[entry("a", backdrop:nil), entry("d", backdrop:nil)])
        guard case .posters(let resume, let upNext)? = ShelfPlan(feed:bare, strings:strings) else { fatalError("Expected poster rows") }
        assert(resume.map(\.id) == ["a"] && upNext.map(\.id) == ["a", "d"])
        assert(resume[0].artwork == tall && resume[0].progress == 0.5 && resume[0].context == nil && upNext[1].progress == nil)
        assert(resume[0].open.absoluteString == "vivid://item/a" && resume[0].play.absoluteString == "vivid://play/a")
        assert(ShelfPlan(feed:ShelfFeed(resume:[], upNext:[]), strings:strings) == nil)
        assert(ShelfPlan(feed:ShelfFeed(resume:[entry("")], upNext:[]), strings:strings) == nil)
        // Time left rounds up to the minute and is never "0 min".
        assert(strings.time(59) == "1 min" && strings.time(1500) == "25 min" && strings.time(3900) == "1 hr, 5 min")
        assert(strings.time(0) == nil && strings.time(nil) == nil && strings.time(.infinity) == nil && strings.time(1e300) != nil)
        assert(strings.context(for:entry("x", remaining:0.4), inResume:true) == "Continue Watching · 1 min left")
        assert(strings.context(for:entry("x", remaining:1500), inResume:false) == "Next Up")
        // Vivid's language with the Apple TV's region.
        let french = ShelfStrings.locale(speaking:"fr", region:Locale(identifier:"en_AU"))
        assert(french.language.languageCode?.identifier == "fr" && french.region?.identifier == "AU")
        assert(ShelfStrings.locale(speaking:nil, region:Locale(identifier:"en_AU")).identifier == "en_AU")
        // Other languages put a non-breaking space before the unit.
        func plain(_ text: String?) -> String? { text?.replacingOccurrences(of:"\u{A0}", with:" ").replacingOccurrences(of:"\u{202F}", with:" ") }
        // The exact wording is the system's, so only its language is checked.
        assert(plain(ShelfStrings(bundle:.main, locale:french).time(3900))?.hasPrefix("1 h") == true)
        assert(plain(ShelfStrings(bundle:.main, locale:Locale(identifier:"de_DE")).time(1500))?.hasPrefix("25 Min") == true)

        // Silo's Home rows: the new fields are read leniently, like the rest.
        let home = try JSONDecoder().decode(SiloHomePayload.self, from:JSONSerialization.data(withJSONObject:["sections":[[
            "section_type":"continue_watching", "items":[
                ["content_id":"e1", "type":"episode", "title":"One", "series_id":"s1", "overview":"Plot",
                 "backdrop_url":"/still.jpg", "series_backdrop_url":"/series.jpg"],
                ["content_id":"e2", "type":"episode", "title":"Two", "series_id":"s2", "backdrop_url":"/still2.jpg", "series_backdrop_url":""],
                ["content_id":"m1", "type":"movie", "title":"Film", "backdrop_url":"/film.jpg", "series_backdrop_url":"/ignored.jpg", "overview":7],
                ["content_id":"m2", "type":"movie", "title":"Bare"]]]]]))
        let rows = home.sections[0].items
        assert(rows.count == 4 && home.sections[0].droppedItems == 0)
        // An episode starts from its series background, then its still; a film only ever uses its own.
        assert(rows.map(\.wideArtworkURL) == ["/series.jpg", "/still2.jpg", "/film.jpg", nil])
        assert(rows.map(\.overview) == ["Plot", nil, nil, nil])
        // The series lookup then replaces an episode's poster and background, and leaves films alone.
        let looked = ["series":SiloSeriesArtwork(poster:tall, backdrop:wide), "empty":SiloSeriesArtwork(poster:nil, backdrop:nil)]
        let stillOnly = ShelfArtwork(URL(string:"https://media.example.test/still")!)
        var show = entry("e", kind:.episode, backdrop:stillOnly)
        show.poster = stillOnly
        assert(show.withSeriesArtwork(from:looked).backdrop == wide && show.withSeriesArtwork(from:looked).poster == tall)
        assert(show.withSeriesArtwork(from:[:]) == show && show.withSeriesArtwork(from:["series":looked["empty"]!]) == show)
        assert(entry("f", backdrop:stillOnly).withSeriesArtwork(from:looked).backdrop == stillOnly)
        let item = try JSONDecoder().decode(SiloItemPayload.self, from:Data(#"{"poster_url":"/p.jpg","backdrop_url":["odd"]}"#.utf8))
        assert(item.posterURL == "/p.jpg" && item.backdropURL == nil)
        print("PASS Silo row and series artwork: series background first, still as fallback, films keep their own")
        print("PASS carousel order, limit, one of each, context and time left, deep links, poster fallback, empty shelf")
    }
}
'''
# Keep generated compilation products scoped and automatically disposable.
with tempfile.TemporaryDirectory(prefix='vivid-topshelf-') as tmp:
    tmp = Path(tmp)
    test = tmp / 'Check.swift'
    test.write_text(swift)
    capacity = tmp / 'Capacity.swift'
    account_source = (root/'iosApp/iosApp/tvOS/Profiles/TVSavedAccountStore.swift').read_text()
    capacity_method = account_source.split('    var canAddAccount: Bool {',1)[1].split('    }',1)[0]
    capacity_limit = account_source.split('    static let maximumAccounts = ',1)[1].split('\n',1)[0]
    capacity.write_text('struct AccountLimitCheck { let accounts: [Int]\n static let maximumAccounts = ' + capacity_limit
                        + '\n var canAddAccount: Bool {' + capacity_method + '}\n}')
    binary = tmp / 'check'
    # ShelfStrings reads the chosen language from the App Group, which a Mac build has no use for.
    storage = tmp / 'SharedStorage.swift'
    storage.write_text('import Foundation\nenum SharedStorage { static let suite = UserDefaults.standard\n'
                       ' static let appLanguageKey = "vivid.appLanguage.v1" }\n')
    subprocess.run(['swiftc', '-parse-as-library', str(root/'iosApp/TopShelf/ShelfFeed.swift'),
                    str(root/'iosApp/TopShelf/ShelfPlan.swift'), str(root/'iosApp/TopShelf/ShelfStrings.swift'), str(storage),
                    str(root/'iosApp/TopShelf/SiloShelfPayloads.swift'),
                    str(root/'iosApp/TopShelf/TopShelfNativeClient.swift'),
                    str(root/'iosApp/iosApp/Shared/TopShelfAccess.swift'), str(capacity), str(test), '-o',str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
