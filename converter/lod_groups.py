"""Perf round 72 on High (2): merged LOD cell groups ("cg" units), one draw per material for several cells.

    _tools\\py\\Scripts\\python.exe converter\\lod_groups.py                      # plan + merge + bake + pack (island)
    _tools\\py\\Scripts\\python.exe converter\\lod_groups.py --stage plan         # the plan's numbers only
    _tools\\py\\Scripts\\python.exe converter\\lod_groups.py --near 195 934 --radius 1500 --out build/lod_groups_test

Everything written is derived from the player's own files and stays out of git (``build/`` by default).

Why (FORMATS "Perf round 72 on High (2)"): on the headset's tiled GPU the draw count is the lever (~0.07 ms a
draw), and a level-1 LOD cell's own mesh (the LOD entities of one 128 m cell) is a median ~500 triangles in 1-3
surfaces: the High frame shows 42-69 such draws for ~0.15-0.22 M primitives. The cells under one parent (the
level-2 cell whose SLOD1 entities they replace) are always displayed together: the parent opens only when every
child is ready, and then shows all of them. So their meshes can be one unit: per surface kind, the members'
surfaces packed into bundles of at most 8 texture pages (the map shaders' slots, build_quest_pack GROUP_PAGES),
one draw per bundle.

Each child still hands over to its HD sub-chunks on its own, at the same distance as before: every vertex of a
group carries its member's slot (CUSTOM2, RGBA8: w = 8 (slot + 1) / 255; x y z 0, which the fades and the knocked
props ignore: they need |w| >= 2), and the streamer sets the group instance's ``qc_cell_hide`` bit mask to the
members not displayed now (open into HD, or not wanted); the map shaders collapse those vertices
(VERTEX = 0, as the timed archetypes). ``qc_cell_noshadow``: the members that cast no sun shadow (the preset's
cast_lod_levels rule per member), collapsed in the shadow pass only.

Same image: each vertex starts where its member's 16-bit grid decoded it (floor(p / q) q on the member's qbox q), and
is stored on the group's own 16-bit grid (the default; a move of at most the group's q, ~4-8 mm) or, with
--no-compress, as floats (no move at all, UVs not re-quantised, twice the vertex size). Frames match the ungrouped
pack within run noise either way (FORMATS). Blend surfaces keep their order (member by member, each member's surfaces
in its own order; consecutive bundles only).

Not grouped: members with a distance fade (CUSTOM2 of their own), water props or shadow proxies, or more than
MAX_MEMBER_TRIS triangles (big units are cut in pieces by the bake and pay their own draw), and parents with a single
groupable child. Groups hold at most MAX_MEMBERS members (one int mask) within MAX_EXTENT[level] m; larger sets are
split on the ground plane.

Output (``--out``): ``src/m/<uid>.qmesh`` (intermediates), ``quest/m/<uid>.res`` (baked), ``quest/lod_groups.json``
(the streamer's index of groups, checked against the base pack's unit / cell counts), ``questcity_lod_groups.pck``
(the two as res://gamedata/quest/..., mounted over the world pack and its delta: new files only, so the base pack
and its delta stay valid).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import struct
import subprocess
import sys
import time
import zlib
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

V_BYTES, V_INT32, V_FLOAT32, V_VEC2, V_VEC3, V_COLOR = 29, 30, 32, 35, 36, 37
GROUP_PAGES = 8
SLOT_STRIDE = 128
KINDS = ("opaque", "cutout", "blend", "terrain")
MAX_MEMBERS = 16
MAX_MEMBER_TRIS = 12000
MAX_GROUP_TRIS = 120000
## horizontal extent of a group's member boxes (m): the culling granularity (a group partly in view submits all its
## members' triangles; at the level-1 cells' ~500 triangles a member that costs ~0.002 ms of primitives on the device
## against a draw's ~0.07 ms)
MAX_EXTENT = {1: 384.0, 2: 1280.0, 3: 2560.0, 4: 8192.0}   # perf round 72 on High (2): level 1 at 384 m measured best (FORMATS)
## members under this height (m, their box) and the taller ones in separate groups (plan_groups split_h)
CASTER_SPLIT_H = 8.0
SLOT_CODE_STEP = 8  # CUSTOM2.w x 255 = SLOT_CODE_STEP x (slot + 1)
VERSION = 1
GROUPS_FILE = "lod_groups.json"
UID_PREFIX = "cg"


# ------------------------------------------------------------------ qmesh i/o

def read_qmesh(path: Path) -> tuple[dict, bytes]:
    raw = Path(path).read_bytes()
    if raw[:4] != b"QMSZ":
        raise ValueError(f"not a qmesh: {path}")
    hl = struct.unpack_from("<I", raw, 4)[0]
    head = json.loads(raw[8:8 + hl])
    return head, zlib.decompress(raw[8 + hl:])


def read_head(path: Path) -> dict:
    with open(path, "rb") as f:
        b = f.read(8)
        if b[:4] != b"QMSZ":
            raise ValueError(f"not a qmesh: {path}")
        return json.loads(f.read(struct.unpack_from("<I", b, 4)[0]))


def _blob(buf: bytes, ent: list) -> tuple[int, int, bytes]:
    off = int(ent[0])
    tid, count = struct.unpack_from("<II", buf, off)
    return tid, count, buf[off + 8: off + int(ent[1])]


def surface_arrays(head_s: dict, buf: bytes) -> dict[str, np.ndarray]:
    """One qmesh surface's arrays as numpy (layers: float32 (n, 4); custom bytes as (n, 4) uint8)."""
    arr = head_s["arrays"]
    out: dict[str, np.ndarray] = {}
    n = int(head_s["verts"])
    for name, ent in arr.items():
        tid, count, data = _blob(buf, ent)
        if name in ("vertex", "normal"):
            out[name] = np.frombuffer(data[:count * 12], np.float32).reshape(-1, 3).copy()
        elif name == "color":
            out[name] = np.frombuffer(data[:count * 16], np.float32).reshape(-1, 4).copy()
        elif name in ("uv", "uv2"):
            out[name] = np.frombuffer(data[:count * 8], np.float32).reshape(-1, 2).copy()
        elif name == "index":
            out[name] = np.frombuffer(data[:count * 4], np.int32).copy()
        elif name == "custom1":
            nl = int(head_s.get("layers", 2))
            out[name] = np.frombuffer(data[:count], np.float16).reshape(-1, nl).astype(np.float32)
        elif name == "custom2":
            out[name] = np.frombuffer(data[:count], np.float16).reshape(-1, 4).astype(np.float32)
        else:   # custom0 / custom3: RGBA8
            out[name] = np.frombuffer(data[:count], np.uint8).reshape(-1, 4).copy()
    if "custom1" in out and out["custom1"].shape[1] < 4:
        c1 = np.zeros((n, 4), np.float32)
        c1[:, :out["custom1"].shape[1]] = out["custom1"]
        out["custom1"] = c1
    return out


