#!/usr/bin/env python3
"""Independent Python model of Labelwright's byte-level protocol logic.

Two jobs:
  1. Self-check against the expectations in the upstream supvan-cups test
     suite (transcribed by hand from its Rust #[test] functions).
  2. Write Tests/LabelKitTests/Fixtures/vectors.json, which the Swift test
     suite compares its own output against byte for byte.

Run:  python3 -I scripts/reference.py
"""
import hashlib, json, os, sys

# ---------- framing ----------

def checksum16(bs):
    return sum(bs) & 0xFFFF

def le16(v):
    return [v & 0xFF, (v >> 8) & 0xFF]

def command(cmd, p1, p2=0):
    p = [0] * 16
    p[0], p[1] = 0x7E, 0x5A
    p[2:4] = le16(12)
    p[4], p[5], p[6], p[7] = 0x10, 0x01, 0xAA, cmd
    p[11] = 0x01
    p[12:14] = le16(p1)
    p[14:16] = le16(p2)
    p[8:10] = le16(checksum16(p[10:]))
    return p

def usb_command(cmd, p1, p2=None):
    f = [0xC0, 0x40, (p1 >> 8) & 0xFF, p1 & 0xFF, cmd, 0x00, 0x08, 0x00]
    if p2 is not None:
        f += [(p2 >> 8) & 0xFF, p2 & 0xFF]
    return f

def data_frames(payload):
    chunks = [payload[i:i + 500] for i in range(0, len(payload), 500)]
    total = len(chunks)
    assert total <= 255
    frames = []
    for i, c in enumerate(chunks):
        pkt = [0] * 506
        pkt[0], pkt[1], pkt[4], pkt[5] = 0xAA, 0xBB, i, total
        pkt[6:6 + len(c)] = c
        pkt[2:4] = le16(checksum16(pkt[4:]))
        fr = [0x7E, 0x5A] + le16(508) + [0x10, 0x02] + pkt
        assert len(fr) == 512
        frames.append(fr)
    return frames

# ---------- print buffers ----------

MAX_DATA, BUF, HDR = 4074, 4096, 14

def build_buffer(img, bpl, cols, page_st, page_end, mt, mb, black, red):
    b = [0] * BUF
    b0 = (0x02 if page_st else 0) | ((0x04 | 0x08) if page_end else 0)
    b1 = ((min(black, 15) & 0x0F) << 2) | (1 << 6)
    b[2], b[3] = b0, b1
    b[4:6] = le16(cols)
    b[6] = bpl
    b[8:10] = le16(min(max(mt, 1), 900))
    b[10:12] = le16(min(max(mb, 1), 900))
    b[12] = min(red, 15)
    n = min(len(img), BUF - HDR)
    b[HDR:HDR + n] = img[:n]
    data_end = min(cols * bpl + HDR, BUF)
    s = sum(b[2:HDR]) + sum(b[i] for i in range(255, data_end, 256))
    b[0:2] = le16(s & 0xFFFF)
    return b

def split(data, bpl, total_cols, mt, mb, black=4, red=4):
    max_cols = MAX_DATA // bpl
    printable = max(0, total_cols - mt - mb)
    chunks, col = [], 0
    while col < printable:
        n = min(max_cols, printable - col)
        chunks.append((col, n)); col += n
    out = []
    for i, (s, n) in enumerate(chunks):
        a = (mt + s) * bpl
        e = min(a + n * bpl, len(data))
        out.append(build_buffer(data[a:e] if a < e else [], bpl, n, i == 0,
                                i == len(chunks) - 1, mt, mb, black, red))
    return out

# ---------- raster ----------

def rev(b):
    return int(f"{b:08b}"[::-1], 2)

def column_major(bits, w, h):
    bpl = (w + 7) // 8
    tail = 0xFF if w % 8 == 0 else (1 << (w % 8)) - 1
    out = [0] * (bpl * h)
    for y in range(h):
        for x in range(bpl):
            out[y * bpl + x] = rev(bits[y * bpl + x])
        out[y * bpl + bpl - 1] &= tail
    return out, h, bpl

