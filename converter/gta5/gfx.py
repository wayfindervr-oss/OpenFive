"""Scaleform GFx movies (.gfx): SWF 8 container + GFx extension tags + AVM1.

GTA V's UI is Scaleform: every HUD element, the phone, the pause menu and the
map frame is a ``.gfx`` movie stored as a plain binary entry in the
``scaleform_*.rpf`` archives (``update/update.rpf`` overrides ``x64b.rpf``).

Container (Adobe "SWF File Format Specification", v19, public)::

    0x00 'GFX' (uncompressed) or 'CFX' (zlib from 0x08); 'FWS'/'CWS' also read
    0x03 u8  version (8 on 800 of the 817 movies; 9..17 on a few DLC ones)
    0x04 u32 file length (uncompressed)
    0x08 RECT frame size (twips), u16 frame rate (8.8), u16 frame count
         tags: u16 (code << 6 | short length), u32 length when short == 0x3F

GFx extension tags (Scaleform's exporter; layouts from the public JPEXS
decompiler source, GPL-3, read for behaviour only, nothing copied)::

    1000 ExporterInfo       u16 version, [u32 flags if version >= 0x10A],
                            u16 bitmap format, netstr prefix, netstr swf name,
                            [u16 n, u32 code offsets[n]]
    1003 ExternalGradient   u16 id, u16 bitmaps format, u16 size, netstr file
    1005 CompactedFont      u16 id, FontType...  (see ``parse_compacted_font``)
    1008 SubImage           u16 id, u16 image id, u16 x1, y1, x2, y2
    1009 ExternalImage2     u16 id, u16 id type, u16 bitmap format,
                            u16 target w, u16 target h, netstr export name,
                            netstr file name, [padding]

``netstr`` = u8 length + bytes. The game resolves external images to
textures in the movie's texture dictionary (``<movie>.ytd`` next to it).

Coverage: ``parse_movie`` decodes every tag it knows completely and records
for each tag whether the decoder consumed exactly the tag's length;
``survey()`` runs that over the whole install.
"""

from __future__ import annotations

import math
import struct
import zlib
from dataclasses import dataclass, field
from typing import Any

TWIPS = 20.0

TAG_NAMES: dict[int, str] = {
    0: "End", 1: "ShowFrame", 2: "DefineShape", 4: "PlaceObject", 5: "RemoveObject",
    6: "DefineBits", 8: "JPEGTables", 9: "SetBackgroundColor", 10: "DefineFont",
    11: "DefineText", 12: "DoAction", 13: "DefineFontInfo", 20: "DefineBitsLossless",
    21: "DefineBitsJPEG2", 22: "DefineShape2", 24: "Protect", 26: "PlaceObject2",
    28: "RemoveObject2", 32: "DefineShape3", 33: "DefineText2", 35: "DefineBitsJPEG3",
    36: "DefineBitsLossless2", 37: "DefineEditText", 39: "DefineSprite", 43: "FrameLabel",
    46: "DefineMorphShape", 48: "DefineFont2", 56: "ExportAssets", 57: "ImportAssets",
    59: "DoInitAction", 62: "DefineFontInfo2", 69: "FileAttributes", 70: "PlaceObject3",
    71: "ImportAssets2", 73: "DefineFontAlignZones", 74: "CSMTextSettings", 75: "DefineFont3",
    77: "Metadata", 78: "DefineScalingGrid", 82: "DoABC", 83: "DefineShape4",
    84: "DefineMorphShape2", 86: "DefineSceneAndFrameLabelData", 88: "DefineFontName",
    1000: "ExporterInfo", 1001: "DefineExternalImage", 1002: "FontTextureInfo",
    1003: "DefineExternalGradient", 1004: "DefineGradientMap", 1005: "DefineCompactedFont",
    1006: "DefineExternalSound", 1007: "DefineExternalStreamSound", 1008: "DefineSubImage",
    1009: "DefineExternalImage2",
}


class GfxError(Exception):
    pass


# ---------------------------------------------------------------------------
# Readers


class BitReader:
    """MSB-first bit reader over a byte buffer (SWF RECT/MATRIX/shape records)."""

    def __init__(self, data: bytes, pos: int) -> None:
        self.data = data
        self.pos = pos
        self.bit = 0

    def ub(self, n: int) -> int:
        v = 0
        for _ in range(n):
            if self.pos >= len(self.data):
                raise GfxError("bit read past end")
            b = (self.data[self.pos] >> (7 - self.bit)) & 1
            v = (v << 1) | b
            self.bit += 1
            if self.bit == 8:
                self.bit = 0
                self.pos += 1
        return v

    def sb(self, n: int) -> int:
        if n == 0:
            return 0
        v = self.ub(n)
        if v & (1 << (n - 1)):
            v -= 1 << n
        return v

    def fb(self, n: int) -> float:
        return self.sb(n) / 65536.0

    def align(self) -> int:
        if self.bit:
            self.bit = 0
            self.pos += 1
        return self.pos


class Reader:
    def __init__(self, data: bytes, pos: int = 0, end: int | None = None) -> None:
        self.data = data
        self.pos = pos
        self.end = len(data) if end is None else end

    def left(self) -> int:
        return self.end - self.pos

    def _need(self, n: int) -> None:
        if self.pos + n > self.end:
            raise GfxError(f"read of {n} past end at {self.pos} (end {self.end})")

    def u8(self) -> int:
        self._need(1)
        v = self.data[self.pos]
        self.pos += 1
        return v

    def s8(self) -> int:
        v = self.u8()
        return v - 256 if v >= 128 else v

    def u16(self) -> int:
        self._need(2)
        v = struct.unpack_from("<H", self.data, self.pos)[0]
        self.pos += 2
        return v

    def s16(self) -> int:
        self._need(2)
        v = struct.unpack_from("<h", self.data, self.pos)[0]
        self.pos += 2
        return v

    def u32(self) -> int:
        self._need(4)
        v = struct.unpack_from("<I", self.data, self.pos)[0]
        self.pos += 4
        return v

    def s32(self) -> int:
        self._need(4)
        v = struct.unpack_from("<i", self.data, self.pos)[0]
        self.pos += 4
        return v

    def f32(self) -> float:
        self._need(4)
        v = struct.unpack_from("<f", self.data, self.pos)[0]
        self.pos += 4
        return v

    def f64_avm1(self) -> float:
        """AVM1 Push doubles: two little-endian u32 words, high word first."""
        self._need(8)
        b = self.data[self.pos:self.pos + 8]
        self.pos += 8
        return struct.unpack("<d", b[4:8] + b[0:4])[0]

    def fixed8(self) -> float:
        return self.s16() / 256.0

    def bytes(self, n: int) -> bytes:
        self._need(n)
        v = self.data[self.pos:self.pos + n]
        self.pos += n
        return bytes(v)

    def string(self) -> str:
        i = self.data.find(b"\0", self.pos, self.end)
        if i < 0:
            raise GfxError("unterminated string")
        v = self.data[self.pos:i]
        self.pos = i + 1
        return v.decode("utf-8", "replace")

    def netstring(self) -> str:
        n = self.u8()
        return self.bytes(n).decode("utf-8", "replace")

    def bits(self) -> BitReader:
        return BitReader(self.data, self.pos)

    def done_bits(self, br: BitReader) -> None:
        self.pos = br.align()

    def rect(self) -> tuple[int, int, int, int]:
        br = self.bits()
        n = br.ub(5)
        v = (br.sb(n), br.sb(n), br.sb(n), br.sb(n))
        self.done_bits(br)
        return v  # xmin, xmax, ymin, ymax (twips)

    def matrix(self) -> tuple[float, float, float, float, float, float]:
        """Returns (a, b, c, d, tx, ty): x' = a*x + c*y + tx, y' = b*x + d*y + ty."""
        br = self.bits()
        a = d = 1.0
        b = c = 0.0
        if br.ub(1):
            n = br.ub(5)
            a = br.fb(n)
            d = br.fb(n)
        if br.ub(1):
            n = br.ub(5)
            b = br.fb(n)   # RotateSkew0
            c = br.fb(n)   # RotateSkew1
        n = br.ub(5)
        tx = br.sb(n)
        ty = br.sb(n)
        self.done_bits(br)
        return (a, b, c, d, float(tx), float(ty))

    def cxform(self, alpha: bool) -> tuple[float, ...]:
        """Returns (rm, gm, bm, am, ra, ga, ba, aa): mult in [0..], add in 0..255 units."""
        br = self.bits()
        has_add = br.ub(1)
        has_mult = br.ub(1)
        n = br.ub(4)
        m = [256, 256, 256, 256]
        ad = [0, 0, 0, 0]
        k = 4 if alpha else 3
        if has_mult:
            for i in range(k):
                m[i] = br.sb(n)
        if has_add:
            for i in range(k):
                ad[i] = br.sb(n)
        self.done_bits(br)
        return tuple(x / 256.0 for x in m) + tuple(float(x) for x in ad)

    def rgb(self) -> tuple[int, int, int, int]:
        r, g, b = self.u8(), self.u8(), self.u8()
        return (r, g, b, 255)

    def rgba(self) -> tuple[int, int, int, int]:
        return (self.u8(), self.u8(), self.u8(), self.u8())

    def argb(self) -> tuple[int, int, int, int]:
        a, r, g, b = self.u8(), self.u8(), self.u8(), self.u8()
        return (r, g, b, a)


