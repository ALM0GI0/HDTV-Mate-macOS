#!/usr/bin/env python3
"""
atsc3play.py - ATSC 3.0 ROUTE/DASH receiver for hdtvmate (pure Python, no deps).

Reads the decapsulated IP stream as pcap (from `hdtvmate tune <rf> -w -` or a
saved .pcap), finds services in the LLS SLT, parses the ROUTE SLS (USBD /
S-TSID / MPD), reassembles ALC/LCT objects and rebuilds the DASH init + media
segments as fragmented MP4.

  # list services (live or from a file)
  ./hdtvmate tune 32 -w - | python3 tools/atsc3play.py --list
  python3 tools/atsc3play.py --list a3.pcap

  # watch live (video + selected audio muxed by ffmpeg, shown by ffplay)
  ./hdtvmate tune 32 -w - | python3 tools/atsc3play.py --service 13.1 --play

  # save tracks to files (from live or a pcap)
  python3 tools/atsc3play.py a3.pcap --service 13.1 --out wnet

Only clear (non-DRM) services can be played.
"""
import argparse, gzip, json, os, queue, re, shutil, signal, struct, subprocess, sys, tempfile, threading, time, zlib

LLS_ADDR, LLS_PORT = "224.0.23.60", 4937
INIT_TOI = 0xFFFFFFFF          # usual init-segment TOI; the S-TSID EFDT can declare another
EARLY_KEEP = 3                 # media objects per track held while waiting for the SLS
# The open-source AC-4 decoder sometimes rejects a frame (~33 ms of audio). Without
# padding, the decoded audio comes up short each time, the player's small live
# buffer drains and the sound drops out. async + min_hard_comp fills each missing
# frame with silence so the audio timeline stays continuous.
# aformat: the AC-4 decoder labels surround as "5.1(side)", which the AAC encoder writes
# in a non-standard way that libmpv can't decode when it joins the live stream (every
# frame fails with "channel element 0.1 is not allocated"). Relabelling it as plain 5.1
# (same six speakers) gives standard AAC channel configuration 6.
AUDIO_FILTER = "aresample=48000:async=1:min_hard_comp=0.01,aformat=channel_layouts=5.1|stereo|mono"
SINK_QUEUE = 30                # segments buffered per output before the oldest are dropped (live input)
GATE_TIMEOUT = 12              # s after the track list to wait for every track's first segment
STALE_PARTIAL = 10             # s without data before a partial object is dropped
RESTART_GAP = 30               # a segment this far behind the last one: the station restarted its numbering
STALL_TIMEOUT = 15             # live: s without a delivered segment before giving up (exit 3) so the app retunes
EXIT_STALLED, EXIT_SIGNALLING = 3, 4
# DASH codecs -> ffmpeg decoder name (for anything other than AC-4)
DECODERS = {"ac-3": "ac3", "ec-3": "eac3", "mp4a": "aac"}
# ISO 639-1 <-> 639-2 (B and T forms) for --lang; the MPD may use either
LANG3 = {"en": ("eng",), "es": ("spa",), "fr": ("fra", "fre"), "de": ("deu", "ger"), "it": ("ita",),
         "pt": ("por",), "zh": ("zho", "chi"), "ko": ("kor",), "ja": ("jpn",), "vi": ("vie",),
         "ru": ("rus",), "ar": ("ara",), "hi": ("hin",), "tl": ("tgl",), "pl": ("pol",),
         "nl": ("nld", "dut"), "el": ("ell", "gre"), "ht": ("hat",), "he": ("heb",), "uk": ("ukr",),
         "fa": ("fas", "per"), "hy": ("hye", "arm"), "km": ("khm",), "th": ("tha",), "so": ("som",)}


def lang_keys(code):
    """All spellings of a language code: "en", "eng", "en-US" -> {"en", "eng"}."""
    c = (code or "").strip().lower().replace("_", "-").split("-")[0]
    if not c:
        return set()
    keys = {c}
    for two, threes in LANG3.items():
        if c == two or c in threes:
            keys |= {two, *threes}
    return keys


def lang_match(a, b):
    return bool(lang_keys(a) & lang_keys(b))


def audio_codec_args():
    """AAC for the stream handed to the player: recordings (which copy that stream)
    stay small (~0.4 Mbps instead of ~4.6 Mbps of 5.1 PCM) and open in any player.
    Falls back to PCM when this ffmpeg has no AAC encoder."""
    try:
        enc = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    except FileNotFoundError:
        enc = ""
    if re.search(r"^\s*A\S*\s+aac\s", enc, re.M):
        return ["-c:a", "aac", "-b:a", "384k"]
    log("ffmpeg has no AAC encoder -> PCM audio (large recordings)")
    return ["-c:a", "pcm_s16le"]


def log(*a):
    print("[atsc3]", *a, file=sys.stderr, flush=True)


# ------------------------------------------------------------------ pcap input
def pcap_packets(f):
    hdr = f.read(24)
    if len(hdr) < 24:
        return
    magic = struct.unpack("<I", hdr[:4])[0]
    endian = "<" if magic in (0xA1B2C3D4, 0xA1B23C4D) else ">"
    link = struct.unpack(endian + "I", hdr[20:24])[0]
    while True:
        h = f.read(16)
        if len(h) < 16:
            return
        _, _, incl, _ = struct.unpack(endian + "IIII", h)
        d = f.read(incl)
        if len(d) < incl:
            return
        if link == 1:          # ethernet (e.g. a Wireshark capture)
            if d[12:14] != b"\x08\x00":
                continue
            d = d[14:]
        if len(d) < 20 or d[0] >> 4 != 4 or d[9] != 17:
            continue
        ihl = (d[0] & 15) * 4
        if ihl < 20 or len(d) < ihl + 8:
            continue
        ip = "%d.%d.%d.%d" % tuple(d[16:20])
        port = (d[ihl + 2] << 8) | d[ihl + 3]
        ulen = (d[ihl + 4] << 8) | d[ihl + 5]
        if ulen < 8:
            continue
        yield ip, port, d[ihl + 8:ihl + ulen]       # slicing also bounds it by the data present


