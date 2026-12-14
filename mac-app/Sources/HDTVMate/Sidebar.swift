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
                Section { ForEach(favs) { ch in row(ch) } } header: { SectionHeader(title: "Favorites", icon: "star.fill") }
            }
            ForEach(["3.0", "1.0"], id: \.self) { std in
                let list = all.filter { $0.std == std && !tv.favorites.contains($0.id) }
                if !list.isEmpty {
                    Section {
                        ForEach(list) { ch in row(ch) }
                    } header: {
                        SectionHeader(title: std == "3.0" ? "NextGen TV · ATSC 3.0" : "ATSC 1.0", icon: std == "3.0" ? "sparkles" : "antenna.radiowaves.left.and.right")
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Channels and shows")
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
            } else if all.isEmpty {
                EmptyState(title: "Only Encrypted Channels", systemImage: "lock",
                           message: "Every channel found is encrypted (DRM) and can't be played.") {
                    Button("Show Them Anyway") { tv.showDRM = true }
                }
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
        ChannelRow(ch: ch, now: tv.now, favorite: fav, playing: tv.playing?.id == ch.id,
                   paused: tv.transport.paused, selected: selection == ch.id, toggleFavorite: { tv.toggleFavorite(ch) })
            .tag(ch.id)
            .contextMenu {
                Button("Watch") { tv.play(ch) }.disabled(ch.isDRM)
                if let other = tv.counterpart(of: ch) {
                    Button("Watch on ATSC \(other.std)") { tv.play(other) }
                }
                Divider()
                Button(fav ? "Remove from Favorites" : "Add to Favorites") { tv.toggleFavorite(ch) }
                Button("Show in Guide") {
                    tv.guideFocus = ch.id
                    openWindow(id: "guide")
                }
                .disabled(ch.isATSC3)
            }
    }
}

private struct SectionHeader: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
    }
}

struct ChannelRow: View {
    let ch: Channel
    let now: Date
    let favorite: Bool
    let playing: Bool
    var paused = false
    /// The highlighted row (accent or gray): accent-colored marks would vanish on it.
    var selected = false
    var toggleFavorite: () -> Void = {}
    @State private var hover = false

    var body: some View {
        let event = ch.nowAndNext(now).0
        HStack(alignment: .center, spacing: 11) {
            ChannelTile(ch: ch, size: CGSize(width: 46, height: 34))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(ch.label)
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(ch.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if ch.isDRM {
                        Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                            .accessibilityLabel("Encrypted")
                    }
                }
                if let e = event {
                    Text(e.title.isEmpty ? "Untitled" : e.title)
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    ProgressCapsule(value: (now.timeIntervalSince1970 - e.start) / max(1, e.dur), height: 2.5,
                                    tint: selected ? .white : (playing ? Color.accentColor : .primary.opacity(0.45)),
                                    track: selected ? .white.opacity(0.3) : .primary.opacity(0.1))
                        .frame(maxWidth: 150)
                } else {
                    Text(ch.isDRM ? "Encrypted · can't be played" : (ch.isATSC3 ? "NextGen TV · RF \(ch.rf)" : "RF \(ch.rf)"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    Color.clear.frame(height: 2.5)       // same height as rows with a guide
                }
            }
            Spacer(minLength: 0)
            if playing {
                PlayingIndicator(paused: paused, color: selected ? .white : .accentColor)
            } else if favorite || hover {
                Button(action: toggleFavorite) {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(favorite ? Color.yellow : .secondary)
                }
                .buttonStyle(.plain)
                .help(favorite ? "Remove from favorites" : "Add to favorites")
                .accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
            }
        }
        .padding(.vertical, 4)
        .opacity(ch.isDRM ? 0.55 : 1)
        .onHover { hover = $0 }
        .help(ch.isDRM ? "Encrypted (DRM): this channel can't be played." : "ATSC \(ch.std) · RF \(ch.rf) (\(TVModel.mhz(ch.rf)) MHz)")
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: favorite ? "Remove from favorites" : "Add to favorites", toggleFavorite)
    }
}

/// Tuner connection, SD card and scan progress, at the bottom of the sidebar.
struct SidebarFooter: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                chip(icon: tv.tunerConnected ? "dot.radiowaves.left.and.right" : "cable.connector.slash",
                     text: tv.tunerConnected ? "Tuner ready" : "No tuner",
                     color: tv.tunerConnected ? Color(red: 0.3, green: 0.85, blue: 0.45) : .secondary)
                    .help(tv.tunerConnected ? "The HDTV Mate is plugged in" : "Plug in the HDTV Mate USB tuner")
                if tv.tunerCardURL != nil, let free = tv.cardFreeBytes {
                    chip(icon: "sdcard", text: ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " free", color: .secondary)
                        .help("Free space on the SD card in the HDTV Mate")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func chip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(.primary.opacity(0.06)))
        .accessibilityElement(children: .combine)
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