# ---------------------------------------------------------------------------
# Shapes


@dataclass
class Gradient:
    matrix: tuple
    spread: int          # 0 pad, 1 reflect, 2 repeat
    interpolation: int   # 0 normal RGB, 1 linear RGB
    stops: list[tuple[int, tuple[int, int, int, int]]]
    focal: float = 0.0


@dataclass
class FillStyle:
    kind: int                      # 0x00 solid, 0x10 linear, 0x12 radial, 0x13 focal, 0x40..0x43 bitmap
    color: tuple[int, int, int, int] = (0, 0, 0, 255)
    gradient: Gradient | None = None
    bitmap_id: int = 0
    matrix: tuple | None = None

    @property
    def is_bitmap(self) -> bool:
        return 0x40 <= self.kind <= 0x43

    @property
    def bitmap_repeat(self) -> bool:
        return self.kind in (0x40, 0x42)

    @property
    def bitmap_smooth(self) -> bool:
        return self.kind in (0x40, 0x41)


@dataclass
class LineStyle:
    width: int                     # twips
    color: tuple[int, int, int, int] = (0, 0, 0, 255)
    start_cap: int = 0             # 0 round, 1 none, 2 square
    end_cap: int = 0
    join: int = 0                  # 0 round, 1 bevel, 2 miter
    miter: float = 3.0
    no_hscale: bool = False
    no_vscale: bool = False
    pixel_hinting: bool = False
    no_close: bool = False
    fill: FillStyle | None = None


@dataclass
class Edge:
    """One edge in absolute twips. ``cx is None`` for a straight edge."""
    x0: float
    y0: float
    x1: float
    y1: float
    cx: float | None = None
    cy: float | None = None


@dataclass
class Path:
    """A run of connected edges sharing (fill0, fill1, line). Style indices are
    1-based into the shape's flattened style lists (0 = none)."""
    fill0: int
    fill1: int
    line: int
    edges: list[Edge] = field(default_factory=list)


@dataclass
class Shape:
    id: int
    version: int                   # 1..4 (DefineShape N); 0 = font glyph
    bounds: tuple[int, int, int, int]
    fills: list[FillStyle] = field(default_factory=list)
    lines: list[LineStyle] = field(default_factory=list)
    paths: list[Path] = field(default_factory=list)
    edge_bounds: tuple[int, int, int, int] | None = None
    flags: int = 0


def _gradient(r: Reader, shape_ver: int, focal: bool) -> Gradient:
    m = r.matrix()
    b = r.u8()
    spread = b >> 6
    interp = (b >> 4) & 3
    n = b & 0xF
    stops = []
    for _ in range(n):
        ratio = r.u8()
        col = r.rgba() if shape_ver >= 3 else r.rgb()
        stops.append((ratio, col))
    f = r.fixed8() if focal else 0.0
    return Gradient(m, spread, interp, stops, f)


def _fill_style(r: Reader, ver: int) -> FillStyle:
    kind = r.u8()
    if kind == 0x00:
        return FillStyle(kind, color=r.rgba() if ver >= 3 else r.rgb())
    if kind in (0x10, 0x12, 0x13):
        g = _gradient(r, ver, kind == 0x13)
        return FillStyle(kind, gradient=g, matrix=g.matrix)
    if 0x40 <= kind <= 0x43:
        bid = r.u16()
        m = r.matrix()
        return FillStyle(kind, bitmap_id=bid, matrix=m)
    raise GfxError(f"unknown fill style type 0x{kind:02x}")


def _fill_styles(r: Reader, ver: int) -> list[FillStyle]:
    n = r.u8()
    if n == 0xFF and ver >= 2:
        n = r.u16()
    return [_fill_style(r, ver) for _ in range(n)]


def _line_styles(r: Reader, ver: int) -> list[LineStyle]:
    n = r.u8()
    if n == 0xFF and ver >= 2:
        n = r.u16()
    out = []
    for _ in range(n):
        w = r.u16()
        if ver == 4:
            br = r.bits()
            start_cap = br.ub(2)
            join = br.ub(2)
            has_fill = br.ub(1)
            no_h = br.ub(1)
            no_v = br.ub(1)
            hint = br.ub(1)
            br.ub(5)
            no_close = br.ub(1)
            end_cap = br.ub(2)
            r.done_bits(br)
            miter = r.fixed8() if join == 2 else 3.0
            ls = LineStyle(w, start_cap=start_cap, end_cap=end_cap, join=join, miter=miter,
                           no_hscale=bool(no_h), no_vscale=bool(no_v), pixel_hinting=bool(hint),
                           no_close=bool(no_close))
            if has_fill:
                ls.fill = _fill_style(r, ver)
                if ls.fill.kind == 0:
                    ls.color = ls.fill.color
            else:
                ls.color = r.rgba()
            out.append(ls)
        else:
            out.append(LineStyle(w, color=r.rgba() if ver >= 3 else r.rgb()))
    return out


