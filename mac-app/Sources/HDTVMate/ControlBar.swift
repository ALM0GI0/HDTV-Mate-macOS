import SwiftUI

/// The glass control bar floating over the bottom of the picture:
/// what's on · pause & rewind (centered) · record, audio, volume, signal, full screen.
/// Above the buttons: the show's progress, or the pause-buffer scrubber when behind live.
struct ControlBar: View {
    @EnvironmentObject var tv: TVModel
    let theater: Bool
    /// A narrow picture: pause and rewind get a row of their own, so every button still fits.
    var compact = false

    var body: some View {
        VStack(spacing: 9) {
            ProgressRow(live: tv.live)
            if compact {
                if tv.activeTimeshiftMinutes > 0 && tv.playing != nil {
                    TransportButtons(live: tv.live)
                }
                HStack(spacing: 8) {
                    NowPlayingInfo(live: tv.live)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    RightControls(theater: theater)
                }
            } else {
                HStack(spacing: 12) {
                    NowPlayingInfo(live: tv.live)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if tv.activeTimeshiftMinutes > 0 && tv.playing != nil {
                        TransportButtons(live: tv.live)
                    }
                    RightControls(theater: theater)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .buttonStyle(GlassIconButtonStyle())
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 10)
        .glassPanel(cornerRadius: 20)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

// MARK: - Left: what's on

/// Station tile, channel and the program.
struct NowPlayingInfo: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        HStack(spacing: 10) {
            if let ch = tv.playing {
                ChannelTile(ch: ch, size: CGSize(width: 44, height: 32))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(0.1))
                    .frame(width: 44, height: 32)
                    .overlay(Image(systemName: "tv").font(.system(size: 14, weight: .semibold)).opacity(0.6))
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(tv.playing.map { "\($0.label)  \($0.name)" } ?? "Nothing playing")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let ch = tv.playing, tv.videoStarted {
                        LiveTag(atLive: live.timeshift?.atLive ?? !tv.transport.paused, isATSC3: ch.isATSC3)
                    }
                }
                Text(caption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        guard let ch = tv.playing else { return tv.channels.isEmpty ? "Scan to find channels" : "Pick a channel" }
        if !tv.videoStarted { return live.stats.locked ? "Starting the picture…" : "Tuning RF \(ch.rf)…" }
        if let e = ch.nowAndNext(tv.now).0 { return e.title.isEmpty ? "Untitled" : e.title }
        return "ATSC \(ch.std) · RF \(ch.rf)"
    }
}

/// "LIVE" next to the channel name (or "3.0" for NextGen channels when behind live).
private struct LiveTag: View {
    let atLive: Bool
    let isATSC3: Bool

    var body: some View {
        HStack(spacing: 3) {
            if atLive { LiveDot() }
            Text(atLive ? "LIVE" : "DELAYED")
        }
        .font(.system(size: 9, weight: .heavy))
        .tracking(0.4)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(.white.opacity(0.12)))
        .foregroundStyle(atLive ? .white : .white.opacity(0.7))
        .fixedSize()
    }
}

// MARK: - Above the buttons: program progress or the scrubber

struct ProgressRow: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        if let t = live.timeshift, tv.canTimeshift, !t.atLive {
            TimeshiftBar(t: t)
        } else if let ch = tv.playing, tv.videoStarted, let e = ch.nowAndNext(tv.now).0 {
            HStack(spacing: 10) {
                Text(startTime(e)).frame(minWidth: 52, alignment: .leading)
                ProgressCapsule(value: (tv.now.timeIntervalSince1970 - e.start) / max(1, e.dur),
                                height: 3, tint: .white.opacity(0.85), track: .white.opacity(0.16))
                Text(TimeFormat.short.string(from: Date(timeIntervalSince1970: e.end))).frame(minWidth: 52, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.5))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(e.title), \(timeRange(e))")
        }
    }
}

// MARK: - Center: pause & rewind

