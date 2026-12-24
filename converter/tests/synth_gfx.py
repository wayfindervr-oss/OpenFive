"""Synthetic Scaleform/SWF movies for tests (no game data): a tiny SWF 8 writer
covering the tags the GTA V movies use."""

from __future__ import annotations

import struct


class Bits:
    def __init__(self) -> None:
        self.bits: list[int] = []

    def ub(self, v: int, n: int) -> "Bits":
        for i in range(n - 1, -1, -1):
            self.bits.append((v >> i) & 1)
        return self

    def sb(self, v: int, n: int) -> "Bits":
        return self.ub(v & ((1 << n) - 1), n)

    def bytes(self) -> bytes:
        b = self.bits + [0] * (-len(self.bits) % 8)
        return bytes(int("".join(map(str, b[i:i + 8])), 2) for i in range(0, len(b), 8))


def nbits_s(*vals: int) -> int:
    n = 1
    for v in vals:
        while not (-(1 << (n - 1)) <= v < (1 << (n - 1))):
            n += 1
    return n


def rect(x0: int, x1: int, y0: int, y1: int) -> bytes:
    n = nbits_s(x0, x1, y0, y1)
    return Bits().ub(n, 5).sb(x0, n).sb(x1, n).sb(y0, n).sb(y1, n).bytes()


def matrix(tx: int = 0, ty: int = 0, sx: float | None = None, sy: float | None = None) -> bytes:
    b = Bits()
    if sx is not None:
        a, d = int(sx * 65536), int(sy * 65536)
        n = nbits_s(a, d)
        b.ub(1, 1).ub(n, 5).sb(a, n).sb(d, n)
    else:
        b.ub(0, 1)
    b.ub(0, 1)
    n = nbits_s(tx, ty)
    b.ub(n, 5).sb(tx, n).sb(ty, n)
    return b.bytes()


def tag(code: int, body: bytes) -> bytes:
    if len(body) < 0x3F:
        return struct.pack("<H", code << 6 | len(body)) + body
    return struct.pack("<HI", code << 6 | 0x3F, len(body)) + body


def cstr(s: str) -> bytes:
    return s.encode() + b"\0"


def netstr(s: str) -> bytes:
    b = s.encode()
    return bytes([len(b)]) + b


def define_shape_rect(cid: int, w: int, h: int, rgb: tuple[int, int, int]) -> bytes:
    """DefineShape (v1): one solid fill, a w x h rectangle (twips) drawn with fill1."""
    body = struct.pack("<H", cid) + rect(0, w, 0, h)
    body += bytes([1, 0x00, *rgb])          # 1 fill style: solid rgb
    body += bytes([0])                        # 0 line styles
    b = Bits().ub(1, 4).ub(0, 4)             # NumFillBits 1, NumLineBits 0
    # style change: moveTo (0,0), fill1 = 1
    b.ub(0, 1).ub(0b00101, 5)
    n = nbits_s(0, 0)
    b.ub(n, 5).sb(0, n).sb(0, n)
    b.ub(1, 1)                                # fill1 index (1 bit)

    def line(dx: int, dy: int) -> None:
        nb = max(nbits_s(dx, dy), 2)
        b.ub(1, 1).ub(1, 1).ub(nb - 2, 4).ub(1, 1).sb(dx, nb).sb(dy, nb)

    line(w, 0)
    line(0, h)
    line(-w, 0)
    line(0, -h)
    b.ub(0, 1).ub(0, 5)                       # end
    return tag(2, body + b.bytes())


def place2(depth: int, cid: int | None = None, name: str | None = None, mtx: bytes | None = None,
           move: bool = False) -> bytes:
    f = 0
    body = b""
    if move:
        f |= 1
    if cid is not None:
        f |= 2
        body += struct.pack("<H", cid)
    if mtx is not None:
        f |= 4
        body += mtx
    if name is not None:
        f |= 0x20
        body += cstr(name)
    return tag(26, bytes([f]) + struct.pack("<H", depth) + body)


def actions(*acts: bytes) -> bytes:
    return b"".join(acts) + b"\0"


def act(code: int, payload: bytes = b"") -> bytes:
    if code < 0x80:
        return bytes([code])
    return bytes([code]) + struct.pack("<H", len(payload)) + payload


def push(*vals) -> bytes:
    out = b""
    for v in vals:
        if isinstance(v, str):
            out += b"\0" + cstr(v)
        elif isinstance(v, bool):
            out += bytes([5, int(v)])
        elif isinstance(v, int):
            out += bytes([7]) + struct.pack("<i", v)
        elif isinstance(v, float):
            d = struct.pack("<d", v)
            out += bytes([6]) + d[4:8] + d[0:4]
        elif v is None:
            out += bytes([2])
    return act(0x96, out)


