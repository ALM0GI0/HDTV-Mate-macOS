import Cocoa
import OpenGL
import OpenGL.GL3
import QuartzCore
import CMPV

/// libmpv (same ffmpeg core as ffplay) rendering into an in-app OpenGL view.
final class MPVPlayer {
    let mpv: OpaquePointer
    private(set) var view: MPVGLView!
    private let eventQueue = DispatchQueue(label: "hdtvmate.mpv.events")
    var onPlaybackStart: (() -> Void)?
    /// mpv stopped playing the stream: true for an error or the end of the data,
    /// false when it was stopped or replaced on purpose.
    var onEndFile: ((Bool) -> Void)?
    var onLog: ((String) -> Void)?

    /// Playback details shown in the side panel. mpv pushes changes on its event
    /// thread; the UI reads a snapshot, so the main thread never waits on mpv.
    static let infoProperties: [String] = [
        "video-params/w", "video-params/h", "video-params/aspect", "video-params/gamma",
        "estimated-vf-fps", "container-fps", "video-format", "hwdec-current",
        "frame-drop-count", "decoder-frame-drop-count",
        "audio-codec-name", "audio-params/channel-count", "audio-params/samplerate",
        "time-pos", "pause", "sub-text/ass", "track-list", "aid",
    ]
    /// Observed as a node; its seekable range is stored as "buffer-start" / "buffer-end".
    private static let cacheStateID: UInt64 = 1000
    /// Replies to `pollDeinterlace`, tagged with the stream they were asked about.
    private static let deinterlaceBase: UInt64 = 1 << 32
    private var streamGeneration: UInt64 = 0
    private let infoLock = NSLock()
    private var infoValues: [String: String] = [:]

    func infoSnapshot() -> [String: String] {
        infoLock.lock()
        let copy: [String: String] = infoValues
        infoLock.unlock()
        return copy
    }

