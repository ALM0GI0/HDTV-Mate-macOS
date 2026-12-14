#!/usr/bin/env python3
"""
psip.py - ATSC 1.0 PSIP decoder (A/65): channel table (TVCT/CVCT), master guide
table (MGT), program guide events (EIT) and system time (STT).

    python3 tools/psip.py capture.ts          # print channels + guide as JSON
"""
import json, struct, sys, time

GPS_EPOCH = 315964800          # 1980-01-06 00:00:00 UTC as Unix time


def _crc_table():
    t = []
    for i in range(256):
        c = i << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) if c & 0x80000000 else (c << 1)
        t.append(c & 0xFFFFFFFF)
    return t


_CRC = _crc_table()


def crc_ok(sec):
    """MPEG-2 CRC32 (ISO 13818-1 Annex A) over a whole long-form section, CRC
    included, is 0. Short-form sections (no CRC) are accepted as they are."""
    if not sec[1] & 0x80:
        return True
    if len(sec) < 8:
        return False
    c = 0xFFFFFFFF
    tab = _CRC
    for b in sec:
        c = ((c << 8) & 0xFFFFFFFF) ^ tab[(c >> 24) ^ b]
    return c == 0


class Sections:
    """Reassemble MPEG-TS PSI sections for a set of PIDs.

    A continuity-counter break (a lost packet) drops the partial section rather
    than splicing unrelated bytes into it, and sections whose CRC32 doesn't match
    are dropped (`bad_crc` counts them)."""
    def __init__(self, pids):
        self.pids = set(pids)
        self.buf = {}
        self.cc = {}
        self.bad_crc = 0

    def add_pid(self, pid):
        self.pids.add(pid)

    def feed(self, ts):
        out = []
        for i in range(0, len(ts) - 187, 188):
            p = ts[i:i + 188]
            if p[0] != 0x47:
                continue
            pid = ((p[1] & 0x1F) << 8) | p[2]
            if pid not in self.pids or p[1] & 0x80:
                continue
            afc = (p[3] >> 4) & 3
            if not afc & 1:
                continue
            cc, last = p[3] & 0x0F, self.cc.get(pid)
            if cc == last:
                continue                                # duplicate packet
            self.cc[pid] = cc
            broken = last is not None and cc != (last + 1) & 0x0F
            if broken:
                self.buf.pop(pid, None)                 # lost packet(s): drop the partial section
            off = 4 + (1 + p[4] if afc & 2 else 0)
            pl = p[off:]
            if p[1] & 0x40:
                if not pl:
                    continue
                ptr = pl[0]
                if pid in self.buf:
                    out += self._drain(pid, self.buf[pid] + pl[1:1 + ptr], final=True)
                self.buf[pid] = pl[1 + ptr:]
            elif pid in self.buf:
                self.buf[pid] += pl
            else:
                continue
            out += self._drain(pid, self.buf.get(pid, b""))
        return out

    def _drain(self, pid, b, final=False):
        out = []
        while len(b) >= 3 and b[0] != 0xFF:
            slen = ((b[1] & 0x0F) << 8) | b[2]
            if len(b) < 3 + slen:
                break
            if crc_ok(b[:3 + slen]):
                out.append((pid, b[:3 + slen]))
            else:
                self.bad_crc += 1
            b = b[3 + slen:]
        if not final:
            self.buf[pid] = b if (b and b[0] != 0xFF) else b""
        return out


def mss(b):
    """multiple_string_structure -> first readable string (uncompressed only)."""
    try:
        n, o = b[0], 1
        for _ in range(n):
            nseg = b[o + 3]
            o += 4
            text = ""
            for _ in range(nseg):
                comp, mode, nb = b[o], b[o + 1], b[o + 2]
                data = b[o + 3:o + 3 + nb]
                o += 3 + nb
                if comp == 0 and mode == 0:
                    text += data.decode("latin-1")
                elif comp == 0 and mode == 0x3F:
                    text += data.decode("utf-16-be", "replace")
            if text.strip():
                return text.strip()
    except Exception:
        pass
    return ""


