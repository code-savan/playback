import AppKit
import SwiftUI
import Combine
import PlaybackCore

/// One player window: picks the engine, owns the controls, keyboard, resume and window sizing.
final class PlayerController: NSWindowController, NSWindowDelegate {
    let model = PlayerModel()
    private(set) var engine: PlayerEngine?
    private let container = PlayerContainerView()
    private var cancellables = Set<AnyCancellable>()
    private var resumeTimer: Timer?
    private(set) var strip: TimelineStrip?
    let controls = ControlsState()
    private var hasSizedForVideo = false
    private var countdownWork: DispatchWorkItem?
    var onClose: ((PlayerController) -> Void)?

    init() {
        let window = PlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.minSize = NSSize(width: 320, height: 180)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.animationBehavior = .documentWindow
        super.init(window: window)
        window.delegate = self
        window.contentView = container
        window.controller = self
        container.controller = self
        let overlay = ControlsOverlay(model: model, controls: controls, actions: self)
        let host = PassthroughHostingView(rootView: AnyView(overlay))
        host.isInteractive = { [weak c = controls] p in c?.isInteractive(p) ?? false }
        container.setOverlay(host)
        container.registerForDraggedTypes([.fileURL])
        window.center()

        controls.onVisibilityChange = { [weak self] visible in
            self?.setTitlebar(visible: visible)
            self?.updateSubtitleLift()
        }
        model.$isPlaying.removeDuplicates().sink { [weak self] playing in
            self?.controls.playStateChanged(playing: playing)
        }.store(in: &cancellables)
        model.$videoSize.removeDuplicates().sink { [weak self] size in self?.videoSizeChanged(size) }.store(in: &cancellables)
        model.$title.sink { [weak window] t in window?.title = t }.store(in: &cancellables)
        model.$toast.compactMap { $0 }.debounce(for: .seconds(2.2), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.model.toast = nil
        }.store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Opening

    func open(_ url: URL, startAt: Double? = nil, forceMPV: Bool = false) {
        saveResume()
        engine?.shutdown()
        strip?.cancel()
        hasSizedForVideo = false

        let useAVF = !forceMPV && AVFEngine.canPlay(url)
        let e: PlayerEngine = useAVF ? AVFEngine(model: model) : MPVEngine(model: model)
        engine = e
        container.setVideoView(e.view)

        model.url = url
        model.title = MediaName(url.deletingPathExtension().lastPathComponent).title
        model.position = 0
        model.duration = 0
        model.audioTracks = []
        model.subtitleTracks = []
        model.subtitleID = nil
        model.audioID = nil
        model.subtitleText = ""
        model.subtitleDelay = 0
        model.isHDRContent = false
        model.hdrNote = ""
        model.errorMessage = nil
        model.canPiP = useAVF && model.canPiP
        window?.representedURL = url
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        if !model.playlist.contains(url) {
            model.playlist = Self.episodes(around: url)
        }

        // Resume where you stopped: play straight away from the saved spot, with a small pill
        // offering Restart for a few seconds.
        let saved = startAt == nil ? ResumeStore.position(for: url) : nil
        let resume = startAt ?? saved ?? 0
        cancelCountdown()
        model.startPaused = false
        e.setVolume(model.volume)
        e.setMuted(model.isMuted)
        e.load(url, startAt: resume)
        model.onEnded = { [weak self] in self?.fileEnded() }
        updateSubtitleLift()
        if let saved { startCountdown(.resume(at: saved), seconds: 5) }

        // Pre-read size so the window opens at the right shape before the first frame.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let info = FrameGrabber(url: url)?.info else { return }
            DispatchQueue.main.async {
                guard let self, self.model.url == url, self.model.videoSize == .zero else { return }
                self.videoSizeChanged(info.displaySize)
            }
        }

        let s = TimelineStrip(url: url)
        strip = s
        s.start { [weak self] in DispatchQueue.main.async { self?.controls.stripVersion += 1 } }

        resumeTimer?.invalidate()
        resumeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.saveResume() }
        showWindow(nil)
        if ProcessInfo.processInfo.environment["PB_FLOAT"] != nil { window?.level = .floating }
        window?.makeKeyAndOrderFront(nil)
        controls.show()
    }

    /// The other episodes of the same show in the same folder, in order. A movie, or a file in a
    /// folder of unrelated videos, gets no playlist.
    static func episodes(around url: URL) -> [URL] {
        let me = MediaName(url.deletingPathExtension().lastPathComponent)
        guard me.episode != nil else { return [] }
        let key = me.title.lowercased()
        let eps = MediaTypes.videos(in: url.deletingLastPathComponent())
            .map { ($0, MediaName($0.deletingPathExtension().lastPathComponent)) }
            .filter { $0.1.episode != nil && $0.1.title.lowercased() == key }
            .sorted { ($0.1.season ?? 0, $0.1.episode ?? 0) < ($1.1.season ?? 0, $1.1.episode ?? 0) }
            .map(\.0)
        return eps.count > 1 ? eps : []
    }

    // MARK: Countdown card (resume / up next)

    private func startCountdown(_ c: Countdown, seconds: Double) {
        countdownWork?.cancel()
        controls.countdownDuration = seconds
        controls.countdownStart = Date()
        controls.countdown = c
        // Resume: the video is already playing, so the pill just goes away. Up next: play it.
        let w = DispatchWorkItem { [weak self] in c.isUpNext ? self?.resumeNow() : self?.cancelCountdown() }
        countdownWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func cancelCountdown() {
        countdownWork?.cancel()
        countdownWork = nil
        controls.countdown = nil
    }

    private func fileEnded() {
        if let url = model.url { ResumeStore.markWatched(url) }
        guard model.hasNext, let i = model.playlistIndex else { controls.show(); return }
        startCountdown(.upNext(model.playlist[i + 1]), seconds: 6)
        controls.show()
    }

    private func saveResume() {
        guard let url = model.url, model.duration > 0 else { return }
        ResumeStore.save(model.position, duration: model.duration, for: url)
    }

    // MARK: Window sizing

    private func videoSizeChanged(_ size: CGSize) {
        guard let window, size.width > 0, size.height > 0 else { return }
        window.contentAspectRatio = size
        guard !hasSizedForVideo, !window.styleMask.contains(.fullScreen) else { return }
        hasSizedForVideo = true
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let scale = window.backingScaleFactor
        var w = size.width / scale, h = size.height / scale
        // Fit within 75% of the screen, at least 640 wide for small videos.
        let maxW = screen.width * 0.75, maxH = screen.height * 0.75
        let fit = min(1, maxW / w, maxH / h)
        w *= fit; h *= fit
        if w < 640 { h *= 640 / w; w = 640 }
        let old = window.frame
        var frame = NSRect(x: old.midX - w / 2, y: old.midY - h / 2, width: w, height: h)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - w)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - h)
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    func setTitlebar(visible: Bool) {
        guard let window else { return }
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(b) else { continue }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                button.animator().alphaValue = visible ? 1 : 0
            }
        }
        if window.styleMask.contains(.fullScreen), !visible { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        saveResume()
        resumeTimer?.invalidate()
        strip?.cancel()
        engine?.shutdown()
        engine = nil
        onClose?(self)
    }

    func windowDidEnterFullScreen(_ notification: Notification) { controls.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { controls.isFullScreen = false }
    func windowWillEnterFullScreen(_ notification: Notification) { window?.contentAspectRatio = NSSize(width: 0, height: 0) }
    func windowWillExitFullScreen(_ notification: Notification) {
        if model.videoSize.width > 0 { window?.contentAspectRatio = model.videoSize }
    }

    // MARK: Drag and drop

    func handleDrop(_ urls: [URL]) -> Bool {
        if let sub = urls.first(where: MediaTypes.isSubtitle) {
            addSubtitle(sub)
            return true
        }
        if let video = urls.first(where: MediaTypes.isPlayable) {
            open(video)
            return true
        }
        return false
    }
}

