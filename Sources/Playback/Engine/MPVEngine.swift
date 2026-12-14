import AppKit
import OpenGL.GL3
import CMPV

/// Plays everything Apple's player can't (MKV, WebM, VP9, DTS, ASS styling...) through libmpv.
final class MPVEngine: PlayerEngine {
    let model: PlayerModel
    private(set) var mpv: OpaquePointer!
    private let videoLayer: MPVVideoLayer
    private let hostView: MPVHostView
    private let eventQueue = DispatchQueue(label: "playback.mpv.events")
    private var pendingStart: Double = 0
    private var isShutDown = false
    private var lastDebugTick = -1
    // Last values seen in property events. The event thread never reads mpv synchronously:
    // a blocking read while a file is loading can deadlock against mpv's core.
    private var dw: Int64 = 0, dh: Int64 = 0
    private var gamma = "", hasDV = false
    private let debugStart = Date()
    var view: NSView { hostView }
    /// Muted, no subtitles, no resume. Used by the folder grid hover preview.
    let isPreview: Bool

    init(model: PlayerModel, preview: Bool = false) {
        self.model = model
        self.isPreview = preview
        let handle = mpv_create()!
        func opt(_ k: String, _ v: String) { mpv_set_option_string(handle, k, v) }
        opt("config", "no")
        opt("terminal", "no")
        opt("msg-level", "all=warn")
        if let path = ProcessInfo.processInfo.environment["PB_MPVLOG"] { opt("log-file", path) }
        // Playback is the whole UI: no user mpv config, no built-in Lua scripts (they also slow start-up).
        opt("config", "no")
        opt("load-scripts", "no")
        opt("ytdl", "no")
        for s in ["load-stats-overlay", "load-console", "load-auto-profiles", "load-select",
                  "load-positioning", "load-commands", "load-context-menu", "input-builtin-bindings"] { opt(s, "no") }
        opt("vo", "libmpv")
        opt("hwdec", "auto-safe")
        opt("keep-open", "yes")
        opt("volume-max", "300")
        opt("idle", "yes")
        opt("input-default-bindings", "no")
        opt("input-vo-keyboard", "no")
        opt("osc", "no")
        opt("osd-level", "0")
        opt("audio-client-name", "Playback")
        opt("screenshot-directory", NSTemporaryDirectory())
        opt("screenshot-format", "png")
        opt("hr-seek", "yes")
        opt("hr-seek-framedrop", "yes")
        // Picture quality: sharper upscaling than VLC's bilinear, no banding in dark gradients
        // (common in x265 rips), correct linear-light downscaling, dithered output.
        // spline36: sharp like lanczos but light enough for 10-bit HEVC on older Macs (ewa_* dropped frames).
        opt("scale", "spline36")
        opt("cscale", "spline36")
        opt("dscale", "mitchell")
        opt("correct-downscaling", "yes")
        opt("linear-downscaling", "yes")
        opt("sigmoid-upscaling", "yes")
        opt("deband", "yes")
        opt("dither-depth", "auto")
        // Subtitles, streaming-service style: medium white text, thin dark edge and a soft shadow,
        // never a box. Styled subtitle files are brought into line too.
        opt("sub-auto", "fuzzy")
        opt("sub-font", "Helvetica Neue Medium")
        opt("sub-bold", "no")
        opt("sub-font-size", "36")
        opt("sub-color", "#FFFFFFFF")
        opt("sub-border-style", "outline-and-shadow")
        opt("sub-border-size", "1.4")
        opt("sub-border-color", "#E6000000")
        opt("sub-shadow-offset", "1.2")
        opt("sub-shadow-color", "#8C000000")
        opt("sub-blur", "0.5")
        opt("sub-spacing", "0.2")
        opt("sub-margin-y", "36")
        opt("sub-ass-override", "force")
        opt("sub-ass-force-margins", "yes")
        // Pick audio/subtitle tracks in the Mac's own languages, even when the file doesn't flag a default.
        let langs = Locale.preferredLanguages.compactMap { $0.split(separator: "-").first.map(String.init) }
        var codes: [String] = []
        for l in langs {
            codes.append(l)
            if let three = Locale(identifier: l).languageCode.flatMap({ MPVEngine.iso3[$0] }) { codes.append(three) }
        }
        opt("slang", codes.joined(separator: ","))
        opt("alang", codes.joined(separator: ","))
        opt("subs-with-matching-audio", "yes")
        // Tone-map HDR nicely on SDR screens; HDR screens are switched to PQ output in MPVVideoLayer.
        opt("tone-mapping", "auto")
        opt("hdr-compute-peak", "yes")
        opt("target-colorspace-hint", "yes")
        if preview {
            opt("mute", "yes")
            opt("sid", "no")
            opt("aid", "no")
            opt("hwdec", "auto-safe")
        }
        mpv_initialize(handle)

        videoLayer = MPVVideoLayer()
        hostView = MPVHostView(layer: videoLayer)
        mpv = handle
        videoLayer.attach(mpv: handle)

        for (name, format) in [("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE),
                               ("pause", MPV_FORMAT_FLAG), ("volume", MPV_FORMAT_DOUBLE),
                               ("mute", MPV_FORMAT_FLAG), ("speed", MPV_FORMAT_DOUBLE),
                               ("dwidth", MPV_FORMAT_INT64), ("dheight", MPV_FORMAT_INT64),
                               ("track-list", MPV_FORMAT_STRING), ("aid", MPV_FORMAT_STRING),
                               ("sid", MPV_FORMAT_STRING), ("sub-delay", MPV_FORMAT_DOUBLE),
                               ("video-params/gamma", MPV_FORMAT_STRING),
                               ("video-params/primaries", MPV_FORMAT_STRING),
                               ("current-tracks/video/dolby-vision-profile", MPV_FORMAT_STRING),
                               ("eof-reached", MPV_FORMAT_FLAG)] {
            mpv_observe_property(mpv, 0, name, format)
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        mpv_set_wakeup_callback(mpv, { ctx in
            guard let ctx else { return }
            let engine = Unmanaged<MPVEngine>.fromOpaque(ctx).takeUnretainedValue()
            engine.eventQueue.async { engine.drainEvents() }
        }, ctx)
        DispatchQueue.main.async { model.engineName = "mpv" }
    }

    deinit { shutdown() }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        mpv_set_wakeup_callback(mpv, nil, nil)
        videoLayer.detach()
        let handle = mpv
        eventQueue.async { mpv_terminate_destroy(handle) }
    }

    // MARK: Commands

    private func command(_ args: [String]) {
        guard !isShutDown else { return }
        var cargs = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        cargs.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) {
                _ = mpv_command_async(mpv, 0, $0)
            }
        }
    }

    private func set(_ name: String, _ value: String) {
        guard !isShutDown else { return }
        mpvSetAsync(mpv, name, value)
    }

    func load(_ url: URL, startAt: Double) {
        pendingStart = startAt
        let opts = startAt > 1 ? "start=\(startAt)" : ""
        // mpv 0.38+: loadfile <url> <flags> <index> <options>
        set("pause", model.startPaused ? "yes" : "no")
        command(["loadfile", url.isFileURL ? url.path : url.absoluteString, "replace", "-1", opts])
    }

    func play() { set("pause", "no") }
    func pause() { set("pause", "yes") }
    func seek(to seconds: Double, exact: Bool) {
        command(["seek", String(format: "%.3f", seconds), exact ? "absolute+exact" : "absolute+keyframes"])
    }
    /// Relative and exact: keyframe snapping on long-GOP files (x265 rips) could land *behind* the
    /// current spot, which looked like the skip did nothing.
    func seek(by delta: Double) {
        let target = min(max(0, model.position + delta), max(0, model.duration - 0.5))
        model.position = target
        command(["seek", String(format: "%.3f", delta), "relative+exact"])
    }
    func frameStep(forward: Bool) { command([forward ? "frame-step" : "frame-back-step"]) }
    func setRate(_ rate: Double) { set("speed", String(rate)) }
    func setVolume(_ volume: Double) { set("volume", String(volume)) }
    func setMuted(_ muted: Bool) { set("mute", muted ? "yes" : "no") }
    func selectAudio(_ id: String?) { set("aid", id ?? "no") }
    func selectSubtitle(_ id: String?) { set("sid", id ?? "no") }
    func addSubtitle(_ url: URL) { command(["sub-add", url.path, "select"]) }
    func setSubtitleDelay(_ seconds: Double) { set("sub-delay", String(seconds)) }
    func setSubtitleScale(_ scale: Double) { set("sub-scale", String(scale)) }
    func setSubtitlePosition(_ percent: Double) { set("sub-pos", String(Int(percent))) }
    func setSubtitleLift(_ points: CGFloat, viewHeight: CGFloat) {
        // sub-margin-y is measured against a 720-line canvas, whatever the window size.
        let base: CGFloat = 36
        let extra = viewHeight > 0 ? points / viewHeight * 720 : 0
        set("sub-margin-y", String(Int(base + extra)))
    }
    func togglePiP() {}

    func snapshot(completion: @escaping (NSImage?) -> Void) {
        let file = NSTemporaryDirectory() + "playback-frame-\(UUID().uuidString).png"
        eventQueue.async { [self] in
            guard !isShutDown else { return }
            let names: [String] = ["screenshot-to-file", file, "video"]
            let strs: [UnsafeMutablePointer<CChar>] = names.map { strdup($0)! }
            defer { strs.forEach { free($0) } }
            var args: [UnsafePointer<CChar>?] = strs.map { UnsafePointer($0) }
            args.append(nil)
            let r = args.withUnsafeMutableBufferPointer { mpv_command(mpv, $0.baseAddress) }
            let img = r >= 0 ? NSImage(contentsOfFile: file) : nil
            try? FileManager.default.removeItem(atPath: file)
            DispatchQueue.main.async { completion(img) }
        }
    }

    // MARK: Events

    private func drainEvents() {
        while !isShutDown {
            guard let ev = mpv_wait_event(mpv, 0) else { return }
            let e = ev.pointee
            switch e.event_id {
            case MPV_EVENT_NONE: return
            case MPV_EVENT_SHUTDOWN: return
            case MPV_EVENT_PROPERTY_CHANGE:
                let p = e.data.assumingMemoryBound(to: mpv_event_property.self).pointee
                handleProperty(p)
            case MPV_EVENT_END_FILE:
                let info = e.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if info.reason == MPV_END_FILE_REASON_ERROR {
                    let msg = String(cString: mpv_error_string(info.error))
                    DispatchQueue.main.async { self.model.errorMessage = "Couldn't play this file (\(msg))." }
                }
            case MPV_EVENT_FILE_LOADED:
                DispatchQueue.main.async { self.model.errorMessage = nil }
            default: break
            }
        }
    }

    private func handleProperty(_ p: mpv_event_property) {
        let name = String(cString: p.name)
        func double() -> Double? { p.format == MPV_FORMAT_DOUBLE ? p.data.assumingMemoryBound(to: Double.self).pointee : nil }
        func flag() -> Bool? { p.format == MPV_FORMAT_FLAG ? p.data.assumingMemoryBound(to: Int32.self).pointee != 0 : nil }
        func int() -> Int64? { p.format == MPV_FORMAT_INT64 ? p.data.assumingMemoryBound(to: Int64.self).pointee : nil }
        func string() -> String? {
            guard p.format == MPV_FORMAT_STRING, let s = p.data.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee else { return nil }
            return String(cString: s)
        }
        let m = model
        switch name {
        case "time-pos": if let v = double(), MPVEngine.debug, Int(v * 2) != lastDebugTick {
            lastDebugTick = Int(v * 2)
            let f = ["frame-drop-count", "decoder-frame-drop-count", "vo-delayed-frame-count", "estimated-vf-fps", "display-fps", "hwdec-current", "avsync"].map { "\($0)=\(getString($0) ?? "-")" }
            FileHandle.standardError.write("vis=\(MPVVideoLayer.windowVisible) upd=\(MPVVideoLayer.updateCount) disp=\(MPVVideoLayer.displayCount) draw=\(MPVVideoLayer.drawCount) t=\(String(format: "%.2f", v)) wall=\(String(format: "%.2f", Date().timeIntervalSince(debugStart))) \(f.joined(separator: " "))\n".data(using: .utf8)!)
        }
        if case "time-pos" = name, let v = double() { DispatchQueue.main.async { if !m.isSeeking { m.position = v } } }
        case "duration": if let v = double() { DispatchQueue.main.async { m.duration = v } }
        case "pause": if let v = flag() { DispatchQueue.main.async { m.isPlaying = !v } }
        case "volume": if let v = double() { DispatchQueue.main.async { m.volume = v } }
        case "mute": if let v = flag() { DispatchQueue.main.async { m.isMuted = v } }
        case "speed": if let v = double() { DispatchQueue.main.async { m.rate = v } }
        case "sub-delay": if let v = double() { DispatchQueue.main.async { m.subtitleDelay = v } }
        case "dwidth", "dheight":
            if let v = int() { if name == "dwidth" { dw = v } else { dh = v } }
            let w = dw, h = dh
            if w > 0, h > 0 { DispatchQueue.main.async { m.videoSize = CGSize(width: CGFloat(w), height: CGFloat(h)) } }
        case "aid": let v = string(); DispatchQueue.main.async { m.audioID = (v == "no" || v == nil) ? nil : v }
        case "sid": let v = string(); if ProcessInfo.processInfo.environment["PB_DEBUG"] != nil { FileHandle.standardError.write("sid=\(v ?? "nil") slang=\(getString("slang") ?? "")\n".data(using: .utf8)!) }; DispatchQueue.main.async { m.subtitleID = (v == "no" || v == nil) ? nil : v }
        case "track-list": if let json = string() { readTracks(json) }
        case "video-params/gamma", "video-params/primaries", "current-tracks/video/dolby-vision-profile":
            if name == "video-params/gamma" { gamma = string() ?? "" }
            if name == "current-tracks/video/dolby-vision-profile" { hasDV = string() != nil }
            let gamma = self.gamma
            let hdr = gamma == "pq" || gamma == "hlg"
            let dv = hasDV
            DispatchQueue.main.async {
                m.isHDRContent = hdr
                m.hdrNote = dv ? "Dolby Vision" : (gamma == "pq" ? "HDR10" : (gamma == "hlg" ? "HLG" : ""))
            }
            videoLayer.setHDR(hdr)
        case "eof-reached":
            if flag() == true { DispatchQueue.main.async { m.isPlaying = false; m.onEnded?() } }
        default: break
        }
    }

    private func getInt(_ name: String) -> Int64 {
        var v: Int64 = 0
        mpv_get_property(mpv, name, MPV_FORMAT_INT64, &v)
        return v
    }

    private func getString(_ name: String) -> String? {
        guard let c = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private func readTracks(_ json: String) {
        guard let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        var audio: [MediaTrack] = [], subs: [MediaTrack] = []
        for t in list {
            guard let type = t["type"] as? String, let id = t["id"] as? Int else { continue }
            var title = (t["title"] as? String) ?? ""
            let lang = t["lang"] as? String
            let external = (t["external"] as? Bool) ?? false
            if external, title.isEmpty, let f = t["external-filename"] as? String { title = (f as NSString).lastPathComponent }
            if type == "audio" {
                if title.isEmpty, let codec = t["codec"] as? String {
                    let ch = (t["demux-channel-count"] as? Int).map { $0 == 2 ? "Stereo" : $0 == 6 ? "5.1" : $0 == 8 ? "7.1" : "\($0) ch" }
                    title = [codec.uppercased(), ch].compactMap { $0 }.joined(separator: " ")
                }
                audio.append(MediaTrack(id: String(id), kind: .audio, title: title, language: lang, isExternal: external))
            } else if type == "sub" {
                if title.isEmpty, (t["forced"] as? Bool) == true { title = "Forced" }
                subs.append(MediaTrack(id: String(id), kind: .subtitle, title: title, language: lang, isExternal: external))
            }
        }
        DispatchQueue.main.async {
            self.model.audioTracks = audio
            self.model.subtitleTracks = subs
        }
    }
}