def read_shape_records(r: Reader, shape: Shape, ver: int, with_styles: bool) -> None:
    """Reads SHAPE / SHAPEWITHSTYLE records into ``shape.paths`` (absolute twips)."""
    br = r.bits()
    nfill = br.ub(4)
    nline = br.ub(4)
    fill_base = 0
    line_base = 0
    x = y = 0.0
    f0 = f1 = ln = 0
    cur: Path | None = None

    def new_path() -> Path:
        p = Path(f0, f1, ln)
        shape.paths.append(p)
        return p

    while True:
        is_edge = br.ub(1)
        if not is_edge:
            flags = br.ub(5)
            if flags == 0:
                break  # EndShapeRecord
            new_styles = flags & 0x10
            if flags & 0x01:
                n = br.ub(5)
                x = float(br.sb(n))
                y = float(br.sb(n))
            if flags & 0x02:
                v = br.ub(nfill)
                f0 = (v + fill_base) if v else 0
            if flags & 0x04:
                v = br.ub(nfill)
                f1 = (v + fill_base) if v else 0
            if flags & 0x08:
                v = br.ub(nline)
                ln = (v + line_base) if v else 0
            if new_styles:
                if not with_styles:
                    raise GfxError("new styles in a glyph shape")
                r.pos = br.align()
                fill_base = len(shape.fills)
                line_base = len(shape.lines)
                shape.fills.extend(_fill_styles(r, ver))
                shape.lines.extend(_line_styles(r, ver))
                br = r.bits()
                nfill = br.ub(4)
                nline = br.ub(4)
                # style indices set in this same record refer to the old tables
                # (the spec orders the fields before NewStyles); a fresh record
                # follows for the new ones.
            cur = None
            continue
        straight = br.ub(1)
        nb = br.ub(4) + 2
        if cur is None:
            cur = new_path()
        if straight:
            if br.ub(1):  # general line
                dx = br.sb(nb)
                dy = br.sb(nb)
            elif br.ub(1):  # vertical
                dx, dy = 0, br.sb(nb)
            else:
                dx, dy = br.sb(nb), 0
            cur.edges.append(Edge(x, y, x + dx, y + dy))
            x += dx
            y += dy
        else:
            cdx = br.sb(nb)
            cdy = br.sb(nb)
            adx = br.sb(nb)
            ady = br.sb(nb)
            cx, cy = x + cdx, y + cdy
            ax, ay = cx + adx, cy + ady
            cur.edges.append(Edge(x, y, ax, ay, cx, cy))
            x, y = ax, ay
    r.pos = br.align()


def parse_define_shape(r: Reader, code: int) -> Shape:
    ver = {2: 1, 22: 2, 32: 3, 83: 4}[code]
    sid = r.u16()
    bounds = r.rect()
    s = Shape(sid, ver, bounds)
    if ver == 4:
        s.edge_bounds = r.rect()
        s.flags = r.u8()
    s.fills = _fill_styles(r, ver)
    s.lines = _line_styles(r, ver)
    read_shape_records(r, s, ver, True)
    return s


@dataclass
class MorphShape:
    id: int
    start: Shape
    end: Shape
    fills: list[tuple[FillStyle, FillStyle]]
    lines: list[tuple[LineStyle, LineStyle]]


def _morph_fill(r: Reader) -> tuple[FillStyle, FillStyle]:
    kind = r.u8()
    if kind == 0:
        return FillStyle(0, color=r.rgba()), FillStyle(0, color=r.rgba())
    if kind in (0x10, 0x12, 0x13):
        m0 = r.matrix()
        m1 = r.matrix()
        b = r.u8()
        n = b & 0xF
        s0, s1 = [], []
        for _ in range(n):
            s0.append((r.u8(), r.rgba()))
            s1.append((r.u8(), r.rgba()))
        f0 = f1 = 0.0
        if kind == 0x13:
            f0 = r.fixed8()
            f1 = r.fixed8()
        return (FillStyle(kind, gradient=Gradient(m0, b >> 6, (b >> 4) & 3, s0, f0), matrix=m0),
                FillStyle(kind, gradient=Gradient(m1, b >> 6, (b >> 4) & 3, s1, f1), matrix=m1))
    if 0x40 <= kind <= 0x43:
        bid = r.u16()
        return FillStyle(kind, bitmap_id=bid, matrix=r.matrix()), FillStyle(kind, bitmap_id=bid, matrix=r.matrix())
    raise GfxError(f"unknown morph fill type 0x{kind:02x}")


def parse_morph_shape(r: Reader, code: int) -> MorphShape:
    v2 = code == 84
    mid = r.u16()
    sb = r.rect()
    eb = r.rect()
    if v2:
        r.rect()
        r.rect()
        r.u8()
    off = r.u32()
    end_at = r.pos + off
    n = r.u8()
    if n == 0xFF:
        n = r.u16()
    fills = [_morph_fill(r) for _ in range(n)]
    n = r.u8()
    if n == 0xFF:
        n = r.u16()
    lines = []
    for _ in range(n):
        if v2:
            w0, w1 = r.u16(), r.u16()
            br = r.bits()
            sc = br.ub(2); jn = br.ub(2); hf = br.ub(1); br.ub(3); br.ub(5); nc = br.ub(1); ec = br.ub(2)
            r.done_bits(br)
            mit = r.fixed8() if jn == 2 else 3.0
            if hf:
                fa, fb_ = _morph_fill(r)
                lines.append((LineStyle(w0, fa.color, sc, ec, jn, mit, fill=fa, no_close=bool(nc)),
                              LineStyle(w1, fb_.color, sc, ec, jn, mit, fill=fb_, no_close=bool(nc))))
            else:
                lines.append((LineStyle(w0, r.rgba(), sc, ec, jn, mit), LineStyle(w1, r.rgba(), sc, ec, jn, mit)))
        else:
            w0, w1 = r.u16(), r.u16()
            lines.append((LineStyle(w0, r.rgba()), LineStyle(w1, r.rgba())))
    start = Shape(mid, 3, sb)
    start.fills = [a for a, _ in fills]
    start.lines = [a for a, _ in lines]
    read_shape_records(r, start, 3, False)
    if r.pos != end_at:
        r.pos = end_at
    end = Shape(mid, 3, eb)
    end.fills = [b for _, b in fills]
    end.lines = [b for _, b in lines]
    read_shape_records(r, end, 3, False)
    return MorphShape(mid, start, end, fills, lines)


# ---------------------------------------------------------------------------
# Display list / sprites


@dataclass
class ClipAction:
    events: int
    key: int
    actions: "ActionBlock"


@dataclass
class PlaceObject:
    depth: int
    move: bool = False
    char_id: int | None = None
    matrix: tuple | None = None
    cxform: tuple | None = None
    ratio: int | None = None
    name: str | None = None
    clip_depth: int | None = None
    clip_actions: list[ClipAction] | None = None
    class_name: str | None = None
    filters: list[dict] | None = None
    blend_mode: int | None = None
    cache_as_bitmap: int | None = None
    visible: int | None = None


@dataclass
class RemoveObject:
    depth: int


@dataclass
class Frame:
    """One timeline frame: display-list commands then actions, in tag order."""
    label: str | None = None
    commands: list[Any] = field(default_factory=list)   # PlaceObject | RemoveObject
    actions: list["ActionBlock"] = field(default_factory=list)


@dataclass
class Sprite:
    id: int
    frame_count: int
    frames: list[Frame] = field(default_factory=list)


