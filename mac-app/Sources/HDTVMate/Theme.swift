import SwiftUI
import AppKit

// The app's visual language: a dark "cinema" TV window, glass controls floating over the
// picture, and a colored tile per station so channels are recognizable at a glance.

enum Theme {
    /// Rich gradients for station tiles; a station always gets the same one.
    static let tilePalettes: [[Color]] = [
        [Color(red: 0.36, green: 0.30, blue: 0.95), Color(red: 0.62, green: 0.28, blue: 0.93)],   // indigo → violet
        [Color(red: 0.05, green: 0.52, blue: 0.96), Color(red: 0.13, green: 0.78, blue: 0.94)],   // blue → cyan
        [Color(red: 0.96, green: 0.33, blue: 0.27), Color(red: 0.98, green: 0.58, blue: 0.22)],   // red → orange
        [Color(red: 0.09, green: 0.66, blue: 0.47), Color(red: 0.42, green: 0.84, blue: 0.40)],   // green
        [Color(red: 0.92, green: 0.26, blue: 0.55), Color(red: 0.98, green: 0.45, blue: 0.48)],   // pink
        [Color(red: 0.18, green: 0.24, blue: 0.40), Color(red: 0.32, green: 0.42, blue: 0.62)],   // slate
        [Color(red: 0.97, green: 0.62, blue: 0.10), Color(red: 0.99, green: 0.80, blue: 0.27)],   // amber
        [Color(red: 0.00, green: 0.58, blue: 0.62), Color(red: 0.16, green: 0.40, blue: 0.80)],   // teal → blue
        [Color(red: 0.55, green: 0.20, blue: 0.62), Color(red: 0.86, green: 0.30, blue: 0.62)],   // plum
        [Color(red: 0.70, green: 0.22, blue: 0.20), Color(red: 0.42, green: 0.12, blue: 0.24)],   // crimson
    ]

    static func palette(for key: String) -> [Color] {
        // a stable hash (Swift's hashValue changes per launch)
        var h: UInt32 = 2166136261
        for b in key.uppercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return tilePalettes[Int(h % UInt32(tilePalettes.count))]
    }

    static let glassStroke = Color.white.opacity(0.12)
    static let cardFill = Color.white.opacity(0.055)
    static let live = Color(red: 1.0, green: 0.27, blue: 0.27)
}

// MARK: - Station tile

/// A rounded tile with the station's call sign, colored per station (the "logo").
struct ChannelTile: View {
    let ch: Channel
    var size: CGSize = CGSize(width: 46, height: 34)
    var showNumber = false

    var body: some View {
        let colors = Theme.palette(for: Self.key(ch))
        ZStack {
            RoundedRectangle(cornerRadius: size.height * 0.26, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size.height * 0.26, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
            VStack(spacing: 0) {
                Text(Self.mark(ch))
                    .font(.system(size: size.height * 0.36, weight: .heavy, design: .rounded))
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if showNumber {
                    Text(ch.label)
                        .font(.system(size: size.height * 0.2, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .opacity(0.85)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            .padding(.horizontal, size.height * 0.14)
        }
        .frame(width: size.width, height: size.height)
        .saturation(ch.isDRM ? 0.25 : 1)
        .accessibilityHidden(true)
    }

    /// Colors follow the station (so 2.1 and 2.2 differ, and 3.0/1.0 simulcasts match).
    static func key(_ ch: Channel) -> String { ch.name.isEmpty ? ch.label : ch.name }

    /// "WNET-HD" → "WNET", "Movies!" → "MOVIES", "365BLK" stays.
    static func mark(_ ch: Channel) -> String {
        var n = ch.name.uppercased()
        for suffix in ["-HD", "-DT", "-LD", "-TV", " HD", "HD"] where n.hasSuffix(suffix) && n.count > suffix.count + 2 {
            n = String(n.dropLast(suffix.count)); break
        }
        n = n.filter { $0.isLetter || $0.isNumber || $0 == "+" }
        if n.isEmpty { return ch.label }
        return String(n.prefix(6))
    }
}

// MARK: - Buttons

/// Round, quiet buttons for the floating controls: a soft disc on hover, a press dip.
struct GlassIconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        GlassIconButton(configuration: configuration, size: size, prominent: prominent)
    }

    private struct GlassIconButton: View {
        let configuration: Configuration
        let size: CGFloat
        let prominent: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: prominent ? 19 : 15, weight: .semibold))
                .frame(width: size, height: size)
                .background(
                    Circle().fill(.white.opacity(configuration.isPressed ? 0.22 : (hover && enabled ? 0.13 : (prominent ? 0.1 : 0))))
                )
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .opacity(enabled ? 1 : 0.35)
                .animation(.easeOut(duration: 0.12), value: hover)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}

/// Capsule buttons with text (LIVE, REC, actions on overlays).
struct GlassCapsuleButtonStyle: ButtonStyle {
    var tint: Color = .white.opacity(0.14)

    func makeBody(configuration: Configuration) -> some View {
        GlassCapsule(configuration: configuration, tint: tint)
    }

    private struct GlassCapsule: View {
        let configuration: Configuration
        let tint: Color
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(tint).brightness(hover && enabled ? 0.08 : 0))
                .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .opacity(enabled ? 1 : 0.5)
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

// MARK: - Surfaces

extension View {
    /// The frosted, rounded panel used for everything floating over the picture.
    func glassPanel(cornerRadius: CGFloat = 18) -> some View {
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Theme.glassStroke))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    /// A quiet rounded card for panels (signal details, settings-like lists).
    func card(cornerRadius: CGFloat = 14) -> some View {
        self
            .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.06)))
    }
}

/// A slim progress capsule (show progress, scrubbers).
struct ProgressCapsule: View {
    let value: Double
    var height: CGFloat = 4
    var tint: Color = .white
    var track: Color = .white.opacity(0.22)

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(tint).frame(width: max(height, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The red "LIVE" dot that breathes gently.
struct LiveDot: View {
    var active = true
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(active ? Theme.live : Color.white.opacity(0.45))
            .frame(width: 7, height: 7)
            .opacity(active && on && !reduceMotion ? 0.45 : 1)
            .animation(active && !reduceMotion ? .easeInOut(duration: 1.1).repeatForever(autoreverses: true) : nil, value: on)
            .onAppear { on = true }
    }
}

/// Three bars bouncing next to the channel that's playing.
struct PlayingIndicator: View {
    var paused = false
    var color: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: paused || reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3) { i in
                    let h = paused || reduceMotion ? 0.5 : 0.35 + 0.65 * abs(sin(t * (2.6 + Double(i) * 0.9) + Double(i)))
                    Capsule().frame(width: 2.5, height: 4 + 9 * h)
                }
            }
            .frame(width: 14, height: 13, alignment: .bottom)
        }
        .foregroundStyle(color)
        .accessibilityLabel("Playing")
    }
}

// MARK: - Window access

/// Runs `configure` with the hosting NSWindow once it exists (title visibility, appearance…).
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { configure(w) } }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { configure(w) } }
    }
}
