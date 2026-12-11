import SwiftUI
import AVFoundation

/// One recording file on disk.
struct Recording: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let date: Date
    let place: String
    var id: URL { url }

    var isConverting: Bool { url.lastPathComponent.hasSuffix(".converting.mp4") }
    var isTS: Bool { url.pathExtension.lowercased() == "ts" }

    /// "13.1 WNET-HD 2026-12-11 08.15.00" -> ("13.1 WNET-HD", "Dec 11, 8:15 AM")
    var title: String {
        var base = url.deletingPathExtension().lastPathComponent
        if base.hasSuffix(".converting") { base = String(base.dropLast(11)) }
        if let r = base.range(of: #" \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}"#, options: .regularExpression) {
            let rest = base[r.upperBound...].trimmingCharacters(in: .whitespaces)
            return String(base[..<r.lowerBound]) + (rest.isEmpty ? "" : " \(rest)")
        }
        return base
    }
}

/// Finds recordings in every place the app saves them.
final class RecordingsStore: ObservableObject {
    @Published private(set) var items: [Recording] = []
    @Published private(set) var durations: [URL: Double] = [:]
    @Published private(set) var thumbnails: [URL: NSImage] = [:]

    func reload(_ tv: TVModel) {
        var folders: [(URL, String)] = [(TVModel.moviesFolder, "Movies")]
        if !tv.recordFolder.isEmpty { folders.append((URL(fileURLWithPath: tv.recordFolder, isDirectory: true), "Folder")) }
        // the tuner's card (and any card or drive that has an "HDTV Mate" folder, e.g. the
        // card in another reader, or while the tuner is unplugged)
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        for v in vols where v.path.hasPrefix("/Volumes/") {
            let name = tv.tunerCardURL?.path == v.path ? "SD card" : v.lastPathComponent
            folders.append((v.appendingPathComponent("HDTV Mate", isDirectory: true), name))
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [Recording] = []
            var seen = Set<String>()
            for (dir, place) in folders {
                let std = dir.standardizedFileURL.path
                if seen.contains(std) { continue }
                seen.insert(std)
                let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                                                                          options: [.skipsHiddenFiles])) ?? []
                for f in files where ["ts", "mp4"].contains(f.pathExtension.lowercased()) {
                    let v = try? f.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                    found.append(Recording(url: f, size: Int64(v?.fileSize ?? 0), date: v?.creationDate ?? Date.distantPast, place: place))
                }
            }
            found.sort { $0.date > $1.date }
            DispatchQueue.main.async {
                self.items = found
                for r in found where !r.isTS && !r.isConverting { self.loadDetails(r.url) }
            }
        }
    }

    /// Duration and a frame from 10 s in (MP4 only; macOS can't read MPEG-TS).
    private func loadDetails(_ url: URL) {
        guard durations[url] == nil else { return }
        let asset = AVURLAsset(url: url)
        DispatchQueue.global(qos: .utility).async {
            let secs = CMTimeGetSeconds(asset.duration)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 320, height: 180)
            let at = CMTime(seconds: min(10, max(0, secs / 2)), preferredTimescale: 600)
            let img = try? gen.copyCGImage(at: at, actualTime: nil)
            DispatchQueue.main.async {
                if secs.isFinite && secs > 0 { self.durations[url] = secs }
                if let img = img { self.thumbnails[url] = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height)) }
            }
        }
    }

    func trash(_ r: Recording) {
        NSWorkspace.shared.recycle([r.url]) { _, _ in }
        items.removeAll { $0.id == r.id }
    }
}

struct RecordingsView: View {
    @EnvironmentObject var tv: TVModel
    @StateObject private var store = RecordingsStore()
    @State private var selection: Recording.ID?
    @State private var confirmTrash: Recording?

