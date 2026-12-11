import Foundation
import Darwin

/// Sits between the tuner pipeline and mpv: every byte of the MPEG-TS goes on to
/// the player, and while recording, also to a file. This replaces mpv's
/// stream-record, which fails in the bundled libmpv ("Writing header failed").
///
/// The pipeline is always read at full speed, whatever the player or the file do:
/// the recording copy is queued first, then the player copy, each on its own queue.
/// So a slow or removed SD card can't stall the picture, and a player that stops
/// reading (paused with a full pause buffer) can't stall the recording; if either
/// backlog grows too large, that side drops data (the recording is marked failed).
final class StreamTap {
    /// Read end for the player (hand it to mpv as fdclose://<fd>).
    let playerFD: Int32

    private let input: Int32
    private let toPlayer: Int32
    private let lock = NSLock()
    private let fileQueue = DispatchQueue(label: "hdtvmate.record.write")
    private let playerQueue = DispatchQueue(label: "hdtvmate.player.write", qos: .userInteractive)
    private var file: Int32 = -1
    private var aligned = false
    private var written: Int64 = 0
    private var backlog: Int = 0
    private var playerBacklog: Int = 0
    private var playerGone = false
    private var failure: String?
    private var droppedForPlayer: Int64 = 0
    private static let maxBacklog = 64 << 20
    private static let maxPlayerBacklog = 48 << 20

    /// Takes ownership of `input` (the pipeline's read end). Nil if a pipe can't be made.
    init?(input: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        playerFD = fds[0]
        toPlayer = fds[1]
        self.input = input
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)          // mpv going away must not kill the app
        let thread = Thread { [self] in self.pump() }
        thread.name = "hdtvmate.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func pump() {
        let size = 1 << 18
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer {
            buf.deallocate()
            close(input)
            // close the player's pipe once everything queued for it has been written
            playerQueue.async { [toPlayer] in close(toPlayer) }
        }
        while true {
            let n = read(input, buf, size)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            record(buf, n)
            feedPlayer(buf, n)
            if isPlayerGone && !isRecording { break }
        }
    }

    private var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return file >= 0
    }

    private var isPlayerGone: Bool {
        lock.lock(); defer { lock.unlock() }
        return playerGone
    }

    /// Queue `n` bytes for the player. If the player has stopped reading for a long time
    /// (paused with a full buffer), drop them rather than hold up the recording.
    private func feedPlayer(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) {
        lock.lock()
        if playerGone || playerBacklog + n > StreamTap.maxPlayerBacklog {
            if !playerGone { droppedForPlayer += Int64(n) }
            lock.unlock()
            return
        }
        playerBacklog += n
        lock.unlock()
        let data = Data(bytes: buf, count: n)
        playerQueue.async { [weak self, toPlayer] in
            var gone = false
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let w = Darwin.write(toPlayer, raw.baseAddress! + off, raw.count - off)
                    if w < 0 && errno == EINTR { continue }
                    if w <= 0 { gone = true; break }
                    off += w
                }
            }
            guard let self = self else { return }
            self.lock.lock()
            self.playerBacklog -= data.count
            if gone { self.playerGone = true }
            self.lock.unlock()
        }
    }

    /// Queue `n` bytes for the recording file, starting at a TS packet boundary.
    private func record(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard file >= 0, failure == nil else { return }
        var start = 0
        if !aligned {
            guard let s = StreamTap.syncOffset(buf, n) else { return }
            start = s
            aligned = true
        }
        let count = n - start
        guard count > 0 else { return }
        if backlog + count > StreamTap.maxBacklog {
            failure = "the drive can't keep up"
            return
        }
        backlog += count
        let data = Data(bytes: buf + start, count: count)
        let fd = file
        fileQueue.async { [weak self] in
            let ok: Bool = data.withUnsafeBytes { raw -> Bool in
                var off = 0
                while off < raw.count {
                    let w = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if w < 0 && errno == EINTR { continue }
                    if w <= 0 { return false }
                    off += w
                }
                return true
            }
            guard let self = self else { return }
            let err: String? = ok ? nil : String(cString: strerror(errno))
            self.lock.lock()
            self.backlog -= data.count
            if ok { if self.file == fd { self.written += Int64(data.count) } }
            else if self.file == fd && self.failure == nil { self.failure = err ?? "write failed" }
            self.lock.unlock()
        }
    }

    /// First offset where three TS packets in a row start with the 0x47 sync byte.
    private static func syncOffset(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int? {
        var i = 0
        while i + 376 < n {
            if buf[i] == 0x47 && buf[i + 188] == 0x47 && buf[i + 376] == 0x47 { return i }
            i += 1
        }
        return nil
    }

    /// Start writing the stream to `path` (replacing any file there). Throws on open failure.
    func startRecording(to path: String) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        lock.lock()
        let old = file
        file = fd
        aligned = false
        written = 0
        failure = nil
        lock.unlock()
        if old >= 0 { fileQueue.async { close(old) } }
    }

    /// Stop writing; `done` runs on the main queue once every queued byte is on disk.
    func stopRecording(done: (() -> Void)? = nil) {
        lock.lock()
        let fd = file
        file = -1
        lock.unlock()
        fileQueue.async {
            if fd >= 0 { fsync(fd); close(fd) }
            if let done = done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// Stop writing and wait until the file is complete (used when the app quits).
    func stopRecordingNow() {
        lock.lock()
        let fd = file
        file = -1
        lock.unlock()
        fileQueue.sync {
            if fd >= 0 { fsync(fd); close(fd) }
        }
    }

    /// Bytes written to the current recording, and why it failed if it did.
    var status: (bytes: Int64, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        return (written, failure)
    }

    /// Bytes the player didn't take (it stopped reading), for the log.
    var playerDropped: Int64 {
        lock.lock(); defer { lock.unlock() }
        return droppedForPlayer
    }
}