def _clip_actions(r: Reader, version: int) -> list[ClipAction]:
    r.u16()
    r.u32() if version >= 6 else r.u16()  # all event flags
    out = []
    while True:
        ev = r.u32() if version >= 6 else r.u16()
        if ev == 0:
            break
        size = r.u32()
        end = r.pos + size
        key = 0
        if version >= 6 and ev & (1 << 17):  # ClipEventKeyPress (SWF 6+ layout)
            key = r.u8()
        ab = decode_actions(r.data, r.pos, end)
        r.pos = end
        out.append(ClipAction(ev, key, ab))
    return out


FILTER_NAMES = {0: "dropshadow", 1: "blur", 2: "glow", 3: "bevel", 4: "gradientglow",
                5: "convolution", 6: "colormatrix", 7: "gradientbevel"}


def _filters(r: Reader) -> list[dict]:
    n = r.u8()
    out = []
    for _ in range(n):
        fid = r.u8()
        f: dict[str, Any] = {"type": FILTER_NAMES.get(fid, str(fid))}
        if fid == 0:
            f.update(color=r.rgba(), blur_x=r.s32() / 65536, blur_y=r.s32() / 65536,
                     angle=r.s32() / 65536, distance=r.s32() / 65536, strength=r.fixed8())
            b = r.u8()
            f.update(inner=bool(b & 0x80), knockout=bool(b & 0x40), composite=bool(b & 0x20), passes=b & 0x1F)
        elif fid == 1:
            f.update(blur_x=r.s32() / 65536, blur_y=r.s32() / 65536, passes=r.u8() >> 3)
        elif fid == 2:
            f.update(color=r.rgba(), blur_x=r.s32() / 65536, blur_y=r.s32() / 65536, strength=r.fixed8())
            b = r.u8()
            f.update(inner=bool(b & 0x80), knockout=bool(b & 0x40), composite=bool(b & 0x20), passes=b & 0x1F)
        elif fid == 3:
            f.update(shadow=r.rgba(), highlight=r.rgba(), blur_x=r.s32() / 65536, blur_y=r.s32() / 65536,
                     angle=r.s32() / 65536, distance=r.s32() / 65536, strength=r.fixed8())
            b = r.u8()
            f.update(inner=bool(b & 0x80), knockout=bool(b & 0x40), composite=bool(b & 0x20),
                     on_top=bool(b & 0x10), passes=b & 0x0F)
        elif fid in (4, 7):
            k = r.u8()
            cols = [r.rgba() for _ in range(k)]
            ratios = [r.u8() for _ in range(k)]
            f.update(colors=cols, ratios=ratios, blur_x=r.s32() / 65536, blur_y=r.s32() / 65536,
                     angle=r.s32() / 65536, distance=r.s32() / 65536, strength=r.fixed8())
            b = r.u8()
            f.update(inner=bool(b & 0x80), knockout=bool(b & 0x40), composite=bool(b & 0x20),
                     on_top=bool(b & 0x10), passes=b & 0x0F)
        elif fid == 5:
            mx, my = r.u8(), r.u8()
            f.update(divisor=r.f32(), bias=r.f32(), matrix=[r.f32() for _ in range(mx * my)],
                     default=r.rgba(), flags=r.u8())
        elif fid == 6:
            f.update(matrix=[r.f32() for _ in range(20)])
        else:
            raise GfxError(f"unknown filter {fid}")
        out.append(f)
    return out


def parse_place_object(r: Reader, code: int, version: int) -> PlaceObject:
    if code == 4:
        cid = r.u16()
        po = PlaceObject(r.u16(), char_id=cid, matrix=r.matrix())
        if r.left():
            po.cxform = r.cxform(False)
        return po
    f = r.u8()
    f2 = r.u8() if code == 70 else 0
    po = PlaceObject(r.u16(), move=bool(f & 1))
    if code == 70 and (f2 & 0x08 or (f2 & 0x10 and f & 0x02)):
        po.class_name = r.string()
    if f & 0x02:
        po.char_id = r.u16()
    if f & 0x04:
        po.matrix = r.matrix()
    if f & 0x08:
        po.cxform = r.cxform(True)
    if f & 0x10:
        po.ratio = r.u16()
    if f & 0x20:
        po.name = r.string()
    if f & 0x40:
        po.clip_depth = r.u16()
    if code == 70:
        if f2 & 0x01:
            po.filters = _filters(r)
        if f2 & 0x02:
            po.blend_mode = r.u8()
        if f2 & 0x04:
            po.cache_as_bitmap = r.u8()
        if f2 & 0x20:
            po.visible = r.u8()
            r.rgba()  # background colour
    if f & 0x80:
        po.clip_actions = _clip_actions(r, version)
    return po


# ---------------------------------------------------------------------------
# Text


@dataclass
class EditText:
    id: int
    bounds: tuple[int, int, int, int]
    flags: int
    font_id: int | None = None
    font_class: str | None = None
    height: int = 240                    # twips
    color: tuple[int, int, int, int] = (0, 0, 0, 255)
    max_length: int | None = None
    align: int = 0                       # 0 left, 1 right, 2 center, 3 justify
    left_margin: int = 0
    right_margin: int = 0
    indent: int = 0
    leading: int = 0
    variable: str = ""
    text: str | None = None

    # flag helpers (bit layout: hasText wordWrap multiline password readOnly
    # hasTextColor hasMaxLength hasFont | hasFontClass autoSize hasLayout
    # noSelect border wasStatic html useOutlines)
    def flag(self, name: str) -> bool:
        bits = {"word_wrap": 0x4000, "multiline": 0x2000, "password": 0x1000, "read_only": 0x0800,
                "auto_size": 0x0040, "no_select": 0x0010, "border": 0x0008, "was_static": 0x0004,
                "html": 0x0002, "use_outlines": 0x0001}
        return bool(self.flags & bits[name])


def parse_edit_text(r: Reader) -> EditText:
    tid = r.u16()
    b = r.rect()
    hi = r.u8()
    flags = hi << 8 | r.u8()
    t = EditText(tid, b, flags)
    if flags & 0x0100:   # hasFont
        t.font_id = r.u16()
    if flags & 0x0080:   # hasFontClass
        t.font_class = r.string()
    if flags & 0x0100 or flags & 0x0080:
        t.height = r.u16()
    if flags & 0x0400:   # hasTextColor
        t.color = r.rgba()
    if flags & 0x0200:   # hasMaxLength
        t.max_length = r.u16()
    if flags & 0x0020:   # hasLayout
        t.align = r.u8()
        t.left_margin = r.u16()
        t.right_margin = r.u16()
        t.indent = r.u16()
        t.leading = r.s16()
    t.variable = r.string()
    if flags & 0x8000:   # hasText
        t.text = r.string()
    return t


@dataclass
class TextRecord:
    font_id: int | None
    color: tuple[int, int, int, int] | None
    x: int | None
    y: int | None
    height: int | None
    glyphs: list[tuple[int, int]]   # (glyph index, advance)


@dataclass
class StaticText:
    id: int
    bounds: tuple
    matrix: tuple
    records: list[TextRecord]