# ------------------------------------------------------------------ ALC / LCT
def parse_lct(p):
    if len(p) < 12:
        return None
    C = (p[0] >> 2) & 3
    S, O, H = (p[1] >> 7) & 1, (p[1] >> 5) & 3, (p[1] >> 4) & 1
    hdr_len, cp = p[2] * 4, p[3]
    if hdr_len + 4 > len(p):
        return None
    off = 4 + 4 * (C + 1)
    tl, ol = 4 * S + 2 * H, 4 * O + 2 * H
    if off + tl + ol > hdr_len:
        return None
    tsi = int.from_bytes(p[off:off + tl], "big"); off += tl
    toi = int.from_bytes(p[off:off + ol], "big"); off += ol
    length = None
    while off < hdr_len:
        het = p[off]
        if het < 128 and off + 1 >= len(p):
            return None
        if het < 128:
            hel = p[off + 1] * 4
            if het == 64:    # EXT_FTI
                length = int.from_bytes(p[off + 2:off + 8], "big")
            elif het == 67:  # EXT_TOL48
                length = int.from_bytes(p[off + 2:off + 8], "big")
            off += max(hel, 4)
        else:
            if het == 194:   # EXT_TOL24
                length = int.from_bytes(p[off + 1:off + 4], "big")
            off += 4
    start = struct.unpack(">I", p[hdr_len:hdr_len + 4])[0]
    return tsi, toi, cp, length, start, p[hdr_len + 4:]


class Objects:
    """Reassemble ROUTE objects keyed by (tsi, toi).

    An object is complete only when the byte ranges received cover all of
    [0, length): duplicate or overlapping chunks don't count twice. The length is
    the first transport-object length seen for the object; a later, different one
    (a damaged packet) is ignored."""
    def __init__(self):
        self.o = {}
        self.tol_warned = 0

    def feed(self, key, length, start, data):
        ob = self.o.get(key)
        if ob is None:
            if len(self.o) > 400:            # backstop; evict() normally keeps it small
                for k in list(self.o)[:100]:
                    del self.o[k]
            ob = self.o[key] = {"len": None, "chunks": {}, "iv": [], "t": 0.0}
        ob["t"] = time.time()
        if length is not None:
            if ob["len"] is None:
                ob["len"] = length
            elif length != ob["len"] and not ob.get("warned"):
                ob["warned"] = True
                self.tol_warned += 1
                if self.tol_warned <= 5 or self.tol_warned % 100 == 0:
                    log("object tsi %d toi %d: length %d differs from %d; keeping the first (%d so far)"
                        % (key[0], key[1], length, ob["len"], self.tol_warned))
        if data:
            old = ob["chunks"].get(start)
            if old is None or len(data) > len(old):
                ob["chunks"][start] = data
                ob["iv"] = _add_range(ob["iv"], start, start + len(data))
        L = ob["len"]
        if L is not None and ob["iv"] and ob["iv"][0][0] <= 0 and ob["iv"][0][1] >= L:
            buf = bytearray(L)
            for s, c in sorted(ob["chunks"].items()):
                if s < L:
                    buf[s:s + len(c)] = c[:L - s]
            del self.o[key]
            return bytes(buf)
        if L == 0:
            del self.o[key]
            return b""
        return None

    def evict(self, now, tracks):
        """Drop partials that can no longer be used: their segment number is at or
        just behind what the track already delivered (Track.on_object would drop
        them), or nothing arrived for a while. A segment far behind is kept: the
        station restarted its numbering, and on_object starts over from it."""
        for key in list(self.o):
            tsi, toi = key
            t = tracks.get(tsi)
            if now - self.o[key]["t"] > STALE_PARTIAL or \
                    (t is not None and t.started and not t.is_init(toi) and t.last - RESTART_GAP <= toi <= t.last):
                del self.o[key]


def _add_range(iv, s, e):
    """Merge [s, e) into a sorted list of disjoint [start, end) ranges."""
    out, placed = [], False
    for a, b in iv:
        if b < s:
            out.append((a, b))
        elif e < a:
            if not placed:
                out.append((s, e))
                placed = True
            out.append((a, b))
        else:
            s, e = min(a, s), max(b, e)
    if not placed:
        out.append((s, e))
    out.sort()
    return out


# ------------------------------------------------------------------ signalling
def attr(el, name):
    m = re.search(r'\b%s="([^"]*)"' % name, el)
    return m.group(1) if m else None


def parse_lls(p):
    """Return SLT XML string if this LLS packet carries one."""
    if len(p) < 5:
        return None
    tid = p[0]
    try:
        if tid == 0x01:
            return zlib.decompress(p[4:], 16 + 15).decode("utf-8", "replace")
        if tid == 0xFE:
            n, o = p[4], 5
            for _ in range(n):
                pid, plen = p[o], struct.unpack(">H", p[o + 2:o + 4])[0]
                o += 4
                if pid == 0x01:
                    return zlib.decompress(p[o:o + plen], 16 + 15).decode("utf-8", "replace")
                o += plen
    except Exception:
        return None
    return None


def parse_slt(xml):
    out = []
    for m in re.finditer(r"<Service\b(.*?)(?:/>|</Service>)", xml, re.S):
        body = m.group(0)
        head = body[:body.index(">")]
        bss = re.search(r"<BroadcastSvcSignaling\b[^>]*>", body)
        out.append({
            "id": attr(head, "serviceId"),
            "chan": "%s.%s" % (attr(head, "majorChannelNo") or "", attr(head, "minorChannelNo") or ""),
            "name": attr(head, "shortServiceName") or "",
            "cat": attr(head, "serviceCategory"),
            "drm": attr(head, "protected") == "true",
            "proto": attr(bss.group(0), "slsProtocol") if bss else None,
            "ip": attr(bss.group(0), "slsDestinationIpAddress") if bss else None,
            "port": int(attr(bss.group(0), "slsDestinationUdpPort") or 0) if bss else None,
        })
    return out


