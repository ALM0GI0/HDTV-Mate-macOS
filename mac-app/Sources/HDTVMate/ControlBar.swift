import SwiftUI

/// The bar under the picture (or floating over it in full screen), in three groups:
/// what's on · pause & rewind · record, audio & captions, volume, stop.
struct ControlBar: View {
    @EnvironmentObject var tv: TVModel
    let floating: Bool

    var body: some View {
        VStack(spacing: 8) {
            if floating { FloatingScrubber(live: tv.live) }
            HStack(spacing: 14) {
                NowPlayingInfo(live: tv.live)
                    .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                if tv.timeshiftMinutes > 0 {
                    TransportButtons(live: tv.live)
                }
                RightControls(fullScreen: floating)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .layoutPriority(2)
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, floating ? 12 : 9)
        .background {
            if floating {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.1))
            }
        }
        .forcedColorScheme(floating ? .dark : nil)
    }
}

private extension View {
    /// nil keeps the inherited appearance
    func forcedColorScheme(_ value: ColorScheme?) -> some View {
        transformEnvironment(\.colorScheme) { if let v = value { $0 = v } }
    }
}

/// Signal bars, channel, and the program with its progress.
struct NowPlayingInfo: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        HStack(spacing: 10) {
            SignalBars(quality: tv.signalQuality, active: tv.playing != nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(tv.playing.map { "\($0.label)  \($0.name)" } ?? "Nothing playing")
                    .font(.headline)
                    .lineLimit(1)
                if let ch = tv.playing, tv.videoStarted, let e = ch.nowAndNext(tv.now).0 {
                    HStack(spacing: 6) {
                        Text(e.title.isEmpty ? "Untitled" : e.title).lineLimit(1)
                        Text(timeRange(e)).monospacedDigit().foregroundStyle(.tertiary).lineLimit(1).layoutPriority(-1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        guard let ch = tv.playing else { return tv.channels.isEmpty ? "Scan to find channels" : "Pick a channel" }
        if !tv.videoStarted { return live.stats.locked ? "Starting the picture…" : "Tuning RF \(ch.rf)…" }
        return "ATSC \(ch.std) · RF \(ch.rf) · \(TVModel.mhz(ch.rf)) MHz"
    }
}

struct SignalBars: View {
    let quality: SignalQuality
    let active: Bool

    var body: some View {
        Image(systemName: "cellularbars", variableValue: active ? quality.level : 0)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 22)
            .help(active ? "Signal: \(quality.word)" : "Not tuned")
            .accessibilityLabel(active ? "Signal \(quality.word)" : "Not tuned")
    }

    private var color: Color {
        guard active else { return .secondary }
        switch quality.level {
        case ..<0.35: return .orange
        case ..<0.6: return .yellow
        default: return .green
        }
    }
}

/// Back 10 s, play/pause, forward 30 s and the LIVE pill.
struct TransportButtons: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        let t = live.timeshift
        let on = tv.canTimeshift && t != nil
        HStack(spacing: 4) {
            Button { tv.skip(-10) } label: { Label("Back 10 seconds", systemImage: "gobackward.10") }
                .help("Back 10 seconds (← or ⌘←)")
                .disabled(!on)
            Button { tv.togglePause() } label: {
                Label(tv.transport.paused ? "Play" : "Pause", systemImage: tv.transport.paused ? "play.fill" : "pause.fill")
                    .frame(width: 22)
            }
            .font(.system(size: 17))
            .help(tv.transport.paused ? "Play (Space)" : "Pause live TV (Space)")
            .disabled(!tv.canTimeshift)
            Button { tv.skip(30) } label: { Label("Forward 30 seconds", systemImage: "goforward.30") }
                .help("Forward 30 seconds (→ or ⌘→)")
                .disabled(!on || !tv.transport.canSkipForward)
            Button { tv.goLive() } label: {
                HStack(spacing: 4) {
                    Circle().fill(t?.atLive != false && !tv.transport.paused ? Color.red : Color.secondary).frame(width: 7, height: 7)
                    Text(t.map { $0.atLive ? "LIVE" : "−" + TimeshiftBar.clock($0.behind) } ?? "LIVE")
                        .font(.caption.weight(.bold)).monospacedDigit()
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.15), in: Capsule())
                .frame(minWidth: 58)
            }
            .help(t?.atLive == true ? "You're watching live" : "Jump to live (⌘L)")
            .accessibilityLabel(t?.atLive == true ? "Live" : "Go to live, \(TimeshiftBar.clock(t?.behind ?? 0)) behind")
            .disabled(!on || t?.atLive == true)
        }
        .labelStyle(.iconOnly)
        .imageScale(.large)
        .fixedSize()
    }
}

