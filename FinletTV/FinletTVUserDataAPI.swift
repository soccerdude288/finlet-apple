import Foundation

/// Per-user watch-state writes that Home's card menu needs beyond the shared
/// `JellyfinAPI`. A separate protocol so the shared
/// contract, its test doubles and the iOS apps stay untouched; `AppStore`
/// asks for it with `api as? HomeShelfUserDataWriting`.
///
/// Route: the documented Jellyfin 10.9+ `POST /UserItems/{itemId}/UserData?userId=`
/// (UpdateItemUserData), checked against my server's 12.4 OpenAPI document.
/// The body is an `UpdateUserItemDataDto`; only the fields sent change.
///
/// Mark Watched / Unwatched deliberately do NOT live here: they go through
/// `AppStore.setPlayed`, the one watched-state path (local overrides, the
/// kid gate, announcements, the sync-failure alert), so Home and Detail can
/// never disagree about a badge.
protocol HomeShelfUserDataWriting: AnyObject {
    /// Drops the saved resume position, which takes the item out of the
    /// server's Continue Watching (`/UserItems/Resume`). Played state is
    /// left as it is.
    func clearResumePosition(itemID: String) async throws
}

/// The request shapes, pure so tests can check them without a server.
enum HomeShelfUserDataRequest {
    static func clearResume(base: URL, userID: String, itemID: String) -> URLRequest? {
        guard let url = url(base: base, path: ["UserItems", itemID, "UserData"], userID: userID) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"PlaybackPositionTicks":0}"#.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func url(base: URL, path: [String], userID: String) -> URL? {
        var url = base
        for segment in path { url.appendPathComponent(segment) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [URLQueryItem(name: "userId", value: userID)]
        return components.url
    }
}

extension JellyfinClient: HomeShelfUserDataWriting {
    func clearResumePosition(itemID: String) async throws {
        try await sendUserData(HomeShelfUserDataRequest.clearResume(
            base: try userDataBase(), userID: try userDataUserID(), itemID: itemID
        ))
    }

    private func userDataBase() throws -> URL {
        guard let baseURL else { throw JellyfinError.notConnected }
        return baseURL
    }

    private func userDataUserID() throws -> String {
        guard let userID, !userID.isEmpty else { throw JellyfinError.notConnected }
        return userID
    }

    private func sendUserData(_ built: URLRequest?) async throws {
        guard var request = built else { throw JellyfinError.invalidURL }
        request.setValue(authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (_, response) = try await JellyfinClient.defaultSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw JellyfinError.http(http.statusCode) }
    }
}
