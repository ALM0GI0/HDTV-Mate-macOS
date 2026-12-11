import SwiftUI

struct ChannelList: View {
    @EnvironmentObject var tv: TVModel
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var selection: String?
    @State private var pendingTune: DispatchWorkItem?

    private func matches(_ c: Channel) -> Bool {
        query.isEmpty || c.name.localizedCaseInsensitiveContains(query) || c.label.hasPrefix(query)
            || (c.nowAndNext(tv.now).0?.title.localizedCaseInsensitiveContains(query) ?? false)
    }

    var body: some View {
        let all = tv.visibleChannels.filter(matches)
        let favs = all.filter { tv.favorites.contains($0.id) }
        List(selection: $selection) {
            if !favs.isEmpty {
                Section("Favorites") {
                    ForEach(favs) { ch in row(ch) }
                }
            }
            ForEach(["3.0", "1.0"], id: \.self) { std in
                let list = all.filter { $0.std == std && !tv.favorites.contains($0.id) }
                if !list.isEmpty {
                    Section(std == "3.0" ? "ATSC 3.0 · NextGen TV" : "ATSC 1.0") {
                        ForEach(list) { ch in row(ch) }
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search channels and shows")
        .onChange(of: selection) { id in tuneSoon(id) }
        .onChange(of: tv.playing?.id) { id in
            pendingTune?.cancel()
            if selection != id { selection = id }
        }
        .onAppear { selection = tv.playing?.id }
        .overlay {
            if tv.channels.isEmpty && !tv.scanning {
                EmptyState(title: "No Channels Yet", systemImage: "antenna.radiowaves.left.and.right",
                           message: tv.driverOK ? (tv.tunerConnected ? "Scan to find the stations your antenna receives."
                                                                     : "Plug in the HDTV Mate, then scan for channels.")
                                                : "Can't find the hdtvmate driver. Set the driver folder in Settings.") {
                    Button("Scan for Channels") { tv.scan(14, 36) }.disabled(!tv.driverOK || !tv.tunerConnected)
                }
            } else if all.isEmpty && !query.isEmpty {
                EmptyState(title: "No Results", systemImage: "magnifyingglass",
                           message: "No channel or show matches “\(query)”.") { EmptyView() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter() }
    }

    /// Clicking tunes at once; arrowing through the list waits until you settle on one,
    /// instead of restarting the tuner for every row passed.
    private func tuneSoon(_ id: String?) {
        pendingTune?.cancel()
        guard let id = id, id != tv.playing?.id, let ch = tv.channels.first(where: { $0.id == id }) else { return }
        let fromKeyboard = NSApp.currentEvent?.type == .keyDown
        let work = DispatchWorkItem {
            tv.play(ch)
            // DRM and refused changes don't tune: put the selection back on what's playing
            if tv.playing?.id != ch.id { selection = tv.playing?.id }
        }
        pendingTune = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (fromKeyboard ? 0.45 : 0), execute: work)
    }

    @ViewBuilder
    private func row(_ ch: Channel) -> some View {
        let fav = tv.favorites.contains(ch.id)
        ChannelRow(ch: ch, now: tv.now, favorite: fav, playing: tv.playing?.id == ch.id)
            .tag(ch.id)
            .contextMenu {
                Button("Watch") { tv.play(ch) }.disabled(ch.isDRM)
                if let other = tv.counterpart(of: ch) {
                    Button("Watch on ATSC \(other.std)") { tv.play(other) }
                }
                Divider()
                Button(fav ? "Remove from Favorites" : "Add to Favorites") { tv.toggleFavorite(ch) }
                Button("Show in Guide") { openWindow(id: "guide") }
            }
    }
}

struct ChannelRow: View {
    let ch: Channel
    let now: Date
    let favorite: Bool
    let playing: Bool

    var body: some View {
        let event = ch.nowAndNext(now).0
        HStack(alignment: .center, spacing: 10) {
            Text(ch.label)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(ch.name).fontWeight(.medium).lineLimit(1)
                    if ch.isDRM {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            .accessibilityLabel("Encrypted")
                    }
                    if favorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange)
                            .accessibilityLabel("Favorite")
                    }
                }
                if let e = event {
                    Text(e.title.isEmpty ? "Untitled" : e.title)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    ProgressView(value: min(1, max(0, (now.timeIntervalSince1970 - e.start) / max(1, e.dur))))
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .frame(maxWidth: 140)
                        .accessibilityHidden(true)
                } else {
                    Text(ch.isDRM ? "Encrypted · RF \(ch.rf)" : "RF \(ch.rf)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if playing {
                Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Playing")
            }
        }
        .padding(.vertical, 3)
        .opacity(ch.isDRM ? 0.6 : 1)
        .help(ch.isDRM ? "Encrypted (DRM): this channel can't be played." : "ATSC \(ch.std) · RF \(ch.rf) (\(TVModel.mhz(ch.rf)) MHz)")
        .accessibilityElement(children: .combine)
    }
}

/// Tuner connection, SD card and scan progress, at the bottom of the sidebar.
struct SidebarFooter: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if tv.scanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tv.scanMessage.isEmpty ? "Scanning…" : tv.scanMessage)
                        .font(.caption).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Cancel") { tv.cancelScan() }.controlSize(.small)
                }
            } else if tv.guideRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tv.guideMessage).font(.caption).lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: tv.tunerConnected ? "checkmark.circle.fill" : "cable.connector.slash")
                    .foregroundStyle(tv.tunerConnected ? Color.green : Color.secondary)
                Text(tv.tunerConnected ? "HDTV Mate connected" : "No tuner connected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .help(tv.tunerConnected ? "The HDTV Mate is plugged in" : "Plug in the HDTV Mate USB tuner")
            if let card = tv.tunerCardURL {
                HStack(spacing: 6) {
                    Image(systemName: "sdcard").foregroundStyle(.secondary)
                    Text("SD card" + (TunerCard.freeBytes(at: card).map { " · \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(.bar)
    }
}

// MARK: - Empty state (ContentUnavailableView needs macOS 14)

struct EmptyState<Actions: View>: View {
    let title: String
    let systemImage: String
    let message: String
    var maxWidth: CGFloat = 260
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: maxWidth)
            actions()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