/// Record, audio & captions, volume, stop. Drops the volume slider when space is short.
struct RightControls: View {
    @EnvironmentObject var tv: TVModel
    var fullScreen = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(slider: true)
            row(slider: false)
        }
    }

    private func row(slider: Bool) -> some View {
        HStack(spacing: 10) {
            Button { tv.toggleRecord() } label: {
                Label(tv.isRecording ? "Stop Recording" : "Record",
                      systemImage: tv.isRecording ? "stop.circle.fill" : "record.circle")
                    .foregroundStyle(tv.isRecording || tv.canRecord ? Color.red : Color.secondary)
            }
            .help(tv.isRecording ? "Stop recording (⌘R)" : "Record (⌘R)")
            .disabled(!tv.isRecording && !tv.canRecord)
            AudioMenu()
            VolumeControl(slider: slider)
            Button { tv.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop (⌘.)")
                .disabled(tv.playing == nil)
            if fullScreen {
                Button { tv.toggleSignalDetails() } label: {
                    Label(tv.signalDetailsShown ? "Hide Signal Details" : "Show Signal Details", systemImage: "sidebar.right")
                }
                .help("Show or hide signal details (⌥⌘I)")
            }
            Button { tv.toggleFullScreen() } label: {
                Label(fullScreen ? "Exit Full Screen" : "Full Screen",
                      systemImage: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(fullScreen ? "Exit full screen (Esc or ⌃⌘F)" : "Full screen (⌃⌘F, or double-click the picture)")
        }
        .labelStyle(.iconOnly)
        .imageScale(.large)
        .fixedSize()
    }
}

/// Audio tracks (the station's real languages and described video) and closed captions.
struct AudioMenu: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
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
                .disabled(!tv.captionsAvailable)
            if !tv.captionsAvailable {
                Text("Captions aren't available on ATSC 3.0 channels yet.")
            }
        } label: {
            Label("Audio and Captions", systemImage: tv.captionsOn ? "captions.bubble.fill" : "captions.bubble")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Audio language and closed captions")
        .disabled(tv.playing == nil)
    }
}

struct VolumeControl: View {
    @EnvironmentObject var tv: TVModel
    let slider: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button { tv.muted.toggle() } label: {
                Label(tv.muted ? "Unmute" : "Mute", systemImage: icon).frame(width: 22)
            }
            .help(tv.muted ? "Unmute (⇧⌘M)" : "Mute (⇧⌘M)")
            if slider {
                Slider(value: $tv.volume, in: 0...100)
                    .controlSize(.mini)
                    .frame(width: 80)
                    .accessibilityLabel("Volume")
                    .accessibilityValue("\(Int(tv.volume)) percent")
            }
        }
    }

    private var icon: String {
        if tv.muted || tv.volume == 0 { return "speaker.slash.fill" }
        return tv.volume < 34 ? "speaker.wave.1.fill" : tv.volume < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

// MARK: - Pause & rewind scrubber

/// Over the bottom of the picture while you're behind live, so pausing never resizes the video.
struct TimeshiftOverlay: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        Group {
            if let t = live.timeshift, tv.canTimeshift, !t.atLive {
                TimeshiftBar(t: t)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: live.timeshift?.atLive)
    }
}

/// The same scrubber inside the floating full-screen controls.
struct FloatingScrubber: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        if let t = live.timeshift, tv.canTimeshift, !t.atLive {
            TimeshiftBar(t: t)
        }
    }
}

/// The buffered stretch of the channel, with the playhead; click or drag to move,
/// or use the arrow keys when it has VoiceOver/keyboard focus.
struct TimeshiftBar: View {
    @EnvironmentObject var tv: TVModel
    let t: Timeshift
    @State private var dragFraction: Double?

    static func clock(_ s: Double) -> String {
        let n = max(0, Int(s.rounded()))
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("−" + TimeshiftBar.clock(t.length))
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .help("How far back you can rewind on this channel")
            GeometryReader { g in
                let frac: Double = dragFraction ?? (t.length > 0 ? (t.pos - t.start) / t.length : 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 5)
                    Capsule().fill(Color.accentColor).frame(width: max(5, g.size.width * frac), height: 5)
                    Circle().fill(Color.white).shadow(radius: 1).frame(width: 13, height: 13)
                        .offset(x: g.size.width * frac - 6.5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in dragFraction = max(0, min(1, v.location.x / max(1, g.size.width))) }
                    .onEnded { v in
                        let f = max(0, min(1, v.location.x / max(1, g.size.width)))
                        dragFraction = nil
                        tv.seek(to: t.start + f * t.length)
                    })
            }
            .frame(height: 16)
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
            Text(t.paused ? "Paused · " + TimeshiftBar.clock(t.behind) + " behind" : TimeshiftBar.clock(t.behind) + " behind live")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 116, alignment: .trailing)
        }
    }
}
