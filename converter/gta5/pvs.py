"""Precomputed potentially-visible sets (PVS) for the Quest streamer (FORMATS.md "Visibility + headlights round
(11-06)").

From-region visibility, conservative by construction: a target (a streamed unit's box) is recorded as hidden from a
view cell (a box the camera can be anywhere in) only when it is *proved* that every segment from any point of the
cell to any point of the target crosses one of GTA V's own occluders (the ``*_occl_*`` ymaps' boxOccluders and
occludeModels, ``occluders.bin``). Everything not proved hidden stays drawn.

The proof (no sampling, no tolerance):
* For a convex occluder O, the points x hidden from a point p (segment p-x meets O) form a convex set, and so do the
  points p from which a fixed x is hidden (the two are the same statement with p and x swapped; see the round's
  FORMATS section for the two-line argument). So "every segment from box V to box T meets O" holds exactly when the
  64 segments between their corners meet O.
* Occluders used as convex sets: each boxOccluder (an oriented box) and each triangle of an occludeModel (a flat
  convex set). A model as a whole is not assumed convex or closed.
* Fusion of several occluders: V and T are split (the larger box along its longest axis) and every pair of parts must
  be hidden, each by any single occluder. A part pair whose centre segment meets no occluder at all is a visible
  pair (an actual unobstructed segment), so the target is visible; past the split budget the target is kept visible.

Geometry is in Godot space (GTA (x, y, z) -> Godot (x, z, -y)); boxes are (lo, hi) float64 triples.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

MAGIC = b"QPVS"
VERSION = 1

# corner order of build_quest_occluders.BOX_TRIS (index = sx * 4 + sy * 2 + sz)
_BOX_TRIS = np.array([
    [0, 1, 3], [0, 3, 2], [4, 6, 7], [4, 7, 5], [0, 4, 5], [0, 5, 1],
    [2, 3, 7], [2, 7, 6], [0, 2, 6], [0, 6, 4], [1, 5, 7], [1, 7, 3],
], dtype=np.int64).reshape(-1)


@dataclass
class Occluders:
    """Convex occluders: oriented boxes (centre, unit axes as rows, half extents) and triangles, with their AABBs and
    a 2D grid (Godot x / z) over those AABBs."""
    box_c: np.ndarray = field(default_factory=lambda: np.zeros((0, 3)))
    box_r: np.ndarray = field(default_factory=lambda: np.zeros((0, 3, 3)))
    box_h: np.ndarray = field(default_factory=lambda: np.zeros((0, 3)))
    tri: np.ndarray = field(default_factory=lambda: np.zeros((0, 3, 3)))
    lo: np.ndarray = field(default_factory=lambda: np.zeros((0, 3)))   # boxes first, then triangles
    hi: np.ndarray = field(default_factory=lambda: np.zeros((0, 3)))
    grid: float = 64.0
    cells: dict = field(default_factory=dict)

    @property
    def n_box(self) -> int:
        return len(self.box_c)

    def finish(self) -> "Occluders":
        bl, bh = _box_aabb(self.box_c, self.box_r, self.box_h)
        tl = self.tri.min(axis=1) if len(self.tri) else np.zeros((0, 3))
        th = self.tri.max(axis=1) if len(self.tri) else np.zeros((0, 3))
        self.lo = np.concatenate([bl, tl])
        self.hi = np.concatenate([bh, th])
        self.cells = {}
        g = self.grid
        for i in range(len(self.lo)):
            for gx in range(int(math.floor(self.lo[i, 0] / g)), int(math.floor(self.hi[i, 0] / g)) + 1):
                for gz in range(int(math.floor(self.lo[i, 2] / g)), int(math.floor(self.hi[i, 2] / g)) + 1):
                    self.cells.setdefault((gx, gz), []).append(i)
        self.cells = {k: np.asarray(v, dtype=np.int64) for k, v in self.cells.items()}
        return self

    def near(self, lo: np.ndarray, hi: np.ndarray) -> np.ndarray:
        """Indices of the occluders whose AABB meets the box [lo, hi]."""
        g = self.grid
        found = []
        for gx in range(int(math.floor(lo[0] / g)), int(math.floor(hi[0] / g)) + 1):
            for gz in range(int(math.floor(lo[2] / g)), int(math.floor(hi[2] / g)) + 1):
                c = self.cells.get((gx, gz))
                if c is not None:
                    found.append(c)
        if not found:
            return np.zeros(0, dtype=np.int64)
        idx = np.unique(np.concatenate(found))
        m = np.all(self.lo[idx] <= hi, axis=1) & np.all(self.hi[idx] >= lo, axis=1)
        return idx[m]


def _box_aabb(c: np.ndarray, r: np.ndarray, h: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    if len(c) == 0:
        return np.zeros((0, 3)), np.zeros((0, 3))
    ext = np.einsum("nij,ni->nj", np.abs(r), h)   # sum over the box axes of |axis| x half extent
    return c - ext, c + ext


SHRINK = 0.02


def occluders_from_soups(soups: list[tuple[np.ndarray, np.ndarray]], min_side: float = 0.0,
                         shrink: float = SHRINK) -> Occluders:
    """Occluders from occluders.bin tiles [(verts (V, 3), idx (I,))]: each 8-vertex block whose 36 indices are
    BOX_TRIS is a box, every other triangle stays a triangle. Each is shrunk by `shrink` m (boxes: half extents;
    triangles: towards their centroid) so a segment that only grazes one (float rounding) is not counted as blocked."""
    bc, br, bh, tris = [], [], [], []
    for verts, idx in soups:
        v = np.asarray(verts, dtype=np.float64)
        ix = np.asarray(idx, dtype=np.int64)
        i = 0
        n = len(ix)
        while i < n:
            base = int(ix[i])
            if i + 36 <= n and base + 8 <= len(v) and np.array_equal(ix[i:i + 36] - base, _BOX_TRIS):
                c8 = v[base:base + 8]
                ax = np.stack([c8[4] - c8[0], c8[2] - c8[0], c8[1] - c8[0]])
                ln = np.linalg.norm(ax, axis=1)
                if np.all(ln * 0.5 > shrink):
                    bc.append(c8.mean(axis=0))
                    br.append(ax / ln[:, None])
                    bh.append(ln * 0.5 - shrink)
                i += 36
                continue
            if i + 3 <= n:
                t = v[ix[i:i + 3]]
                if np.linalg.norm(np.cross(t[1] - t[0], t[2] - t[0])) > 1e-9:
                    g = t.mean(axis=0)
                    rr = np.linalg.norm(t - g, axis=1)
                    if rr.min() > shrink * 2.0:
                        tris.append(g + (t - g) * (1.0 - shrink / rr)[:, None])
            i += 3
    o = Occluders(np.asarray(bc).reshape(-1, 3), np.asarray(br).reshape(-1, 3, 3), np.asarray(bh).reshape(-1, 3),
                  np.asarray(tris).reshape(-1, 3, 3))
    if min_side > 0.0 and o.n_box:
        keep = np.sort(o.box_h, axis=1)[:, 1] * 2.0 >= min_side
        o.box_c, o.box_r, o.box_h = o.box_c[keep], o.box_r[keep], o.box_h[keep]
    return o.finish()


def seg_box(p: np.ndarray, x: np.ndarray, c: np.ndarray, r: np.ndarray, h: np.ndarray) -> np.ndarray:
    """(S, K): whether segment s (p[s] -> x[s]) meets oriented box k (closed slab test)."""
    if len(c) == 0:
        return np.zeros((len(p), 0), dtype=bool)
    # into each box's frame: (S, K, 3)
    pl = np.einsum("kij,skj->ski", r, p[:, None, :] - c[None, :, :])
    xl = np.einsum("kij,skj->ski", r, x[:, None, :] - c[None, :, :])
    d = xl - pl
    hh = h[None, :, :]
    with np.errstate(divide="ignore", invalid="ignore"):
        inv = 1.0 / d
        t1 = (-hh - pl) * inv
        t2 = (hh - pl) * inv
    tn = np.minimum(t1, t2)
    tf = np.maximum(t1, t2)
    par = np.abs(d) < 1e-12
    # a segment parallel to a slab: inside it or not at all
    inside = np.abs(pl) <= hh
    tn = np.where(par, np.where(inside, -np.inf, np.inf), tn)
    tf = np.where(par, np.where(inside, np.inf, -np.inf), tf)
    t0 = np.maximum(tn.max(axis=2), 0.0)
    t1m = np.minimum(tf.min(axis=2), 1.0)
    return t0 <= t1m


def seg_tri(p: np.ndarray, x: np.ndarray, tri: np.ndarray) -> np.ndarray:
    """(S, K): whether segment s meets triangle k (Moller-Trumbore, closed; a coplanar segment counts as missing)."""
    if len(tri) == 0:
        return np.zeros((len(p), 0), dtype=bool)
    a, b, cc = tri[:, 0], tri[:, 1], tri[:, 2]
    e1 = (b - a)[None]
    e2 = (cc - a)[None]
    d = (x - p)[:, None, :]
    pv = np.cross(d, e2)
    det = np.einsum("skj,skj->sk", np.broadcast_to(e1, pv.shape), pv)
    ok = np.abs(det) > 1e-12
    with np.errstate(divide="ignore", invalid="ignore"):
        inv = np.where(ok, 1.0 / det, 0.0)
    tv = p[:, None, :] - a[None]
    u = np.einsum("skj,skj->sk", tv, pv) * inv
    q = np.cross(tv, np.broadcast_to(e1, tv.shape))
    v = np.einsum("skj,skj->sk", np.broadcast_to(d, q.shape), q) * inv
    t = np.einsum("skj,skj->sk", np.broadcast_to(e2, q.shape), q) * inv
    return ok & (u >= 0.0) & (v >= 0.0) & (u + v <= 1.0) & (t >= 0.0) & (t <= 1.0)


def _blocks(occ: Occluders, cand: np.ndarray, p: np.ndarray, x: np.ndarray) -> np.ndarray:
    """(S, len(cand)) segment-occluder hits."""
    nb = occ.n_box
    cb = cand[cand < nb]
    ct = cand[cand >= nb] - nb
    hb = seg_box(p, x, occ.box_c[cb], occ.box_r[cb], occ.box_h[cb])
    ht = seg_tri(p, x, occ.tri[ct])
    return np.concatenate([hb, ht], axis=1)


def corners(lo: np.ndarray, hi: np.ndarray) -> np.ndarray:
    return np.array([[lo[0] if i & 4 == 0 else hi[0], lo[1] if i & 2 == 0 else hi[1], lo[2] if i & 1 == 0 else hi[2]]
                     for i in range(8)], dtype=np.float64)


@dataclass
class Budget:
    nodes: int = 0
    max_nodes: int = 400


def hidden(occ: Occluders, vlo, vhi, tlo, thi, budget: Budget | None = None, cand: np.ndarray | None = None,
           min_v: float = 1.0, min_t: float = 2.0) -> bool:
    """Whether box T is proved hidden from every point of box V (see the module docstring)."""
    vlo, vhi, tlo, thi = (np.asarray(a, dtype=np.float64) for a in (vlo, vhi, tlo, thi))
    if budget is None:
        budget = Budget()
    if np.all(tlo <= vhi) and np.all(thi >= vlo):
        return False   # the boxes overlap: a zero-length segment
    ulo = np.minimum(vlo, tlo)
    uhi = np.maximum(vhi, thi)
    if cand is None:
        cand = occ.near(ulo, uhi)
    else:
        m = np.all(occ.lo[cand] <= uhi, axis=1) & np.all(occ.hi[cand] >= ulo, axis=1)
        cand = cand[m]
    if len(cand) == 0:
        return False
    return _hidden(occ, vlo, vhi, tlo, thi, cand, budget, min_v, min_t)


def _hidden(occ, vlo, vhi, tlo, thi, cand, budget, min_v, min_t) -> bool:
    budget.nodes += 1
    if budget.nodes > budget.max_nodes:
        return False
    cv = corners(vlo, vhi)
    ct = corners(tlo, thi)
    p = np.repeat(cv, 8, axis=0)
    x = np.tile(ct, (8, 1))
    # the centre segment first: unobstructed = a visible pair of parts
    pc = ((vlo + vhi) * 0.5)[None]
    xc = ((tlo + thi) * 0.5)[None]
    hit_c = _blocks(occ, cand, pc, xc)[0]
    if not hit_c.any():
        return False
    hits = _blocks(occ, cand, p, x)
    if hits.all(axis=0).any():
        return True
    # only occluders the parts' segments touch can matter below: those hit by any of the 64 or the centre
    sub = cand[hits.any(axis=0) | hit_c]
    sv = vhi - vlo
    st = thi - tlo
    can_v = sv.max() > min_v
    can_t = st.max() > min_t
    if not can_v and not can_t:
        return False
    split_v = can_v and (not can_t or np.linalg.norm(sv) >= np.linalg.norm(st))
    if split_v:
        k = int(np.argmax(sv))
        mid = (vlo[k] + vhi[k]) * 0.5
        a_hi = vhi.copy()
        a_hi[k] = mid
        b_lo = vlo.copy()
        b_lo[k] = mid
        return (_hidden(occ, vlo, a_hi, tlo, thi, _cut(occ, sub, vlo, a_hi, tlo, thi), budget, min_v, min_t)
                and _hidden(occ, b_lo, vhi, tlo, thi, _cut(occ, sub, b_lo, vhi, tlo, thi), budget, min_v, min_t))
    k = int(np.argmax(st))
    mid = (tlo[k] + thi[k]) * 0.5
    a_hi = thi.copy()
    a_hi[k] = mid
    b_lo = tlo.copy()
    b_lo[k] = mid
    return (_hidden(occ, vlo, vhi, tlo, a_hi, _cut(occ, sub, vlo, vhi, tlo, a_hi), budget, min_v, min_t)
            and _hidden(occ, vlo, vhi, b_lo, thi, _cut(occ, sub, vlo, vhi, b_lo, thi), budget, min_v, min_t))


def _cut(occ: Occluders, cand: np.ndarray, vlo, vhi, tlo, thi) -> np.ndarray:
    ulo = np.minimum(vlo, tlo)
    uhi = np.maximum(vhi, thi)
    m = np.all(occ.lo[cand] <= uhi, axis=1) & np.all(occ.hi[cand] >= ulo, axis=1)
    return cand[m]


# --- view cells -------------------------------------------------------------------------------------------------

@dataclass
class ViewCell:
    """A slab of a ground grid cell (Godot x / z), the camera anywhere in [lo, hi] (the bake's box: the cell dilated
    by `dilate` m, its height band). The runtime uses the slab only while the camera is inside the cell (undilated)
    and the slab's band, and the probes inside the dilated box."""
    cx: int
    cz: int
    ylo: float
    yhi: float
    lo: np.ndarray
    hi: np.ndarray