def centered(data, cols, in_bpl, width, head):
    bpl = head // 8
    usable = bpl * 8
    off = (usable - width) // 2
    out = [0] * (cols * bpl)
    for c in range(cols):
        for d in range(usable):
            s = d - off
            if s < 0 or s >= width:
                continue
            i = c * in_bpl + s // 8
            if i < len(data) and (data[i] >> (s % 8)) & 1:
                out[c * bpl + d // 8] |= 1 << (d % 8)
    return out, cols, bpl

def test_bitmap(w, h):
    """Deterministic pattern the Swift tests regenerate identically."""
    bpr = (w + 7) // 8
    bits = [0] * (bpr * h)
    for y in range(h):
        for x in range(w):
            if (x * 7 + y * 13) % 11 == 0 or x < 2 or y < 2 or x == w - 1:
                bits[y * bpr + x // 8] |= 0x80 >> (x % 8)
    return bits

# ---------- speed ----------

STEPS = [(3000, 10), (2800, 15), (2500, 20), (2000, 25), (1500, 40), (1000, 45), (500, 55)]

def calc_speed(n):
    return next((s for t, s in STEPS if n > t), 60)

def fastest_at_most(v):
    for s in [60] + [s for _, s in reversed(STEPS)]:
        if s <= v:
            return s
    return 5

# ---------- self-check against upstream Rust tests ----------

def selfcheck():
    p = command(0x12, 0)
    assert p[:8] == [0x7E, 0x5A, 0x0C, 0, 0x10, 0x01, 0xAA, 0x12] and p[8:10] == [1, 0]
    assert p[10:16] == [0, 1, 0, 0, 0, 0]
    p = command(0x11, 0x1234)
    assert p[12:14] == [0x34, 0x12] and p[8:10] == le16(checksum16(p[10:16]))
    p = command(0x5C, 512, 3)
    assert p[12:16] == [0x00, 0x02, 0x03, 0x00]
    f = usb_command(0x12, 0)
    assert f[0:2] == [0xC0, 0x40] and f[4:8] == [0x12, 0, 0x08, 0]
    fr = data_frames([0x42] * 1100)
    assert len(fr) == 3 and [x[10] for x in fr] == [0, 1, 2] and fr[0][11] == 3
    assert fr[0][2:6] == [0xFC, 0x01, 0x10, 0x02]
    last = data_frames([0xAB] * 503)[1]
    assert last[12:15] == [0xAB] * 3 and last[15:] == [0] * 497
    # page reg bits: defaults 0x00/0x50, first+last 0x0E/0x50
    b = build_buffer([0] * (84 * 48), 48, 84, True, True, 8, 8, 4, 4)
    assert b[2:4] == [0x0E, 0x50] and b[6] == 48 and b[4:6] == [84, 0] and b[8] == 8 and b[12] == 4
    assert build_buffer([], 48, 1, False, False, 8, 8, 4, 4)[2:4] == [0x00, 0x50]
    b = build_buffer([0] * (84 * 48), 48, 84, True, True, 8, 8, 3, 12)
    assert b[12] == 12 and (b[3] >> 2) & 0xF == 3
    assert len(split([0] * (240 * 48), 48, 240, 8, 8)) == 3
    bufs = split([0] * (400 * 48), 48, 216, 8, 8)  # 200 printable cols
    assert len(bufs) == 3 and bufs[2][4] == 32
    # full bleed 48x80mm: 640 cols -> 8 buffers
    bufs = split([0xFF] * (48 * 640), 48, 640, 0, 0)
    assert len(bufs) == 8 and sum(x[4] | x[5] << 8 for x in bufs) == 640
    # speed tables
    for n, s in [(4000, 10), (3001, 10), (3000, 15), (2801, 15), (2800, 20), (2500, 25),
                 (2000, 40), (1500, 45), (1000, 55), (500, 60), (100, 60), (0, 60)]:
        assert calc_speed(n) == s, (n, s)
    for v, s in [(100.0, 60), (59.9, 55), (24.4, 20), (10.0, 10), (9.0, 5), (1.0, 5)]:
        assert fastest_at_most(v) == s
    print("reference model agrees with upstream test expectations")

# ---------- fixtures ----------

def hx(bs):
    return bytes(bs).hex()

def sha(bs):
    return hashlib.sha256(bytes(bs)).hexdigest()

def fixtures():
    v = {"commands": [], "usb_commands": [], "data_frames": [], "buffers": [], "canvas": []}
    for cmd, a, b in [(0x12, 0, 0), (0x11, 0, 0), (0x30, 0, 0), (0x13, 0, 0),
                      (0x5C, 512, 7), (0x10, 1234, 20), (0x11, 0x1234, 0xBEEF)]:
        v["commands"].append({"cmd": cmd, "p1": a, "p2": b, "hex": hx(command(cmd, a, b))})
    for cmd, a, b in [(0x12, 0, None), (0x5C, 3000, None), (0x10, 1500, 60)]:
        v["usb_commands"].append({"cmd": cmd, "p1": a, "p2": b, "hex": hx(usb_command(cmd, a, b))})
    payload = [(i * 31 + 7) & 0xFF for i in range(1234)]
    v["data_frames"].append({"payload_formula": "(i*31+7)&255", "length": 1234,
                             "frames": [hx(f) for f in data_frames(payload)]})
    # Rendered label -> canvas -> buffers, for the two common sizes.
    for (wmm, hmm) in [(40, 30), (48, 70), (30, 15)]:
        w, h = wmm * 8, hmm * 8
        bits = test_bitmap(w, h)
        cm, cols, bpl = column_major(bits, w, h)
        can, cols, bpl = centered(cm, cols, bpl, w, 384)
        bufs = split(can, bpl, cols, 0, 0, 4, 4)
        v["canvas"].append({"width_mm": wmm, "height_mm": hmm, "sha256": sha(can),
                            "cols": cols, "bpl": bpl})
        v["buffers"].append({"width_mm": wmm, "height_mm": hmm, "density": 4,
                             "count": len(bufs), "sha256": [sha(b) for b in bufs],
                             "headers": [hx(b[:HDR]) for b in bufs]})
    return v

if __name__ == "__main__":
    selfcheck()
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Tests",
                       "LabelKitTests", "Fixtures", "vectors.json")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        json.dump(fixtures(), f, indent=1)
    print("wrote", os.path.normpath(out))
