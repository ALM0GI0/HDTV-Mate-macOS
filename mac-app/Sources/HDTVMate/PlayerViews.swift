import SwiftUI

struct MPVViewRep: NSViewRepresentable {
    let player: MPVPlayer
    func makeNSView(context: Context) -> NSView { player.view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The picture, with everything that sits on top of it. Overlays are always drawn in the
/// dark appearance: they sit on video, whatever the Mac's appearance is.
struct PlayerArea: View {
    @EnvironmentObject var tv: TVModel
    let theater: Bool
    let controlsVisible: Bool
    let onDoubleClick: () -> Void

    var body: some View {
        ZStack {
            Color.black
            MPVViewRep(player: tv.player)
                .accessibilityLabel(tv.playing.map { "Video: \($0.label) \($0.name)" } ?? "Video")
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onDoubleClick() }
            PlayerStateView(live: tv.live)
            overlays
        }
        .environment(\.colorScheme, .dark)
        .frame(minHeight: 280)
    }

    private var overlays: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                if tv.playing != nil && (tv.bannerVisible || (theater && controlsVisible)) {
                    ChannelBanner(live: tv.live)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 8) {
                    if !tv.channelEntry.isEmpty {
                        ChannelEntryView(text: tv.channelEntry)
                            .transition(.opacity)
                    }
                    StatusBadges(live: tv.live)
                }
            }
            .padding(14)
            .animation(.easeInOut(duration: 0.25), value: tv.bannerVisible)
            .animation(.easeInOut(duration: 0.15), value: tv.channelEntry.isEmpty)
            Spacer(minLength: 0)
            if !theater {
                TimeshiftOverlay(live: tv.live)
            }
        }
        .overlay(alignment: .top) {
            if let note = tv.notice {
                NoticeView(notice: note)
                    .padding(.top, 14)
                    .padding(.horizontal, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: tv.notice)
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
                VStack(spacing: 14) {
                    Text(ch.label)
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(ch.name).font(.title3.weight(.medium))
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(live.stats.locked ? "Signal found, starting the picture…" : "Tuning RF \(ch.rf) (\(TVModel.mhz(ch.rf)) MHz)…")
                            .monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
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
            StateCard(icon: "antenna.radiowaves.left.and.right", title: "Find Your Channels",
                      message: "Scan once to find the stations your antenna receives. It takes a few minutes.") {
                Button("Scan for Channels") { tv.scan(14, 36) }.keyboardShortcut(.defaultAction)
                Menu("More") { Button("Scan All Channels 2–36") { tv.scan(2, 36) } }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
            }
        case .idle:
            VStack(spacing: 10) {
                Image(systemName: "play.tv").font(.system(size: 46, weight: .thin))
                Text("Pick a channel").font(.title2.weight(.medium))
                Text("Choose one on the left, or type its number (like 13.1).")
                    .font(.callout).foregroundStyle(.secondary)
                if let last = tv.previousChannel ?? tv.lastChannelSaved {
                    Button("Watch \(last.label) \(last.name)") { tv.play(last) }
                        .padding(.top, 6)
                }
            }
            .foregroundStyle(.white.opacity(0.85))
        }
    }
}

/// Icon, title, message and buttons in the middle of the picture.
struct StateCard<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    var progress = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            if progress {
                ProgressView().controlSize(.large)
            } else {
                Image(systemName: icon).font(.system(size: 42, weight: .thin))
            }
            Text(title).font(.title2.weight(.semibold))
            if !message.isEmpty {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            HStack(spacing: 10) { actions() }
                .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(28)
    }
}

// MARK: - Channel banner

/// Shown for a few seconds after a channel change (and on ⌘I or "i"): the number, the
/// station, what's on now with its progress, what's next, and the picture's format.
struct ChannelBanner: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        if let ch = tv.playing {
            let (now, next) = ch.nowAndNext(tv.now)
            HStack(alignment: .top, spacing: 14) {
                Text(ch.label)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(ch.name).font(.headline).lineLimit(1)
                        Badge(text: "ATSC \(ch.std)")
                        ForEach(formatBadges, id: \.self) { Badge(text: $0) }
                    }
                    if let e = now {
                        Text(e.title.isEmpty ? "Untitled" : e.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        HStack(spacing: 8) {
                            ProgressView(value: min(1, max(0, (tv.now.timeIntervalSince1970 - e.start) / max(1, e.dur))))
                                .progressViewStyle(.linear)
                                .frame(width: 120)
                                .tint(.white)
                            Text(timeRange(e)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    } else {
                        Text(ch.isATSC3 ? "No guide for ATSC 3.0 channels yet" : "No guide information")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let n = next {
                        Text("Next: \(n.title) · \(startTime(n))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 520, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.1)))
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
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.55), lineWidth: 1))
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
    }
}

/// Digits typed to pick a channel: "13._"
struct ChannelEntryView: View {
    let text: String
    var body: some View {
        Text(text + "_")
            .font(.system(size: 40, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(.white)
            .accessibilityLabel("Channel \(text)")
    }
}

// MARK: - Badges in the corner (REC, saving, weak signal)

struct StatusBadges: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let start = tv.recordingStart {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    pill("REC " + TimeshiftBar.clock(ctx.date.timeIntervalSince(start)), icon: "record.circle.fill", bg: .red)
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
                pill("Weak signal", icon: "exclamationmark.triangle.fill", bg: .orange, fg: .black)
                    .help("Reception is close to dropping out. Adjusting the antenna may help; the Signal Details panel shows live levels.")
            }
            if tv.playing?.isATSC3 == true && tv.noAudioDecoder {
                pill("No sound: AC-4 decoder not installed", icon: "speaker.slash.fill", bg: .black.opacity(0.55))
            }
        }
        .allowsHitTesting(true)
    }

    private func pill(_ text: String, icon: String?, bg: Color, fg: Color = .white, small: Bool = false) -> some View {
        Group {
            if let icon = icon { Label(text, systemImage: icon) } else { Text(text) }
        }
        .font(small ? .caption2.weight(.medium) : .caption.weight(.bold))
        .monospacedDigit()
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(bg, in: Capsule())
        .foregroundStyle(fg)
    }
}

// MARK: - Notices

struct NoticeView: View {
    let notice: Notice
    @EnvironmentObject var tv: TVModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(notice.text)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if let title = notice.actionTitle, let run = notice.action {
                Button(title) { tv.dismissNotice(); run() }
                    .controlSize(.small)
            }
            if notice.kind == .error || notice.action != nil {
                Button { tv.dismissNotice() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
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
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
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