def parse_static_text(r: Reader, code: int) -> StaticText:
    tid = r.u16()
    b = r.rect()
    m = r.matrix()
    gb = r.u8()
    ab = r.u8()
    recs = []
    while True:
        f = r.u8()
        if f == 0:
            break
        fid = col = x = y = h = None
        if f & 0x08:
            fid = r.u16()
        if f & 0x04:
            col = r.rgba() if code == 33 else r.rgb()
        if f & 0x01:
            x = r.s16()
        if f & 0x02:
            y = r.s16()
        if f & 0x08:
            h = r.u16()
        n = r.u8()
        br = r.bits()
        gl = [(br.ub(gb), br.sb(ab)) for _ in range(n)]
        r.done_bits(br)
        recs.append(TextRecord(fid, col, x, y, h, gl))
    return StaticText(tid, b, m, recs)


@dataclass
class Glyph:
    code: int
    advance: float                      # font units
    contours: list[list[Edge]]          # closed contours, font units (y down)
    bounds: tuple[float, float, float, float] | None = None


@dataclass
class Font:
    id: int
    name: str
    bold: bool
    italic: bool
    em: float                            # font units per em
    ascent: float
    descent: float
    leading: float
    glyphs: list[Glyph]
    kerning: dict[tuple[int, int], float] = field(default_factory=dict)
    source: str = ""                    # "DefineFont3" / "DefineCompactedFont"

    def by_code(self) -> dict[int, int]:
        return {g.code: i for i, g in enumerate(self.glyphs)}


def _glyph_contours(shape: Shape) -> list[list[Edge]]:
    out: list[list[Edge]] = []
    cur: list[Edge] = []
    lx = ly = None
    for p in shape.paths:
        for e in p.edges:
            if cur and (e.x0 != lx or e.y0 != ly):
                out.append(cur)
                cur = []
            cur.append(e)
            lx, ly = e.x1, e.y1
        # paths are split on every style record; a moveTo starts a new contour,
        # which the coordinate check above detects.
    if cur:
        out.append(cur)
    return out


def parse_define_font3(r: Reader, code: int) -> Font:
    fid = r.u16()
    f = r.u8()
    has_layout = bool(f & 0x80)
    wide_offsets = bool(f & 0x08)
    wide_codes = bool(f & 0x04)
    italic = bool(f & 0x02)
    bold = bool(f & 0x01)
    r.u8()  # language
    name = r.netstring().rstrip("\0")
    n = r.u16()
    base = r.pos
    offs = [(r.u32() if wide_offsets else r.u16()) for _ in range(n)]
    code_off = r.u32() if wide_offsets else r.u16()
    shapes = []
    for i in range(n):
        r.pos = base + offs[i]
        s = Shape(0, 0, (0, 0, 0, 0))
        s.fills = [FillStyle(0)]
        read_shape_records(r, s, 1, False)
        shapes.append(s)
    r.pos = base + code_off
    codes = [(r.u16() if wide_codes else r.u8()) for _ in range(n)]
    asc = desc = lead = 0
    adv = [0] * n
    kern: dict[tuple[int, int], float] = {}
    bounds: list = [None] * n
    if has_layout:
        asc = r.u16()   # spec: SI16; unsigned in practice for large ascents
        desc = r.u16()
        lead = r.s16()
        adv = [r.s16() for _ in range(n)]
        bounds = [r.rect() for _ in range(n)]
        k = r.u16()
        for _ in range(k):
            c1 = r.u16() if wide_codes else r.u8()
            c2 = r.u16() if wide_codes else r.u8()
            kern[(c1, c2)] = r.s16()
    glyphs = [Glyph(codes[i], float(adv[i]), _glyph_contours(shapes[i]),
                    tuple(float(v) for v in bounds[i]) if bounds[i] else None) for i in range(n)]
    # DefineFont3 glyphs are in a 1024 em square at 20x resolution
    return Font(fid, name, bold, italic, 1024.0 * 20.0, float(asc), float(desc), float(lead),
                glyphs, kern, "DefineFont3")


def _compact_edge(r: Reader) -> tuple:
    """GFx compacted-font edge: a little-endian bit field, 4-bit type then
    signed fields of a fixed width (H/V: 1 field; L: 2; C: 4)."""
    t = r.data[r.pos] & 0xF
    spec = {0: ("H", 1, 12), 1: ("H", 1, 20), 2: ("V", 1, 12), 3: ("V", 1, 20),
            4: ("L", 2, 6), 5: ("L", 2, 10), 6: ("L", 2, 14), 7: ("L", 2, 18),
            8: ("C", 4, 5), 9: ("C", 4, 7), 10: ("C", 4, 9), 11: ("C", 4, 11),
            12: ("C", 4, 13), 13: ("C", 4, 15), 14: ("C", 4, 17), 15: ("C", 4, 19)}[t]
    kind, k, w = spec
    nbytes = (4 + k * w + 7) // 8
    v = int.from_bytes(r.bytes(nbytes), "little") >> 4
    vals = []
    for _ in range(k):
        x = v & ((1 << w) - 1)
        if x & (1 << (w - 1)):
            x -= 1 << w
        vals.append(x)
        v >>= w
    return (kind, *vals)


def _ui15(r: Reader) -> int:
    t = r.u8()
    if not t & 1:
        return t >> 1
    return (t >> 1) | (r.u8() << 7)


def _si15(r: Reader) -> int:
    t = r.s8()
    if not t & 1:
        return t >> 1
    return ((t >> 1) & 0x7F) | (r.s8() << 7)


def _ui30(r: Reader) -> int:
    t = r.u8()
    n = t & 3
    v = t >> 2
    for i in range(n):
        v |= r.u8() << (6 + 8 * i)
    return v


def parse_compacted_font(r: Reader) -> list[Font]:
    """DefineCompactedFont (GFx tag 1005): u16 id then one or more FontType::

        cstr name, u16 flags (1 italic, 2 bold), u16 nominal size (em),
        s16 ascent, s16 descent, s16 leading, u32 glyph count,
        u32 glyph bytes length, glyph bytes,
        glyph info[count]: u16 code, s16 advance, u32 offset (from font start),
        ui30 kerning count, kerning[count]: u16 c1, u16 c2, s16 advance

    A glyph (at its offset): si15 xmin, ymin, xmax, ymax, ui15 contours, then
    per contour: si15 move x, si15 move y, ui30 n (bit 0 = n>>1 is an offset of
    an earlier contour's edge list to reuse), edges (see ``_compact_edge``).
    """
    fid = r.u16()
    fonts = []
    while r.left() > 0:
        start = r.pos
        name = r.string()
        flags = r.u16()
        nominal = r.u16()
        asc, desc, lead = r.s16(), r.s16(), r.s16()
        n = r.u32()
        glen = r.u32()
        r.pos += glen
        info = [(r.u16(), r.s16(), r.u32()) for _ in range(n)]
        nk = _ui30(r) if r.left() else 0   # empty fonts end without the count
        kern = {}
        for _ in range(nk):
            c1, c2, a = r.u16(), r.u16(), r.s16()
            kern[(c1, c2)] = float(a)
        after = r.pos
        glyphs = []
        for code, adv, off in info:
            g = Reader(r.data, start + off, r.end)
            bb = (_si15(g), _si15(g), _si15(g), _si15(g))
            nc = _ui15(g)
            contours = []
            for _ in range(nc):
                x = float(_si15(g))
                y = float(_si15(g))
                ne = _ui30(g)
                gg = g
                if ne & 1:
                    gg = Reader(r.data, start + (ne >> 1), r.end)
                    ne = _ui30(gg)
                ne >>= 1
                edges = []
                for _ in range(ne):
                    e = _compact_edge(gg)
                    if e[0] == "H":
                        edges.append(Edge(x, y, x + e[1], y))
                        x += e[1]
                    elif e[0] == "V":
                        edges.append(Edge(x, y, x, y + e[1]))
                        y += e[1]
                    elif e[0] == "L":
                        edges.append(Edge(x, y, x + e[1], y + e[2]))
                        x += e[1]
                        y += e[2]
                    else:
                        cx, cy = x + e[1], y + e[2]
                        ax, ay = cx + e[3], cy + e[4]
                        edges.append(Edge(x, y, ax, ay, cx, cy))
                        x, y = ax, ay
                contours.append(edges)
            glyphs.append(Glyph(code, float(adv), contours, tuple(float(v) for v in bb)))
        r.pos = after
        fonts.append(Font(fid, name, bool(flags & 2), bool(flags & 1), float(nominal),
                          float(asc), float(desc), float(lead), glyphs, kern, "DefineCompactedFont"))
    return fonts