def _var_blob(tid: int, count: int, a: np.ndarray) -> bytes:
    b = struct.pack("<II", tid, count) + np.ascontiguousarray(a).tobytes()
    return b + b"\0" * ((-len(b)) % 4)


def group_grid(surfaces: list["GroupSurface"]) -> tuple[np.ndarray, float] | None:
    """build_quest_pack.pos_grid over the group's vertices (the compressed format's box: origin a multiple of q,
    65535 q on every axis, q a power of two from 1/256 m)."""
    allp = [s.pos for s in surfaces if len(s.pos)]
    if not allp:
        return None
    lo = np.min([a.min(0) for a in allp], 0).astype(np.float64)
    hi = np.max([a.max(0) for a in allp], 0).astype(np.float64)
    q = 1.0 / 256.0
    while True:
        o = np.floor(lo / q)
        if float((np.floor(hi / q) - o).max()) <= 65534:
            return o * q, q
        q *= 2.0


def write_group_qmesh(path: Path, surfaces: list["GroupSurface"], compress: bool = False) -> dict:
    """The group's qmesh: like build_quest_pack.write_qmesh, with CUSTOM2 RGBA8 (``"c2": "rgba8"``: the member slot
    codes). Uncompressed (the default; ``"uncompressed": true``): the bake stores 32-bit positions and UVs, no qbox /
    pad, so every vertex stays where its member's grid put it. ``compress``: Godot's 16-bit format on the group's own
    grid (qbox; a vertex moves by at most the group's q, 1/128 m for a group up to 512 m) and 16-bit UVs over each
    surface's extent: half the vertex size."""
    blobs: list[bytes] = []
    head: dict = {"surfaces": [], "c2": "rgba8"}
    grid = group_grid(surfaces) if compress else None
    if grid is None:
        head["uncompressed"] = True
    else:
        head["qbox"] = [float(grid[0][0]), float(grid[0][1]), float(grid[0][2]), grid[1]]
    off = 0
    vb = 0
    for s in surfaces:
        n = len(s.pos)
        if grid is not None:
            s.pos = ((np.floor(s.pos.astype(np.float64) / grid[1]) + 0.5) * grid[1]).astype(np.float32)
        ent = {"kind": s.kind, "array": s.pages[0], "verts": int(n), "tris": int(len(s.idx) // 3), "arrays": {},
               "layers": 4}
        if len(s.pages) > 1:
            ent["pages"] = list(s.pages)
        arrays = [("vertex", V_VEC3, s.pos.astype(np.float32), n), ("normal", V_VEC3, s.nrm.astype(np.float32), n),
                  ("color", V_COLOR, s.col.astype(np.float32), n), ("uv", V_VEC2, s.uv.astype(np.float32), n),
                  ("custom0", V_BYTES, s.c0.astype(np.uint8), n * 4),
                  ("custom1", V_BYTES, s.c1.astype(np.float16), n * 8),
                  ("custom2", V_BYTES, s.c2.astype(np.uint8), n * 4),
                  ("index", V_INT32, s.idx.astype(np.int32), len(s.idx))]
        if s.uv2 is not None:
            arrays.append(("uv2", V_VEC2, s.uv2.astype(np.float32), n))
        if s.c3 is not None:
            arrays.append(("custom3", V_BYTES, s.c3.astype(np.uint8), n * 4))
        for name, tid, a, cnt in arrays:
            b = _var_blob(tid, cnt, a)
            ent["arrays"][name] = [off, len(b)]
            blobs.append(b)
            off += len(b)
        ent["aabb"] = [s.pos.min(0).tolist(), s.pos.max(0).tolist()]
        # GPU (uncompressed): position 12, normal 4 (octahedral), uv 8, colour 4, custom0 4, custom1 8, custom2 4
        # (compressed: position + normal 8, uv 4)
        vb += n * ((28 if grid is not None else 44) + (8 if s.uv2 is not None else 0) + (4 if s.c3 is not None else 0)) + len(s.idx) * (2 if n <= 65535 else 4)
        head["surfaces"].append(ent)
    raw = b"".join(blobs)
    head["raw"] = len(raw)
    hj = json.dumps(head).encode()
    data = struct.pack("<4sI", b"QMSZ", len(hj)) + hj + zlib.compress(raw, 1)
    tmp = Path(path).with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)
    boxes = [e["aabb"] for e in head["surfaces"]]
    aabb = None
    if boxes:
        aabb = [np.min([b[0] for b in boxes], 0).tolist(), np.max([b[1] for b in boxes], 0).tolist()]
    return {"tris": sum(e["tris"] for e in head["surfaces"]), "verts": sum(e["verts"] for e in head["surfaces"]),
            "gpu_bytes": int(vb), "file_bytes": len(data), "aabb": aabb, "surfaces": len(head["surfaces"])}