def view_cells(points_godot: np.ndarray, cell: float, below: float = -0.3, above: float = 7.0, gap: float = 6.0,
               dilate: float = 1.0) -> list[ViewCell]:
    """Cells holding the places the player can be (road / ped-path points, Godot space, ground height), one slab per
    cluster of ground heights (a gap of more than `gap` m splits a cluster: a bridge over a street). The slab spans
    `below` m under the cluster's lowest point (negative: over it; the default keeps the slab 0.3 m over the ground,
    an eye lower than that falls back to no PVS) to `above` m over its highest (eyes on foot, in a car, on a bus, the
    rain probe 2 m over the camera: VehicleReflections / QuestEnvironment's wet probe follow the camera)."""
    by: dict[tuple[int, int], list[float]] = {}
    for q in np.asarray(points_godot, dtype=np.float64):
        k = (int(math.floor(q[0] / cell)), int(math.floor(q[2] / cell)))
        by.setdefault(k, []).append(float(q[1]))
    out: list[ViewCell] = []
    for (cx, cz), ys in sorted(by.items()):
        ys = sorted(ys)
        groups = [[ys[0]]]
        for y in ys[1:]:
            if y - groups[-1][-1] > gap:
                groups.append([y])
            else:
                groups[-1].append(y)
        for g in groups:
            ylo, yhi = g[0] - below, g[-1] + above
            lo = np.array([cx * cell - dilate, ylo - dilate, cz * cell - dilate])
            hi = np.array([(cx + 1) * cell + dilate, yhi + dilate, (cz + 1) * cell + dilate])
            out.append(ViewCell(cx, cz, ylo, yhi, lo, hi))
    return out


