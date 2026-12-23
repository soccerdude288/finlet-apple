import XCTest
@testable import MovieTime

// MARK: - URLProtocol mock

final class MockURLProtocol: URLProtocol {
    /// Handler invoked for every request; set per test.
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    /// Every request seen, paired with its body (read from the body stream).
    static var capturedRequests: [(request: URLRequest, body: Data?)] = []

    static func reset() {
        requestHandler = nil
        capturedRequests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        MockURLProtocol.capturedRequests.append((request, request.mockBodyData))
        guard let handler = MockURLProtocol.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URLRequest {
    /// URLSession exposes POST bodies as a stream inside URLProtocol; drain it.
    var mockBodyData: Data? {
        if let body = httpBody { return body }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// MARK: - Tests

final class JellyfinClientTests: XCTestCase {

    private static let defaultsSuite = "JellyfinClientTests"
    private var client: JellyfinClient!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()

        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        client = JellyfinClient(session: session, defaults: defaults)
        client.baseURL = URL(string: "http://192.168.1.42:8096")!
        client.userID = "user-1"
    }

    override func tearDown() {
        MockURLProtocol.reset()
        UserDefaults(suiteName: Self.defaultsSuite)?
            .removePersistentDomain(forName: Self.defaultsSuite)
        client = nil
        super.tearDown()
    }

    // MARK: Helpers

    private func stub(json: String, status: Int = 200) {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(json.utf8))
        }
    }

    private func lastRequest(file: StaticString = #filePath, line: UInt = #line) throws -> URLRequest {
        try XCTUnwrap(MockURLProtocol.capturedRequests.last?.request, file: file, line: line)
    }

    private func lastBodyJSON(file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let body = try XCTUnwrap(MockURLProtocol.capturedRequests.last?.body, file: file, line: line)
        let object = try JSONSerialization.jsonObject(with: body)
        return try XCTUnwrap(object as? [String: Any], file: file, line: line)
    }

    private func queryItems(of request: URLRequest, file: StaticString = #filePath, line: UInt = #line) throws -> [String: String] {
        let url = try XCTUnwrap(request.url, file: file, line: line)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false), file: file, line: line)
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value
        }
        return result
    }

    // MARK: DisplayPreferences for another profile (avatar collections)

    func testSetCustomPrefsWritesOtherUserWithItsTokenInOnePost() async throws {
        client.accessToken = "parent-token"
        stub(json: #"{"Id":"usersettings","Client":"MovieTime","CustomPrefs":{"homeRowCuration":"x","avatarEmoji":"🐸"}}"#)

        try await client.setCustomPrefs(
            ["avatarId": "storybook.owl", "avatarEmoji": "🦉"],
            userID: "kid-2", token: "kid-token"
        )

        let requests = MockURLProtocol.capturedRequests
        XCTAssertEqual(requests.map { $0.request.httpMethod }, ["GET", "POST"], "read-modify-write, one POST")
        for (request, _) in requests {
            XCTAssertEqual(try queryItems(of: request)["userId"], "kid-2")
            XCTAssertEqual(try queryItems(of: request)["client"], "MovieTime")
            let header = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(header.contains(#"Token="kid-token""#), header)
            XCTAssertFalse(header.contains("parent-token"), header)
        }
        let prefs = try XCTUnwrap(lastBodyJSON()["CustomPrefs"] as? [String: String])
        XCTAssertEqual(prefs["avatarId"], "storybook.owl")
        XCTAssertEqual(prefs["avatarEmoji"], "🦉")
        XCTAssertEqual(prefs["homeRowCuration"], "x", "sibling prefs survive")
    }

    func testCustomPrefsDefaultsToActiveSession() async throws {
        client.accessToken = "active-token"
        stub(json: #"{"CustomPrefs":{"avatarEmoji":"🦊"}}"#)

        let prefs = try await client.customPrefs(userID: nil, token: nil)

        XCTAssertEqual(prefs["avatarEmoji"], "🦊")
        XCTAssertEqual(try queryItems(of: lastRequest())["userId"], "user-1")
        let header = try XCTUnwrap(lastRequest().value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(header.contains(#"Token="active-token""#), header)
    }

    // MARK: (a) Auth header

    func testAuthHeaderWithoutToken() async throws {
        client.accessToken = nil
        stub(json: "[]")
        _ = try await client.publicUsers()

        let header = try XCTUnwrap(lastRequest().value(forHTTPHeaderField: "Authorization"))
        let pattern = #"^MediaBrowser Client="MovieTime", Device="iPad", DeviceId="[0-9A-Fa-f-]{36}", Version="1\.0\.\d+"$"#
        XCTAssertNotNil(
            header.range(of: pattern, options: .regularExpression),
            "Unexpected auth header: \(header)"
        )
        XCTAssertFalse(header.contains("Token="), "Token clause must be omitted when not authenticated")
    }

    func testAuthHeaderWithToken() async throws {
        client.accessToken = "abc123token"
        stub(json: "[]")
        _ = try await client.publicUsers()

        let header = try XCTUnwrap(lastRequest().value(forHTTPHeaderField: "Authorization"))
        let pattern = #"^MediaBrowser Client="MovieTime", Device="iPad", DeviceId="[0-9A-Fa-f-]{36}", Version="1\.0\.\d+", Token="abc123token"$"#
        XCTAssertNotNil(
            header.range(of: pattern, options: .regularExpression),
            "Unexpected auth header: \(header)"
        )
    }

    func testDeviceIDIsStableAcrossClients() async throws {
        stub(json: "[]")
        _ = try await client.publicUsers()
        let first = try XCTUnwrap(lastRequest().value(forHTTPHeaderField: "Authorization"))

        // A second client over the same defaults must reuse the same DeviceId.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let second = JellyfinClient(
            session: URLSession(configuration: configuration),
            defaults: UserDefaults(suiteName: Self.defaultsSuite)!
        )
        second.baseURL = client.baseURL
        _ = try await second.publicUsers()
        let secondHeader = try XCTUnwrap(lastRequest().value(forHTTPHeaderField: "Authorization"))

        XCTAssertEqual(first, secondHeader)
    }

    // MARK: (b) AuthenticateByName

    func testAuthenticateRequestAndResponse() async throws {
        let fixture = """
        {
          "User": {
            "Name": "Maya",
            "ServerId": "8b1c1a0f9a3e4d0c8d9e2f1a0b3c4d5e",
            "Id": "e8f3a1b2c3d4e5f6a7b8c9d0e1f2a3b4",
            "HasPassword": false,
            "HasConfiguredPassword": false,
            "PrimaryImageTag": "f00fb1f2c3d4e5f6a7b8c9d0e1f2a3b4",
            "LastLoginDate": "2026-06-09T21:14:05.91Z",
            "Configuration": { "PlayDefaultAudioTrack": true, "SubtitleMode": "Default" },
            "Policy": {
              "IsAdministrator": false,
              "IsHidden": false,
              "IsDisabled": false,
              "MaxParentalRating": 3,
              "EnableAllFolders": true
            }
          },
          "SessionInfo": {
            "Id": "9d3f2c1b0a9e8d7c6b5a4f3e2d1c0b9a",
            "UserId": "e8f3a1b2c3d4e5f6a7b8c9d0e1f2a3b4",
            "Client": "MovieTime",
            "DeviceName": "iPad"
          },
          "AccessToken": "0123456789abcdef0123456789abcdef",
          "ServerId": "8b1c1a0f9a3e4d0c8d9e2f1a0b3c4d5e"
        }
        """
        stub(json: fixture)

        let result = try await client.authenticate(username: "Maya", password: "")

        // Request shape.
        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/Users/AuthenticateByName")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try lastBodyJSON()
        XCTAssertEqual(body["Username"] as? String, "Maya")
        XCTAssertEqual(body["Pw"] as? String, "")
        XCTAssertEqual(body.count, 2, "Body must be exactly {Username, Pw}")

        // Response decoding.
        XCTAssertEqual(result.accessToken, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(result.serverId, "8b1c1a0f9a3e4d0c8d9e2f1a0b3c4d5e")
        XCTAssertEqual(result.user.id, "e8f3a1b2c3d4e5f6a7b8c9d0e1f2a3b4")
        XCTAssertEqual(result.user.name, "Maya")
        XCTAssertFalse(result.user.hasPassword)
        XCTAssertEqual(result.user.policy?.maxParentalRating, 3)
        XCTAssertEqual(result.user.policy?.isAdministrator, false)
    }

    // MARK: (c) ItemQuery → query parameters

    func testItemsQueryParameters() async throws {
        stub(json: #"{"Items":[],"TotalRecordCount":0}"#)

        let query = ItemQuery(
            parentID: "lib-movies",
            includeItemTypes: [.movie, .series],
            recursive: true,
            searchTerm: "dragon",
            genres: ["Animation", "Family"],
            tags: ["bedtime"],
            sortBy: "SortName",
            limit: 25
        )
        _ = try await client.items(query)

        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/Items")

        let params = try queryItems(of: request)
        XCTAssertEqual(params["ParentId"], "lib-movies")
        XCTAssertEqual(params["userId"], "user-1")
        XCTAssertEqual(params["Recursive"], "true")
        XCTAssertEqual(params["IncludeItemTypes"], "Movie,Series")
        XCTAssertEqual(params["SortBy"], "SortName")
        XCTAssertEqual(params["searchTerm"], "dragon")
        XCTAssertEqual(params["Genres"], "Animation|Family")
        XCTAssertEqual(params["Tags"], "bedtime")
        XCTAssertEqual(params["Limit"], "25")
        // Flat grids must include box-set members even when a library groups
        // movies into collections, or they silently drop most of the library.
        XCTAssertEqual(params["CollapseBoxSetItems"], "false")
        XCTAssertEqual(
            params["Fields"],
            "Overview,Genres,Tags,OfficialRating,RunTimeTicks,UserData,PrimaryImageAspectRatio,ChildCount,RecursiveItemCount,DateCreated,Taglines"
        )
    }

    func testItemsQueryOmitsEmptyParameters() async throws {
        stub(json: #"{"Items":[]}"#)

        _ = try await client.items(ItemQuery(includeItemTypes: [], recursive: false, sortBy: nil))

        let params = try queryItems(of: lastRequest())
        XCTAssertNil(params["ParentId"])
        XCTAssertNil(params["IncludeItemTypes"])
        XCTAssertNil(params["SortBy"])
        XCTAssertNil(params["searchTerm"])
        XCTAssertNil(params["Genres"])
        XCTAssertNil(params["Tags"])
        XCTAssertNil(params["Limit"])
        XCTAssertEqual(params["Recursive"], "false")
        XCTAssertNotNil(params["Fields"], "Fields is always sent")
    }

    // MARK: (d) Items response decoding (PascalCase)

    func testItemsResponseDecoding() async throws {
        let fixture = """
        {
          "Items": [
            {
              "Name": "The Sleepy Dragon",
              "Id": "a1b2c3d4e5f60718293a4b5c6d7e8f90",
              "Type": "Movie",
              "Overview": "A small dragon who cannot stay awake saves the kingdom.",
              "Genres": ["Animation", "Family"],
              "Tags": ["bedtime", "dragons"],
              "OfficialRating": "TV-Y",
              "RunTimeTicks": 49200000000,
              "ProductionYear": 2023,
              "PrimaryImageAspectRatio": 0.6666666666666666,
              "ImageTags": { "Primary": "11aa22bb" },
              "BackdropImageTags": ["33cc44dd"],
              "UserData": {
                "PlaybackPositionTicks": 6000000000,
                "PlayedPercentage": 12.2,
                "Played": false,
                "IsFavorite": true
              }
            },
            {
              "Name": "Ocean Explorers",
              "Id": "b2c3d4e5f60718293a4b5c6d7e8f90a1",
              "Type": "Series",
              "ChildCount": 2,
              "RecursiveItemCount": 16,
              "OfficialRating": "TV-Y7"
            }
          ],
          "TotalRecordCount": 2,
          "StartIndex": 0
        }
        """
        stub(json: fixture)

        let items = try await client.items(ItemQuery())
        XCTAssertEqual(items.count, 2)

        let movie = items[0]
        XCTAssertEqual(movie.id, "a1b2c3d4e5f60718293a4b5c6d7e8f90")
        XCTAssertEqual(movie.name, "The Sleepy Dragon")
        XCTAssertEqual(movie.type, .movie)
        XCTAssertEqual(movie.genres, ["Animation", "Family"])
        XCTAssertEqual(movie.tags, ["bedtime", "dragons"])
        XCTAssertEqual(movie.officialRating, "TV-Y")
        XCTAssertEqual(movie.runTimeTicks, 49_200_000_000)
        XCTAssertEqual(movie.runtimeMinutes, 82)
        XCTAssertEqual(movie.productionYear, 2023)
        XCTAssertEqual(movie.imageTags?["Primary"], "11aa22bb")
        XCTAssertEqual(movie.backdropImageTags, ["33cc44dd"])
        XCTAssertEqual(movie.userData?.playbackPositionTicks, 6_000_000_000)
        XCTAssertEqual(movie.userData?.isFavorite, true)

        let series = items[1]
        XCTAssertEqual(series.type, .series)
        XCTAssertTrue(series.isSeries)
        XCTAssertEqual(series.childCount, 2)
        XCTAssertEqual(series.recursiveItemCount, 16)
    }

    // MARK: (e) downloadPlan

    private func stubPlaybackInfo(_ mediaSourcesJSON: String) {
        stub(json: """
        {
          "MediaSources": \(mediaSourcesJSON),
          "PlaySessionId": "session-1"
        }
        """)
    }

    func testDownloadPlanUsesDirectDownloadForDirectPlayMP4() async throws {
        client.accessToken = "tok123"
        stubPlaybackInfo("""
        [
          {
            "Id": "source-1",
            "Container": "mp4",
            "Size": 734003200,
            "SupportsDirectPlay": true,
            "SupportsDirectStream": true,
            "SupportsTranscoding": true,
            "MediaStreams": [
              { "Type": "Video", "Codec": "h264" },
              { "Type": "Audio", "Codec": "aac" }
            ]
          }
        ]
        """)

        let item = MediaItem(id: "item-9", name: "The Sleepy Dragon", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .standard)

        XCTAssertEqual(plan.videoURL.path, "/Items/item-9/Download")
        let components = try XCTUnwrap(URLComponents(url: plan.videoURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "ApiKey" })?.value, "tok123")
        XCTAssertEqual(plan.fileExtension, "mp4")
        XCTAssertEqual(plan.expectedBytes, 734_003_200)
    }

    /// Direct-play MP4s used to be handed back as Original for EVERY tier, so
    /// a menu row that quoted a smaller size delivered the full file.
    func testLowTranscodesADirectPlayMP4ThatIsAboveItsCeiling() async throws {
        client.accessToken = "tok123"
        stubPlaybackInfo("""
        [
          {
            "Id": "source-1",
            "Container": "mp4",
            "Size": 1620000000,
            "SupportsDirectPlay": true,
            "MediaStreams": [
              { "Type": "Video", "Codec": "h264" },
              { "Type": "Audio", "Codec": "aac" }
            ]
          }
        ]
        """)
        let item = MediaItem(id: "item-9", name: "The Sleepy Dragon", type: .movie, runTimeTicks: 7200 * 10_000_000)
        let plan = try await client.downloadPlan(for: item, quality: .low)

        XCTAssertEqual(plan.videoURL.path, "/Videos/item-9/stream.mp4")
        let components = try XCTUnwrap(URLComponents(url: plan.videoURL, resolvingAgainstBaseURL: false))
        var params: [String: String] = [:]
        for queryItem in components.queryItems ?? [] { params[queryItem.name] = queryItem.value }
        XCTAssertEqual(params["VideoBitRate"], "1000000")
        XCTAssertEqual(params["MaxVideoBitRate"], "1000000")
        XCTAssertEqual(params["MaxWidth"], "854")
        XCTAssertEqual(params["MaxHeight"], "480")
    }

    func testLowKeepsTheOriginalWhenTheFileIsAlreadyUnderTheCeiling() async throws {
        stubPlaybackInfo("""
        [
          { "Id": "source-1", "Container": "mp4", "Size": 450000000, "SupportsDirectPlay": true,
            "MediaStreams": [ { "Type": "Video", "Codec": "h264" } ] }
        ]
        """)
        let item = MediaItem(id: "item-9", name: "Tiny", type: .movie, runTimeTicks: 7200 * 10_000_000)
        let plan = try await client.downloadPlan(for: item, quality: .low)
        XCTAssertEqual(plan.videoURL.path, "/Items/item-9/Download")
    }

    func testDownloadPlanFallsBackToTranscodeForIncompatibleSource() async throws {
        client.accessToken = "tok123"
        stubPlaybackInfo("""
        [
          {
            "Id": "source-1",
            "Container": "mkv",
            "Size": 2147483648,
            "SupportsDirectPlay": false,
            "SupportsDirectStream": false,
            "SupportsTranscoding": true,
            "TranscodingUrl": "/Videos/item-9/main.m3u8?DeviceId=x&PlaySessionId=session-1"
          }
        ]
        """)

        let item = MediaItem(id: "item-9", name: "The Sleepy Dragon", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .high)

        XCTAssertEqual(plan.videoURL.path, "/Videos/item-9/stream.mp4")
        XCTAssertEqual(plan.fileExtension, "mp4")
        XCTAssertNil(plan.expectedBytes)

        let components = try XCTUnwrap(URLComponents(url: plan.videoURL, resolvingAgainstBaseURL: false))
        var params: [String: String] = [:]
        for queryItem in components.queryItems ?? [] { params[queryItem.name] = queryItem.value }
        XCTAssertEqual(params["ApiKey"], "tok123")
        XCTAssertEqual(params["VideoCodec"], "h264")
        XCTAssertEqual(params["AudioCodec"], "aac")
        XCTAssertEqual(params["VideoBitRate"], String(DownloadQuality.high.maxBitrate))
        XCTAssertEqual(params["MaxVideoBitRate"], String(DownloadQuality.high.maxBitrate))
        XCTAssertEqual(params["static"], "false")
    }

    func testDownloadPlanTreatsDirectPlayMKVAsTranscode() async throws {
        // Direct play alone is not enough — the container must also be one
        // iOS background downloads can play (mp4/m4v/mov).
        stubPlaybackInfo("""
        [
          { "Id": "source-1", "Container": "mkv", "SupportsDirectPlay": true }
        ]
        """)

        let item = MediaItem(id: "item-7", name: "Beach Day 2024", type: .video)
        let plan = try await client.downloadPlan(for: item, quality: .standard)

        XCTAssertEqual(plan.videoURL.path, "/Videos/item-7/stream.mp4")
        XCTAssertEqual(plan.fileExtension, "mp4")
    }

    // MARK: Versions (2D / 3D)

    func testPlaybackInfoAsksForTheChosenVersion() async throws {
        stubPlaybackInfo("""
        [ { "Id": "src-3d", "Name": "3D", "Container": "mp4" } ]
        """)
        _ = try await client.playbackInfo(
            itemID: "item-1", audioStreamIndex: nil, subtitleStreamIndex: nil,
            profile: nil, mediaSourceID: "src-3d"
        )
        let request = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        let query = URLComponents(url: try XCTUnwrap(request.request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "MediaSourceId" }?.value, "src-3d")
    }

    func testPlaybackInfoWithoutAVersionSendsNoMediaSourceId() async throws {
        stubPlaybackInfo("""
        [ { "Id": "item-1", "Container": "mp4" } ]
        """)
        _ = try await client.playbackInfo(itemID: "item-1")
        let request = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        let query = URLComponents(url: try XCTUnwrap(request.request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertNil(query?.first { $0.name == "MediaSourceId" })
    }

    /// The server's `/Download` serves the file of the item id it is given and
    /// ignores `mediaSourceId`, so the 3D copy is fetched by the 3D source's id.
    func testDownloadPlanForAnAlternateVersionDownloadsThatVersionsFile() async throws {
        client.accessToken = "tok"
        stubPlaybackInfo("""
        [ { "Id": "src-3d", "Name": "3D", "Container": "mp4", "Size": 780172500, "SupportsDirectPlay": true } ]
        """)
        let item = MediaItem(id: "item-1", name: "Sharkboy", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .original, mediaSourceID: "src-3d")
        XCTAssertEqual(plan.videoURL.path, "/Items/src-3d/Download")
        XCTAssertEqual(plan.expectedBytes, 780_172_500)
        let request = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        let query = URLComponents(url: try XCTUnwrap(request.request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "MediaSourceId" }?.value, "src-3d")
    }

    /// A version id the server no longer has comes back as no sources; the plan
    /// must fall back to the item's own file instead of building one from nothing.
    func testDownloadPlanForAVersionTheServerNoLongerHasFallsBackToTheItem() async throws {
        client.accessToken = "tok"
        MockURLProtocol.requestHandler = { request in
            let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "MediaSourceId" }?.value
            let sources = asked == nil
                ? #"[ { "Id": "item-1", "Name": "2D", "Container": "mp4", "SupportsDirectPlay": true } ]"#
                : "[]"
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("{ \"MediaSources\": \(sources), \"PlaySessionId\": \"s\" }".utf8))
        }
        let item = MediaItem(id: "item-1", name: "Sharkboy", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .standard, mediaSourceID: "old-3d-id")
        XCTAssertEqual(plan.videoURL.path, "/Items/item-1/Download")
    }

    func testDownloadPlanForThePrimaryVersionStillUsesTheItemId() async throws {
        stubPlaybackInfo("""
        [ { "Id": "item-1", "Name": "2D", "Container": "mp4", "SupportsDirectPlay": true } ]
        """)
        let item = MediaItem(id: "item-1", name: "Sharkboy", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .standard)
        XCTAssertEqual(plan.videoURL.path, "/Items/item-1/Download")
    }

    func testDownloadPlanSendsDeviceProfileToPlaybackInfo() async throws {
        stubPlaybackInfo("""
        [
          { "Id": "source-1", "Container": "mp4", "SupportsDirectPlay": true }
        ]
        """)

        let item = MediaItem(id: "item-1", name: "Movie", type: .movie)
        _ = try await client.downloadPlan(for: item, quality: .standard)

        // The first captured request is the POST /Items/{id}/PlaybackInfo.
        let info = try XCTUnwrap(MockURLProtocol.capturedRequests.first)
        XCTAssertEqual(info.request.httpMethod, "POST")
        XCTAssertEqual(info.request.url?.path, "/Items/item-1/PlaybackInfo")

        let body = try XCTUnwrap(info.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let profile = try XCTUnwrap(json["DeviceProfile"] as? [String: Any])
        let direct = try XCTUnwrap(profile["DirectPlayProfiles"] as? [[String: Any]])
        XCTAssertEqual(direct.first?["Container"] as? String, "mp4,m4v,mov")
        XCTAssertEqual(direct.first?["VideoCodec"] as? String, "h264,hevc")
        XCTAssertEqual(direct.first?["AudioCodec"] as? String, "aac,ac3,eac3,alac,flac")
        let transcoding = try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: Any]])
        XCTAssertEqual(transcoding.first?["Protocol"] as? String, "hls")
        // hevc,h264 in the HLS profile = the server may COPY those video
        // streams (remux) instead of re-encoding.
        XCTAssertEqual(transcoding.first?["VideoCodec"] as? String, "hevc,h264")
        XCTAssertEqual(transcoding.first?["AudioCodec"] as? String, "aac,ac3,eac3")
        XCTAssertEqual(transcoding.first?["BreakOnNonKeyFrames"] as? Bool, true)
        XCTAssertNotNil(profile["CodecProfiles"])
        XCTAssertNotNil(profile["SubtitleProfiles"])
    }

    func testDownloadPlanRemuxesWhenVideoCodecIsCopyable() async throws {
        // MKV the device can't direct-play, but the video is HEVC → ask the
        // server for an MP4 with the video stream copied (no bitrate cap).
        client.accessToken = "tok123"
        stubPlaybackInfo("""
        [
          {
            "Id": "source-1",
            "Container": "mkv",
            "SupportsDirectPlay": false,
            "SupportsDirectStream": true,
            "TranscodingUrl": "/Videos/item-9/main.m3u8",
            "TranscodeReasons": ["ContainerNotSupported"],
            "MediaStreams": [
              { "Type": "Video", "Codec": "hevc", "Index": 0 },
              { "Type": "Audio", "Codec": "eac3", "Index": 1 }
            ]
          }
        ]
        """)

        let item = MediaItem(id: "item-9", name: "The Sleepy Dragon", type: .movie)
        let plan = try await client.downloadPlan(for: item, quality: .standard)

        XCTAssertEqual(plan.videoURL.path, "/Videos/item-9/stream.mp4")
        XCTAssertEqual(plan.fileExtension, "mp4")

        let components = try XCTUnwrap(URLComponents(url: plan.videoURL, resolvingAgainstBaseURL: false))
        var params: [String: String] = [:]
        for queryItem in components.queryItems ?? [] { params[queryItem.name] = queryItem.value }
        XCTAssertEqual(params["VideoCodec"], "h264,hevc")
        XCTAssertEqual(params["AudioCodec"], "aac,ac3,eac3")
        XCTAssertEqual(params["AllowVideoStreamCopy"], "true")
        XCTAssertEqual(params["AllowAudioStreamCopy"], "true")
        XCTAssertEqual(params["mediaSourceId"], "source-1")
        XCTAssertEqual(params["static"], "false")
        XCTAssertNil(params["MaxVideoBitRate"], "copying keeps the original stream — no bitrate cap")
    }

    func testPlaybackInfoSendsAudioStreamIndex() async throws {
        stubPlaybackInfo("[]")
        _ = try await client.playbackInfo(itemID: "item-2", audioStreamIndex: 3)

        let params = try queryItems(of: lastRequest())
        XCTAssertEqual(params["AudioStreamIndex"], "3")
        XCTAssertEqual(params["userId"], "user-1")

        // Omitted entirely when no track is picked.
        _ = try await client.playbackInfo(itemID: "item-2")
        let defaultParams = try queryItems(of: lastRequest())
        XCTAssertNil(defaultParams["AudioStreamIndex"])
    }

    // MARK: (f) Image URL construction

    func testImageURLConstruction() throws {
        let url = try XCTUnwrap(client.imageURL(itemID: "item-3", kind: .primary, tag: "11aa22bb", maxWidth: 400))

        XCTAssertEqual(url.host, "192.168.1.42")
        XCTAssertEqual(url.port, 8096)
        XCTAssertEqual(url.path, "/Items/item-3/Images/Primary")

        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        var params: [String: String] = [:]
        for item in components.queryItems ?? [] { params[item.name] = item.value }
        XCTAssertEqual(params["fillWidth"], "400")
        XCTAssertEqual(params["quality"], "90")
        XCTAssertEqual(params["tag"], "11aa22bb")
    }

    func testImageURLOmitsTagWhenNilAndUsesKindRawValue() throws {
        let url = try XCTUnwrap(client.imageURL(itemID: "item-3", kind: .backdrop, tag: nil, maxWidth: 1200))
        XCTAssertEqual(url.path, "/Items/item-3/Images/Backdrop")
        XCTAssertFalse(url.absoluteString.contains("tag="))
    }

    func testImageURLIsNilWithoutBaseURL() {
        client.baseURL = nil
        XCTAssertNil(client.imageURL(itemID: "x", kind: .primary, tag: nil, maxWidth: 100))
    }

    // MARK: (g) Ticks conversion in progress reporting

    func testProgressReportConvertsSecondsToTicks() async throws {
        stub(json: "")

        await client.reportPlaybackProgress(itemID: "item-5", positionSeconds: 90.5, isPaused: false)

        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/Sessions/Playing/Progress")

        let body = try lastBodyJSON()
        XCTAssertEqual(body["ItemId"] as? String, "item-5")
        XCTAssertEqual((body["PositionTicks"] as? NSNumber)?.int64Value, 905_000_000)
        XCTAssertEqual(body["IsPaused"] as? Bool, false)
    }

    func testStartAndStopReportsCarryTicks() async throws {
        stub(json: "")

        await client.reportPlaybackStart(itemID: "item-5", positionSeconds: 0)
        var body = try lastBodyJSON()
        XCTAssertEqual(try lastRequest().url?.path, "/Sessions/Playing")
        XCTAssertEqual((body["PositionTicks"] as? NSNumber)?.int64Value, 0)

        await client.reportPlaybackStopped(itemID: "item-5", positionSeconds: 1234)
        body = try lastBodyJSON()
        XCTAssertEqual(try lastRequest().url?.path, "/Sessions/Playing/Stopped")
        XCTAssertEqual((body["PositionTicks"] as? NSNumber)?.int64Value, 12_340_000_000)
    }

    func testReportsCarrySessionContext() async throws {
        stub(json: "")
        let context = PlaybackReportContext(
            playSessionID: "session-9",
            mediaSourceID: "source-3",
            playMethod: "DirectStream"
        )

        await client.reportPlaybackStart(itemID: "item-5", positionSeconds: 0, context: context)
        var body = try lastBodyJSON()
        XCTAssertEqual(body["PlaySessionId"] as? String, "session-9")
        XCTAssertEqual(body["MediaSourceId"] as? String, "source-3")
        XCTAssertEqual(body["PlayMethod"] as? String, "DirectStream")

        await client.reportPlaybackProgress(itemID: "item-5", positionSeconds: 10, isPaused: false, context: context)
        body = try lastBodyJSON()
        XCTAssertEqual(try lastRequest().url?.path, "/Sessions/Playing/Progress")
        XCTAssertEqual(body["PlaySessionId"] as? String, "session-9")
        XCTAssertEqual(body["MediaSourceId"] as? String, "source-3")
        XCTAssertEqual(body["PlayMethod"] as? String, "DirectStream")

        await client.reportPlaybackStopped(itemID: "item-5", positionSeconds: 20, context: context)
        body = try lastBodyJSON()
        XCTAssertEqual(try lastRequest().url?.path, "/Sessions/Playing/Stopped")
        XCTAssertEqual(body["PlaySessionId"] as? String, "session-9")
        XCTAssertEqual(body["PlayMethod"] as? String, "DirectStream")
    }

    func testReportsWithoutContextOmitSessionFields() async throws {
        stub(json: "")
        await client.reportPlaybackStart(itemID: "item-5", positionSeconds: 0)
        let body = try lastBodyJSON()
        XCTAssertNil(body["PlaySessionId"])
        XCTAssertNil(body["MediaSourceId"])
        XCTAssertNil(body["PlayMethod"])
    }

    func testReportingSwallowsErrors() async {
        // No handler set → every request fails. Reporting must not crash or throw.
        MockURLProtocol.requestHandler = nil
        await client.reportPlaybackStart(itemID: "item-5", positionSeconds: 1)
        await client.reportPlaybackProgress(itemID: "item-5", positionSeconds: 2, isPaused: true)
        await client.reportPlaybackStopped(itemID: "item-5", positionSeconds: 3)
        // Also fine with no base URL at all.
        client.baseURL = nil
        await client.reportPlaybackProgress(itemID: "item-5", positionSeconds: 4, isPaused: false)
    }

    // MARK: (h) Played state (mark watched / unwatched)

    func testMarkPlayedPostsAndUnplayedDeletes() async throws {
        stub(json: "{}")
        try await client.markPlayed(itemID: "i1", played: true)
        var request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/Users/user-1/PlayedItems/i1")

        try await client.markPlayed(itemID: "i1", played: false)
        request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "DELETE", "unplayed is the DELETE of the same resource")
        XCTAssertEqual(request.url?.path, "/Users/user-1/PlayedItems/i1")
    }

    // MARK: (i) Special features & similar

    func testSpecialFeaturesDecodesBareArray() async throws {
        stub(json: #"[{"Id":"x1","Name":"Sing-along","Type":"Video"}]"#)
        let items = try await client.specialFeatures(itemID: "m1")
        XCTAssertEqual(items.map(\.id), ["x1"])
        XCTAssertEqual(items.first?.type, .video)

        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/Items/m1/SpecialFeatures")
        XCTAssertEqual(try queryItems(of: request)["userId"], "user-1")
    }

    func testItemsSendsIdsBound() async throws {
        stub(json: #"{"Items":[],"TotalRecordCount":0}"#)
        _ = try await client.items(ItemQuery(ids: ["a", "b"]))
        let query = try queryItems(of: try lastRequest())
        XCTAssertEqual(query["Ids"], "a,b", "the favorites surfaces fetch by exact ids")
    }

    func testSimilarDecodesItemsResultAndSendsLimit() async throws {
        stub(json: #"{"Items":[{"Id":"s1","Name":"Alike","Type":"Movie"}],"TotalRecordCount":1}"#)
        let items = try await client.similar(itemID: "m1", limit: 12)
        XCTAssertEqual(items.map(\.id), ["s1"])

        let request = try lastRequest()
        XCTAssertEqual(request.url?.path, "/Items/m1/Similar")
        let query = try queryItems(of: request)
        XCTAssertEqual(query["userId"], "user-1")
        XCTAssertEqual(query["limit"], "12")
        XCTAssertNotNil(query["Fields"], "similar rows need the same card fields as listings")
    }

    // MARK: (j') Theme media (tvOS detail ambience)

    func testThemeMediaDecodesThemeSongsAndInheritsFromParent() async throws {
        stub(json: #"""
        {"ThemeSongsResult":{"Items":[{"Id":"t1","Name":"Main Theme","Type":"Audio"}],"TotalRecordCount":1},
         "ThemeVideosResult":{"Items":[],"TotalRecordCount":0}}
        """#)
        let songs = try await client.themeMedia(itemID: "m1")
        XCTAssertEqual(songs.map(\.id), ["t1"])

        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/Items/m1/ThemeMedia")
        let query = try queryItems(of: request)
        XCTAssertEqual(query["userId"], "user-1")
        XCTAssertEqual(query["InheritFromParent"], "true",
                       "episodes/seasons answer with the series theme")
    }

    func testThemeMediaEmptyWhenServerHasNoSongs() async throws {
        stub(json: #"{"ThemeVideosResult":{"Items":[]}}"#)
        let songs = try await client.themeMedia(itemID: "m1")
        XCTAssertEqual(songs, [])
    }

    func testAudioStreamURLPointsAtUniversalEndpointWithAuth() throws {
        client.accessToken = "tok-1"
        let url = try XCTUnwrap(client.audioStreamURL(itemID: "t1"))
        XCTAssertEqual(url.path, "/Audio/t1/universal")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let byName = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(byName["ApiKey"], "tok-1")
        XCTAssertEqual(byName["UserId"], "user-1")
        XCTAssertEqual(byName["TranscodingProtocol"], "hls",
                       "non-native containers fall back to an HLS/AAC transcode")
    }

    // MARK: (j) People decoding (cast & crew on the full dto)

    func testMediaItemDecodesPeople() throws {
        let json = #"""
        {"Id":"m1","Name":"Movie","Type":"Movie","People":[
            {"Id":"p1","Name":"Ana","Role":"Elsa","Type":"Actor","PrimaryImageTag":"t1"},
            {"Id":"p2","Name":"Chris","Type":"Director"}
        ]}
        """#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.people?.map(\.id), ["p1", "p2"])
        XCTAssertEqual(item.people?.first?.roleLabel, "Elsa", "actors read as their character")
        XCTAssertEqual(item.people?.last?.roleLabel, "Director", "crew fall back to the job")
        XCTAssertEqual(item.people?.first?.primaryImageTag, "t1")
    }
}

// MARK: - Jellyfin 12.4 drift and detail metadata

extension JellyfinClientTests {
    /// Routes requests by path; anything else answers 404.
    private func stubRoutes(_ routes: [String: (status: Int, json: String)]) {
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let answer = routes[path] ?? (404, "{}")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: answer.status,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(answer.json.utf8))
        }
    }

    private var requestedPaths: [String] {
        MockURLProtocol.capturedRequests.compactMap { $0.request.url?.path }
    }

    // Items/Filters2, with the legacy route as fallback.

    func testFiltersReadsFilters2ObjectGenres() async throws {
        stubRoutes([
            "/Items/Filters2": (200, #"{"Genres":[{"Name":"Animation","Id":"g1"},{"Name":"Comedy","Id":"g2"}],"Tags":["bedtime"],"AudioLanguages":[]}"#),
        ])
        let filters = try await client.filters()
        XCTAssertEqual(filters.genres, ["Animation", "Comedy"])
        XCTAssertEqual(filters.tags, ["bedtime"])
        XCTAssertEqual(requestedPaths, ["/Items/Filters2"], "no legacy call when Filters2 answers")
        let params = try queryItems(of: try lastRequest())
        XCTAssertEqual(params["userId"], "user-1")
        XCTAssertEqual(params["IncludeItemTypes"], "Movie,Series,Video")
    }

    func testFiltersFallsBackToLegacyRouteWhenFilters2Fails() async throws {
        stubRoutes(["/Items/Filters": (200, #"{"Genres":["Drama"],"Tags":[]}"#)])
        let filters = try await client.filters()
        XCTAssertEqual(filters.genres, ["Drama"])
        XCTAssertEqual(requestedPaths, ["/Items/Filters2", "/Items/Filters"])
    }

    func testFiltersTriesLegacyWhenFilters2IsEmptyAndKeepsEmptyIfLegacyFails() async throws {
        stubRoutes(["/Items/Filters2": (200, #"{"Genres":[],"Tags":[]}"#)])
        let filters = try await client.filters()
        XCTAssertTrue(filters.isEmpty, "an empty answer is still an answer")
        XCTAssertEqual(requestedPaths, ["/Items/Filters2", "/Items/Filters"])
    }

    func testFiltersThrowsWhenBothRoutesFail() async {
        stubRoutes([:])
        do {
            _ = try await client.filters()
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? JellyfinError, .http(404))
        }
    }

    func testQueryFiltersDecodesBothShapesAndEncodesStrings() throws {
        let mixed = #"{"Genres":["Drama",{"Name":"Comedy","Id":"x"},{"Id":"nameless"},"  "],"Tags":[{"Name":"bedtime"}]}"#
        let decoded = try JSONDecoder().decode(QueryFilters.self, from: Data(mixed.utf8))
        XCTAssertEqual(decoded, QueryFilters(genres: ["Drama", "Comedy"], tags: ["bedtime"]))
        // The on-disk cache keeps the old plain-string shape.
        let encoded = try JSONEncoder().encode(decoded)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: [String]])
        XCTAssertEqual(object["Genres"], ["Drama", "Comedy"])
        XCTAssertEqual(try JSONDecoder().decode(QueryFilters.self, from: encoded), decoded)
    }

    // IncludeSegmentTypes is a repeated key, never one comma value.

    func testMediaSegmentsRepeatsTheTypeKey() async throws {
        stub(json: #"{"Items":[]}"#)
        _ = try await client.mediaSegments(itemID: "e1")
        let url = try XCTUnwrap(try lastRequest().url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let types = items.filter { $0.name == "includeSegmentTypes" }.compactMap(\.value)
        XCTAssertEqual(types, ["Intro", "Outro", "Recap", "Preview", "Commercial"])
        XCTAssertFalse(types.contains { $0.contains(",") }, "Jellyfin 12.4 answers a comma value with 400")
    }

    // Sort, people, studio and favorites query parameters.

    func testItemsSendsSortOrderPeopleStudiosAndFavorites() async throws {
        stub(json: #"{"Items":[],"TotalRecordCount":0}"#)
        _ = try await client.items(ItemQuery(
            sortBy: ItemQuery.recentlyAddedSortBy,
            sortOrder: ItemQuery.recentlyAddedSortOrder,
            personIDs: ["p1"],
            studioIDs: ["s1", "s2"],
            isFavorite: true
        ))
        let params = try queryItems(of: try lastRequest())
        XCTAssertEqual(params["SortBy"], "DateCreated,SortName")
        XCTAssertEqual(params["SortOrder"], "Descending,Ascending")
        XCTAssertEqual(params["PersonIds"], "p1")
        XCTAssertEqual(params["StudioIds"], "s1,s2")
        XCTAssertEqual(params["IsFavorite"], "true")
    }

    func testItemsOmitsSortOrderWithoutSortBy() async throws {
        stub(json: #"{"Items":[]}"#)
        _ = try await client.items(ItemQuery(sortBy: nil, sortOrder: "Descending"))
        let params = try queryItems(of: try lastRequest())
        XCTAssertNil(params["SortOrder"])
        XCTAssertNil(params["PersonIds"])
        XCTAssertNil(params["StudioIds"])
        XCTAssertNil(params["IsFavorite"])
    }

    func testLocalTrailersDecodesBareArray() async throws {
        stub(json: #"[{"Id":"t1","Name":"Trailer","Type":"Trailer"}]"#)
        let trailers = try await client.localTrailers(itemID: "m1")
        XCTAssertEqual(trailers.map(\.id), ["t1"])
        let request = try lastRequest()
        XCTAssertEqual(request.url?.path, "/Items/m1/LocalTrailers")
        XCTAssertEqual(try queryItems(of: request)["userId"], "user-1")
    }

    // Detail / hero metadata, as Jellyfin 12.4 sends it.

    func testMediaItemDecodesDetailMetadata() throws {
        let json = #"""
        {"Id":"m1","Name":"Jumanji","Type":"Movie","RunTimeTicks":72000000000,
         "Taglines":["  ","New places. New faces."],"CommunityRating":6.864,"CriticRating":71,
         "Studios":[{"Name":"Columbia Pictures","Id":"st1"}],
         "RemoteTrailers":[{"Url":"https://www.youtube.com/watch?v=abc","Name":"Final Trailer"},
                           {"Url":"https://cdn.example.com/t.mp4"}],
         "LocalTrailerCount":0,"PremiereDate":"2019-12-04T07:00:00.0000000Z",
         "ImageTags":{"Primary":"p","Logo":"logo1"},"BackdropImageTags":["b1"],
         "UserData":{"PlaybackPositionTicks":12000000000}}
        """#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.tagline, "New places. New faces.")
        XCTAssertEqual(item.communityRating ?? 0, 6.864, accuracy: 0.0001)
        XCTAssertEqual(item.criticRating, 71)
        XCTAssertEqual(item.studios, [NameIDPair(id: "st1", name: "Columbia Pictures")])
        XCTAssertEqual(item.remoteTrailers?.map(\.isYouTube), [true, false])
        XCTAssertEqual(item.remoteTrailers?.map(\.isDirectlyPlayable), [false, true])
        XCTAssertEqual(item.localTrailerCount, 0)
        XCTAssertNotNil(item.premiered)
        XCTAssertEqual(item.logoImageSource, ImageSource(itemID: "m1", tag: "logo1"))
        XCTAssertEqual(item.backdropImageSource, ImageSource(itemID: "m1", tag: "b1"))
        // 120 min runtime, 20 min watched: ends 100 min after "now".
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(item.remainingSeconds, 6_000)
        XCTAssertEqual(item.endsAt(startingAt: now), now.addingTimeInterval(6_000))
    }

    func testEpisodeArtFallsBackToItsSeries() throws {
        let json = #"""
        {"Id":"e1","Name":"Ep","Type":"Episode","SeriesId":"s1","ImageTags":{"Primary":"still"},
         "ParentLogoItemId":"s1","ParentLogoImageTag":"slogo",
         "ParentBackdropItemId":"s1","ParentBackdropImageTags":["sback"],
         "ParentThumbItemId":"s1","ParentThumbImageTag":"sthumb","SeriesPrimaryImageTag":"sprim"}
        """#
        let episode = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(episode.logoImageSource, ImageSource(itemID: "s1", tag: "slogo"))
        XCTAssertEqual(episode.backdropImageSource, ImageSource(itemID: "s1", tag: "sback"))
        XCTAssertEqual(episode.parentThumbImageTag, "sthumb")
        XCTAssertEqual(episode.seriesPrimaryImageTag, "sprim")
        XCTAssertNil(episode.endsAt(), "no runtime, no end time")

        let series = MediaItem(id: "s1", name: "Show", type: .series, runTimeTicks: 10_000_000_000)
        XCTAssertNil(series.endsAt(), "a series' runtime is one episode's, not the show's")
        XCTAssertNil(MediaItem(id: "m", name: "M", type: .movie).logoImageSource, "text title fallback")
    }
}
