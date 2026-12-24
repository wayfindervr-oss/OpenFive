"""Path nodes (YND, ``paths.rpf/nodes<area>.ynd``): the road and pavement graph.

Layout (CodeWalker's public ``Node.cs`` (MIT, (c) 2016 Neodymium) and
``YndFile.cs`` read for behaviour, checked on the install; resource version 1)::

    0x00 pgBase (vtable, 1, pages_info)
    0x10 u64 nodes, u32 count, u32 vehicle node count, u32 ped node count
    0x28 u64 links, u32 link count
    0x38 u64 junctions, 0x40 u64 junction heightmap bytes
    0x50 u64 junction refs, u16 ref count, u16 ref count
    0x60 u32 junction count, u32 heightmap byte count
    Node (40 bytes):   0x10 u16 area, u16 id, u32 street name hash, u16, u16 first link,
                       0x1C s16 x / 4, s16 y / 4, u8 flags0, u8 flags1, 0x22 s16 z / 32,
                       0x24 u8 flags2, u8 link count << 3 | flags5, u8 flags3, u8 flags4
    Link (8 bytes):    u16 area, u16 node id, u8 flags0, u8 flags1, u8 flags2, u8 length
    Junction (12):     s16 max z / 32, s16 x / 4, s16 y / 4, s16 min z / 32,
                       u16 heightmap offset, u8 dim x, u8 dim y
    JunctionRef (8):   u16 area, u16 node id, u16 junction index, u16

Flags (bit meanings as CodeWalker names them; the speed and lane fields are
what the traffic uses):

* node flags0: 8 off-road, 32 no big vehicles, 128 cannot go left;
  flags1: 1 slip road, 2 / 4 indicate keep left / right, 128 left turns
  only, bits 3-7 "special" (2 parking, 10 ped road crossing, 14 ped assisted
  movement, 15 traffic-light junction stop, 16 stop sign, 17 caution, 18 ped
  crossing without waiting, 19 emergency only, 20 off-road junction);
  flags2: 1 no GPS, 4 junction, 16 / 128 switched off, 64 highway;
  flags3: 1 tunnel, bits 1-7 heuristic; flags4: bits 0-3 density, 4-6
  dead-endness; flags5 (low 3 bits of the link-count byte): bits 1-2 speed
  (0 slow, 1 normal, 2 fast, 3 faster).
* link flags0: 1 GPS both ways, bits 1-2 tilt? (unused here);
  flags1: 2 narrow road, bits 4-6 lane offset (/ 7 x 0.5 lane widths),
  bit 7 negative offset; flags2: 1 don't use for navigation, 2 shortcut,
  bits 2-4 lanes backward, bits 5-7 lanes forward.

Junction records (CodeWalker's ``YndJunction`` / ``YndJunctionHeightmap``, read for behaviour): the position is
the heightmap grid's first sample (its minimum x / y corner), samples 2 m apart, ``dim x`` per row and ``dim y``
rows, row-major from the record's heightmap offset; a byte maps linearly from min z (0) to max z (255). A junction
ref ties one node (area, id) to a record. On the install a record's grid covers the junction's roadway around its
node (Legion's (172.5, -818.2) hub: 25 x 27 samples, 48 x 52 m, the node at its centre), so its extent is the
junction's box. Right of way: the YND has no give-way flag; it has the special types (15 traffic-light junction
stop, 16 stop sign, 17 caution), the junction flag and "cannot go left" (flags0 128: on the approach node before a
junction; 371 of the island's 389 have a junction node next, 303 are traffic-light stops). "Left turns only"
(flags1 128) shares its bit with the special type's top bit (specials 16-20): no node with a special under 16
carries it on this install, so it is not read.

Vehicle nodes come first (``count - ped count``). Areas are a 32 x 32 grid
of 512 m cells from (-8192, -8192): ``area = ix + 32 iy``.
"""

from __future__ import annotations

import heapq
import math
import struct
from dataclasses import dataclass, field

from .rsc7 import ROOT, ResourceReader

AREA_SIZE = 512.0
AREA_ORIGIN = -8192.0

SPECIAL_NAMES = {0: "none", 2: "parking", 10: "ped_crossing", 14: "ped_assisted", 15: "traffic_light",
                 16: "stop_sign", 17: "caution", 18: "ped_crossing_nowait", 19: "emergency_only",
                 20: "offroad_junction"}
PED_SPECIALS = (10, 14, 18)


