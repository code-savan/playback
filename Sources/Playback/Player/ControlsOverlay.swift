import SwiftUI
import PlaybackCore

// MARK: - Look
//
// Quiet and cinematic: no boxed bar. A deep fade at the bottom carries a serif title, thin-line
// tools and a hairline timeline with an editor-style playhead. The only glass is the play button.

enum PB {
    /// Playback's amber, the light that glows through the app icon.
    static let amber = Color(red: 1.0, green: 0.60, blue: 0.26)
    static let ember = Color(red: 1.0, green: 0.40, blue: 0.30)
    static let accent = LinearGradient(colors: [amber, ember], startPoint: .leading, endPoint: .trailing)
    static let overlaySpace = "pb-overlay"
    static let dim = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.38)
}

/// Frosted glass with a lit top edge.
struct Glass<S: InsettableShape>: ViewModifier {
    let shape: S
    var strong = false
    func body(content: Content) -> some View {
        content
            .background(ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(LinearGradient(colors: [.white.opacity(strong ? 0.16 : 0.10), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                shape.fill(Color.black.opacity(strong ? 0.18 : 0.12))
            })
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.05), .white.opacity(0.12)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}
extension View {
    func glass<S: InsettableShape>(_ shape: S, strong: Bool = false) -> some View { modifier(Glass(shape: shape, strong: strong)) }
    /// Marks a region that takes clicks; everything else falls through to the video.
    func interactiveRegion(_ id: String) -> some View {
        background(GeometryReader { p in Color.clear.preference(key: RegionKey.self, value: [id: p.frame(in: .named(PB.overlaySpace))]) })
    }
}
struct RegionKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

// MARK: - Overlay

struct ControlsOverlay: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var controls: ControlsState
    let actions: PlayerActions

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 700
            // Below this the right-hand tools no longer fit their column and would push the
            // transport off-centre, so title, transport and tools stack instead.
            let stacked = geo.size.width < (model.playlist.count > 1 ? 980 : 880)
            let pad: CGFloat = compact ? 18 : (controls.isFullScreen ? 44 : 30)
            ZStack {
                // A deep, eased fade so white text reads on any picture. Taller than the controls.
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom).frame(height: 90)
                    Spacer()
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.28), location: 0.35),
                                           .init(color: .black.opacity(0.62), location: 0.7), .init(color: .black.opacity(0.78), location: 1)],
                                   startPoint: .top, endPoint: .bottom).frame(height: min(260, geo.size.height * 0.55))
                }
                .opacity(controls.visible ? 1 : 0)
                .allowsHitTesting(false)

                FlashIcon(controls: controls).allowsHitTesting(false)

                SubtitleTextView(model: model, height: geo.size.height, lifted: controls.visible)
                    .allowsHitTesting(false)

                VStack {
                    if let toast = model.toast {
                        Pill(text: toast).transition(.opacity.combined(with: .offset(y: -6)))
                    }
                    Spacer()
                }
                .padding(.top, controls.isFullScreen ? 22 : 14)
                .animation(.easeOut(duration: 0.2), value: model.toast)
                .allowsHitTesting(false)

                // Resume: a small pill, top right, while the video already plays.
                VStack {
                    HStack {
                        Spacer()
                        if case .resume(let at)? = controls.countdown {
                            ResumePill(at: at, start: controls.countdownStart, duration: controls.countdownDuration, actions: actions)
                                .interactiveRegion("countdown")
                                .transition(.opacity.combined(with: .offset(y: -6)))
                        }
                    }
                    Spacer()
                }
                .padding(.top, controls.isFullScreen ? 22 : 12)
                .padding(.trailing, controls.isFullScreen ? 22 : 12)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: controls.countdown)

                if let err = model.errorMessage {
                    Text(err).font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                VStack(alignment: .trailing, spacing: 18) {
                    Spacer()
                    if let c = controls.countdown, c.isUpNext {
                        CountdownCard(countdown: c, start: controls.countdownStart, duration: controls.countdownDuration, actions: actions)
                            .interactiveRegion("countdown")
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 16)), removal: .opacity))
                    }
                    BottomControls(model: model, controls: controls, pointer: controls.pointer, actions: actions, compact: compact, stacked: stacked)
                        .opacity(controls.visible ? 1 : 0)
                        .offset(y: controls.visible ? 0 : 10)
                        .allowsHitTesting(controls.visible)
                }
                .padding(.horizontal, pad)
                .padding(.bottom, compact ? 14 : (controls.isFullScreen ? 36 : 22))
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: controls.countdown)
            }
            .animation(.easeOut(duration: 0.28), value: controls.visible)
            .environment(\.colorScheme, .dark)
        }
        .ignoresSafeArea()
        .coordinateSpace(name: PB.overlaySpace)
        .onPreferenceChange(RegionKey.self) { controls.regions = $0 }
    }
}

