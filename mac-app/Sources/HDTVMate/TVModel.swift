import Foundation
import SwiftUI

struct EPGEvent: Codable, Hashable {
    let start: Double
    let dur: Double
    let title: String
    var end: Double { start + dur }
}

struct Channel: Codable, Identifiable, Hashable {
    var std: String
    var rf: Int
    var vchan: String
    var name: String
    var program: Int?
    var drm: Bool?
    var audio_only: Bool?
    var epg: [EPGEvent]?

    var id: String { "\(std):\(rf):\(vchan)" }
    var label: String { vchan.hasPrefix("RF") ? "RF \(rf)" : vchan }
    var isATSC3: Bool { std == "3.0" }
    var isDRM: Bool { drm ?? false }

    /// The show on now and the next one. One pass, no sorting: this runs for every row of
    /// the channel list on every redraw.
    func nowAndNext(_ date: Date = Date()) -> (EPGEvent?, EPGEvent?) {
        let t = date.timeIntervalSince1970
        var now: EPGEvent?, next: EPGEvent?
        for e in epg ?? [] {
            if e.start <= t && t < e.end { now = e }
            else if e.start > t, next.map({ e.start < $0.start }) ?? true { next = e }
        }
        return (now, next)
    }
}

struct Stats {
    var t = 0
    var flags = "-----"
    var rf: Double?
    var snr: Double?
    var ber: Double?
    var mbps: Double?
    var tei: Int?
    var ccErr: Int?
    var locked: Bool { flags.hasSuffix("L") }
}

/// One second of signal readings; nil where the driver didn't report a value.
struct StatPoint: Identifiable {
    let id = UUID()
    let time: Date
    let rf: Double?
    let snr: Double?
    let mbps: Double?
}

/// What mpv is actually playing, formatted for the side panel.
struct VideoInfo: Equatable {
    var resolution: String?
    var fps: String?
    var codec: String?
    var decoding: String?
    var dynamicRange: String?
    var dropped: String?
    var audio: String?

    init() {}

    init(_ v: [String: String]) {
        if let w = v["video-params/w"].flatMap({ Int($0) }), let h = v["video-params/h"].flatMap({ Int($0) }), w > 0, h > 0 {
            // The broadcast's own scan type (what's shown is progressive by then). ATSC 1.0
            // sends 1080-line MPEG-2 as 1080i; other sizes count once mpv has deinterlaced.
            let interlaced = v["interlaced"] == "yes" || (v["video-format"] == "mpeg2video" && h == 1080)
            let scan: String = interlaced ? "i" : "p"
            resolution = "\(w)×\(h) (\(h)\(scan))"
        }
        let shown: Double? = v["estimated-vf-fps"].flatMap { Double($0) }
        let stream: Double? = v["container-fps"].flatMap { Double($0) }
        if let a = shown, a > 0 {
            if let b = stream, b > 0, abs(a - b) > 0.5 {
                fps = String(format: "%.2f (stream %.2f)", a, b)
            } else {
                fps = String(format: "%.2f", a)
            }
        } else if let b = stream, b > 0 {
            fps = String(format: "%.2f", b)
        }
        if let c = v["video-format"], !c.isEmpty {
            let names: [String: String] = ["hevc": "HEVC (H.265)", "h264": "H.264", "mpeg2video": "MPEG-2", "vvc": "VVC (H.266)"]
            codec = names[c] ?? c.uppercased()
        }
        if let hw = v["hwdec-current"] {
            if hw.isEmpty || hw == "no" { decoding = "Software" }
            else if hw.hasPrefix("videotoolbox") { decoding = "Hardware (VideoToolbox)" }
            else { decoding = "Hardware (\(hw))" }
        }
        if let g = v["video-params/gamma"], !g.isEmpty {
            dynamicRange = g == "pq" ? "HDR10 (PQ)" : g == "hlg" ? "HDR (HLG)" : "SDR"
        }
        let vo: Int? = v["frame-drop-count"].flatMap { Int($0) }
        let dec: Int? = v["decoder-frame-drop-count"].flatMap { Int($0) }
        if vo != nil || dec != nil {
            let shown: Int = vo ?? 0, decoded: Int = dec ?? 0
            dropped = String(shown + decoded)
        }
        if let a = v["audio-codec-name"], !a.isEmpty {
            var parts: [String] = [a.hasPrefix("pcm") ? "PCM" : a.uppercased().replacingOccurrences(of: "_", with: "-")]
            if let ch = v["audio-params/channel-count"].flatMap({ Int($0) }) {
                parts.append(ch == 6 ? "5.1" : ch == 2 ? "stereo" : ch == 1 ? "mono" : "\(ch) ch")
            }
            if let sr = v["audio-params/samplerate"].flatMap({ Double($0) }) {
                parts.append(String(format: "%g kHz", sr / 1000))
            }
            audio = parts.joined(separator: " · ")
        }
    }
}

/// One audio track of the channel being watched. ATSC 3.0: the station's tracks as
/// announced by atsc3play.py (id = ROUTE TSI; switching restarts the stream with that
/// track). ATSC 1.0: mpv's tracks (id = mpv track id; switching is instant).
struct AudioTrack: Identifiable, Hashable {
    let id: Int
    let lang: String
    let role: String
    let detail: String

    var title: String {
        let code = lang.trimmingCharacters(in: .whitespaces)
        var name = code.isEmpty || code == "und" ? "Audio" : (Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased())
        let r = role.lowercased()
        if r.contains("description") || r.contains("descriptive") { name += " (described video)" }
        else if r.contains("commentary") { name += " (commentary)" }
        return name
    }
}

/// A short message over the picture, optionally with one action button.
struct Notice: Identifiable, Equatable {
    enum Kind { case info, success, warning, error }
    let id = UUID()
    let text: String
    let kind: Kind
    let actionTitle: String?
    let action: (() -> Void)?

    static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
}

/// One caption from an ATSC 3.0 station's caption track, timed on the video's clock.
struct CaptionCue {
    let start: Double
    let end: Double
    let text: String
    /// Where the station put it: hanging from `y` (top) or sitting on it (bottom), as a
    /// fraction of the picture's height.
    let top: Bool
    let y: Double
}

/// Where new recordings are saved.
enum RecordPlace: String, CaseIterable {
    case movies, tunerCard, folder
}

/// Free space where the current recording is going, for the REC badge.
struct RecordSpace: Equatable {
    let place: String
    let freeBytes: Int64
    let secondsLeft: Double?

    var text: String {
        var s = "\(place) · \(ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)) free"
        if let left = secondsLeft {
            let m = Int(left / 60)
            s += m >= 120 ? " · ~\(m / 60) h left" : " · ~\(m) min left"
        }
        return s
    }
}

/// Where playback sits in the pause & rewind buffer (all in mpv playback seconds).
struct Timeshift: Equatable {
    var start: Double
    var end: Double
    var pos: Double
    var paused: Bool
    var behind: Double { max(0, end - pos) }
    var atLive: Bool { !paused && behind < 4 }
    var length: Double { max(0, end - start) }
}

/// Values that change several times a second (signal stats, playback position, decoder
/// details). They live apart from TVModel so only the views that show them redraw, not
/// the whole window, the sidebar and the menus.
final class LiveInfo: ObservableObject {
    @Published var stats = Stats()
    @Published var history: [StatPoint] = []
    @Published var video = VideoInfo()
    @Published var timeshift: Timeshift?
}

/// The pause & rewind state the menus and buttons need; changes only on transitions.
struct Transport: Equatable {
    var available = false       // a seekable buffer exists
    var paused = false
    var atLive = true
    var canSkipForward = false
}

/// The on-screen log. Separate from TVModel because it changes several times a second
/// while a channel plays; only the Log window watches it.
final class LogStore: ObservableObject {
    @Published var lines: [String] = []
}

final class TVModel: ObservableObject {
    static let shared = TVModel()
    let live = LiveInfo()
    let logStore = LogStore()
    private let power = PowerAssertions()
    private var nowPlaying: NowPlaying?

    let player = MPVPlayer()

