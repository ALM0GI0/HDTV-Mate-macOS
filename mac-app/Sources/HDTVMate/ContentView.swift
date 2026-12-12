import SwiftUI

/// The TV window: channels on the left, the picture with its control bar in the middle,
/// and (optionally) signal details on the right. In full screen ("theater") only the
/// picture is left; moving the mouse brings the controls up over it.
struct ContentView: View {
    @EnvironmentObject var tv: TVModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var theater = false
    @State private var controlsVisible = false
    @State private var overControls = false
    @State private var hideControls: DispatchWorkItem?
    @State private var lastHover: CGPoint?
    /// Full screen: signal details slid in because the mouse reached the right edge.
    @State private var peekInspector = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ChannelList()
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
          GeometryReader { g in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        PlayerArea(theater: theater, controlsVisible: controlsVisible, onDoubleClick: toggleTheater)
                        if theater && controlsVisible {
                            ControlBar(floating: true)
                                .frame(maxWidth: 1100)
                                .padding(.horizontal, 40)
                                .padding(.bottom, 28)
                                .onHover { inside in
                                    overControls = inside
                                    if inside { hideControls?.cancel() } else { pokeControls() }
                                }
                                .transition(.opacity)
                        }
                    }
                    .onContinuousHover { phase in
                        guard theater, case .active(let p) = phase else { return }
                        // right edge: slide the signal details in (like the channel list on the left)
                        if !tv.inspectorInTheater {
                            if p.x >= g.size.width - 4, !peekInspector {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { peekInspector = true }
                            } else if peekInspector, p.x < g.size.width - 330 {
                                withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { peekInspector = false }
                            }
                        }
                        // ignore sub-pixel jitter so the controls only appear when you actually move the mouse
                        if let last = lastHover, abs(last.x - p.x) + abs(last.y - p.y) < 6 { return }
                        lastHover = p
                        pokeControls()
                    }
                    if !theater {
                        Divider()
                        ControlBar(floating: false)
                    }
                }
                // side panel (works on macOS 13; .inspector needs 14)
                // only when there's room for it next to a usable picture (else it would push the window wider)
                if tv.signalDetailsShown && g.size.width >= 680 {
                    Divider()
                    SignalPanel(live: tv.live)
                        .frame(width: 290)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tv.signalDetailsShown)
            .overlay(alignment: .trailing) {
                if theater && peekInspector && !tv.inspectorInTheater {
                    SignalPanel(live: tv.live)
                        .frame(width: 290)
                        .frame(maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.35), radius: 12)
                        .onHover { inside in
                            if !inside { withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { peekInspector = false } }
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            .frame(width: g.size.width, height: g.size.height)
          }
        }
        .navigationTitle(tv.playing.map { "\($0.label)  \($0.name)" } ?? "HDTV Mate")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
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
        .onChange(of: tv.transport.paused) { _ in if theater { pokeControls() } }
        .onAppear {
            tv.toggleFullScreen = { toggleTheater() }
            tv.resumeIfNeeded()
        }
    }

    private var subtitle: String {
        guard let ch = tv.playing else { return "" }
        return ch.nowAndNext(tv.now).0?.title ?? "ATSC \(ch.std) · RF \(ch.rf)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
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
            .disabled(tv.scanning || !tv.driverOK)
            .help("Scan for channels")
            Toggle(isOn: $tv.showInspector) {
                Label("Signal Details", systemImage: "sidebar.right")
            }
            .help("Show or hide signal details (⌥⌘I)")
        }
    }

    /// Double-click the video, the full screen button, the green button, ⌃⌘F or Esc all just
    /// ask macOS; the will-enter / will-exit notifications switch the picture-only view on
    /// and off, so every way in or out behaves the same.
    private func toggleTheater() {
        tv.player.view.window?.toggleFullScreen(nil)
    }

    private func enterTheater() {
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
        withAnimation(.easeInOut(duration: 0.2)) {
            theater = false
            controlsVisible = false
            columns = .all
        }
        tv.isTheater = false
        peekInspector = false
    }

    /// In full screen the controls appear when the mouse moves and fade after a moment,
    /// unless the pointer is on them or the picture is paused.
    private func pokeControls() {
        if !controlsVisible { withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true } }
        hideControls?.cancel()
        let work = DispatchWorkItem {
            guard !overControls, !tv.transport.paused else { return }
            withAnimation(.easeIn(duration: 0.3)) { controlsVisible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        hideControls = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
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