/// Back 10 s, play/pause, forward 30 s and Go Live.
struct TransportButtons: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        let t = live.timeshift
        let on = tv.canTimeshift && t != nil
        HStack(spacing: 6) {
            Button { tv.skip(-10) } label: { Label("Back 10 Seconds", systemImage: "gobackward.10") }
                .help("Back 10 seconds (←)")
                .disabled(!on)
            Button { tv.togglePause() } label: {
                Label(tv.transport.paused ? "Play" : "Pause", systemImage: tv.transport.paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(GlassIconButtonStyle(size: 40, prominent: true))
            .help(tv.transport.paused ? "Play (Space)" : "Pause live TV (Space)")
            .disabled(!tv.canTimeshift)
            Button { tv.skip(30) } label: { Label("Forward 30 Seconds", systemImage: "goforward.30") }
                .help("Forward 30 seconds (→)")
                .disabled(!on || !tv.transport.canSkipForward)
            Button { tv.goLive() } label: {
                HStack(spacing: 5) {
                    LiveDot(active: t?.atLive != false && !tv.transport.paused)
                    Text(t.map { $0.atLive ? "LIVE" : "−" + TimeshiftBar.clock($0.behind) } ?? "LIVE")
                        .monospacedDigit()
                }
                .frame(minWidth: 46)
            }
            .buttonStyle(GlassCapsuleButtonStyle(tint: t?.atLive == false ? Theme.live.opacity(0.85) : .white.opacity(0.12)))
            .help(t?.atLive == true ? "You're watching live" : "Jump to live (⌘L)")
            .accessibilityLabel(t?.atLive == true ? "Live" : "Go to live, \(TimeshiftBar.clock(t?.behind ?? 0)) behind")
            .disabled(!on || t?.atLive == true)
        }
        .fixedSize()
    }
}

// MARK: - Right: record, audio, volume, signal, full screen

struct RightControls: View {
    @EnvironmentObject var tv: TVModel
    var theater = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(slider: true)
            row(slider: false)
        }
    }

    private func row(slider: Bool) -> some View {
        HStack(spacing: 4) {
            RecordButton()
            AudioMenu()
            VolumeControl(slider: slider)
            Button { tv.toggleSignalDetails() } label: {
                SignalBars(quality: tv.signalQuality, active: tv.playing != nil)
            }
            .help("Signal: \(tv.signalQuality.word). Click for signal details (⌥⌘I)")
            .accessibilityLabel("Signal \(tv.signalQuality.word), show signal details")
            Button { tv.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop (⌘.)")
                .disabled(tv.playing == nil)
            Button { tv.toggleFullScreen() } label: {
                Label(theater ? "Exit Full Screen" : "Full Screen",
                      systemImage: theater ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(theater ? "Exit full screen (Esc or ⌃⌘F)" : "Full screen (⌃⌘F, or double-click the picture)")
        }
        .fixedSize()
    }
}

/// A red record dot; while recording, a "REC 0:12" pill that stops it.
struct RecordButton: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        if let start = tv.recordingStart {
            Button { tv.toggleRecord() } label: {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    HStack(spacing: 5) {
                        Image(systemName: "stop.fill").font(.system(size: 9, weight: .black))
                        Text("REC " + TimeshiftBar.clock(ctx.date.timeIntervalSince(start))).monospacedDigit()
                    }
                }
            }
            .buttonStyle(GlassCapsuleButtonStyle(tint: Theme.live))
            .help("Stop recording (⌘R)")
            .accessibilityLabel("Stop recording")
        } else {
            Button { tv.toggleRecord() } label: {
                Label("Record", systemImage: "record.circle")
                    .foregroundStyle(tv.canRecord ? Theme.live : .white.opacity(0.5))
            }
            .help("Record (⌘R)")
            .disabled(!tv.canRecord)
        }
    }
}

struct SignalBars: View {
    let quality: SignalQuality
    let active: Bool

    var body: some View {
        Image(systemName: "cellularbars", variableValue: active ? quality.level : 0)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 22)
            .accessibilityLabel(active ? "Signal \(quality.word)" : "Not tuned")
    }

    private var color: Color {
        guard active else { return .secondary }
        switch quality.level {
        case ..<0.35: return .orange
        case ..<0.6: return .yellow
        default: return Color(red: 0.3, green: 0.85, blue: 0.45)
        }
    }
}

/// Audio tracks (the station's real languages and described video) and closed captions.
struct AudioMenu: View {
    @EnvironmentObject var tv: TVModel
    @State private var hover = false

