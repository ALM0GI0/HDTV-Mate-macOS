import SwiftUI

struct MPVViewRep: NSViewRepresentable {
    let player: MPVPlayer
    func makeNSView(context: Context) -> NSView { player.view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The picture, with everything that sits on top of it. Overlays are always drawn in the
/// dark appearance: they sit on video.
struct PlayerArea: View {
    @EnvironmentObject var tv: TVModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let theater: Bool
    let chromeVisible: Bool
    let onDoubleClick: () -> Void

    var body: some View {
        ZStack {
            StageBackground(active: tv.playerState != .playing)
            MPVViewRep(player: tv.player)
                .opacity(tv.playerState == .playing || tv.playerState == .tuning ? 1 : 0)
                .accessibilityLabel(tv.playing.map { "Video: \($0.label) \($0.name)" } ?? "Video")
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onDoubleClick() }
                .contextMenu { PictureMenu() }
            PlayerStateView(live: tv.live)
            if tv.captionsOn && tv.playing != nil && tv.videoStarted {
                CaptionOverlay(liftForControls: chromeVisible, theater: theater)
            }
            overlays
        }
        .environment(\.colorScheme, .dark)
        .frame(minHeight: 280)
    }

    /// Room at the top for the (transparent) toolbar in a window.
    private var topInset: CGFloat { theater ? 24 : 60 }

    private var overlays: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    if tv.playing != nil && tv.videoStarted && (tv.bannerVisible || (theater && chromeVisible)) {
                        ChannelBanner(live: tv.live)
                            .transition(.opacity.combined(with: .offset(x: reduceMotion ? 0 : -12)))
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 8) {
                        if !tv.channelEntry.isEmpty {
                            ChannelEntryView(text: tv.channelEntry)
                                .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.92)))
                        }
                        StatusBadges(live: tv.live)
                    }
                }
                .padding(.horizontal, theater ? 28 : 18)
                .padding(.top, topInset)
                Spacer(minLength: 0)
            }
            .animation(.easeInOut(duration: 0.25), value: tv.bannerVisible)
            .animation(.easeInOut(duration: 0.15), value: tv.channelEntry.isEmpty)
            VStack {
                Spacer()
                if let note = tv.notice {
                    NoticeView(notice: note)
                        .padding(.horizontal, 40)
                        .padding(.bottom, chromeVisible ? (theater ? 150 : 128) : 30)
                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 10)))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: tv.notice)
            .animation(.easeInOut(duration: 0.25), value: chromeVisible)
        }
    }
}

/// What shows behind the states (no channel, tuning…): a deep gradient instead of flat black.
private struct StageBackground: View {
    let active: Bool

    var body: some View {
        ZStack {
            Color.black
            if active {
                RadialGradient(colors: [Color(red: 0.13, green: 0.16, blue: 0.30), Color(red: 0.03, green: 0.03, blue: 0.06)],
                               center: .init(x: 0.5, y: 0.35), startRadius: 20, endRadius: 700)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: active)
    }
}

/// Right-click on the picture.
private struct PictureMenu: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        if let ch = tv.playing {
            Button("Show Channel Info") { tv.showBanner() }
            Button(tv.favorites.contains(ch.id) ? "Remove from Favorites" : "Add to Favorites") { tv.toggleFavorite(ch) }
            Divider()
            if tv.canTimeshift { Button(tv.transport.paused ? "Play" : "Pause") { tv.togglePause() } }
            Button(tv.isRecording ? "Stop Recording" : "Record") { tv.toggleRecord() }
                .disabled(!tv.isRecording && !tv.canRecord)
            Toggle("Closed Captions", isOn: Binding(get: { tv.captionsOn }, set: { tv.captionsOn = $0 }))
                .disabled(!tv.captionsAvailable)
            if tv.audioTracks.count > 1 {
                Menu("Audio") {
                    ForEach(tv.audioTracks) { t in
                        Button((t.id == tv.audioTrackID ? "✓ " : "") + t.title) { tv.selectAudio(t) }
                    }
                }
            }
            Divider()
            Button(tv.signalDetailsShown ? "Hide Signal Details" : "Show Signal Details") { tv.toggleSignalDetails() }
            Button(tv.isTheater ? "Exit Full Screen" : "Full Screen") { tv.toggleFullScreen() }
            Divider()
            Button("Stop") { tv.stop() }
        } else {
            Button(tv.isTheater ? "Exit Full Screen" : "Full Screen") { tv.toggleFullScreen() }
        }
    }
}