# ------------------------------------------------------------------ merge

@dataclass
class Part:
    """One member surface: its arrays and its pages by slot."""
    slot: int
    kind: str
    pages: list[str]
    a: dict[str, np.ndarray]


@dataclass
class GroupSurface:
    kind: str
    pages: list[str]
    pos: np.ndarray
    nrm: np.ndarray
    col: np.ndarray
    uv: np.ndarray
    c0: np.ndarray
    c1: np.ndarray
    c2: np.ndarray
    idx: np.ndarray
    uv2: np.ndarray | None = None
    c3: np.ndarray | None = None


def slot_code(slot: int) -> int:
    """CUSTOM2.w x 255 of a member slot's vertices (the shaders: code / 8 - 1 = slot)."""
    if not 0 <= slot < MAX_MEMBERS:
        raise ValueError(f"slot {slot} outside 0..{MAX_MEMBERS - 1}")
    return SLOT_CODE_STEP * (slot + 1)


def decoded_positions(pos: np.ndarray, q: float | None) -> np.ndarray:
    """Where Godot's compressed format put a member's vertices: trunc((p - origin) / q) q + origin with the origin a
    multiple of q (build_quest_pack.pos_grid), i.e. floor(p / q) q. None: the member had no grid (as stored)."""
    if not q:
        return pos.astype(np.float32)
    return (np.floor(pos.astype(np.float64) / q) * q).astype(np.float32)