// MARK: - Bottom controls

struct BottomControls: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var controls: ControlsState
    let pointer: PointerState
    let actions: PlayerActions
    let compact: Bool
    let stacked: Bool

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            if compact || stacked {
                TitleBlock(model: model, compact: compact).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    Transport(model: model, actions: actions, compact: compact).interactiveRegion("transport")
                    Spacer(minLength: 8)
                    Tools(model: model, actions: actions, compact: compact).interactiveRegion("tools")
                }
            } else {
                // Three columns; the side columns share the leftover width so the transport stays centred.
                HStack(alignment: .bottom, spacing: 16) {
                    TitleBlock(model: model, compact: false).frame(maxWidth: .infinity, alignment: .leading)
                    Transport(model: model, actions: actions, compact: false).interactiveRegion("transport")
                    // Same height as the play button, so the tools sit on its centre line, not the title's baseline.
                    Tools(model: model, actions: actions, compact: false)
                        .interactiveRegion("tools")
                        .frame(maxWidth: .infinity, minHeight: Transport.height, alignment: .trailing)
                }
            }
            Timeline(model: model, controls: controls, pointer: pointer, actions: actions)
                .interactiveRegion("timeline")
        }
    }
}

// MARK: - Title

struct TitleBlock: View {
    @ObservedObject var model: PlayerModel
    let compact: Bool

    private var meta: [String] {
        guard let url = model.url else { return [] }
        let name = MediaName(url.deletingPathExtension().lastPathComponent)
        var m: [String] = []
        if let s = name.season, let e = name.episode { m.append("S\(s):E\(e)") } else if let y = name.year { m.append(y) }
        let v = model.videoSize
        let h = v.width > 0 ? max(v.height, v.width * 9 / 16) : 0
        if h >= 2000 { m.append("4K") } else if h >= 1400 { m.append("1440p") } else if h >= 1000 { m.append("1080p") } else if h >= 700 { m.append("720p") } else if h > 0 { m.append("SD") }
        if !model.hdrNote.isEmpty { m.append(model.hdrNote) }
        if let i = model.playlistIndex, model.playlist.count > 1 { m.append("\(i + 1) of \(model.playlist.count)") }
        return m
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !meta.isEmpty {
                HStack(spacing: 7) {
                    ForEach(Array(meta.enumerated()), id: \.offset) { i, t in
                        if i > 0 { Circle().fill(PB.faint).frame(width: 2.5, height: 2.5) }
                        Text(t.uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(1.1)
                            .foregroundColor(t == model.hdrNote ? PB.amber : PB.dim)
                    }
                }
            }
            Text(model.title)
                .font(.system(size: compact ? 17 : 22, weight: .semibold, design: .serif))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
        }
    }
}

// MARK: - Transport

struct Transport: View {
    static let height: CGFloat = 52
    @ObservedObject var model: PlayerModel
    let actions: PlayerActions
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 14 : 22) {
            if model.playlist.count > 1 && !compact {
                LineButton(symbol: "backward.end.fill", size: 13, help: "Previous episode (B)", enabled: model.hasPrevious || model.position > 8) { actions.playPrevious() }
            }
            LineButton(symbol: "gobackward.10", size: 19, help: "Back 10 seconds (←)") { actions.seek(by: -10) }
            PlayButton(playing: model.isPlaying, size: compact ? 44 : Transport.height) { actions.togglePlay() }
            LineButton(symbol: "goforward.10", size: 19, help: "Forward 10 seconds (→)") { actions.seek(by: 10) }
            if model.playlist.count > 1 && !compact {
                LineButton(symbol: "forward.end.fill", size: 13, help: "Next episode (N)", enabled: model.hasNext) { actions.playNext() }
            }
        }
    }
}

/// The one glass object on screen.
struct PlayButton: View {
    let playing: Bool
    let size: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(hover ? 0.12 : 0.04))
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundColor(.white)
                    .offset(x: playing ? 0 : size * 0.035)
            }
            .frame(width: size, height: size)
            .glass(Circle(), strong: true)
            .scaleEffect(hover ? 1.05 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: hover)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .help(playing ? "Pause (Space)" : "Play (Space)")
    }
}

