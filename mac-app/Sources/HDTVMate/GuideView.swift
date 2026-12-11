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
    static let rowHeight: CGFloat = 52
    static let channelWidth: CGFloat = 170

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
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(windowStart) ? "'Today'" : "EEEE, MMM d"
        return f.string(from: windowStart)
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
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rows) { ch in
                            HStack(spacing: 0) {
                                channelCell(ch)
                                programs(ch, perSecond: perSecond, width: width)
                            }
                            .frame(height: GuideView.rowHeight)
                            .background(tv.playing?.id == ch.id ? Color.accentColor.opacity(0.07) : Color.clear)
                            Divider()
                        }
                    } header: {
                        ruler(perSecond: perSecond, width: width)
                    }
                }
                .overlay(alignment: .topLeading) { nowLine(perSecond: perSecond) }
            }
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
            Rectangle().fill(Color.red.opacity(0.8))
                .frame(width: 2)
                .frame(maxHeight: .infinity)
                .offset(x: GuideView.channelWidth + CGFloat(offset) * perSecond - 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func channelCell(_ ch: Channel) -> some View {
        HStack(spacing: 8) {
            Text(ch.label)
                .font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.name).font(.callout.weight(.medium)).lineLimit(1)
                Text("ATSC \(ch.std)").font(.caption2).foregroundStyle(.secondary)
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
        return VStack(alignment: .leading, spacing: 1) {
            Text(e.title.isEmpty ? "Untitled" : e.title).font(.callout.weight(onNow ? .semibold : .regular)).lineLimit(1)
            Text(timeRange(e)).font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.35) : (onNow ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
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
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(p.event.title.isEmpty ? "Untitled" : p.event.title).font(.headline)
                Text("\(p.channel.label) \(p.channel.name) · \(f.string(from: Date(timeIntervalSince1970: p.event.start)))–\(TimeFormat.short.string(from: Date(timeIntervalSince1970: p.event.end))) · \(Int(p.event.dur / 60)) min")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if onNow {
                Text("On now").font(.caption.weight(.bold)).foregroundStyle(.red)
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
