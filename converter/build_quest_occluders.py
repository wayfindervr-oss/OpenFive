"""GTA V's own occluders for the Quest pack: ``occluders.bin`` (FORMATS.md "Frame rate: occluders and
LOD budget").

Reads ``CMapData.boxOccluders`` / ``occludeModels`` of the active story-mode ymaps (``gta5/occluders.py``)
inside the region (+ margin), converts them to Godot space and groups them per TILE m square of the
GTA x / y plane; each tile is one triangle soup (boxes as 12 triangles) the runtime hands to Godot's
occlusion culling (``scripts/world/quest_occluders.gd``: one OccluderInstance3D + ArrayOccluder3D per tile
near the camera).

File (little-endian):
    "QOCC" u32 version, f32 tile, u32 tile count
    per tile: i32 tx, i32 ty, u32 first vertex, u32 vertex count, u32 first index, u32 index count,
              f32 box min xyz, f32 box max xyz (Godot space)
    f32 vertices (x, y, z Godot space) x total vertex count
    u16 indices (into the tile's own vertices) x total index count

    _tools\\py\\Scripts\\python.exe converter\\build_quest_occluders.py --region island [--out gamedata/quest/occluders.bin]
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.occluders import Box, Model, parse_occluders  # noqa: E402
from gta5.paths import REPO_ROOT, cache_dir  # noqa: E402

MAGIC = b"QOCC"
VERSION = 1
TILE = 256.0
## an occluder smaller than this (m, its largest face's shorter side) hides next to nothing at the runtime's
## occlusion buffer resolution and only costs rays
MIN_SIDE = 1.0
## box triangles (corner order of Box.corners: index = sx * 4 + sy * 2 + sz, s* 0 = -, 1 = +), outward
BOX_TRIS = np.array([
    [0, 1, 3], [0, 3, 2],   # -x
    [4, 6, 7], [4, 7, 5],   # +x
    [0, 4, 5], [0, 5, 1],   # -y
    [2, 3, 7], [2, 7, 6],   # +y
    [0, 2, 6], [0, 6, 4],   # -z
    [1, 5, 7], [1, 7, 3],   # +z
], dtype=np.int64)


@dataclass
class Tile:
    tx: int
    ty: int
    verts: list[np.ndarray] = field(default_factory=list)   # GTA space pieces
    tris: list[np.ndarray] = field(default_factory=list)
    n: int = 0

    def add(self, v: np.ndarray, t: np.ndarray) -> None:
        self.verts.append(np.asarray(v, dtype=np.float64))
        self.tris.append(np.asarray(t, dtype=np.int64) + self.n)
        self.n += len(v)


def to_godot(v: np.ndarray) -> np.ndarray:
    """GTA (x, y, z up) -> Godot (x, z, -y)."""
    v = np.asarray(v, dtype=np.float64)
    return np.stack([v[:, 0], v[:, 2], -v[:, 1]], axis=1)


def tile_of(x: float, y: float, tile: float = TILE) -> tuple[int, int]:
    return int(math.floor(x / tile)), int(math.floor(y / tile))


def box_ok(b: Box) -> bool:
    s = sorted(b.size)
    return s[1] >= MIN_SIDE and s[0] >= 0.0


def model_ok(m: Model) -> bool:
    return len(m.tris) > 0 and max(m.bmax[i] - m.bmin[i] for i in range(3)) >= MIN_SIDE


def in_rect(x: float, y: float, rect: tuple, margin: float) -> bool:
    return rect[0] - margin <= x <= rect[2] + margin and rect[1] - margin <= y <= rect[3] + margin


def build_tiles(boxes: list[Box], models: list[Model], tile: float = TILE) -> dict[tuple[int, int], Tile]:
    """Groups the occluders by the tile of their centre. A tile's soup holds at most 65535 vertices
    (u16 indices); a model never splits (<= 255 vertices: uint8 indices)."""
    tiles: dict[tuple[int, int], Tile] = {}

    def get(x: float, y: float) -> Tile:
        k = tile_of(x, y, tile)
        t = tiles.get(k)
        if t is None:
            t = tiles[k] = Tile(k[0], k[1])
        return t

    for b in boxes:
        if box_ok(b):
            get(b.centre[0], b.centre[1]).add(b.corners(), BOX_TRIS)
    for m in models:
        if model_ok(m):
            c = [(m.bmin[i] + m.bmax[i]) * 0.5 for i in range(2)]
            get(c[0], c[1]).add(m.verts, m.tris)
    for t in tiles.values():
        if t.n > 65535:
            raise ValueError(f"occluder tile {t.tx},{t.ty}: {t.n} vertices (u16 indices)")
    return tiles


def write_occluders(path: Path, tiles: dict[tuple[int, int], Tile], tile: float = TILE) -> dict:
    keys = sorted(tiles)
    head = bytearray(MAGIC + struct.pack("<IfI", VERSION, tile, len(keys)))
    vs: list[np.ndarray] = []
    ix: list[np.ndarray] = []
    v0 = i0 = 0
    n_tris = 0
    for k in keys:
        t = tiles[k]
        v = to_godot(np.concatenate(t.verts)).astype(np.float32)
        i = np.concatenate(t.tris).reshape(-1)
        # Godot space winding: the (x, y, z) -> (x, z, -y) map is a rotation (det +1), so the order stays
        lo, hi = v.min(axis=0), v.max(axis=0)
        head += struct.pack("<iiIIII3f3f", t.tx, t.ty, v0, len(v), i0, len(i), *lo.tolist(), *hi.tolist())
        vs.append(v)
        ix.append(i.astype(np.uint16))
        v0 += len(v)
        i0 += len(i)
        n_tris += len(i) // 3
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(bytes(head))
        for v in vs:
            f.write(v.tobytes())
        for i in ix:
            f.write(i.tobytes())
    return {"tiles": len(keys), "vertices": v0, "triangles": n_tris, "bytes": path.stat().st_size}


def read_occluders(path: Path) -> tuple[float, list[dict]]:
    """(tile size, [{tx, ty, verts (V, 3) float32 Godot, idx (I,) uint16, lo, hi}]) - tests and tools."""
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError("not an occluders.bin")
    ver, tile, n = struct.unpack_from("<IfI", data, 4)
    if ver != VERSION:
        raise ValueError(f"occluders.bin version {ver}")
    rec = struct.Struct("<iiIIII3f3f")
    o = 16
    heads = []
    for _ in range(n):
        heads.append(rec.unpack_from(data, o))
        o += rec.size
    nv = sum(h[3] for h in heads)
    verts = np.frombuffer(data, dtype="<f4", count=nv * 3, offset=o).reshape(-1, 3)
    o += nv * 12
    ni = sum(h[5] for h in heads)
    idx = np.frombuffer(data, dtype="<u2", count=ni, offset=o)
    out = []
    for h in heads:
        out.append({"tx": h[0], "ty": h[1], "verts": verts[h[2] : h[2] + h[3]], "idx": idx[h[4] : h[4] + h[5]],
                    "lo": h[6:9], "hi": h[9:12]})
    return tile, out


def gather(rect: tuple, margin: float = 600.0, log=print) -> tuple[list[Box], list[Model], dict]:
    """The occluders of the active story-mode ymaps whose streaming extents meet the region (+ margin);
    each occluder kept when its centre lies within it."""
    from gta5.assets import ArchiveCache
    from gta5.meta import Meta

    yl = json.loads((cache_dir() / "gta5_ymaps.json").read_text())
    yl = yl["ymaps"] if isinstance(yl, dict) else yl
    active = set(int(x) for x in json.loads((cache_dir() / "gta5_active_ymaps.json").read_text())["active"])
    ac = ArchiveCache()
    boxes: list[Box] = []
    models: list[Model] = []
    st = {"ymaps": 0, "boxes_in_files": 0, "models_in_files": 0}
    for i, y in enumerate(yl):
        if i not in active:
            continue
        mn, mx = y["smin"], y["smax"]
        if mx[0] < rect[0] - margin or mn[0] > rect[2] + margin or mx[1] < rect[1] - margin or mn[1] > rect[3] + margin:
            continue
        # occluders live in the *_occl_* ymaps (content flag 32, "occluder"); others are read only when flagged
        if not (int(y.get("content_flags", 0)) & 32) and "occl" not in y["name"]:
            continue
        # North Yankton's (the prologue's own pack leaves its occluders out: YANKTON_EXCLUDE)
        if y["name"].startswith("prologue"):
            continue
        r = ac.read(tuple(y["loc"]))
        if isinstance(r, (bytes, bytearray)):
            continue
        b, m = parse_occluders(Meta(r.system, r.graphics))
        if not b and not m:
            continue
        st["ymaps"] += 1
        st["boxes_in_files"] += len(b)
        st["models_in_files"] += len(m)
        boxes += [x for x in b if in_rect(x.centre[0], x.centre[1], rect, margin)]
        models += [x for x in m if in_rect((x.bmin[0] + x.bmax[0]) * 0.5, (x.bmin[1] + x.bmax[1]) * 0.5, rect, margin)]
    ac.close()
    st["boxes"] = len(boxes)
    st["models"] = len(models)
    st["model_tris"] = int(sum(len(m.tris) for m in models))
    log(f"occluders: {st}")
    return boxes, models, st


def main() -> int:
    import build_quest_pack as bqp

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--region", choices=sorted(bqp.REGIONS), default="island")
    ap.add_argument("--rect", nargs=4, type=float)
    ap.add_argument("--margin", type=float, default=600.0)
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "gamedata" / "quest" / "occluders.bin")
    a = ap.parse_args()
    t0 = time.time()
    rect = tuple(a.rect) if a.rect else bqp.REGIONS[a.region]
    boxes, models, st = gather(rect, a.margin)
    tiles = build_tiles(boxes, models)
    info = write_occluders(a.out, tiles)
    print(f"wrote {a.out}: {info} in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
