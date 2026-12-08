import Foundation

extension ClaudeJSONLParser {
    /// Each app identity, including disposable performance builds, owns its own cache.
    public static var defaultCacheURL: URL? {
        ParseCacheStore.defaultURL(fileName: "claude-parse-cache.plist")
    }

    func loadPersistentCacheIfNeeded() {
        guard !loadedPersistentCache else { return }
        loadedPersistentCache = true
        guard let entries = ParseCacheStore.load([String: FileCacheEntry].self,
                                                 from: cacheURL, calendar: calendarIdentity,
                                                 onUpgrade: { cacheDiscardedForUpgrade = true }),
              entries.values.allSatisfy({
                  $0.byteOffset <= $0.observedSize && $0.malformedCount >= 0
                      && ($0.byteOffset == 0 ? $0.continuityTail.isEmpty : $0.continuityTail.count == 32)
              }) else { return }
        fileCache = entries
        didMutateFileCache()
        // A loaded cache needs no rewrite until a file changes or disappears.
        persistedGeneration = fileCacheGeneration
    }

    /// Parser actors run on the cooperative executor, so encoding and atomic I/O never
    /// block the main actor. No task is detached: refresh completion includes the write.
    func persistCache(generation: UInt64, now: Date) {
        guard let cacheURL, persistedGeneration != generation else { return }
        // Watchers can refresh every few seconds. Checkpoint at launch, then at most
        // once per five minutes; the ordinary append path safely catches up on relaunch.
        if let lastPersistedAt, now.timeIntervalSince(lastPersistedAt) < 300 { return }
        // Throttle failed encodes too: an oversized cache is still dirty, but
        // repeatedly encoding it on every watcher event cannot make it fit.
        lastPersistedAt = now
        do {
            try ParseCacheStore.save(fileCache, to: cacheURL, calendar: calendarIdentity)
            persistedGeneration = generation
        } catch {
            // A cache is disposable. The successful parse remains usable; retry saving
            // after the checkpoint interval, preserving the last good file.
        }
    }
}