def member_parts(slot: int, head: dict, buf: bytes) -> list[Part]:
    q = None
    qb = head.get("qbox")
    if isinstance(qb, list) and len(qb) == 4:
        q = float(qb[3])
    parts = []
    for s in head["surfaces"]:
        a = surface_arrays(s, buf)
        a["vertex"] = decoded_positions(a["vertex"], q)
        pages = list(s.get("pages") or [s["array"]])
        parts.append(Part(slot, s["kind"], pages, a))
    return parts


def bin_parts(parts: list[Part], per: int = GROUP_PAGES, ordered: bool = False) -> list[list[Part]]:
    """Parts of one kind -> bundles whose pages together are at most ``per``. ``ordered`` (blend): consecutive
    parts only, in the given order; else greedy, the parts with the most pages first."""
    bins: list[tuple[set, list[Part]]] = []
    if ordered:
        for p in parts:
            if bins and len(bins[-1][0] | set(p.pages)) <= per:
                bins[-1][0].update(p.pages)
                bins[-1][1].append(p)
            else:
                bins.append((set(p.pages), [p]))
        return [b[1] for b in bins]
    for p in sorted(parts, key=lambda p: (-len(p.pages), p.slot)):
        for b in bins:
            if len(b[0] | set(p.pages)) <= per:
                b[0].update(p.pages)
                b[1].append(p)
                break
        else:
            bins.append((set(p.pages), [p]))
    # (the members' order inside a bundle: by slot, each member's surfaces in its own order)
    return [sorted(b[1], key=lambda p: p.slot) for b in bins]


def _remap_layers(c1: np.ndarray, kind: str, src_pages: list[str], dst: dict[str, int]) -> np.ndarray:
    out = c1.copy()
    cols = 4 if kind == "terrain" else 1
    for c in range(cols):
        v = np.floor(out[:, c] + 0.5)
        slot = np.floor(v / SLOT_STRIDE).astype(np.int64)
        layer = v - slot * SLOT_STRIDE
        if len(slot) and (slot.min() < 0 or slot.max() >= len(src_pages)):
            raise ValueError(f"layer slot {slot.min()}..{slot.max()} outside the surface's {len(src_pages)} pages")
        lut = np.array([dst[p] for p in src_pages], np.int64)
        out[:, c] = layer + SLOT_STRIDE * lut[slot]
    return out


def merge_bundle(kind: str, bundle: list[Part], vert_limit: int = 65535) -> list[GroupSurface]:
    """One bundle -> one surface (more when it passes ``vert_limit`` vertices: 16-bit indices)."""
    pages: list[str] = []
    for p in bundle:
        for g in p.pages:
            if g not in pages:
                pages.append(g)
    dst = {g: i for i, g in enumerate(pages)}
    any_uv2 = any("uv2" in p.a for p in bundle)
    any_c3 = any("custom3" in p.a for p in bundle)
    out: list[GroupSurface] = []
    cur: list[Part] = []
    nv = 0

    def flush() -> None:
        if not cur:
            return
        cols: dict[str, list] = {k: [] for k in ("vertex", "normal", "color", "uv", "custom0", "custom1", "custom2", "index", "uv2", "custom3")}
        base = 0
        for p in cur:
            n = len(p.a["vertex"])
            cols["vertex"].append(p.a["vertex"])
            cols["normal"].append(p.a["normal"])
            cols["color"].append(p.a["color"])
            cols["uv"].append(p.a["uv"])
            cols["custom0"].append(p.a["custom0"])
            cols["custom1"].append(_remap_layers(p.a["custom1"], kind, p.pages, dst))
            c2 = np.zeros((n, 4), np.uint8)
            c2[:, 3] = slot_code(p.slot)
            cols["custom2"].append(c2)
            cols["index"].append(p.a["index"].astype(np.int64) + base)
            cols["uv2"].append(p.a["uv2"] if "uv2" in p.a else np.zeros((n, 2), np.float32))
            cols["custom3"].append(p.a["custom3"] if "custom3" in p.a else np.zeros((n, 4), np.uint8))
            base += n
        out.append(GroupSurface(kind, list(pages), np.concatenate(cols["vertex"]), np.concatenate(cols["normal"]),
                                np.concatenate(cols["color"]), np.concatenate(cols["uv"]), np.concatenate(cols["custom0"]),
                                np.concatenate(cols["custom1"]), np.concatenate(cols["custom2"]),
                                np.concatenate(cols["index"]).astype(np.int32),
                                np.concatenate(cols["uv2"]) if any_uv2 else None,
                                np.concatenate(cols["custom3"]) if any_c3 else None))

    for p in bundle:
        n = len(p.a["vertex"])
        if cur and nv + n > vert_limit:
            flush()
            cur = []
            nv = 0
        cur.append(p)
        nv += n
    flush()
    return out


