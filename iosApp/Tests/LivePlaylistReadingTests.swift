import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What Vivid makes of what people type and what services send.
final class LivePlaylistReadingTests: XCTestCase {
    private static let login = LivePlaylistLogin(server: URL(string: "http://tv.example:8080")!, username: "harbour", password: "tide-4417")

    // MARK: Logins

    private func logins(_ address: String, _ username: String = "harbour", _ password: String = "tide-4417") -> [String]? {
        try? XtreamLogin.logins(from: .init(address: address, username: username, password: password))
            .map { "\($0.server.absoluteString) \($0.username) \($0.password)" }
    }

    func testAddressesPeopleType() {
        let expected = [
            "tv.example": ["https://tv.example", "http://tv.example"],
            " TV.Example:8080/ \n": ["https://tv.example:8080", "http://tv.example:8080"],
            "http://tv.example:80": ["http://tv.example"],
            "HTTPS://tv.example:443/": ["https://tv.example"],
            "http://tv.example:8080/player_api.php": ["http://tv.example:8080"],
            "http://tv.example/some/path/": ["http://tv.example/some/path"],
            "http://tv.example/some%20path/get.php": ["http://tv.example/some%20path"],
            "http://10.0.0.5:25461": ["http://10.0.0.5:25461"],
            "http://[::1]:8080": ["http://[::1]:8080"],
        ]
        for (address, servers) in expected {
            XCTAssertEqual(logins(address), servers.map { $0 + " harbour tide-4417" }, address)
        }
        for address in ["", "  ", "ftp://tv.example", "two words", "http://", "http://tv.example:99999", "https:///path"] {
            XCTAssertNil(logins(address), address)
        }
        XCTAssertNil(logins("tv.example", "", "x"))
        XCTAssertNil(logins("tv.example", "x", " "))
    }

    /// Whole links, encoded and not, and links that hold the login elsewhere.
    func testLinksPeoplePaste() {
        let expected = [
            "http://tv.example:8080/get.php?username=harbour&password=tide-4417&type=m3u_plus&output=ts": "http://tv.example:8080 harbour tide-4417",
            "http://tv.example/tv/get.php?type=m3u&username=od%20d%2Buser%40home&password=p%40ss%2Fw%25rd%3F%26%3D%23%C3%A9%2B1": "http://tv.example/tv od d+user@home p@ss/w%rd?&=#é+1",
            // Nobody encoded these.
            "http://tv.example/get.php?username=a+b&password=p@ss#1%&type=m3u": "http://tv.example a+b p@ss#1%",
            "http://tv.example/get.php?username=a&password=x&y&type=m3u": "http://tv.example a x&y",
            "http://tv.example/get.php?username=a&password=x=/y": "http://tv.example a x=/y",
            "http://ann:s%3Aecret@tv.example:8080": "http://tv.example:8080 ann s:ecret",
            "http://tv.example:8080/live/ann/secret/1001.ts": "http://tv.example:8080 ann secret",
        ]
        for (link, login) in expected { XCTAssertEqual(logins(link, "", ""), [login], link) }
        // What was typed wins over what's in the link.
        XCTAssertEqual(logins("http://tv.example/get.php?username=a&password=b", "c", ""), ["http://tv.example c b"])
        XCTAssertNil(logins("http://tv.example/get.php?username=a", "", ""))

        let fields = XtreamLogin.fields(in: "tv.example:8080/get.php?username=ann&password=secret&type=m3u")
        XCTAssertEqual(fields, LivePlaylistForm(address: "tv.example:8080", username: "ann", password: "secret"))
        XCTAssertNil(XtreamLogin.fields(in: "http://tv.example:8080"))
        // The port is said for a reason, and https is tried first.
        let plain = try? XCTUnwrap(XtreamLogin.fields(in: "tv.example:80/get.php?username=ann&password=secret"))
        XCTAssertEqual(plain?.address, "tv.example:80")
        XCTAssertEqual(logins("tv.example:80", "ann", "secret"), ["https://tv.example:80 ann secret", "http://tv.example ann secret"])
        // A login that isn't all there is the same as none.
        for link in ["get.php?username=ann&password=", "get.php?username=&password=secret", "get.php?username=ann", "lists/uk.m3u"] {
            XCTAssertNil(XtreamLogin.fields(in: "http://tv.example/" + link), link)
            XCTAssertTrue(XtreamLogin.isListWithoutLogin("http://tv.example/" + link), link)
        }
        XCTAssertFalse(XtreamLogin.isListWithoutLogin("http://tv.example:8080"))
        // What's missing is blank, so nothing typed before stands in for it.
        XCTAssertEqual(XtreamLogin.partialFields(in: "http://tv.example/get.php?username=ann&password="), LivePlaylistForm(address: "http://tv.example", username: "ann"))
        XCTAssertEqual(XtreamLogin.partialFields(in: "tv.example:80/get.php?password=secret"), LivePlaylistForm(address: "tv.example:80", password: "secret"))
        XCTAssertEqual(XtreamLogin.partialFields(in: "https://:secret@tv.example/get.php"), LivePlaylistForm(address: "https://tv.example", password: "secret"))
        XCTAssertEqual(XtreamLogin.partialFields(in: "https://ann@tv.example/get.php"), LivePlaylistForm(address: "https://tv.example", username: "ann"))
        for whole in ["http://tv.example:8080", "http://tv.example/lists/uk.m3u", "http://tv.example/get.php?username=ann&password=secret"] {
            XCTAssertNil(XtreamLogin.partialFields(in: whole), whole)
        }
    }