def parse_sls(blob):
    """Split the multipart SLS into {content-location: xml}."""
    try:
        blob = zlib.decompress(blob, 16 + 15)
    except Exception:
        pass
    text = blob.decode("utf-8", "replace")
    parts = {}
    for m in re.finditer(r"Content-Location:\s*(\S+)\s*\r?\n\r?\n(.*?)(?=\r?\n--)", text, re.S):
        parts[m.group(1)] = m.group(2)
    if not parts and "<S-TSID" in text:
        parts["stsid"] = text
    return parts


def init_toi(ls):
    """TOI of the init segment, from the LS's EFDT (<fdt:File Content-Location="..init.." TOI="..."/>).
    Stations change it (WNET/WLIW moved from 0xFFFFFFFF to 0xFFFFFFFE in Nov 2026)."""
    files = re.findall(r"<(?:\w+:)?File\b[^>]*>", ls)
    for f in files:
        loc, t = attr(f, "Content-Location") or "", attr(f, "TOI")
        if t and t.isdigit() and "init" in loc.lower():
            return int(t)
    if len(files) == 1 and (attr(files[0], "TOI") or "").isdigit():
        return int(attr(files[0], "TOI"))
    return INIT_TOI


def build_tracks(parts):
    """From S-TSID + MPD -> {tsi: {repId, type, lang, codecs, role}}."""
    stsid = next((v for k, v in parts.items() if "S-TSID" in v), "")
    mpd = next((v for k, v in parts.items() if "<MPD" in v), "")
    reps = {}
    for a in re.finditer(r"<AdaptationSet\b(.*?)</AdaptationSet>", mpd, re.S):
        aset = a.group(0)
        head = aset[:aset.index(">")]
        role = re.search(r'<Role[^>]*value="([^"]+)"', aset)
        for r in re.finditer(r"<Representation\b[^>]*>", aset):
            reps[attr(r.group(0), "id")] = {
                "mime": attr(head, "mimeType") or attr(r.group(0), "mimeType") or "",
                "lang": attr(head, "lang") or "",
                "codecs": attr(r.group(0), "codecs") or attr(head, "codecs") or "",
                "role": role.group(1) if role else "",
            }
    tracks = {}
    for ls in re.finditer(r"<LS\b(.*?)</LS>", stsid, re.S):
        tsi = attr(ls.group(0), "tsi")
        if not tsi or not tsi.isdigit():
            continue
        tsi = int(tsi)
        mi = re.search(r"<MediaInfo\b[^>]*>", ls.group(0))
        rep = attr(mi.group(0), "repId") if mi else None
        ctype = attr(mi.group(0), "contentType") if mi else None
        info = dict(reps.get(rep, {}))
        info.update({"rep": rep, "type": ctype or info.get("mime", "").split("/")[0],
                     "init_toi": init_toi(ls.group(0))})
        tracks[tsi] = info
    return tracks


# ------------------------------------------------------------------ outputs
class Sink:
    """Writes init + media segments in order to a file or FIFO (in a thread).

    With live input (`drop`), the queue is bounded: if the reader stops reading, the
    oldest segments are dropped instead of growing without limit. A write error sets
    `failed`, which the main loop checks."""
    def __init__(self, path, name, drop=False):
        self.path, self.name, self.drop = path, name, drop
        self.q = queue.Queue(SINK_QUEUE) if drop else queue.Queue()
        self.started = False
        self.failed = None
        self.dropped = 0
        self.t = threading.Thread(target=self.run, daemon=True)
        self.t.start()

    def run(self):
        try:
            with open(self.path, "wb") as f:
                while True:
                    b = self.q.get()
                    if b is None:
                        return
                    f.write(b)
                    f.flush()
        except OSError as e:                # BrokenPipeError included
            self.failed = e

    def _put(self, b):
        while True:
            try:
                self.q.put_nowait(b)
                return
            except queue.Full:
                try:
                    self.q.get_nowait()
                except queue.Empty:
                    continue
                self.dropped += 1
                if self.dropped == 1:
                    log("%s output isn't being read: dropping the oldest segments" % self.name)

    def put(self, b):
        if self.failed is not None:
            return
        if not self.drop:
            self.q.put(b)
            return
        if self.dropped and not self.q.full():
            log("%s output is being read again (%d segment(s) dropped)" % (self.name, self.dropped))
            self.dropped = 0
        self._put(b)

    def close(self):
        if self.drop:
            self._put(None)
        else:
            self.q.put(None)


class StartGate:
    """All tracks begin at the same DASH segment number so audio and video line up."""
    def __init__(self):
        self.tracks, self.first, self.start = [], {}, None
        self.created = time.time()

    def seen(self, track, toi):
        if self.start is None:
            self.first.setdefault(track, toi)
            if len(self.first) == len(self.tracks):
                self.open()
        return self.start

    def open(self):
        self.start = max(self.first.values())
        log("starting all tracks at segment %d" % self.start)
        # the tracks already hold this segment: send it now rather than when
        # their next segment arrives (~2 s later)
        for t in self.tracks:
            t.drain()

    def missing(self):
        return [t for t in self.tracks if t not in self.first]

    def drop_missing(self):
        """Go on with the tracks that have delivered a segment."""
        gone = self.missing()
        self.tracks = [t for t in self.tracks if t in self.first]
        self.open()
        return gone