def area_of(x: float, y: float) -> int:
    ix = int(math.floor((x - AREA_ORIGIN) / AREA_SIZE))
    iy = int(math.floor((y - AREA_ORIGIN) / AREA_SIZE))
    return ix + 32 * iy


@dataclass
class YndLink:
    area: int
    node: int
    flags: tuple[int, int, int]
    length: int

    @property
    def lanes_forward(self) -> int:
        return (self.flags[2] >> 5) & 7

    @property
    def lanes_backward(self) -> int:
        return (self.flags[2] >> 2) & 7

    @property
    def lane_offset(self) -> float:
        """Centre-line offset in lane widths (+ = right of travel)."""
        v = (self.flags[1] >> 4) & 7
        return v / 7.0 * (-0.5 if self.flags[1] & 0x80 else 0.5)

    @property
    def narrow(self) -> bool:
        return bool(self.flags[1] & 2)

    @property
    def dont_use(self) -> bool:
        return bool(self.flags[2] & 1)

    @property
    def shortcut(self) -> bool:
        return bool(self.flags[2] & 2)


@dataclass
class PathNode:
    area: int
    id: int
    pos: tuple[float, float, float]
    street: int
    vehicle: bool
    flags: tuple[int, int, int, int, int]
    links: list[tuple[int, int, int]] = field(default_factory=list)  # (area, id, length)
    flags5: int = 0
    link_info: list[YndLink] = field(default_factory=list)
    junction: int = -1  # index into the file's junctions (junction refs)
    jrec: YndJunction | None = None  # that record

    @property
    def speed(self) -> int:
        return (self.flags5 >> 1) & 3

    @property
    def special(self) -> int:
        return self.flags[1] >> 3

    @property
    def is_junction(self) -> bool:
        return bool(self.flags[2] & 4)

    @property
    def switched_off(self) -> bool:
        return bool(self.flags[2] & (16 | 128))

    @property
    def highway(self) -> bool:
        return bool(self.flags[2] & 64)

    @property
    def tunnel(self) -> bool:
        return bool(self.flags[3] & 1)

    @property
    def density(self) -> int:
        return self.flags[4] & 15

    @property
    def offroad(self) -> bool:
        return bool(self.flags[0] & 8)

    @property
    def is_ped(self) -> bool:
        return self.special in PED_SPECIALS

    @property
    def cannot_go_left(self) -> bool:
        return bool(self.flags[0] & 128)

    @property
    def no_big_vehicles(self) -> bool:
        return bool(self.flags[0] & 32)

    @property
    def slip_road(self) -> bool:
        return bool(self.flags[1] & 1)

    @property
    def keep_left(self) -> bool:
        return bool(self.flags[1] & 2)

    @property
    def keep_right(self) -> bool:
        return bool(self.flags[1] & 4)

    @property
    def no_gps(self) -> bool:
        return bool(self.flags[2] & 1)

    @property
    def dead_endness(self) -> int:
        return (self.flags[4] >> 4) & 7


JUNCTION_CELL = 2.0  # m between heightmap samples


@dataclass
class YndJunction:
    pos: tuple[float, float]
    min_z: float
    max_z: float
    dim: tuple[int, int]
    heightmap: bytes

    @property
    def box(self) -> tuple[float, float, float, float]:
        """(x0, y0, x1, y1): the heightmap grid's extent (first to last sample)."""
        x0, y0 = self.pos
        return (x0, y0, x0 + max(self.dim[0] - 1, 0) * JUNCTION_CELL, y0 + max(self.dim[1] - 1, 0) * JUNCTION_CELL)

    def height_at(self, x: float, y: float) -> float | None:
        """The nearest sample's height; None outside the grid or without a heightmap."""
        dx, dy = self.dim
        if dx == 0 or dy == 0 or len(self.heightmap) < dx * dy:
            return None
        i = round((x - self.pos[0]) / JUNCTION_CELL)
        j = round((y - self.pos[1]) / JUNCTION_CELL)
        if not (0 <= i < dx and 0 <= j < dy):
            return None
        return self.min_z + self.heightmap[j * dx + i] / 255.0 * (self.max_z - self.min_z)


@dataclass
class YndFile:
    nodes: list[PathNode]
    vehicle_count: int
    ped_count: int
    link_count: int
    junctions: list[YndJunction]
    junction_refs: list[tuple[int, int, int, int]]


