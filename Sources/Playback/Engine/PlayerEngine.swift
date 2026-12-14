import AppKit
import Combine

struct MediaTrack: Identifiable, Hashable {
    enum Kind { case audio, subtitle }
    let id: String          // engine-specific id ("3" for mpv, "a2" for AVFoundation)
    let kind: Kind
    let title: String
    let language: String?
    let isExternal: Bool

    var label: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if let l = language, !l.isEmpty {
            let name = Locale.current.localizedString(forLanguageCode: l) ?? l
            if !parts.contains(name) { parts.append(name) }
        }
        return parts.isEmpty ? "Track \(id)" : parts.joined(separator: " · ")
    }
}

/// Everything the interface shows. Engines write to it on the main thread.
final class PlayerModel: ObservableObject {
    @Published var url: URL?
    @Published var title = ""
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 100      // 0...300 (over 100 = boost)
    @Published var isMuted = false
    @Published var rate: Double = 1
    @Published var videoSize: CGSize = .zero
    @Published var audioTracks: [MediaTrack] = []
    @Published var subtitleTracks: [MediaTrack] = []
    @Published var audioID: String?
    @Published var subtitleID: String?       // nil = off
    @Published var subtitleDelay: Double = 0 // seconds, + = later
    @Published var subtitleScale: Double = 1
    @Published var subtitlePosition: Double = 100 // percent from top, 100 = bottom
    @Published var subtitleText: String = "" // AVFoundation engine renders external subs itself
    @Published var isHDRContent = false
    @Published var hdrNote = ""              // e.g. "HDR10", "Dolby Vision", "HLG"
    @Published var engineName = ""
    @Published var errorMessage: String?
    @Published var isSeeking = false
    @Published var toast: String?
    @Published var canPiP = false
    /// Called on the main thread when the file plays to its end.
    var onEnded: (() -> Void)?
    /// Load paused (used while the resume countdown runs).
    var startPaused = false
    /// Other videos in the same folder, so a series plays one episode after another.
    @Published var playlist: [URL] = []
    var playlistIndex: Int? { url.flatMap { u in playlist.firstIndex(of: u) } }
    var hasNext: Bool { (playlistIndex.map { $0 + 1 < playlist.count }) ?? false }
    var hasPrevious: Bool { (playlistIndex.map { $0 > 0 }) ?? false }
    static let maxVolume: Double = 300
}

protocol PlayerEngine: AnyObject {
    var view: NSView { get }
    var model: PlayerModel { get }

    func load(_ url: URL, startAt: Double)
    func play()
    func pause()
    func seek(to seconds: Double, exact: Bool)
    func frameStep(forward: Bool)
    func setRate(_ rate: Double)
    func setVolume(_ volume: Double)
    func setMuted(_ muted: Bool)
    func selectAudio(_ id: String?)
    func selectSubtitle(_ id: String?)
    func addSubtitle(_ url: URL)
    func setSubtitleDelay(_ seconds: Double)
    func setSubtitleScale(_ scale: Double)
    func setSubtitlePosition(_ percent: Double)
    /// Raise subtitles by this many points so they clear the control bar (engines that draw subs into the video).
    func setSubtitleLift(_ points: CGFloat, viewHeight: CGFloat)
    /// Current frame at full resolution, for "Copy Frame".
    func snapshot(completion: @escaping (NSImage?) -> Void)
    func togglePiP()
    func shutdown()
}

extension PlayerEngine {
    func setSubtitleLift(_ points: CGFloat, viewHeight: CGFloat) {}
    func togglePlay() { model.isPlaying ? pause() : play() }
    func seek(by delta: Double) {
        let target = min(max(0, model.position + delta), max(0, model.duration - 0.5))
        model.position = target
        seek(to: target, exact: false)
    }
}
