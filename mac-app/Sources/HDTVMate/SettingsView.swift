import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var tv: TVModel

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            RecordingSettings()
                .tabItem { Label("Recording", systemImage: "record.circle") }
            TunerSettings()
                .tabItem { Label("Tuner", systemImage: "antenna.radiowaves.left.and.right") }
        }
        // Flexible size: the window can be resized and each tab scrolls when it's taller than the window.
        .frame(minWidth: 520, idealWidth: 600, maxWidth: 900, minHeight: 380, idealHeight: 500, maxHeight: .infinity)
    }
}

/// A colored rounded-square icon, like System Settings rows.
struct SettingsIcon: View {
    let name: String
    let color: Color
    init(_ name: String, _ color: Color) { self.name = name; self.color = color }

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.gradient))
    }
}

private func row(_ title: String, _ icon: String, _ color: Color) -> some View {
    Label { Text(title) } icon: { SettingsIcon(icon, color) }
}

private struct GeneralSettings: View {
    @EnvironmentObject var tv: TVModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $tv.resumeOnLaunch) { row("Resume the last channel when the app opens", "play.fill", .blue) }
                Toggle(isOn: $tv.showDRM) { row("Show encrypted (DRM) channels in the list", "lock.fill", .gray) }
            } header: {
                Text("Playback")
            } footer: {
                Text("Encrypted channels can't be played; hiding them keeps the list tidy.")
            }
            Section {
                Picker(selection: $tv.timeshiftMinutes) {
                    Text("Off").tag(0)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                } label: { row("Keep up to", "gobackward", .orange) }
            } header: {
                Text("Pause & Rewind")
            } footer: {
                Text(tv.timeshiftMinutes == 0
                     ? "Live TV can't be paused."
                     : "The channel you're watching is kept on disk so you can pause, rewind and catch up: up to about \(String(format: "%.1f", Double(tv.timeshiftMinutes) * Double(TVModel.timeshiftBytesPerMinute) / 1e9)) GB, and as much again while paused. It's shortened if the disk is nearly full, and cleared when you change channels.")
            }
            Section {
                LabeledContent {
                    Button("Show All…") { openWindow(id: "shortcuts") }
                } label: {
                    row("Keyboard shortcuts", "keyboard", .purple)
                }
            } footer: {
                Text("Type a channel number (like 13.1) to tune it. Space pauses, ← and → skip, double-click the picture for full screen.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct RecordingSettings: View {
    @EnvironmentObject var tv: TVModel
    @State private var free: Int64?

    var body: some View {
        let (dir, fellBack) = tv.recordingFolder()
        Form {
            Section {
                Picker(selection: $tv.recordPlace) {
                    Text("Movies folder").tag(RecordPlace.movies)
                    Text("SD card in the HDTV Mate").tag(RecordPlace.tunerCard)
                    Text("Another folder").tag(RecordPlace.folder)
                } label: { row("Save recordings to", "externaldrive.fill", .blue) }
                if tv.recordPlace == .folder {
                    LabeledContent("Folder") {
                        HStack {
                            Text(tv.recordFolder.isEmpty ? "None chosen" : (tv.recordFolder as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(tv.recordFolder.isEmpty ? Color.secondary : Color.primary)
                            Button("Choose…") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = true
                                panel.canChooseFiles = false
                                panel.canCreateDirectories = true
                                panel.message = "Choose where to save recordings"
                                if panel.runModal() == .OK, let url = panel.url { tv.recordFolder = url.path }
                            }
                        }
                    }
                }
                LabeledContent("Saving to") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text((dir.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        if let free = free {
                            Text(ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " free")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
            } header: {
                Text("Location")
            } footer: {
                if fellBack {
                    Text(tv.recordPlace == .tunerCard
                         ? "No SD card found in the HDTV Mate, so recordings go to the Movies folder. Insert a card (exFAT is best: FAT32 cards can't hold files over 4 GB)."
                         : "Choose a folder; until then recordings go to the Movies folder.")
                        .foregroundStyle(.orange)
                } else if tv.recordPlace == .tunerCard {
                    Text("If the card is removed or fills up during a recording, it continues in the Movies folder.")
                }
            }
            Section {
                Picker(selection: $tv.recordFormat) {
                    Text("MP4").tag("mp4")
                    Text("TS (as broadcast)").tag("ts")
                } label: { row("Format", "film.fill", .pink) }
                if tv.recordFormat == "mp4" {
                    Toggle(isOn: $tv.convertMPEG2) { row("Convert MPEG-2 channels so they play in QuickTime", "wand.and.stars", .indigo) }
                }
            } header: {
                Text("Format")
            } footer: {
                Text(tv.recordFormat == "mp4"
                     ? (tv.convertMPEG2
                        ? "Recorded as .ts and turned into .mp4 when you stop. Most ATSC 1.0 stations send MPEG-2 video, which macOS can't play, so it's converted to H.264 with the Mac's hardware encoder (a few minutes per hour of TV); captions are kept for players such as IINA and VLC. Everything else is copied as is."
                        : "Recorded as .ts and turned into .mp4 when you stop, copied as is. MPEG-2 channels (most of ATSC 1.0) then play only in IINA or VLC; QuickTime gives sound only.")
                     : "Saved exactly as broadcast. Plays in IINA or VLC; QuickTime doesn't open .ts files.")
            }
        }
        .formStyle(.grouped)
        .onAppear { tv.refreshTunerCard(); updateFree() }
        .onChange(of: tv.recordPlace) { _ in updateFree() }
        .onChange(of: tv.recordFolder) { _ in updateFree() }
        .onChange(of: tv.tunerCardURL) { _ in updateFree() }
    }

    /// Free space where recordings go (measured on the folder itself if it exists, else
    /// its parent), read once rather than on every redraw.
    private func updateFree() {
        let dir = tv.recordingFolder().url
        let probe = FileManager.default.fileExists(atPath: dir.path) ? dir : dir.deletingLastPathComponent()
        free = TunerCard.freeBytes(at: probe)
    }
}

private struct TunerSettings: View {
    @EnvironmentObject var tv: TVModel
    @State private var draftPath = ""

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(tv.hasStockFirmware ? "Stock HDTV Mate firmware (imported)"
                         : (TVModel.bundledStockFirmware ? "Stock HDTV Mate firmware (built in)" : "Generic IT9303 firmware"))
                } label: { row("Firmware in use", "cpu", .teal) }
                Button("Import Firmware from APK…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    panel.message = "Choose the HDTVPlayer .apk or liba3_phy_sony.so"
                    if panel.runModal() == .OK, let url = panel.url { tv.importFirmware(from: url) }
                }
                .disabled(tv.setupBusy || !tv.driverOK)
            } header: {
                Text("Firmware")
            } footer: {
                Text("The stock firmware from GTMEDIA's Android app gives slightly better ATSC 3.0 reception. Pick the HDTVPlayer .apk (or liba3_phy_sony.so) to import it.")
            }
            Section {
                LabeledContent {
                    Text(tv.ac4BuiltIn ? "Built in" : (tv.hasAC4 ? "Installed" : "Not installed"))
                        .foregroundStyle(tv.hasAC4 ? Color.primary : Color.orange)
                } label: { row("AC-4 decoder", "speaker.wave.3.fill", .green) }
                if !tv.ac4BuiltIn {
                    Button(tv.hasAC4 ? "Rebuild AC-4 Decoder" : "Install AC-4 Decoder") { tv.installAC4() }
                        .disabled(tv.setupBusy || !tv.driverOK)
                }
            } header: {
                Text("ATSC 3.0 Sound")
            } footer: {
                Text("ATSC 3.0 stations use Dolby AC-4 audio, which macOS can't decode. Installing builds the open-source decoder on this Mac (needs Apple's command line tools and a few minutes).")
            }
            if tv.setupBusy || !tv.setupMessage.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        if tv.setupBusy { ProgressView().controlSize(.small) }
                        Text(tv.setupMessage).font(.callout)
                    }
                }
            }
            if !tv.isBundled {
                Section {
                    TextField("Driver folder", text: $draftPath)
                        .onSubmit { tv.driverPath = draftPath }
                    HStack {
                        Text(tv.driverOK ? "Found hdtvmate in this folder." : "hdtvmate wasn't found here. Build it with make -f Makefile.in.")
                            .font(.caption)
                            .foregroundStyle(tv.driverOK ? Color.secondary : Color.red)
                        Spacer()
                        Button("Apply") { tv.driverPath = draftPath }.disabled(draftPath == tv.driverPath)
                        Button("Reload Channels") { tv.loadChannels() }
                    }
                } header: {
                    Text("Developer")
                }
                .onAppear { draftPath = tv.driverPath }
            }
        }
        .formStyle(.grouped)
    }
}

struct LogView: View {
    @EnvironmentObject var tv: TVModel

    var body: some View { LogLines(store: tv.logStore, dataPath: tv.dataPath) }
}

/// Watches only the log, so new lines redraw this window and nothing else.
private struct LogLines: View {
    @ObservedObject var store: LogStore
    let dataPath: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(store.lines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Color.clear.frame(height: 1).id("end")
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: store.lines.last) { _ in proxy.scrollTo("end", anchor: .bottom) }
        }
        .frame(minWidth: 600, minHeight: 300)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.lines.joined(separator: "\n"), forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                .help("Copy the log")
                Button {
                    let url = URL(fileURLWithPath: dataPath).appendingPathComponent("app.log")
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: { Label("Show Log File", systemImage: "folder") }
                .help("Show app.log in Finder")
            }
        }
    }
}
