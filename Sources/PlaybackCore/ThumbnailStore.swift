import Foundation
import CoreGraphics
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

/// On-disk cache for posters and timeline strips in ~/Library/Caches/Playback.
public enum ThumbnailStore {
    public static var root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Playback/Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Stable key for a file version: path + size + modification date.
    public static func key(for url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let raw = "\(url.standardizedFileURL.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    public static func readJPEG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.78) {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dst)
    }
}

/// Poster frame + duration for a file (folder grid, Finder thumbnails).
public struct Poster: Sendable {
    public let image: CGImage
    public let duration: Double
    public let isHDR: Bool
}

public enum PosterMaker {
    public static func poster(for url: URL, maxSize: CGSize = CGSize(width: 640, height: 360)) -> Poster? {
        let key = ThumbnailStore.key(for: url)
        let img = ThumbnailStore.root.appendingPathComponent("\(key)-poster.jpg")
        let meta = ThumbnailStore.root.appendingPathComponent("\(key)-poster.json")
        if let cached = ThumbnailStore.readJPEG(img),
           let data = try? Data(contentsOf: meta),
           let m = try? JSONDecoder().decode(Meta.self, from: data) {
            return Poster(image: cached, duration: m.duration, isHDR: m.hdr)
        }
        guard let g = FrameGrabber(url: url) else { return nil }
        let d = g.info.duration
        // 10% in skips black intros and title cards; short clips use their middle.
        let t = d > 60 ? d * 0.1 : d * 0.5
        guard let (frame, _) = g.image(at: t, maxSize: maxSize) ?? g.image(at: 0, maxSize: maxSize) else { return nil }
        ThumbnailStore.writeJPEG(frame, to: img)
        if let data = try? JSONEncoder().encode(Meta(duration: d, hdr: g.info.isHDR)) { try? data.write(to: meta) }
        return Poster(image: frame, duration: d, isHDR: g.info.isHDR)
    }

    struct Meta: Codable { var duration: Double; var hdr: Bool }
}

/// Small frames across a whole video for the timeline hover preview.
/// Frames arrive progressively: coarse pass first so the whole bar is useful fast, then fills in.
public final class TimelineStrip: @unchecked Sendable {
    public let url: URL
    public private(set) var interval: Double = 5
    private var frames: [Int: CGImage] = [:]
    private let lock = NSLock()
    private var cancelled = false
    private let queue = DispatchQueue(label: "playback.timeline-strip", qos: .utility)

    public init(url: URL) { self.url = url }

    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    /// Nearest cached frame to `seconds`, if any is ready.
    public func frame(near seconds: Double) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        guard !frames.isEmpty else { return nil }
        let i = Int((seconds / interval).rounded())
        if let f = frames[i] { return f }
        // Search outward for the closest ready frame.
        for d in 1...max(1, frames.count * 2) {
            if let f = frames[i - d] ?? frames[i + d] { return f }
            if d > 400 { break }
        }
        return nil
    }

    public func start(onProgress: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            guard let g = FrameGrabber(url: url), g.info.duration > 1 else { return }
            let d = g.info.duration
            interval = min(10, max(2, d / 240))
            let count = Int(d / interval) + 1
            let dir = ThumbnailStore.root.appendingPathComponent(ThumbnailStore.key(for: url) + "-strip", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let size = CGSize(width: 320, height: 320)

            // Passes: every 8th, every 4th, every 2nd, all.
            var done = Set<Int>()
            for step in [8, 4, 2, 1] {
                var batch = 0
                for i in stride(from: 0, to: count, by: step) where !done.contains(i) {
                    lock.lock(); let stop = cancelled; lock.unlock()
                    if stop { return }
                    done.insert(i)
                    let file = dir.appendingPathComponent("\(i).jpg")
                    var img = ThumbnailStore.readJPEG(file)
                    if img == nil, let (f, _) = g.image(at: Double(i) * interval, maxSize: size) {
                        img = f
                        ThumbnailStore.writeJPEG(f, to: file, quality: 0.7)
                    }
                    if let img {
                        lock.lock(); frames[i] = img; lock.unlock()
                    }
                    batch += 1
                    if batch % 12 == 0 { onProgress() }
                }
                onProgress()
            }
        }
    }

    /// Exact frame at a time, decoded on demand (sharp preview after the cursor rests).
    public func exactFrame(at seconds: Double, maxSize: CGSize) -> CGImage? {
        FrameGrabber(url: url)?.image(at: seconds, maxSize: maxSize, exact: true)?.0
    }
}
