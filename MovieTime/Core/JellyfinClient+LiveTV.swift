import Foundation

// MARK: - Live TV API
//
// Reads only, plus normal playback: channels, the guide, tuning a channel
// (PlaybackInfo with AutoOpenLiveStream → HLS) and the session reports every
// player files. Nothing here writes favourites, timers or recordings.
//
// Kept apart from `JellyfinClient.swift` (another worker owns it), so it
// builds requests from the client's public state and its shared session
// configuration rather than the private plumbing.

public protocol LiveTVAPI: AnyObject {
    func liveTVChannels() async throws -> [LiveTVChannel]
    func liveTVPrograms(channelIDs: [String], from: Date, to: Date) async throws -> [LiveTVProgram]
    /// Opens the channel's live stream (takes a tuner) and resolves how to
    /// play it. Pair every success with `reportLiveTVPlayback(.stopped, …)`,
    /// which releases the tuner and stops the transcode.
    func tuneLiveTVChannel(channelID: String) async throws -> LiveTVPlaybackPlan
    func reportLiveTVPlayback(_ event: LiveTVPlaybackEvent, plan: LiveTVPlaybackPlan) async
    func liveTVImageURL(itemID: String, tag: String?, maxWidth: Int) -> URL?
}

extension JellyfinClient: LiveTVAPI {

