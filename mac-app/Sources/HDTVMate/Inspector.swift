import SwiftUI
import Charts

/// Signal details: reception at a glance (big enough to read while turning the antenna),
/// the numbers, what the player is decoding, and the last few minutes as charts.
struct SignalPanel: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        if tv.playing == nil {
            EmptyState(title: "No Channel", systemImage: "waveform.path.ecg",
                       message: "Signal levels and picture details appear here while you watch.", maxWidth: 220) { EmptyView() }
                .background(Color(nsColor: .windowBackgroundColor))
        } else {
            Form {
                Section {
                    reception
                }
                Section("Signal") {
                    row("Status", live.stats.locked ? "Locked" : (live.stats.t > 0 ? "Searching" : "–"))
                    row("Signal level", live.stats.rf.map { String(format: "%.1f dBm", $0) } ?? "–")
                    row("SNR", live.stats.snr.map { String(format: "%.1f dB", $0) } ?? "–")
                    if tv.playing?.isATSC3 == true {
                        row("Bit errors (pre-BCH)", live.stats.ber.map { $0 == 0 ? "None" : String(format: "%.1e", $0) } ?? "–")
                    } else {
                        row("Damaged packets", live.stats.tei.map { String($0) } ?? "–")
                        row("Continuity errors", live.stats.ccErr.map { String($0) } ?? "–")
                    }
                    row("Bitrate", live.stats.mbps.map { String(format: "%.1f Mbps", $0) } ?? "–")
                    row("Channel", tv.playing.map { "RF \($0.rf) · \(TVModel.mhz($0.rf)) MHz" } ?? "–")
                    row("Tuned for", tv.playing == nil ? "–" : TimeshiftBar.clock(Double(live.stats.t)))
                }
                Section("Video & Audio") {
                    row("Resolution", live.video.resolution ?? "–")
                    row("Frame rate", live.video.fps.map { "\($0) fps" } ?? "–")
                    row("Codec", live.video.codec ?? "–")
                    row("Decoding", live.video.decoding ?? "–")
                    row("Dynamic range", live.video.dynamicRange ?? "–")
                    row("Dropped frames", live.video.dropped ?? "–")
                    row("Audio", live.video.audio ?? "–")
                }
                Section("Last 5 Minutes") {
                    chart("SNR (dB)", \.snr, .green)
                    chart("Signal level (dBm)", \.rf, .blue)
                    chart("Bitrate (Mbps)", \.mbps, .orange)
                }
            }
            .formStyle(.grouped)
        }
    }

    /// Big SNR number and a word, so the antenna can be aimed from across the room.
    private var reception: some View {
        let q = tv.signalQuality
        return HStack(alignment: .center, spacing: 14) {
            SignalBars(quality: q, active: true)
                .font(.system(size: 26))
                .scaleEffect(1.6)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(q.word).font(.title2.weight(.semibold))
                Text(live.stats.snr.map { String(format: "SNR %.1f dB", $0) } ?? "Waiting for the signal…")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .help(tv.playing?.isATSC3 == true
              ? "ATSC 3.0: good while there are no bit errors. Turn the antenna slowly and watch the SNR."
              : "ATSC 1.0 needs about 15.5 dB SNR; 19 dB or more is comfortable. Turn the antenna slowly and watch the SNR.")
    }

    private func row(_ key: String, _ value: String) -> some View {
        LabeledContent(key) {
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }

    private func chart(_ title: String, _ kp: KeyPath<StatPoint, Double>, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart(live.history) { p in
                LineMark(x: .value("Time", p.time), y: .value(title, p[keyPath: kp]))
                    .foregroundStyle(color)
                    .interpolationMethod(.monotone)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .frame(height: 64)
            .accessibilityLabel(title)
        }
    }
}
