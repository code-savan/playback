import AppKit
import OpenGL.GL3
import CMPV

/// Draws mpv's video through the libmpv OpenGL render API.
/// Uses a 16-bit float buffer so HDR can go past SDR white on EDR screens.
final class MPVVideoLayer: CAOpenGLLayer {
    private var renderContext: OpaquePointer?
    private var mpvHandle: OpaquePointer?
    private let glQueue = DispatchQueue(label: "playback.mpv.gl", qos: .userInteractive)
    private let cglPixelFormat: CGLPixelFormatObj
    private let cglContext: CGLContextObj
    private var hdrActive = false
    private let lock = NSLock()
    static var drawCount = 0, updateCount = 0, displayCount = 0
    static var windowVisible = "?"
    private var pendingFrame = false
    private var drewFrame = false

    override init() {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
            kCGLPFAAccelerated, kCGLPFADoubleBuffer, kCGLPFAAllowOfflineRenderers,
            kCGLPFAColorSize, CGLPixelFormatAttribute(64), kCGLPFAColorFloat,
            CGLPixelFormatAttribute(0),
        ]
        var pf: CGLPixelFormatObj?
        var n: GLint = 0
        CGLChoosePixelFormat(attrs, &pf, &n)
        if pf == nil {
            // Fallback: 8-bit buffer (no HDR) on very old GPUs.
            let basic: [CGLPixelFormatAttribute] = [
                kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
                kCGLPFAAccelerated, kCGLPFADoubleBuffer, kCGLPFAAllowOfflineRenderers, CGLPixelFormatAttribute(0),
            ]
            CGLChoosePixelFormat(basic, &pf, &n)
        }
        cglPixelFormat = pf!
        var ctx: CGLContextObj?
        CGLCreateContext(cglPixelFormat, nil, &ctx)
        cglContext = ctx!
        var swap: GLint = 1
        CGLSetParameter(cglContext, kCGLCPSwapInterval, &swap)
        CGLEnable(cglContext, kCGLCEMPEngine)
        super.init()
        isAsynchronous = false
        needsDisplayOnBoundsChange = true
        autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        backgroundColor = NSColor.black.cgColor
        contentsGravity = .resizeAspect
        colorspace = Self.sdrSpace
    }

    override init(layer: Any) {
        let other = layer as! MPVVideoLayer
        cglPixelFormat = other.cglPixelFormat
        cglContext = other.cglContext
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(mpv: OpaquePointer) {
        mpvHandle = mpv
        CGLLockContext(cglContext)
        CGLSetCurrentContext(cglContext)
        defer { CGLUnlockContext(cglContext) }

        let getProc: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? = { _, name in
            guard let name else { return nil }
            let symbol = CFStringCreateWithCString(kCFAllocatorDefault, name, CFStringBuiltInEncodings.ASCII.rawValue)
            let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString)
            return CFBundleGetFunctionPointerForName(bundle, symbol)
        }
        var glInit = mpv_opengl_init_params(get_proc_address: getProc, get_proc_address_ctx: nil)
        let api = UnsafeMutableRawPointer(mutating: (MPV_RENDER_API_TYPE_OPENGL as NSString).utf8String)
        withUnsafeMutablePointer(to: &glInit) { glPtr in
            var params = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: api),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glPtr),
                mpv_render_param(),
            ]
            var rc: OpaquePointer?
            if mpv_render_context_create(&rc, mpv, &params) >= 0 { renderContext = rc }
        }
        guard let rc = renderContext else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        mpv_render_context_set_update_callback(rc, { ctx in
            guard let ctx else { return }
            let layer = Unmanaged<MPVVideoLayer>.fromOpaque(ctx).takeUnretainedValue()
            layer.requestRender()
        }, me)
    }

    func detach() {
        CGLLockContext(cglContext); defer { CGLUnlockContext(cglContext) }
        lock.lock(); defer { lock.unlock() }
        mpvHandle = nil   // the engine is being destroyed: nothing may talk to it after this
        guard let rc = renderContext else { return }
        mpv_render_context_set_update_callback(rc, nil, nil)
        CGLSetCurrentContext(cglContext)
        mpv_render_context_free(rc)
        renderContext = nil
    }

    func requestRender() {
        glQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard let rc = self.renderContext else { self.lock.unlock(); return }
            // Ask mpv what changed; only redraw when it actually has a new frame for us.
            let flags = mpv_render_context_update(rc)
            MPVVideoLayer.updateCount += 1
            self.lock.unlock()
            if flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 {
                self.pendingFrame = true
                self.display()
            }
        }
    }

    // MARK: HDR

    /// SDR frames are tagged sRGB. Measured against VLC on the same frame this lands on the same
    /// brightness (shadows no longer crushed), while ColorSync keeps the colours true on P3 screens.
    static let sdrSpace = CGColorSpace(name: CGColorSpace.sRGB)

    /// On an HDR (EDR) screen, switch output to PQ so highlights go past SDR white.
    /// On SDR screens mpv tone-maps HDR down instead.
    func setHDR(_ on: Bool) {
        DispatchQueue.main.async { [self] in
            let screen = NSScreen.main
            let headroom = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1
            let useEDR = on && headroom > 1.0
            guard let mpv = mpvHandle else { return }
            if useEDR {
                wantsExtendedDynamicRangeContent = true
                if #available(macOS 11.0, *) {
                    colorspace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
                } else {
                    colorspace = CGColorSpace(name: CGColorSpace.itur_2020_PQ_EOTF)
                }
                mpvSetAsync(mpv, "target-trc", "pq")
                mpvSetAsync(mpv, "target-prim", "bt.2020")
                // Peak brightness of this screen in nits (SDR white = 100 nits reference).
                let peak = max(203, Int(headroom * 100))
                mpvSetAsync(mpv, "target-peak", String(min(peak, 1600)))
            } else {
                wantsExtendedDynamicRangeContent = false
                // Tagging frames with the screen's own space over-saturated colours on P3 displays,
                // and BT.709 crushed the shadows; sRGB matches what people see in VLC.
                colorspace = Self.sdrSpace
                mpvSetAsync(mpv, "target-trc", "auto")
                mpvSetAsync(mpv, "target-prim", "auto")
                mpvSetAsync(mpv, "target-peak", "auto")
            }
            hdrActive = useEDR
            setNeedsDisplay()
        }
    }

    // MARK: CAOpenGLLayer

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj { cglPixelFormat }
    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj { cglContext }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        renderContext != nil && (!isAsynchronous || needsRepaint)
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        CGLLockContext(ctx)
        defer { CGLUnlockContext(ctx) }
        lock.lock(); defer { lock.unlock() }
        MPVVideoLayer.drawCount += 1
        drewFrame = true
        glClearColor(0, 0, 0, 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        guard let rc = renderContext else { return }
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)
        var viewport = [GLint](repeating: 0, count: 4)
        glGetIntegerv(GLenum(GL_VIEWPORT), &viewport)
        var target = mpv_opengl_fbo(fbo: Int32(fbo), w: viewport[2], h: viewport[3], internal_format: 0)
        var flip: Int32 = 1
        withUnsafeMutablePointer(to: &target) { fboPtr in
            withUnsafeMutablePointer(to: &flip) { flipPtr in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                    mpv_render_param(),
                ]
                mpv_render_context_render(rc, &params)
            }
        }
        glFlush()
        if isAsynchronous {
            // Repaint done by the display timer: back to drawing only when mpv has a frame.
            needsRepaint = false
            mpv_render_context_report_swap(rc)
            DispatchQueue.main.async { [weak self] in self?.isAsynchronous = false }
        }
    }

    private var needsRepaint = false

    override func display() {
        MPVVideoLayer.displayCount += 1
        drewFrame = false
        super.display()
        CATransaction.flush()
        // Lock order everywhere: GL context first, then `lock` (Core Animation already holds the GL lock
        // when it calls draw(), which takes `lock`). The opposite order here used to deadlock the player.
        CGLLockContext(cglContext); defer { CGLUnlockContext(cglContext) }
        lock.lock(); defer { lock.unlock() }
        guard let rc = renderContext else { return }
        if drewFrame {
            needsRepaint = false
        } else if pendingFrame || needsRepaint {
            if pendingFrame {
                // macOS skipped drawing (window hidden or covered). Let mpv consume the frame anyway,
                // so its clock keeps moving and it doesn't count the frame as dropped.
                CGLSetCurrentContext(cglContext)
                var skip: Int32 = 1
                withUnsafeMutablePointer(to: &skip) { skipPtr in
                    var params = [mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skipPtr), mpv_render_param()]
                    mpv_render_context_render(rc, &params)
                }
            }
            // When paused no new frame comes, so a skipped draw would leave the picture black
            // (a resumed file whose first frame lands before the window is on screen).
            // Try again shortly; mpv redraws its current frame on any render call.
            // Hand drawing to Core Animation's own display timer until a frame lands.
            needsRepaint = true
            DispatchQueue.main.async { [weak self] in self?.isAsynchronous = true }
        }
        pendingFrame = false
        mpv_render_context_report_swap(rc)
    }
}
