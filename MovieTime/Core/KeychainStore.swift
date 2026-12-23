import Foundation
import Security

// MARK: - KeychainStore
// Minimal wrapper for per-(server, user) Jellyfin access tokens.
//
// Two modes:
// - Default: real Keychain. `kSecClassGenericPassword` items under service
//   "app.finlet.finlet" with account "<serverID>|<userID>".
// - Test mode (`init(useUserDefaults: true)`): tokens live in UserDefaults
//   under "keychain.app.finlet.finlet.<account>". The keychain is
//   unavailable in plain unit-test processes, so tests inject this mode
//   (optionally with an isolated `UserDefaults(suiteName:)`).

public final class KeychainStore {
    public static let service = "app.finlet.finlet"

    private let useUserDefaults: Bool
    private let defaults: UserDefaults

    public init(useUserDefaults: Bool = false, userDefaults: UserDefaults = .standard) {
        self.useUserDefaults = useUserDefaults
        self.defaults = userDefaults
    }

    // MARK: API

    public func setToken(_ token: String, serverID: String, userID: String) {
        let account = Self.account(serverID: serverID, userID: userID)
        if useUserDefaults {
            defaults.set(token, forKey: Self.defaultsKey(account))
            return
        }
        // Delete-then-add keeps this a simple upsert; if the add still hits a
        // duplicate (e.g. the delete raced another process), fall back to an
        // in-place update so a token write is never silently lost.
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var attributes = baseQuery(account: account)
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: Data(token.utf8)]
            SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
        } else if status != errSecSuccess {
            assertionFailure("Keychain token write failed: \(status)")
        }
    }

    public func token(serverID: String, userID: String) -> String? {
        let account = Self.account(serverID: serverID, userID: userID)
        if useUserDefaults {
            return defaults.string(forKey: Self.defaultsKey(account))
        }
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Removes ONE user's stored token — used when the server rejects it
    /// (401 mid-session), so gated re-entry can't keep re-using a dead token.
    public func deleteToken(serverID: String, userID: String) {
        let account = Self.account(serverID: serverID, userID: userID)
        if useUserDefaults {
            defaults.removeObject(forKey: Self.defaultsKey(account))
            return
        }
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    /// Removes every stored token for a server (all of its users) — sign out.
    public func deleteTokens(serverID: String) {
        let accountPrefix = "\(serverID)|"
        if useUserDefaults {
            let keyPrefix = Self.defaultsKey(accountPrefix)
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
                defaults.removeObject(forKey: key)
            }
            return
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return }
        query.removeValue(forKey: kSecReturnAttributes as String)
        query.removeValue(forKey: kSecMatchLimit as String)
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix(accountPrefix)
            else { continue }
            SecItemDelete(baseQuery(account: account) as CFDictionary)
        }
    }

    // MARK: Durable blobs
    // Small, hard-to-recreate client state (server list, active profile,
    // settings) that must outlive the OS purging Application Support — a real
    // hazard on tvOS, where local files are treated as evictable cache. Stored
    // as generic-password items under account "blob|<key>", separate from the
    // token namespace so `deleteTokens(serverID:)` never touches them.

    public func setData(_ data: Data, key: String) {
        let account = Self.blobAccount(key)
        if useUserDefaults {
            defaults.set(data, forKey: Self.defaultsKey(account))
            return
        }
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var attributes = baseQuery(account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: data]
            SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
        } else if status != errSecSuccess {
            assertionFailure("Keychain blob write failed: \(status)")
        }
    }

    public func data(key: String) -> Data? {
        let account = Self.blobAccount(key)
        if useUserDefaults {
            return defaults.data(forKey: Self.defaultsKey(account))
        }
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return data
    }

    public func removeData(key: String) {
        let account = Self.blobAccount(key)
        if useUserDefaults {
            defaults.removeObject(forKey: Self.defaultsKey(account))
            return
        }
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    /// Wipes every durable blob — used by the `--mt-reset` test hook so a
    /// clean launch isn't silently rehydrated from the Keychain mirror.
    public func removeAllData() {
        if useUserDefaults {
            let prefix = Self.defaultsKey(Self.blobAccount(""))
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                defaults.removeObject(forKey: key)
            }
            return
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return }
        query.removeValue(forKey: kSecReturnAttributes as String)
        query.removeValue(forKey: kSecMatchLimit as String)
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix(Self.blobAccount(""))
            else { continue }
            SecItemDelete(baseQuery(account: account) as CFDictionary)
        }
    }

    // MARK: Helpers

    private static func account(serverID: String, userID: String) -> String {
        "\(serverID)|\(userID)"
    }

    private static func blobAccount(_ key: String) -> String {
        "blob|\(key)"
    }

    private static func defaultsKey(_ account: String) -> String {
        "keychain.\(service).\(account)"
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }
}
