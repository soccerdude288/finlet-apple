import Foundation

/// Words for Home's server-unreachable state.
/// FinletTV-only, so the shared `Copy.swift` and the iOS apps are untouched.
/// One voice for kids and grown-ups: a kid can't fix a server, but the
/// words are what a parent standing behind them reads.
enum FinletTVUnreachableCopy {
    static let tryAgain = "Try Again"
    static let checking = "Checking…"
    static let changeServer = "Change Server"

    static func title(serverName: String?) -> String {
        guard let name = trimmed(serverName) else { return "Can't reach your server" }
        return "Can't reach \(name)"
    }

    /// The cached-content banner: Home still shows the last shelves.
    static func bannerTitle(serverName: String?) -> String {
        guard let name = trimmed(serverName) else { return "Can't reach your server. Showing what was here last." }
        return "Can't reach \(name). Showing what was here last."
    }

    static func hint(address: String?, hasDownloads: Bool) -> String {
        var text = "Make sure the server is on and this Apple TV is on the same network"
        if let address = trimmed(address) {
            text = "Finlet couldn't connect to \(address). " + text
        }
        text += "."
        if hasDownloads { text += " Saved titles still play." }
        return text
    }

    /// "media-server.local:8096" — the host and port someone would type, not a
    /// full URL.
    static func addressText(_ server: ServerRecord?) -> String? {
        guard let server else { return nil }
        let address = server.addresses.first { $0.id == server.activeAddressID } ?? server.addresses.first
        guard let url = address?.url, let host = url.host else { return nil }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