# ---------------------------------------------------------------------------
# AVM1


ACTION_NAMES: dict[int, str] = {
    0x04: "NextFrame", 0x05: "PrevFrame", 0x06: "Play", 0x07: "Stop", 0x08: "ToggleQuality",
    0x09: "StopSounds", 0x0A: "Add", 0x0B: "Subtract", 0x0C: "Multiply", 0x0D: "Divide",
    0x0E: "Equals", 0x0F: "Less", 0x10: "And", 0x11: "Or", 0x12: "Not", 0x13: "StringEquals",
    0x14: "StringLength", 0x15: "StringExtract", 0x17: "Pop", 0x18: "ToInteger",
    0x1C: "GetVariable", 0x1D: "SetVariable", 0x20: "SetTarget2", 0x21: "StringAdd",
    0x22: "GetProperty", 0x23: "SetProperty", 0x24: "CloneSprite", 0x25: "RemoveSprite",
    0x26: "Trace", 0x27: "StartDrag", 0x28: "EndDrag", 0x29: "StringLess", 0x2A: "Throw",
    0x2B: "CastOp", 0x2C: "ImplementsOp", 0x30: "RandomNumber", 0x31: "MBStringLength",
    0x32: "CharToAscii", 0x33: "AsciiToChar", 0x34: "GetTime", 0x35: "MBStringExtract",
    0x36: "MBCharToAscii", 0x37: "MBAsciiToChar", 0x3A: "Delete", 0x3B: "Delete2",
    0x3C: "DefineLocal", 0x3D: "CallFunction", 0x3E: "Return", 0x3F: "Modulo",
    0x40: "NewObject", 0x41: "DefineLocal2", 0x42: "InitArray", 0x43: "InitObject",
    0x44: "TypeOf", 0x45: "TargetPath", 0x46: "Enumerate", 0x47: "Add2", 0x48: "Less2",
    0x49: "Equals2", 0x4A: "ToNumber", 0x4B: "ToString", 0x4C: "PushDuplicate",
    0x4D: "StackSwap", 0x4E: "GetMember", 0x4F: "SetMember", 0x50: "Increment",
    0x51: "Decrement", 0x52: "CallMethod", 0x53: "NewMethod", 0x54: "InstanceOf",
    0x55: "Enumerate2", 0x60: "BitAnd", 0x61: "BitOr", 0x62: "BitXor", 0x63: "BitLShift",
    0x64: "BitRShift", 0x65: "BitURShift", 0x66: "StrictEquals", 0x67: "Greater",
    0x68: "StringGreater", 0x69: "Extends",
    0x81: "GotoFrame", 0x83: "GetURL", 0x87: "StoreRegister", 0x88: "ConstantPool",
    0x8A: "WaitForFrame", 0x8B: "SetTarget", 0x8C: "GoToLabel", 0x8D: "WaitForFrame2",
    0x8E: "DefineFunction2", 0x8F: "Try", 0x94: "With", 0x96: "Push", 0x99: "Jump",
    0x9A: "GetURL2", 0x9B: "DefineFunction", 0x9D: "If", 0x9E: "Call", 0x9F: "GotoFrame2",
}


class Undefined:
    _inst = None

    def __new__(cls):
        if cls._inst is None:
            cls._inst = super().__new__(cls)
        return cls._inst

    def __repr__(self) -> str:
        return "undefined"


UNDEFINED = Undefined()


@dataclass
class Register:
    n: int


@dataclass
class Const:
    n: int


@dataclass
class Action:
    offset: int          # byte offset within the block
    code: int
    args: Any = None
    length: int = 1      # bytes including header

    @property
    def name(self) -> str:
        return ACTION_NAMES.get(self.code, f"0x{self.code:02x}")


@dataclass
class ActionBlock:
    data: bytes                    # the raw block (offsets refer to it)
    actions: list[Action]
    complete: bool                 # ended with ActionEnd (0) exactly at the block end
    error: str | None = None


def _push_values(r: Reader) -> list:
    out: list = []
    while r.left() > 0:
        t = r.u8()
        if t == 0:
            out.append(r.string())
        elif t == 1:
            out.append(float(r.f32()))
        elif t == 2:
            out.append(None)
        elif t == 3:
            out.append(UNDEFINED)
        elif t == 4:
            out.append(Register(r.u8()))
        elif t == 5:
            out.append(bool(r.u8()))
        elif t == 6:
            out.append(r.f64_avm1())
        elif t == 7:
            out.append(r.s32())
        elif t == 8:
            out.append(Const(r.u8()))
        elif t == 9:
            out.append(Const(r.u16()))
        else:
            raise GfxError(f"unknown push type {t}")
    return out


def _action_args(code: int, r: Reader) -> Any:
    if code == 0x81:
        return r.u16()
    if code == 0x83:
        return (r.string(), r.string())
    if code == 0x87:
        return r.u8()
    if code == 0x88:
        n = r.u16()
        return [r.string() for _ in range(n)]
    if code == 0x8A:
        return (r.u16(), r.u8())
    if code in (0x8B, 0x8C):
        return r.string()
    if code == 0x8D:
        return r.u8()
    if code == 0x8E:
        name = r.string()
        np_ = r.u16()
        regs = r.u8()
        flags = r.u16()
        params = [(r.u8(), r.string()) for _ in range(np_)]
        size = r.u16()
        return {"name": name, "registers": regs, "flags": flags, "params": params, "size": size}
    if code == 0x9B:
        name = r.string()
        np_ = r.u16()
        params = [r.string() for _ in range(np_)]
        size = r.u16()
        return {"name": name, "params": params, "size": size}
    if code == 0x8F:
        f = r.u8()
        ts, cs, fs = r.u16(), r.u16(), r.u16()
        catch = r.u8() if f & 4 else r.string()
        return {"flags": f, "try": ts, "catch": cs, "finally": fs, "name": catch}
    if code == 0x94:
        return r.u16()
    if code == 0x96:
        return _push_values(r)
    if code in (0x99, 0x9D):
        return r.s16()
    if code == 0x9A:
        return r.u8()
    if code == 0x9E:
        return None
    if code == 0x9F:
        f = r.u8()
        bias = r.u16() if f & 2 else 0
        return {"play": bool(f & 1), "bias": bias}
    if r.left():
        return r.bytes(r.left())
    return None