/// Thin icon, no chrome. Brightens on hover.
struct LineButton: View {
    let symbol: String
    var size: CGFloat = 16
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .foregroundColor(.white.opacity(!enabled ? 0.25 : (hover ? 1 : 0.78)))
                .frame(width: max(28, size + 12), height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Tools

struct Tools: View {
    @ObservedObject var model: PlayerModel
    let actions: PlayerActions
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 2 : 6) {
            if !compact { VolumeControl(model: model, actions: actions); Spacer().frame(width: 4) }
            LineButton(symbol: model.subtitleID == nil ? "captions.bubble" : "captions.bubble.fill", size: 16, help: "Subtitles") { actions.showMenu(.subtitles) }
            if !compact {
                LineButton(symbol: "waveform", size: 16, help: "Audio") { actions.showMenu(.audio) }
                Button { actions.showMenu(.speed) } label: {
                    Text(model.rate == 1 ? "1×" : "\(model.rate.formatted())×")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundColor(model.rate == 1 ? .white.opacity(0.78) : PB.amber)
                        .frame(minWidth: 30, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .help("Speed")
            }
            if model.playlist.count > 1 {
                LineButton(symbol: "list.bullet", size: 16, help: "Episodes") { actions.showMenu(.episodes) }
            }
            if model.canPiP && !compact {
                LineButton(symbol: "pip.enter", size: 16, help: "Picture in Picture (P)") { actions.togglePiP() }
            }
            LineButton(symbol: "arrow.up.left.and.arrow.down.right", size: 15, help: "Full Screen (F)") { actions.toggleFullScreen() }
        }
    }
}

// MARK: - Timeline

struct Timeline: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var controls: ControlsState
    @ObservedObject var pointer: PointerState
    let actions: PlayerActions
    @State private var dragX: CGFloat?

    var body: some View {
        HStack(spacing: 14) {
            Text(TimeFormat.string(shownTime, showHours: model.duration >= 3600))
                .frame(minWidth: 44, alignment: .leading)
            track
            Text("−" + TimeFormat.string(max(0, model.duration - shownTime), showHours: model.duration >= 3600))
                .frame(minWidth: 50, alignment: .trailing)
        }
        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        .foregroundColor(PB.dim)
    }

    private var shownTime: Double {
        guard let x = dragX, trackWidth > 0 else { return model.position }
        return Double(x / trackWidth) * model.duration
    }
    @State private var trackWidth: CGFloat = 0

    private var track: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let frame = geo.frame(in: .named(PB.overlaySpace))
            let hoverX = dragX ?? hoverLocation(in: frame)
            let p = CGFloat(model.duration > 0 ? min(1, max(0, shownTime / model.duration)) : 0)
            let active = hoverX != nil
            let h: CGFloat = active ? 6 : 3
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2)).frame(height: h)
                if let x = hoverX, dragX == nil, x > w * p {
                    Capsule().fill(Color.white.opacity(0.18)).frame(width: x, height: h)
                }
                Capsule().fill(LinearGradient(colors: [.white.opacity(0.92), PB.amber], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(h, w * p), height: h)
                    .shadow(color: PB.amber.opacity(active ? 0.6 : 0.35), radius: active ? 6 : 4)
                // Editor-style playhead: a slim upright bar instead of a ball.
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 3, height: active ? 18 : 11)
                    .shadow(color: .black.opacity(0.4), radius: 2)
                    .offset(x: w * p - 1.5)
                    .opacity(model.duration > 0 ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: active)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let x = min(max(0, g.location.x), w)
                    if dragX == nil { actions.beginScrub() }
                    dragX = x
                    actions.seek(to: Double(x / w) * model.duration, exact: false)
                }
                .onEnded { g in
                    let x = min(max(0, g.location.x), w)
                    actions.endScrub(at: Double(x / w) * model.duration)
                    dragX = nil
                })
            .overlay(alignment: .topLeading) {
                if let x = hoverX, model.duration > 0 {
                    let t = Double(min(max(0, x / w), 1)) * model.duration
                    let bw = ThumbnailBubble.width(model.videoSize)
                    ThumbnailBubble(time: t, image: actions.timelineImage(at: t), version: controls.stripVersion, aspect: model.videoSize)
                        .offset(x: min(max(x - bw / 2, -40), w - bw + 40), y: -ThumbnailBubble.height(model.videoSize) - 14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onAppear { trackWidth = w }
            .onChange(of: w) { trackWidth = $0 }
        }
        .frame(height: 24)
    }

    private func hoverLocation(in frame: CGRect) -> CGFloat? {
        guard controls.visible, let pt = pointer.location, frame.insetBy(dx: -2, dy: -2).contains(pt) else { return nil }
        return min(max(0, pt.x - frame.minX), frame.width)
    }
}

