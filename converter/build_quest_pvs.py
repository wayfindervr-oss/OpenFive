"""Precomputed potentially-visible sets for the Quest streamer (FORMATS.md "Visibility + headlights round (11-06)").

For each view cell (a CELL m square of the ground grid holding road or ped-path points of the population areas,
one slab per cluster of ground heights) and each streamed unit near it (HD sub-chunks: core, variants, timed and
entity-set units together; level-1 LOD cells' own units), proves from GTA V's own occluders (``occluders.bin``)
whether the unit is hidden from every point of the cell (``gta5/pvs.py``: exact, conservative). Writes the hidden
units per cell to ``questcity_pvs.bin`` (format in ``gta5/pvs.py``). The runtime (``scripts/world/streamer.gd``,
``QC_PVS``) skips the main pass of a hidden unit while the camera is inside the cell's slab (its shadow still cast).

    _tools\\py\\Scripts\\python.exe converter\\build_quest_pvs.py --areas legion,grove --out build\\questcity_pvs.bin
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import time
from dataclasses import dataclass
from multiprocessing import Pool
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5 import pvs  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

CELL = 16.0
RANGE = 260.0      # m from the cell's box to a target's: past it the target is left out (drawn as always)
MAX_NODES = 400    # part pairs tried per target before it is kept visible


@dataclass
class Target:
    units: list[int]       # indices into the unit table
    lo: np.ndarray
    hi: np.ndarray
    tris: int


def gta_to_godot(p) -> np.ndarray:
    p = np.asarray(p, dtype=np.float64).reshape(-1, 3)
    return np.stack([p[:, 0], p[:, 2], -p[:, 1]], axis=1)


def area_points(area_json: Path, step: float = 4.0) -> np.ndarray:
    """Road nodes and ped-path nodes of a population area (GTA space in the file), densified along road links and
    path edges, in Godot space."""
    d = json.loads(area_json.read_text())
    out = []
    r = d.get("roads", {})
    nodes = np.asarray([n[:3] for n in r.get("nodes", [])], dtype=np.float64).reshape(-1, 3)
    if len(nodes):
        edges = [(int(l[0]), int(l[1])) for l in r.get("links", []) if int(l[0]) < len(nodes) and int(l[1]) < len(nodes)]
        out.append(pvs.densify(nodes, edges, step))
    w = d.get("walk", {})
    wn = np.asarray([n[:3] for n in w.get("nodes", [])], dtype=np.float64).reshape(-1, 3)
    if len(wn):
        edges = [(int(e[0]), int(e[1])) for e in w.get("edges", []) if int(e[0]) < len(wn) and int(e[1]) < len(wn)]
        out.append(pvs.densify(wn, edges, step))
    if not out:
        return np.zeros((0, 3))
    return gta_to_godot(np.concatenate(out))


def targets_from_manifest(m: dict, lo: np.ndarray, hi: np.ndarray) -> tuple[list[str], np.ndarray, np.ndarray, list[Target]]:
    """Targets whose box meets [lo, hi]: each HD sub-chunk (its core, variants, timed and entity-set units as one
    box) and each level-1 cell's own unit. Returns (unit ids, their boxes (U, 6), their triangles, targets)."""
    units = m["units"]
    ids: list[str] = []
    boxes: list[list[float]] = []
    tris: list[int] = []
    index: dict[str, int] = {}
    out: list[Target] = []

    def add(uid) -> int:
        if uid is None or uid not in units:
            return -1
        if uid in index:
            return index[uid]
        u = units[uid]
        bb = u.get("aabb")
        if bb is None:
            return -1
        index[uid] = len(ids)
        ids.append(uid)
        boxes.append(list(bb[0]) + list(bb[1]))
        tris.append(int(u.get("tris", 0)))
        return index[uid]

    def meets(bb) -> bool:
        return all(bb[0][k] <= hi[k] and bb[1][k] >= lo[k] for k in range(3))

    for s in m["subs"]:
        names = [s.get("core")] + list(s.get("variants", [])) + [t[0] for t in s.get("timed", [])] + \
            [e[0] for e in s.get("sets", [])]
        uu = []
        for n in names:
            if n is None or n not in units or units[n].get("aabb") is None:
                continue
            if meets(units[n]["aabb"]):
                uu.append(n)
        if not uu:
            continue
        ix = sorted({add(n) for n in uu} - {-1})
        if not ix:
            continue
        b = np.asarray([boxes[i] for i in ix])
        out.append(Target(ix, b[:, :3].min(axis=0), b[:, 3:].max(axis=0), int(sum(tris[i] for i in ix))))
    for c in m["cells"]:
        if int(c.get("level", 0)) != 1 or c.get("self") is None:
            continue
        u = units.get(c["self"])
        if u is None or u.get("aabb") is None or not meets(u["aabb"]):
            continue
        i = add(c["self"])
        if i >= 0:
            out.append(Target([i], np.asarray(boxes[i][:3]), np.asarray(boxes[i][3:]), tris[i]))
    return ids, np.asarray(boxes, dtype=np.float64).reshape(-1, 6), np.asarray(tris, dtype=np.int64), out


def box_dist(alo, ahi, blo, bhi) -> float:
    d = np.maximum(np.maximum(blo - ahi, alo - bhi), 0.0)
    return float(np.linalg.norm(d))


_W: dict = {}