/// Plain view hosting the OpenGL layer.
final class MPVHostView: NSView {
    init(layer: MPVVideoLayer) {
        super.init(frame: .zero)
        wantsLayer = true
        self.layer = layer
        layer.backgroundColor = NSColor.black.cgColor
        layerContentsRedrawPolicy = .duringViewResize
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
    }
    override var isOpaque: Bool { true }
}

extension MPVEngine {
    static let debug = ProcessInfo.processInfo.environment["PB_DEBUG"] != nil
    static let iso3: [String: String] = [
        "en": "eng", "fr": "fre,fra", "de": "ger,deu", "es": "spa", "it": "ita", "pt": "por", "nl": "dut,nld",
        "ru": "rus", "ja": "jpn", "zh": "chi,zho", "ko": "kor", "ar": "ara", "hi": "hin", "tr": "tur", "pl": "pol",
        "sv": "swe", "da": "dan", "no": "nor", "nb": "nob,nor", "fi": "fin", "yo": "yor", "ig": "ibo", "ha": "hau",
    ]
}

/// Sets an mpv property without waiting for mpv's core, so the main thread never blocks on it.
func mpvSetAsync(_ handle: OpaquePointer?, _ name: String, _ value: String) {
    guard let handle else { return }
    var cstr = strdup(value)
    defer { free(cstr) }
    mpv_set_property_async(handle, 0, name, MPV_FORMAT_STRING, &cstr)
}
