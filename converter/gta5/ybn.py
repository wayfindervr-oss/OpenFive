"""Static collision (YBN, ``phBound`` resources) -> triangles.

Layout notes (read from the data, cross-checked against CodeWalker's public
``GameFiles/Resources/Bounds.cs`` for field meaning; nothing copied):

``phBound`` (0x70 bytes) at the resource root: type u8 at 0x10 (0 sphere,
1 capsule, 3 box, 4 geometry, 8 BVH geometry, 10 composite, 12 disc,
13 cylinder), bounding box max at 0x20, min at 0x30 (vec3).

Composite (type 10): 0x70 ptr -> child pointers, 0x78 ptr -> child matrices
(64 bytes: three basis rows + translation row, x/y/z used), 0x90 ptr -> child
flags (u32 type flags, u32 include flags per child), 0xA0 u16 child count.

Geometry / BVH (types 4, 8): 0x88 ptr -> polygons (16 bytes each), 0x90 vec3
quantum, 0xA0 vec3 centre, 0xB0 ptr -> vertices (int16 x3, position =
centre + quantum * v), 0xD0 u32 vertex count, 0xD4 u32 polygon count.
Polygon type = low 3 bits of byte 0: 0 triangle (u16 vertex indices at
4/6/8, top bit is a flag), 1 sphere, 2 capsule, 3 box (four vertex indices
at 4/6/8/10: alternate corners of the box), 4 cylinder. Spheres, capsules
and cylinders (bollards, posts) are not converted.

Include flag 0x200 (PED) marks the children peds collide with: the map's
walkable geometry, including the smooth MAP_STAIRS ramps (type flag
0x40000000) laid over steps. Map bounds are in world space (GTA axes).

Materials (``parse_ybn_surfaces``; field meaning from CodeWalker's public
``BoundGeometry`` / ``BoundMaterial_s``): geometry 0xB8 ptr -> per-vertex
colours (u32 each), 0xF0 ptr -> materials (8 bytes each), 0xF8 ptr ->
material colours (u32 each), 0x118 ptr -> one material index byte per
polygon, 0x120 u8 material count, 0x121 u8 material colour count. A
material: Data1 bits 0-7 type (row of materials.dat), 8-15 procedural tag
(index into procedural.meta's procTagTable), 16-20 room, 21-23 ped density,
24-31 + Data2 bits 0-7 flags, Data2 bits 8-15 material colour index.
Colours are stored B, G, R, A (read from the data: Forum Drive's lawn reads
olive as BGR, (101, 102, 82) -> RGB (82, 102, 101) would be blue-grey, and
the plant infos' default ground colours are olive). The procedural tags of
the city live mostly in the ``ma@<name>`` bounds (no collision type or
include flags: material carriers for the procedural system; 300 sampled:
71 % of their polygons tagged) and in a few polygons of the main bounds
(0.3 %).
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

import numpy as np

PED = 0x200
MAP_STAIRS = 0x40000000


@dataclass
class Bounds:
    bb_min: tuple
    bb_max: tuple
    tris: list = field(default_factory=list)   # (n, 3, 3) float32 arrays, GTA world axes
    stats: dict = field(default_factory=dict)


def _ptr(s: bytes, o: int) -> int:
    v = struct.unpack_from("<Q", s, o)[0]
    return v & 0x0FFFFFFF if (v >> 28) == 5 else -1


def _box_tris(c: np.ndarray) -> np.ndarray:
    """Box polygon: its four vertices are alternate corners of the box
    (signs ---, ++-, +-+, -++ of the three half-axes; checked on dt1_13_0:
    the three axes so recovered are orthogonal, median |cos| 0.000, max 0.046).
    -> 12 triangles."""
    p0, p1, p2, p3 = c
    ctr = (p0 + p1 + p2 + p3) / 4.0
    a = (p1 + p2 - p0 - p3) / 4.0
    b = (p1 + p3 - p0 - p2) / 4.0
    d = (p2 + p3 - p0 - p1) / 4.0
    corners = np.array([ctr + sx * a + sy * b + sz * d for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)])
    f = [(0, 1, 3), (0, 3, 2), (4, 6, 7), (4, 7, 5), (0, 4, 5), (0, 5, 1), (2, 3, 7), (2, 7, 6),
         (0, 2, 6), (0, 6, 4), (1, 5, 7), (1, 7, 3)]
    return corners[np.array(f)].astype(np.float32)


def _geometry(s: bytes, p: int, xf: np.ndarray | None, out: Bounds) -> None:
    poly = _ptr(s, p + 0x88)
    verts = _ptr(s, p + 0xB0)
    q = np.array(struct.unpack_from("<3f", s, p + 0x90), np.float64)
    c = np.array(struct.unpack_from("<3f", s, p + 0xA0), np.float64)
    nv, npoly = struct.unpack_from("<II", s, p + 0xD0)
    if poly < 0 or verts < 0 or nv == 0 or npoly == 0:
        return
    v = np.frombuffer(s, np.int16, nv * 3, verts).reshape(nv, 3).astype(np.float64) * q + c
    if xf is not None:
        v = v @ xf[:3, :3] + xf[3, :3]
    raw = np.frombuffer(s, np.uint8, npoly * 16, poly).reshape(npoly, 16)
    kind = raw[:, 0] & 7
    idx = raw.view(np.uint16).reshape(npoly, 8)
    tri = kind == 0
    if tri.any():
        t = idx[tri][:, 2:5] & 0x7FFF
        ok = (t < nv).all(1)
        out.tris.append(v[t[ok]].astype(np.float32))
        out.stats["triangles"] = out.stats.get("triangles", 0) + int(ok.sum())
    boxes = np.nonzero(kind == 3)[0]
    for i in boxes:
        bi = idx[i, 2:6] & 0x7FFF
        if (bi < nv).all():
            out.tris.append(_box_tris(v[bi]))
    out.stats["boxes"] = out.stats.get("boxes", 0) + len(boxes)
    other = int(((kind != 0) & (kind != 3)).sum())
    if other:
        out.stats["skipped_primitives"] = out.stats.get("skipped_primitives", 0) + other


def parse_ybn(s: bytes, include: int = PED) -> Bounds:
    """Triangles (GTA world axes) of every part that collides with ``include``
    (default: peds)."""
    mx = struct.unpack_from("<3f", s, 0x20)
    mn = struct.unpack_from("<3f", s, 0x30)
    out = Bounds(mn, mx)
    t = s[0x10]
    if t in (4, 8):
        _geometry(s, 0, None, out)
    elif t == 10:
        ch = _ptr(s, 0x70)
        mt = _ptr(s, 0x78)
        fl = _ptr(s, 0x90)
        n = struct.unpack_from("<H", s, 0xA0)[0]
        for i in range(n):
            if fl >= 0:
                _f1, f2 = struct.unpack_from("<II", s, fl + 8 * i)
                if not f2 & include:
                    out.stats["children_excluded"] = out.stats.get("children_excluded", 0) + 1
                    continue
            p = _ptr(s, ch + 8 * i)
            if p < 0:
                continue
            xf = None
            if mt >= 0:
                m = np.array(struct.unpack_from("<16f", s, mt + 64 * i), np.float64).reshape(4, 4)
                if not np.allclose(m[:3, :3], np.eye(3)) or np.abs(m[3, :3]).max() > 1e-6:
                    xf = m
            if s[p + 0x10] in (4, 8):
                _geometry(s, p, xf, out)
            else:
                out.stats["children_other_type"] = out.stats.get("children_other_type", 0) + 1
    return out


@dataclass
class Surfaces:
    """Triangles of a bound with their material fields (GTA world axes)."""
    tris: np.ndarray        # (n, 3, 3) float32
    mtype: np.ndarray       # (n,) uint8 material type (materials.dat row)
    proc: np.ndarray        # (n,) uint8 procedural tag
    ground: np.ndarray      # (n, 3, 4) uint8 RGBA per corner (vertex colour, else material colour)
    has_ground: np.ndarray  # (n,) bool: the bound carries a colour for the triangle


def _geometry_surfaces(s: bytes, p: int, xf: np.ndarray | None, out: list) -> None:
    poly = _ptr(s, p + 0x88)
    verts = _ptr(s, p + 0xB0)
    nv, npoly = struct.unpack_from("<II", s, p + 0xD0)
    if poly < 0 or verts < 0 or nv == 0 or npoly == 0:
        return
    q = np.array(struct.unpack_from("<3f", s, p + 0x90), np.float64)
    c = np.array(struct.unpack_from("<3f", s, p + 0xA0), np.float64)
    v = np.frombuffer(s, np.int16, nv * 3, verts).reshape(nv, 3).astype(np.float64) * q + c
    if xf is not None:
        v = v @ xf[:3, :3] + xf[3, :3]
    raw = np.frombuffer(s, np.uint8, npoly * 16, poly).reshape(npoly, 16)
    tri = np.nonzero((raw[:, 0] & 7) == 0)[0]
    if len(tri) == 0:
        return
    t = raw.view(np.uint16).reshape(npoly, 8)[tri][:, 2:5] & 0x7FFF
    ok = (t < nv).all(1)
    tri, t = tri[ok], t[ok]
    nm, nmc = s[p + 0x120], s[p + 0x121]
    mats_p, mcol_p, pmi_p, vcol_p = _ptr(s, p + 0xF0), _ptr(s, p + 0xF8), _ptr(s, p + 0x118), _ptr(s, p + 0xB8)
    if mats_p < 0 or nm == 0:
        d = np.zeros((1, 2), np.uint32)
    else:
        d = np.frombuffer(s, np.uint32, nm * 2, mats_p).reshape(nm, 2)
    mi = np.frombuffer(s, np.uint8, npoly, pmi_p)[tri] if pmi_p >= 0 else np.zeros(len(tri), np.uint8)
    mi = np.minimum(mi, len(d) - 1)
    d1, d2 = d[mi, 0], d[mi, 1]
    n = len(tri)
    ground = np.zeros((n, 3, 4), np.uint8)
    has = np.zeros(n, bool)
    if vcol_p >= 0:
        vc = np.frombuffer(s, np.uint8, nv * 4, vcol_p).reshape(nv, 4)[:, [2, 1, 0, 3]]   # BGRA -> RGBA
        ground[:] = vc[t]
        has[:] = True
    elif mcol_p >= 0 and nmc:
        mc = np.frombuffer(s, np.uint8, nmc * 4, mcol_p).reshape(nmc, 4)[:, [2, 1, 0, 3]]
        ci = (d2 >> 8) & 0xFF
        okc = ci < nmc
        ground[okc] = mc[ci[okc]][:, None, :]
        has[okc] = True
    out.append(Surfaces(v[t].astype(np.float32), (d1 & 0xFF).astype(np.uint8), ((d1 >> 8) & 0xFF).astype(np.uint8),
                        ground, has))


def parse_ybn_surfaces(s: bytes) -> Surfaces:
    """Every triangle of every geometry part (any include flags: the ``ma@``
    material bounds have none) with its material type, procedural tag and
    ground colour."""
    parts: list[Surfaces] = []
    t = s[0x10]
    if t in (4, 8):
        _geometry_surfaces(s, 0, None, parts)
    elif t == 10:
        ch = _ptr(s, 0x70)
        mt = _ptr(s, 0x78)
        n = struct.unpack_from("<H", s, 0xA0)[0]
        for i in range(n):
            p = _ptr(s, ch + 8 * i)
            if p < 0 or s[p + 0x10] not in (4, 8):
                continue
            xf = None
            if mt >= 0:
                m = np.array(struct.unpack_from("<16f", s, mt + 64 * i), np.float64).reshape(4, 4)
                if not np.allclose(m[:3, :3], np.eye(3)) or np.abs(m[3, :3]).max() > 1e-6:
                    xf = m
            _geometry_surfaces(s, p, xf, parts)
    if not parts:
        return Surfaces(np.zeros((0, 3, 3), np.float32), np.zeros(0, np.uint8), np.zeros(0, np.uint8),
                        np.zeros((0, 3, 4), np.uint8), np.zeros(0, bool))
    return Surfaces(np.concatenate([x.tris for x in parts]), np.concatenate([x.mtype for x in parts]),
                    np.concatenate([x.proc for x in parts]), np.concatenate([x.ground for x in parts]),
                    np.concatenate([x.has_ground for x in parts]))


def header_box(s: bytes) -> tuple[tuple, tuple]:
    return struct.unpack_from("<3f", s, 0x30), struct.unpack_from("<3f", s, 0x20)
