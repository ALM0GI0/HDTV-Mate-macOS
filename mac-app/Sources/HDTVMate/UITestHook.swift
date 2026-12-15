import AppKit

/// Developer test hook for checking the UI without clicking. Does nothing unless the app
/// is launched with HDTVMATE_UITEST=<folder> in its environment (a normal launch from
/// Finder or the Dock never has it). Then it reads commands from <folder>/cmd, one per
/// line, runs them in order and appends what happened to <folder>/log:
///
///   snap <name>            PNG of every visible app window: <name>-1.png, <name>-2.png…
///   state                  the model's state as JSON (playing, timeshift, audio tracks…)
///   play <vchan> [std]     tune a channel (e.g. "play 13.1 3.0")
///   stop | step <±n> | last
///   key <keyCode> [cmd|shift|opt]...   post a key press (49 space, 123 ←, 124 →, 53 esc)
///   type <text>            post the characters as key presses (e.g. digits for channel entry)
///   click <x> <y>          left click at window point (from the top-left of the main window)
///   move <x> <y>           mouse move at window point
///   size <w> <h>           resize the main window's content
///   appearance dark|light|auto
///   sheet guide|log|recordings|none
///   settings | fullscreen | wait <seconds> | quit
enum UITestHook {
    private static var dir: URL?
    private static var queue: [String] = []
    private static var busyUntil = Date.distantPast

    static func start() {
        guard let path = ProcessInfo.processInfo.environment["HDTVMATE_UITEST"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        dir = url
        RunLoop.main.add(Timer(timeInterval: 0.25, repeats: true) { _ in tick() }, forMode: .common)
        note("ready")
    }

    private static func tick() {
        guard let dir = dir else { return }
        let cmd = dir.appendingPathComponent("cmd")
        if let text = try? String(contentsOf: cmd, encoding: .utf8) {
            try? FileManager.default.removeItem(at: cmd)
            queue += text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        while Date() >= busyUntil, !queue.isEmpty {
            run(queue.removeFirst())
        }
    }

    private static func note(_ s: String) {
        guard let dir = dir else { return }
        let url = dir.appendingPathComponent("log")
        let line = Data((s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: url)
        }
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.title != "Settings" && !$0.isSheet }
            ?? NSApp.mainWindow
    }

    private static func run(_ line: String) {
        let a = line.split(separator: " ").map(String.init)
        let tv = TVModel.shared
        switch a[0] {
        case "wait":
            busyUntil = Date().addingTimeInterval(Double(a.count > 1 ? a[1] : "1") ?? 1)
        case "greenbutton":   // what the window's green button does (bypasses the app's own toggle)
            mainWindow?.toggleFullScreen(nil)
        case "windows":
            for w in NSApp.windows {
                note("window \(type(of: w)) '\(w.title)' frame=\(w.frame) alpha=\(w.alphaValue) visible=\(w.isVisible) level=\(w.level.rawValue) toolbar=\(w.toolbar.map { "\($0.isVisible) items=\($0.items.count)" } ?? "none")")
            }
        case "snap":
            snap(a.count > 1 ? a[1] : "snap")
        case "play":
            let std = a.count > 2 ? a[2] : nil
            if a.count > 1, let ch = tv.channels.first(where: { $0.vchan == a[1] && (std == nil || $0.std == std) }) {
                tv.play(ch)
            } else { note("no such channel: \(line)") }
        case "state":
            note("state: " + stateJSON())
        case "stop": tv.stop()
        case "skip": tv.skip(Double(a.count > 1 ? a[1] : "-10") ?? -10)
        case "step": tv.step(Int(a.count > 1 ? a[1] : "1") ?? 1)
        case "last": tv.playLastChannel()
        case "key":
            guard a.count > 1, let code = UInt16(a[1]) else { break }
            var flags: NSEvent.ModifierFlags = []
            for m in a.dropFirst(2) {
                switch m {
                case "cmd": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "opt": flags.insert(.option)
                case "ctrl": flags.insert(.control)
                default: break
                }
            }
            postKey(code, chars: "", flags: flags)
        case "type":
            for c in line.dropFirst(5) {
                let s = String(c)
                let code: UInt16 = ["1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
                                    "0": 29, ".": 47, "-": 27][s] ?? 0
                postKey(code, chars: s, flags: [])
            }
        case "click", "move":
            guard a.count > 2, let x = Double(a[1]), let y = Double(a[2]), let w = mainWindow else { break }
            let p = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y)
            if a[0] == "move" {
                post(.mouseMoved, p, w)
            } else {
                post(.leftMouseDown, p, w)
                post(.leftMouseUp, p, w)
            }
        case "size":
            guard a.count > 2, let wd = Double(a[1]), let ht = Double(a[2]) else { break }
            mainWindow?.setContentSize(NSSize(width: wd, height: ht))
        case "appearance":
            NSApp.appearance = a.count > 1 && a[1] == "dark" ? NSAppearance(named: .darkAqua)
                : a.count > 1 && a[1] == "light" ? NSAppearance(named: .aqua) : nil
        case "sheet":
            let which = a.count > 1 ? a[1] : "none"
            tv.sheet = TVModel.Sheet(rawValue: which)
        case "settings":
            NSApp.activate(ignoringOtherApps: true)
            TVModel.openSettings()
        case "fullscreen":
            TVModel.shared.toggleFullScreen()
        case "quit":
            NSApp.terminate(nil)
        default:
            note("unknown: \(line)")
            return
        }
        note("ok: \(line)")
    }