struct ThumbnailBubble: View {
    let time: Double
    let image: CGImage?
    let version: Int
    let aspect: CGSize

    static func width(_ a: CGSize) -> CGFloat { a.width > 0 && a.height > a.width ? 120 : 208 }
    static func height(_ a: CGSize) -> CGFloat {
        let w = width(a)
        return (a.width > 0 ? min(w * a.height / a.width, 214) : w * 9 / 16) + 26
    }

    var body: some View {
        let w = Self.width(aspect)
        let h = Self.height(aspect) - 26
        VStack(spacing: 6) {
            ZStack {
                Color.black
                if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
            Text(TimeFormat.string(time))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.6), radius: 4)
        }
    }
}

// MARK: - Volume (0–300 %, past 100 % is boost)

/// One fixed-size unit: speaker icon, a row of slim level bars, and the level in a fixed-width slot.
/// Nothing in it changes size, so it can never push the other tools around or wrap.
struct VolumeControl: View {
    @ObservedObject var model: PlayerModel
    let actions: PlayerActions
    @State private var hover = false
    @State private var dragging = false

    /// 10 bars for 0–100 %, 5 more for the boost up to 300 %.
    private static let normalBars = 10
    private static let boostBars = 5
    private static var bars: Int { normalBars + boostBars }
    private static let barWidth: CGFloat = 2
    private static let gap: CGFloat = 3
    static var meterWidth: CGFloat { CGFloat(bars) * barWidth + CGFloat(bars - 1) * gap }
    private static var split: CGFloat { CGFloat(normalBars) / CGFloat(bars) }

    static func fraction(_ v: Double) -> CGFloat {
        v <= 100 ? CGFloat(v / 100) * split : split + CGFloat((v - 100) / (PlayerModel.maxVolume - 100)) * (1 - split)
    }
    static func volume(_ f: CGFloat) -> Double {
        let f = min(max(0, f), 1)
        let v = f <= split ? Double(f / split) * 100 : 100 + Double((f - split) / (1 - split)) * (PlayerModel.maxVolume - 100)
        return abs(v - 100) < 5 ? 100 : (v / 5).rounded() * 5   // steps of 5 %, a little snap at 100 %
    }

    private var level: Double { model.isMuted ? 0 : model.volume }
    private var symbol: String {
        if level == 0 { return "speaker.slash" }
        return level < 34 ? "speaker.wave.1" : (level < 67 ? "speaker.wave.2" : "speaker.wave.3")
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { actions.toggleMute() } label: {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(.white.opacity(hover ? 1 : 0.78))
                    .frame(width: 22, height: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .help("Mute (M)")

            meter
                .overlay(alignment: .top) {
                    // Floats above the bars, so showing it never moves anything in the row.
                    Text(model.isMuted ? "Muted" : "\(Int(level))%")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundColor(level > 100 ? PB.amber : PB.dim)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(y: -8)
                        .opacity(hover || dragging ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
        .fixedSize()
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .help("Volume — past 100 % is boost (↑ ↓)")
    }

    private var meter: some View {
        let f = Self.fraction(level)
        return HStack(alignment: .center, spacing: Self.gap) {
            ForEach(0..<Self.bars, id: \.self) { i in
                let lit = CGFloat(i) + 0.5 < f * CGFloat(Self.bars)
                let boost = i >= Self.normalBars
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(lit ? (boost ? PB.amber : Color.white.opacity(0.92))
                              : Color.white.opacity(boost ? 0.12 : 0.22))
                    .frame(width: Self.barWidth, height: boost ? 12 : 8)
                    .shadow(color: lit && boost ? PB.amber.opacity(0.6) : .clear, radius: 3)
            }
        }
        .frame(width: Self.meterWidth, height: 32)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                dragging = true
                actions.setVolume(Self.volume(g.location.x / Self.meterWidth))
            }
            .onEnded { _ in dragging = false })
        .animation(.easeOut(duration: 0.08), value: f)
    }
}

// MARK: - Resume pill

/// "Continuing from 12:04 · Restart", with a thin ring that drains while it shows.
struct ResumePill: View {
    let at: Double
    let start: Date
    let duration: Double
    let actions: PlayerActions

    var body: some View {
        HStack(spacing: 9) {
            TimelineView(.animation) { ctx in
                let left = max(0, duration - ctx.date.timeIntervalSince(start))
                ZStack {
                    Circle().stroke(Color.white.opacity(0.2), lineWidth: 1.5)
                    Circle().trim(from: 0, to: CGFloat(left / duration))
                        .stroke(PB.amber, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)
            }
            (Text("Continuing from ").foregroundColor(PB.dim)
                + Text(TimeFormat.string(at)).foregroundColor(.white))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 14)
            Button { actions.restartFromBeginning() } label: {
                Text("Restart")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PB.amber)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .help("Start from the beginning")
        }
        .padding(.leading, 11).padding(.trailing, 13)
        .frame(height: 30)
        .glass(Capsule())
        .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        .fixedSize()
    }
}

// MARK: - Up next card

struct CountdownCard: View {
    let countdown: Countdown
    let start: Date
    let duration: Double
    let actions: PlayerActions

    var body: some View {
        HStack(spacing: 14) {
            Button { actions.resumeNow() } label: { Ring(start: start, duration: duration) }
                .buttonStyle(PressScaleStyle())
                .help(isUpNext ? "Play now" : "Resume now")
            VStack(alignment: .leading, spacing: 2) {
                Text(isUpNext ? "UP NEXT" : "CONTINUING")
                    .font(.system(size: 10, weight: .semibold)).tracking(1.1)
                    .foregroundColor(PB.amber)
                Text(headline)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 28)
            Button { isUpNext ? actions.cancelUpNext() : actions.restartFromBeginning() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isUpNext ? "xmark" : "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
                    Text(isUpNext ? "Cancel" : "Restart").font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScaleStyle())
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 10)
        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous), strong: true)
    }