    @Published var channels: [Channel] = []
    @Published var playing: Channel?
    var stats: Stats {
        get { live.stats }
        set { live.stats = newValue }
    }
    var history: [StatPoint] {
        get { live.history }
        set { live.history = newValue }
    }
    var log: [String] { logStore.lines }
    /// What the pipeline is doing, for the log and the test hook (not shown live: it
    /// changes every second, and publishing it would redraw the whole window).
    var status = "Pick a channel"
    @Published var videoStarted = false
    @Published var scanning = false
    @Published var scanMessage = ""
    @Published var tunerConnected = false
    var video: VideoInfo {
        get { live.video }
        set { live.video = newValue }
    }
    private var infoTimer: Timer?
    @Published var notice: Notice?
    @Published var recordingURL: URL?
    @Published var lastRecording: URL?
    /// Closed captions on or off. The app draws them for both standards (CaptionOverlay).
    @Published var captionsOn = true
    /// Captions on both standards are drawn by the app, in one style: ATSC 1.0 from the
    /// text mpv decodes from the video ("sub-text/ass"), ATSC 3.0 from the station's caption
    /// track (TTML, `captionCues`). (What mpv finds inside 3.0 video doesn't survive the
    /// repackaging and decodes as junk, so 3.0 uses the caption track.)
    var captionsAvailable: Bool { true }
    /// ATSC 3.0 captions received so far (newest last), shown by `CaptionOverlay`.
    private(set) var captionCues: [CaptionCue] = []
    /// Tracks of the channel being watched, and the one playing.
    @Published var audioTracks: [AudioTrack] = []
    @Published var audioTrackID: Int?
    /// ATSC 1.0 track picked per channel (mpv track id), so the choice sticks for that
    /// channel only; other channels start in the Mac's language.
    private var pickedAID: [String: Int] = [:]
    /// ATSC 3.0 track picked per channel (TSI), so the choice sticks when you come back.
    private var pickedTSI: [String: Int] = [:]
    private var lastTrackListJSON: String?
    @Published var volume: Double {
        didSet {
            player.set("volume", String(Int(volume)))
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    @Published var muted = false {
        didSet { player.set("mute", muted ? "yes" : "no") }
    }
    @Published var now = Date()
    @Published var recordingStart: Date?
    /// The signal details panel on the right of the TV window.
    @Published var showInspector: Bool = UserDefaults.standard.bool(forKey: "showInspector") {
        didSet { UserDefaults.standard.set(showInspector, forKey: "showInspector") }
    }
    /// Full screen ("theater") is on. Signal details there are separate from the window's
    /// setting, so full screen always starts with just the picture.
    @Published var isTheater = false
    @Published var inspectorInTheater = false
    var signalDetailsShown: Bool { isTheater ? inspectorInTheater : showInspector }
    func toggleSignalDetails() {
        if isTheater { inspectorInTheater.toggle() } else { showInspector.toggle() }
    }
    @Published var showDRM: Bool {
        didSet { UserDefaults.standard.set(showDRM, forKey: "showDRM") }
    }
    @Published var resumeOnLaunch: Bool {
        didSet { UserDefaults.standard.set(resumeOnLaunch, forKey: "resumeOnLaunch") }
    }
    @Published var favorites: Set<String> {
        didSet { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }
    }
    @Published var recordPlace: RecordPlace {
        didSet { UserDefaults.standard.set(recordPlace.rawValue, forKey: "recordPlace") }
    }
    @Published var recordFolder: String {
        didSet { UserDefaults.standard.set(recordFolder, forKey: "recordFolder") }
    }
    /// Mounted SD card in the HDTV Mate's own slot, if any.
    @Published var tunerCardURL: URL?
    /// Its free space, refreshed every 30 s (not asked of the disk on every redraw).
    @Published private(set) var cardFreeBytes: Int64?
    /// A channel the Guide window should scroll to ("Show in Guide").
    @Published var guideFocus: String?
    /// Bumped by keyboard actions (pause, skip, channel digits) so the controls show up.
    @Published private(set) var pokeCount = 0
    @Published var recordSpace: RecordSpace?
    private var recordTimer: Timer?
    private var recordingPartStart: Date?
    private var recordingPart = 1
    private var recordingIsHEVC = false
    private var recordingIsMPEG2 = false
    /// MPEG-2 (most ATSC 1.0 stations): macOS can't decode it, so re-encode the video to H.264.
    @Published var convertMPEG2: Bool {
        didSet { UserDefaults.standard.set(convertMPEG2, forKey: "convertMPEG2") }
    }
    @Published var recordFormat: String {
        didSet { UserDefaults.standard.set(recordFormat, forKey: "recordFormat") }
    }
    @Published var convertingCount = 0
    private var warnedLowSpace = false
    private var lastRecordedSize: Int64 = 0
    private var lastGrowth = Date()
    /// Bumped whenever a recording is saved, so the Recordings window rescans.
    @Published var recordingsChanged = 0
    @Published var driverPath: String {
        didSet {
            UserDefaults.standard.set(driverPath, forKey: "driverPath")
            // Typing a path in Settings: reload once the typing stops, not on every keystroke.
            driverReload?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.loadChannels() }
            driverReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }
    private var driverReload: DispatchWorkItem?

    private var logFile: FileHandle?
    private let tunerMonitor = TunerMonitor()
    private var noticeHide: DispatchWorkItem?
    private var job: Job?
    private var tap: StreamTap?
    private var queued: (() -> Void)?
    private var userStopped = false
    private var clock: Timer?
    private var didResume = false

    /// Driver folder inside the app bundle (shareable build), if present.
    static let bundledDriver: String? = {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("driver") else { return nil }
        return FileManager.default.isExecutableFile(atPath: r.appendingPathComponent("hdtvmate").path) ? r.path : nil
    }()
    var isBundled: Bool { TVModel.bundledDriver != nil }
    var effectiveDriver: String { TVModel.bundledDriver ?? driverPath }

    /// Where channels.json, app.log, imported firmware and the AC-4 decoder live.
    static let appSupport: String = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("HDTV Mate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }()
    var dataPath: String { isBundled ? TVModel.appSupport : driverPath }
    var importedFirmware: String { (TVModel.appSupport as NSString).appendingPathComponent("dvb-usb-hdtvmate.fw") }
    /// AC-4 decoder and stock firmware packed into the app by package.sh (personal builds).
    static let bundledAC4: String? = {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("bin/ffmpeg-ac4") else { return nil }
        return FileManager.default.isExecutableFile(atPath: r.path) ? r.path : nil
    }()
    static let bundledStockFirmware: Bool = {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("driver/firmware-stock") else { return false }
        return FileManager.default.fileExists(atPath: r.path)
    }()
    var ac4BuiltIn: Bool { TVModel.bundledAC4 != nil }
    var ac4Decoder: String {
        if let b = TVModel.bundledAC4 { return b }
        let local = (TVModel.appSupport as NSString).appendingPathComponent("ffmpeg-ac4/ffmpeg")
        if FileManager.default.isExecutableFile(atPath: local) { return local }
        return (NSHomeDirectory() as NSString).appendingPathComponent("hdtvmate/ffmpeg-ac4/ffmpeg")
    }
    var hasStockFirmware: Bool { FileManager.default.fileExists(atPath: importedFirmware) }
    var hasAC4: Bool { FileManager.default.isExecutableFile(atPath: ac4Decoder) }

    private var env: [String: String] {
        var path = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        if let r = Bundle.main.resourceURL, isBundled {
            path.insert(r.appendingPathComponent("python/bin").path, at: 0)
            path.insert(r.appendingPathComponent("bin").path, at: 0)
        }
        var e: [String: String] = [
            "PATH": path.joined(separator: ":"),
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            "PYTHONDONTWRITEBYTECODE": "1",
            "HDTVMATE_DATA": dataPath,
            "HDTVMATE_AC4": ac4Decoder,
        ]
        if isBundled && hasStockFirmware { e["HDTVMATE_FW"] = importedFirmware }
        return e
    }

    /// Extra windows (menus, toolbar, notices and the test hook all open them through this).
    enum Sheet: String, Identifiable {
        case guide, log, recordings
        var id: String { rawValue }
    }
    /// Set to ask the main window to open one of the extra windows; it resets it to nil.
    @Published var sheet: Sheet?

    /// Why the last channel stopped on its own (shown with Try Again), and which channel.
    @Published var failure: String?
    @Published var failedChannel: Channel?
    /// An ATSC 3.0 channel is playing without sound because there's no AC-4 decoder.
    @Published var noAudioDecoder = false
    private var scanCancelled = false

    @Published var setupBusy = false
    @Published var setupMessage = ""
    private var setupJob: Job?
    private var lastError: String?

    private static let statRe = try! NSRegularExpression(pattern: #"\[\s*(\d+)s\]\s+(\S+)\s+RF\s+(-?[\d.]+) dBm\s+SNR\s+(-?[\d.]+ dB|\?)"#)
    private static let berRe = try! NSRegularExpression(pattern: #"BER\(preBCH\)\s+([0-9.eE+-]+)"#)
    private static let mbpsRe = try! NSRegularExpression(pattern: #"TS\s+([\d.]+) Mbps"#)
    private static let teiRe = try! NSRegularExpression(pattern: #"TEI (\d+)\s+CC-err (\d+)"#)

    init() {
        driverPath = UserDefaults.standard.string(forKey: "driverPath")
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("hdtvmate/driver")
        let ud = UserDefaults.standard
        volume = ud.object(forKey: "volume") as? Double ?? 100
        showDRM = ud.bool(forKey: "showDRM")
        resumeOnLaunch = ud.object(forKey: "resumeOnLaunch") as? Bool ?? true
        favorites = Set(ud.stringArray(forKey: "favorites") ?? [])
        recordPlace = RecordPlace(rawValue: ud.string(forKey: "recordPlace") ?? "") ?? .movies
        recordFolder = ud.string(forKey: "recordFolder") ?? ""
        recordFormat = ud.string(forKey: "recordFormat") == "ts" ? "ts" : "mp4"
        convertMPEG2 = ud.object(forKey: "convertMPEG2") as? Bool ?? true
        timeshiftMinutes = ud.object(forKey: "timeshiftMinutes") as? Int ?? 30
        player.configureTimeshift(minutes: timeshiftMinutes, dir: TVModel.timeshiftDir)
        player.set("volume", String(Int(volume)))
        clock = TVModel.commonTimer(30) { [weak self] in
            self?.now = Date()
            self?.maybeRefreshGuide()
            self?.updateCardFree()
        }
        player.onPlaybackStart = { [weak self] in
            guard let self = self, self.playing != nil else { return }
            if !self.videoStarted { self.showBanner() }
            self.videoStarted = true
        }
        player.onEndFile = { [weak self] unexpected in
            // The pipeline exiting is handled in jobExited; this catches mpv giving up on a
            // stream that is still arriving (the picture would just stay black).
            guard let self = self, unexpected, self.playing != nil, self.videoStarted, self.job != nil else { return }
            self.lastError = "The picture stopped (the player couldn't read the stream)."
            self.job?.terminate()
        }
        player.onLog = { [weak self] line in
            guard let self = self, self.playing != nil else { return }
            // the caption decoder repeats this for every frame of some stations; it says nothing useful
            if line.contains("cc_dec: Data ignored") { return }
            self.appendLog(line)
        }
        loadChannels()
        tunerMonitor.onChange = { [weak self] (connected: Bool, initial: Bool) in
            self?.tunerChanged(connected, initial: initial)
        }
        tunerMonitor.start()
        watchVolumes()
        refreshTunerCard()
        infoTimer = TVModel.commonTimer(0.5) { [weak self] in self?.refreshPlayerState() }
        nowPlaying = NowPlaying(tv: self)
    }

    // MARK: pause & rewind

    static let timeshiftDir: String = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("HDTV Mate/Timeshift", isDirectory: true).path
    }()

    var timeshift: Timeshift? {
        get { live.timeshift }
        set { live.timeshift = newValue }
    }
    @Published private(set) var transport = Transport()
    @Published var timeshiftMinutes: Int {
        didSet {
            UserDefaults.standard.set(timeshiftMinutes, forKey: "timeshiftMinutes")
            player.configureTimeshift(minutes: timeshiftMinutes, dir: TVModel.timeshiftDir)
            if playing != nil { showNotice("The new pause buffer takes effect when you change channels.") }
        }
    }
    /// The pause buffer the current channel was opened with (a Settings change applies
    /// from the next channel, so checks must use this, not `timeshiftMinutes`).
    private(set) var activeTimeshiftMinutes = 0
    /// Where the last skip was aimed, so quick repeated presses add up.
    private var seekTarget: (time: Double, at: Date)?
    private var warnedBufferFull = false

    private func refreshPlayerState() {
        if videoStarted { player.pollDeinterlace() }
        let snap: [String: String] = playing == nil ? [:] : player.infoSnapshot()
        let info: VideoInfo = playing == nil ? VideoInfo() : VideoInfo(snap)
        if info != video { video = info }
        updateMPVAudioTracks(snap)
        let paused = playing != nil && snap["pause"] == "yes"
        var ts: Timeshift? = nil
        if videoStarted, let pos = snap["time-pos"].flatMap(Double.init),
           let start = snap["buffer-start"].flatMap(Double.init), let end = snap["buffer-end"].flatMap(Double.init) {
            ts = Timeshift(start: min(start, pos), end: max(end, pos), pos: pos, paused: paused)
        }
        if ts != timeshift { timeshift = ts }
        let tr = Transport(available: ts != nil && activeTimeshiftMinutes > 0, paused: paused,
                           atLive: ts?.atLive ?? !paused, canSkipForward: ts.map { !$0.atLive && $0.behind >= 2 } ?? false)
        if tr != transport { transport = tr }
        // Paused so long the buffer is nearly full: mpv would stop reading and the live
        // stream would be cut. Play on from where you are instead.
        if paused, let t = ts, activeTimeshiftMinutes > 0, t.behind > Double(activeTimeshiftMinutes * 60) - 45 {
            if !warnedBufferFull {
                warnedBufferFull = true
                player.set("pause", "no")
                showNotice("The pause buffer is full, so playback has resumed.", kind: .warning)
            }
        } else if !paused {
            warnedBufferFull = false
        }
        power.update(watching: playing != nil && !paused, working: recordingURL != nil || convertingCount > 0)
    }

    /// The chosen pause buffer, shortened if the disk is too full to hold it (it can use
    /// up to `TVModel.timeshiftBytesPerMinute` per minute, twice over while paused).
    private func timeshiftMinutesThatFit() -> Int {
        guard timeshiftMinutes > 0 else { return 0 }
        let dir = URL(fileURLWithPath: TVModel.timeshiftDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let free = TunerCard.freeBytes(at: dir) else { return timeshiftMinutes }
        let spare = free - 3_000_000_000                               // leave the Mac some room
        let fits = Int(spare / (2 * TVModel.timeshiftBytesPerMinute))
        if fits >= timeshiftMinutes { return timeshiftMinutes }
        let m = max(0, fits / 5 * 5)
        appendLog("[app] only room for \(m) min of pause buffer (free \(free / 1_000_000) MB)")
        return m
    }
    static let timeshiftBytesPerMinute: Int64 = 60 * 2_500_000

    var canTimeshift: Bool { playing != nil && videoStarted && activeTimeshiftMinutes > 0 }

    func togglePause() {
        guard playing != nil, videoStarted else { return }
        let paused = transport.paused
        if !paused && activeTimeshiftMinutes == 0 {
            showNotice(timeshiftMinutes == 0 ? "Turn on Pause & Rewind in Settings to pause live TV."
                                             : "Pause & Rewind starts working when you change channels.",
                       action: timeshiftMinutes == 0 ? ("Settings…", { TVModel.openSettings() }) : nil)
            return
        }
        player.set("pause", paused ? "no" : "yes")
        pokeCount += 1
        soonRefresh()
    }

    /// Jump `seconds` back (negative) or forward within the buffer.
    func skip(_ seconds: Double) {
        guard canTimeshift, let t = timeshift else { return }
        var from = t.pos
        if let last = seekTarget, Date().timeIntervalSince(last.at) < 1.5 { from = last.time }
        if seconds > 0 && t.end - from < 2 { return }
        pokeCount += 1
        seek(to: from + seconds)
    }

    /// Seek to a playback time, clamped to what's buffered (1 s short of live).
    func seek(to time: Double) {
        guard canTimeshift, let t = timeshift else { return }
        let target = min(t.end - 1, max(t.start, time))
        seekTarget = (target, Date())
        player.seek(to: target)
        soonRefresh()
    }

    func goLive() {
        guard canTimeshift, let t = timeshift else { return }
        seekTarget = nil
        player.seek(to: t.end - 1)
        player.set("pause", "no")
        soonRefresh()
    }

    private func soonRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.refreshPlayerState() }
    }

    // MARK: tuner plugged in / unplugged

    private func tunerChanged(_ connected: Bool, initial: Bool) {
        tunerConnected = connected
        refreshTunerCard()
        if initial { return }
        if connected {
            showNotice("HDTV Mate detected")
        } else {
            showNotice("HDTV Mate disconnected")
            if playing != nil {
                lastError = "The HDTV Mate was unplugged. Plug it back in and pick a channel."
                job?.terminate()
            }
        }
    }

    /// Show a message over the picture. Plain notices fade after 3 s; ones with an action
    /// stay 7 s, errors 9 s (or until dismissed). VoiceOver reads them out.
    func showNotice(_ text: String, kind: Notice.Kind = .info, action: (title: String, run: () -> Void)? = nil) {
        noticeHide?.cancel()
        let n = Notice(text: text, kind: kind, actionTitle: action?.title, action: action?.run)
        notice = n
        let secs: Double = kind == .error ? 9 : (action != nil ? 7 : 3.5)
        let work = DispatchWorkItem { [weak self] in if self?.notice?.id == n.id { self?.notice = nil } }
        noticeHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: work)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func dismissNotice() {
        noticeHide?.cancel()
        notice = nil
    }

    static func mhz(_ rf: Int) -> Int {
        switch rf {
        case 2...4: return 57 + (rf - 2) * 6
        case 5...6: return 79 + (rf - 5) * 6
        case 7...13: return 177 + (rf - 7) * 6
        default: return 473 + (rf - 14) * 6
        }
    }

    var driverOK: Bool {
        FileManager.default.isExecutableFile(atPath: (effectiveDriver as NSString).appendingPathComponent("hdtvmate"))
    }

    /// Reload channels.json (e.g. after a guide update) without disturbing playback.
    func reloadChannels() {
        loadChannels()
        if let p = playing, let fresh = channels.first(where: { $0.id == p.id }), fresh != p { playing = fresh }
    }

    // MARK: guide refresh

    @Published var guideRefreshing = false
    private var lastGuideAttempt: Date?
    @Published var guideMessage = ""
    private var idleSince = Date()
    private static let guideInterval: TimeInterval = 2 * 3600

    var lastGuideRefresh: Date? {
        get { UserDefaults.standard.object(forKey: "lastGuideRefresh") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastGuideRefresh") }
    }

    /// Hours of guide data left for the 1.0 channel that runs out soonest (among those that have any).
    private var guideHoursLeft: Double? {
        let t = Date().timeIntervalSince1970
        let ends: [Double] = channels.filter { !$0.isATSC3 }.compactMap { ch in
            (ch.epg ?? []).map { $0.end }.max()
        }
        return ends.min().map { ($0 - t) / 3600 }
    }

    /// Called every 30 s: refresh the whole guide when the tuner has been idle for a bit
    /// and the guide is old or about to run out.
    private func maybeRefreshGuide() {
        guard job == nil, playing == nil, !scanning, tunerConnected, driverOK,
              Date().timeIntervalSince(idleSince) > 90,
              channels.contains(where: { !$0.isATSC3 }) else { return }
        // don't retry more than every 20 min if refreshes keep getting interrupted
        if let tried = lastGuideAttempt, Date().timeIntervalSince(tried) < 20 * 60 { return }
        let age: TimeInterval = lastGuideRefresh.map { Date().timeIntervalSince($0) } ?? .infinity
        let runningOut: Bool = (guideHoursLeft ?? 0) < 4 && age > 20 * 60
        if age > TVModel.guideInterval || runningOut { refreshGuide() }
    }

    /// Visit every ATSC 1.0 frequency for a few seconds and update the guide. Picking a
    /// channel cancels it (the tuner is needed for playback).
    func refreshGuide() {
        guard job == nil, !scanning, driverOK else { return }
        lastGuideAttempt = Date()
        guideRefreshing = true
        guideMessage = "Updating guide…"
        let cmd = "cd \(shq(effectiveDriver)) && python3 tools/guide.py refresh"
        appendLog("—— guide update: $ " + cmd)
        job = Job.spawn(cmd, env: env,
                        onLine: { [weak self] l in
                            guard let self = self else { return }
                            self.appendLog(l)
                            if l.hasPrefix("PROGRESS: ") { self.guideMessage = String(l.dropFirst(10)) }
                            else if l.hasPrefix("GUIDE: ") { self.reloadChannels() }
                            else if l.hasPrefix("DONE: ") { self.guideMessage = String(l.dropFirst(6)) }
                        },
                        onExit: { [weak self] s in self?.jobExited(s) })
        if job == nil { guideRefreshing = false; guideMessage = "Couldn't start the guide update." }
    }

    func loadChannels() {
        let url = URL(fileURLWithPath: dataPath).appendingPathComponent("channels.json")
        guard let data = try? Data(contentsOf: url) else { channels = []; return }
        if let list = try? JSONDecoder().decode([Channel].self, from: data) {
            channels = list
            return
        }
        // Damaged or from a newer version: keep every entry that still reads.
        let raw = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        let decoder = JSONDecoder()
        channels = raw.compactMap { item in
            (try? JSONSerialization.data(withJSONObject: item)).flatMap { try? decoder.decode(Channel.self, from: $0) }
        }
        appendLog("[app] channels.json: read \(channels.count) of \(raw.count) channels")
    }

    // MARK: channel list helpers

    /// Channels by section: ATSC 3.0 first, then ATSC 1.0; DRM ones only if enabled.
    var visibleChannels: [Channel] {
        let vis = channels.filter { showDRM || !$0.isDRM }
        return ["3.0", "1.0"].flatMap { std in vis.filter { $0.std == std } }
    }

    /// Exactly the sidebar's order: favorites first, then ATSC 3.0, then ATSC 1.0.
    /// Channel up/down walks this list, so it always matches what you see.
    var sidebarChannels: [Channel] {
        let vis = visibleChannels
        return vis.filter { favorites.contains($0.id) } + vis.filter { !favorites.contains($0.id) }
    }

    /// The same station on the other broadcast standard (ATSC 3.0 <-> 1.0), if the scan found it.
    /// Matched by virtual channel number (e.g. 13.1), else by station name.
    var counterpart: Channel? { playing.flatMap { counterpart(of: $0) } }

    func counterpart(of ch: Channel) -> Channel? {
        let others: [Channel] = channels.filter { $0.std != ch.std && !$0.isDRM }
        if let same = others.first(where: { $0.vchan == ch.vchan }) { return same }
        let name: String = ch.name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty { return nil }
        return others.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == name }
    }

    /// Close to dropping out. ATSC 1.0: SNR under ~15.5 dB (8VSB fails near 15 dB).
    /// ATSC 3.0 has no fixed SNR threshold (it depends on the station's modulation), so it
    /// warns when error correction starts leaving errors (pre-BCH BER above zero) or when
    /// video segments were lost in the last 15 s.
    var weakSignal: Bool {
        guard let ch = playing, stats.t > 2 else { return false }
        if !stats.locked { return true }
        if ch.isATSC3 {
            if let lost = segmentsLostAt, Date().timeIntervalSince(lost) < 15 { return true }
            return berBadCount >= 2
        }
        return (stats.snr ?? 99) < 15.5
    }
    private var segmentsLostAt: Date?
    private var autoRetunes: [Date] = []
    private var berBadCount = 0

    func step(_ delta: Int) {
        let list = sidebarChannels.filter { !$0.isDRM }
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == playing?.id } ?? (delta > 0 ? -1 : 0)
        let n = ((i + delta) % list.count + list.count) % list.count
        play(list[n])
    }

    // MARK: last channel and number entry

    /// The channel watched before this one (the remote's "Last" button).
    @Published private(set) var previousChannel: Channel?

    func playLastChannel() {
        guard let prev = previousChannel, let fresh = channels.first(where: { $0.id == prev.id }) else { return }
        play(fresh)
    }

    /// Digits typed on the keyboard to pick a channel, e.g. "13.1" (shown on screen).
    @Published private(set) var channelEntry = ""
    private var entryCommit: DispatchWorkItem?

    /// Type a digit, "." or "-" (both mean the dot). Tunes 1.5 s after the last key, or on Return.
    func typeChannel(_ c: Character) {
        if c == "-" || c == "." {
            if channelEntry.isEmpty || channelEntry.contains(".") { return }
            channelEntry += "."
        } else if c.isNumber, channelEntry.count < 6 {
            channelEntry.append(c)
        } else { return }
        entryCommit?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commitChannelEntry() }
        entryCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func cancelChannelEntry() {
        entryCommit?.cancel()
        channelEntry = ""
    }

    func commitChannelEntry() {
        entryCommit?.cancel()
        let typed = channelEntry.hasSuffix(".") ? String(channelEntry.dropLast()) : channelEntry
        channelEntry = ""
        guard !typed.isEmpty else { return }
        if let ch = TVModel.match(typed, in: sidebarChannels) {
            play(ch)
        } else {
            showNotice("No channel \(typed)")
        }
    }

    /// "13.1" matches exactly; "13" means the first playable 13.x (13.1 if it exists).
    static func match(_ typed: String, in list: [Channel]) -> Channel? {
        let playable = list.filter { !$0.isDRM }
        if let exact = playable.first(where: { $0.vchan == typed }) { return exact }
        if typed.contains(".") { return nil }
        let major = playable.filter { $0.vchan == typed || $0.vchan.hasPrefix(typed + ".") }
        return major.first { $0.vchan == typed + ".1" } ?? major.first
    }

    // MARK: channel banner

    /// Shown over the picture for a few seconds after a channel change (or on "i").
    @Published private(set) var bannerVisible = false
    /// The same full screen ("theater") toggle as double-clicking the picture; set by the main window.
    var toggleFullScreen: () -> Void = {}
    private var bannerHide: DispatchWorkItem?

    func showBanner(for seconds: Double = 4) {
        guard playing != nil else { return }
        bannerHide?.cancel()
        bannerVisible = true
        let work = DispatchWorkItem { [weak self] in self?.bannerVisible = false }
        bannerHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hideBanner() {
        bannerHide?.cancel()
        bannerVisible = false
    }

    // MARK: audio tracks

    func selectAudio(_ t: AudioTrack) {
        guard let ch = playing, t.id != audioTrackID else { return }
        if ch.isATSC3 {
            // One audio track is decoded at a time, so a different one means restarting the stream.
            if recordingURL != nil, !confirmStopRecording("Changing the audio track") { return }
            stopRecording()
            pickedTSI[ch.id] = t.id
            audioTrackID = t.id
            play(ch, force: true)
        } else {
            pickedAID[ch.id] = t.id
            player.set("aid", String(t.id))
            audioTrackID = t.id
        }
    }

    /// atsc3play.py's "AUDIO: [...]" line: the service's real tracks and the one it picked.
    private func parseAnnouncedAudio(_ json: String) {
        guard let data = json.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        audioTracks = items.compactMap { d -> AudioTrack? in
            guard let tsi = d["tsi"] as? Int else { return nil }
            let codecs = d["codecs"] as? String ?? ""
            return AudioTrack(id: tsi, lang: d["lang"] as? String ?? "", role: d["role"] as? String ?? "",
                              detail: codecs.hasPrefix("ac-4") ? "AC-4" : codecs.uppercased())
        }
        audioTrackID = items.first(where: { ($0["selected"] as? Bool) == true }).flatMap { $0["tsi"] as? Int }
    }

    /// ATSC 1.0: mpv's own track list (JSON), parsed again only when it changes.
    private func updateMPVAudioTracks(_ snap: [String: String]) {
        guard let ch = playing, !ch.isATSC3 else { return }
        let raw: String? = snap["track-list"]
        if raw != lastTrackListJSON {
            lastTrackListJSON = raw
            var list: [AudioTrack] = []
            if let d = raw?.data(using: .utf8), let items = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                for t in items where t["type"] as? String == "audio" {
                    guard let id = t["id"] as? Int else { continue }
                    var detail = (t["codec"] as? String ?? "").uppercased().replacingOccurrences(of: "_", with: "-")
                    if let n = t["demux-channel-count"] as? Int {
                        detail += n == 6 ? " 5.1" : n == 2 ? " stereo" : n == 1 ? " mono" : " \(n) ch"
                    }
                    let described = (t["visual-impaired"] as? Bool) == true
                    list.append(AudioTrack(id: id, lang: t["lang"] as? String ?? "",
                                           role: described ? "description" : "", detail: detail))
                }
            }
            if list != audioTracks { audioTracks = list }
        }
        let aid: Int? = snap["aid"].flatMap { Int($0) }
        if aid != audioTrackID { audioTrackID = aid }
    }

    func toggleFavorite(_ ch: Channel) {
        if favorites.contains(ch.id) { favorites.remove(ch.id) } else { favorites.insert(ch.id) }
    }

    func resumeIfNeeded() {
        guard !didResume else { return }
        didResume = true
        guard resumeOnLaunch, driverOK, tunerConnected,
              let id = UserDefaults.standard.string(forKey: "lastChannel"),
              let ch = channels.first(where: { $0.id == id }) else { return }
        play(ch)
    }

    // MARK: playback

    func play(_ ch: Channel, force: Bool = false) {
        if scanning {
            showNotice("Channels can't be watched during a scan.", action: ("Cancel Scan", { [weak self] in self?.cancelScan() }))
            return
        }
        if ch.isDRM { explainDRM(ch); return }
        if !force, playing?.id == ch.id { return }
        if recordingURL != nil, !confirmStopRecording("Changing the channel") { return }
        failure = nil
        failedChannel = nil
        noAudioDecoder = false
        stopRecording()
        UserDefaults.standard.set(ch.id, forKey: "lastChannel")
        if let cur = playing, cur.id != ch.id { previousChannel = cur }
        if playing?.id != ch.id {
            audioTracks = []
            audioTrackID = nil
        }
        lastTrackListJSON = nil
        captionCues = []
        playing = ch
        videoStarted = false
        stats = Stats()
        history = []
        segmentsLostAt = nil
        berBadCount = 0
        cancelChannelEntry()
        hideBanner()
        tap = nil
        timeshift = nil
        status = "Tuning RF \(ch.rf) (\(TVModel.mhz(ch.rf)) MHz)…"
        player.stop()
        if let job = job {
            queued = { [weak self] in self?.start(ch) }
            job.terminate()
        } else {
            start(ch)
        }
    }

    private func start(_ ch: Channel) {
        guard playing?.id == ch.id else { return }
        userStopped = false
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { failStart(ch, "Couldn't open a pipe for the video."); return }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        let d = shq(effectiveDriver)
        lastError = nil
        let cmd: String
        if ch.isATSC3 {
            cmd = "cd \(d) && ./hdtvmate tune \(ch.rf) -w - | python3 tools/atsc3play.py --service \(shq(ch.vchan)) --rf \(ch.rf) --play --mux-out /dev/stdout"
                + (pickedTSI[ch.id].map { " --audio-tsi \($0)" } ?? "")
        } else {
            let map = ch.program.map { "-map 0:p:\($0)" } ?? "-map 0"
            // -g hands a copy of the stream to the guide reader (dropped, never blocking, if it lags)
            cmd = "cd \(d) && ./hdtvmate tune \(ch.rf) -1 -o - -g >(exec python3 tools/guide.py live --rf \(ch.rf) >/dev/null) | ffmpeg -nostdin -hide_banner -loglevel error -i - \(map) -c copy -f mpegts -"
        }
        resetLog("$ " + cmd)
        appendLog("[app] streaming to mpv through pipe fd \(fds[0])")
        // auto: deinterlace only interlaced pictures (1080i), not 720p
        player.set("deinterlace", ch.isATSC3 ? "no" : "auto")
        // ATSC 3.0: keep the broadcast's own clock as the playback time, so the caption
        // track's times line up with what's on screen (also when paused or rewound)
        player.set("rebase-start-time", ch.isATSC3 ? "no" : "yes")
        player.set("pause", "no")
        // A track number picked on another channel must not carry over (mpv keeps "aid"
        // between streams): use this channel's own pick, else the Mac's language.
        player.set("aid", ch.isATSC3 ? "auto" : (pickedAID[ch.id].map(String.init) ?? "auto"))
        timeshift = nil
        activeTimeshiftMinutes = timeshiftMinutesThatFit()
        player.configureTimeshift(minutes: activeTimeshiftMinutes, dir: TVModel.timeshiftDir)
        // ATSC 1.0 captions ride inside the pictures, so a skip must decode every picture
        // between the keyframe and where it lands: by default mpv leaves some out, and the
        // caption bytes it then gets come out of order (scrambled letters). Cheap for
        // MPEG-2, and it shows the caption that's on screen there right away. NextGen
        // captions don't come from the video, so its heavier pictures can still be skipped.
        player.set("hr-seek-framedrop", ch.isATSC3 ? "yes" : "no")
        job = Job.spawn(cmd, env: env, stdoutFD: fds[1],
                        onLine: { [weak self] l in self?.handleLine(l) },
                        onExit: { [weak self] s in self?.jobExited(s) })
        close(fds[1])
        if job == nil {
            close(fds[0])
            failStart(ch, "Couldn't start the tuner.")
            return
        }
        // The tap forwards the stream to mpv and copies it to a file while recording.
        guard let t = StreamTap(input: fds[0], firstCaptionFieldOnly: !ch.isATSC3) else {
            close(fds[0])
            userStopped = true
            job?.terminate()
            failStart(ch, "Couldn't open a pipe for the video.")
            return
        }
        tap = t
        player.load("fdclose://\(t.playerFD)")
    }

    /// Playback couldn't start: show why, with Try Again.
    private func failStart(_ ch: Channel, _ why: String) {
        appendLog("[app] " + why)
        player.stop()
        playing = nil
        videoStarted = false
        failedChannel = ch
        failure = why
        status = why
    }

    func stop() {
        if recordingURL != nil, !confirmStopRecording("Stopping playback") { return }
        stopPlayback()
    }

    /// Stop the channel without asking about a recording (the caller already did).
    private func stopPlayback() {
        failure = nil
        failedChannel = nil
        userStopped = true
        stopRecording()
        player.stop()
        job?.terminate()
        tap = nil
        playing = nil
        videoStarted = false
        timeshift = nil
        status = "Pick a channel"
    }

    /// Quitting: finish the recording file before the pipeline goes, start its MP4
    /// conversion (it runs on its own and cleans up after itself even once the app has
    /// quit), then stop the tuner and the player.
    func shutdown() {
        if let url = recordingURL {
            tap?.stopRecordingNow()
            recordingURL = nil
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size == 0 { try? FileManager.default.removeItem(at: url) }
            else if recordFormat == "mp4" { convertToMP4(url, hevc: recordingIsHEVC, reencode: recordingIsMPEG2 && convertMPEG2) }
        }
        job?.terminateNow()
        player.shutdown()
    }

    var isRecording: Bool { recordingURL != nil }
    var canRecord: Bool { playing != nil && videoStarted && tap != nil }

    private func jobExited(_ code: Int32) {
        job = nil
        idleSince = Date()
        if guideRefreshing {
            guideRefreshing = false
            if code == 0 { lastGuideRefresh = Date() }
            reloadChannels()
        }
        if let q = queued { queued = nil; q(); return }
        if scanning {
            scanning = false
            loadChannels()
            if scanCancelled {
                showNotice("Scan cancelled.")
            } else if code != 0 {
                // tvui.py keeps the channel list as it was when a scan fails:
                // 2 = tuner not found, 4 = unplugged during the scan, 1 = nothing found / other
                showNotice(scanMessage.isEmpty || scanMessage.hasPrefix("Starting") ? "The scan didn't finish. Your channels are unchanged." : scanMessage,
                           kind: code == 1 ? .warning : .error)
            } else {
                let n = channels.count
                showNotice(n == 0 ? "No channels found. Check the antenna and try again."
                                  : (scanMessage.isEmpty ? "Found \(n) channels." : scanMessage),
                           kind: n == 0 ? .warning : .success)
            }
            scanCancelled = false
            return
        }
        if let ch = playing, !userStopped {
            // atsc3play exits 3 when segments stop arriving and 4 when the station changed its
            // stream layout: tune again (a few times at most), as you would with a remote.
            if ch.isATSC3, code == 3 || code == 4, lastError == nil, tunerConnected {
                autoRetunes = autoRetunes.filter { Date().timeIntervalSince($0) < 120 }
                if autoRetunes.count < 3 {
                    autoRetunes.append(Date())
                    stopRecording()
                    showNotice(code == 4 ? "The station changed its stream. Retuning…" : "The picture stalled. Retuning…")
                    playing = nil
                    play(ch, force: true)
                    return
                }
            }
            stopRecording()
            player.stop()
            playing = nil
            videoStarted = false
            failedChannel = ch
            failure = lastError ?? "The tuner stopped unexpectedly."
            status = failure ?? ""
        }
        userStopped = false
    }

    // MARK: log (also mirrored to <driver>/app.log for debugging)

    // The on-screen log is published at most a few times a second: publishing every
    // line re-renders the whole window, which starves video drawing on slower Macs.
    private var logBuf: [String] = []
    private var logFlushPending = false
    private static let logTimeFormat: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    private func resetLog(_ first: String) {
        logBuf = [first]
        logStore.lines = logBuf
        let path = (dataPath as NSString).appendingPathComponent("app.log")
        FileManager.default.createFile(atPath: path, contents: nil)
        logFile = FileHandle(forWritingAtPath: path)
        writeLog(first)
    }

    private func appendLog(_ line: String) {
        logBuf.append(line)
        if logBuf.count > 400 { logBuf.removeFirst(logBuf.count - 400) }
        writeLog(line)
        if !logFlushPending {
            logFlushPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self else { return }
                self.logFlushPending = false
                self.logStore.lines = self.logBuf
            }
        }
    }

    private func writeLog(_ line: String) {
        let stamp: String = TVModel.logTimeFormat.string(from: Date())
        if let d = (stamp + " " + line + "\n").data(using: .utf8) {
            try? logFile?.write(contentsOf: d)       // never throws an exception on a full disk
        }
    }

    // MARK: tuner output

    private func handleLine(_ line: String) {
        appendLog(line)
        if line.hasPrefix("GUIDE: ") {
            reloadChannels()
            return
        }
        if line.hasPrefix("AUDIO: ") {
            parseAnnouncedAudio(String(line.dropFirst(7)))
            return
        }
        if line.hasPrefix("CAPTION: ") {
            if let d = line.dropFirst(9).data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let s = o["start"] as? Double, let e = o["end"] as? Double, let text = o["text"] as? String {
                let top = (o["region"] as? String) == "top"
                captionCues.append(CaptionCue(start: s, end: e, text: text, top: top,
                                              y: (o["y"] as? Double) ?? (top ? 0.1 : 0.9)))
                if captionCues.count > 4000 { captionCues.removeFirst(captionCues.count - 4000) }  // ~2 h
            }
            return
        }
        if line.hasPrefix("[atsc3] track ") && line.hasSuffix("lost") {
            segmentsLostAt = Date()
        }
        if line.contains("[usb] HDTV Mate disconnected") {
            lastError = "The HDTV Mate was unplugged. Plug it back in and pick a channel."
        } else if line.contains("not found. Is the stick plugged in") {
            lastError = "The HDTV Mate wasn't found. Plug it in and try again."
        } else if line.contains("cannot open firmware") {
            lastError = "The tuner firmware is missing."
        } else if line.hasPrefix("[atsc3] no AC-4 decoder found") {
            noAudioDecoder = true
            showNotice("This channel's sound needs the AC-4 decoder.", kind: .warning,
                       action: ("Install…", { TVModel.openSettings() }))
        } else if line.contains("is DRM-protected") || line.contains("moved to") && line.contains("pick the channel again") {
            lastError = line.replacingOccurrences(of: "[atsc3] ", with: "")
        }
        let ns = line as NSString
        let r = NSRange(location: 0, length: ns.length)
        guard let m = TVModel.statRe.firstMatch(in: line, range: r) else { return }
        var s = stats
        s.t = Int(ns.substring(with: m.range(at: 1))) ?? 0
        s.flags = ns.substring(with: m.range(at: 2))
        s.rf = Double(ns.substring(with: m.range(at: 3)))
        s.snr = Double(ns.substring(with: m.range(at: 4)).replacingOccurrences(of: " dB", with: ""))
        if let b = TVModel.berRe.firstMatch(in: line, range: r) {
            s.ber = Double(ns.substring(with: b.range(at: 1)))
            berBadCount = (s.ber ?? 0) > 0 ? berBadCount + 1 : 0
        }
        if let b = TVModel.mbpsRe.firstMatch(in: line, range: r) { s.mbps = Double(ns.substring(with: b.range(at: 1))) }
        if let b = TVModel.teiRe.firstMatch(in: line, range: r) {
            s.tei = Int(ns.substring(with: b.range(at: 1)))
            s.ccErr = Int(ns.substring(with: b.range(at: 2)))
        }
        let wasWeak = weakSignal
        stats = s
        if weakSignal != wasWeak, videoStarted {
            appendLog("[app] weak-signal warning \(weakSignal ? "on" : "off") (SNR \(s.snr.map { String($0) } ?? "?"), BER \(s.ber.map { String($0) } ?? "-"), locked \(s.locked))")
        }
        history.append(StatPoint(time: Date(), rf: s.rf, snr: s.snr, mbps: s.mbps))
        if history.count > 300 { history.removeFirst(history.count - 300) }
        if let ch = playing {
            status = "ATSC \(ch.std) · RF \(ch.rf) (\(TVModel.mhz(ch.rf)) MHz) · \(s.locked ? "locked" : "searching") · \(s.t) s"
        }
    }

    // MARK: scan

    func cancelScan() {
        guard scanning else { return }
        scanCancelled = true
        job?.terminate()
    }

    func scan(_ first: Int, _ last: Int) {
        guard !scanning else { return }
        if recordingURL != nil, !confirmStopRecording("Scanning for channels") { return }
        failure = nil
        failedChannel = nil
        let begin = { [weak self] in
            guard let self = self else { return }
            self.scanning = true
            self.scanMessage = "Starting scan…"
            let cmd = "cd \(self.shq(self.effectiveDriver)) && python3 tools/tvui.py --scan \(first) \(last)"
            self.resetLog("$ " + cmd)
            self.job = Job.spawn(cmd, env: self.env,
                                 onLine: { [weak self] l in self?.handleScanLine(l) },
                                 onExit: { [weak self] s in self?.jobExited(s) })
            if self.job == nil { self.scanning = false; self.scanMessage = "Couldn't start the scan." }
        }
        if job != nil {
            stopPlayback()
            queued = begin
        } else {
            begin()
        }
    }

    private func handleScanLine(_ line: String) {
        appendLog(line)
        if line.contains("not found. Is the stick plugged in") {
            scanMessage = "HDTV Mate not found. Plug in the stick and scan again."
        }
        if line.hasPrefix("PROGRESS: ") && !scanMessage.hasPrefix("HDTV Mate not found") { scanMessage = String(line.dropFirst(10)) }
        else if line.hasPrefix("DONE: ") { scanMessage = String(line.dropFirst(6)) }
    }

    // MARK: setup (firmware import, AC-4 decoder)

    func importFirmware(from url: URL) {
        runSetup("Importing firmware…",
                 "python3 tools/extract_fw.py \(shq(url.path)) \(shq(importedFirmware)) 1>&2") { [weak self] ok in
            self?.setupMessage = ok ? "Stock firmware imported. Unplug the stick and plug it back in to load it."
                                    : "Couldn't extract firmware from that file. Pick the HDTVPlayer .apk or liba3_phy_sony.so."
        }
    }

    func installAC4() {
        runSetup("Building the AC-4 audio decoder. This takes a few minutes…",
                 "bash tools/install_ac4.sh \(shq(TVModel.appSupport)) 1>&2") { [weak self] ok in
            self?.setupMessage = ok ? "AC-4 decoder installed. ATSC 3.0 channels now play with sound."
                                    : "The AC-4 build failed. Open the log for details."
        }
    }

    private func runSetup(_ message: String, _ command: String, done: @escaping (Bool) -> Void) {
        guard !setupBusy else { return }
        setupBusy = true
        setupMessage = message
        appendLog("—— setup: $ " + command)
        setupJob = Job.spawn("cd \(shq(effectiveDriver)) && " + command, env: env,
                             onLine: { [weak self] l in
                                 self?.appendLog(l)
                                 if l.hasPrefix("STEP: ") { self?.setupMessage = String(l.dropFirst(6)) }
                             },
                             onExit: { [weak self] status in
                                 self?.setupBusy = false
                                 self?.setupJob = nil
                                 done(status == 0)
                                 self?.objectWillChange.send()
                             })
        if setupJob == nil { setupBusy = false; done(false) }
    }

    // MARK: recording

    static let moviesFolder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/HDTV Mate", isDirectory: true)

    /// Folder recordings go to right now, and whether that's a fallback from the chosen place.
    func recordingFolder() -> (url: URL, fellBack: Bool) {
        switch recordPlace {
        case .tunerCard:
            if let v = tunerCardURL { return (v.appendingPathComponent("HDTV Mate", isDirectory: true), false) }
            return (TVModel.moviesFolder, true)
        case .folder:
            var isDir: ObjCBool = false
            if !recordFolder.isEmpty, FileManager.default.fileExists(atPath: recordFolder, isDirectory: &isDir), isDir.boolValue {
                return (URL(fileURLWithPath: recordFolder, isDirectory: true), false)
            }
            return (TVModel.moviesFolder, true)
        case .movies:
            return (TVModel.moviesFolder, false)
        }
    }

    func toggleRecord() {
        if recordingURL != nil { stopRecording(); return }
        guard playing != nil else { return }
        guard canRecord else {
            showNotice("Recording can start once the picture is up.")
            return
        }
        let (dir, fellBack) = recordingFolder()
        if fellBack {
            showNotice(recordPlace == .tunerCard ? "No SD card in the HDTV Mate. Recording to Movies instead."
                                                 : "Recording folder not found. Recording to Movies instead.", kind: .warning)
        }
        recordingPart = 1
        guard startRecording(in: dir, suffix: "") else { return }
        recordingStart = Date()
        warnedLowSpace = false
        recordTimer?.invalidate()
        recordTimer = TVModel.commonTimer(5) { [weak self] in self?.checkRecordingSpace() }
        checkRecordingSpace()
    }

    @discardableResult
    private func startRecording(in dir: URL, suffix: String) -> Bool {
        guard let ch = playing else { return false }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            showNotice("Can't write to \(dir.lastPathComponent): \(error.localizedDescription)", kind: .error)
            return false
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safeName = ch.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // Written as MPEG-TS while recording (survives a crash or a pulled card),
        // converted to MP4 when the recording stops if that's the chosen format.
        let url = dir.appendingPathComponent("\(ch.label) \(safeName) \(df.string(from: Date()))\(suffix).ts")
        guard let tap = tap else {
            showNotice("Recording needs the stream to be running. Try again in a moment.")
            return false
        }
        let used: URL
        do {
            used = URL(fileURLWithPath: try tap.startRecording(to: url.path))
        } catch {
            showNotice("Can't record to \(dir.lastPathComponent): \(error.localizedDescription)", kind: .error)
            return false
        }
        appendLog("[app] recording to \(used.path)")
        recordingURL = used
        recordingIsHEVC = ch.isATSC3
        recordingIsMPEG2 = !ch.isATSC3 && player.infoSnapshot()["video-format"] == "mpeg2video"
        recordingPartStart = Date()
        lastRecordedSize = 0
        lastGrowth = Date()
        return true
    }

    func stopRecording() {
        guard let url = recordingURL else { return }
        finishPart(url)
        endRecordingState()
    }

    private func endRecordingState() {
        recordTimer?.invalidate()
        recordTimer = nil
        recordingURL = nil
        recordingStart = nil
        recordSpace = nil
    }

    /// Close the current file and, for MP4, convert it once everything is on disk.
    /// `convert: false` keeps it as .ts (a part closed because its card was pulled or full:
    /// converting there would fail or keep the card busy).
    private func finishPart(_ url: URL, convert: Bool = true) {
        let hevc = recordingIsHEVC
        let reencode = recordingIsMPEG2 && convertMPEG2
        let format = recordFormat
        lastRecording = url
        let after: () -> Void = { [weak self] in
            guard let self = self else { return }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size == 0 {
                if self.lastRecording == url { self.lastRecording = nil }
                try? FileManager.default.removeItem(at: url)
                return
            }
            if format == "mp4" && convert {
                self.convertToMP4(url, hevc: hevc, reencode: reencode)
            } else {
                self.recordingsChanged += 1
                self.showNotice("Recording saved: \(url.lastPathComponent)", kind: .success,
                                action: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([url]) }))
            }
        }
        if let tap = tap { tap.stopRecording(done: after) } else { after() }
    }

    /// Turn the .ts into an .mp4 next to it, then delete the .ts. The video is copied as is,
    /// except MPEG-2 (when `reencode`), which becomes H.264 from the Mac's hardware encoder:
    /// deinterlaced (1080i -> 1080p at the same frame rate), captions carried over, audio copied.
    /// If the hardware encoder isn't available it falls back to a plain copy. The shell
    /// command renames and deletes by itself, so a conversion still running when the app
    /// quits finishes cleanly.
    private func convertToMP4(_ ts: URL, hevc: Bool, reencode: Bool = false) {
        let mp4 = ts.deletingPathExtension().appendingPathExtension("mp4")
        let part = ts.deletingPathExtension().appendingPathExtension("converting.mp4")
        let input = "ffmpeg -nostdin -hide_banner -loglevel error -y -i \(shq(ts.path))"
        let copy = "\(input) -map 0:v? -map 0:a? -c copy" + (hevc ? " -tag:v hvc1" : "") + " -f mp4 \(shq(part.path))"
        let h264 = "\(input) -map 0:v:0 -map 0:a? -vf bwdif=mode=send_frame:deint=interlaced -c:v h264_videotoolbox"
            + " -profile:v high -b:v 8M -maxrate 12M -bufsize 16M -c:a copy -f mp4 \(shq(part.path))"
        let cmd = (reencode ? "{ \(h264) || \(copy); }" : copy)
            + " && mv -f \(shq(part.path)) \(shq(mp4.path)) && rm -f \(shq(ts.path)) || { rm -f \(shq(part.path)); exit 1; }"
        if reencode { showNotice("Converting the recording so it plays in QuickTime…") }
        convertingCount += 1
        var errors: [String] = []
        let started = Job.spawn(cmd, env: env,
                                onLine: { line in errors.append(line) },
                                onExit: { [weak self] status in
                                    guard let self = self else { return }
                                    self.convertingCount -= 1
                                    self.recordingsChanged += 1
                                    if status == 0, FileManager.default.fileExists(atPath: mp4.path) {
                                        if self.lastRecording == ts { self.lastRecording = mp4 }
                                        self.showNotice("Recording saved: \(mp4.lastPathComponent)", kind: .success,
                                                        action: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([mp4]) }))
                                    } else {
                                        self.appendLog("[app] MP4 conversion failed: " + errors.suffix(3).joined(separator: " | "))
                                        self.showNotice("Couldn't convert to MP4, so the recording was kept as .ts.", kind: .warning)
                                    }
                                })
        if started == nil {
            convertingCount -= 1
            showNotice("Couldn't convert to MP4, so the recording was kept as .ts.", kind: .warning)
        }
    }

    /// Keep recording in the Movies folder when the SD card disappears or fills up.
    private func continueInMovies(_ why: String) {
        guard let current = recordingURL else { return }
        finishPart(current, convert: false)
        if startRecording(in: TVModel.moviesFolder, suffix: " (continued)") {
            showNotice(why + " Recording continues in Movies.", kind: .warning)
            checkRecordingSpace()
        } else {
            endRecordingState()
            showNotice(why + " The recording stopped.", kind: .error)
        }
    }

    private func checkRecordingSpace() {
        guard let url = recordingURL else { recordSpace = nil; return }
        let dir = url.deletingLastPathComponent()
        let (size, failure) = tap?.status ?? (0, "the stream stopped")
        let onSDOrDrive = !dir.path.hasPrefix(TVModel.moviesFolder.path)
        if let failure = failure {
            if onSDOrDrive {
                continueInMovies("Can't write to \(dir.lastPathComponent) (\(failure)).")
            } else {
                stopRecording()
                showNotice("Recording stopped: \(failure).", kind: .error)
            }
            return
        }
        let secs = Date().timeIntervalSince(recordingPartStart ?? Date())
        if size == 0 && secs > 10 {
            stopRecording()
            showNotice("Recording stopped: no video was received.", kind: .error)
            return
        }
        // The file should grow every few seconds; if it doesn't, the stream has stalled.
        if size > lastRecordedSize { lastRecordedSize = size; lastGrowth = Date() }
        else if Date().timeIntervalSince(lastGrowth) > 20 {
            stopRecording()
            showNotice("Recording stopped: the stream stopped arriving.", kind: .error)
            return
        }
        if size > 3_900_000_000, TVModel.isFAT(dir) {
            recordingPart += 1
            let current = url
            finishPart(current)
            if startRecording(in: dir, suffix: " (part \(recordingPart))") {
                appendLog("[app] FAT card: continued in part \(recordingPart)")
            } else {
                endRecordingState()
            }
            return
        }
        guard let free = TunerCard.freeBytes(at: dir) else { recordSpace = nil; return }
        let rate: Double? = secs > 8 && size > 0 ? Double(size) / secs : nil
        let onCard = tunerCardURL.map { url.path.hasPrefix($0.path + "/") } ?? false
        recordSpace = RecordSpace(place: onCard ? "SD card" : dir.lastPathComponent, freeBytes: free,
                                  secondsLeft: rate.map { Double(free) / $0 })
        if free < 300_000_000 {
            if onSDOrDrive {
                continueInMovies(onCard ? "The SD card is full." : "The recording drive is full.")
            } else {
                stopRecording()
                showNotice("Recording stopped: the Mac's disk is almost full.", kind: .error)
            }
        } else if let left = recordSpace?.secondsLeft, left < 600, !warnedLowSpace {
            warnedLowSpace = true
            showNotice("\(onCard ? "SD card" : "Disk") almost full: about \(Int(left / 60)) min of recording left.", kind: .warning)
        }
    }

    /// FAT (FAT32/FAT16) volumes can't hold a file of 4 GB or more.
    static func isFAT(_ url: URL) -> Bool {
        var st = statfs()
        guard statfs(url.path, &st) == 0 else { return false }
        let name = withUnsafeBytes(of: st.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return name == "msdos"
    }

    // MARK: the tuner's SD card

    func refreshTunerCard() {
        let found: URL? = tunerConnected ? TunerCard.mountedVolume() : nil
        if found != tunerCardURL { tunerCardURL = found }
        updateCardFree()
        if found != nil, recordPlace == .movies, !UserDefaults.standard.bool(forKey: "askedTunerCard") {
            UserDefaults.standard.set(true, forKey: "askedTunerCard")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.offerTunerCard() }
        }
    }

    func updateCardFree() {
        let free = tunerCardURL.flatMap { TunerCard.freeBytes(at: $0) }
        // round to 100 MB so a recording in progress doesn't redraw the window every 30 s for nothing
        let rounded = free.map { $0 / 100_000_000 * 100_000_000 }
        if rounded != cardFreeBytes { cardFreeBytes = rounded }
    }

    private func offerTunerCard() {
        guard let card = tunerCardURL else { return }
        let alert = NSAlert()
        alert.messageText = "Save recordings to the HDTV Mate's SD card?"
        let free = TunerCard.freeBytes(at: card).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        alert.informativeText = "There's a card in the tuner's slot (\(card.lastPathComponent)\(free.map { ", \($0) free" } ?? "")). "
            + "You can change this any time in Settings."
        alert.addButton(withTitle: "Use SD Card")
        alert.addButton(withTitle: "Keep Using Movies")
        if alert.runModal() == .alertFirstButtonReturn { recordPlace = .tunerCard }
    }

    private func watchVolumes() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshTunerCard()
        }
        for name in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self = self else { return }
                if let vol = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                   let rec = self.recordingURL, rec.path.hasPrefix(vol.path + "/") {
                    self.continueInMovies(self.tunerCardURL?.path == vol.path ? "The SD card was removed." : "The recording drive was removed.")
                }
                if name == NSWorkspace.didUnmountNotification { self.refreshTunerCard() }
            }
        }
    }

    /// A repeating timer that also fires while a menu is open or an alert is up (the
    /// default mode pauses then, which would stall the pause-buffer guard and recording checks).
    static func commonTimer(_ interval: TimeInterval, _ fire: @escaping () -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { _ in fire() }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func shq(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