def densify(points: np.ndarray, edges: list[tuple[int, int]], step: float) -> np.ndarray:
    """Points along each edge every `step` m (a path link crosses cells between its nodes)."""
    pts = [np.asarray(points, dtype=np.float64)]
    for a, b in edges:
        pa, pb = pts[0][a], pts[0][b]
        n = int(np.linalg.norm(pb - pa) / step)
        if n > 0:
            t = (np.arange(1, n + 1) / (n + 1))[:, None]
            pts.append(pa + (pb - pa) * t)
    return np.concatenate(pts)


# --- file -------------------------------------------------------------------------------------------------------

@dataclass
class PvsData:
    cell: float
    unit_ids: list[str]
    unit_aabb: np.ndarray            # (U, 6) the bake's boxes (lo, hi): the runtime culls a unit only if it still fits
    cells: list[ViewCell]
    hidden: list[np.ndarray]         # per cell: unit indices


def write_pvs(path: Path, d: PvsData) -> int:
    buf = bytearray(MAGIC + struct.pack("<IfIII", VERSION, d.cell, len(d.unit_ids), len(d.cells),
                                        int(sum(len(h) for h in d.hidden))))
    for uid, bb in zip(d.unit_ids, d.unit_aabb):
        b = uid.encode("utf-8")
        buf += struct.pack("<H", len(b)) + b + struct.pack("<6f", *[float(v) for v in bb])
    first = 0
    for c, h in zip(d.cells, d.hidden):
        buf += struct.pack("<iiffII", c.cx, c.cz, c.ylo, c.yhi, first, len(h))
        first += len(h)
    for h in d.hidden:
        buf += np.asarray(h, dtype="<u4").tobytes()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(bytes(buf))
    return len(buf)


def read_pvs(path: Path) -> PvsData:
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError("not a PVS file")
    ver, cell, nu, nc, nh = struct.unpack_from("<IfIII", data, 4)
    if ver != VERSION:
        raise ValueError(f"PVS version {ver}")
    o = 24
    ids, boxes = [], []
    for _ in range(nu):
        (ln,) = struct.unpack_from("<H", data, o)
        o += 2
        ids.append(data[o:o + ln].decode("utf-8"))
        o += ln
        boxes.append(struct.unpack_from("<6f", data, o))
        o += 24
    cells, spans = [], []
    for _ in range(nc):
        cx, cz, ylo, yhi, first, n = struct.unpack_from("<iiffII", data, o)
        o += 24
        cells.append(ViewCell(cx, cz, ylo, yhi, np.zeros(3), np.zeros(3)))
        spans.append((first, n))
    allh = np.frombuffer(data, dtype="<u4", count=nh, offset=o)
    hidden = [allh[f:f + n].copy() for f, n in spans]
    return PvsData(cell, ids, np.asarray(boxes, dtype=np.float64).reshape(-1, 6), cells, hidden)