    var body: some View {
        // The visible button is drawn by us (so its hover circle is centered like the
        // others); a transparent menu on top of it handles the click.
        ZStack {
            Circle().fill(.white.opacity(hover ? 0.13 : 0))
            Image(systemName: tv.captionsOn && tv.captionsAvailable ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 32, height: 32)
        .opacity(tv.playing == nil ? 0.35 : 1)
        .overlay { menu }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("Audio language and closed captions")
        .accessibilityLabel("Audio and captions")
    }

    private var menu: some View {
        Menu {
            if tv.audioTracks.count > 1 {
                Picker("Audio", selection: Binding<Int?>(
                    get: { tv.audioTrackID },
                    set: { id in if let t = tv.audioTracks.first(where: { $0.id == id }) { tv.selectAudio(t) } })) {
                    ForEach(tv.audioTracks) { t in
                        Text(t.detail.isEmpty ? t.title : "\(t.title) — \(t.detail)").tag(Optional(t.id))
                    }
                }
                .pickerStyle(.inline)
                if tv.playing?.isATSC3 == true {
                    Text("Changing the language restarts the channel (a second or two).")
                }
                Divider()
            } else if let t = tv.audioTracks.first {
                Text("Audio: \(t.title)\(t.detail.isEmpty ? "" : " — \(t.detail)")")
                Divider()
            }
            Toggle("Closed Captions", isOn: $tv.captionsOn)
        } label: {
            Color.clear.frame(width: 32, height: 32)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .frame(width: 32, height: 32)
        .contentShape(Circle())
        .disabled(tv.playing == nil)
    }
}

struct VolumeControl: View {
    @EnvironmentObject var tv: TVModel
    let slider: Bool

    var body: some View {
        HStack(spacing: 2) {
            Button { tv.muted.toggle() } label: {
                Label(tv.muted ? "Unmute" : "Mute", systemImage: icon)
            }
            .help(tv.muted ? "Unmute (⇧⌘M)" : "Mute (⇧⌘M)")
            if slider {
                Slider(value: $tv.volume, in: 0...100)
                    .controlSize(.mini)
                    .tint(.white)
                    .frame(width: 78)
                    .accessibilityLabel("Volume")
                    .accessibilityValue("\(Int(tv.volume)) percent")
                    .padding(.trailing, 4)
            }
        }
    }

    private var icon: String {
        if tv.muted || tv.volume == 0 { return "speaker.slash.fill" }
        return tv.volume < 34 ? "speaker.wave.1.fill" : tv.volume < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

// MARK: - Pause & rewind scrubber

/// The buffered stretch of the channel with the playhead. Click or drag to move (a bubble
/// shows where you'd land); with keyboard focus, ← / → move it.
struct TimeshiftBar: View {
    @EnvironmentObject var tv: TVModel
    let t: Timeshift
    @State private var dragFraction: Double?
    @State private var hoverFraction: Double?

    static func clock(_ s: Double) -> String {
        let n = max(0, Int(s.rounded()))
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("−" + TimeshiftBar.clock(t.length))
                .frame(minWidth: 52, alignment: .leading)
                .help("How far back you can rewind on this channel")
            GeometryReader { g in
                let frac: Double = dragFraction ?? (t.length > 0 ? (t.pos - t.start) / t.length : 1)
                let active = dragFraction != nil || hoverFraction != nil
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18)).frame(height: active ? 6 : 4)
                    Capsule().fill(Color.accentColor).frame(width: max(4, g.size.width * frac), height: active ? 6 : 4)
                    Circle().fill(.white).shadow(color: .black.opacity(0.4), radius: 2)
                        .frame(width: active ? 14 : 10, height: active ? 14 : 10)
                        .offset(x: g.size.width * frac - (active ? 7 : 5))
                    if let f = dragFraction ?? hoverFraction {
                        Text("−" + TimeshiftBar.clock(t.length * (1 - f)))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.75), in: Capsule())
                            .fixedSize()
                            .offset(x: min(max(0, g.size.width * f - 22), g.size.width - 44), y: -18)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hoverFraction = max(0, min(1, p.x / max(1, g.size.width))) }
                    else { hoverFraction = nil }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in dragFraction = max(0, min(1, v.location.x / max(1, g.size.width))) }
                    .onEnded { v in
                        let f = max(0, min(1, v.location.x / max(1, g.size.width)))
                        dragFraction = nil
                        tv.seek(to: t.start + f * t.length)
                    })
                .animation(.easeOut(duration: 0.12), value: active)
            }
            .frame(height: 16)
            .focusable()
            .onMoveCommand { dir in
                if dir == .left { tv.skip(-10) } else if dir == .right { tv.skip(30) }
            }
            .accessibilityElement()
            .accessibilityLabel("Position in the pause buffer")
            .accessibilityValue("\(TimeshiftBar.clock(t.behind)) behind live")
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: tv.skip(30)
                case .decrement: tv.skip(-10)
                @unknown default: break
                }
            }
            Text(t.paused ? "Paused" : TimeshiftBar.clock(t.behind) + " behind")
                .frame(minWidth: 52, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.6))
    }
}
