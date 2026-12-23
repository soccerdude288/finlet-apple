import Foundation

// MARK: - Download manifest store
// The manifest is the single source of truth for offline content: the
// Downloads screen and all offline browsing render ONLY from this manifest
// plus the local files sitting next to it. It is a plain JSON dictionary
// `[itemID: DownloadRecord]` written atomically to {directory}/manifest.json.
//
// The store is intentionally synchronous and dumb — `DownloadManager` (a
// MainActor type) serializes all access in production; tests hit it directly.

public final class DownloadManifestStore {
    /// The downloads directory this store (and the media files) live in.
    public let directory: URL

    /// {directory}/manifest.json
    public var manifestURL: URL {
        directory.appendingPathComponent("manifest.json", isDirectory: false)
    }

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// Application Support/Downloads — videos must never land in Caches
    /// (purgeable) and must not be backed up to iCloud (see init).
    public static func defaultDirectory() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Downloads", isDirectory: true)
    }

    public init(directory: URL = DownloadManifestStore.defaultDirectory()) {
        self.directory = directory

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Downloads are re-fetchable and can be huge — keep them out of backups.
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Reads the manifest from disk. A missing or corrupted file yields an
    /// empty manifest rather than an error — offline rendering must never
    /// crash on a bad manifest.
    public func load() -> [String: DownloadRecord] {
        guard let data = try? Data(contentsOf: manifestURL) else { return [:] }
        return (try? decoder.decode([String: DownloadRecord].self, from: data)) ?? [:]
    }

    /// Atomically replaces the manifest on disk.
    public func save(_ records: [String: DownloadRecord]) {
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    /// Load-modify-save convenience: inserts or replaces one record.
    @discardableResult
    public func upsert(_ record: DownloadRecord) -> [String: DownloadRecord] {
        var records = load()
        records[record.itemID] = record
        save(records)
        return records
    }

    /// Load-modify-save convenience: removes one record if present.
    @discardableResult
    public func remove(itemID: String) -> [String: DownloadRecord] {
        var records = load()
        records.removeValue(forKey: itemID)
        save(records)
        return records
    }

    /// Empties the manifest (the caller is responsible for deleting files).
    public func removeAll() {
        save([:])
    }
}