    /// What the model is doing, for checking behaviour without looking at the screen.
    private static func stateJSON() -> String {
        let tv = TVModel.shared
        var d: [String: Any] = [
            "playing": tv.playing.map { "\($0.std) \($0.vchan) \($0.name)" } ?? NSNull(),
            "videoStarted": tv.videoStarted,
            "status": tv.status,
            "notice": tv.notice?.text ?? NSNull(),
            "recording": tv.recordingURL?.path ?? NSNull(),
            "audioTracks": tv.audioTracks.map { "\($0.id):\($0.title):\($0.detail)" },
            "audioTrackID": tv.audioTrackID ?? NSNull(),
            "channelEntry": tv.channelEntry,
            "banner": tv.bannerVisible,
            "weakSignal": tv.weakSignal,
            "captionText": CaptionBlock.current(tv).text,
            "captionPlace": { let c = CaptionBlock.current(tv); return c.text.isEmpty ? "" : "\(c.fromTop ? "top" : "bottom") \(c.y)" }(),
            "captionCues": tv.captionCues.count,
            "snr": tv.stats.snr ?? NSNull(),
            "locked": tv.stats.locked,
            "tuner": tv.tunerConnected,
            "previous": tv.previousChannel.map { $0.vchan } ?? NSNull(),
        ]
        if let t = tv.timeshift {
            d["timeshift"] = ["start": t.start, "end": t.end, "pos": t.pos, "paused": t.paused, "behind": t.behind, "atLive": t.atLive]
        }
        d["video"] = [tv.video.resolution, tv.video.codec, tv.video.decoding, tv.video.audio].map { $0 ?? "-" }
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    private static func postKey(_ code: UInt16, chars: String, flags: NSEvent.ModifierFlags) {
        guard let w = mainWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    private static func post(_ type: NSEvent.EventType, _ p: NSPoint, _ w: NSWindow) {
        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    /// An app may always capture its own windows (no Screen Recording permission needed).
    private static func snap(_ name: String) {
        guard let dir = dir else { return }
        let wins = NSApp.windows.filter { $0.isVisible && $0.frame.width > 50 }
            .sorted { $0.orderedIndex < $1.orderedIndex }
        for (i, w) in wins.enumerated() {
            guard let img = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber),
                                                    [.boundsIgnoreFraming]) else { continue }
            let rep = NSBitmapImageRep(cgImage: img)
            let url = dir.appendingPathComponent("\(name)-\(i + 1).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            note("wrote \(url.lastPathComponent) (\(w.title.isEmpty ? "untitled" : w.title), \(Int(w.frame.width))×\(Int(w.frame.height)))")
        }
    }
}
