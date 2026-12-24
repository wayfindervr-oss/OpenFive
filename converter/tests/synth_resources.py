"""Synthetic RSC7 model/texture resources for tests (no game data).

``ResBuilder`` lays structures out in a system and a graphics segment and
hands back virtual pointers (0x5..., 0x6...). The ``build_*`` helpers write
YTD / YDR / YDD / YFT resources with the layouts documented in
gta5/ytd.py and gta5/drawable.py.
"""

from __future__ import annotations

import struct

import numpy as np

from gta5.hashes import joaat
from gta5.rpf import Resource

from synth import flags_for_size

SYS, GFX = 0x50000000, 0x60000000


class ResBuilder:
    def __init__(self) -> None:
        self.sys = bytearray()
        self.gfx = bytearray()

    def alloc(self, n: int, gfx: bool = False, align: int = 16) -> int:
        buf = self.gfx if gfx else self.sys
        buf.extend(b"\0" * ((-len(buf)) % align))
        off = len(buf)
        buf.extend(b"\0" * n)
        return (GFX if gfx else SYS) + off

    def put(self, p: int, fmt: str, *vals) -> None:
        buf = self.gfx if (p >> 28) == 6 else self.sys
        struct.pack_into(fmt, buf, p & 0x0FFFFFFF, *vals)

    def data(self, b: bytes, gfx: bool = False, align: int = 16) -> int:
        p = self.alloc(len(b), gfx, align)
        buf = self.gfx if gfx else self.sys
        buf[p & 0x0FFFFFFF : (p & 0x0FFFFFFF) + len(b)] = b
        return p

    def string(self, s: str) -> int:
        return self.data(s.encode() + b"\0", align=1)

    def resource(self, name: str, version: int) -> Resource:
        def pad(b: bytearray) -> bytes:
            n = max(0x2000, (len(b) + 0x1FFF) // 0x2000 * 0x2000)
            return bytes(b) + b"\0" * (n - len(b))

        s, g = pad(self.sys), (pad(self.gfx) if self.gfx else b"")
        sf = flags_for_size(len(s), (version >> 4) & 0xF)
        gf = flags_for_size(len(g), version & 0xF) if g else ((version & 0xF) << 28)
        return Resource(name, version, sf, gf, s + g)


# ---------------------------------------------------------------------------
# textures


def bc1_block(c0: int, c1: int, idx: int = 0) -> bytes:
    """One BC1 block; every texel uses index ``idx`` (0..3)."""
    bits = 0
    for i in range(16):
        bits |= idx << (2 * i)
    return struct.pack("<HHI", c0, c1, bits)


def write_texture(rb: ResBuilder, name: str, w: int, h: int, fmt: int, levels: int, data: bytes, stride: int) -> int:
    p = rb.alloc(0x90)
    rb.put(p, "<II", 0, 1)
    rb.put(p + 0x28, "<Q", rb.string(name))
    rb.put(p + 0x30, "<H", 1)
    rb.put(p + 0x50, "<4HIBBH", w, h, 1, stride, fmt, 0, levels, 0)
    rb.put(p + 0x70, "<Q", rb.data(data, gfx=True, align=256))
    return p


def write_texture_ref(rb: ResBuilder, name: str) -> int:
    """External texture reference inside a shader group (name only)."""
    p = rb.alloc(0x50)
    rb.put(p, "<II", 0, 1)
    rb.put(p + 0x28, "<Q", rb.string(name))
    return p


def write_txd(rb: ResBuilder, p: int, textures: list[tuple[str, int]]) -> None:
    """``textures``: (name, texture pointer); sorted by hash like the game."""
    textures = sorted(textures, key=lambda t: joaat(t[0]))
    hp = rb.data(b"".join(struct.pack("<I", joaat(n)) for n, _ in textures))
    tp = rb.data(b"".join(struct.pack("<Q", q) for _, q in textures))
    rb.put(p, "<IIQ", 0, 1, 0)
    rb.put(p + 0x18, "<I", 1)
    rb.put(p + 0x20, "<QHH", hp, len(textures), len(textures))
    rb.put(p + 0x30, "<QHH", tp, len(textures), len(textures))


DXT1 = struct.unpack("<I", b"DXT1")[0]
DXT3 = struct.unpack("<I", b"DXT3")[0]
A8R8G8B8 = 21


def build_ytd() -> Resource:
    rb = ResBuilder()
    root = rb.alloc(0x40)
    # 8x8 BC1, 2 levels: level0 = red (4 blocks), level1 = blue (1 block)
    red = bc1_block(0xF800, 0x001F, 0) * 4
    blue = bc1_block(0xF800, 0x001F, 1)
    t1 = write_texture(rb, "red_bc1", 8, 8, DXT1, 2, red + blue, 4)
    # 2x2 A8R8G8B8 (bytes B, G, R, A)
    px = bytes([0, 0, 255, 255, 0, 255, 0, 128, 255, 0, 0, 0, 10, 20, 30, 40])
    t2 = write_texture(rb, "argb", 2, 2, A8R8G8B8, 1, px, 8)
    write_txd(rb, root, [("red_bc1", t1), ("argb", t2)])
    return rb.resource("test.ytd", 13)


# ---------------------------------------------------------------------------
# drawables

DECL_FLAGS = 0x59  # position, normal, colour0, texcoord0
DECL_TYPES = 0x7755555555996996
QUAD_POS = np.array([[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], dtype=np.float32)


def write_geometry(rb: ResBuilder, pos: np.ndarray, idx: list[int]) -> int:
    n = len(pos)
    stride = 36
    v = bytearray()
    for i, p in enumerate(pos):
        v += struct.pack("<3f", *p) + struct.pack("<3f", 0, 0, 1) + bytes([255, 128, 0, 255])
        v += struct.pack("<2f", float(p[0]), float(1 - p[1]))
    vdata = rb.data(bytes(v), gfx=True)
    decl = rb.alloc(0x10)
    rb.put(decl, "<IHBBQ", DECL_FLAGS, stride, 0, 4, DECL_TYPES)
    vb = rb.alloc(0x80)
    rb.put(vb, "<II", 0, 1)
    rb.put(vb + 0x08, "<HHIQIIQQQ", stride, 0, 0, vdata, n, 0, vdata, 0, decl)
    idata = rb.data(struct.pack(f"<{len(idx)}H", *idx), gfx=True)
    ib = rb.alloc(0x60)
    rb.put(ib, "<II", 0, 1)
    rb.put(ib + 0x08, "<IIQ", len(idx), 0, idata)
    g = rb.alloc(0x98)
    rb.put(g, "<II", 0, 1)
    rb.put(g + 0x18, "<Q", vb)
    rb.put(g + 0x38, "<Q", ib)
    rb.put(g + 0x58, "<IIHH", len(idx), len(idx) // 3, n, 3)
    rb.put(g + 0x70, "<HH", stride, 0)
    rb.put(g + 0x78, "<Q", vdata)
    return g


def write_model(rb: ResBuilder, geoms: list[tuple[np.ndarray, list[int]]], bone: int = 0,
                render_mask: int = 0xFF) -> int:
    gptrs = [write_geometry(rb, p, i) for p, i in geoms]
    gp = rb.data(b"".join(struct.pack("<Q", q) for q in gptrs))
    boxes = [(p.min(0), p.max(0)) for p, _ in geoms]
    if len(boxes) > 1:
        allp = np.concatenate([p for p, _ in geoms])
        boxes = [(allp.min(0), allp.max(0))] + boxes
    bp = rb.data(b"".join(struct.pack("<4f4f", *lo, 0, *hi, 0) for lo, hi in boxes))
    smp = rb.data(struct.pack(f"<{len(geoms)}H", *range(len(geoms))))
    m = rb.alloc(0x30)
    rb.put(m, "<II", 0, 1)
    rb.put(m + 0x08, "<QHHI", gp, len(geoms), len(geoms), 0)
    rb.put(m + 0x18, "<QQ", bp, smp)
    rb.put(m + 0x28, "<IBBH", bone << 24, render_mask, 0, len(geoms))
    return m


def write_shader_group(rb: ResBuilder, n_shaders: int, tex_name: str = "quad_diffuse") -> int:
    shaders = []
    for _ in range(n_shaders):
        params = rb.alloc(16 * 2 + 16 + 4 * 2)
        tex = write_texture_ref(rb, tex_name)
        rb.put(params, "<BBHIQ", 0, 0, 0, 0, tex)
        rb.put(params + 16, "<BBHIQ", 1, 0, 0, 0, params + 32)
        rb.put(params + 32, "<4f", 1.0, 0.5, 0.25, 1.0)
        rb.put(params + 48, "<II", joaat("DiffuseSampler"), joaat("bumpiness"))
        sh = rb.alloc(0x30)
        rb.put(sh, "<QIIBBHHHI", params, joaat("normal_spec"), 0, 2, 0, 0x8000, 64, 72, joaat("normal_spec.sps"))
        rb.put(sh + 0x20, "<I", 0xFF01)
        shaders.append(sh)
    sp = rb.data(b"".join(struct.pack("<Q", q) for q in shaders))
    sg = rb.alloc(0x40)
    rb.put(sg, "<II", 0, 1)
    rb.put(sg + 0x10, "<QHH", sp, n_shaders, n_shaders)
    return sg


def write_drawable_base(rb: ResBuilder, p: int, models_high: list[int], bbox=((0, 0, 0), (1, 1, 0)),
                        skeleton: int = 0, n_shaders: int = 1, shader_group: bool = True) -> None:
    rb.put(p, "<IIQ", 0, 1, 0)
    rb.put(p + 0x10, "<QQ", write_shader_group(rb, n_shaders) if shader_group else 0, skeleton)
    lo, hi = np.array(bbox[0], dtype=np.float32), np.array(bbox[1], dtype=np.float32)
    c = (lo + hi) / 2
    rb.put(p + 0x20, "<4f", *c, float(np.linalg.norm(hi - lo) / 2))
    rb.put(p + 0x30, "<3f", *lo)
    rb.put(p + 0x40, "<3f", *hi)
    ml = rb.alloc(0x10)
    lp = rb.data(b"".join(struct.pack("<Q", q) for q in models_high))
    rb.put(ml, "<QHH", lp, len(models_high), len(models_high))
    rb.put(p + 0x50, "<Q", ml)
    rb.put(p + 0x70, "<4f", 50.0, 9998.0, 9998.0, 9998.0)
    rb.put(p + 0x80, "<4I", 0xFF01, 0, 0, 0)
    rb.put(p + 0xA0, "<Q", ml)


def build_ydr(name: str = "quad", idx: list[int] | None = None, version: int = 165) -> Resource:
    """Version 164 (old destruction drawables) has a small integer at 0xA8
    instead of the name pointer."""
    rb = ResBuilder()
    root = rb.alloc(0xD0)
    m = write_model(rb, [(QUAD_POS, idx or [0, 1, 2, 2, 3, 0])])
    write_drawable_base(rb, root, [m])
    if version >= 165:
        rb.put(root + 0xA8, "<Q", rb.string(name + ".#dr"))
    else:
        rb.put(root + 0xA8, "<Q", 0x2E0)
    return rb.resource(name + ".ydr", version)


def build_ydd(names: list[str]) -> Resource:
    rb = ResBuilder()
    root = rb.alloc(0x40)
    names = sorted(names, key=joaat)
    ds = []
    for i, n in enumerate(names):
        d = rb.alloc(0xD0)
        write_drawable_base(rb, d, [write_model(rb, [(QUAD_POS + i, [0, 1, 2, 2, 3, 0])])],
                            bbox=((i, i, i), (i + 1, i + 1, i)))
        rb.put(d + 0xA8, "<Q", rb.string(n))
        ds.append(d)
    hp = rb.data(b"".join(struct.pack("<I", joaat(n)) for n in names))
    dp = rb.data(b"".join(struct.pack("<Q", q) for q in ds))
    rb.put(root, "<IIQ", 0, 1, 0)
    rb.put(root + 0x20, "<QHH", hp, len(names), len(names))
    rb.put(root + 0x30, "<QHH", dp, len(names), len(names))
    return rb.resource("dict.ydd", 165)


def write_skeleton(rb: ResBuilder, bones: list[tuple[str, int, tuple, tuple]]) -> int:
    """bones: (name, parent, translation xyz, rotation quaternion xyzw)."""
    bp = rb.alloc(0x50 * len(bones))
    for i, (n, parent, t, q) in enumerate(bones):
        b = bp + i * 0x50
        rb.put(b, "<4f", *q)
        rb.put(b + 0x10, "<3f", *t)
        rb.put(b + 0x20, "<3f", 1, 1, 1)
        rb.put(b + 0x30, "<hh", -1, parent)
        rb.put(b + 0x38, "<Q", rb.string(n))
        rb.put(b + 0x40, "<HhH", 0, i, i)
    sk = rb.alloc(0x70)
    rb.put(sk, "<II", 0, 1)
    rb.put(sk + 0x20, "<Q", bp)
    rb.put(sk + 0x5C, "<HH", 1, len(bones))
    return sk


def build_yft(name: str = "frag") -> Resource:
    """Fragment whose second piece is bound to bone 1 (translated +2 on Z)."""
    rb = ResBuilder()
    root = rb.alloc(0x100)
    sk = write_skeleton(rb, [("root", -1, (0, 0, 0), (0, 0, 0, 1)), ("piece", 0, (0, 0, 2), (0, 0, 0, 1))])
    m0 = write_model(rb, [(QUAD_POS, [0, 1, 2, 2, 3, 0])], bone=0)
    m1 = write_model(rb, [(QUAD_POS, [0, 1, 2, 2, 3, 0])], bone=1)
    d = rb.alloc(0x150)
    write_drawable_base(rb, d, [m0, m1], bbox=((0, 0, 0), (1, 1, 2)), skeleton=sk)
    rb.put(root, "<IIQ", 0, 1, 0)
    rb.put(root + 0x20, "<4f", 0.5, 0.5, 1, 1.5)
    rb.put(root + 0x30, "<Q", d)
    rb.put(root + 0x58, "<Q", rb.string("pack:/" + name))
    return rb.resource(name + ".yft", 162)


# ---------------------------------------------------------------------------
# RBF


def rbf_parent_txds(pairs: list[tuple[str, str]]) -> bytes:
    out = bytearray(b"RBF0")
    names: list[str] = []

    def tag(name: str, typ: int) -> None:
        if name in names:
            out.extend(bytes([names.index(name), typ]))
        else:
            out.extend(bytes([len(names), typ]))
            out.extend(struct.pack("<H", len(name)) + name.encode())
            names.append(name)

    def open_(name: str) -> None:
        tag(name, 0)
        out.extend(b"\0" * 6)

    def close() -> None:
        out.extend(b"\xff\xff")

    def text(s: str) -> None:
        b = s.encode() + b"\0"
        out.extend(b"\xfd\xff" + struct.pack("<i", len(b)) + b)

    open_("CMapParentTxds")
    open_("txdRelationships")
    for p, c in pairs:
        open_("item")
        open_("parent")
        text(p)
        close()
        open_("child")
        text(c)
        close()
        close()
    close()
    close()
    return bytes(out)
