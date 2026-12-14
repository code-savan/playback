import Foundation
import CoreGraphics
import CThumb

/// Facts about a video file, read without decoding the whole thing.
public struct VideoInfo: Sendable {
    public var duration: Double
    public var width: Int
    public var height: Int
    public var rotation: Int
    public var isHDR: Bool
    public var codec: String

    /// Size as shown on screen, rotation applied.
    public var displaySize: CGSize {
        rotation % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
    }
}

/// Grabs still frames from any file FFmpeg can read (MKV, WebM, AVI, MP4...).
/// Not thread-safe: use one grabber per queue.
public final class FrameGrabber {
    private let handle: OpaquePointer
    public let info: VideoInfo

    public init?(url: URL) {
        guard let h = url.withUnsafeFileSystemRepresentation({ p in p.flatMap { pb_thumb_open($0) } }) else { return nil }
        handle = h
        var i = pb_thumb_info()
        pb_thumb_get_info(h, &i)
        info = VideoInfo(duration: i.duration, width: Int(i.width), height: Int(i.height),
                         rotation: Int(i.rotation), isHDR: i.is_hdr != 0,
                         codec: i.codec.map { String(cString: $0) } ?? "")
    }

    deinit { pb_thumb_close(handle) }

    /// Frame at `seconds`, fitting `maxSize` (in pixels, after rotation).
    public func image(at seconds: Double, maxSize: CGSize, exact: Bool = false) -> (CGImage, Double)? {
        let rotated = info.rotation % 180 != 0
        let w = Int32(rotated ? maxSize.height : maxSize.width)
        let h = Int32(rotated ? maxSize.width : maxSize.height)
        var f = pb_thumb_frame()
        guard pb_thumb_frame_at(handle, max(0, seconds), w, h, exact ? 1 : 0, &f) == 0, let data = f.data else { return nil }
        defer { pb_thumb_free_frame(&f) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: data, width: Int(f.width), height: Int(f.height), bitsPerComponent: 8,
                                  bytesPerRow: Int(f.stride), space: space, bitmapInfo: info.rawValue),
              let img = ctx.makeImage() else { return nil }
        return (Self.rotate(img, degrees: self.info.rotation) ?? img, f.pts)
    }

    static func rotate(_ img: CGImage, degrees: Int) -> CGImage? {
        guard degrees % 360 != 0 else { return img }
        let swap = degrees % 180 != 0
        let w = swap ? img.height : img.width
        let h = swap ? img.width : img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        ctx.rotate(by: -CGFloat(degrees) * .pi / 180)
        ctx.draw(img, in: CGRect(x: -CGFloat(img.width) / 2, y: -CGFloat(img.height) / 2,
                                 width: CGFloat(img.width), height: CGFloat(img.height)))
        return ctx.makeImage()
    }
}