def merge_members(members: list[tuple[dict, bytes]]) -> list[GroupSurface]:
    """Members (slot = list index) -> the group's surfaces: blend first in the members' order (bundles of
    consecutive parts), then opaque / cut-out / terrain bundles (greedy on pages)."""
    parts: list[Part] = []
    for slot, (head, buf) in enumerate(members):
        parts += member_parts(slot, head, buf)
    for p in parts:
        if p.kind not in KINDS:
            raise ValueError(f"surface kind {p.kind} cannot be grouped")
    out: list[GroupSurface] = []
    blend = [p for p in parts if p.kind == "blend"]
    for b in bin_parts(blend, ordered=True):
        out += merge_bundle("blend", b)
    for kind in ("opaque", "cutout", "terrain"):
        for b in bin_parts([p for p in parts if p.kind == kind]):
            out += merge_bundle(kind, b)
    return out


# ------------------------------------------------------------------ plan

@dataclass
class Group:
    uid: str
    level: int
    parent: int
    members: list[int]                      # cell ids; slot = index
    member_units: list[str] = field(default_factory=list)


def groupable(head: dict, tris: int) -> bool:
    """Whether a cell's own unit can be a group member (see the module doc)."""
    if tris > MAX_MEMBER_TRIS:
        return False
    for s in head.get("surfaces", []):
        if s.get("kind") not in KINDS or "custom2" in s.get("arrays", {}):
            return False
    return bool(head.get("surfaces"))


def _centre(aabb) -> tuple[float, float]:
    return (0.5 * (aabb[0][0] + aabb[1][0]), 0.5 * (aabb[0][2] + aabb[1][2]))


def split_members(ids: list[int], aabbs: dict[int, list], tris: dict[int, int], level: int,
                  max_members: int = MAX_MEMBERS, max_extent: float | None = None,
                  max_tris: int = MAX_GROUP_TRIS) -> list[list[int]]:
    """A parent's groupable children -> groups: a median split of their box centres on the longer ground axis
    while a group has more than ``max_members``, its boxes span more than ``max_extent`` m, or it holds more than
    ``max_tris`` triangles. Groups of one are dropped (nothing to merge)."""
    ext = MAX_EXTENT.get(level, 640.0) if max_extent is None else max_extent

    def span(g: list[int]) -> tuple[float, int]:
        lo = np.min([aabbs[i][0] for i in g], 0)
        hi = np.max([aabbs[i][1] for i in g], 0)
        dx, dz = hi[0] - lo[0], hi[2] - lo[2]
        return (max(dx, dz), 0 if dx >= dz else 2)

    out: list[list[int]] = []
    todo = [sorted(ids)]
    while todo:
        g = todo.pop()
        if len(g) < 2:
            continue
        s, ax = span(g)
        if len(g) <= max_members and s <= ext and sum(tris[i] for i in g) <= max_tris:
            out.append(g)
            continue
        key = 0 if ax == 0 else 1
        g2 = sorted(g, key=lambda i: (_centre(aabbs[i])[key], i))
        h = len(g2) // 2
        todo.append(sorted(g2[h:]))
        todo.append(sorted(g2[:h]))
    return sorted(out, key=lambda g: g[0])


