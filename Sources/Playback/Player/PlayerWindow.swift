import AppKit
import SwiftUI
import PlaybackCore

protocol PlayerActions: AnyObject {
    func togglePlay()
    func seek(by delta: Double)
    func seek(to seconds: Double, exact: Bool)
    func beginScrub()
    func endScrub(at seconds: Double)
    func frameStep(forward: Bool)
    func setVolume(_ v: Double)
    func changeVolume(by delta: Double)
    func toggleMute()
    func setRate(_ r: Double)
    func selectAudio(_ id: String?)
    func selectSubtitle(_ id: String?)
    func nudgeSubtitles(by delta: Double)
    func resetSubtitleDelay()
    func setSubtitleScale(_ s: Double)
    func setSubtitlePosition(_ p: Double)
    func chooseSubtitleFile()
    func findSubtitlesOnline()
    func toggleFullScreen()
    func togglePiP()
    func copyFrame()
    func timelineImage(at seconds: Double) -> CGImage?
    func showControls()
    func playNext()
    func playPrevious()
    func play(_ url: URL)
    func resumeNow()
    func restartFromBeginning()
    func cancelUpNext()
    func showMenu(_ kind: MenuKind)
}

enum MenuKind { case subtitles, audio, speed, episodes }

/// What the floating card above the bar is counting down to.
enum Countdown: Equatable {
    case resume(at: Double)        // already playing from the saved spot; a small pill offers Restart
    case upNext(URL)               // file ended, next episode starts when the ring runs out

    var isUpNext: Bool { if case .upNext = self { return true }; return false }
}

/// Shows/hides the controls: visible on mouse move, hidden after 2.5 s of stillness while playing.
/// Pointer location in overlay coordinates, kept apart so mouse moves only redraw the timeline.
final class PointerState: ObservableObject {
    @Published var location: CGPoint?
}

final class ControlsState: ObservableObject {
    @Published var visible = true
    @Published var isFullScreen = false
    @Published var flashIcon: String?
    @Published var flashID = 0
    @Published var countdown: Countdown?
    @Published var countdownStart = Date()
    var countdownDuration: Double = 3
    @Published var stripVersion = 0
    @Published var pointerInBar = false { didSet { scheduleHide() } }
    @Published var menuOpen = false { didSet { scheduleHide() } }
    /// Frames (overlay coordinates, top-left origin) of the parts of the overlay that take clicks.
    var regions: [String: CGRect] = [:]
    let pointer = PointerState()

    func isInteractive(_ p: CGPoint) -> Bool {
        guard visible || countdown != nil else { return false }
        return regions.contains { id, r in (visible || id == "countdown") && r.insetBy(dx: -2, dy: -2).contains(p) }
    }
    var isPlaying = false
    var onVisibilityChange: ((Bool) -> Void)?
    private var hideWork: DispatchWorkItem?

    func show() {
        if !visible {
            visible = true
            onVisibilityChange?(true)
        }
        scheduleHide()
    }

    func hideNow() {
        if let p = pointer.location, isInteractive(p) { scheduleHide(); return }
        guard visible, isPlaying, countdown?.isUpNext != true, !pointerInBar, !menuOpen, ProcessInfo.processInfo.environment["PB_NOHIDE"] == nil else { return }
        visible = false
        onVisibilityChange?(false)
    }

    func scheduleHide() {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hideNow() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }

    func playStateChanged(playing: Bool) {
        isPlaying = playing
        if playing { scheduleHide() } else { show() }
    }

    func flash(_ symbol: String) {
        flashIcon = symbol
        flashID += 1
    }
}