def edit_text(cid: int, var: str, text: str, font_id: int, height: int) -> bytes:
    hi = 0x80 | 0x01                  # hasText, hasFont
    lo = 0x20                         # hasLayout
    body = struct.pack("<H", cid) + rect(0, 2000, 0, 400) + bytes([hi, lo])
    body += struct.pack("<HH", font_id, height)
    body += bytes([2]) + struct.pack("<HHHh", 20, 40, 0, 2)   # center, margins 1/2 px, leading
    body += cstr(var) + cstr(text)
    return tag(37, body)


def compacted_font(fid: int, name: str = "Test Sans") -> bytes:
    """DefineCompactedFont with one glyph ('A' = a 100 x 200 box contour) and one kerning pair."""
    font = cstr(name) + struct.pack("<HHhhhI", 0, 256, 220, 50, 10, 1)
    # glyph: si15 bbox, ui15 contours, contour: si15 x, si15 y, ui30 (edges << 1), edges
    def si15(v: int) -> bytes:
        return bytes([(v << 1) & 0xFF])     # small values only (|v| < 64)

    def ui15(v: int) -> bytes:
        return bytes([v << 1])

    def ui30(v: int) -> bytes:
        return bytes([v << 2])

    def edge(kind: int, *vals: int, w: int) -> bytes:
        v = kind
        sh = 4
        for x in vals:
            v |= (x & ((1 << w) - 1)) << sh
            sh += w
        return v.to_bytes((sh + 7) // 8, "little")

    glyph = si15(0) + si15(-40) + si15(20) + si15(0) + ui15(1)
    glyph += si15(0) + si15(0) + ui30(4 << 1)
    glyph += edge(0, 20, w=12)       # H12 +20
    glyph += edge(2, -40, w=12)      # V12 -40
    glyph += edge(0, -20, w=12)      # H12 -20
    glyph += edge(5, 0, 40, w=10)    # L10 (0, +40)
    head_len = len(font) + 4         # + glyph bytes length field
    info_off = head_len               # glyph data starts right after the length field
    font += struct.pack("<I", len(glyph)) + glyph
    font += struct.pack("<HhI", ord("A"), 24, info_off)
    font += bytes([1 << 2]) + struct.pack("<HHh", ord("A"), ord("A"), -3)
    return tag(1005, struct.pack("<H", fid) + font)


def external_image(cid: int, name: str, w: int, h: int) -> bytes:
    body = struct.pack("<HHHHH", cid, 0, 14, w, h) + netstr(name) + netstr(name + ".dds") + b"\0"
    return tag(1009, body)


def movie(tags: list[bytes], w: int = 256, h: int = 128, frames: int = 1, compressed: bool = False) -> bytes:
    import zlib
    body = rect(0, w * 20, 0, h * 20) + struct.pack("<HH", 30 << 8, frames) + b"".join(tags) + tag(0, b"")
    if compressed:
        return b"CFX\x08" + struct.pack("<I", len(body) + 8) + zlib.compress(body)
    return b"GFX\x08" + struct.pack("<I", len(body) + 8) + body


def sample_movie(compressed: bool = False) -> bytes:
    exporter = tag(1000, struct.pack("<HIH", 0x10A, 0, 14) + netstr("") + netstr("sample"))
    root_actions = actions(
        act(0x88, struct.pack("<H", 2) + cstr("total") + cstr("label")),
        push("total", 2, 3), act(0x0C), act(0x1D),                      # total = 2 * 3
        push("label", "hi"), act(0x1D),
        act(0x99, struct.pack("<h", 1)), act(0x07),                      # jump over a Stop
    )
    sprite_body = struct.pack("<HH", 10, 2) + place2(1, 1, "box") + tag(1, b"") \
        + tag(43, cstr("second")) + place2(1, mtx=matrix(200, 0), move=True) + tag(1, b"") + tag(0, b"")
    tags = [
        tag(69, struct.pack("<I", 0)), exporter, tag(9, bytes([10, 20, 30])),
        define_shape_rect(1, 400, 200, (255, 0, 0)),
        tag(39, sprite_body),
        compacted_font(5),
        edit_text(6, "", "AA", 5, 240),
        external_image(7, "logo", 64, 32),
        tag(56, struct.pack("<H", 2) + struct.pack("<H", 10) + cstr("Clip") + struct.pack("<H", 7) + cstr("logo")),
        tag(71, cstr("gfxfontlib.swf") + bytes([1, 0]) + struct.pack("<H", 1) + struct.pack("<H", 20) + cstr("$Font2")),
        place2(1, 10, "clip", matrix(100, 100)),
        place2(2, 6, "tf"),
        tag(12, root_actions),
        tag(1, b""),
    ]
    return movie(tags, compressed=compressed)