def plan_groups(cells: list[dict], units: dict, heads: dict[str, dict], levels: tuple[int, ...] = (1,),
                near: tuple[float, float] | None = None, radius: float = 0.0, max_members: int = MAX_MEMBERS,
                max_extent: float | None = None, split_h: float = CASTER_SPLIT_H) -> list[Group]:
    """Manifest cells / units + the members' qmesh heads -> groups (uids cg0, cg1 ... in parent order).
    ``near`` (GTA x, y) and ``radius``: only parents whose box comes within ``radius`` m (a test build).
    ``split_h`` > 0: a parent's children under that height and the taller ones are grouped apart (the High preset's
    flat LOD ground casts no sun shadow: quest_environment FAR_LOD_CAST_MIN_H_LOW; a group of flat members casts
    nothing there, and a caster group holds no flat member whose vertices the shadow pass would only collapse)."""
    by_parent: dict[tuple[int, int], list[int]] = {}
    aabbs: dict[int, list] = {}
    tris: dict[int, int] = {}
    for c in cells:
        lv = int(c["level"])
        if lv not in levels or c.get("parent", -1) < 0 or not c.get("self"):
            continue
        uid = c["self"]
        u = units.get(uid)
        h = heads.get(uid)
        if u is None or h is None or not groupable(h, int(u.get("tris", 0))):
            continue
        box = u.get("aabb") or c.get("aabb")
        if box is None:
            continue
        if near is not None:
            # Godot axes: x = GTA x, z = -GTA y
            gx, gz = near[0], -near[1]
            dx = max(box[0][0] - gx, gx - box[1][0], 0.0)
            dz = max(box[0][2] - gz, gz - box[1][2], 0.0)
            if math.hypot(dx, dz) > radius:
                continue
        aabbs[c["id"]] = box
        tris[c["id"]] = int(u.get("tris", 0))
        tall = 1 if split_h <= 0.0 or float(box[1][1]) - float(box[0][1]) >= split_h else 0
        by_parent.setdefault((int(c["parent"]), tall), []).append(int(c["id"]))
    level_of = {int(c["id"]): int(c["level"]) for c in cells}
    self_of = {int(c["id"]): c.get("self") for c in cells}
    groups: list[Group] = []
    for key in sorted(by_parent):
        ids = by_parent[key]
        lv = level_of[ids[0]]
        for g in split_members(ids, aabbs, tris, lv, max_members=max_members, max_extent=max_extent):
            groups.append(Group(f"{UID_PREFIX}{len(groups)}", lv, key[0], g, [self_of[i] for i in g]))
    return groups


def groups_index(groups: list[Group], stats: dict[str, dict], units: dict, n_units: int, n_cells: int) -> dict:
    """lod_groups.json: what the streamer reads (scripts/world/streamer.gd _load_groups)."""
    out = []
    for g in groups:
        st = stats[g.uid]
        pages: list[str] = []
        for m in g.member_units:
            for p in units[m].get("pages", []):
                if p not in pages:
                    pages.append(p)
        lo, hi = st["aabb"]
        out.append({"uid": g.uid, "level": g.level, "parent": g.parent, "members": g.members, "units": g.member_units,
                    "aabb": [lo[0], lo[1], lo[2], hi[0], hi[1], hi[2]], "tris": st["tris"], "gpu": st["gpu_bytes"],
                    "pages": pages, "surfaces": st["surfaces"]})
    return {"version": VERSION, "base_units": n_units, "base_cells": n_cells, "groups": out}


# ------------------------------------------------------------------ CLI