class Track:
    def __init__(self, tsi, info, sink, gate=None):
        self.gate = gate
        if gate is not None:
            gate.tracks.append(self)
        self.tsi, self.info, self.sink = tsi, info, sink
        self.init_toi = info.get("init_toi", INIT_TOI)
        self.init = None
        self.started = False
        self.last = -1
        self.pending = {}
        self.segs = 0
        self.delivered_at = None            # time of the last media segment sent to the sink

    def is_init(self, toi):
        return toi == self.init_toi or toi == INIT_TOI

    def on_object(self, toi, data):
        if self.is_init(toi):
            if self.init is None:
                self.init = data
            return
        if self.init is None:
            return
        if toi <= self.last:
            if not (self.started and toi < self.last - RESTART_GAP):
                return                              # old or repeated segment
            # far behind: the station restarted its segment numbering
            log("track %s: segment numbering restarted (%d after %d)" % (self.info.get("type"), toi, self.last))
            self.pending.clear()
            self.last = toi - 1
        self.pending[toi] = data
        if self.gate is not None and self.gate.seen(self, toi) is None:
            return                              # hold until every track has a segment
        self.drain()

    def drain(self):
        if not self.started:
            if self.init is None or not self.pending:
                return
            if self.gate is not None:
                start = self.gate.start
                if start is None:
                    return
                for k in [k for k in self.pending if k < start]:
                    del self.pending[k]
                if not self.pending:
                    return
                self.last = start - 1
            else:
                self.last = min(self.pending) - 1
            self.sink.put(self.init)
            self.started = True
        # emit in order; tolerate a lost segment after it is 2 behind
        while self.pending:
            nxt = min(self.pending)
            if nxt == self.last + 1 or len(self.pending) > 2:
                if nxt != self.last + 1:
                    log("track %s: segment(s) %d..%d lost" % (self.info.get("type"), self.last + 1, nxt - 1))
                data = self.pending.pop(nxt)
                self.sink.put(data)
                self.last = nxt
                self.segs += 1
                self.delivered_at = time.time()
                if self.segs == 1:
                    log("first %s segment delivered (%d bytes)" % (self.info.get("type"), len(data)))
            else:
                break


def announce_audio(tr, auds, chosen):
    """One machine-readable line for the app: the service's real audio tracks."""
    items = [{"tsi": k, "lang": tr[k].get("lang") or "", "role": tr[k].get("role") or "",
              "codecs": tr[k].get("codecs") or "", "selected": k == chosen} for k in auds]
    print("AUDIO: " + json.dumps(items), file=sys.stderr, flush=True)


# ------------------------------------------------------------------ SLS address cache
CACHE_FILE = os.path.join(os.environ.get("HDTVMATE_DATA") or os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                          "slt-cache.json")
CACHE_FIELDS = ("chan", "name", "id", "ip", "port", "proto", "drm")


def _read_cache():
    try:
        with open(CACHE_FILE) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def load_cached(key):
    if not key:
        return None
    s = _read_cache().get(key)
    if not isinstance(s, dict) or not all(k in s for k in CACHE_FIELDS):
        return None
    return s


def save_cached(key, service):
    if not key:
        return
    entry = {k: service[k] for k in CACHE_FIELDS}
    d = _read_cache()
    if d.get(key) == entry:
        return
    d[key] = entry
    try:
        tmp = CACHE_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(d, f, indent=1)
        os.replace(tmp, CACHE_FILE)
    except OSError as e:
        log("couldn't save the SLS cache: %s" % e)


# ------------------------------------------------------------------ main
def audio_decoder_ok(codecs):
    """Can the player's ffmpeg decode this (non-AC-4) DASH audio codec?"""
    base = (codecs or "").split(".")[0].lower()
    if not base:
        return True                         # not declared: let ffmpeg find out
    name = DECODERS.get(base)
    if not name:
        return False
    try:
        dec = subprocess.run(["ffmpeg", "-hide_banner", "-decoders"], capture_output=True, text=True).stdout
    except FileNotFoundError:
        return False
    return bool(re.search(r"^\s*A\S*\s+%s\s" % re.escape(name), dec, re.M))


class Fatal(Exception):
    """Stop with a message and a nonzero exit code."""
    def __init__(self, msg, code=1):
        Exception.__init__(self, msg)
        self.code = code


def is_sls(obj):
    """Does this TSI 0 object look like the SLS (multipart USBD/S-TSID/MPD, or a bare
    S-TSID)? A gzip-compressed one is taken as a candidate too: parse_sls unzips it."""
    return obj[:2] == b"\x1f\x8b" or b"S-TSID" in obj or b"multipart" in obj[:400]


def track_ids(tr):
    """What the receiver is tuned to in a track list: each track's TSI and init TOI."""
    return {k: v.get("init_toi") for k, v in tr.items()}


def describe_ids(ids):
    return ", ".join("tsi %d init %d" % (k, v) for k, v in sorted(ids.items())) or "none"


def watchdog(house, main_ident):
    """Live input can stop altogether (no signal): the main loop then waits in a read
    and never gets to its housekeeping. Poke it with SIGALRM once a second while that
    lasts, so its handler can still run the stall check."""
    while house["on"]:
        time.sleep(1)
        if house["on"] and time.time() - house["t"] > 1:
            try:
                signal.pthread_kill(main_ident, signal.SIGALRM)
            except (OSError, ValueError):
                return


# ------------------------------------------------------------------ captions (IMSC1 / TTML)
TS_WRAP = 2 ** 33 / 90000.0         # MPEG-TS timestamps wrap every ~26.5 h