// MARK: - Captions

/// Closed captions for both standards, drawn the same way: white semibold text with a soft
/// outline and shadow (no box), centered near the bottom of the picture and lifted above
/// the controls while they're showing. ATSC 1.0 text comes from mpv's caption decoder,
/// ATSC 3.0 from the station's caption track, timed on the video's clock.
struct CaptionOverlay: View {
    @EnvironmentObject var tv: TVModel
    let liftForControls: Bool
    let theater: Bool
    private static let wrap = 8_589_934_592.0 / 90_000      // MPEG-TS clock wraps every ~26.5 h

    var body: some View {
        GeometryReader { g in
            TimelineView(.periodic(from: .now, by: 0.15)) { _ in
                let text = current()
                VStack {
                    Spacer(minLength: 0)
                    if !text.isEmpty {
                        caption(text, height: g.size.height, width: g.size.width)
                            .padding(.bottom, liftForControls ? (theater ? 150 : 132) : max(28, g.size.height * 0.07))
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.2), value: liftForControls)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The caption on screen now.
    private func current() -> String {
        guard let ch = tv.playing else { return "" }
        let snap = tv.player.infoSnapshot()
        let raw: String
        if ch.isATSC3 {
            guard let pos = snap["time-pos"].flatMap(Double.init) else { return "" }
            let t = pos.truncatingRemainder(dividingBy: CaptionOverlay.wrap)
            raw = tv.captionCues.last(where: { $0.start <= t + 0.05 && t < $0.end })?.text ?? ""
        } else {
            raw = snap["sub-text"] ?? ""
        }
        // tidy: no stray indentation or blank lines (608 pads lines to position them)
        return raw.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func caption(_ text: String, height: CGFloat, width: CGFloat) -> some View {
        Text(text)
            .font(.system(size: max(16, min(40, height * 0.046)), weight: .semibold))
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .foregroundStyle(.white)
            // outline + soft shadow: readable on any picture without covering it with a box
            .shadow(color: .black.opacity(0.95), radius: 1, x: 0, y: 0)
            .shadow(color: .black.opacity(0.9), radius: 1.5, x: 0, y: 1)
            .shadow(color: .black.opacity(0.55), radius: 8, x: 0, y: 2)
            .frame(maxWidth: min(1000, width * 0.8))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - States (no tuner, tuning, no signal, failed…)

struct PlayerStateView: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch tv.playerState {
        case .playing:
            EmptyView()
        case .tuning:
            if let ch = tv.playing {
                VStack(spacing: 16) {
                    ChannelTile(ch: ch, size: CGSize(width: 112, height: 80))
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    VStack(spacing: 4) {
                        Text("\(ch.label)  \(ch.name)").font(.system(size: 22, weight: .semibold, design: .rounded))
                        if let e = ch.nowAndNext(tv.now).0, !e.title.isEmpty {
                            Text(e.title).font(.callout).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(live.stats.locked ? "Signal found, starting the picture…" : "Tuning RF \(ch.rf) · \(TVModel.mhz(ch.rf)) MHz…")
                            .monospacedDigit()
                    }
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                }
                .foregroundStyle(.white)
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
            }
        case .noSignal:
            StateCard(icon: "antenna.radiowaves.left.and.right.slash", title: "No Signal",
                      message: tv.playing.map { "Nothing was received on RF \($0.rf) (\(TVModel.mhz($0.rf)) MHz). Check the antenna and its cable, or try another channel." } ?? "") {
                if let ch = tv.playing { Button("Try Again") { tv.play(ch, force: true) } }
                if let other = tv.counterpart { Button("Watch on ATSC \(other.std)") { tv.play(other) } }
            }
        case .failed(let message):
            StateCard(icon: "exclamationmark.triangle", title: tv.failedChannel.map { "\($0.label) \($0.name) Stopped" } ?? "Playback Stopped",
                      message: message) {
                if tv.failedChannel != nil { Button("Try Again") { tv.retry() }.keyboardShortcut(.defaultAction) }
                Button("Show Log") { openWindow(id: "log") }
            }
        case .scanning:
            StateCard(icon: "antenna.radiowaves.left.and.right", title: "Scanning for Channels",
                      message: tv.scanMessage, progress: true) {
                Button("Cancel Scan") { tv.cancelScan() }
            }
        case .noTuner:
            StateCard(icon: "cable.connector", title: "Connect Your HDTV Mate",
                      message: "Plug the tuner into a USB port on this Mac and connect an antenna. It's recognized as soon as it's plugged in.") { EmptyView() }
        case .noDriver:
            StateCard(icon: "wrench.and.screwdriver", title: "Driver Not Found",
                      message: "Set the driver folder in Settings.") {
                Button("Open Settings") { TVModel.openSettings() }
            }
        case .noChannels:
            StateCard(icon: "sparkles.tv", title: "Find Your Channels",
                      message: "Scan once to find the stations your antenna receives. It takes a few minutes.") {
                Button("Scan for Channels") { tv.scan(14, 36) }.keyboardShortcut(.defaultAction)
                Menu("More") { Button("Scan All Channels 2–36") { tv.scan(2, 36) } }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
            }
        case .idle:
            IdleScreen()
        }
    }
}

/// Nothing playing: your favorites (or recent channels) as big tiles, one click to watch.
private struct IdleScreen: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        let favorites = tv.sidebarChannels.filter { tv.favorites.contains($0.id) && !$0.isDRM }
        let quick = Array((favorites.isEmpty ? tv.sidebarChannels.filter { !$0.isDRM } : favorites).prefix(8))
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text("What would you like to watch?")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("Pick a channel, or type its number (like 13.1).")
                    .font(.callout).foregroundStyle(.white.opacity(0.6))
            }
            if !quick.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(150), spacing: 14), count: min(4, quick.count)), spacing: 14) {
                    ForEach(quick) { ch in QuickTile(ch: ch, now: tv.now) { tv.play(ch) } }
                }
                Text(favorites.isEmpty ? "Tip: right-click a channel to add it to your favorites." : "Your favorites")
                    .font(.caption).foregroundStyle(.white.opacity(0.4))
            }
        }
        .foregroundStyle(.white)
        .padding(30)
    }
}

