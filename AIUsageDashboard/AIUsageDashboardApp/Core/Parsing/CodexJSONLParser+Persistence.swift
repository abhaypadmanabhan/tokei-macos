import Foundation

extension CodexJSONLParser {
    public static var defaultCacheURL: URL? {
        ParseCacheStore.defaultURL(fileName: "codex-parse-cache.plist")
    }

    func loadPersistentCacheIfNeeded() {
        guard !loadedPersistentCache else { return }
        loadedPersistentCache = true
        guard let entries = ParseCacheStore.load([String: FileCacheEntry].self, from: cacheURL,
                                                 calendar: ParseCacheCalendarIdentity(calendar)),
              entries.values.allSatisfy({ $0.cacheable && $0.failureWarning == nil && $0.malformedCount >= 0 })
        else { return }
        fileCache = entries
    }

    func persistCache() {
        guard let cacheURL else { return }
        // Keep temporary read/decode failures out of a reusable successful snapshot.
        let entries = fileCache.filter { $0.value.cacheable && $0.value.failureWarning == nil }
        try? ParseCacheStore.save(entries, to: cacheURL, calendar: ParseCacheCalendarIdentity(calendar))
    }
}
