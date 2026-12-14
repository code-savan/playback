import AppKit
import AVFoundation
import AVKit
import Combine
import PlaybackCore

/// Plays files Apple's own player handles (MP4/MOV/M4V with H.264, HEVC, ProRes, Dolby Vision, AV1 on newer Macs).
/// Gives the best HDR and Dolby Vision, native Picture in Picture and low power use.
final class AVFEngine: NSObject, PlayerEngine {
    let model: PlayerModel
    let player = AVPlayer()
    private let hostView = AVHostView()
    private var timeObserver: Any?
    private var observers: [NSKeyValueObservation] = []
    private var videoOutput: AVPlayerItemVideoOutput?
    private var pip: AVPictureInPictureController?
    private var externalCues: [SubtitleCue] = []
    private var cueIndexHint = 0
    private var savedSubtitleScale: Double = 1
    private let gain = AudioBoost.Gain()
    var view: NSView { hostView }
    let isPreview: Bool

    init(model: PlayerModel, preview: Bool = false) {
        self.model = model
        self.isPreview = preview
        super.init()
        hostView.playerLayer.player = player
        player.isMuted = preview
        player.preventsDisplaySleepDuringVideoPlayback = !preview
        if preview { player.automaticallyWaitsToMinimizeStalling = false }
        model.engineName = "AVFoundation"
        if !preview, AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: hostView.playerLayer)
            model.canPiP = true
        }

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            guard let self else { return }
            let s = t.seconds
            if !self.model.isSeeking, s.isFinite { self.model.position = s }
            self.updateExternalSubtitle(at: s)
        }
        observers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async { self?.model.isPlaying = p.timeControlStatus != .paused }
        })
        observers.append(player.observe(\.volume, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async { self?.model.volume = Double(p.volume) * 100 }
        })
    }

    /// True when Apple's player can open this file fully (container and video codec).
    static func canPlay(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if MediaTypes.audioExtensions.contains(ext), ["mp3", "m4a", "aac", "wav", "aiff", "alac", "flac"].contains(ext) { return true }
        guard MediaTypes.nativeContainers.contains(ext) else { return false }
        let asset = AVURLAsset(url: url)
        guard asset.isPlayable else { return false }
        // Every video track must be decodable here (e.g. AV1 needs an M3 or later).
        for track in asset.tracks(withMediaType: .video) where !track.isPlayable { return false }
        // Audio codecs Apple can't decode (DTS, TrueHD) go to mpv so there is sound.
        let audio = asset.tracks(withMediaType: .audio)
        if !audio.isEmpty, !audio.contains(where: { $0.isPlayable }) { return false }
        return true
    }

    func shutdown() {
        if let t = timeObserver { player.removeTimeObserver(t) }
        timeObserver = nil
        observers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func load(_ url: URL, startAt: Double) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        videoOutput = output
        observers.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async { self?.itemStatusChanged(item, startAt: startAt) }
        })
        observers.append(item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                if item.presentationSize.width > 0 { self?.model.videoSize = item.presentationSize }
            }
        })
        if !isPreview { AudioBoost.attach(to: item, asset: asset, gain: gain) }
        player.replaceCurrentItem(with: item)
        NotificationCenter.default.addObserver(self, selector: #selector(didEnd), name: .AVPlayerItemDidPlayToEndTime, object: item)
        if !isPreview { readHDR(asset) }
    }

    @objc private func didEnd() { model.isPlaying = false; model.onEnded?() }

    private func itemStatusChanged(_ item: AVPlayerItem, startAt: Double) {
        switch item.status {
        case .readyToPlay:
            let d = item.duration.seconds
            model.duration = d.isFinite ? d : 0
            if startAt > 1 { seek(to: startAt, exact: false) }
            if !isPreview { readTracks(item) }
            if !model.startPaused { player.play() }
        case .failed:
            model.errorMessage = "Couldn't play this file (\(item.error?.localizedDescription ?? "unknown error"))."
        default: break
        }
    }

    private func readHDR(_ asset: AVURLAsset) {
        guard let track = asset.tracks(withMediaType: .video).first else { return }
        var note = ""
        for case let desc as CMFormatDescription in track.formatDescriptions {
            let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] ?? [:]
            let tf = ext[kCVImageBufferTransferFunctionKey as String] as? String
            if tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) { note = "HDR10" }
            if tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) { note = "HLG" }
            let sub = CMFormatDescriptionGetMediaSubType(desc)
            // 'dvh1' / 'dvhe' / 'dvav' / 'dva1' are Dolby Vision sample entries.
            if [0x64766831, 0x64766865, 0x64766176, 0x64766131].contains(sub) { note = "Dolby Vision" }
        }
        if #available(macOS 13.0, *), note.isEmpty, track.hasMediaCharacteristic(.containsHDRVideo) { note = "HDR" }
        model.isHDRContent = !note.isEmpty
        model.hdrNote = note
    }

    // MARK: Tracks

    private func readTracks(_ item: AVPlayerItem) {
        let asset = item.asset
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            model.audioTracks = group.options.enumerated().map { i, o in
                MediaTrack(id: "a\(i)", kind: .audio, title: o.displayName, language: o.extendedLanguageTag ?? o.locale?.languageCode, isExternal: false)
            }
            if let sel = item.currentMediaSelection.selectedMediaOption(in: group), let i = group.options.firstIndex(of: sel) {
                model.audioID = "a\(i)"
            }
        }
        var subs: [MediaTrack] = []
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            subs = group.options.enumerated().map { i, o in
                MediaTrack(id: "s\(i)", kind: .subtitle, title: o.displayName, language: o.extendedLanguageTag ?? o.locale?.languageCode, isExternal: false)
            }
            if let sel = item.currentMediaSelection.selectedMediaOption(in: group), let i = group.options.firstIndex(of: sel) {
                model.subtitleID = "s\(i)"
            }
        }
        model.subtitleTracks = subs + model.subtitleTracks.filter(\.isExternal)
        autoloadSidecarSubtitles()
    }

    /// Picks up "Movie.srt" / "Movie.en.srt" next to "Movie.mp4" like mpv does.
    private func autoloadSidecarSubtitles() {
        guard let url = player.currentItem.flatMap({ ($0.asset as? AVURLAsset)?.url }) else { return }
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
        let dir = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let matches = files.filter { ["srt", "vtt"].contains($0.pathExtension.lowercased()) && $0.lastPathComponent.lowercased().hasPrefix(base) }
        for (n, f) in matches.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
            addExternal(f, select: n == 0 && model.subtitleID == nil)
        }
    }

    func selectAudio(_ id: String?) {
        guard let item = player.currentItem, let id, let i = Int(id.dropFirst()),
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible), i < group.options.count else { return }
        item.select(group.options[i], in: group)
        model.audioID = id
    }

    private var externalTracks: [String: [SubtitleCue]] = [:]

    func selectSubtitle(_ id: String?) {
        guard let item = player.currentItem else { return }
        let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
        externalCues = []
        model.subtitleText = ""
        if let group { item.select(nil, in: group) }
        model.subtitleID = id
        guard let id else { return }
        if id.hasPrefix("x"), let cues = externalTracks[id] {
            externalCues = cues
            cueIndexHint = 0
            updateExternalSubtitle(at: model.position)
        } else if let group, let i = Int(id.dropFirst()), i < group.options.count {
            item.select(group.options[i], in: group)
        }
    }

    func addSubtitle(_ url: URL) { addExternal(url, select: true) }

    private func addExternal(_ url: URL, select: Bool) {
        guard let cues = SubtitleParser.parse(url: url), !cues.isEmpty else {
            model.toast = "Couldn't read \(url.lastPathComponent)"
            return
        }
        let id = "x\(externalTracks.count)"
        externalTracks[id] = cues
        model.subtitleTracks.append(MediaTrack(id: id, kind: .subtitle, title: url.lastPathComponent, language: nil, isExternal: true))
        if select { selectSubtitle(id) }
    }

    private func updateExternalSubtitle(at seconds: Double) {
        guard !externalCues.isEmpty else { return }
        let t = seconds - model.subtitleDelay
        let text = SubtitleParser.text(in: externalCues, at: t, hint: &cueIndexHint)
        if text != model.subtitleText { model.subtitleText = text }
    }

    // MARK: Playback

    func play() {
        if let item = player.currentItem, item.currentTime() >= item.duration - CMTime(value: 1, timescale: 4) {
            player.seek(to: .zero)
        }
        player.rate = Float(model.rate)
    }
    func pause() { player.pause() }

    func seek(to seconds: Double, exact: Bool) {
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        let tol = exact ? CMTime.zero : CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: tol, toleranceAfter: tol)
        updateExternalSubtitle(at: seconds)
    }

    func frameStep(forward: Bool) {
        player.pause()
        player.currentItem?.step(byCount: forward ? 1 : -1)
    }

    func setRate(_ rate: Double) {
        model.rate = rate
        if model.isPlaying { player.rate = Float(rate) }
    }
    func setVolume(_ volume: Double) {
        // AVPlayer stops at 100%; anything above goes through the boost tap.
        player.volume = Float(min(volume, 100) / 100)
        gain.value = Float(max(volume, 100) / 100)
        model.volume = volume
    }
    func setMuted(_ muted: Bool) { player.isMuted = muted; model.isMuted = muted }
    func setSubtitleDelay(_ seconds: Double) {
        model.subtitleDelay = seconds
        cueIndexHint = 0
        updateExternalSubtitle(at: model.position)
    }
    func setSubtitleScale(_ scale: Double) { model.subtitleScale = scale }
    func setSubtitlePosition(_ percent: Double) { model.subtitlePosition = percent }

    func togglePiP() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    func snapshot(completion: @escaping (NSImage?) -> Void) {
        guard let output = videoOutput, let item = player.currentItem else { return completion(nil) }
        let t = item.currentTime()
        if let buffer = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            let ci = CIImage(cvPixelBuffer: buffer)
            let rep = NSCIImageRep(ciImage: ci)
            let img = NSImage(size: rep.size)
            img.addRepresentation(rep)
            return completion(img)
        }
        // Fall back to a decode at the exact time.
        let gen = AVAssetImageGenerator(asset: item.asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: t)]) { _, cg, _, _, _ in
            DispatchQueue.main.async { completion(cg.map { NSImage(cgImage: $0, size: .zero) }) }
        }
    }
}

/// Layer-backed view whose layer is an AVPlayerLayer.
final class AVHostView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { true }
}