    var body: some View {
        VStack(spacing: 0) {
            if store.items.isEmpty {
                EmptyState(title: "No Recordings", systemImage: "film.stack",
                           message: "Press Record (⌘R) while watching. " + placeText,
                           maxWidth: 380) {
                    Button("Recording Settings…") { TVModel.openSettings() }
                }
            } else {
                List(selection: $selection) {
                    ForEach(store.items) { r in
                        row(r)
                            .tag(r.id)
                            .contextMenu { menu(r) }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
            }
        }
        .frame(minWidth: 560, minHeight: 360)
        .toolbar {
            ToolbarItemGroup {
                Button { if let r = selected { open(r) } } label: { Label("Play", systemImage: "play.fill") }
                    .disabled(selected == nil || selected?.isConverting == true)
                    .help("Play the selected recording")
                Button { if let r = selected { NSWorkspace.shared.activateFileViewerSelecting([r.url]) } } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .disabled(selected == nil)
                .help("Show in Finder")
                Button { confirmTrash = selected } label: { Label("Move to Trash", systemImage: "trash") }
                    .disabled(selected == nil || selected?.isConverting == true)
                    .help("Move the selected recording to the Trash")
                Button { store.reload(tv) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Look for recordings again")
            }
        }
        .navigationTitle("Recordings")
        .onAppear { store.reload(tv) }
        .onChange(of: tv.recordingsChanged) { _ in store.reload(tv) }
        .onChange(of: tv.tunerCardURL) { _ in store.reload(tv) }
        .onDeleteCommand { confirmTrash = selected }
        .alert("Move “\(confirmTrash?.title ?? "")” to the Trash?", isPresented: Binding(get: { confirmTrash != nil }, set: { if !$0 { confirmTrash = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let r = confirmTrash { store.trash(r); if selection == r.id { selection = nil } }
                confirmTrash = nil
            }
            Button("Cancel", role: .cancel) { confirmTrash = nil }
        } message: {
            Text("You can get it back from the Trash until you empty it.")
        }
    }

    private var placeText: String {
        let (dir, _) = tv.recordingFolder()
        if let card = tv.tunerCardURL, dir.path.hasPrefix(card.path) { return "Recordings are saved to the SD card in the HDTV Mate." }
        if dir.path.hasPrefix(TVModel.moviesFolder.path) { return "Recordings are saved to Movies › HDTV Mate." }
        return "Recordings are saved to the “\(dir.lastPathComponent)” folder."
    }

    private var selected: Recording? { store.items.first { $0.id == selection } }

    private func row(_ r: Recording) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.85))
                if let img = store.thumbnails[r.url] {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: r.isConverting ? "hourglass" : "tv").foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).font(.headline).lineLimit(1)
                Text(r.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if let d = store.durations[r.url] { Text(TimeshiftBar.clock(d)).monospacedDigit() }
                    Text(ByteCountFormatter.string(fromByteCount: r.size, countStyle: .file))
                    Text(r.isConverting ? "Converting…" : (r.isTS ? "TS" : "MP4"))
                    Label(r.place, systemImage: r.place == "SD card" ? "sdcard" : "folder").labelStyle(.titleAndIcon)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !r.isConverting { open(r) } }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Play") { open(r) }
    }

    @ViewBuilder
    private func menu(_ r: Recording) -> some View {
        Button("Play") { open(r) }.disabled(r.isConverting)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
        Divider()
        Button("Move to Trash…") { confirmTrash = r }.disabled(r.isConverting)
    }

    /// Opens in the Mac's player for the file type (QuickTime for MP4). Nothing on a stock
    /// Mac opens .ts, so say which free players do.
    private func open(_ r: Recording) {
        if NSWorkspace.shared.urlForApplication(toOpen: r.url) != nil {
            NSWorkspace.shared.open(r.url)
        } else {
            let alert = NSAlert()
            alert.messageText = "No App Can Open .ts Files"
            alert.informativeText = "This recording is in the broadcast's own format (MPEG-TS). Free players such as IINA or VLC play it. To get MP4 files that open in QuickTime, choose MP4 in Settings › Recording."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
        }
    }
}