def _init(occ: pvs.Occluders, targets: list[Target], rng: float, max_nodes: int) -> None:
    _W["occ"] = occ
    _W["targets"] = targets
    _W["range"] = rng
    _W["max_nodes"] = max_nodes
    _W["t_lo"] = np.asarray([t.lo for t in targets])
    _W["t_hi"] = np.asarray([t.hi for t in targets])


def _cell_job(vc: pvs.ViewCell) -> tuple[list[int], int, int, int]:
    """(hidden target indices, triangles hidden, triangles in range, part pairs tried) for one view cell."""
    occ: pvs.Occluders = _W["occ"]
    tl, th = _W["t_lo"], _W["t_hi"]
    d = np.linalg.norm(np.maximum(np.maximum(tl - vc.hi, vc.lo - th), 0.0), axis=1)
    near = np.nonzero(d < _W["range"])[0]
    hid: list[int] = []
    t_hid = t_all = nodes = 0
    for ti in near:
        t: Target = _W["targets"][ti]
        t_all += t.tris
        b = pvs.Budget(max_nodes=_W["max_nodes"])
        if pvs.hidden(occ, vc.lo, vc.hi, t.lo, t.hi, b):
            hid.append(int(ti))
            t_hid += t.tris
        nodes += b.nodes
    return hid, t_hid, t_all, nodes


def bake(manifest: dict, occ: pvs.Occluders, points: np.ndarray, cell: float = CELL, rng: float = RANGE,
         max_nodes: int = MAX_NODES, jobs: int = 1, log=print) -> tuple[pvs.PvsData, dict]:
    cells = pvs.view_cells(points, cell)
    if not cells:
        raise ValueError("no view cells (no points)")
    lo = np.min([c.lo for c in cells], axis=0) - rng
    hi = np.max([c.hi for c in cells], axis=0) + rng
    ids, boxes, tris, targets = targets_from_manifest(manifest, lo, hi)
    log(f"pvs: {len(cells)} view cells, {len(targets)} targets ({len(ids)} units), {occ.n_box} boxes + "
        f"{len(occ.tri)} triangles")
    t0 = time.time()
    if jobs > 1:
        with Pool(jobs, initializer=_init, initargs=(occ, targets, rng, max_nodes)) as pool:
            res = pool.map(_cell_job, cells, chunksize=4)
    else:
        _init(occ, targets, rng, max_nodes)
        res = [_cell_job(c) for c in cells]
    used: dict[int, int] = {}
    uid_out: list[str] = []
    box_out: list[np.ndarray] = []
    hidden: list[np.ndarray] = []
    st = {"cells": len(cells), "targets": len(targets), "hidden_pairs": 0, "tris_hidden": 0, "tris_in_range": 0,
          "nodes": 0, "seconds": 0.0}
    for (hid, th, ta, nodes) in res:
        st["hidden_pairs"] += len(hid)
        st["tris_hidden"] += th
        st["tris_in_range"] += ta
        st["nodes"] += nodes
        h: list[int] = []
        for ti in hid:
            for u in targets[ti].units:
                if u not in used:
                    used[u] = len(uid_out)
                    uid_out.append(ids[u])
                    box_out.append(boxes[u])
                h.append(used[u])
        hidden.append(np.asarray(sorted(set(h)), dtype=np.uint32))
    st["seconds"] = round(time.time() - t0, 1)
    st["units"] = len(uid_out)
    st["share_hidden"] = round(st["tris_hidden"] / max(st["tris_in_range"], 1), 4)
    data = pvs.PvsData(cell, uid_out, np.asarray(box_out, dtype=np.float64).reshape(-1, 6), cells, hidden)
    return data, st


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--areas", default="legion,grove", help="population areas (gamedata/population/areas/<name>.json)")
    ap.add_argument("--pack", type=Path, default=REPO_ROOT / "gamedata" / "quest")
    ap.add_argument("--cell", type=float, default=CELL)
    ap.add_argument("--range", type=float, default=RANGE)
    ap.add_argument("--max-nodes", type=int, default=MAX_NODES)
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--rect", nargs=4, type=float, help="Godot x0 z0 x1 z1: only the view cells inside")
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "build" / "questcity_pvs.bin")
    ap.add_argument("--report", type=Path, default=None)
    a = ap.parse_args()
    import build_quest_occluders as bqo

    t0 = time.time()
    _, tiles = bqo.read_occluders(a.pack / "occluders.bin")
    occ = pvs.occluders_from_soups([(t["verts"], t["idx"]) for t in tiles])
    pts = []
    for name in a.areas.split(","):
        p = REPO_ROOT / "gamedata" / "population" / "areas" / f"{name.strip()}.json"
        pts.append(area_points(p))
    points = np.concatenate(pts)
    if a.rect:
        x0, z0, x1, z1 = a.rect
        points = points[(points[:, 0] >= x0) & (points[:, 0] <= x1) & (points[:, 2] >= z0) & (points[:, 2] <= z1)]
    manifest = json.loads((a.pack / "manifest.json").read_text())
    data, st = bake(manifest, occ, points, a.cell, a.range, a.max_nodes, a.jobs)
    n = pvs.write_pvs(a.out, data)
    st["bytes"] = n
    st["total_seconds"] = round(time.time() - t0, 1)
    print(f"wrote {a.out}: {st}")
    if a.report:
        a.report.write_text(json.dumps(st, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
