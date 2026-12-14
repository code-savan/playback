import Foundation

/// Remembers where you stopped in each file (last 500 files).
enum ResumeStore {
    private static let key = "resumePositions"
    private static let orderKey = "resumeOrder"

    static func position(for url: URL) -> Double? {
        let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: Double]
        return dict?[url.standardizedFileURL.path]
    }

    static func save(_ seconds: Double, duration: Double, for url: URL) {
        let path = url.standardizedFileURL.path
        var dict = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        var order = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        order.removeAll { $0 == path }
        // Not worth resuming: the first 20 s, or the last 5% / credits.
        let finished = duration > 0 && seconds > duration * 0.95 - 10
        if finished { markWatched(url) }
        if seconds < 20 || finished {
            dict[path] = nil
        } else {
            dict[path] = seconds
            order.append(path)
        }
        while order.count > 500 { dict[order.removeFirst()] = nil }
        UserDefaults.standard.set(dict, forKey: key)
        UserDefaults.standard.set(order, forKey: orderKey)
    }

    // MARK: Watched episodes, so "Play" on a folder picks up the right one.
    private static let watchedKey = "watchedFiles"

    static func isWatched(_ url: URL) -> Bool {
        (UserDefaults.standard.stringArray(forKey: watchedKey) ?? []).contains(url.standardizedFileURL.path)
    }

    static func markWatched(_ url: URL) {
        var w = UserDefaults.standard.stringArray(forKey: watchedKey) ?? []
        let path = url.standardizedFileURL.path
        guard !w.contains(path) else { return }
        w.append(path)
        if w.count > 2000 { w.removeFirst(w.count - 2000) }
        UserDefaults.standard.set(w, forKey: watchedKey)
    }

    /// The episode to play next in a folder: one you're partway through, else the first after the last one you finished.
    static func nextUp(in videos: [URL]) -> URL? {
        if let partway = videos.first(where: { position(for: $0) != nil }) { return partway }
        if let last = videos.lastIndex(where: isWatched), last + 1 < videos.count { return videos[last + 1] }
        return videos.first
    }
}
