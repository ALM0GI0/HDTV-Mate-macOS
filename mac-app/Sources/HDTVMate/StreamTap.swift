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
    private let playerQueue = DispatchQueue(label: "hdtvmate.player.write", qos: .userInteractive)
    private var writer: RecordingWriter?
    private var playerBacklog: Int = 0
    private var playerGone = false
    private var droppedForPlayer: Int64 = 0
    private static let maxPlayerBacklog = 48 << 20
    private let captionFilter: CaptionFieldFilter?

    /// Takes ownership of `input` (the pipeline's read end). Nil if a pipe can't be made.
    /// `firstCaptionFieldOnly`: ATSC 1.0, see CaptionFieldFilter.
    init?(input: Int32, firstCaptionFieldOnly: Bool = false) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        playerFD = fds[0]
        toPlayer = fds[1]
        self.input = input
        captionFilter = firstCaptionFieldOnly ? CaptionFieldFilter() : nil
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
            captionFilter?.process(buf, n)          // after the recording copy: files keep everything
            feedPlayer(buf, n)
            if isPlayerGone && !isRecording { break }
        }
    }

    private var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return writer != nil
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

    /// Hand `n` bytes to the current recording, if any.
    private func record(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) {
        lock.lock()
        let w = writer
        lock.unlock()
        w?.append(buf, n)
    }

    /// Start writing the stream to a new file at `path`. Never overwrites: if the name is
    /// taken, " 2", " 3"… is added before the extension. Returns the path actually used.
    @discardableResult
    func startRecording(to path: String) throws -> String {
        let w = try RecordingWriter(uniquePath: path)
        lock.lock()
        let old = writer
        writer = w
        lock.unlock()
        old?.close(done: nil)
        return w.path
    }

    /// Stop writing; `done` runs on the main queue once every queued byte is on disk.
    func stopRecording(done: (() -> Void)? = nil) {
        lock.lock()
        let w = writer
        writer = nil
        lock.unlock()
        if let w = w { w.close(done: done) } else if let done = done { DispatchQueue.main.async(execute: done) }
    }

    /// Stop writing and wait (at most `timeout` seconds) until the file is complete.
    /// Used when the app quits, so a card that hangs can't keep the app from quitting.
    func stopRecordingNow(timeout: Double = 5) {
        lock.lock()
        let w = writer
        writer = nil
        lock.unlock()
        w?.closeNow(timeout: timeout)
    }

    /// Bytes written to the current recording, and why it failed if it did.
    var status: (bytes: Int64, failure: String?) {
        lock.lock()
        let w = writer
        lock.unlock()
        return w?.status ?? (0, nil)
    }

    /// Bytes the player didn't take (it stopped reading), for the log.
    var playerDropped: Int64 {
        lock.lock(); defer { lock.unlock() }
        return droppedForPlayer
    }
}

/// One recording file with its own queue, backlog and error, so a slow or removed card
/// can't affect the next file (e.g. the Movies file a recording continues in). The first
/// byte written is the start of a TS packet.
final class RecordingWriter {
    let path: String
    private let fd: Int32
    private let queue = DispatchQueue(label: "hdtvmate.record.write")
    private let lock = NSLock()
    private var aligned = false
    private var closed = false
    private var written: Int64 = 0
    private var backlog: Int = 0
    private var failure: String?
    private static let maxBacklog = 64 << 20