// MARK: - Actions used by controls, menus and keys

extension PlayerController: PlayerActions {
    func togglePlay() {
        if controls.countdown?.isUpNext == true { resumeNow(); return }
        if controls.countdown != nil { cancelCountdown() }
        // No icon in the middle: pausing brings the controls up, playing lets them fade.
        engine?.togglePlay()
    }
    func seek(by delta: Double) {
        engine?.seek(by: delta)
        let n = Int(abs(delta))
        let symbol = [5, 10, 15, 30, 45, 60, 75, 90].contains(n) ? "\(delta > 0 ? "goforward" : "gobackward").\(n)" : (delta > 0 ? "goforward" : "gobackward")
        controls.flash(symbol)
    }
    func playNext() {
        guard model.hasNext, let i = model.playlistIndex else { model.toast = "Last episode"; return }
        open(model.playlist[i + 1])
    }
    func playPrevious() {
        if model.position > 8 || !model.hasPrevious { seek(to: 0, exact: true); return }
        if let i = model.playlistIndex { open(model.playlist[i - 1]) }
    }
    func play(_ url: URL) { open(url) }
    func resumeNow() {
        let c = controls.countdown
        cancelCountdown()
        model.startPaused = false
        if case .upNext(let next) = c { open(next) } else { engine?.play() }
    }
    func restartFromBeginning() {
        cancelCountdown()
        model.startPaused = false
        seek(to: 0, exact: true)
        engine?.play()
    }
    func cancelUpNext() { cancelCountdown() }
    func showMenu(_ kind: MenuKind) {
        let menu = PlayerMenus.make(kind, model: model, actions: self)
        controls.menuOpen = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        controls.menuOpen = false
        controls.show()
    }
    func seek(to seconds: Double, exact: Bool) {
        model.position = seconds
        engine?.seek(to: seconds, exact: exact)
    }
    func beginScrub() { model.isSeeking = true }
    func endScrub(at seconds: Double) {
        engine?.seek(to: seconds, exact: true)
        model.position = seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.model.isSeeking = false }
    }
    func frameStep(forward: Bool) { engine?.frameStep(forward: forward) }
    func setVolume(_ v: Double) {
        let clamped = min(PlayerModel.maxVolume, max(0, v))
        engine?.setVolume(clamped)
        if model.isMuted, clamped > 0 { engine?.setMuted(false) }
    }
    func changeVolume(by delta: Double) {
        let v = Int(min(PlayerModel.maxVolume, max(0, model.volume + delta)))
        setVolume(Double(v))
        model.toast = v > 100 ? "Volume \(v)%  ·  Boost" : "Volume \(v)%"
    }
    func toggleMute() { engine?.setMuted(!model.isMuted); model.toast = model.isMuted ? "Sound On" : "Muted" }
    func setRate(_ r: Double) { engine?.setRate(r); model.toast = r == 1 ? "Normal Speed" : "Speed \(r.formatted())×" }
    func selectAudio(_ id: String?) { engine?.selectAudio(id) }
    func selectSubtitle(_ id: String?) { engine?.selectSubtitle(id) }
    func nudgeSubtitles(by delta: Double) {
        let v = ((model.subtitleDelay + delta) * 10).rounded() / 10
        engine?.setSubtitleDelay(v)
        model.subtitleDelay = v
        model.toast = v == 0 ? "Subtitles in sync" : String(format: "Subtitles %@%.1f s", v > 0 ? "+" : "", v)
    }
    func resetSubtitleDelay() { engine?.setSubtitleDelay(0); model.subtitleDelay = 0; model.toast = "Subtitles in sync" }
    func setSubtitleScale(_ s: Double) { model.subtitleScale = s; engine?.setSubtitleScale(s) }
    func setSubtitlePosition(_ p: Double) { model.subtitlePosition = p; engine?.setSubtitlePosition(p) }

    func addSubtitle(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        // Apple's player can show SRT/VTT through our renderer; anything else (ASS, PGS, VobSub) needs mpv.
        if engine is AVFEngine, !["srt", "vtt"].contains(ext), let video = model.url {
            let at = model.position
            open(video, startAt: at, forceMPV: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.engine?.addSubtitle(url) }
        } else {
            engine?.addSubtitle(url)
        }
        model.toast = "Added \(url.lastPathComponent)"
    }

    func chooseSubtitleFile() {
        let panel = NSOpenPanel()
        panel.allowedFileTypes = Array(MediaTypes.subtitleExtensions)
        panel.directoryURL = model.url?.deletingLastPathComponent()
        panel.beginSheetModal(for: window!) { r in
            if r == .OK, let u = panel.url { self.addSubtitle(u) }
        }
    }

    func findSubtitlesOnline() {
        guard let window, let video = model.url, window.attachedSheet == nil else { return }
        var sheet: NSWindow?
        let finder = SubtitleFinderModel(video: video, onLoad: { [weak self] file in
            self?.addSubtitle(file)
            self?.model.toast = "Subtitles loaded"
        }, onClose: { [weak window] in
            if let s = sheet { window?.endSheet(s); sheet = nil }
        })
        let host = NSHostingController(rootView: SubtitleFinderView(m: finder))
        let w = NSWindow(contentViewController: host)
        w.appearance = NSAppearance(named: .darkAqua)
        sheet = w
        controls.menuOpen = true
        window.beginSheet(w) { [weak self] _ in self?.controls.menuOpen = false }
    }

    func toggleFullScreen() { window?.toggleFullScreen(nil) }
    func togglePiP() { engine?.togglePiP() }

    func copyFrame() {
        engine?.snapshot { [weak self] image in
            guard let image else { self?.model.toast = "Couldn't copy this frame"; return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            self?.model.toast = "Frame copied"
        }
    }

    func timelineImage(at seconds: Double) -> CGImage? { strip?.frame(near: seconds) }
    func showControls() { controls.show() }
}

extension PlayerController {
    func windowDidResize(_ notification: Notification) { updateSubtitleLift() }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        MPVVideoLayer.windowVisible = window?.occlusionState.contains(.visible) == true ? "yes" : "no"
    }

    /// Keep subtitles drawn by mpv above the floating control bar while it's showing.
    func updateSubtitleLift() {
        guard let engine, let view = window?.contentView else { return }
        let compact = view.bounds.width < 560
        let barHeight: CGFloat = compact ? 150 : 136 // controls block + its bottom inset
        engine.setSubtitleLift(controls.visible ? barHeight : 0, viewHeight: view.bounds.height)
    }
}
