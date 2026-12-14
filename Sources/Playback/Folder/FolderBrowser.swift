import AppKit
import SwiftUI
import PlaybackCore

/// A folder of videos as a grid. Hovering a tile plays a muted live preview that hops through the video.
final class FolderBrowserController: NSWindowController, NSWindowDelegate {
    let folder: URL
    var onClose: ((FolderBrowserController) -> Void)?
    private let state: FolderState

    init(folder: URL, openVideo: @escaping (URL) -> Void) {
        self.folder = folder
        state = FolderState(folder: folder)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.title = folder.lastPathComponent
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 520, height: 400)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        super.init(window: window)
        window.delegate = self
        window.representedURL = folder
        window.contentView = NSHostingView(rootView: FolderView(state: state, open: openVideo))
        window.setFrameAutosaveName("FolderBrowser")
        if !window.setFrameUsingName("FolderBrowser") { window.center() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        state.stopPreview()
        onClose?(self)
    }
}

final class FolderState: ObservableObject {
    @Published var folder: URL
    @Published var videos: [URL] = []
    @Published var subfolders: [URL] = []
    @Published var hovered: URL?
    private var history: [URL] = []
    let previewModel = PlayerModel()
    private(set) var previewEngine: PlayerEngine?
    private var hopTimer: Timer?
    private var startWork: DispatchWorkItem?
    @Published var previewURL: URL?
    @Published var previewReady = false

    init(folder: URL) {
        self.folder = folder
        reload()
    }

    var canGoBack: Bool { !history.isEmpty }

    func reload() {
        videos = MediaTypes.videos(in: folder)
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        subfolders = items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !$0.pathExtension.lowercased().hasSuffix("app") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func enter(_ sub: URL) {
        stopPreview()
        history.append(folder)
        folder = sub
        reload()
    }

    func back() {
        guard let prev = history.popLast() else { return }
        stopPreview()
        folder = prev
        reload()
    }

    // MARK: Hover preview

    func hover(_ url: URL, _ inside: Bool) {
        if inside {
            hovered = url
            startWork?.cancel()
            // Short delay so sweeping the pointer across the grid doesn't start a dozen players.
            let w = DispatchWorkItem { [weak self] in self?.startPreview(url) }
            startWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: w)
        } else if hovered == url {
            hovered = nil
            stopPreview()
        }
    }

    private func startPreview(_ url: URL) {
        guard hovered == url else { return }
        stopPreview()
        let model = previewModel
        model.duration = 0
        let e: PlayerEngine = AVFEngine.canPlay(url) ? AVFEngine(model: model, preview: true) : MPVEngine(model: model, preview: true)
        e.setMuted(true)
        previewEngine = e
        previewURL = url
        previewReady = false
        let d = PosterCacheMemory.shared.duration(for: url)
        let start = d > 60 ? d * 0.1 : 0
        e.load(url, startAt: start)
        // Fade the live video in once it has had a moment to decode its first frames.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            if self?.previewURL == url { self?.previewReady = true }
        }
        // Hop through the video so a few seconds of hover shows what's in it.
        var step = 1
        hopTimer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: true) { [weak self] _ in
            guard let self, let e = self.previewEngine else { return }
            let dur = self.previewModel.duration > 0 ? self.previewModel.duration : d
            guard dur > 20 else { return }
            step += 1
            let points = [0.1, 0.25, 0.4, 0.55, 0.7, 0.85]
            e.seek(to: dur * points[step % points.count], exact: false)
        }
    }

    func stopPreview() {
        startWork?.cancel()
        hopTimer?.invalidate()
        hopTimer = nil
        previewEngine?.shutdown()
        previewEngine = nil
        previewURL = nil
        previewReady = false
    }
}

/// Posters in memory for this run; on disk via PosterMaker.
final class PosterCacheMemory {
    static let shared = PosterCacheMemory()
    private var posters: [URL: Poster] = [:]
    private let lock = NSLock()
    let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    func cached(_ url: URL) -> Poster? { lock.lock(); defer { lock.unlock() }; return posters[url] }
    func duration(for url: URL) -> Double { cached(url)?.duration ?? 0 }

    func load(_ url: URL, completion: @escaping (Poster?) -> Void) {
        if let p = cached(url) { return completion(p) }
        queue.addOperation { [weak self] in
            let p = PosterMaker.poster(for: url)
            self?.lock.lock(); self?.posters[url] = p; self?.lock.unlock()
            DispatchQueue.main.async { completion(p) }
        }
    }
}