def _repo() -> Path:
    from gta5.paths import REPO_ROOT
    return Path(REPO_ROOT)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stage", choices=("plan", "merge", "bake", "pack", "all"), default="all")
    ap.add_argument("--levels", default="1", help="cell levels to group, e.g. 1 or 1,2")
    ap.add_argument("--near", nargs=2, type=float, default=None, help="GTA x y: only parents near it (test builds)")
    ap.add_argument("--radius", type=float, default=1500.0)
    ap.add_argument("--max-members", type=int, default=9, help="members per group (<= MAX_MEMBERS); 9 measured best")
    ap.add_argument("--no-compress", dest="compress", action="store_false", help="float positions / UVs (write_group_qmesh)")
    ap.add_argument("--max-extent", type=float, default=None, help="m (default MAX_EXTENT by level)")
    ap.add_argument("--split-h", type=float, default=CASTER_SPLIT_H, help="caster / flat split height (m), 0: none")
    ap.add_argument("--out", default="build/lod_groups", help="output directory (repo-relative or absolute)")
    ap.add_argument("--manifest", default="gamedata/quest/manifest.json")
    ap.add_argument("--src", default=None, help="the merge cache's qmeshes (default _tools/cache/quest_build/m)")
    ap.add_argument("--pack", default=None, help="the .pck (default <out>/questcity_lod_groups.pck)")
    ap.add_argument("--godot", default=None)
    a = ap.parse_args(argv)
    repo = _repo()
    out = Path(a.out) if Path(a.out).is_absolute() else repo / a.out
    from gta5.paths import build_cache_dir, godot_exe
    src_m = Path(a.src) if a.src else Path(os.environ.get("QUESTCITY_CACHE") or build_cache_dir()) / "quest_build" / "m"
    levels = tuple(int(x) for x in a.levels.split(","))
    t0 = time.time()
    man = json.loads((repo / a.manifest).read_text())
    cells, units = man["cells"], man["units"]
    plan_path = out / "plan.json"
    (out / "src" / "m").mkdir(parents=True, exist_ok=True)
    (out / "quest" / "m").mkdir(parents=True, exist_ok=True)
    if a.stage in ("plan", "merge", "all"):
        heads = {}
        for c in cells:
            if int(c["level"]) in levels and c.get("self"):
                p = src_m / f"{c['self']}.qmesh"
                if p.exists():
                    heads[c["self"]] = read_head(p)
        groups = plan_groups(cells, units, heads, levels, tuple(a.near) if a.near else None, a.radius,
                             max_members=a.max_members, max_extent=a.max_extent, split_h=a.split_h)
        members = sum(len(g.members) for g in groups)
        before = sum(len(heads[m]["surfaces"]) for g in groups for m in g.member_units)
        plan_path.write_text(json.dumps([g.__dict__ for g in groups]))
        print(f"[lod_groups] plan: {len(groups)} groups of {members} cells (levels {levels}); "
              f"their surfaces {before} before ({time.time() - t0:.0f} s)")
        if a.stage == "plan":
            return 0
    groups = [Group(**g) for g in json.loads(plan_path.read_text())]
    if a.stage in ("merge", "all"):
        stats = {}
        after = 0
        for i, g in enumerate(groups):
            mem = [read_qmesh(src_m / f"{u}.qmesh") for u in g.member_units]
            surfs = merge_members(mem)
            stats[g.uid] = write_group_qmesh(out / "src" / "m" / f"{g.uid}.qmesh", surfs, compress=a.compress)
            after += stats[g.uid]["surfaces"]
            if (i + 1) % 500 == 0:
                print(f"[lod_groups] merged {i + 1} / {len(groups)} ({time.time() - t0:.0f} s)")
        idx = groups_index(groups, stats, units, len(units), len(cells))
        (out / "quest" / GROUPS_FILE).write_text(json.dumps(idx))
        # the bake's extra units (quest_bake --extra-units): uid -> {res}
        extra = {g.uid: {"res": f"res://gamedata/quest/m/{g.uid}.res"} for g in groups}
        (out / "extra_units.json").write_text(json.dumps(extra))
        (out / "units.txt").write_text("\n".join(g.uid for g in groups) + "\n")
        print(f"[lod_groups] merged: {len(groups)} groups, {after} surfaces "
              f"({sum(s['gpu_bytes'] for s in stats.values()) / 1e6:.1f} MB GPU) ({time.time() - t0:.0f} s)")
    godot = a.godot or str(godot_exe())
    if a.stage in ("bake", "all"):
        res_out = "res://" + (out / "quest" / "m").relative_to(repo).as_posix() if out.is_relative_to(repo) else str(out / "quest" / "m")
        cmd = [godot, "--headless", "--path", str(repo), "--script", "res://converter/godot/quest_bake.gd", "--",
               f"--src={(out / 'src').as_posix()}", f"--units={(out / 'units.txt').as_posix()}",
               f"--extra-units={(out / 'extra_units.json').as_posix()}", f"--out-dir={res_out}"]
        print("[lod_groups] bake:", " ".join(cmd))
        r = subprocess.run(cmd)
        if r.returncode != 0:
            print(f"[lod_groups] bake failed ({r.returncode})")
            return r.returncode
    if a.stage in ("pack", "all"):
        pack = Path(a.pack) if a.pack else out / "questcity_lod_groups.pck"
        cmd = [godot, "--headless", "--path", str(repo), "--script", "res://converter/godot/pack_dir.gd", "--",
               f"--src={(out / 'quest').as_posix()}", "--dir=res://gamedata/quest", f"--pack={pack.as_posix()}"]
        print("[lod_groups] pack:", " ".join(cmd))
        r = subprocess.run(cmd)
        if r.returncode != 0:
            return r.returncode
        print(f"[lod_groups] {pack}: {pack.stat().st_size / 1e6:.1f} MB ({time.time() - t0:.0f} s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
