import AppKit
import Combine
import MediaPlayer

/// Shows the channel in Control Center's Now Playing and lets the keyboard's media keys,
/// headphones and the Touch Bar drive the app: play/pause pauses live TV, next/previous
/// change the channel.
final class NowPlaying {
    private let tv: TVModel
    private var subs = Set<AnyCancellable>()
    private lazy var artwork: MPMediaItemArtwork? = {
        guard let icon = NSApp.applicationIconImage else { return nil }
        return MPMediaItemArtwork(boundsSize: icon.size) { _ in icon }
    }()

    init(tv: TVModel) {
        self.tv = tv
        let cc = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ action: @escaping (TVModel) -> Bool) {
            cmd.isEnabled = true
            cmd.addTarget { [weak tv] _ in
                guard let tv = tv else { return .noSuchContent }
                var ok = false
                if Thread.isMainThread { ok = action(tv) } else { DispatchQueue.main.sync { ok = action(tv) } }
                return ok ? .success : .noActionableNowPlayingItem
            }
        }
        on(cc.togglePlayPauseCommand) { tv in
            guard tv.playing != nil else { return false }
            tv.togglePause(); return true
        }
        on(cc.playCommand) { tv in
            guard tv.playing != nil else { return false }
            if tv.transport.paused { tv.togglePause() }
            return true
        }
        on(cc.pauseCommand) { tv in
            guard tv.playing != nil else { return false }
            if !tv.transport.paused { tv.togglePause() }
            return true
        }
        on(cc.nextTrackCommand) { tv in tv.step(1); return true }
        on(cc.previousTrackCommand) { tv in tv.step(-1); return true }
        for cmd in [cc.skipForwardCommand, cc.skipBackwardCommand, cc.changePlaybackPositionCommand,
                    cc.seekForwardCommand, cc.seekBackwardCommand] as [MPRemoteCommand] {
            cmd.isEnabled = false
        }

        tv.$playing.map { $0?.id }.removeDuplicates().sink { [weak self] _ in self?.schedule() }.store(in: &subs)
        tv.$transport.map { $0.paused }.removeDuplicates().sink { [weak self] _ in self?.schedule() }.store(in: &subs)
        tv.$now.sink { [weak self] _ in self?.schedule() }.store(in: &subs)
        tv.$videoStarted.removeDuplicates().sink { [weak self] _ in self?.schedule() }.store(in: &subs)
    }

    /// @Published fires before the value changes, so read the model on the next turn.
    private func schedule() {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func update() {
        let center = MPNowPlayingInfoCenter.default()
        guard let ch = tv.playing else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: ch.nowAndNext(tv.now).0?.title ?? ch.name,
            MPMediaItemPropertyArtist: "\(ch.label) \(ch.name)",
            MPMediaItemPropertyAlbumTitle: "ATSC \(ch.std) · RF \(ch.rf)",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let art = artwork { info[MPMediaItemPropertyArtwork] = art }
        center.nowPlayingInfo = info
        center.playbackState = tv.transport.paused ? .paused : .playing
    }
}
