import AppKit
import QuickLookThumbnailing
import PlaybackCore

/// Finder icons for videos macOS can't read itself (MKV, WebM, AVI, ...): a real frame from the video.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let pixels = max(request.maximumSize.width, request.maximumSize.height) * max(request.scale, 1)
        guard let grabber = FrameGrabber(url: request.fileURL) else {
            return handler(nil, CocoaError(.fileReadCorruptFile))
        }
        let d = grabber.info.duration
        let t = d > 60 ? d * 0.1 : d / 2
        guard let (image, _) = grabber.image(at: t, maxSize: CGSize(width: pixels, height: pixels)) else {
            return handler(nil, CocoaError(.fileReadCorruptFile))
        }
        let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
        var size = request.maximumSize
        if aspect >= 1 { size.height = size.width / aspect } else { size.width = size.height * aspect }
        let reply = QLThumbnailReply(contextSize: size, currentContextDrawing: {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(origin: .zero, size: size))
            return true
        })
        reply.extensionBadge = request.fileURL.pathExtension.uppercased()
        handler(reply, nil)
    }
}
