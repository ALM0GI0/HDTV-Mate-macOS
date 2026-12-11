import AppKit
import IOKit.pwr_mgt

/// What the picture area should show. One place decides it, so every state has a clear,
/// friendly screen instead of raw status text.
enum PlayerState: Equatable {
    case noDriver           // developer build without the hdtvmate tool
    case noTuner            // nothing plugged in
    case noChannels         // tuner present, never scanned
    case scanning
    case idle               // pick a channel
    case tuning             // waiting for the signal and the first picture
    case noSignal           // tuned for a while, never locked
    case failed(String)     // the pipeline stopped on its own
    case playing
}

/// A simple read of reception for the signal bars: 0…1 plus words.
struct SignalQuality: Equatable {
    let level: Double
    let word: String

    static let none = SignalQuality(level: 0, word: "No signal")
}

extension TVModel {
    var playerState: PlayerState {
        if scanning { return .scanning }
        if playing != nil {
            if videoStarted { return .playing }
            if stats.t >= 12 && !stats.locked { return .noSignal }
            return .tuning
        }
        if let f = failure { return .failed(f) }
        if !driverOK { return .noDriver }
        if !tunerConnected { return .noTuner }
        if channels.isEmpty { return .noChannels }
        return .idle
    }

    /// Bars for the control bar and inspector. ATSC 1.0 needs ~15 dB SNR; ATSC 3.0 depends on
    /// the station's modulation, so a clean lock with no bit errors counts as good there.
    var signalQuality: SignalQuality {
        guard let ch = playing, stats.t > 0 else { return .none }
        guard stats.locked else { return SignalQuality(level: 0.1, word: "Searching") }
        let snr = stats.snr ?? 0
        if weakSignal { return SignalQuality(level: 0.3, word: "Weak") }
        if ch.isATSC3 {
            return snr >= 18 ? SignalQuality(level: 1, word: "Excellent") : SignalQuality(level: 0.75, word: "Good")
        }
        if snr >= 25 { return SignalQuality(level: 1, word: "Excellent") }
        if snr >= 19 { return SignalQuality(level: 0.75, word: "Good") }
        return SignalQuality(level: 0.5, word: "Fair")
    }

    /// The channel saved as last watched (for "Watch …" on the idle screen after a relaunch).
    var lastChannelSaved: Channel? {
        guard let id = UserDefaults.standard.string(forKey: "lastChannel") else { return nil }
        return channels.first { $0.id == id && !$0.isDRM }
    }

    var canSkipForward: Bool { canTimeshift && (timeshift.map { !$0.atLive && $0.behind >= 2 } ?? false) }
    var canGoLive: Bool { canTimeshift && (timeshift.map { !$0.atLive } ?? false) }
    var canRefreshGuide: Bool { !guideRefreshing && playing == nil && !scanning && tunerConnected && driverOK }

    func nudgeVolume(_ delta: Double) {
        volume = min(100, max(0, volume + delta))
        if muted && delta > 0 { muted = false }
    }

    /// Re-tune the channel that stopped on its own.
    func retry() {
        if let ch = failedChannel { play(ch) }
    }

    /// Clicking an encrypted channel: say why nothing happens, and offer the same station
    /// on the other standard when the scan found it.
    func explainDRM(_ ch: Channel) {
        let text = "\(ch.label) \(ch.name) on ATSC \(ch.std) is encrypted (DRM), so it can't be played."
        if let other = counterpart(of: ch) {
            showNotice(text, kind: .warning, action: ("Watch on ATSC \(other.std)", { [weak self] in self?.play(other) }))
        } else {
            showNotice(text, kind: .warning)
        }
    }

    /// Ask before something stops a recording in progress.
    func confirmStopRecording(_ what: String) -> Bool {
        guard recordingURL != nil else { return true }
        let alert = NSAlert()
        alert.messageText = "Stop Recording?"
        alert.informativeText = "\(what) stops the recording in progress. What's been recorded so far is saved."
        alert.addButton(withTitle: "Stop Recording")
        alert.addButton(withTitle: "Keep Recording")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 13, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}

/// Keeps the display awake while TV is playing (and not paused), and the Mac awake while
/// recording or converting, so a long show or a recording isn't cut short by sleep.
final class PowerAssertions {
    private var display: IOPMAssertionID = 0
    private var system: IOPMAssertionID = 0

    func update(watching: Bool, working: Bool) {
        set(&display, on: watching, type: kIOPMAssertionTypePreventUserIdleDisplaySleep, reason: "Watching TV")
        set(&system, on: working, type: kIOPMAssertionTypePreventUserIdleSystemSleep, reason: "Recording TV")
    }

    private func set(_ id: inout IOPMAssertionID, on: Bool, type: String, reason: String) {
        if on && id == 0 {
            var new: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           reason as CFString, &new) == kIOReturnSuccess { id = new }
        } else if !on && id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }
}
