"""Navigation meshes (YNV, ``navmeshes*.rpf/navmesh[X][Y].ynv``): where peds walk.

Layout (CodeWalker's public ``Nav.cs`` (MIT, (c) 2016 Neodymium) and
``YnvFile.cs`` read for behaviour, checked on the install; resource version 2)::

    0x10 u32 content flags (1 polygons, 2 portals, 4 vehicle), 0x14 u32 version (0x10011)
    0x20 matrix (64 bytes), 0x60 vec3 AABB size
    0x70 u64 vertices list, 0x80 u64 indices list, 0x88 u64 edges list, 0x90 u32 index count
    0x94 u32 adjacent area count + 32 u32 adjacent area ids
    0x118 u64 polys list, 0x120 u64 sector tree, 0x128 u64 portals, 0x130 u64 portal links
    0x138 u32 vertex, poly count, area id (x + 100 y), total bytes, point, portal, portal link counts
    0x160 u32 0x85CB3561 for grid meshes (0 for vehicle meshes)

* Lists (48 bytes): u32 vft, u32 1, u32 item count, u32, u64 parts, u64 part
  offsets, u32 part count; a part (16 bytes) = u64 items, u32 count.
* Vertex: u16 x3, position = sector-tree AABB min + v / 65535 x AABB size.
* Edge (8 bytes) per polygon index: two u32 ``area index (5 bits) | poly id
  (14 bits, 0x3FFF = none) << 5 | ...``; the second half names the
  neighbouring polygon across that edge (area index into the adjacent ids).
* Poly (48 bytes): u16 flags0, u16 index count << 5, u16 first index, u16 area,
  16 unused bytes, s16 cell AABB x6 (/ 4), u32 flags1, u32 flags2, u32 part
  flags. Flags (CodeWalker's names): flags0 1/2 avoid, 4 footpath (pavement),
  8 underground, 64 steep slope, 128 water; flags1 32 has path node, 64
  interior, 512 flat ground, 1024 road, 2048 cell edge, 4096 train track,
  8192 shallow water, 16384 / 32768 footpath variants, 65536 mall;
  flags2 bits 0-7 / 8-15 centroid x / y in the cell (/ 256), 16-23 slopes.
* Sector tree (96-byte nodes: vec4 min, vec4 max, cell AABB, data pointer,
  4 children) holds the special points (u16 x3, u8 angle, u8 type: cover and
  climb points).

The navmesh grid: 150 m cells named by 50 m indices, ``navmesh[ix][iy]`` with
min corner ``(ix x 50 - 6000, iy x 50 - 6000)`` (checked: [102][102] is
-900..-750).
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

import numpy as np

from .rsc7 import ROOT, ResourceReader

POLY_DTYPE = np.dtype([
    ("flags0", "<u2"), ("index_flags", "<u2"), ("index_id", "<u2"), ("area", "<u2"),
    ("unused", "<u4", (4,)), ("aabb", "<i2", (6,)), ("flags1", "<u4"), ("flags2", "<u4"), ("part", "<u4"),
])
assert POLY_DTYPE.itemsize == 48

F0_FOOTPATH = 4
F0_UNDERGROUND = 8
F0_STEEP = 64
F0_WATER = 128
F1_INTERIOR = 64
F1_ROAD = 1024
F1_TRAIN = 4096
F1_SHALLOW_WATER = 8192
F1_FOOTPATH_A = 16384
F1_FOOTPATH_B = 32768
F1_MALL = 65536

GRID_ORIGIN = -6000.0
GRID_STEP = 50.0
CELL_SIZE = 150.0


@dataclass
class NavMesh:
    area_id: int
    content_flags: int
    aabb_min: tuple[float, float, float]
    aabb_size: tuple[float, float, float]
    vertices: np.ndarray  # (n, 3) float32, world
    indices: np.ndarray  # (m,) uint16
    edges: np.ndarray  # (m, 2) uint32 (raw edge halves)
    polys: np.ndarray  # POLY_DTYPE
    adjacent_areas: list[int]
    portal_count: int = 0
    points: list[tuple[float, float, float, int, int]] = field(default_factory=list)  # x, y, z, angle, type

    @property
    def is_vehicle(self) -> bool:
        return bool(self.content_flags & 4)

    def poly_vertices(self, i: int) -> np.ndarray:
        p = self.polys[i]
        n = int(p["index_flags"]) >> 5
        s = int(p["index_id"])
        return self.vertices[self.indices[s:s + n]]

    def poly_neighbours(self, i: int) -> list[tuple[int, int]]:
        """(area id, poly index) across each edge of poly i (0x3FFF = none skipped)."""
        p = self.polys[i]
        n = int(p["index_flags"]) >> 5
        s = int(p["index_id"])
        out = []
        for e in self.edges[s:s + n]:
            v = int(e[1])
            pid = (v >> 5) & 0x3FFF
            ai = v & 0x1F
            if pid == 0x3FFF or ai >= len(self.adjacent_areas):
                continue
            out.append((self.adjacent_areas[ai], pid))
        return out

    def centroids(self) -> np.ndarray:
        c = np.zeros((len(self.polys), 3), dtype=np.float32)
        for i in range(len(self.polys)):
            c[i] = self.poly_vertices(i).mean(0)
        return c


def _list(rr: ResourceReader, p: int, item: np.dtype | str, width: int) -> np.ndarray:
    """A NavMeshList: parts of items back to back (count checked)."""
    dt = np.dtype(item)
    if p == 0:
        return np.zeros(0, dtype=dt)
    _vft, _one, count, _u, parts_p, _offs_p, nparts = rr.unpack("<IIIIQQI", p)
    chunks = []
    total = 0
    for k in range(nparts):
        ip, ic = rr.unpack("<QI", parts_p + 16 * k)
        if ic:
            chunks.append(rr.array(ip, dt, ic))
            total += ic
    if total != count:
        raise ValueError(f"navmesh list: parts hold {total} items, header says {count}")
    return np.concatenate(chunks) if chunks else np.zeros(0, dtype=dt)


def parse_ynv(res) -> NavMesh:
    rr = ResourceReader.of(res)
    cflags, version = rr.unpack("<II", ROOT + 0x10)
    size = rr.unpack("<3f", ROOT + 0x60)
    vp, = rr.unpack("<Q", ROOT + 0x70)
    ip, ep, n_idx = rr.unpack("<QQI", ROOT + 0x80)
    adj = rr.unpack("<33I", ROOT + 0x94)
    pp, sp, portp, _plp = rr.unpack("<QQQQ", ROOT + 0x118)
    nv, npoly, area, _tb, _npts, nport, _npl = rr.unpack("<7I", ROOT + 0x138)
    if adj[0] > 32:
        raise ValueError(f"adjacent area count {adj[0]}")
    tree_min = rr.unpack("<3f", sp) if sp else (0.0, 0.0, 0.0)
    vq = _list(rr, vp, np.dtype([("v", "<u2", (3,))]), 6)["v"] if vp else np.zeros((0, 3), np.uint16)
    if nv and len(vq) != nv:
        raise ValueError(f"vertex count {len(vq)} != {nv}")
    verts = (np.array(tree_min, np.float32) + vq.astype(np.float32) / 65535.0 * np.array(size, np.float32))
    indices = _list(rr, ip, "<u2", 2)
    edges = _list(rr, ep, np.dtype([("e", "<u4", (2,))]), 8)["e"] if ep else np.zeros((0, 2), np.uint32)
    polys = _list(rr, pp, POLY_DTYPE, 48)
    if npoly and len(polys) != npoly:
        raise ValueError(f"poly count {len(polys)} != {npoly}")
    if len(indices) != n_idx or len(edges) != len(indices):
        raise ValueError(f"indices {len(indices)} / edges {len(edges)} / header {n_idx}")
    ends = polys["index_id"].astype(np.int64) + (polys["index_flags"].astype(np.int64) >> 5)
    if len(polys) and int(ends.max()) > len(indices):
        raise ValueError("polygon indices beyond the index list")
    if len(indices) and int(indices.max()) >= len(verts):
        raise ValueError("index beyond the vertex list")
    nm = NavMesh(area, cflags, tuple(tree_min), tuple(size), verts.astype(np.float32), indices, edges, polys,
                 list(adj[1:1 + adj[0]]), nport)
    # special points in the sector tree
    stack = [sp] if sp else []
    seen = 0
    while stack:
        s = stack.pop()
        seen += 1
        if seen > 100000:
            raise ValueError("sector tree loop")
        mn = rr.unpack("<3f", s)
        mx = rr.unpack("<3f", s + 16)
        dp, c1, c2, c3, c4 = rr.unpack("<QQQQQ", s + 0x2C)
        if dp:
            _start, _u, _pids_p, pts_p, _npids, npts = rr.unpack("<IIQQHH", dp)
            if npts:
                raw = rr.bytes_at(pts_p, 8 * npts)
                for k in range(npts):
                    x, y, z, ang, typ = struct.unpack_from("<HHHBB", raw, 8 * k)
                    nm.points.append((tree_min[0] + x / 65535.0 * size[0], tree_min[1] + y / 65535.0 * size[1],
                                      tree_min[2] + z / 65535.0 * size[2], ang, typ))
        stack.extend(c for c in (c1, c2, c3, c4) if c)
    return nm


def cell_name(x: float, y: float) -> str:
    """navmesh[ix][iy].ynv holding GTA point (x, y)."""
    ix = int((x - GRID_ORIGIN) // CELL_SIZE) * 3
    iy = int((y - GRID_ORIGIN) // CELL_SIZE) * 3
    return f"navmesh[{ix}][{iy}].ynv"