// MARK: - Views

struct FolderView: View {
    @ObservedObject var state: FolderState
    let open: (URL) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !state.subfolders.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], alignment: .leading, spacing: 10) {
                        ForEach(state.subfolders, id: \.self) { sub in
                            FolderChip(url: sub) { state.enter(sub) }
                        }
                    }
                }
                if state.videos.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "film.stack").font(.system(size: 36)).foregroundColor(.secondary)
                        Text("No videos in this folder").foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 20)], spacing: 26) {
                        ForEach(state.videos, id: \.self) { url in
                            VideoTile(url: url, state: state) { open(url) }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 44)
            .padding(.bottom, 28)
        }
        .frame(minWidth: 520, minHeight: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if state.canGoBack {
                Button { state.back() } label: { Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .help("Back")
            }
            Text(state.folder.lastPathComponent)
                .font(.system(size: 26, weight: .bold))
                .lineLimit(1)
            Text("\(state.videos.count) video\(state.videos.count == 1 ? "" : "s")")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
            Spacer()
            if let next = ResumeStore.nextUp(in: state.videos) {
                Button { open(next) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                        Text(state.videos.count > 1 ? "Play \(next.deletingPathExtension().lastPathComponent.episodeLabel ?? "All")" : "Play")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .help("Plays the folder in order, one episode after another")
            }
        }
    }
}

extension String {
    /// "Show.S01E03.720p" → "S1 E3"; nil when there's no episode number.
    var episodeLabel: String? {
        guard let r = range(of: #"[Ss](\d{1,2})[ ._-]?[Ee](\d{1,3})"#, options: .regularExpression) else { return nil }
        let m = String(self[r]).uppercased()
        let parts = m.dropFirst().split(separator: "E")
        guard parts.count == 2, let s = Int(parts[0].filter(\.isNumber)), let e = Int(parts[1]) else { return nil }
        return "S\(s) E\(e)"
    }
}

struct FolderChip: View {
    let url: URL
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundColor(.accentColor)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.primary.opacity(hover ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct VideoTile: View {
    let url: URL
    @ObservedObject var state: FolderState
    let open: () -> Void
    @State private var poster: Poster?
    @State private var failed = false

    private var isHovered: Bool { state.hovered == url }
    private var isPreviewing: Bool { state.previewURL == url && state.previewReady }
    private var resume: Double? { ResumeStore.position(for: url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(ZStack {
                if let poster {
                    Image(decorative: poster.image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if failed {
                    Image(systemName: "film").font(.system(size: 28)).foregroundColor(.white.opacity(0.35))
                } else {
                    ProgressView().controlSize(.small)
                }
                if state.previewURL == url, let engine = state.previewEngine {
                    EngineViewRepresentable(view: engine.view)
                        .opacity(isPreviewing ? 1 : 0)
                        .animation(.easeIn(duration: 0.25), value: isPreviewing)
                }
            })
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if let d = poster?.duration, d > 0 {
                    Text(TimeFormat.string(d))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(8)
                }
            }
            .overlay(alignment: .topLeading) {
                if poster?.isHDR == true {
                    Text("HDR")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundColor(.black)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottom) {
                if let r = resume, let d = poster?.duration, d > 0 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.3))
                            Rectangle().fill(Color.accentColor).frame(width: g.size.width * CGFloat(min(1, r / d)))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(isHovered ? 0.28 : 0.12), radius: isHovered ? 16 : 6, y: isHovered ? 8 : 3)
            .scaleEffect(isHovered ? 1.025 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isHovered)

            Text(url.deletingPathExtension().lastPathComponent)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .foregroundColor(.primary)
        }
        .contentShape(Rectangle())
        .onHover { state.hover(url, $0) }
        .onTapGesture(count: 1) { open() }
        .contextMenu {
            Button("Play") { open() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        .onAppear {
            PosterCacheMemory.shared.load(url) { p in
                poster = p
                failed = p == nil
            }
        }
    }
}

/// Puts an engine's AppKit video view inside SwiftUI.
struct EngineViewRepresentable: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        view.frame = box.bounds
        view.autoresizingMask = [.width, .height]
        box.addSubview(view)
        return box
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if view.superview !== nsView {
            nsView.subviews.forEach { $0.removeFromSuperview() }
            view.frame = nsView.bounds
            view.autoresizingMask = [.width, .height]
            nsView.addSubview(view)
        }
    }
}