final class PlayerWindow: NSWindow {
    weak var controller: PlayerController?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let c = controller else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)
        c.showControls()
        switch event.keyCode {
        case 49: c.togglePlay()  // space
        case 123: option ? c.frameStep(forward: false) : c.seek(by: shift ? -60 : -10)  // ← back 10 s (⇧ 1 min)
        case 124: option ? c.frameStep(forward: true) : c.seek(by: shift ? 60 : 10)     // → forward 10 s (⇧ 1 min)
        case 126: c.changeVolume(by: 5)                           // ↑
        case 125: c.changeVolume(by: -5)                          // ↓
        case 53: if styleMask.contains(.fullScreen) { toggleFullScreen(nil) }  // esc
        case 36: c.toggleFullScreen()                              // return
        default:
            guard let ch = event.charactersIgnoringModifiers?.lowercased(), !event.modifierFlags.contains(.command) else {
                return super.keyDown(with: event)
            }
            switch ch {
            case "f": c.toggleFullScreen()
            case "m": c.toggleMute()
            case "k": c.togglePlay()
            case "j": c.seek(by: -10)
            case "l": c.seek(by: 10)
            case "n": c.playNext()
            case "b": c.playPrevious()
            case ",": c.frameStep(forward: false)
            case ".": c.frameStep(forward: true)
            case "[": c.nudgeSubtitles(by: -0.1)
            case "]": c.nudgeSubtitles(by: 0.1)
            case "\\": c.resetSubtitleDelay()
            case "p": c.togglePiP()
            case let d where d.count == 1 && "0123456789".contains(d):
                let pct = Double(d)! / 10
                c.seek(to: c.model.duration * pct, exact: false)
            default: super.keyDown(with: event)
            }
        }
    }
}

/// Hosts the video view underneath the SwiftUI controls and handles clicks, drags and file drops.
final class PlayerContainerView: NSView {
    weak var controller: PlayerController?
    private var videoView: NSView?
    private var overlay: NSView?
    private var tracking: NSTrackingArea?
    private var mouseDownEvent: NSEvent?
    private var didDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    func setVideoView(_ v: NSView) {
        videoView?.removeFromSuperview()
        v.frame = bounds
        v.autoresizingMask = [.width, .height]
        if let overlay { addSubview(v, positioned: .below, relativeTo: overlay) } else { addSubview(v) }
        videoView = v
    }

    func setOverlay(_ v: NSView) {
        v.frame = bounds
        v.autoresizingMask = [.width, .height]
        addSubview(v)
        overlay = v
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        updatePointer(event)
        controller?.showControls()
    }
    override func mouseEntered(with event: NSEvent) {
        updatePointer(event)
        controller?.showControls()
    }
    override func mouseExited(with event: NSEvent) {
        controller?.controls.pointer.location = nil
        controller?.controls.hideNow()
    }

    private func updatePointer(_ event: NSEvent) {
        guard let o = overlay else { return }
        var p = o.convert(event.locationInWindow, from: nil)
        if !o.isFlipped { p.y = o.bounds.height - p.y }
        let ptr = controller?.controls.pointer
        if ptr?.location != p { ptr?.location = p }
    }

    // A click on the picture only brings the controls back; play/pause lives on the button and Space.
    // Double-click toggles full screen; dragging moves the window.
    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        didDrag = false
        if event.clickCount == 2 { controller?.toggleFullScreen() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let down = mouseDownEvent, window?.styleMask.contains(.fullScreen) == false else { return }
        didDrag = true
        window?.performDrag(with: down)
    }

    override func mouseUp(with event: NSEvent) {
        if !didDrag { controller?.showControls() }
    }

    // Drag and drop of videos and subtitle files.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return controller?.handleDrop(urls) ?? false
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// SwiftUI host that lets clicks on empty areas fall through to the video view.
final class PassthroughHostingView: NSHostingView<AnyView> {
    var isInteractive: ((CGPoint) -> Bool)?
    override func hitTest(_ point: NSPoint) -> NSView? {
        var p = convert(point, from: superview)
        if !isFlipped { p.y = bounds.height - p.y }
        guard isInteractive?(p) == true else { return nil }
        return super.hitTest(point) ?? self
    }
    override var mouseDownCanMoveWindow: Bool { false }
    // Lay the overlay out edge to edge so SwiftUI frames match this view's coordinates (no title-bar inset).
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var acceptsFirstResponder: Bool { false }
}
