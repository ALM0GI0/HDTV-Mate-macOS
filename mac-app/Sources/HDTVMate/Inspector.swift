import SwiftUI
import Charts

/// Signal details: reception at a glance (big enough to read while turning the antenna),
/// live levels with their last few minutes, and what the player is decoding.
struct SignalPanel: View {
    @EnvironmentObject var tv: TVModel
    @ObservedObject var live: LiveInfo

    var body: some View {
        Group {
            if let ch = tv.playing {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ReceptionGauge(quality: tv.signalQuality, snr: live.stats.snr, isATSC3: ch.isATSC3,
                                       locked: live.stats.locked, tuned: live.stats.t > 0)
                        sectionTitle("Live levels")
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            MetricTile(title: "Signal", value: live.stats.rf.map { String(format: "%.1f", $0) }, unit: "dBm",
                                       color: .blue, points: HistorySeries(history: live.history, kp: \.rf))
                            MetricTile(title: "SNR", value: live.stats.snr.map { String(format: "%.1f", $0) }, unit: "dB",
                                       color: .green, points: HistorySeries(history: live.history, kp: \.snr))
                            MetricTile(title: "Bitrate", value: live.stats.mbps.map { String(format: "%.1f", $0) }, unit: "Mbps",
                                       color: .orange, points: HistorySeries(history: live.history, kp: \.mbps))
                            ErrorTile(stats: live.stats, isATSC3: ch.isATSC3)
                        }
                        sectionTitle("Picture & sound")
                        FormatChips(video: live.video)
                        sectionTitle("Channel")
                        VStack(spacing: 0) {
                            row("Frequency", "RF \(ch.rf) · \(TVModel.mhz(ch.rf)) MHz")
                            Divider().opacity(0.4)
                            row("Standard", ch.isATSC3 ? "ATSC 3.0 (NextGen TV)" : "ATSC 1.0")
                            Divider().opacity(0.4)
                            row("Tuned for", TimeshiftBar.clock(Double(live.stats.t)))
                            Divider().opacity(0.4)
                            row("Dropped frames", live.video.dropped ?? "–")
                        }
                        .padding(.horizontal, 12)
                        .card()
                    }
                    .padding(14)
                }
            } else {
                EmptyState(title: "No Channel", systemImage: "waveform.path.ecg",
                           message: "Signal levels and picture details appear here while you watch.", maxWidth: 220) { EmptyView() }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.075, green: 0.078, blue: 0.09))
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.08)).frame(width: 1) }
        .environment(\.colorScheme, .dark)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s.uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
        .font(.system(size: 12))
        .padding(.vertical, 8)
    }
}

/// A ring that fills with reception quality, the SNR in the middle and a word under it.
private struct ReceptionGauge: View {
    let quality: SignalQuality
    let snr: Double?
    let isATSC3: Bool
    let locked: Bool
    let tuned: Bool

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.white.opacity(0.08), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: tuned ? max(0.04, quality.level) : 0)
                    .stroke(AngularGradient(colors: [color.opacity(0.6), color], center: .center),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.5), value: quality.level)
                VStack(spacing: -2) {
                    Text(snr.map { String(format: "%.1f", $0) } ?? "–")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("dB SNR").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text(tuned ? quality.word : "Tuning…")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(tuned ? color : .primary)
                Text(advice).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .card(cornerRadius: 18)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch quality.level {
        case ..<0.35: return .orange
        case ..<0.6: return .yellow
        default: return Color(red: 0.3, green: 0.85, blue: 0.45)
        }
    }

    private var advice: String {
        if !tuned { return "Waiting for the tuner…" }
        if !locked { return "No lock yet. Check the antenna and cable." }
        return isATSC3 ? "NextGen TV is fine while there are no bit errors. Turn the antenna slowly to improve it."
                       : "ATSC 1.0 needs about 15.5 dB; 19 dB or more is comfortable."
    }
}

/// One value of a history (nil where there was no reading, so charts don't dip to zero).
struct HistorySeries: Equatable {
    let points: [(Date, Double)]

    init(history: [StatPoint], kp: KeyPath<StatPoint, Double?>) {
        points = history.compactMap { p in p[keyPath: kp].map { (p.time, $0) } }
    }

    static func == (a: HistorySeries, b: HistorySeries) -> Bool {
        a.points.count == b.points.count && a.points.last?.0 == b.points.last?.0
    }
}

/// A live number with its unit and a sparkline of the last few minutes.
private struct MetricTile: View, Equatable {
    let title: String
    let value: String?
    let unit: String
    let color: Color
    let points: HistorySeries

    static func == (a: MetricTile, b: MetricTile) -> Bool { a.value == b.value && a.points == b.points }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "–").font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
            Chart {
                ForEach(Array(points.points.enumerated()), id: \.offset) { _, p in
                    AreaMark(x: .value("Time", p.0), y: .value(title, p.1))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", p.0), y: .value(title, p.1))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 30)
            .accessibilityHidden(true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value ?? "unknown") \(unit)")
    }
}

/// Bit errors (ATSC 3.0) or damaged/out-of-order packets (ATSC 1.0).
private struct ErrorTile: View {
    let stats: Stats
    let isATSC3: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isATSC3 ? "Bit errors" : "Errors").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            if isATSC3 {
                Text(stats.ber.map { $0 == 0 ? "None" : String(format: "%.1e", $0) } ?? "–")
                    .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle((stats.ber ?? 0) > 0 ? .orange : .primary)
                Text("before error correction").font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                let total = (stats.tei ?? 0) + (stats.ccErr ?? 0)
                Text(stats.tei == nil ? "–" : (total == 0 ? "None" : "\(total)"))
                    .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(total > 0 ? .orange : .primary)
                Text("\(stats.tei ?? 0) damaged · \(stats.ccErr ?? 0) gaps").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// "1080i · HEVC · 59.94 fps · SDR · AC-3 5.1 · Hardware decoding" as chips.
private struct FormatChips: View {
    let video: VideoInfo

    private struct Chip {
        let icon: String
        let text: String
    }

    /// One chip per detail that's known. (Built step by step: as one array literal of
    /// optionals inside `body`, Swift 6 gave up type-checking it.)
    private var chips: [Chip] {
        var out: [Chip] = []
        func add(_ icon: String, _ text: String?) {
            if let t = text, !t.isEmpty { out.append(Chip(icon: icon, text: t)) }
        }
        add("rectangle.on.rectangle", video.resolution)
        add("film", video.codec)
        add("speedometer", video.fps.map { "\($0) fps" })
        add("sun.max", video.dynamicRange)
        add("speaker.wave.2", video.audio)
        add("cpu", video.decoding)
        return out
    }

    var body: some View {
        let items: [Chip] = chips
        if items.isEmpty {
            Text("Waiting for the picture…").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(items, id: \.text) { chip in
                    Label(chip.text, systemImage: chip.icon)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.white.opacity(0.07)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.06)))
                }
            }
        }
    }
}

/// Lays children out left to right, wrapping to new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 280
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing
            row = max(row, sz.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            row = max(row, sz.height)
        }
    }
}