    /// Creates the file, adding " 2", " 3"… to the name if it already exists.
    init(uniquePath: String) throws {
        let url = URL(fileURLWithPath: uniquePath)
        let base = url.deletingPathExtension().path
        let ext = url.pathExtension
        var candidate = uniquePath
        var n = 1
        var opened: Int32 = -1
        while true {
            opened = open(candidate, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if opened >= 0 { break }
            if errno != EEXIST || n >= 99 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
            }
            n += 1
            candidate = "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
        }
        fd = opened
        path = candidate
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    func append(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, failure == nil else { return }
        var start = 0
        if !aligned {
            guard let s = RecordingWriter.syncOffset(buf, n) else { return }
            start = s
            aligned = true
        }
        let count = n - start
        guard count > 0 else { return }
        if backlog + count > RecordingWriter.maxBacklog {
            failure = "the drive can't keep up"
            return
        }
        backlog += count
        let data = Data(bytes: buf + start, count: count)
        let fd = self.fd
        queue.async { [self] in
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
            let err: String? = ok ? nil : String(cString: strerror(errno))
            lock.lock()
            backlog -= data.count
            if ok { written += Int64(data.count) } else if failure == nil { failure = err ?? "write failed" }
            lock.unlock()
        }
    }

    var status: (bytes: Int64, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        return (written, failure)
    }

    /// Finish the file after everything queued, then run `done` on the main queue.
    func close(done: (() -> Void)?) {
        lock.lock(); closed = true; lock.unlock()
        let fd = self.fd
        queue.async {
            fsync(fd)
            Darwin.close(fd)
            if let done = done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// Finish the file, waiting at most `timeout` seconds.
    func closeNow(timeout: Double) {
        lock.lock(); closed = true; lock.unlock()
        let fd = self.fd
        let sem = DispatchSemaphore(value: 0)
        queue.async { fsync(fd); Darwin.close(fd); sem.signal() }
        _ = sem.wait(timeout: .now() + timeout)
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
}

/// ATSC 1.0 captions ride in each picture's user data as CEA-608 byte pairs for two
/// fields: field 1 has the captions (CC1); field 2 has a second caption channel
/// (often Spanish) and the station's program data (XDS). mpv decodes whichever field
/// it meets first and ignores the option that picks one, so sometimes field 2 won and
/// XDS showed up on screen as junk like "@@H@@@H@@@". This marks every pair that isn't
/// field 1 as empty, in place (same bytes, same length), in the player's copy only.
final class CaptionFieldFilter {
    private enum Phase { case search, flags, emData, pairs }
    private struct Scan {
        var match = 0               // bytes of `marker` seen so far
        var phase = Phase.search
        var left = 0                // cc_data bytes still to walk, 3 per pair
    }
    /// user_data_start_code, "GA94", user_data_type_code 3 (cc_data)
    private static let marker: [UInt8] = [0x00, 0x00, 0x01, 0xB2, 0x47, 0x41, 0x39, 0x34, 0x03]
    private var scans = [Scan](repeating: Scan(), count: 8192)     // one per PID
    private var pos = 0                 // offset in the current 188-byte TS packet
    private var pid = 0
    private var unitStart = false
    private var adaptationField = false
    private var payloadAt = 188         // where this packet's payload begins

    /// Reads arbitrary chunks: packets may be split across calls.
    func process(_ buf: UnsafeMutablePointer<UInt8>, _ n: Int) {
        var i = 0
        while i < n {
            let b = buf[i]
            switch pos {
            case 0:
                guard b == 0x47 else { i += 1; continue }   // out of step: wait for a packet start
                payloadAt = 188
                adaptationField = false
            case 1:
                unitStart = b & 0x40 != 0
                pid = Int(b & 0x1F) << 8
            case 2:
                pid |= Int(b)
            case 3:
                switch (b >> 4) & 3 {
                case 1: payloadBegins(at: 4)
                case 3: adaptationField = true
                default: break                              // no payload
                }
            case 4 where adaptationField:
                payloadBegins(at: 5 + Int(b))
            default:
                if pos >= payloadAt { scan(buf + i) }
            }
            pos += 1
            if pos == 188 { pos = 0 }
            i += 1
        }
    }

    private func payloadBegins(at offset: Int) {
        payloadAt = min(offset, 188)
        if unitStart { scans[pid] = Scan() }               // user data never spans two PES packets
    }

    private func scan(_ p: UnsafeMutablePointer<UInt8>) {
        let b = p.pointee
        var s = scans[pid]
        switch s.phase {
        case .search:
            if b == CaptionFieldFilter.marker[s.match] {
                s.match += 1
                if s.match == CaptionFieldFilter.marker.count { s.match = 0; s.phase = .flags }
            } else {
                s.match = b == 0 ? (s.match == 2 ? 2 : 1) : 0
            }
        case .flags:
            // process_cc_data_flag, cc_count
            s.left = b & 0x40 != 0 ? Int(b & 0x1F) * 3 : 0
            s.phase = .emData
        case .emData:
            s.phase = s.left > 0 ? .pairs : .search
        case .pairs:
            // A pair's first byte: 5 marker bits, cc_valid, cc_type (0 = field 1, 1 = field 2,
            // 2/3 = CEA-708, which mpv can't decode). Anything else becomes "not valid, field 1".
            if s.left % 3 == 0 && b & 0x03 != 0 { p.pointee = b & 0xF8 }
            s.left -= 1
            if s.left == 0 { s.phase = .search }
        }
        scans[pid] = s
    }
}