def decode_actions(data: bytes, start: int, end: int) -> ActionBlock:
    """Decodes an AVM1 action stream [start, end). Offsets in the result are
    relative to ``start``; branch targets are ``action.offset + action.length + arg``."""
    blk = bytes(data[start:end])
    acts: list[Action] = []
    p = 0
    complete = False
    err = None
    try:
        while p < len(blk):
            code = blk[p]
            if code == 0:
                acts.append(Action(p, 0, None, 1))
                p += 1
                complete = p == len(blk)
                break
            if code >= 0x80:
                if p + 3 > len(blk):
                    raise GfxError("truncated action header")
                ln = blk[p + 1] | (blk[p + 2] << 8)
                rr = Reader(blk, p + 3, p + 3 + ln)
                if p + 3 + ln > len(blk):
                    raise GfxError("action past block end")
                args = _action_args(code, rr)
                if rr.left() and code not in (0x9E,):
                    # unconsumed bytes: keep but flag
                    raise GfxError(f"{ACTION_NAMES.get(code, hex(code))}: {rr.left()} unread bytes")
                acts.append(Action(p, code, args, 3 + ln))
                p += 3 + ln
            else:
                if code not in ACTION_NAMES:
                    raise GfxError(f"unknown action 0x{code:02x}")
                acts.append(Action(p, code, None, 1))
                p += 1
    except GfxError as ex:
        err = f"@{p}: {ex}"
    return ActionBlock(blk, acts, complete and err is None, err)


# ---------------------------------------------------------------------------
# Movie


@dataclass
class Tag:
    code: int
    offset: int
    length: int
    parsed: Any = None
    exact: bool = False     # decoder consumed exactly ``length`` bytes
    error: str | None = None

    @property
    def name(self) -> str:
        return TAG_NAMES.get(self.code, f"Tag{self.code}")


@dataclass
class ExternalImage:
    id: int
    id_type: int
    format: int
    width: int
    height: int
    export_name: str
    file_name: str


@dataclass
class Movie:
    name: str
    signature: str
    version: int
    frame_size: tuple[int, int, int, int]
    frame_rate: float
    frame_count: int
    tags: list[Tag] = field(default_factory=list)
    characters: dict[int, Any] = field(default_factory=dict)
    root: Sprite | None = None
    exports: dict[str, int] = field(default_factory=dict)
    imports: list[tuple[str, int, str]] = field(default_factory=list)   # (url, id, name)
    init_actions: list[tuple[int, ActionBlock]] = field(default_factory=list)
    fonts: dict[int, list[Font]] = field(default_factory=dict)
    background: tuple[int, int, int, int] | None = None
    exporter: dict | None = None
    scaling_grids: dict[int, tuple] = field(default_factory=dict)
    csm: dict[int, dict] = field(default_factory=dict)
    file_attributes: int = 0
    metadata: str | None = None

    @property
    def width(self) -> float:
        return (self.frame_size[1] - self.frame_size[0]) / TWIPS

    @property
    def height(self) -> float:
        return (self.frame_size[3] - self.frame_size[2]) / TWIPS

    def action_blocks(self) -> list[ActionBlock]:
        out = [b for _, b in self.init_actions]

        def sprite(sp: Sprite) -> None:
            for fr in sp.frames:
                out.extend(fr.actions)
                for c in fr.commands:
                    if isinstance(c, PlaceObject) and c.clip_actions:
                        out.extend(ca.actions for ca in c.clip_actions)
        if self.root:
            sprite(self.root)
        for ch in self.characters.values():
            if isinstance(ch, Sprite):
                sprite(ch)
        return out


def _iter_tags(data: bytes, pos: int, end: int):
    while pos < end:
        if pos + 2 > end:
            raise GfxError("truncated tag header")
        cl = struct.unpack_from("<H", data, pos)[0]
        pos += 2
        code, ln = cl >> 6, cl & 0x3F
        if ln == 0x3F:
            ln = struct.unpack_from("<I", data, pos)[0]
            pos += 4
        if pos + ln > end:
            raise GfxError(f"tag {code} overruns ({pos}+{ln} > {end})")
        yield code, pos, ln
        pos += ln
        if code == 0:
            return


def _timeline(movie: Movie, data: bytes, pos: int, end: int, sprite: Sprite, top: bool) -> None:
    frame = Frame()
    for code, off, ln in _iter_tags(data, pos, end):
        tag = Tag(code, off, ln)
        movie.tags.append(tag)
        r = Reader(data, off, off + ln)
        try:
            parsed = _parse_tag(movie, code, r, sprite, frame, top)
            tag.parsed = parsed
            tag.exact = r.pos == off + ln
            if not tag.exact and tag.error is None and code not in _UNPARSED:
                tag.error = f"{r.left()} bytes left" if r.left() > 0 else "overread"
        except (GfxError, KeyError, IndexError, struct.error, ValueError) as ex:
            tag.error = f"{type(ex).__name__}: {ex}"
        if code == 1:
            sprite.frames.append(frame)
            frame = Frame()
        elif code == 0:
            break
    if frame.commands or frame.actions or frame.label:
        sprite.frames.append(frame)


_UNPARSED: set[int] = set()


