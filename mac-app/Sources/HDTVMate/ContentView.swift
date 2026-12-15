import SwiftUI

/// The TV window: channels on the left, the picture filling the rest edge to edge (under a
/// transparent toolbar), and optionally signal details on the right. The controls float
/// over the picture in a glass bar that fades away while you watch and comes back when the
/// mouse moves. In full screen ("theater") only the picture is left.
struct ContentView: View {
    @EnvironmentObject var tv: TVModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var columnsBeforeTheater: NavigationSplitViewVisibility = .all
    @State private var theater = false
    @State private var controlsVisible = true
    @State private var overControls = false
    @State private var hideControls: DispatchWorkItem?
    @State private var lastHover: CGPoint?
    /// Full screen: signal details slid in because the mouse reached the right edge.
    @State private var peekInspector = false

    private static let panelWidth: CGFloat = 300
    /// The narrowest the picture gets to make room for signal details beside it.
    private static let minPicture: CGFloat = 360

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ChannelList()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            GeometryReader { g in
                // Beside the picture whenever the picture keeps a usable size; only in a tiny
                // window (or full screen) does the panel go over it, and then the controls and
                // labels move into the part of the picture that's still showing.
                let docked = !theater && tv.signalDetailsShown && g.size.width - Self.panelWidth >= Self.minPicture
                let floating = (theater && (peekInspector || tv.inspectorInTheater)) || (!theater && tv.signalDetailsShown && !docked)
                let covered: CGFloat = floating && !(theater && peekInspector && !tv.inspectorInTheater) ? Self.panelWidth : 0
                HStack(spacing: 0) {
                    stage(width: g.size.width - (docked ? Self.panelWidth : 0), covered: covered)
                    if docked {
                        SignalPanel(live: tv.live)
                            .frame(width: 300)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tv.signalDetailsShown)
                .overlay(alignment: .trailing) {
                    // full screen, or a window too narrow for the panel: slide it over the picture
                    if floating {
                        SignalPanel(live: tv.live)
                            .frame(width: 300)
                            .frame(maxHeight: .infinity)
                            .background(.regularMaterial)
                            .shadow(color: .black.opacity(0.4), radius: 16)
                            .onHover { inside in
                                if !inside && peekInspector {
                                    withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { peekInspector = false }
                                }
                            }
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .navigationTitle("")
        .preferredColorScheme(.dark)          // the TV window is always dark, like a cinema
        .toolbar { toolbar }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowAccessor { w in
            // The TV window is always dark: it frames a picture, like a cinema.
            if w.appearance?.name != .darkAqua { w.appearance = NSAppearance(named: .darkAqua) }
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.backgroundColor = .black
            MainWindow.adopt(w)
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { n in
            // Full screen from the green button, the menu or a double-click is always theater,
            // switched on before macOS starts the animation so no title bar comes along.
            guard let w = n.object as? NSWindow, w === tv.player.view.window else { return }
            if !theater { enterTheater() }
            FullScreenChrome.hide(true, in: w)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { n in
            guard let w = n.object as? NSWindow, w === tv.player.view.window else { return }
            FullScreenChrome.hide(true, in: w)
            // macOS creates the title-bar strip window as the animation ends; catch it once it exists
            for delay in [0.1, 0.5, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if w.styleMask.contains(.fullScreen) { FullScreenChrome.hide(true, in: w) }
                }
            }
            NSApp.presentationOptions = [.fullScreen, .autoHideToolbar, .autoHideMenuBar, .autoHideDock]
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { n in
            guard let w = n.object as? NSWindow, w === tv.player.view.window else { return }
            FullScreenChrome.hide(false, in: w)
            if theater { leaveTheater() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { n in
            guard let w = n.object as? NSWindow, w === tv.player.view.window else { return }
            NSApp.presentationOptions = []
            // the toolbar was hidden for full screen; make sure it's back once macOS is done
            w.toolbar?.isVisible = true
            DispatchQueue.main.async { if !w.styleMask.contains(.fullScreen) { w.toolbar?.isVisible = true } }
        }
        .onChange(of: tv.sheet) { which in
            // other parts of the app (notices, the test hook) ask for a window this way
            guard let which = which else { return }
            openWindow(id: which.rawValue)
            tv.sheet = nil
        }
        .onChange(of: tv.transport.paused) { _ in pokeControls() }
        .onChange(of: tv.playerState) { _ in pokeControls() }
        .onChange(of: tv.pokeCount) { _ in pokeControls() }
        .onAppear {
            tv.toggleFullScreen = { toggleTheater() }
            tv.resumeIfNeeded()
            pokeControls()
        }
    }

    // MARK: - The picture and what floats over it

    /// `covered`: how much of the picture's right side signal details are lying over.
    private func stage(width: CGFloat, covered: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            PlayerArea(theater: theater, chromeVisible: showChrome, covered: covered, onDoubleClick: toggleTheater)
            // keeps the toolbar and the controls readable on bright pictures
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: theater ? 120 : 110)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 150)
            }
            .opacity(showChrome ? 1 : 0)
            .allowsHitTesting(false)
            if showChrome {
                ControlBar(theater: theater, compact: width - covered < 620)
                    .frame(maxWidth: theater ? 1040 : 880)
                    .padding(.horizontal, theater ? 40 : 18)
                    .padding(.trailing, covered)
                    .padding(.bottom, theater ? 30 : 16)
                    .onHover { inside in
                        overControls = inside
                        if inside { hideControls?.cancel() } else { scheduleHide(after: theater ? 2.5 : 3.5) }
                    }
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showChrome)
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                if theater && !tv.inspectorInTheater {
                    // right edge: slide the signal details in (like the channel list on the left)
                    if p.x >= width - 4, !peekInspector {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { peekInspector = true }
                    } else if peekInspector, p.x < width - Self.panelWidth - 30 {
                        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { peekInspector = false }
                    }
                }
                // Only a real move shows the controls: ignore jitter, and the "re-enter" events
                // macOS sends when the controls fade out from under a pointer that's standing still.
                if let last = lastHover {
                    let moved: CGFloat = abs(last.x - p.x) + abs(last.y - p.y)
                    if moved < 6 { return }
                }
                lastHover = p
                pokeControls()
            case .ended:
                // leaving the picture (e.g. into the channel list): fade the controls soon
                if !theater && !overControls { scheduleHide(after: 0.8) }
            }
        }
    }

    /// Controls, top scrim and title are up: mouse moved recently, paused, or nothing playing.
    private var showChrome: Bool {
        controlsVisible || tv.transport.paused || tv.playerState != .playing
    }

    /// At the leading edge, over the picture. (`.primaryAction` is leading on macOS 13 but
    /// trailing on newer versions, where it landed on top of the signal details panel.)
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if let other = tv.counterpart {
                Button { tv.play(other) } label: {
                    Label("Watch on ATSC \(other.std)", systemImage: "arrow.left.arrow.right")
                }
                .help("Watch \(other.label) \(other.name) on ATSC \(other.std) instead (RF \(other.rf))")
                .disabled(tv.scanning)
            }
            Button { openWindow(id: "guide") } label: {
                Label("Guide", systemImage: "calendar.day.timeline.left")
            }
            .help("Program guide (⌥⌘G)")
            Button { openWindow(id: "recordings") } label: {
                Label("Recordings", systemImage: "film.stack")
            }
            .help("Recordings (⌥⌘R)")
            Menu {
                Button("UHF Channels 14–36") { tv.scan(14, 36) }
                Button("All Channels 2–36") { tv.scan(2, 36) }
            } label: {
                Label("Scan", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(tv.scanning || !tv.driverOK || !tv.tunerConnected)
            .help(tv.tunerConnected ? "Scan for channels" : "Plug in the HDTV Mate to scan")
            Toggle(isOn: $tv.showInspector) {
                Label { Text("Signal Details") } icon: {
                    // the same bars as the signal button in the controls
                    SignalBars(quality: tv.signalQuality, active: tv.playing != nil)
                }
            }
            .help("Show or hide signal details (⌥⌘I)")
        }
    }

    // MARK: - Full screen

    /// Double-click the video, the full screen button, the green button, ⌃⌘F or Esc all just
    /// ask macOS; the will-enter / will-exit notifications switch the picture-only view on
    /// and off, so every way in or out behaves the same.
    private func toggleTheater() {
        tv.player.view.window?.toggleFullScreen(nil)
    }

    private func enterTheater() {
        columnsBeforeTheater = columns
        overControls = false
        withAnimation(.easeInOut(duration: 0.2)) {
            theater = true
            columns = .detailOnly
        }
        tv.inspectorInTheater = false
        tv.isTheater = true
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private func leaveTheater() {
        hideControls?.cancel()
        lastHover = nil
        overControls = false
        withAnimation(.easeInOut(duration: 0.2)) {
            theater = false
            columns = columnsBeforeTheater
        }
        tv.isTheater = false
        peekInspector = false
        pokeControls()
    }

    // MARK: - Showing and hiding the controls

    /// Show the controls; they fade after a few seconds unless the pointer is on them or the
    /// picture is paused.
    private func pokeControls() {
        if !controlsVisible { withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true } }
        scheduleHide(after: theater ? 2.5 : 3.5)
    }

    private func scheduleHide(after seconds: Double) {
        hideControls?.cancel()
        let work = DispatchWorkItem {
            guard !overControls, !tv.transport.paused, tv.playerState == .playing else { return }
            withAnimation(.easeIn(duration: 0.35)) { controlsVisible = false }
            if theater { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        hideControls = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

/// In full screen macOS keeps a separate title-bar strip window at the top of the screen
/// (it slides down with the toolbar). With the toolbar hidden it only ever showed as a
/// thin line that flickered whenever the title updated, so make it invisible there.
enum FullScreenChrome {
    static func hide(_ hidden: Bool, in window: NSWindow) {
        window.toolbar?.isVisible = !hidden
        window.titlebarSeparatorStyle = hidden ? .none : .automatic
        for w in NSApp.windows where w !== window && isTitlebarStrip(w) {
            w.alphaValue = hidden ? 0 : 1
        }
    }

    static func isTitlebarStrip(_ w: NSWindow) -> Bool {
        let cls = String(describing: type(of: w))
        return cls.contains("FullScreen") || cls.contains("Titlebar") || cls.contains("ToolbarFull")
    }
}

/// The TV window's close button quits the app (asking first while recording), so sound or a
/// recording never keeps going after the TV window is gone. ⌘W and the menu land on
/// `willClose`, which quits too.
enum MainWindow {
    private static weak var window: NSWindow?
    private static var observer: Any?

    static func adopt(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        if let close = w.standardWindowButton(.closeButton) {
            close.target = QuitTarget.shared
            close.action = #selector(QuitTarget.quit)
        }
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            NSApp.terminate(nil)
        }
    }

    final class QuitTarget: NSObject {
        static let shared = QuitTarget()
        @objc func quit() { NSApp.terminate(nil) }
    }
}
