import SwiftUI

/// Program guide as a grid: channels down the side, three hours across, programs as
/// blocks sized by their length. Earlier/Later page through the day; click a program
/// for its details, double-click (or Watch) to tune.
struct GuideView: View {
    @EnvironmentObject var tv: TVModel
    @State private var windowStart = GuideView.slot(Date())
    @State private var picked: Picked?

    struct Picked: Equatable {
        let channel: Channel
        let event: EPGEvent
    }

    static let span: TimeInterval = 3 * 3600
    static let rowHeight: CGFloat = 58
    static let channelWidth: CGFloat = 196

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMd")
        return f
    }()
    /// "Sun 10:30 PM" or "Sun 22:30", following the Mac's clock setting.
    private static let dayTimeFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEjmm")
        return f
    }()

    /// The half hour at or before `d`.
    static func slot(_ d: Date) -> Date {
        let t = d.timeIntervalSince1970
        return Date(timeIntervalSince1970: (t / 1800).rounded(.down) * 1800)
    }

    private var rows: [Channel] {
        let list = tv.sidebarChannels.filter { !$0.isDRM }
        let withData = list.filter { !($0.epg ?? []).isEmpty }
        let without = list.filter { ($0.epg ?? []).isEmpty }
        return withData + without
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if rows.allSatisfy({ ($0.epg ?? []).isEmpty }) {
                EmptyState(title: "No Guide Data Yet", systemImage: "calendar",
                           message: "Guide information comes from ATSC 1.0 stations. It updates while you watch, and every couple of hours while the tuner is idle.",
                           maxWidth: 360) {
                    Button("Update Now") { tv.refreshGuide() }.disabled(!tv.canRefreshGuide)
                }
            } else {
                grid
            }
            if let p = picked {
                Divider()
                details(p)
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .onChange(of: tv.channels) { _ in
            // keep the selected program's details current after a guide update
            if let p = picked, tv.channels.first(where: { $0.id == p.channel.id }) == nil { picked = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(dayTitle).font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    if tv.guideRefreshing { ProgressView().controlSize(.mini) }
                    Text(guideStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            ControlGroup {
                Button { windowStart -= GuideView.span / 2 } label: { Label("Earlier", systemImage: "chevron.left") }
                    .help("Earlier")
                Button("Now") { windowStart = GuideView.slot(Date()) }
                Button { windowStart += GuideView.span / 2 } label: { Label("Later", systemImage: "chevron.right") }
                    .help("Later")
            }
            .fixedSize()
            Button { tv.refreshGuide() } label: { Label("Update Guide", systemImage: "arrow.clockwise") }
                .disabled(!tv.canRefreshGuide)
                .help(tv.playing != nil
                      ? "Stop playback to update every station. The channel you're watching updates on its own."
                      : "Visit each ATSC 1.0 station for a few seconds to update its guide")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var dayTitle: String {
        Calendar.current.isDateInToday(windowStart) ? "Today" : GuideView.dayFormat.string(from: windowStart)
    }

    private var guideStatus: String {
        if tv.guideRefreshing { return tv.guideMessage }
        guard let last = tv.lastGuideRefresh else {
            return "Updates while you watch, and every 2 hours when the tuner is idle"
        }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return "Last full update " + f.localizedString(for: last, relativeTo: Date()) + " · the channel you're watching updates live"
    }

    private var grid: some View {
        GeometryReader { g in
            let width = max(200, g.size.width - GuideView.channelWidth)
            let perSecond = width / GuideView.span
            VStack(spacing: 0) {
                // the time ruler stays put above the scrolling rows
                ruler(perSecond: perSecond, width: width)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { ch in
                                HStack(spacing: 0) {
                                    channelCell(ch)
                                    programs(ch, perSecond: perSecond, width: width)
                                }
                                .frame(height: GuideView.rowHeight)
                                .background(rowBackground(ch))
                                .id(ch.id)
                                Divider().opacity(0.5)
                            }
                        }
                        .overlay(alignment: .topLeading) { nowLine(perSecond: perSecond) }
                    }
                    .onAppear { scrollToFocus(proxy) }
                    .onChange(of: tv.guideFocus) { _ in scrollToFocus(proxy) }
                }
            }
        }
    }

    private func rowBackground(_ ch: Channel) -> Color {
        if focused == ch.id { return Color.accentColor.opacity(0.14) }
        return tv.playing?.id == ch.id ? Color.accentColor.opacity(0.07) : Color.clear
    }

    @State private var focused: String?

    /// "Show in Guide" from the channel list: scroll to that channel and highlight it briefly.
    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let id = tv.guideFocus else { return }
        tv.guideFocus = nil
        windowStart = GuideView.slot(Date())
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
            focused = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { withAnimation { if focused == id { focused = nil } } }
        }
    }

    private func ruler(perSecond: CGFloat, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: GuideView.channelWidth)
            ZStack(alignment: .leading) {
                ForEach(0..<6, id: \.self) { i in
                    let t = windowStart.addingTimeInterval(Double(i) * 1800)
                    Text(TimeFormat.short.string(from: t))
                        .font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .offset(x: CGFloat(Double(i) * 1800) * perSecond + 6)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private func nowLine(perSecond: CGFloat) -> some View {
        let offset = tv.now.timeIntervalSince(windowStart)
        if offset >= 0 && offset <= GuideView.span {
            VStack(spacing: 0) {
                Circle().fill(Theme.live).frame(width: 9, height: 9)
                Rectangle().fill(Theme.live.opacity(0.85)).frame(width: 2)
            }
                .frame(maxHeight: .infinity)
                .offset(x: GuideView.channelWidth + CGFloat(offset) * perSecond - 4.5, y: -4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func channelCell(_ ch: Channel) -> some View {
        HStack(spacing: 10) {
            ChannelTile(ch: ch, size: CGSize(width: 50, height: 36))
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.label)
                    .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(ch.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: GuideView.channelWidth, height: GuideView.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { tv.play(ch) }
        .help("Double-click to watch")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tv.play(ch) }
    }

    private func programs(_ ch: Channel, perSecond: CGFloat, width: CGFloat) -> some View {
        let lo = windowStart.timeIntervalSince1970
        let hi = lo + GuideView.span
        let events = (ch.epg ?? []).filter { $0.end > lo && $0.start < hi }.sorted { $0.start < $1.start }
        return ZStack(alignment: .leading) {
            if events.isEmpty {
                Text(ch.isATSC3 ? "No guide for ATSC 3.0 channels yet" : "No guide information")
                    .font(.caption).foregroundStyle(.tertiary)
                    .padding(.leading, 8)
            }
            ForEach(events, id: \.self) { e in
                let s = max(e.start, lo), en = min(e.end, hi)
                programBlock(ch, e)
                    .frame(width: max(4, CGFloat(en - s) * perSecond - 2), height: GuideView.rowHeight - 8)
                    .offset(x: CGFloat(s - lo) * perSecond + 1)
            }
        }
        .frame(width: width, height: GuideView.rowHeight, alignment: .leading)
        .clipped()
    }

    private func programBlock(_ ch: Channel, _ e: EPGEvent) -> some View {
        let t = tv.now.timeIntervalSince1970
        let onNow = e.start <= t && t < e.end
        let selected = picked == Picked(channel: ch, event: e)
        return ProgramBlock(title: e.title.isEmpty ? "Untitled" : e.title, time: timeRange(e), onNow: onNow, selected: selected,
                            progress: onNow ? (t - e.start) / max(1, e.dur) : nil)
        .onTapGesture(count: 2) { tv.play(ch) }
        .simultaneousGesture(TapGesture().onEnded { picked = Picked(channel: ch, event: e) })
        .help("\(e.title) · \(timeRange(e))")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(ch.label) \(ch.name): \(e.title), \(timeRange(e))\(onNow ? ", on now" : "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { picked = Picked(channel: ch, event: e) }
    }

    private func details(_ p: Picked) -> some View {
        let t = tv.now.timeIntervalSince1970
        let onNow = p.event.start <= t && t < p.event.end
        let f = GuideView.dayTimeFormat
        return HStack(alignment: .center, spacing: 14) {
            ChannelTile(ch: p.channel, size: CGSize(width: 56, height: 40))
            VStack(alignment: .leading, spacing: 3) {
                Text(p.event.title.isEmpty ? "Untitled" : p.event.title).font(.headline)
                Text("\(p.channel.label) \(p.channel.name) · \(f.string(from: Date(timeIntervalSince1970: p.event.start)))–\(TimeFormat.short.string(from: Date(timeIntervalSince1970: p.event.end))) · \(Int(p.event.dur / 60)) min")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if onNow {
                HStack(spacing: 4) { LiveDot(); Text("ON NOW") }
                    .font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.live)
            }
            Button(onNow ? "Watch" : "Watch \(p.channel.label)") { tv.play(p.channel) }
                .keyboardShortcut(.defaultAction)
            Button { picked = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close details")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// One program in the grid: accent-filled while it's on, with a progress line; a soft
/// card otherwise; highlights on hover.
private struct ProgramBlock: View {
    let title: String
    let time: String
    let onNow: Bool
    let selected: Bool
    let progress: Double?
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12.5, weight: onNow ? .semibold : .medium)).lineLimit(1)
            Text(time).font(.system(size: 10.5)).monospacedDigit().opacity(0.7).lineLimit(1)
            if let p = progress {
                ProgressCapsule(value: p, height: 2.5, tint: .white, track: .white.opacity(0.3)).padding(.top, 1)
            }
        }
        .foregroundStyle(onNow ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(onNow ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.secondary.opacity(hover ? 0.18 : 0.1)))
                .brightness(onNow && hover ? 0.06 : 0)
        )
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : (onNow ? .white.opacity(0.15) : .clear), lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}