    private var isUpNext: Bool { if case .upNext = countdown { return true }; return false }
    private var headline: String {
        switch countdown {
        case .resume(let at): return "From \(TimeFormat.string(at))"
        case .upNext(let u):
            let n = MediaName(u.deletingPathExtension().lastPathComponent)
            if let s = n.season, let e = n.episode { return "\(n.title) · S\(s):E\(e)" }
            return n.title
        }
    }
}

/// A ring that empties over `duration` seconds, with the seconds left in the middle.
struct Ring: View {
    let start: Date
    let duration: Double

    var body: some View {
        TimelineView(.animation) { ctx in
            let left = max(0, duration - ctx.date.timeIntervalSince(start))
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                Circle().trim(from: 0, to: CGFloat(left / duration))
                    .stroke(PB.amber, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(left.rounded(.up)))")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
            }
            .frame(width: 34, height: 34)
        }
    }
}

// MARK: - Small overlays

struct Pill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .glass(Capsule())
            .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
    }
}

struct FlashIcon: View {
    @ObservedObject var controls: ControlsState
    @State private var shown = false

    var body: some View {
        Group {
            if let s = controls.flashIcon {
                Image(systemName: s)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 76, height: 76)
                    .glass(Circle())
                    .scaleEffect(shown ? 1 : 0.85)
                    .opacity(shown ? 1 : 0)
            }
        }
        .onChange(of: controls.flashID) { _ in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { shown = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                withAnimation(.easeOut(duration: 0.3)) { shown = false }
            }
        }
    }
}

/// Subtitles drawn by Playback for files on Apple's engine (SRT/VTT).
struct SubtitleTextView: View {
    @ObservedObject var model: PlayerModel
    let height: CGFloat
    let lifted: Bool

    var body: some View {
        VStack {
            if model.subtitlePosition < 50 { text.padding(.top, height * 0.06) ; Spacer() }
            else {
                Spacer()
                text.padding(.bottom, bottomPadding)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: lifted)
    }

    private var bottomPadding: CGFloat {
        let base = height * (1 - model.subtitlePosition / 100) + height * 0.05
        return base + (lifted ? 104 : 0)
    }

    private var text: some View {
        let size = max(15, height * 0.040) * model.subtitleScale
        return Text(model.subtitleText)
            .font(.custom("Helvetica Neue", size: size).weight(.medium))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .lineSpacing(size * 0.08)
            .shadow(color: .black.opacity(0.95), radius: 0.8, x: 0, y: 0)
            .shadow(color: .black.opacity(0.55), radius: 2.5, x: 0, y: 1.2)
            .padding(.horizontal, 40)
            .opacity(model.subtitleText.isEmpty ? 0 : 1)
    }
}