private struct QuickTile: View {
    let ch: Channel
    let now: Date
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ChannelTile(ch: ch, size: CGSize(width: 126, height: 70))
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(ch.label)  \(ch.name)").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(ch.nowAndNext(now).0?.title ?? "ATSC \(ch.std)")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            .padding(12)
            .frame(width: 150, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(hover ? 0.12 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(hover ? 0.2 : 0.08)))
            .scaleEffect(hover ? 1.03 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Watch \(ch.label) \(ch.name)")
    }
}

/// Icon, title, message and buttons in the middle of the picture, on a glass card.
struct StateCard<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    var progress = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(.white.opacity(0.08)).frame(width: 76, height: 76)
                if progress {
                    ProgressView().controlSize(.large)
                } else {
                    Image(systemName: icon).font(.system(size: 30, weight: .light))
                }
            }
            Text(title).font(.system(size: 22, weight: .semibold, design: .rounded))
            if !message.isEmpty {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            HStack(spacing: 10) { actions() }
                .controlSize(.large)
                .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 36)
        .padding(.vertical, 30)
        .glassPanel(cornerRadius: 24)
        .padding(30)
    }
}

// MARK: - Channel banner

/// Shown for a few seconds once a channel's picture is up (and on ⌘I or "i"): the station,
/// what's on now with its progress, what's next, and the picture's format.
struct ChannelBanner: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        if let ch = tv.playing {
            let (now, next) = ch.nowAndNext(tv.now)
            HStack(alignment: .top, spacing: 14) {
                ChannelTile(ch: ch, size: CGSize(width: 64, height: 46), showNumber: false)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(ch.label).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(ch.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Badge(text: ch.isATSC3 ? "NEXTGEN" : "ATSC 1.0")
                        ForEach(formatBadges, id: \.self) { Badge(text: $0) }
                    }
                    if let e = now {
                        Text(e.title.isEmpty ? "Untitled" : e.title)
                            .font(.system(size: 14, weight: .medium)).lineLimit(1)
                        HStack(spacing: 8) {
                            ProgressCapsule(value: (tv.now.timeIntervalSince1970 - e.start) / max(1, e.dur), height: 3)
                                .frame(width: 130)
                            Text(timeRange(e)).font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                        }
                    } else {
                        Text(ch.isATSC3 ? "No guide for ATSC 3.0 channels yet" : "No guide information")
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                    if let n = next {
                        Text("Up next · \(startTime(n))  \(n.title.isEmpty ? "Untitled" : n.title)")
                            .font(.caption).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: 520, alignment: .leading)
            .glassPanel(cornerRadius: 18)
            .foregroundStyle(.white)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }

    /// "1080i", "HDR", "5.1" from what the player reports.
    private var formatBadges: [String] {
        var out: [String] = []
        if let r = live.video.resolution, let open = r.firstIndex(of: "("), let close = r.firstIndex(of: ")") {
            out.append(String(r[r.index(after: open)..<close]))
        }
        if let d = live.video.dynamicRange, d != "SDR" { out.append(d.hasPrefix("HDR10") ? "HDR10" : "HDR") }
        if let a = live.video.audio, a.contains("5.1") { out.append("5.1") }
        return out
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.3)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.14)))
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
    }
}

