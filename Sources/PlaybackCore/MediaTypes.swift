import Foundation

public enum MediaTypes {
    /// Files we list in folders and accept on drop.
    public static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "webm", "avi", "wmv", "flv", "ts", "m2ts", "mts",
        "mpg", "mpeg", "vob", "ogv", "3gp", "3g2", "f4v", "rmvb", "rm", "asf", "divx", "mxf",
    ]
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "aiff", "alac", "wma"]
    public static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup"]

    /// Containers Apple's own player opens. The final say is a playability check on the file.
    public static let nativeContainers: Set<String> = ["mp4", "m4v", "mov", "3gp", "3g2"]

    public static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(url.pathExtension.lowercased()) }
    public static func isPlayable(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return videoExtensions.contains(e) || audioExtensions.contains(e)
    }
    public static func isSubtitle(_ url: URL) -> Bool { subtitleExtensions.contains(url.pathExtension.lowercased()) }

    /// Video files directly inside a folder, sorted like Finder.
    public static func videos(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter(isVideo).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
}

public enum TimeFormat {
    public static func string(_ seconds: Double, showHours: Bool? = nil) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 || showHours == true { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }
}