def parse_vct(s):
    out = []
    n, o = s[9], 10
    for _ in range(n):
        if o + 32 > len(s):
            break
        out.append({
            "name": s[o:o + 14].decode("utf-16-be", "replace").replace("\x00", "").strip(),
            "major": ((s[o + 14] & 0x0F) << 6) | (s[o + 15] >> 2),
            "minor": ((s[o + 15] & 0x03) << 8) | s[o + 16],
            "program": (s[o + 24] << 8) | s[o + 25],
            "hidden": bool(s[o + 26] & 0x10),
            "service_type": s[o + 27] & 0x3F,
            "source_id": (s[o + 28] << 8) | s[o + 29],
        })
        o += 32 + (((s[o + 30] & 0x03) << 8) | s[o + 31])
    return out


def parse_mgt(s):
    """-> {table_type: pid}"""
    out, n, o = {}, (s[9] << 8) | s[10], 11
    for _ in range(n):
        if o + 11 > len(s):
            break
        ttype = (s[o] << 8) | s[o + 1]
        pid = ((s[o + 2] & 0x1F) << 8) | s[o + 3]
        out[ttype] = pid
        o += 11 + (((s[o + 9] & 0x0F) << 8) | s[o + 10])
    return out


def parse_eit(s, gps_offset):
    source_id = (s[3] << 8) | s[4]
    n, o, ev = s[9], 10, []
    for _ in range(n):
        if o + 10 > len(s):
            break
        start = struct.unpack(">I", s[o + 2:o + 6])[0]
        length = ((s[o + 6] & 0x0F) << 16) | (s[o + 7] << 8) | s[o + 8]
        tlen = s[o + 9]
        title = mss(s[o + 10:o + 10 + tlen])
        o += 10 + tlen
        dlen = ((s[o] & 0x0F) << 8) | s[o + 1]
        o += 2 + dlen
        ev.append({"start": start + GPS_EPOCH - gps_offset, "dur": length, "title": title})
    return source_id, ev


def decode(ts):
    """Return (channels, events_by_source_id) from a TS capture."""
    secs = Sections([0x1FFB])
    vct, mgt, gps_offset, eit_raw = [], {}, 18, []
    pending = ts
    for _ in range(2):           # pass 1 finds MGT -> EIT PIDs; pass 2 reads EITs
        for pid, s in secs.feed(pending):
            try:
                tid = s[0]
                if pid == 0x1FFB and tid in (0xC8, 0xC9) and not vct:
                    vct = parse_vct(s)
                elif pid == 0x1FFB and tid == 0xC7 and not mgt:
                    mgt = parse_mgt(s)
                elif pid == 0x1FFB and tid == 0xCD:
                    gps_offset = s[13]
                elif tid == 0xCB:
                    eit_raw.append(s)
            except (IndexError, ValueError, struct.error):
                pass                                # damaged section: skip it
        eit_pids = [p for t, p in mgt.items() if 0x0100 <= t <= 0x017F]   # EIT-0 .. EIT-127
        if not eit_pids or eit_raw:
            break
        secs = Sections(eit_pids)
    events = {}
    for s in eit_raw:                       # in stream order: later sections are newer
        try:
            sid, ev = parse_eit(s, gps_offset)
        except (IndexError, ValueError, struct.error):
            continue
        byst = events.setdefault(sid, {})
        for e in ev:
            byst[e["start"]] = e            # an updated event replaces the older version
    return vct, {sid: sorted(byst.values(), key=lambda e: e["start"]) for sid, byst in events.items()}


if __name__ == "__main__":
    data = open(sys.argv[1], "rb").read()
    vct, events = decode(data)
    out = []
    for c in vct:
        out.append(dict(c, epg=events.get(c["source_id"], [])))
    json.dump(out, sys.stdout, indent=1)
    print()
