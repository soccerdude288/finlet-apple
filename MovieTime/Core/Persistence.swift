import Foundation

// MARK: - PersistenceStore
// Tiny Codable-JSON-on-disk store. One file per key in an injectable
// directory (defaults to Application Support/State). Writes are atomic;
// reads are defensive — a missing or corrupt file simply returns nil so the
// app degrades to defaults instead of crashing.

public final class PersistenceStore: @unchecked Sendable {
    private let directory: URL
    /// Serial, so async writes land in the order they were requested: an
    /// older cache write can never finish after, and overwrite, a newer one.
    private let asyncWriteQueue = DispatchQueue(label: "PersistenceStore.asyncWrites",
                                                qos: .userInitiated)

    /// Optional durable backend (the Keychain) mirroring a small set of
    /// critical keys. tvOS treats Application Support as evictable cache, so
    /// without this the server config silently vanishes and the user is
    /// dumped back at setup. nil on iOS, where files are stable.
    private let durable: KeychainStore?
    private let durableKeys: Set<String>
    private let durableKeyPrefixes: Set<String>

    /// - Parameters:
    ///   - directory: where the JSON files live. Pass a temp dir in tests; nil
    ///     uses `Application Support/State`.
    ///   - durable: Keychain mirror for `durableKeys` (pass on tvOS only).
    ///   - durableKeys: keys to mirror into `durable` and restore from it.
    ///   - durableKeyPrefixes: prefixes of dynamic key FAMILIES (e.g. the
    ///     per-profile viewing ledgers) mirrored the same way.
    public init(directory: URL? = nil,
                durable: KeychainStore? = nil,
                durableKeys: Set<String> = [],
                durableKeyPrefixes: Set<String> = []) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("State", isDirectory: true)
        }
        self.durable = durable
        self.durableKeys = durableKeys
        self.durableKeyPrefixes = durableKeyPrefixes
        try? FileManager.default.createDirectory(
            at: self.directory, withIntermediateDirectories: true
        )
    }

    private func isDurable(_ key: String) -> Bool {
        durableKeys.contains(key) || durableKeyPrefixes.contains { key.hasPrefix($0) }
    }

    /// The on-disk file backing a key (exposed for tests).
    public func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("json")
    }

    /// nil when the key doesn't exist or the file fails to decode. For durable
    /// keys, falls back to the Keychain mirror when the file is gone (tvOS
    /// eviction) and restores the file so later reads are fast again.
    public func load<T: Decodable>(_ key: String) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let url = fileURL(for: key)
        if let data = try? Data(contentsOf: url),
           let value = try? decoder.decode(T.self, from: data) {
            return value
        }
        guard isDurable(key),
              let data = durable?.data(key: key),
              let value = try? decoder.decode(T.self, from: data)
        else { return nil }
        try? data.write(to: url, options: [.atomic])
        return value
    }

    /// Decode a cache on a background queue before publishing it to UI state.
    public func loadAsync<T: Decodable>(_ key: String) async -> T? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.load(key))
            }
        }
    }

    /// Atomic write — an interrupted save never corrupts the previous value.
    /// Durable keys are also mirrored into the Keychain.
    public func save<T: Encodable>(_ value: T, key: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: fileURL(for: key), options: [.atomic])
        if isDurable(key) {
            durable?.setData(data, key: key)
        }
    }

    /// Queues an encode + atomic write of a large cache on a serial
    /// background queue and returns at once; `completion` runs after the
    /// write. Writes land in the order this is CALLED, so a caller that needs
    /// newest-wins calls it synchronously from one actor (an async wrapper
    /// could hop executors first and reorder two writes).
    public func saveInBackground<T: Encodable>(_ value: T, key: String,
                                                completion: (@Sendable () -> Void)? = nil) {
        asyncWriteQueue.async {
            self.save(value, key: key)
            completion?()
        }
    }

    public func remove(_ key: String) {
        try? FileManager.default.removeItem(at: fileURL(for: key))
        if isDurable(key) {
            durable?.removeData(key: key)
        }
    }

    /// Copies every durable key that has a file but no Keychain copy into the
    /// mirror. `save` only mirrors on the next write, so an install that
    /// gained the mirror late (FinletTV builds ≤ 12) would otherwise still
    /// lose its config to an eviction that lands before that write.
    public func backfillDurableMirror() {
        guard let durable,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: directory, includingPropertiesForKeys: nil
              )
        else { return }
        for url in files where url.pathExtension == "json" {
            let key = url.deletingPathExtension().lastPathComponent
            guard isDurable(key), durable.data(key: key) == nil,
                  let data = try? Data(contentsOf: url)
            else { continue }
            durable.setData(data, key: key)
        }
    }

    /// Removes every stored key that starts with `keyPrefix` (file AND
    /// durable mirror) — used for dynamic key families like the per-profile
    /// viewing ledgers on sign-out.
    public func removeAll(keyPrefix: String) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for url in files where url.pathExtension == "json" {
            let key = url.deletingPathExtension().lastPathComponent
            if key.hasPrefix(keyPrefix) {
                remove(key)
            }
        }
    }
}
