import Foundation

/// Shared memory + disk cache for Cinemeta/TMDB metadata responses.
///
/// Keys are resource identifiers only (for example
/// `cinemeta:series:tt1234567` or `tmdb:details:12345:ar-SA`) —
/// API keys and auth tokens are never part of a key or a value.
/// Entries expire after a caller-chosen TTL; expired entries are
/// treated as misses and pruned on write.
actor MetadataCache {
    static let shared = MetadataCache()

    private struct Record: Codable {
        var data: Data
        var expiresAt: Date
    }

    private var records: [String: Record] = [:]
    private var loadedFromDisk = false

    private var cacheFileURL: URL? {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("anitr-metadata-cache.json")
    }

    func data(forKey key: String) -> Data? {
        loadFromDiskIfNeeded()
        guard let record = records[key] else { return nil }
        guard record.expiresAt > Date() else {
            records.removeValue(forKey: key)
            persist()
            return nil
        }
        return record.data
    }

    func store(_ data: Data, forKey key: String, ttl: TimeInterval) {
        loadFromDiskIfNeeded()
        let now = Date()
        records = records.filter { $0.value.expiresAt > now }
        records[key] = Record(data: data, expiresAt: now.addingTimeInterval(ttl))
        persist()
    }

    /// Negative caching marker ("looked up, not found") so missing
    /// items are not refetched on every sync either.
    func storeMissing(forKey key: String, ttl: TimeInterval) {
        store(Data(), forKey: key, ttl: ttl)
    }

    func isMissing(forKey key: String) -> Bool {
        data(forKey: key)?.isEmpty == true
    }

    private func loadFromDiskIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
        else {
            return
        }
        let now = Date()
        records = decoded.filter { $0.value.expiresAt > now }
    }

    private func persist() {
        guard let url = cacheFileURL,
              let data = try? JSONEncoder().encode(records)
        else {
            return
        }
        try? data.write(to: url, options: [.atomic])
    }
}