    func testALoginSaysNothingWhenPrinted() {
        let form = LivePlaylistForm(address: "tv.example", username: "harbour", password: "tide-4417")
        for value in [Self.login, form] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), dumped, "\([value])"] {
                XCTAssertFalse(text.contains("tide") || text.contains("harbour") || text.contains("tv.example"), text)
            }
        }
    }

    // MARK: Requests

    /// The whole point: films and series can't be asked for.
    func testOnlyLiveCanBeAskedFor() throws {
        XCTAssertEqual(Set(XtreamClient.Action.allCases.map(\.rawValue)), ["get_live_categories", "get_live_streams", "get_short_epg"])
        let page = "http://tv.example/player_api.php?username=a&password=b"
        for action in ["", "&action=get_live_streams", "&action=get_live_categories", "&action=get_short_epg&stream_id=1&limit=4"] {
            XCTAssertTrue(XtreamClient.isAllowed(URL(string: page + action)!), action)
        }
        let refused = [
            page + "&action=get_vod_streams", page + "&action=get_vod_categories", page + "&action=get_vod_info&vod_id=1",
            page + "&action=get_series", page + "&action=get_series_info", page + "&action=get_series_categories", page + "&action=",
            page + "&action=get_live_streams&action=get_vod_streams", page + "&action=get_simple_data_table",
            "http://tv.example/get.php?username=a&password=b", "http://tv.example/panel_api.php?username=a&password=b",
            "http://tv.example/movie/a/b/1.mp4", "http://tv.example/series/a/b/1.mp4",
        ]
        for url in refused { XCTAssertFalse(XtreamClient.isAllowed(URL(string: url)!), url) }

        // The live channels' guide is the one other page, with the login and
        // nothing else.
        XCTAssertTrue(XtreamClient.isWholeGuide(URL(string: "http://tv.example/tv/xmltv.php?username=a&password=b")!))
        for url in refused + [page, "http://tv.example/xmltv.php", "http://tv.example/xmltv.php?username=a&password=b&action=get_vod_streams",
                              "http://tv.example/xmltv.php?username=a&password=b&type=m3u", "http://tv.example/movie/xmltv.php/1.mp4?username=a&password=b"] {
            XCTAssertFalse(XtreamClient.isWholeGuide(URL(string: url)!), url)
        }
        XCTAssertFalse(XtreamClient.isAllowed(URL(string: "http://tv.example/xmltv.php?username=a&password=b")!))

        let old = URL(string: page + "&action=get_live_streams")!
        XCTAssertTrue(XtreamClient.mayRedirect(from: old, to: URL(string: "https://b.example/x/player_api.php?username=a&password=b&action=get_live_streams")!))
        for new in [page + "&action=get_vod_streams", page, "http://tv.example/get.php?username=a&password=b", "http://tv.example/login"] {
            XCTAssertFalse(XtreamClient.mayRedirect(from: old, to: URL(string: new)!), new)
        }
        XCTAssertFalse(XtreamClient.mayRedirect(from: URL(string: "https://b.example/player_api.php")!, to: URL(string: "http://b.example/player_api.php")!))
    }

    /// Asked for over http and sent on to https, a request can't then be sent
    /// back to http: each step is judged from the one before it.
    func testARedirectNeverGoesBackToHTTP() async throws {
        let page = "tv.example/player_api.php?username=a&password=b"
        // Never started: it only says where the request began.
        let task = URLSession.shared.dataTask(with: URL(string: "http://" + page)!)
        defer { task.cancel() }
        func follows(from old: String, to new: String) async -> Bool {
            let response = HTTPURLResponse(url: URL(string: old)!, statusCode: 302, httpVersion: nil, headerFields: nil)!
            let request = URLRequest(url: URL(string: new)!)
            return await XtreamRedirects().urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: request) != nil
        }
        let up = await follows(from: "http://" + page, to: "https://" + page)
        let back = await follows(from: "https://" + page, to: "http://" + page)
        let across = await follows(from: "https://" + page, to: "https://b.example/player_api.php?username=a&password=b")
        XCTAssertTrue(up)
        XCTAssertFalse(back)
        XCTAssertTrue(across)

        // The whole guide keeps to the same rule.
        let asked = Asked()
        let client = XtreamClient(send: { _ in (Data(), 200) }, download: XMLTVDownloader(open: { request in
            asked.set(request)
            return .later
        }))
        _ = try await client.wholeGuide(Self.login)?(false, nil)
        let request = try XCTUnwrap(asked.request)
        let guide = "tv.example:8080/xmltv.php?username=harbour&password=tide-4417"
        XCTAssertTrue(request.allows(nil, request.url))
        XCTAssertTrue(request.follows(from: URL(string: "http://" + guide)!, to: URL(string: "https://" + guide)!))
        XCTAssertTrue(request.follows(from: URL(string: "https://" + guide)!, to: URL(string: "https://b.example/xmltv.php?username=harbour&password=tide-4417")!))
        XCTAssertFalse(request.follows(from: URL(string: "https://" + guide)!, to: URL(string: "http://" + guide)!))
        XCTAssertFalse(request.follows(from: URL(string: "http://" + guide)!, to: URL(string: "http://tv.example/get.php?username=harbour&password=tide-4417")!))

        // And so does an external guide, whose address can hold a login too.
        let external = XMLTVRequest(url: URL(string: "https://epg.example/guide.xml?key=tide-guide")!)
        XCTAssertTrue(external.follows(from: external.url, to: URL(string: "https://cdn.example/guide.xml.gz")!))
        XCTAssertTrue(external.follows(from: URL(string: "http://epg.example/guide.xml")!, to: URL(string: "http://cdn.example/guide.xml")!))
        XCTAssertFalse(external.follows(from: external.url, to: URL(string: "http://epg.example/guide.xml?key=tide-guide")!))
        XCTAssertFalse(external.follows(from: URL(string: "HTTPS://epg.example/guide.xml")!, to: URL(string: "http://cdn.example/guide.xml")!))
        XCTAssertFalse(external.follows(from: external.url, to: URL(string: "https://epg.example/list.m3u")!))
    }

    /// A certificate that isn't trusted is told apart from a service that
    /// doesn't answer on https, but only while there's another address to
    /// try: that one is plain http, and mustn't be sent the login.
    func testABadCertificateIsToldApart() async {
        func failure(_ code: URLError.Code, isQuick: Bool) async -> XtreamClient.Failure? {
            let client = XtreamClient(send: { _ in throw URLError(code) }, wait: { _ in })
            do { _ = try await client.account(Self.login, isQuick: isQuick) } catch { return error as? XtreamClient.Failure }
            return nil
        }
        for code in [URLError.Code.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid] {
            let quick = await failure(code, isQuick: true), last = await failure(code, isQuick: false)
            XCTAssertEqual(quick, .untrusted)
            XCTAssertEqual(last, .unreachable)
        }
        // Not speaking https at all is what plain http is tried for.
        for code in [URLError.Code.secureConnectionFailed, .cannotConnectToHost, .timedOut] {
            let quick = await failure(code, isQuick: true)
            XCTAssertEqual(quick, .unreachable)
        }
    }

    func testOddPasswordsSurviveTheTrip() throws {
        let password = "p@ss/w%rd?&=#é+1"
        let login = LivePlaylistLogin(server: URL(string: "http://tv.example/tv")!, username: "od d+user", password: password)
        let request = try XCTUnwrap(XtreamClient.request(.guide, login, [("stream_id", "7")])?.url)
        XCTAssertTrue(XtreamClient.isAllowed(request))
        XCTAssertFalse(request.absoluteString.contains("+"), "A plus would reach the service as a space")
        let items = URLComponents(url: request, resolvingAgainstBaseURL: true)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "password" }?.value, password)

        let streams = XtreamClient.streams(login, streamID: 7, formats: ["m3u8", "ts", "rtmp"]).map(\.absoluteString)
        XCTAssertEqual(streams, ["ts", "m3u8"].map { "http://tv.example/tv/live/od%20d%2Buser/p%40ss%2Fw%25rd%3F%26%3D%23%C3%A9%2B1/7.\($0)" })
        XCTAssertEqual(XtreamClient.streams(login, streamID: 7, formats: ["m3u8"]).map(\.pathExtension), ["m3u8"])
        XCTAssertEqual(XtreamClient.streams(login, streamID: 7, formats: []).map(\.pathExtension), ["ts", "m3u8"])
    }

    /// An error never carries the address, which has the password in it.
    func testErrorsSayNothing() async {
        let url = URL(string: "http://tv.example/player_api.php?password=tide-4417")!
        let client = XtreamClient(send: { _ in throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url]) }, wait: { _ in })
        do {
            _ = try await client.channels(Self.login)
            XCTFail("It should have thrown")
        } catch {
            XCTAssertEqual(error as? XtreamClient.Failure, .unreachable)
            XCTAssertFalse(String(reflecting: error as NSError).contains("tide"))
        }
    }

    func testABusyServiceIsTriedAgain() async throws {
        let service = StandInXtream()
        service.statuses = [458, 429]
        let client = service.client
        let channels = try await client.channels(Self.login)
        XCTAssertFalse(channels.isEmpty)
        XCTAssertEqual(service.requests.count, 3)
        // The guide isn't: its rows wait their turn instead.
        service.statuses = [503]
        do {
            _ = try await client.guide(Self.login, streamID: 1, limit: 4)
            XCTFail("It should have thrown")
        } catch { XCTAssertEqual(error as? XtreamClient.Failure, .refused) }
        XCTAssertEqual(service.requests.count, 4)
    }

    // MARK: Replies

    func testAccounts() throws {
        func account(_ json: String) throws -> XtreamAccount { try XtreamReply.account(Data(json.utf8)) }
        let good = try account(#"{"user_info":{"auth":"1","status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["M3U8","ts",null]}}"#)
        XCTAssertEqual(good, XtreamAccount(isActive: true, expires: Date(timeIntervalSince1970: 1_900_000_000), maxConnections: 1, formats: ["m3u8", "ts"]))
        // Never runs out, no limit given, formats as an object.
        let loose = try account(#"{"user_info":{"auth":1,"exp_date":null,"max_connections":0,"allowed_output_formats":{"1":"ts","0":"m3u8"}},"server_info":[]}"#)
        XCTAssertEqual(loose, XtreamAccount(formats: ["m3u8", "ts"]))
        // Padded, either would be lost as a way to play.
        let padded = try account(#"{"user_info":{"auth":1,"allowed_output_formats":["ts"," M3U8\n","  ",""]}}"#)
        XCTAssertEqual(padded.formats, ["ts", "m3u8"])
        XCTAssertEqual(XtreamClient.streams(Self.login, streamID: 7, formats: padded.formats).map(\.pathExtension), ["ts", "m3u8"])
        XCTAssertFalse(try account(#"{"user_info":{"auth":1,"status":"Expired"}}"#).isActive)
        XCTAssertFalse(try account(#"{"user_info":{"auth":1,"status":"Banned"}}"#).isActive)
        XCTAssertFalse(try account(#"{"user_info":{"auth":1,"exp_date":1000}}"#).isActive)
        for wrong in [#"{"user_info":{"auth":0}}"#, #"{"user_info":{"auth":false,"status":"Active"}}"#, #"{"user_info":[]}"#, #"{"user_info":{}}"#] {
            XCTAssertThrowsError(try account(wrong), wrong) { XCTAssertEqual($0 as? XtreamClient.Failure, .wrongLogin) }
        }
        for other in ["", "<html>Welcome {}</html>", "[]", "null", #"{"error":"x"}"#] {
            XCTAssertThrowsError(try account(other), other) { XCTAssertEqual($0 as? XtreamClient.Failure, .notXtream) }
        }
        // Padded, which mustn't hide what they say.
        XCTAssertFalse(try account(#"{"user_info":{"auth":1,"status":" Expired\n","exp_date":"1900000000"}}"#).isActive)
        XCTAssertTrue(try account(#"{"user_info":{"auth":" 1 ","status":" Active "}}"#).isActive)
        for wrong in [#"{"user_info":{"auth":" 0 "}}"#, #"{"user_info":{"auth":"false ","status":"Active"}}"#, #"{"user_info":{"auth":"  "}}"#] {
            XCTAssertThrowsError(try account(wrong), wrong) { XCTAssertEqual($0 as? XtreamClient.Failure, .wrongLogin) }
        }
    }

    /// A stream ID that isn't a whole number is no channel. Rounded, it
    /// would take the place of the channel that really has that number.
    func testAChannelsNumberIsNeverRounded() throws {
        let json = ##"""
        [{"stream_id":1.6,"name":"Nearly two"}, {"stream_id":"2.4","name":"Nearly two as well"}, {"stream_id":2,"name":"Two"},
         {"stream_id":3.0,"name":"Three"}, {"stream_id":"4.0","name":"Four"}, {"stream_id":" 5 ","name":"Five"}, {"stream_id":0.4,"name":"Nearly none"}]
        """##
        let channels = try XtreamReply.list(XtreamChannel.self, Data(json.utf8))
        XCTAssertEqual(channels.map(\.id), [2, 3, 4, 5])
        XCTAssertEqual(channels.map(\.name), ["Two", "Three", "Four", "Five"])
        let contents = LivePlaylistContents(groups: [], channels: channels, playlistID: "p", login: Self.login, readAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(contents.channels.first?.name, "Two")
    }

    func testOneBadEntryNeverLosesTheList() throws {
        let json = ##"""
        [{"stream_id":1,"name":"One","category_id":"2","stream_icon":"http://a/1.png","epg_channel_id":"one"},
         null, [], 7, "text", {}, {"name":"No ID"}, {"stream_id":"x","name":"Bad ID"}, {"stream_id":9,"name":null}, {"stream_id":9,"name":"  "},
         {"stream_id":"2","name":1234,"category_id":3,"stream_icon":null,"epg_channel_id":null},
         {"stream_id":3.0,"name":"  UK| Three  &amp; Co ","category_id":null,"category_ids":[5,6],"stream_icon":false},
         {"stream_id":4,"name":"##### SPORT #####","category_id":{},"stream_icon":[]},
         {"stream_id":5,"name":"A film","stream_type":"movie"}]
        """##
        let channels = try XtreamReply.list(XtreamChannel.self, Data(json.utf8))
        XCTAssertEqual(channels, [
            XtreamChannel(id: 1, name: "One", groupID: "2", logoURL: "http://a/1.png", hasGuide: true, guideID: "one"),
            XtreamChannel(id: 2, name: "1234", groupID: "3", logoURL: nil, hasGuide: false),
            // The name is the playlist's own, to the last space.
            XtreamChannel(id: 3, name: "  UK| Three  &amp; Co ", groupID: "5", logoURL: nil, hasGuide: true),
            XtreamChannel(id: 4, name: "##### SPORT #####", groupID: nil, logoURL: nil, hasGuide: true),
        ])
    }

    func testListsThatArentQuiteJSON() throws {
        // A list with a hole in its numbering, sent as an object.
        let object = #"{"10":{"stream_id":3,"name":"C"},"0":{"stream_id":1,"name":"A"},"2":{"stream_id":2,"name":"B"}}"#
        XCTAssertEqual(try XtreamReply.list(XtreamChannel.self, Data(object.utf8)).map(\.name), ["A", "B", "C"])
        // A warning above the list, a line break in a name and a letter in an old encoding.
        var broken = Data("Notice: undefined index\n[{\"stream_id\":1,\"name\":\"Caf".utf8)
        broken.append(0xE9)
        broken.append(Data("\nBar\"},{\"stream_id\":2,\"name\":\"Two\"}]".utf8))
        let names = try XtreamReply.list(XtreamChannel.self, broken).map(\.name)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names[0].hasPrefix("Caf") && names[0].hasSuffix(" Bar"))
        for nothing in ["[]", "false", "null", "{}"] { XCTAssertEqual(try XtreamReply.list(XtreamChannel.self, Data(nothing.utf8)), []) }
        for bad in ["<html>[busy]</html>", #"[{"stream_id":1,"name":"cut o"#, ""] {
            XCTAssertThrowsError(try XtreamReply.list(XtreamChannel.self, Data(bad.utf8)), bad)
        }
        // Words where a list should be are the service saying no, not a list
        // with nothing in it.
        for refusal in [#"{"error":"Too many requests"}"#, #"{"status":"error","message":"Try again later"}"#, #"{"0":{"category_id":"1","category_name":"A"},"error":"x"}"#] {
            XCTAssertThrowsError(try XtreamReply.list(XtreamGroup.self, Data(refusal.utf8)), refusal) { XCTAssertEqual($0 as? XtreamClient.Failure, .refused) }
            XCTAssertThrowsError(try XtreamReply.list(XtreamChannel.self, Data(refusal.utf8)), refusal) { XCTAssertEqual($0 as? XtreamClient.Failure, .refused) }
        }
    }

    /// The channels arrive and the categories are refused in words: the list
    /// isn't read, so the one from before, with its categories, is kept.
    func testACategoryErrorIsNotAnEmptySidebar() async {
        let client = XtreamClient(send: { request in
            let isCategories = request.url?.query?.contains("get_live_categories") == true
            return (Data((isCategories ? #"{"error":"Try again later"}"# : #"[{"stream_id":1,"name":"One","category_id":"2"}]"#).utf8), 200)
        }, wait: { _ in })
        for takesOne in [false, true] {
            do {
                let lists = try await client.lists(Self.login, takesOne: takesOne)
                XCTFail("It was taken for a playlist with \(lists.groups.count) categories")
            } catch { XCTAssertEqual(error as? XtreamClient.Failure, .refused) }
            // One that never had any still has its channels.
            let bare = try? await client.lists(Self.login, takesOne: takesOne, needsGroups: false)
            XCTAssertEqual(bare?.groups.count, 0)
            XCTAssertEqual(bare?.channels.map(\.name), ["One"])
        }
    }

    /// `false` and `null` where the categories should be say nothing either
    /// way. A playlist that had categories keeps them, and one that never did
    /// still gets its channels. An empty list is taken at its word.
    func testNothingForCategoriesIsNotAnEmptySidebar() async throws {
        for nothing in ["false", "null"] {
            let client = XtreamClient(send: { request in
                let isCategories = request.url?.query?.contains("get_live_categories") == true
                return (Data((isCategories ? nothing : #"[{"stream_id":1,"name":"One","category_id":"2"}]"#).utf8), 200)
            }, wait: { _ in })
            for takesOne in [false, true] {
                do {
                    let lists = try await client.lists(Self.login, takesOne: takesOne, needsGroups: true)
                    XCTFail("\(nothing) was taken for a playlist with \(lists.groups.count) categories")
                } catch { XCTAssertEqual(error as? XtreamClient.Failure, .refused, nothing) }
                let bare = try await client.lists(Self.login, takesOne: takesOne, needsGroups: false)
                XCTAssertEqual(bare.groups.count, 0, nothing)
                XCTAssertEqual(bare.channels.map(\.name), ["One"], nothing)
                XCTAssertEqual(bare.takesOne, takesOne, "It wasn't turned away, so nothing is held against it")
            }
        }
        let empty = XtreamClient(send: { request in
            let isCategories = request.url?.query?.contains("get_live_categories") == true
            return (Data((isCategories ? "[]" : #"[{"stream_id":1,"name":"One","category_id":"2"}]"#).utf8), 200)
        }, wait: { _ in })
        let lists = try await empty.lists(Self.login, takesOne: false, needsGroups: true)
        XCTAssertEqual(lists.groups.count, 0)
        XCTAssertEqual(lists.channels.count, 1)
        for nothing in ["false", "null"] {
            XCTAssertEqual(try XtreamReply.list(XtreamGroup.self, Data(nothing.utf8)), [])
            XCTAssertThrowsError(try XtreamReply.list(XtreamGroup.self, Data(nothing.utf8), orNothing: false)) { XCTAssertEqual($0 as? XtreamClient.Failure, .refused) }
        }
        for list in ["[]", "{}", #"[{"category_id":"1","category_name":"A"}]"#] {
            XCTAssertNoThrow(try XtreamReply.list(XtreamGroup.self, Data(list.utf8), orNothing: false), list)
        }

        // An error sent as the list's only entry is no list of categories
        // either, and one that had them keeps them.
        let wrapped = XtreamClient(send: { request in
            let isCategories = request.url?.query?.contains("get_live_categories") == true
            return (Data((isCategories ? #"[{"error":"Try again later"}]"# : #"[{"stream_id":1,"name":"One","category_id":"2"}]"#).utf8), 200)
        }, wait: { _ in })
        for takesOne in [false, true] {
            do {
                let lists = try await wrapped.lists(Self.login, takesOne: takesOne, needsGroups: true)
                XCTFail("It was taken for a playlist with \(lists.groups.count) categories")
            } catch { XCTAssertEqual(error as? XtreamClient.Failure, .refused) }
            let bare = try await wrapped.lists(Self.login, takesOne: takesOne, needsGroups: false)
            XCTAssertEqual(bare.groups.count, 0)
            XCTAssertEqual(bare.channels.map(\.name), ["One"])
        }
        for error in [#"[{"error":"x"}]"#, #"[{"message":"busy"}, 7]"#, #"{"0":{"error":"x"}}"#] {
            XCTAssertThrowsError(try XtreamReply.list(XtreamGroup.self, Data(error.utf8), orNothing: false), error) { XCTAssertEqual($0 as? XtreamClient.Failure, .refused) }
            XCTAssertEqual(try XtreamReply.list(XtreamGroup.self, Data(error.utf8)), [], error)
        }
        // A few bad entries among good ones cost only themselves.
        let mixed = #"[{"error":"x"}, null, {"category_id":"1","category_name":"A"}, 7, {"category_id":"2","category_name":"B"}, {"category_name":"No ID"}]"#
        XCTAssertEqual(try XtreamReply.list(XtreamGroup.self, Data(mixed.utf8), orNothing: false).map(\.name), ["A", "B"])
        XCTAssertEqual(try XtreamReply.list(XtreamGroup.self, Data("[null]".utf8), orNothing: false), [])
    }

    func testGuideReplies() throws {
        func text(_ plain: String) -> String { Data(plain.utf8).base64EncodedString() }
        let json = """
        {"epg_listings":[
          {"title":"\(text("Café  Kerosene &amp; Co"))","description":"\(text("Line one\nline two"))","start":"2020-01-01 00:00:00","start_timestamp":"1000","stop_timestamp":2000},
          {"title":"News at Six","description":null,"start_timestamp":2000,"stop_timestamp":"3000"},
          {"title":"\(text("Backwards"))","start_timestamp":"5000","stop_timestamp":"4000"},
          {"title":"\(text("No times"))","start":"2020-01-01 00:00:00","end":"2020-01-01 01:00:00"},
          {"title":"For ever","start_timestamp":3000,"stop_timestamp":9223372036854775807},
          {"title":"","start_timestamp":1,"stop_timestamp":2}, null, []]}
        """
        XCTAssertEqual(try XtreamReply.guide(Data(json.utf8)), [
            XtreamListing(start: 1000, end: 2000, title: "Café Kerosene & Co", overview: "Line one line two"),
            XtreamListing(start: 2000, end: 3000, title: "News at Six", overview: nil),
        ])
        for nothing in ["", "[]", #"{"epg_listings":false}"#, #"{"epg_listings":null}"#, #"{"epg_listings":[]}"#] {
            XCTAssertEqual(try XtreamReply.guide(Data(nothing.utf8)), [], nothing)
        }
        XCTAssertEqual(XtreamReply.unwrapped("News"), "News")
        XCTAssertEqual(XtreamReply.unwrapped("TmV3cw"), "News", "Base64 without its padding")
        // Words run together are base64 to look at, and aren't.
        for title in ["TheBigBangTheory", "Nachrichtensendung", "PremierLeagueHighlights", "Fussballbundesliga"] {
            XCTAssertEqual(XtreamReply.unwrapped(title), title)
        }
        // Packed from an older encoding, it's still unpacked.
        var old = Data("Caf".utf8)
        old.append(0xE9)
        old.append(Data(" Nachrichten".utf8))
        XCTAssertEqual(XtreamReply.unwrapped(old.base64EncodedString()), "Caf\u{FFFD} Nachrichten")

        // A password that no longer works, or no guide reply at all, isn't a
        // channel with nothing on: the row has to be asked for again.
        XCTAssertThrowsError(try XtreamReply.guide(Data(#"{"user_info":{"auth":0}}"#.utf8))) { XCTAssertEqual($0 as? XtreamClient.Failure, .wrongLogin) }
        for other in [#"{"error":"Too many requests"}"#, #"{"status":"error","message":"busy"}"#] {
            XCTAssertThrowsError(try XtreamReply.guide(Data(other.utf8)), other) { XCTAssertEqual($0 as? XtreamClient.Failure, .notXtream) }
        }
        XCTAssertEqual(try XtreamReply.guide(Data("{}".utf8)), [])
        // Nor are words where the programmes should be, or a refusal beside
        // an empty guide.
        for other in [#"{"epg_listings":{"error":"busy"}}"#, #"{"epg_listings":{"0":{"title":"News at Six","start_timestamp":2000,"stop_timestamp":3000},"message":"x"}}"#] {
            XCTAssertThrowsError(try XtreamReply.guide(Data(other.utf8)), other) { XCTAssertEqual($0 as? XtreamClient.Failure, .notXtream) }
        }
        for refusal in [#"{"epg_listings":[],"user_info":{"auth":0}}"#, #"{"user_info":{"auth":" false "},"epg_listings":null}"#] {
            XCTAssertThrowsError(try XtreamReply.guide(Data(refusal.utf8)), refusal) { XCTAssertEqual($0 as? XtreamClient.Failure, .wrongLogin) }
        }
        let signedIn = #"{"user_info":{"auth":1},"epg_listings":{"0":{"title":"News at Six","start_timestamp":2000,"stop_timestamp":3000}}}"#
        XCTAssertEqual(try XtreamReply.guide(Data(signedIn.utf8)).map(\.title), ["News at Six"])
        XCTAssertEqual(try XtreamReply.guide(Data(#"{"epg_listings":{}}"#.utf8)), [])
        // A word there says nothing about the guide. Only nothing does.
        for word in [#"{"epg_listings":"busy"}"#, #"{"epg_listings":"Too many requests"}"#, #"{"epg_listings":503}"#, #"{"epg_listings":true}"#] {
            XCTAssertThrowsError(try XtreamReply.guide(Data(word.utf8)), word) { XCTAssertEqual($0 as? XtreamClient.Failure, .notXtream) }
        }
        for nothing in [#"{"epg_listings":""}"#, #"{"epg_listings":" "}"#] { XCTAssertEqual(try XtreamReply.guide(Data(nothing.utf8)), [], nothing) }

        // A short word is base64 to look at. Beside a description in plain
        // words it's a title, and so is a description beside such a title.
        let plain = #"{"epg_listings":[{"title":"Rio","description":"A parrot flies home to Brazil.","start_timestamp":1000,"stop_timestamp":2000},{"title":"The Parrot Returns","description":"Rio","start_timestamp":2000,"stop_timestamp":3000}]}"#
        XCTAssertEqual(try XtreamReply.guide(Data(plain.utf8)), [
            XtreamListing(start: 1000, end: 2000, title: "Rio", overview: "A parrot flies home to Brazil."),
            XtreamListing(start: 2000, end: 3000, title: "The Parrot Returns", overview: "Rio"),
        ])
        // A packed title beside a plain description is still unpacked.
        let mixed = #"{"epg_listings":[{"title":"\#(text("Signal"))","description":"A parrot flies home.","start_timestamp":1000,"stop_timestamp":2000},{"title":"\#(text("Rio 2"))","description":"It flies again.","start_timestamp":2000,"stop_timestamp":3000}]}"#
        XCTAssertEqual(try XtreamReply.guide(Data(mixed.utf8)).map(\.title), ["Signal", "Rio 2"])
        // Packed, a short title is still unpacked, with or without a description.
        let packed = #"{"epg_listings":[{"title":"\#(text("Rio"))","description":"\#(text("A parrot flies home."))","start_timestamp":1000,"stop_timestamp":2000},{"title":"\#(text("ER"))","description":"","start_timestamp":2000,"stop_timestamp":3000}]}"#
        XCTAssertEqual(try XtreamReply.guide(Data(packed.utf8)).map(\.title), ["Rio", "ER"])
    }

    // MARK: Lists

    private func contents(_ groups: [(String, String)], _ channels: [(Int, String, String?)], logo: String? = nil) -> LivePlaylistContents {
        LivePlaylistContents(groups: groups.map { XtreamGroup(id: $0.0, name: $0.1) },
                             channels: channels.map { XtreamChannel(id: $0.0, name: $0.1, groupID: $0.2, logoURL: logo, hasGuide: $0.0 % 2 == 0) },
                             playlistID: "p", login: Self.login, readAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// Names and order are the playlist's, whatever they look like.
    func testCategoriesStayAsThePlaylistHasThem() throws {
        let names = ["##### UK #####", "UK| SPORTS ᴴᴰ", "zebra", " éclair", "SPORTS", "10 Ten", "9 Nine", "SPORTS", "ångström", "|EN| News &amp; Docs"]
        let groups = names.enumerated().map { (String($0.offset + 1), $0.element) }
        let list = contents(groups, [(1, "A", "5"), (2, "B", "8"), (3, "### X ###", "8"), (4, "C", "5"), (5, "Lost", "99"), (1, "A again", "8")])
        XCTAssertEqual(list.groups.map(\.name), names)
        XCTAssertEqual(list.groups.map(\.count), [0, 0, 0, 0, 2, 0, 0, 1, 0, 0])
        XCTAssertEqual(list.byGroup["5"]?.map(\.name), ["A", "C"])
        XCTAssertEqual(list.byGroup["8"]?.map(\.name), ["B", "### X ###"])
        XCTAssertEqual(list.channels.map(\.name), ["A", "B", "### X ###", "C", "Lost"])
        XCTAssertNil(list.channel(5)?.groupID)
        XCTAssertEqual(list.count, 4)

        let sorted = list.groups(by: .name)
        XCTAssertEqual(Set(sorted), Set(list.groups))
        let plain = sorted.map(\.name).filter { ["zebra", "SPORTS", "10 Ten", "9 Nine"].contains($0) }
        XCTAssertEqual(plain, ["9 Nine", "10 Ten", "SPORTS", "SPORTS", "zebra"])
        XCTAssertEqual(sorted.filter { $0.name == "SPORTS" }.map(\.id), ["5", "8"], "Two of one name keep the playlist's order")
        XCTAssertEqual(list.groups(by: .playlist).map(\.name), names)

        // The same again from the disk.
        let saved = try LiveDiskCache.unpack(LivePlaylistContents.Saved.self, LiveDiskCache.pack(list.saved))
        let back = try XCTUnwrap(LivePlaylistContents(saved, playlistID: "p"))
        XCTAssertEqual(back.groups, list.groups)
        XCTAssertEqual(back.channels, list.channels)
        XCTAssertEqual(back.guideless, [1, 3, 5])
    }

    func testLogosWithTheLoginInThemAreLeftOut() {
        let odd = LivePlaylistLogin(server: Self.login.server, username: "a", password: "p/q")
        for logo in ["http://a/logo.png", "https://a/images/tide-44.png", "http://a/x%20y.png", "http://a/i.png?v=tide"] {
            XCTAssertTrue(LivePlaylistContents.isSafe(logo, Self.login), logo)
        }
        for logo in ["http://a/live/harbour/tide-4417/1.png", "http://a/i.png?password=tide-4417", "http://harbour:tide-4417@a/i.png", "data:image/png;base64,AA", "logo.png"] {
            XCTAssertFalse(LivePlaylistContents.isSafe(logo, Self.login), logo)
        }
        XCTAssertFalse(LivePlaylistContents.isSafe("http://a/a/p%2Fq/i.png", odd))
        XCTAssertNil(contents([], [(1, "A", nil)], logo: "http://a/tide-4417/1.png").channels[0].logoURL)

        // Anywhere after the host, as it is or written another way.
        let both = Data("harbour:tide-4417".utf8).base64EncodedString(), hex = "tide-4417".utf8.map { String(format: "%02X", $0) }.joined()
        for logo in ["http://a/logos/tide-4417.png", "http://a/i.png?k=harbour:tide-4417", "http://a/i.png?token=viewer:tide-4417", "http://a/x/tide%2D4417.png",
                     "http://a/x/tide%252D4417.png", "http://a/x/abcTIDE-4417def.png", "http://a/live%2Fharbour%2Ftide-4417%2F1.png", "http://a/i.png?auth=\(both)",
                     "http://a/i.png?h=\(hex)", "http://a/i.png#tide-4417", "http://a/i.png?u=harbour", "http://a/harbour.png", "http://a/i.png?who=x:harbour",
                     "http://a/i.png?next=http%3A%2F%2Fb%2Flive%2Fharbour%2Fx%2F1.ts", "http://harbour@a/i.png"] {
            XCTAssertFalse(LivePlaylistContents.isSafe(logo, Self.login), logo)
            XCTAssertNil(contents([], [(1, "A", nil)], logo: logo).channels[0].logoURL, logo)
        }
        for logo in ["http://a/harbourside/logo.png", "http://a/logos/harbour-news.png", "https://a/logo@2x.png", "http://a/100%.png", "http://a/tide-441.png"] {
            XCTAssertTrue(LivePlaylistContents.isSafe(logo, Self.login), logo)
        }
        // A short, plain one is in the names of ordinary logos too, and only
        // counts where a login would be.
        let plain = LivePlaylistLogin(server: Self.login.server, username: "tv", password: "sport")
        for logo in ["http://tv.example/logos/sky-sport-1.png", "http://a/tv/eurosport.png", "http://a/sports/sky%20sport%20hd.png", "http://a/x.png?cat=sports",
                     "http://a/bbc.tv.png"] {
            XCTAssertTrue(LivePlaylistContents.isSafe(logo, plain), logo)
        }
        for logo in ["http://a/live/tv/sport/1.png", "http://a/sport.png", "http://a/sport/bbc.png", "http://a/i.png?p=sport", "http://a/i.png?k=tv:sport",
                     "http://a/i.png?u=tv", "http://a/%73port/1.png", "http://a/i.png?k=x%3Asport"] {
            XCTAssertFalse(LivePlaylistContents.isSafe(logo, plain), logo)
        }
    }

    func testSearch() {
        let names = ["UK: BBC One", "BBC Two HD", "Abbcess", "Sky Témpo", "bbc one", "ＢＢＣ Four", "港の番組", "One"]
        let index = LiveNameIndex(names)
        func found(_ text: String) -> [String] { index.matches(text, limit: 10).map { names[$0] } }
        XCTAssertEqual(found("bbc"), ["BBC Two HD", "bbc one", "ＢＢＣ Four", "UK: BBC One", "Abbcess"])
        XCTAssertEqual(found(" one  BBC "), ["UK: BBC One", "bbc one"])
        XCTAssertEqual(found("tempo"), ["Sky Témpo"])
        XCTAssertEqual(found("番組"), ["港の番組"])
        XCTAssertEqual(found("  "), [])
        XCTAssertEqual(found("bbc three"), [])
        XCTAssertEqual(index.matches("bbc", limit: 2), [1, 4])
    }

    /// 50,000 channels: read, listed and searched.
    func testAHugePlaylist() async throws {
        let json = "[" + (0..<50_000).map {
            #"{"num":\#($0),"name":"HV| Channel \#($0) HD","stream_type":"live","stream_id":\#($0 + 1),"stream_icon":"http://a/\#($0).png","epg_channel_id":null,"category_id":"\#($0 % 300)"}"#
        }.joined(separator: ",") + "]"
        let data = Data(json.utf8), clock = ContinuousClock()
        var channels: [XtreamChannel] = [], list: LivePlaylistContents?
        let reading = try clock.measure { channels = try XtreamReply.list(XtreamChannel.self, data) }
        let making = clock.measure {
            list = LivePlaylistContents(groups: (0..<300).map { XtreamGroup(id: "\($0)", name: "Group \($0)") }, channels: channels,
                                        playlistID: "p", login: Self.login, readAt: Date())
        }
        let made = try XCTUnwrap(list)
        XCTAssertEqual(made.count, 50_000)
        XCTAssertEqual(made.byGroup["7"]?.count, 167)
        var hits: [Int] = []
        let names = made.makeNames()
        let searching = clock.measure { hits = names.matches("channel 4999", limit: 200) }
        XCTAssertEqual(made.place(of: 40_001, in: nil), 40_000)
        XCTAssertEqual(made.place(of: 40_001, in: "100"), 133)
        XCTAssertNil(made.place(of: 40_001, in: "7"))
        XCTAssertNil(made.place(of: 60_000, in: nil))
        // 4999 and 49990 to 49999, then the four that only end in it.
        XCTAssertEqual(hits.map { channels[$0].id - 1 }, [4999] + Array(49990...49999) + [14999, 24999, 34999, 44999])
        print("50,000 channels: read in \(reading), listed in \(making), searched in \(searching)")
        XCTAssertLessThan(searching, .seconds(1))
    }

    // MARK: Timetable

    private func timeline(_ listings: [(Int, Int, String)]) -> LivePlaylistTimeline {
        var timeline = LivePlaylistTimeline(channelID: "broadcast.p.1", name: "Harbour One")
        timeline.merge(listings.map { XtreamListing(start: Self.hour + $0.0 * 60, end: Self.hour + $0.1 * 60, title: $0.2, overview: nil) }, now: Self.hour)
        return timeline
    }

    /// A whole hour, in minutes from which these tests count.
    private static let hour = 1_800_000_000 / 3600 * 3600

    private func words(_ programmes: [LiveProgramme]) -> [String] {
        programmes.map { programme in
            let start = (Int(programme.start.timeIntervalSince1970) - Self.hour) / 60, end = (Int(programme.end.timeIntervalSince1970) - Self.hour) / 60
            return "\(start)-\(end) \(programme.isFiller ? "·" : programme.title.title)"
        }
    }

    private func show(_ timeline: LivePlaylistTimeline, _ from: Int, _ to: Int, offset: Int = 0) -> [LiveProgramme] {
        timeline.programmes(from: Date(timeIntervalSince1970: TimeInterval(Self.hour + from * 60)),
                            to: Date(timeIntervalSince1970: TimeInterval(Self.hour + to * 60)), hourOffset: offset)
    }

    func testTheGuideHasNoHoles() {
        XCTAssertEqual(words(show(timeline([]), 20, 130)), ["0-60 ·", "60-120 ·", "120-180 ·"])
        XCTAssertEqual(words(show(timeline([]), 20, 100, offset: 1800)), ["-30-30 ·", "30-90 ·", "90-150 ·"])
        XCTAssertEqual(show(timeline([]), 20, 130).first?.title.title, "Harbour One")
        // Overlaps, repeats, a few empty minutes, and a real gap.
        let messy = timeline([(30, 65, "B"), (0, 35, "A"), (0, 35, "A"), (68, 90, "C"), (145, 200, "D"), (150, 160, "In D")])
        XCTAssertEqual(words(show(messy, 0, 181)), ["0-30 A", "30-68 B", "68-90 C", "90-120 ·", "120-145 ·", "145-150 D", "150-160 In D",
                                                     "160-180 ·", "180-240 ·"])
        // Slivers join the hour beside them.
        XCTAssertEqual(words(show(timeline([(0, 55, "A"), (185, 200, "B")]), 0, 190)), ["0-55 A", "55-120 ·", "120-185 ·", "185-200 B"])
        XCTAssertEqual(show(timeline([]), 100, 100), [])
    }

    /// The same moment is in the same block, whichever window it's seen
    /// through, or a grid would jump as it's scrolled.
    func testAnyWindowShowsTheSameBlocks() {
        var random = Shuffled()
        for _ in 0..<60 {
            var at = Int.random(in: -300...300, using: &random), listings: [(Int, Int, String)] = []
            for number in 0..<Int.random(in: 0...12, using: &random) {
                at += [0, 0, 0, -10, 3, 12, 55, 130, 700].randomElement(using: &random)!
                let end = at + Int.random(in: 1...150, using: &random)
                listings.append((at, end, "P\(number)"))
                at = end
            }
            let timeline = timeline(listings), offset = [0, 1800, 2700, -1800].randomElement(using: &random)!
            let all = show(timeline, -1500, 3000, offset: offset)
            for (one, next) in zip(all, all.dropFirst()) { XCTAssertEqual(one.end, next.start) }
            XCTAssertTrue(all.allSatisfy { $0.end > $0.start })
            for _ in 0..<20 {
                let from = Int.random(in: -1400...2800, using: &random), to = from + Int.random(in: 1...180, using: &random)
                let start = Date(timeIntervalSince1970: TimeInterval(Self.hour + from * 60)), end = Date(timeIntervalSince1970: TimeInterval(Self.hour + to * 60))
                XCTAssertEqual(show(timeline, from, to, offset: offset), all.filter { $0.end > start && $0.start < end }, "\(listings) \(from) \(to)")
            }
        }
    }

    func testANewerGuideTakesOver() {
        var timeline = timeline([(0, 60, "A"), (60, 120, "B"), (120, 180, "C")])
        let new = [(60, 90, "B2"), (90, 120, "New"), (120, 180, "C")]
        timeline.merge(new.map { XtreamListing(start: Self.hour + $0.0 * 60, end: Self.hour + $0.1 * 60, title: $0.2, overview: nil) }, now: Self.hour + 4000)
        XCTAssertEqual(words(show(timeline, 0, 180)), ["0-60 A", "60-90 B2", "90-120 New", "120-180 C"])
        timeline.merge([], now: Self.hour)
        XCTAssertEqual(timeline.listings.count, 4, "A service with nothing to say doesn't clear what's known")
    }

    // MARK: Events in channel names

    /// 31 December 2026, 8:43 am GMT.
    private static let evening = Date(timeIntervalSince1970: 1_798_706_580)

    @MainActor private func event(_ name: String) -> LiveChannelEvent? { LiveChannelEvent(name: name, now: Self.evening) }

    @MainActor func testEventsInChannelNames() {
        // The channel, the event, its time as written, and whether it's over.
        let read: [(String, String, String?, String?, Bool)] = [
            ("Harbour AU 12: Cricket Strikers v Stars @ Dec 31 6:00PM AEST", "Harbour AU 12", "Cricket Strikers v Stars", "Dec 31 6:00PM AEST", false),
            ("Harbour AU 01: Cricket Women's G3 @ Dec 31 1:40AM AEST", "Harbour AU 01", "Cricket Women's G3", "Dec 31 1:40AM AEST", true),
            ("MAX NL 01 : Mannen | Etappe 1: Ronde @ 31 Dec 09:44 PM CET", "MAX NL 01", "Mannen | Etappe 1: Ronde", "31 Dec 09:44 PM CET", false),
            ("Tide+ 48: Saint Louis vs. Fordham @ 11 Dec 07:00 PM ET", "Tide+ 48", "Saint Louis vs. Fordham", "11 Dec 07:00 PM ET", true),
            ("Tide 09 | Saddleback College NOV 28 04:00PM ET", "Tide 09", "Saddleback College", "NOV 28 04:00PM ET", true),
            ("TIDE BE 01 : Gent - Brugge (2025-08-31 13:30:00)", "TIDE BE 01", "Gent - Brugge", "2025-08-31 13:30:00", true),
            ("PSF 09 | Match 9", "PSF 09", "Match 9", nil, false),
            ("Harbour AU 50: NO EVENT", "Harbour AU 50", nil, nil, false),
            ("LIVE EVENT 01 - 10am Tide Shootout", "LIVE EVENT 01", "10am Tide Shootout", nil, false),
            ("LIVE EVENT 04 - Harbour Slam - Riyadh, Saudi Arabia", "LIVE EVENT 04", "Harbour Slam - Riyadh, Saudi Arabia", nil, false),
            ("PPV 12 - Reds v Blues @ 11 Dec 07:00 PM ET", "PPV 12", "Reds v Blues", "11 Dec 07:00 PM ET", true),
            ("LIVE EVENT 06 - NO EVENT", "LIVE EVENT 06", nil, nil, false),
            // It may have started anywhere, so it's over only once it must be.
            ("Tide 02: Premier Padel @ 30 Dec 10:40 PM Atlantis", "Tide 02", "Premier Padel", "30 Dec 10:40 PM Atlantis", false),
            ("Tide 02: Premier Padel @ 29 Dec 10:40 PM Atlantis", "Tide 02", "Premier Padel", "29 Dec 10:40 PM Atlantis", true)
        ]
        for (name, channel, title, when, isOver) in read {
            let event = event(name)
            XCTAssertEqual(event?.channel, channel, name)
            XCTAssertEqual(event?.title, title, name)
            XCTAssertEqual(event?.when, when, name)
            XCTAssertEqual(event?.isOver(at: Self.evening), isOver, name)
        }
        for name in ["AU: Tide Sports 501", "24/7: 100 Foot Wave", "New Country 98.1 - Camrose", "BIG 101 - Barrie", "USA MY TIDE 50 - CHICAGO", "EFL11| Wanderers 12:00 Albion 20/09", "FRIENDLY 01:",
                     "Harbour 4K", "Formula 1 TESTS", "Wanderers 12:00 Albion", ""] {
            XCTAssertNil(event(name), name)
        }
        // New Year's Eve and the day after it.
        let after = LiveChannelEvent(name: "Tide 01: Late game @ 31 Dec 11:30 PM ET", now: Self.evening.addingTimeInterval(20 * 3600))
        XCTAssertEqual(after?.isOver(at: Self.evening.addingTimeInterval(20 * 3600)), false)
    }

    @MainActor func testAnEventsNameGivesWayToARealGuide() throws {
        let dated = try XCTUnwrap(event("Tide 01: Reds v Blues @ 31 Dec 07:00 PM ET")), bare = try XCTUnwrap(event("Channel 441: Super Sports Pak"))
        let nothing = try XCTUnwrap(event("Tide 02: NO EVENT")), filler = ["No EVENT Today", "No EVENT Today", "Signing Off"]
        for event in [dated, bare, nothing] {
            XCTAssertTrue(event.replaces([]))
            XCTAssertFalse(event.replaces(["Reds v Blues"]))
            XCTAssertFalse(event.replaces(["No Event Today", "Reds v Blues", "No Event Today"]))
            XCTAssertFalse(event.replaces(["News", "Weather", "Sport"]))
        }
        XCTAssertTrue(dated.replaces(filler))
        XCTAssertTrue(nothing.replaces(filler))
        XCTAssertFalse(bare.replaces(filler), "A name with no time in it says less than the guide does")
        XCTAssertTrue(dated.replaces(["Football", "football", "Football"]), "One title all day is no guide")
        XCTAssertFalse(nothing.replaces(["Football", "Football", "Football"]))
    }

    /// Fixed, so a run that fails fails again.
    private struct Shuffled: RandomNumberGenerator {
        var state: UInt64 = 4417

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            return LiveHash.mix(state)
        }
    }
}

/// The request a whole guide was asked for with.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: XMLTVRequest?

    var request: XMLTVRequest? { lock.withLock { kept } }
    func set(_ request: XMLTVRequest) { lock.withLock { kept = request } }
}