/// Digits typed to pick a channel: "13._", with the channel it would tune.
struct ChannelEntryView: View {
    @EnvironmentObject var tv: TVModel
    let text: String

    var body: some View {
        let typed = text.hasSuffix(".") ? String(text.dropLast()) : text
        let match = TVModel.match(typed, in: tv.sidebarChannels)
        HStack(spacing: 12) {
            if let ch = match { ChannelTile(ch: ch, size: CGSize(width: 50, height: 36)) }
            VStack(alignment: .leading, spacing: 0) {
                Text(text + "_")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(match?.name ?? "No channel").font(.caption).foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassPanel(cornerRadius: 16)
        .foregroundStyle(.white)
        .accessibilityLabel("Channel \(text)")
    }
}

// MARK: - Badges in the corner (saving, weak signal, no sound)

struct StatusBadges: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let start = tv.recordingStart {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    pill("REC " + TimeshiftBar.clock(ctx.date.timeIntervalSince(start)), icon: "record.circle.fill", bg: Theme.live)
                }
                .accessibilityLabel("Recording")
                if let space = tv.recordSpace {
                    pill(space.text, icon: nil, bg: .black.opacity(0.55), small: true)
                }
            } else if tv.convertingCount > 0 {
                pill(tv.convertingCount > 1 ? "Saving \(tv.convertingCount) recordings…" : "Saving recording…",
                     icon: "arrow.down.doc", bg: .black.opacity(0.55))
            }
            if tv.videoStarted && tv.weakSignal {
                Button { tv.toggleSignalDetails() } label: {
                    pill("Weak signal", icon: "exclamationmark.triangle.fill", bg: .orange, fg: .black)
                }
                .buttonStyle(.plain)
                .help("Reception is close to dropping out. Click to see live signal levels while you adjust the antenna.")
            }
            if tv.playing?.isATSC3 == true && tv.noAudioDecoder {
                pill("No sound: AC-4 decoder not installed", icon: "speaker.slash.fill", bg: .black.opacity(0.55))
            }
        }
    }

    private func pill(_ text: String, icon: String?, bg: Color, fg: Color = .white, small: Bool = false) -> some View {
        Group {
            if let icon = icon { Label(text, systemImage: icon) } else { Text(text) }
        }
        .font(small ? .caption2.weight(.medium) : .caption.weight(.bold))
        .monospacedDigit()
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(bg, in: Capsule())
        .foregroundStyle(fg)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

// MARK: - Notices

struct NoticeView: View {
    let notice: Notice
    @EnvironmentObject var tv: TVModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).font(.system(size: 15, weight: .semibold))
            Text(notice.text)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if let title = notice.actionTitle, let run = notice.action {
                Button(title) { tv.dismissNotice(); run() }
                    .buttonStyle(GlassCapsuleButtonStyle(tint: .white.opacity(0.16)))
            }
            if notice.kind == .error || notice.action != nil {
                Button { tv.dismissNotice() } label: { Label("Dismiss", systemImage: "xmark") }
                    .buttonStyle(GlassIconButtonStyle(size: 24))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
        .glassPanel(cornerRadius: 16)
        .foregroundStyle(.white)
    }

    private var icon: String {
        switch notice.kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .info: return .white.opacity(0.8)
        case .success: return Color(red: 0.3, green: 0.85, blue: 0.45)
        case .warning: return .orange
        case .error: return Theme.live
        }
    }
}

// MARK: - Shared formatting

func timeRange(_ e: EPGEvent) -> String {
    TimeFormat.short.string(from: Date(timeIntervalSince1970: e.start)) + "–" + TimeFormat.short.string(from: Date(timeIntervalSince1970: e.end))
}

func startTime(_ e: EPGEvent) -> String {
    TimeFormat.short.string(from: Date(timeIntervalSince1970: e.start))
}

enum TimeFormat {
    static let short: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()
}