def ttml_time(v):
    """'321:53:10.435', '00:00:05:12' (frames, taken as 30 fps) or '12.5s' -> seconds."""
    if not v:
        return None
    v = v.strip()
    try:
        if v.endswith("ms"):
            return float(v[:-2]) / 1000
        if v.endswith("s"):
            return float(v[:-1])
        parts = v.split(":")
        if len(parts) == 4:
            h, m, sec, fr = parts
            return int(h) * 3600 + int(m) * 60 + float(sec) + float(fr) / 30
        if len(parts) == 3:
            h, m, sec = parts
            return int(h) * 3600 + int(m) * 60 + float(sec)
    except ValueError:
        return None
    return None


PERCENT_PAIR = re.compile(r"\s*(-?[\d.]+)%\s+(-?[\d.]+)%")


def ttml_regions(doc):
    """{region id: (edge, y)}: where each region puts its text. edge "top": the text hangs
    from y; "bottom": it sits on y. y is a fraction of the picture's height."""
    out = {}
    for m in re.finditer(r"<region\b([^>]*)>", doc):
        a = m.group(1)
        rid = attr(a, "xml:id")
        if not rid:
            continue
        o = PERCENT_PAIR.match(attr(a, "tts:origin") or "")
        e = PERCENT_PAIR.match(attr(a, "tts:extent") or "")
        top = float(o.group(2)) / 100 if o else 0.1
        height = float(e.group(2)) / 100 if e else 0.8
        align = attr(a, "tts:displayAlign") or "before"
        if align == "after":
            out[rid] = ("bottom", top + height)
        elif align == "center":
            mid = top + height / 2
            out[rid] = ("top", mid) if mid < 0.5 else ("bottom", mid)
        else:
            out[rid] = ("top", top)
    return out


def ttml_captions(doc):
    """[(begin, end, text, (edge, y))] from a TTML document (IMSC1 text profile); the
    placement is the one from ttml_regions, bottom of the safe area if there's none."""
    out = []
    regions = ttml_regions(doc)
    m = re.search(r"<(?:body|div)\b[^>]*\bregion=\"([^\"]*)\"", doc)
    default = m.group(1) if m else None
    for m in re.finditer(r"<p\b([^>]*)>(.*?)</p>", doc, re.S):
        attrs, body = m.group(1), m.group(2)
        b, e = ttml_time(attr(attrs, "begin")), ttml_time(attr(attrs, "end"))
        if b is None or e is None or e <= b:
            continue
        body = re.sub(r"<br\s*/?>", "\n", body)
        text = re.sub(r"<[^>]+>", "", body)
        text = (text.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", '"')
                    .replace("&apos;", "'").replace("&#39;", "'").replace("&amp;", "&"))
        lines = [" ".join(l.split()) for l in text.split("\n")]
        text = "\n".join(l for l in lines if l)
        if text:
            rid = attr(attrs, "region") or default
            place = regions.get(rid) or (("top", 0.1) if rid and "top" in rid.lower() else ("bottom", 0.9))
            out.append((b, e, text, place))
    return out


class CaptionTrack:
    """The service's caption track (IMSC1 TTML in fMP4 segments). Each caption is printed
    once as `CAPTION: {"start", "end", "text", "region", "y"}` (region "top" or "bottom",
    see ttml_regions), with times on the same clock as
    the video in the MPEG-TS the app plays (seconds, wrapped like TS timestamps), so the
    app can show it in sync with the picture, also when paused or rewound."""
    def __init__(self, tsi, info, wrap):
        self.tsi, self.info, self.wrap = tsi, info, wrap
        self.init_toi = info.get("init_toi", INIT_TOI)
        self.init, self.started, self.last, self.segs, self.delivered_at = b"", False, -1, 0, None
        self.seen = []                     # recent (start, text), to skip repeats

    def is_init(self, toi):
        return toi == self.init_toi or toi == INIT_TOI

    def on_object(self, toi, data):
        if self.is_init(toi):
            return
        self.segs += 1
        for chunk in re.findall(rb"<tt\b.*?</tt>", data, re.S):
            for b, e, text, (edge, y) in ttml_captions(chunk.decode("utf-8", "replace")):
                key = (round(b, 2), text)
                if key in self.seen:
                    continue
                self.seen.append(key)
                del self.seen[:-200]
                if self.wrap:
                    shift = b - (b % TS_WRAP)
                    b, e = b - shift, e - shift
                print("CAPTION: " + json.dumps({"start": round(b, 3), "end": round(e, 3), "text": text,
                                                "region": edge, "y": round(y, 4)}), file=sys.stderr, flush=True)


def stall_reason(now, tracks, gate, tracks_at):
    """Why the live stream counts as stalled, or None. Every track that is playing must
    deliver a segment within STALL_TIMEOUT s: of getting the track list at first
    (the start gate gives up on a missing track after GATE_TIMEOUT), then of its last one."""
    if tracks_at is None or not tracks:
        return None
    for t in (gate.tracks if gate is not None else tracks.values()):
        kind = t.info.get("type") or "tsi %d" % t.tsi
        if t.delivered_at is None:
            if now - tracks_at > STALL_TIMEOUT:
                return "no %s segment %d s after the track list%s" % (
                    kind, STALL_TIMEOUT, "" if t.init is not None else " (its init segment never arrived)")
        elif now - t.delivered_at > STALL_TIMEOUT:
            return "no %s segment for %d s (last was segment %d)" % (kind, STALL_TIMEOUT, t.last)
    return None