    public func liveTVChannels() async throws -> [LiveTVChannel] {
        let uid = try liveTVUserID()
        let request = try liveTVRequest(path: "LiveTv/Channels", query: [
            URLQueryItem(name: "userId", value: uid),
            URLQueryItem(name: "addCurrentProgram", value: "false"),
            URLQueryItem(name: "enableImageTypes", value: "Primary"),
            URLQueryItem(name: "enableUserData", value: "true"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
        ])
        let page = try Self.liveTVDecode(LiveTVItemsPage<LiveTVChannel>.self, from: try await liveTVSend(request))
        return page.items
    }

    public func liveTVPrograms(channelIDs: [String], from: Date, to: Date) async throws -> [LiveTVProgram] {
        let uid = try liveTVUserID()
        guard !channelIDs.isEmpty else { return [] }
        let request = try liveTVRequest(path: "LiveTv/Programs", query: [
            URLQueryItem(name: "userId", value: uid),
            URLQueryItem(name: "ChannelIds", value: channelIDs.joined(separator: ",")),
            // Everything that overlaps the window: ends after its start and
            // starts before its end.
            URLQueryItem(name: "MinEndDate", value: LiveTVDate.format(from)),
            URLQueryItem(name: "MaxStartDate", value: LiveTVDate.format(to)),
            URLQueryItem(name: "SortBy", value: "StartDate"),
            URLQueryItem(name: "Fields", value: "Overview,Genres"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableUserData", value: "false"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
        ])
        let page = try Self.liveTVDecode(LiveTVItemsPage<LiveTVProgram>.self, from: try await liveTVSend(request))
        return page.items
    }

    public func tuneLiveTVChannel(channelID: String) async throws -> LiveTVPlaybackPlan {
        let uid = try liveTVUserID()
        guard let baseURL else { throw LiveTVTuneError.network }
        let bitrate = maxStreamingBitrate
        struct Body: Encodable {
            var userID: String
            var deviceProfile: DeviceProfile
            var maxStreamingBitrate: Int
            var autoOpenLiveStream = true
            var isPlayback = true
            var startTimeTicks: Int64 = 0
            enum CodingKeys: String, CodingKey {
                case userID = "UserId"
                case deviceProfile = "DeviceProfile"
                case maxStreamingBitrate = "MaxStreamingBitrate"
                case autoOpenLiveStream = "AutoOpenLiveStream"
                case isPlayback = "IsPlayback"
                case startTimeTicks = "StartTimeTicks"
            }
        }
        let body = try JSONEncoder().encode(Body(
            userID: uid,
            // VLCKit plays the tuner's own transport stream (see
            // `DeviceProfile.liveTV`), so the server need not transcode.
            deviceProfile: .liveTV(maxStreamingBitrate: bitrate),
            maxStreamingBitrate: bitrate
        ))
        // Opening a tuner takes seconds (4.6 s measured on my server's
        // HDHomeRun); give it longer than the 15 s API default.
        let request = try liveTVRequest(
            path: "Items/\(channelID)/PlaybackInfo",
            method: "POST",
            query: [
                URLQueryItem(name: "userId", value: uid),
                URLQueryItem(name: "MaxStreamingBitrate", value: String(bitrate)),
                URLQueryItem(name: "AutoOpenLiveStream", value: "true"),
                URLQueryItem(name: "IsPlayback", value: "true"),
            ],
            body: body,
            timeout: 30
        )
        let data: Data
        do {
            data = try await liveTVSend(request)
        } catch {
            throw LiveTVTuneError.from(error)
        }
        let info: LiveTVPlaybackInfo
        do {
            info = try Self.liveTVDecode(LiveTVPlaybackInfo.self, from: data)
        } catch {
            throw LiveTVTuneError.noPlayableStream
        }
        return try LiveTVPlaybackPlan.resolve(info, channelID: channelID, baseURL: baseURL, token: accessToken)
    }

    public func reportLiveTVPlayback(_ event: LiveTVPlaybackEvent, plan: LiveTVPlaybackPlan) async {
        struct Body: Encodable {
            var itemID: String
            var mediaSourceID: String?
            var playSessionID: String?
            var liveStreamID: String?
            var playMethod: String
            var canSeek = false
            var isPaused: Bool?
            var positionTicks: Int64 = 0
            enum CodingKeys: String, CodingKey {
                case itemID = "ItemId"
                case mediaSourceID = "MediaSourceId"
                case playSessionID = "PlaySessionId"
                case liveStreamID = "LiveStreamId"
                case playMethod = "PlayMethod"
                case canSeek = "CanSeek"
                case isPaused = "IsPaused"
                case positionTicks = "PositionTicks"
            }
        }
        let path: String
        var isPaused: Bool?
        switch event {
        case .start: path = "Sessions/Playing"
        case .progress(let paused): path = "Sessions/Playing/Progress"; isPaused = paused
        case .stopped: path = "Sessions/Playing/Stopped"
        }
        do {
            let body = try JSONEncoder().encode(Body(
                itemID: plan.channelID,
                mediaSourceID: plan.mediaSourceID,
                playSessionID: plan.playSessionID,
                liveStreamID: plan.liveStreamID,
                playMethod: plan.playMethod,
                isPaused: isPaused
            ))
            let request = try liveTVRequest(path: path, method: "POST", body: body)
            _ = try await liveTVSend(request)
        } catch {
            // Best effort, like every other report. The stopped report is the
            // one that frees the tuner; the server also reaps idle streams.
        }
    }

    public func liveTVImageURL(itemID: String, tag: String?, maxWidth: Int) -> URL? {
        guard let tag, !tag.isEmpty else { return nil }
        return imageURL(itemID: itemID, kind: .primary, tag: tag, maxWidth: maxWidth)
    }

    // MARK: Plumbing (mirrors the private helpers in JellyfinClient.swift)

    private func liveTVUserID() throws -> String {
        guard let userID, !userID.isEmpty else { throw JellyfinError.notConnected }
        return userID
    }

    private func liveTVRequest(
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval? = nil
    ) throws -> URLRequest {
        guard let baseURL else { throw JellyfinError.notConnected }
        var url = baseURL
        for segment in path.split(separator: "/") {
            url.appendPathComponent(String(segment))
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw JellyfinError.invalidURL
        }
        if !query.isEmpty { components.queryItems = query }
        guard let final = components.url else { throw JellyfinError.invalidURL }
        var request = URLRequest(url: final)
        request.httpMethod = method
        request.setValue(authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let timeout { request.timeoutInterval = timeout }
        return request
    }

    private func liveTVSend(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await JellyfinClient.defaultSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw JellyfinError.http(http.statusCode) }
        return data
    }

    private static func liveTVDecode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw JellyfinError.decoding(String(describing: error))
        }
    }
}