def _parse_tag(movie: Movie, code: int, r: Reader, sprite: Sprite, frame: Frame, top: bool) -> Any:
    if code in (0, 1):
        return None
    if code in (2, 22, 32, 83):
        s = parse_define_shape(r, code)
        movie.characters[s.id] = s
        return s
    if code in (46, 84):
        m = parse_morph_shape(r, code)
        movie.characters[m.id] = m
        return m
    if code in (4, 26, 70):
        po = parse_place_object(r, code, movie.version)
        frame.commands.append(po)
        return po
    if code in (5, 28):
        if code == 5:
            r.u16()
        ro = RemoveObject(r.u16())
        frame.commands.append(ro)
        return ro
    if code == 39:
        sid = r.u16()
        fc = r.u16()
        sp = Sprite(sid, fc)
        movie.characters[sid] = sp
        _timeline(movie, r.data, r.pos, r.end, sp, False)
        r.pos = r.end
        return sp
    if code == 43:
        frame.label = r.string()
        if r.left():
            r.u8()  # named anchor flag
        return frame.label
    if code == 12:
        ab = decode_actions(r.data, r.pos, r.end)
        r.pos = r.end
        frame.actions.append(ab)
        return ab
    if code == 59:
        sid = r.u16()
        ab = decode_actions(r.data, r.pos, r.end)
        r.pos = r.end
        movie.init_actions.append((sid, ab))
        return ab
    if code == 37:
        t = parse_edit_text(r)
        movie.characters[t.id] = t
        return t
    if code in (11, 33):
        t = parse_static_text(r, code)
        movie.characters[t.id] = t
        return t
    if code == 75:
        f = parse_define_font3(r, code)
        movie.fonts[f.id] = [f]
        movie.characters[f.id] = f
        return f
    if code == 1005:
        fs = parse_compacted_font(r)
        if fs:
            movie.fonts[fs[0].id] = fs
            movie.characters[fs[0].id] = fs[0]
        return fs
    if code == 56:
        n = r.u16()
        for _ in range(n):
            cid = r.u16()
            movie.exports[r.string()] = cid
        return dict(movie.exports)
    if code in (57, 71):
        url = r.string()
        if code == 71:
            r.u8()
            r.u8()
        n = r.u16()
        out = []
        for _ in range(n):
            cid = r.u16()
            nm = r.string()
            out.append((url, cid, nm))
        movie.imports.extend(out)
        return out
    if code == 9:
        movie.background = r.rgb()
        return movie.background
    if code == 69:
        movie.file_attributes = r.u32()
        return movie.file_attributes
    if code == 77:
        movie.metadata = r.string()
        return movie.metadata
    if code == 74:
        tid = r.u16()
        b = r.u8()
        d = {"use_flash_type": b >> 6, "grid_fit": (b >> 3) & 7, "thickness": r.f32(), "sharpness": r.f32()}
        r.u8()
        movie.csm[tid] = d
        return d
    if code == 78:
        cid = r.u16()
        movie.scaling_grids[cid] = r.rect()
        return movie.scaling_grids[cid]
    if code == 1000:
        ver = r.u16()
        flags = r.u32() if ver >= 0x10A else 0
        d = {"version": ver, "flags": flags, "bitmap_format": r.u16(), "prefix": r.netstring(),
             "swf_name": r.netstring()}
        if r.left():
            n = r.u16()
            d["code_offsets"] = [r.u32() for _ in range(n)]
        movie.exporter = d
        return d
    if code == 1009:
        e = ExternalImage(r.u16(), r.u16(), r.u16(), r.u16(), r.u16(), r.netstring(), r.netstring())
        pad = r.bytes(r.left())
        if pad.strip(bytes(1)):
            raise GfxError(f"non-zero trailing bytes {pad!r}")
        movie.characters[e.id] = e
        return e
    if code == 1001:
        e = ExternalImage(r.u16(), 0, r.u16(), r.u16(), r.u16(), r.netstring(), r.netstring())
        movie.characters[e.id] = e
        return e
    if code == 1003:
        d = {"id": r.u16(), "bitmaps_format": r.u16(), "size": r.u16(), "file": r.netstring()}
        movie.characters[d["id"]] = ("gradient", d)
        return d
    if code == 1008:
        d = {"id": r.u16(), "image": r.u16(), "x1": r.u16(), "y1": r.u16(), "x2": r.u16(), "y2": r.u16()}
        movie.characters[d["id"]] = ("subimage", d)
        return d
    _UNPARSED.add(code)
    r.pos = r.end
    return None


def parse_movie(data: bytes, name: str = "") -> Movie:
    sig = data[:3].decode("latin-1")
    if sig not in ("GFX", "CFX", "FWS", "CWS"):
        raise GfxError(f"not a GFx/SWF movie ({data[:4]!r})")
    ver = data[3]
    flen = struct.unpack_from("<I", data, 4)[0]
    body = zlib.decompress(data[8:]) if sig[0] == "C" else data[8:]
    full = b"\0" * 8 + body   # keep absolute offsets == file offsets
    r = Reader(full, 8)
    fs = r.rect()
    rate = r.u16() / 256.0
    fc = r.u16()
    m = Movie(name, sig, ver, fs, rate, fc)
    m.root = Sprite(0, fc)
    _timeline(m, full, r.pos, len(full), m.root, True)
    if len(full) != flen and sig[0] != "C":
        pass  # some exporters write a padded length; not an error
    return m


def movie_coverage(m: Movie) -> dict:
    """Per-tag decode results plus AVM1 decode results for one movie."""
    tags_total = len(m.tags)
    exact = sum(1 for t in m.tags if t.exact or t.code in (0, 1))
    errs = [(t.name, t.error) for t in m.tags if t.error]
    blocks = m.action_blocks()
    ab_ok = sum(1 for b in blocks if b.complete)
    n_actions = sum(len(b.actions) for b in blocks)
    return {"tags": tags_total, "exact": exact, "errors": errs, "action_blocks": len(blocks),
            "action_blocks_ok": ab_ok, "actions": n_actions,
            "action_errors": [b.error for b in blocks if not b.complete][:5]}


def survey(movies: dict[str, bytes]) -> dict:
    import collections
    per_tag: dict[str, list[int]] = collections.defaultdict(lambda: [0, 0])
    report: dict[str, Any] = {"movies": {}, "versions": collections.Counter()}
    act_codes: collections.Counter = collections.Counter()
    for name, data in sorted(movies.items()):
        try:
            m = parse_movie(data, name)
        except Exception as ex:  # noqa: BLE001
            report["movies"][name] = {"fatal": str(ex)}
            continue
        report["versions"][m.version] += 1
        for t in m.tags:
            pt = per_tag[t.name]
            pt[0] += 1
            if t.exact or t.code in (0, 1):
                pt[1] += 1
        for b in m.action_blocks():
            for a in b.actions:
                act_codes[a.name] += 1
        cov = movie_coverage(m)
        cov.update(frames=m.frame_count, size=[m.width, m.height], fonts=sum(len(v) for v in m.fonts.values()),
                   imports=sorted({u for u, _, _ in m.imports}),
                   external_images=sum(1 for c in m.characters.values() if isinstance(c, ExternalImage)))
        report["movies"][name] = cov
    report["per_tag"] = {k: {"count": v[0], "exact": v[1]} for k, v in sorted(per_tag.items())}
    report["action_codes"] = dict(act_codes.most_common())
    report["versions"] = dict(report["versions"])
    return report


def survey_install(log=print) -> dict:
    """Parses every .gfx in the user's install (the copy the game mounts) and
    writes ``_tools/cache/ui/gfx_survey.json``: per-tag decode counts, AVM1
    decode counts, per-movie errors."""
    import json
    from .assets import ArchiveCache
    from .gfx_export import movie_locations
    from .paths import cache_dir
    locs = movie_locations()
    ac = ArchiveCache()
    movies = {n: ac.read(loc) for n, loc in sorted(locs.items())}
    rep = survey(movies)
    tags = sum(v["count"] for v in rep["per_tag"].values())
    exact = sum(v["exact"] for v in rep["per_tag"].values())
    blocks = sum(m.get("action_blocks", 0) for m in rep["movies"].values())
    blocks_ok = sum(m.get("action_blocks_ok", 0) for m in rep["movies"].values())
    rep["summary"] = {"movies": len(movies), "tags": tags, "tags_exact": exact,
                      "action_blocks": blocks, "action_blocks_ok": blocks_ok,
                      "actions": sum(m.get("actions", 0) for m in rep["movies"].values()),
                      "movies_with_errors": sorted(n for n, m in rep["movies"].items()
                                                   if "fatal" in m or m.get("errors"))}
    out = cache_dir() / "ui" / "gfx_survey.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(rep, indent=1, default=str))
    log(f"gfx survey: {len(movies)} movies, tags {exact}/{tags} decoded exactly, "
        f"AVM1 blocks {blocks_ok}/{blocks}, errors in {rep['summary']['movies_with_errors']}")
    return rep


if __name__ == "__main__":
    survey_install()