def parse_ynd_file(res) -> YndFile:
    rr = ResourceReader.of(res)
    np_, nc, ncv, ncp = rr.unpack("<QIII", ROOT + 0x10)
    lp, lc = rr.unpack("<QI", ROOT + 0x28)
    jp, hp = rr.unpack("<QQ", ROOT + 0x38)
    rp, rc0, rc1 = rr.unpack("<QHH", ROOT + 0x50)
    jc, hc = rr.unpack("<II", ROOT + 0x60)
    if ncv + ncp != nc:
        raise ValueError(f"node counts {ncv} + {ncp} != {nc}")
    raw_links = rr.bytes_at(lp, 8 * lc) if lc else b""
    raw = rr.bytes_at(np_, 40 * nc) if nc else b""
    nodes = []
    for i in range(nc):
        area, nid, street, _u4, lid, px, py, f0, f1, pz, f2, lcf, f3, f4 = struct.unpack_from(
            "<HHIHHhhBBhBBBB", raw, 40 * i + 16)
        n = PathNode(area, nid, (px / 4.0, py / 4.0, pz / 32.0), street, i < nc - ncp, (f0, f1, f2, f3, f4),
                     flags5=lcf & 7)
        cnt = lcf >> 3
        if lid + cnt > lc:
            raise ValueError(f"node {area}:{nid} links {lid}+{cnt} beyond {lc}")
        for k in range(cnt):
            la, ln, l0, l1, l2, length = struct.unpack_from("<HHBBBB", raw_links, 8 * (lid + k))
            n.links.append((la, ln, length))
            n.link_info.append(YndLink(la, ln, (l0, l1, l2), length))
        nodes.append(n)
    hm = rr.bytes_at(hp, hc) if hc and hp else b""
    juncs = []
    if jc and jp:
        jr = rr.bytes_at(jp, 12 * jc)
        for i in range(jc):
            maxz, x, y, minz, hoff, dx, dy = struct.unpack_from("<hhhhHBB", jr, 12 * i)
            if hoff + dx * dy > len(hm):
                raise ValueError(f"junction {i} heightmap beyond {len(hm)} bytes")
            juncs.append(YndJunction((x / 4.0, y / 4.0), minz / 32.0, maxz / 32.0, (dx, dy), hm[hoff:hoff + dx * dy]))
    refs = []
    if rc1 and rp:
        rraw = rr.bytes_at(rp, 8 * rc1)
        by_key = {(n.area, n.id): n for n in nodes}
        for i in range(rc1):
            a, nid, ji, u = struct.unpack_from("<HHHH", rraw, 8 * i)
            if ji >= len(juncs):
                raise ValueError(f"junction ref {i} -> {ji} beyond {len(juncs)}")
            refs.append((a, nid, ji, u))
            n = by_key.get((a, nid))
            if n is not None:
                n.junction = ji
                n.jrec = juncs[ji]
    return YndFile(nodes, ncv, ncp, lc, juncs, refs)


def parse_ynd(res) -> list[PathNode]:
    return parse_ynd_file(res).nodes


def route(nodes: dict[tuple[int, int], PathNode], a: tuple[int, int], b: tuple[int, int]) -> list[tuple[int, int]]:
    """Shortest path over vehicle nodes (links as undirected edges, Euclidean costs)."""
    adj: dict[tuple[int, int], list[tuple[int, int]]] = {}
    for k, n in nodes.items():
        if not n.vehicle:
            continue
        for la, ln, _ in n.links:
            t = (la, ln)
            if t in nodes and nodes[t].vehicle:
                adj.setdefault(k, []).append(t)
                adj.setdefault(t, []).append(k)
    dist = {a: 0.0}
    prev: dict = {}
    q = [(0.0, a)]
    while q:
        d, u = heapq.heappop(q)
        if u == b:
            break
        if d > dist.get(u, math.inf):
            continue
        pu = nodes[u].pos
        for t in adj.get(u, []):
            nd = d + math.dist(pu, nodes[t].pos)
            if nd < dist.get(t, math.inf):
                dist[t] = nd
                prev[t] = u
                heapq.heappush(q, (nd, t))
    if b not in dist:
        return []
    out = [b]
    while out[-1] != a:
        out.append(prev[out[-1]])
    return out[::-1]


def nearest(nodes: dict[tuple[int, int], PathNode], x: float, y: float) -> tuple[int, int]:
    return min((k for k, n in nodes.items() if n.vehicle and n.links),
               key=lambda k: (nodes[k].pos[0] - x) ** 2 + (nodes[k].pos[1] - y) ** 2)