    init() {
        let h = mpv_create()!
        let options: [(String, String)] = [
            ("vo", "libmpv"),
            ("profile", "low-latency"),
            ("vd-lavc-threads", "0"),
            ("hwdec", "auto-safe"),
            ("cache", "no"),
            ("sub-create-cc-track", "yes"),
            ("sid", "auto"),
            ("idle", "yes"),
            ("keep-open", "no"),
            ("input-default-bindings", "no"),
            ("input-vo-keyboard", "no"),
            ("osc", "no"),
            ("terminal", "no"),
            ("audio-client-name", "HDTV Mate"),
            ("load-scripts", "no"),
            // Audio in the Mac's language when a station has several (English, then the
            // rest), instead of whichever track the station happens to list first.
            ("alang", MPVPlayer.preferredLanguages()),
            // (ATSC 1.0 captions come from the first field only: StreamTap's
            // CaptionFieldFilter, since mpv doesn't pass "data_field" to the decoder.)
            // The app draws all captions itself (CaptionOverlay), so ATSC 1.0 and 3.0 look
            // the same; mpv only decodes them and hands over the text and its position
            // ("sub-text/ass").
            ("sub-visibility", "no"),
            // Forget decoded captions on every seek: mpv decodes them again from the
            // buffer, and without this each skip back added another copy of each one
            // (see also seek(to:)).
            ("sub-clear-on-seek", "yes"),
            ("ytdl", "no"),
            ("demuxer-lavf-probe-info", "auto"),
            ("demuxer-lavf-analyzeduration", "1.5"),
            ("demuxer-lavf-probesize", "2000000"),
        ]
        for (k, v) in options { mpv_set_option_string(h, k, v) }
        // low-latency sets audio-buffer=0, so any hiccup is an audible underrun.
        mpv_set_option_string(h, "audio-buffer", "0.2")
        #if arch(x86_64)
        // Intel Macs: mpv's default (high-quality) scaling is too heavy at Retina sizes.
        for (k, v) in [("scale", "bilinear"), ("cscale", "bilinear"), ("dscale", "bilinear"),
                       ("dither-depth", "no"), ("correct-downscaling", "no"), ("linear-downscaling", "no"),
                       ("sigmoid-upscaling", "no"), ("deband", "no"), ("hdr-compute-peak", "no")] as [(String, String)] {
            mpv_set_option_string(h, k, v)
        }
        #endif
        mpv_initialize(h)
        for (i, name) in MPVPlayer.infoProperties.enumerated() {
            mpv_observe_property(h, UInt64(i + 1), name, MPV_FORMAT_STRING)
        }
        mpv_observe_property(h, MPVPlayer.cacheStateID, "demuxer-cache-state", MPV_FORMAT_NODE)
        mpv_request_log_messages(h, "v")
        mpv = h
        view = MPVGLView(mpv: h)
        mpv_set_wakeup_callback(h, { ctx in
            guard let ctx = ctx else { return }
            let me = Unmanaged<MPVPlayer>.fromOpaque(ctx).takeUnretainedValue()
            me.eventQueue.async { me.drainEvents() }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func drainEvents() {
        while true {
            guard let ev = mpv_wait_event(mpv, 0) else { return }
            let id = ev.pointee.event_id
            if id == MPV_EVENT_NONE || id == MPV_EVENT_SHUTDOWN { return }
            switch id {
            case MPV_EVENT_LOG_MESSAGE:
                if let raw = ev.pointee.data {
                    let m = raw.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    let prefix = m.prefix.map { String(cString: $0) } ?? ""
                    let text = m.text.map { String(cString: $0) } ?? ""
                    if text.hasPrefix("Subtitle with unknown duration") { break }
                    emitLog("[mpv/\(prefix)] " + text.trimmingCharacters(in: .newlines))
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                if let raw = ev.pointee.data {
                    let prop = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
                    let name: String = String(cString: prop.name)
                    if ev.pointee.reply_userdata == MPVPlayer.cacheStateID {
                        let range = prop.format == MPV_FORMAT_NODE ? MPVPlayer.seekableRange(prop.data) : nil
                        infoLock.lock()
                        infoValues["buffer-start"] = range.map { String($0.0) }
                        infoValues["buffer-end"] = range.map { String($0.1) }
                        infoLock.unlock()
                        break
                    }
                    var value: String? = nil
                    if prop.format == MPV_FORMAT_STRING, let d = prop.data,
                       let cs = d.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                        value = String(cString: cs)
                    }
                    infoLock.lock()
                    infoValues[name] = value
                    infoLock.unlock()
                }
            case MPV_EVENT_START_FILE:
                infoLock.lock()
                streamGeneration += 1
                infoValues["interlaced"] = nil
                infoLock.unlock()
                emitLog("[mpv] opening stream")
            case MPV_EVENT_FILE_LOADED:
                emitLog("[mpv] stream opened, waiting for first frame")
            case MPV_EVENT_GET_PROPERTY_REPLY:
                guard ev.pointee.reply_userdata >= MPVPlayer.deinterlaceBase, ev.pointee.error >= 0,
                      let raw = ev.pointee.data else { break }
                let prop = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard prop.format == MPV_FORMAT_STRING, let d = prop.data,
                      let cs = d.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee,
                      String(cString: cs) == "yes" else { break }
                infoLock.lock()
                if ev.pointee.reply_userdata == MPVPlayer.deinterlaceBase + streamGeneration {
                    infoValues["interlaced"] = "yes"
                }
                infoLock.unlock()
            case MPV_EVENT_PLAYBACK_RESTART:
                emitLog("[mpv] playback started")
                DispatchQueue.main.async { [weak self] in self?.onPlaybackStart?() }
            case MPV_EVENT_END_FILE:
                var unexpected = false
                if let raw = ev.pointee.data {
                    let e = raw.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    let err = e.error < 0 ? String(cString: mpv_error_string(e.error)) : "none"
                    emitLog("[mpv] stream ended (reason \(e.reason.rawValue), error: \(err))")
                    unexpected = e.reason == MPV_END_FILE_REASON_EOF || e.reason == MPV_END_FILE_REASON_ERROR
                }
                DispatchQueue.main.async { [weak self] in self?.onEndFile?(unexpected) }
            default:
                break
            }
        }
    }

    /// The (start, end) of the last seekable range in a demuxer-cache-state node.
    private static func seekableRange(_ data: UnsafeMutableRawPointer?) -> (Double, Double)? {
        guard let node = data?.assumingMemoryBound(to: mpv_node.self).pointee,
              node.format == MPV_FORMAT_NODE_MAP, let map = node.u.list?.pointee else { return nil }
        for i in 0..<Int(map.num) {
            guard let key = map.keys?[i], String(cString: key) == "seekable-ranges" else { continue }
            let ranges = map.values[i]
            guard ranges.format == MPV_FORMAT_NODE_ARRAY, let list = ranges.u.list?.pointee, list.num > 0 else { return nil }
            let last = list.values[Int(list.num) - 1]
            guard last.format == MPV_FORMAT_NODE_MAP, let r = last.u.list?.pointee else { return nil }
            var start: Double?, end: Double?
            for j in 0..<Int(r.num) {
                guard let k = r.keys?[j], r.values[j].format == MPV_FORMAT_DOUBLE else { continue }
                switch String(cString: k) {
                case "start": start = r.values[j].u.double_
                case "end": end = r.values[j].u.double_
                default: break
                }
            }
            if let s = start, let e = end { return (s, e) }
        }
        return nil
    }

    /// Pause & rewind: keep up to `minutes` of the stream in a disk cache so the player
    /// keeps reading (the tuner never backs up) while paused. 0 turns it off. Takes
    /// effect on the next channel load.
    func configureTimeshift(minutes: Int, dir: String) {
        guard minutes > 0 else {
            for (k, v) in [("cache", "no"), ("cache-on-disk", "no"), ("demuxer-seekable-cache", "auto"),
                           ("demuxer-max-back-bytes", "50MiB"), ("demuxer-max-bytes", "150MiB")] {
                set(k, v)
            }
            return
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let bytes: Int = minutes * 60 * 2_500_000       // ~20 Mbps, a full ATSC 1.0 channel at its busiest
        for (k, v) in [("cache", "yes"), ("cache-on-disk", "yes"), ("demuxer-cache-dir", dir),
                       ("demuxer-seekable-cache", "yes"), ("cache-pause", "no"),
                       ("cache-secs", String(minutes * 60 + 60)),
                       ("demuxer-max-back-bytes", String(bytes)), ("demuxer-max-bytes", String(bytes))] {
            set(k, v)
        }
    }

    /// Whether the broadcast is interlaced: "interlaced" in the snapshot becomes "yes" once
    /// mpv's "auto" deinterlacer has run for the current stream. "deinterlace-active" sends
    /// no change notifications, and it flips on and off as a 1080i station alternates
    /// interlaced pictures (shows) and progressive ones (film-based ads), so it's asked for
    /// regularly, without waiting, and the first "yes" sticks until the next stream.
    func pollDeinterlace() {
        infoLock.lock()
        let tag = MPVPlayer.deinterlaceBase + streamGeneration
        let known = infoValues["interlaced"] != nil
        infoLock.unlock()
        if !known { mpv_get_property_async(mpv, tag, "deinterlace-active", MPV_FORMAT_STRING) }
    }

    /// "eng,en,spa,es" from the Mac's language list (3-letter codes for broadcasts).
    static func preferredLanguages() -> String {
        var out: [String] = []
        for id in Locale.preferredLanguages {
            let two = String(id.prefix(2)).lowercased()
            let three = Locale(identifier: two).language.languageCode?.identifier(.alpha3) ?? ""
            for c in [three, two] where !c.isEmpty && !out.contains(c) { out.append(c) }
        }
        if !out.contains("eng") { out += ["eng", "en"] }
        return out.joined(separator: ",")
    }

    private func emitLog(_ line: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(line) }
    }

    func command(_ args: [String]) {
        var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cargs.append(nil)
        cargs.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { p in
                _ = mpv_command_async(mpv, 0, p)
            }
        }
        for c in cargs { free(c) }
    }

    func load(_ path: String) { command(["loadfile", path, "replace"]) }

    /// Jump to a time in the rewind buffer, then switch the caption track off and on.
    /// mpv keeps the captions it pulls out of the video in that buffer too, and decoding
    /// the same pictures again after a jump adds a second copy behind the first. Once
    /// playback caught up, the decoder got the old copy in a burst and earlier captions
    /// came back on screen (more with every skip). Switching the track off empties its
    /// part of the buffer; with a live stream nothing is re-read, so only the captions
    /// decoded from here on are used.
    func seek(to time: Double) {
        command(["seek", String(format: "%.3f", time), "absolute"])
        command(["set", "sid", "no"])
        command(["set", "sid", "auto"])
    }
    func stop() { command(["stop"]) }
    /// Non-blocking property change (the main thread also renders, so it must never wait on mpv).
    func set(_ property: String, _ value: String) {
        var cstr: UnsafeMutablePointer<CChar>? = strdup(value)
        withUnsafeMutablePointer(to: &cstr) { p in
            _ = mpv_set_property_async(mpv, 0, property, MPV_FORMAT_STRING, UnsafeMutableRawPointer(p))
        }
        free(cstr)
    }

    /// Tear down in the order mpv requires: render context first, then stop event
    /// delivery and let the event queue finish, then destroy the core.
    func shutdown() {
        view?.destroyRender()
        mpv_set_wakeup_callback(mpv, nil, nil)
        eventQueue.sync {}
        mpv_terminate_destroy(mpv)
    }
}

/// Video view, backed by a CAOpenGLLayer (the approach IINA uses with libmpv).
/// Frames are drawn from a private serial queue, never the main thread, so a busy
/// SwiftUI window can't stall mpv's playback.
final class MPVGLView: NSView {
    private let mpv: OpaquePointer
    private var videoLayer: MPVLayer? { layer as? MPVLayer }
    var renderStatus: String { videoLayer?.renderStatus ?? "no video layer" }
    var drawCount: Int { videoLayer?.drawCount ?? 0 }

    init(mpv: OpaquePointer) {
        self.mpv = mpv
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { MPVLayer(mpv: mpv) }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
        videoLayer?.requestDraw(force: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
        videoLayer?.requestDraw(force: true)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        videoLayer?.requestDraw(force: true)
    }

    func destroyRender() { videoLayer?.destroyRender() }
}

final class MPVLayer: CAOpenGLLayer {
    private let mpv: OpaquePointer
    private var renderCtx: OpaquePointer?
    private var cglContext: CGLContextObj?
    private let queue = DispatchQueue(label: "hdtvmate.mpv.gl")
    private let state = NSLock()
    /// mpv forbids concurrent render calls. Frames are drawn on `queue`, but Core Animation
    /// also draws on the main thread during resizes and full-screen animations, so every
    /// display() (and the teardown) takes this lock, as IINA does.
    private let renderLock = NSRecursiveLock()
    private var forceDraw = true
    private var pending = false            // a display() is already queued
    var renderStatus = "render context not created"
    var drawCount = 0

    init(mpv: OpaquePointer) {
        self.mpv = mpv
        super.init()
        isAsynchronous = false
        isOpaque = true
        needsDisplayOnBoundsChange = true
        backgroundColor = NSColor.black.cgColor
    }

    override init(layer: Any) {               // used by Core Animation for presentation copies
        let other = layer as! MPVLayer
        mpv = other.mpv
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
            kCGLPFAAccelerated, kCGLPFADoubleBuffer, kCGLPFAAllowOfflineRenderers,
            CGLPixelFormatAttribute(0),
        ]
        var pf: CGLPixelFormatObj? = nil
        var n: GLint = 0
        CGLChoosePixelFormat(attrs, &pf, &n)
        if let pf = pf { return pf }
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        let ctx: CGLContextObj = super.copyCGLContext(forPixelFormat: pf)
        var swap: GLint = 1
        CGLSetParameter(ctx, kCGLCPSwapInterval, &swap)
        CGLSetCurrentContext(ctx)
        cglContext = ctx
        setupRender()
        return ctx
    }

    private func setupRender() {
        guard renderCtx == nil else { return }
        let getProc: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? = { _, name in
            guard let name = name else { return nil }
            let sym = CFStringCreateWithCString(kCFAllocatorDefault, name, CFStringBuiltInEncodings.ASCII.rawValue)
            let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString)
            return CFBundleGetFunctionPointerForName(bundle, sym)
        }
        var glInit = mpv_opengl_init_params()
        glInit.get_proc_address = getProc
        glInit.get_proc_address_ctx = nil
        let api = strdup("opengl")
        withUnsafeMutablePointer(to: &glInit) { glp in
            var params = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(api)),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: UnsafeMutableRawPointer(glp)),
                mpv_render_param(),
            ]
            let rc = mpv_render_context_create(&renderCtx, mpv, &params)
            if rc < 0 { NSLog("HDTV Mate: mpv render context failed (%d)", rc) }
            renderStatus = rc < 0 ? "render context FAILED (\(rc))" : "render context ok"
        }
        free(api)
        guard let rc = renderCtx else { return }
        mpv_render_context_set_update_callback(rc, { ctx in
            guard let ctx = ctx else { return }
            Unmanaged<MPVLayer>.fromOpaque(ctx).takeUnretainedValue().requestDraw(force: false)
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Any thread. Queues one redraw on the GL queue (coalesced).
    func requestDraw(force: Bool) {
        state.lock()
        if force { forceDraw = true }
        let already: Bool = pending
        pending = true
        state.unlock()
        if already { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.state.lock(); self.pending = false; self.state.unlock()
            self.display()
            CATransaction.flush()
        }
    }

    override func display() {
        renderLock.lock()
        defer { renderLock.unlock() }
        super.display()
    }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        state.lock()
        let force: Bool = forceDraw
        state.unlock()
        guard let rc = renderCtx else { return true }
        let flags: UInt64 = mpv_render_context_update(rc)
        return force || (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        state.lock(); forceDraw = false; state.unlock()
        CGLSetCurrentContext(ctx)
        var vp: [GLint] = [0, 0, 0, 0]
        glGetIntegerv(GLenum(GL_VIEWPORT), &vp)
        if let rc = renderCtx, vp[2] > 0, vp[3] > 0 {
            var fbo: GLint = 0
            glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)
            var data = mpv_opengl_fbo(fbo: Int32(fbo), w: Int32(vp[2]), h: Int32(vp[3]), internal_format: 0)
            var flip: Int32 = 1
            withUnsafeMutablePointer(to: &data) { dp in
                withUnsafeMutablePointer(to: &flip) { fp in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: UnsafeMutableRawPointer(dp)),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: UnsafeMutableRawPointer(fp)),
                        mpv_render_param(),
                    ]
                    _ = mpv_render_context_render(rc, &params)
                }
            }
            drawCount += 1
        } else {
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        }
        glFlush()
        if let rc = renderCtx { mpv_render_context_report_swap(rc) }
    }

    func destroyRender() {
        queue.sync {
            renderLock.lock()
            defer { renderLock.unlock() }
            guard let rc = renderCtx else { return }
            if let c = cglContext { CGLLockContext(c); CGLSetCurrentContext(c) }
            mpv_render_context_set_update_callback(rc, nil, nil)
            mpv_render_context_free(rc)
            renderCtx = nil
            if let c = cglContext { CGLUnlockContext(c) }
        }
    }
}
