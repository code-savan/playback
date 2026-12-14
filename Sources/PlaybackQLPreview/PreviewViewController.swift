import AppKit
import Quartz
import PlaybackCore

/// Space-bar preview for videos macOS can't open itself: a large frame plus the essentials.
final class PreviewViewController: NSViewController, QLPreviewingController {
    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let shade = NSVisualEffectView()
        shade.material = .hudWindow
        shade.blendingMode = .withinWindow
        shade.state = .active
        shade.wantsLayer = true
        shade.layer?.cornerRadius = 12
        shade.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.72)
        let stack = NSStackView(views: [titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(imageView)
        root.addSubview(shade)
        shade.addSubview(stack)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: root.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            shade.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            shade.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            shade.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: shade.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: shade.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: shade.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: shade.bottomAnchor, constant: -10),
        ])
        view = root
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        guard let grabber = FrameGrabber(url: url) else { return handler(CocoaError(.fileReadCorruptFile)) }
        let info = grabber.info
        let d = info.duration
        let t = d > 60 ? d * 0.1 : d / 2
        if let (image, _) = grabber.image(at: t, maxSize: CGSize(width: 1920, height: 1920)) {
            imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            let s = info.displaySize
            if s.width > 0, s.height > 0 {
                let scale = min(1, 1100 / max(s.width, s.height))
                preferredContentSize = NSSize(width: s.width * scale, height: s.height * scale)
            }
        }
        titleLabel.stringValue = url.lastPathComponent
        var parts = [TimeFormat.string(d), "\(Int(info.displaySize.width))×\(Int(info.displaySize.height))", info.codec.uppercased()]
        if info.isHDR { parts.append("HDR") }
        detailLabel.stringValue = parts.joined(separator: "  ·  ") + "   —   Open in Playback to watch"
        handler(nil)
    }
}
