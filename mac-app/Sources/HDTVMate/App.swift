import SwiftUI

@main
struct HDTVMateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var tv = TVModel.shared

    var body: some Scene {
        // One TV window: the player view exists once, so there are no tabs or second windows.
        Window("HDTV Mate", id: "main") {
            ContentView()
                .environmentObject(tv)
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 720)
        .commands { TVCommands(tv: tv) }

        Window("Program Guide", id: "guide") {
            GuideView().environmentObject(tv)
        }
        .defaultSize(width: 980, height: 640)
        .keyboardShortcut("g", modifiers: [.command, .option])

        Window("Recordings", id: "recordings") {
            RecordingsView().environmentObject(tv)
        }
        .defaultSize(width: 760, height: 520)
        .keyboardShortcut("r", modifiers: [.command, .option])

        Window("Log", id: "log") {
            LogView().environmentObject(tv)
        }
        .defaultSize(width: 820, height: 480)
        .keyboardShortcut("l", modifiers: [.command, .option])

        Window("Keyboard Shortcuts", id: "shortcuts") {
            ShortcutsView()
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView().environmentObject(tv)
        }
        .windowResizability(.contentMinSize)     // resizable down to the form's minimum size
    }
}

struct TVCommands: Commands {
    @ObservedObject var tv: TVModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .appInfo) {
            Button("About HDTV Mate") { AboutPanel.show() }
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: "shortcuts") }
                .keyboardShortcut("/", modifiers: .command)
            Button("Show Log") { openWindow(id: "log") }
            Divider()
            Button("HDTV Mate on GitHub") { NSWorkspace.shared.open(AboutPanel.repo) }
            Button("Report a Problem…") { NSWorkspace.shared.open(AboutPanel.repo.appendingPathComponent("issues/new")) }
        }
        SidebarCommands()
        CommandMenu("Channels") {
            Button("Previous Channel") { tv.step(-1) }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Next Channel") { tv.step(1) }
                .keyboardShortcut(.downArrow, modifiers: .command)
            Button(tv.previousChannel.map { "Last Channel (\($0.label) \($0.name))" } ?? "Last Channel") { tv.playLastChannel() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(tv.previousChannel == nil)
            if let other = tv.counterpart {
                Button("Watch on ATSC \(other.std)") { tv.play(other) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            Divider()
            Button(tv.playing.map { tv.favorites.contains($0.id) ? "Remove from Favorites" : "Add to Favorites" } ?? "Add to Favorites") {
                if let ch = tv.playing { tv.toggleFavorite(ch) }
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(tv.playing == nil)
            Button("Show Channel Info") { tv.showBanner() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(tv.playing == nil)
            Divider()
            Button("Program Guide") { openWindow(id: "guide") }
            Button("Recordings") { openWindow(id: "recordings") }
            Divider()
            Menu("Scan for Channels") {
                Button("UHF Channels 14–36") { tv.scan(14, 36) }
                Button("All Channels 2–36") { tv.scan(2, 36) }
            }
            .disabled(tv.scanning || !tv.driverOK)
            if tv.scanning {
                Button("Cancel Scan") { tv.cancelScan() }
            }
        }
        CommandMenu("Controls") {
            Button(tv.transport.paused ? "Play" : "Pause") { tv.togglePause() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(!tv.canTimeshift)
            // ⌥⌘ arrows: plain ⌘← / ⌘→ belong to text fields (moving the cursor in search);
            // while watching, the bare arrow keys skip too.
            Button("Back 10 Seconds") { tv.skip(-10) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!tv.canTimeshift)
            Button("Forward 30 Seconds") { tv.skip(30) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!tv.canTimeshift || !tv.transport.canSkipForward)
            Button("Go to Live") { tv.goLive() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!tv.canTimeshift || tv.transport.atLive)
            Divider()
            Button(tv.isRecording ? "Stop Recording" : "Record") { tv.toggleRecord() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!tv.isRecording && !tv.canRecord)
            Button("Stop") { tv.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(tv.playing == nil)
            Divider()
            Button("Volume Up") { tv.nudgeVolume(10) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Volume Down") { tv.nudgeVolume(-10) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Toggle("Mute", isOn: $tv.muted)
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Toggle("Closed Captions", isOn: $tv.captionsOn)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!tv.captionsAvailable)
            if tv.audioTracks.count > 1 {
                Picker("Audio Track", selection: Binding<Int?>(
                    get: { tv.audioTrackID },
                    set: { id in if let t = tv.audioTracks.first(where: { $0.id == id }) { tv.selectAudio(t) } })) {
                    ForEach(tv.audioTracks) { t in Text(t.detail.isEmpty ? t.title : "\(t.title) — \(t.detail)").tag(Optional(t.id)) }
                }
            }
        }
        CommandGroup(after: .sidebar) {
            Button(tv.signalDetailsShown ? "Hide Signal Details" : "Show Signal Details") { tv.toggleSignalDetails() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        UITestHook.start()
        // Like a TV remote, in the TV window only and never while typing:
        //   Space pause/play · ← / → back 10 s / forward 30 s · digits (and . or -) pick a
        //   channel, Return tunes it now · Esc cancels the entry or leaves full screen · i info.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            AppDelegate.handleKey(event) ? nil : event
        }
    }

    /// True if the key was used.
    private static func handleKey(_ event: NSEvent) -> Bool {
        let tv = TVModel.shared
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let win = NSApp.keyWindow, win.attachedSheet == nil,
              tv.player.view.window === win else { return false }
        let responder = win.firstResponder
        if responder is NSText { return false }                       // a text field is being edited
        // With Full Keyboard Access a focused button/slider owns Space and arrows (the
        // channel list is a table view, which is fine to type over).
        let controlFocused = responder is NSControl && !(responder is NSTableView)
        let chars = event.charactersIgnoringModifiers ?? ""
        if let c = chars.first, chars.count == 1, c.isNumber || ((c == "." || c == "-") && !tv.channelEntry.isEmpty) {
            if event.modifierFlags.contains(.shift) { return false }
            tv.typeChannel(c)
            return true
        }
        switch event.keyCode {
        case 36, 76:                                                  // Return / Enter
            guard !tv.channelEntry.isEmpty else { return false }
            tv.commitChannelEntry()
            return true
        case 53:                                                      // Esc
            if !tv.channelEntry.isEmpty { tv.cancelChannelEntry(); return true }
            if tv.bannerVisible { tv.hideBanner() }
            if win.styleMask.contains(.fullScreen) { win.toggleFullScreen(nil); return true }
            return false
        default:
            break
        }
        guard tv.playing != nil, !event.modifierFlags.contains(.shift) else { return false }
        // Space always plays/pauses (also in full screen, where a clicked control in the
        // floating bar would otherwise keep the key); arrows yield to a focused slider.
        if event.keyCode == 49 {
            if !event.isARepeat { tv.togglePause() }
            return true
        }
        guard !controlFocused else { return false }
        switch event.keyCode {
        case 123: tv.skip(-10)                                        // ←
        case 124: tv.skip(30)                                         // →
        case 34: tv.showBanner()                                      // i
        default: return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let tv = TVModel.shared
        guard tv.isRecording else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit While Recording?"
        alert.informativeText = "Quitting stops the recording in progress. What's been recorded so far is saved"
            + (tv.recordFormat == "mp4" ? " and converted to MP4." : ".")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        TVModel.shared.shutdown()
    }
}

/// The About box, with credits for the open-source parts the app is built on.
enum AboutPanel {
    static let repo = URL(string: "https://github.com/ALM0GI0/HDTV-Mate-macOS")!

    static func show() {
        let body = NSMutableAttributedString()
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.paragraphSpacing = 6
        func add(_ s: String, bold: Bool = false, link: URL? = nil) {
            var a: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: bold ? .semibold : .regular),
                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p,
            ]
            if let link = link { a[.link] = link }
            body.append(NSAttributedString(string: s, attributes: a))
        }
        add("Over-the-air TV for the GTMedia HDTV Mate.\n")
        add("github.com/ALM0GI0/HDTV-Mate-macOS\n\n", link: repo)
        add("Built with\n", bold: true)
        add("mpv (libmpv) · FFmpeg · libusb · Python\n")
        add("Tuner driver based on cxd28xx (GPL-2.0)\n")
        add("AC-4 decoding: ffmpeg-ac4 (ferrellsl)\n\n")
        add("The app is MIT-licensed; the tuner driver is GPL-2.0.")
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: body])
    }
}

/// Help › Keyboard Shortcuts.
struct ShortcutsView: View {
    private let groups: [(String, [(String, String)])] = [
        ("Watching", [("Space", "Pause / play"), ("←  →", "Back 10 s / forward 30 s"), ("⌘L", "Go to live"),
                      ("i  or  ⌘I", "Channel info"), ("⌃⌘F  or double-click", "Full screen"), ("Esc", "Leave full screen")]),
        ("Channels", [("1 3 . 1", "Type a number to tune it"), ("⌘↑  ⌘↓", "Previous / next channel"), ("⌘[", "Last channel"),
                      ("⌘D", "Add to / remove from favorites"), ("⇧⌘T", "Same station on ATSC 1.0 / 3.0")]),
        ("Sound & recording", [("⇧⌘M", "Mute"), ("⌥⌘↑  ⌥⌘↓", "Volume up / down"), ("⇧⌘C", "Closed captions"),
                               ("⌘R", "Record / stop recording")]),
        ("Windows", [("⌥⌘G", "Program guide"), ("⌥⌘R", "Recordings"), ("⌥⌘I", "Signal details"), ("⌥⌘L", "Log"), ("⌘,", "Settings")]),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups, id: \.0) { title, rows in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.headline)
                        VStack(spacing: 0) {
                            ForEach(rows, id: \.1) { key, what in
                                HStack {
                                    Text(what)
                                    Spacer()
                                    Text(key)
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary))
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)
                                if rows.last?.1 != what { Divider() }
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(.background.opacity(0.6)))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 460, height: 560)
    }
}