class Pipeline:
    """--play: FIFOs + the muxer (and the AC-4 decoder when it is a separate ffmpeg)."""
    def __init__(self, args, target, tr, ac4_dec, live):
        self.args, self.target, self.tr, self.ac4_dec, self.live = args, target, tr, ac4_dec, live
        self.tmp = tempfile.mkdtemp(prefix="atsc3")
        self.ff = self.dec = self.viewer = None
        self.sinks = {}
        self.gen = 0

    def start(self, video, audio):
        """Start the muxer for these tracks; returns {tsi: Sink}."""
        args, tr = self.args, self.tr
        sfx = "" if not self.gen else str(self.gen)
        self.gen += 1
        vpath, apath = os.path.join(self.tmp, "v%s.mp4" % sfx), os.path.join(self.tmp, "a%s.mp4" % sfx)
        acodec = audio_codec_args() if audio is not None else []
        # MPEG-TS when the audio is AAC: the app records the exact stream it plays, and
        # TS can be joined mid-stream (NUT can't). PCM audio needs NUT.
        mux_fmt = "nut" if "pcm_s16le" in acodec and audio is not None else "mpegts"
        side = audio is not None and self.ac4_dec and self.ac4_dec != "ffmpeg"
        cmd = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-copyts"]
        if video is not None:
            os.mkfifo(vpath)
            cmd += ["-i", vpath]
        if audio is not None:
            os.mkfifo(apath)
            if side:
                # AC-4 -> PCM (timestamps kept) in the side build, then muxed with the video
                ppath = os.path.join(self.tmp, "pcm%s.nut" % sfx)
                os.mkfifo(ppath)
                acmd = [self.ac4_dec, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-copyts", "-i", apath,
                        "-vn", "-af", AUDIO_FILTER, "-c:a", "pcm_s16le", "-f", "nut", ppath]
                self.dec = subprocess.Popen(acmd, stdin=subprocess.DEVNULL)
                cmd += ["-i", ppath]
            else:
                cmd += ["-copyts", "-i", apath]
        afilt = [] if side else ["-af", AUDIO_FILTER]
        if video is not None and audio is not None:
            cmd += ["-map", "0:v", "-map", "1:a", "-c:v", "copy"] + afilt + acodec
        elif video is not None:
            cmd += ["-c", "copy"]
        else:
            cmd += ["-map", "0:a"] + afilt + acodec
        if args.mux_out:
            if mux_fmt == "mpegts":
                # keep the broadcast's own timestamps (no 1.4 s mux delay): captions are timed on them
                cmd += ["-mpegts_copyts", "1"]
            cmd += ["-f", mux_fmt, "-y", args.mux_out]
            log("starting muxer: " + " ".join(cmd))
            self.ff = subprocess.Popen(cmd, stdin=subprocess.DEVNULL)
        else:
            cmd += ["-f", "nut", "-"]
            log("starting player: " + " ".join(cmd))
            self.ff = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
            self.viewer = subprocess.Popen(["ffplay", "-hide_banner", "-loglevel", "warning", "-window_title",
                                            "%s %s" % (self.target["chan"], self.target["name"]), "-"],
                                           stdin=self.ff.stdout)
            self.ff.stdout.close()
        self.sinks = {}
        if video is not None:
            self.sinks[video] = Sink(vpath, "video", self.live)
        if audio is not None:
            self.sinks[audio] = Sink(apath, "audio", self.live)
        return self.sinks

    def kill(self, viewer=True):
        for p in (self.ff, self.dec, self.viewer if viewer else None):
            if p is not None and p.poll() is None:
                try:
                    p.terminate()
                except OSError:
                    pass
        for p in (self.ff, self.dec):
            if p is not None:
                try:
                    p.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    p.kill()

    def restart(self, video, audio):
        """Nothing has reached the muxer yet (the start gate held it), so the
        output hasn't been opened: replace the muxer with one for these tracks."""
        old = self.sinks
        self.kill()
        self.ff = self.dec = self.viewer = None
        for s in old.values():
            s.close()
        return self.start(video, audio)

    def finish(self, normal):
        if normal and self.ff is not None:
            try:
                self.ff.wait(timeout=60)        # let it read what was sent, then tidy up
            except subprocess.TimeoutExpired:
                pass
        elif not normal:
            self.kill(viewer=False)
        shutil.rmtree(self.tmp, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("pcap", nargs="?", default="-", help="pcap file or - for stdin (default)")
    ap.add_argument("--list", action="store_true", help="print services and tracks, then exit")
    ap.add_argument("--service", help="virtual channel (13.1), serviceId, or name")
    ap.add_argument("--lang", default=None, help="audio language (en/eng, es/spa, ...); default: main role")
    ap.add_argument("--no-captions", action="store_true", help="don't read the caption track")
    ap.add_argument("--audio-tsi", type=int, default=None,
                    help="audio track by TSI (from the AUDIO: line); falls back to --lang, then the main track")
    ap.add_argument("--out", help="write <out>_video.mp4 / <out>_audio.mp4")
    ap.add_argument("--play", action="store_true", help="play with ffmpeg + ffplay")
    ap.add_argument("--no-audio", action="store_true", help="video only")
    ap.add_argument("--mux-out", help="with --play: write the muxed stream to this path (e.g. a FIFO) instead of ffplay")
    ap.add_argument("--rf", type=int, help="RF channel being received; enables the SLS address cache")
    ap.add_argument("--ac4-ffmpeg", default=os.environ.get("HDTVMATE_AC4") or os.path.expanduser("~/hdtvmate/ffmpeg-ac4/ffmpeg"),
                    help="ffmpeg build with an AC-4 decoder (default: ~/hdtvmate/ffmpeg-ac4/ffmpeg)")
    args = ap.parse_args()

    live = args.pcap == "-"
    src = sys.stdin.buffer if live else open(args.pcap, "rb")
    services, target, sls_seen, tracks = None, None, False, {}
    # Start on the SLS address remembered from the last tune of this channel instead
    # of waiting for the station's next service list; the SLT still checks it.
    cache_key = "%s/%s" % (args.rf, args.service) if args.rf and args.service and not args.list else None
    cached = load_cached(cache_key)
    if cached and cached.get("proto") == "1" and not cached.get("drm"):
        target = cached
        log("using cached SLS address %s:%d for %s" % (target["ip"], target["port"], args.service))
    objs = Objects()
    early = {}                              # tsi -> {toi: object} seen before the SLS
    sinks, pipe, gate = [], None, None
    video = audio = None
    t0 = time.time()
    next_tick, errors, in_setup = 0.0, 0, False
    tracks_at, track_list = None, None      # when the tracks were set up; their TSIs + init TOIs
    sls_done, sls_changed = set(), None     # SLS TOIs already checked; a changed track list seen once
    # live: the stall check (exit 3) also runs when no data arrives at all
    house = {"t": t0, "on": live}

    def on_alarm(signum, frame):
        if house["on"] and time.time() - house["t"] > 1:
            why = stall_reason(time.time(), tracks, gate, tracks_at)
            if why:
                house["on"] = False
                raise Fatal("stalled: " + why, EXIT_STALLED)
    if live:
        signal.signal(signal.SIGALRM, on_alarm)
        threading.Thread(target=watchdog, args=(house, threading.current_thread().ident), daemon=True).start()

    try:
        for ip, port, payload in pcap_packets(src):
            try:
                # 1) LLS -> SLT
                if services is None and ip == LLS_ADDR and port == LLS_PORT:
                    xml = parse_lls(payload)
                    if xml:
                        services = parse_slt(xml)
                        log("SLT: %d services" % len(services))
                        for s in services:
                            log("  %-6s %-10s id=%-6s %s%s" % (s["chan"], s["name"], s["id"],
                                {"1": "ROUTE", "2": "MMTP"}.get(s["proto"], "?"), "  [DRM]" if s["drm"] else ""))
                        if args.service:
                            found = None
                            for s in services:
                                if args.service in (s["chan"], s["id"], s["name"]):
                                    found = s
                            if not found:
                                sys.exit("service %r not found" % args.service)
                            if found["drm"]:
                                sys.exit("%s is DRM-protected; pick a clear service" % found["name"])
                            if found["proto"] != "1":
                                sys.exit("%s uses MMTP (not supported yet)" % found["name"])
                            moved = target is not None and (target["ip"], target["port"]) != (found["ip"], found["port"])
                            if moved and sls_seen:
                                save_cached(cache_key, found)
                                sys.exit("%s moved to %s:%d since the last tune; pick the channel again"
                                         % (found["name"], found["ip"], found["port"]))
                            if target is None or moved:
                                log("selected %s %s, SLS at %s:%d" % (found["chan"], found["name"], found["ip"], found["port"]))
                            else:
                                log("SLT confirms the cached SLS address")
                            target = found
                            save_cached(cache_key, found)
                        elif not args.list:
                            sys.exit("give --service (or --list)")
                    continue
                if args.list and services is not None and not args.service:
                    # also show tracks of every clear service? keep it short: done
                    return
                if target is not None and ip == target["ip"] and port == target["port"]:
                    lct = parse_lct(payload)
                else:
                    lct = None
                if lct:
                    tsi, toi, cp, length, start, data = lct

                    # 2) SLS on TSI 0
                    if tsi == 0:
                        if toi in sls_done:
                            continue                # this version was checked already
                        obj = objs.feed((0, toi), length, start, data)
                        if obj is None:
                            continue
                        if sls_seen:
                            sls_done.add(toi)
                        if not is_sls(obj):
                            continue
                        parts = parse_sls(obj)
                        tr = build_tracks(parts)
                        if not tr:
                            continue
                        if sls_seen:
                            # a new version of the SLS: if the tracks moved to other TSIs or
                            # init TOIs, what we receive no longer matches; the app retunes.
                            # A changed list is acted on when the next copy confirms it.
                            ids = track_ids(tr)
                            if ids != track_list:
                                if ids != sls_changed:
                                    sls_changed = ids
                                    sls_done.discard(toi)
                                    continue
                                raise Fatal("signalling changed: tracks were %s, now %s"
                                            % (describe_ids(track_list), describe_ids(ids)), EXIT_SIGNALLING)
                            continue
                        sls_seen = in_setup = True
                        sls_done.add(toi)
                        track_list = track_ids(tr)
                        log("tracks:")
                        for k, v in sorted(tr.items()):
                            log("  tsi %-3d %-9s %-5s %-18s %s" % (k, v.get("type"), v.get("lang", ""), v.get("codecs", ""), v.get("role", "")))
                        if args.list:
                            return
                        video = next((k for k, v in sorted(tr.items()) if v.get("type") == "video"), None)
                        auds = [k for k, v in sorted(tr.items()) if v.get("type") == "audio"]
                        audio = None
                        if auds and not args.no_audio:
                            if args.audio_tsi in auds:
                                audio = args.audio_tsi
                            if audio is None and args.lang:
                                audio = next((k for k in auds if lang_match(tr[k].get("lang"), args.lang)), None)
                            if audio is None:
                                audio = next((k for k in auds if tr[k].get("role") == "main"), auds[0])

                        ac4_dec = None
                        acodecs = tr[audio].get("codecs", "") if audio is not None else ""
                        if args.play and audio is not None and acodecs.startswith("ac-4"):
                            try:
                                dec = subprocess.run(["ffmpeg", "-hide_banner", "-decoders"], capture_output=True, text=True).stdout
                            except FileNotFoundError:
                                dec = ""
                            if re.search(r"\bac4\b", dec):
                                ac4_dec = "ffmpeg"                       # system ffmpeg can do it
                            elif os.access(args.ac4_ffmpeg, os.X_OK):
                                ac4_dec = args.ac4_ffmpeg                # side-built AC-4 ffmpeg
                                log("AC-4 audio via " + ac4_dec)
                            else:
                                log("no AC-4 decoder found (system ffmpeg or %s) -> video only" % args.ac4_ffmpeg)
                                audio = None
                        elif args.play and audio is not None and not audio_decoder_ok(acodecs):
                            log("audio codec %s can't be decoded here -> video only" % acodecs)
                            audio = None

                        announce_audio(tr, auds, audio)
                        if args.play:
                            pipe = Pipeline(args, target, tr, ac4_dec, live)
                            psinks = pipe.start(video, audio)
                            vsink, asink = psinks.get(video), psinks.get(audio)
                        else:
                            base = args.out or ("atsc3_" + target["chan"].replace(".", "_"))
                            vpath, apath = base + "_video.mp4", base + "_audio.mp4"
                            log("writing %s%s" % (vpath, (" and " + apath) if audio is not None else ""))
                            vsink = Sink(vpath, "video") if video is not None else None
                            asink = Sink(apath, "audio") if audio is not None else None
                        gate = StartGate()
                        if video is not None:
                            tracks[video] = Track(video, tr[video], vsink, gate)
                            sinks.append(vsink)
                        if audio is not None:
                            tracks[audio] = Track(audio, tr[audio], asink, gate)
                            sinks.append(asink)
                        subs = [k for k, v in sorted(tr.items()) if v.get("type") in ("subtitles", "text")
                                and v.get("codecs", "").startswith("stpp")]
                        if subs and args.play and args.mux_out and not args.no_captions:
                            cap = next((k for k in subs if lang_match(tr[k].get("lang"), "eng")), subs[0])
                            tracks[cap] = CaptionTrack(cap, tr[cap], wrap=True)
                            log("captions from tsi %d (%s)" % (cap, tr[cap].get("lang", "")))
                        in_setup = False
                        tracks_at = time.time()
                        for k, t in tracks.items():
                            held = early.get(k, {})
                            for toi_ in [x for x in held if t.is_init(x)]:          # init first
                                t.on_object(toi_, held[toi_])
                            for toi_ in sorted(x for x in held if not t.is_init(x)):
                                t.on_object(toi_, held[toi_])
                        if early:
                            log("replayed %d object(s) received before the track list"
                                % sum(len(v) for k, v in early.items() if k in tracks))
                        early.clear()
                        continue

                    # 3) media
                    t = tracks.get(tsi)
                    if t is None:
                        if not sls_seen:
                            # The track list (SLS) can arrive a second or more after the media
                            # starts flowing: keep the newest complete objects so playback can
                            # start from them instead of waiting for the next segment.
                            obj = objs.feed((tsi, toi), length, start, data)
                            if obj is not None:
                                keep = early.setdefault(tsi, {})
                                keep[toi] = obj
                                # init TOIs sit at the top of the range (0xFFFFFFxx); keep them
                                media = sorted(k for k in keep if k < 0xFFFFFF00)
                                for k in media[:-EARLY_KEEP]:
                                    del keep[k]
                    else:
                        obj = objs.feed((tsi, toi), length, start, data)
                        if obj is not None:
                            t.on_object(toi, obj)
                            if t.info.get("type") == "video" and t.segs and t.segs % 5 == 0 and t.segs != getattr(t, "_rep", 0):
                                t._rep = t.segs
                                log("%d video segments (%.0f s of video) after %.0f s" % (t.segs, t.segs * 2.002, time.time() - t0))
            except (KeyboardInterrupt, BrokenPipeError, SystemExit, Fatal):
                raise
            except Exception as e:
                if in_setup:
                    raise
                errors += 1
                if errors <= 5 or errors % 100 == 0:
                    log("skipped a damaged packet (%d so far): %s: %s" % (errors, type(e).__name__, e))

            # housekeeping, a few times a second
            now = time.time()
            if now < next_tick:
                continue
            next_tick = now + 0.25
            house["t"] = now
            objs.evict(now, tracks)
            if live:
                why = stall_reason(now, tracks, gate, tracks_at)
                if why:
                    raise Fatal("stalled: " + why, EXIT_STALLED)
            if gate is not None and gate.start is None and gate.first and now - gate.created > GATE_TIMEOUT:
                for m in gate.missing():
                    log("no %s segment from tsi %d after %d s%s -> starting without it"
                        % (m.info.get("type"), m.tsi, GATE_TIMEOUT, "" if m.init else " (its init segment never arrived)"))
                if pipe is not None:
                    gone = set(m.tsi for m in gate.missing())
                    for k in gone:
                        del tracks[k]
                    video = None if video in gone else video
                    audio = None if audio in gone else audio
                    psinks = pipe.restart(video, audio)
                    for k, t in tracks.items():
                        t.sink = psinks[k]
                    sinks[:] = list(psinks.values())
                gate.drop_missing()
            if pipe is not None:
                if pipe.ff.poll() is not None:
                    if any(s.failed for s in sinks):
                        raise Fatal("player closed the stream")
                    log("player exited")
                    break
                if pipe.dec is not None and pipe.dec.poll() is not None:
                    raise Fatal("AC-4 decoder stopped (code %d)" % pipe.dec.returncode)
            for s in sinks:
                if s.failed is not None:
                    raise Fatal("player closed the stream" if pipe is not None
                                else "couldn't write %s: %s" % (s.path, s.failed))
    finally:
        house["on"] = False                 # no stall check during the cleanup
        normal = sys.exc_info()[0] is None
        for s in sinks:
            s.close()
        for s in sinks:
            s.t.join(timeout=5 if normal else 0.5)
        if pipe is not None:
            pipe.finish(normal)

    if services is None:
        log("no SLT seen (is this an ATSC 3.0 capture?)")
    elif target and not sls_seen:
        log("no SLS seen for the service")
    for t in tracks.values():
        log("%s: %d segments" % (t.info.get("type"), t.segs))
    if errors:
        log("%d damaged packet(s) skipped" % errors)


if __name__ == "__main__":
    try:
        main()
    except Fatal as e:
        log(str(e))
        sys.exit(e.code)
    except (KeyboardInterrupt, BrokenPipeError):
        pass
