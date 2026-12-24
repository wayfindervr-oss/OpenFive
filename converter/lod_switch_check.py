"""Checks the pack plan's LOD hand-over per LOD entity (step 1 round 19,
``build_quest_pack.lod_families``) and the level-2 open radius (round 20,
``level2_open_radius``) against the per-pose preview, without merging or
baking anything: the island plan is built (gather, cells, families, units) and,
per pose camera, emulates the streamer on the high preset:

* a level-1 cell is open when its box is within ``--open`` (130 m);
* an HD sub-chunk shows the variant of its position box's distance (``--hd-scale``);
* a family is drawn as its LOD model when its home sub-chunk's variant is
  ``variant_switched``.

It compares the LOD entities so switched with the ``lod`` lines of
``lod_switch_preview.py --pose`` (captures/step1_r19/lodpose/<pose>/report.txt:
switched by the exact camera distance), and lists named checks (row 44's
placements, Del Perro's far palms' level-2 cells).

    _tools\\py\\Scripts\\python.exe converter\\lod_switch_check.py [--preview captures\\step1_r19\\lodpose] [--out <tsv>]
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

LOD_LINE = re.compile(r"^lod (\S+)\s+(\S+)\s+d=([\d.]+) > childLodDist (\d+) .* pos=\[([-\d.]+), ([-\d.]+), ([-\d.]+)\]")

# named checks: (what, archetype name, GTA position, camera (GTA), expected drawn as HD)
PLACEMENTS = [
    ("row 44: Vinewood A-frame at 60 m, drawn", "prop_shopsign_01", (344.3, 168.7), "vinewood_blvd", True),
    ("row 44 / round 19: Legion telegraph pole at 176 m, HD gone (its LOD parent drawn)", "prop_telegraph_01a",
     (60.2, -1047.1), "legion_square", False),
]


def box_dist(p: np.ndarray, lo, hi) -> float:
    lo, hi = np.asarray(lo, float), np.asarray(hi, float)
    return float(np.linalg.norm(np.maximum(np.maximum(lo - p, p - hi), 0.0)))


def vbox(s) -> list:
    """The box the streamer picks a sub-chunk's variant by (its position box, else its bounds)."""
    return s.pbox or s.aabb


def variant(d: float, variants, scale: float) -> int:
    vi = 0
    for k, v in enumerate(variants):
        if d >= v * scale:
            vi = k
    return vi


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--preview", default=str(REPO_ROOT / "captures" / "step1_r19" / "lodpose"))
    ap.add_argument("--poses", default=str(REPO_ROOT / "bar" / "poses_main_clouds.csv"))
    ap.add_argument("--open", type=float, default=130.0)
    ap.add_argument("--hd-scale", type=float, default=1.0)
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--out", default="")
    a = ap.parse_args()
    poses = {r["name"]: np.array([float(r["x"]), float(r["y"]), float(r["z"])]) for r in csv.DictReader(open(a.poses, newline=""))}
    ms = bs.MapState()
    cfg = bq.Config(rect=bq.REGIONS["island"])
    cfg.interiors = bq.ISLAND_INTERIORS
    bq.INTERIOR_CFG = cfg
    p = bq.plan(ms, cfg, a.jobs, log=lambda *x: print(*x, flush=True) if ("LOD fam" in str(x[0]) or "cells:" in str(x[0])) else None)
    nodes, cells, subs, units, fams = p["nodes"], p["cells"], p["subs"], p["units"], p["families"]
    variants = cfg.hd_variants
    g = lambda c: np.array([c[0], c[2], -c[1]])   # noqa: E731  GTA -> Godot
    rows = []
    summary = {}
    tri_cache: dict = {}

    def unit_tris(uid) -> int:
        if not uid or uid not in units:
            return 0
        if uid not in tri_cache:
            t = 0
            for it in units[uid]["items"]:   # (name, lod, xf[, entity tint row])
                name, lod = it[0], it[1]
                js = bs.MODEL_DIR / f"{name}.json"
                key = (name, lod)
                if key not in tri_cache:
                    try:
                        lods = json.loads(js.read_text()).get("lods", {})
                    except Exception:  # noqa: BLE001
                        lods = {}
                    tri_cache[key] = sum(v for k, v in lods.items() if k.split(":")[0] == lod and not k.endswith(":so"))
                t += tri_cache[key]
            tri_cache[uid] = t
        return tri_cache[uid]

    def hd_load(gc) -> dict:
        """HD units and triangles the streamer would show in the open level-1 cells (core + variant)."""
        nu = tris = 0
        for c in cells:
            if c.level != 1 or not c.aabb or box_dist(gc, *c.aabb) >= a.open:
                continue
            for si in c.subs:
                sb = subs[si]
                if not vbox(sb):
                    continue
                vi = variant(box_dist(gc, *vbox(sb)), variants, a.hd_scale)
                for u in (sb.core, sb.units[vi] if sb.units else None):
                    if u:
                        nu += 1
                        tris += unit_tris(u)
        return {"hd_units": nu, "hd_tris": tris}
    for pose, cam in poses.items():
        gc = g(cam)
        pack: dict[tuple, float] = {}
        for f in fams.values():
            e = nodes[f.lod]
            c = cells[subs[f.home].cell]
            if not c.aabb or box_dist(gc, *c.aabb) >= a.open or not subs[f.home].aabb:
                continue
            ds = box_dist(gc, *vbox(subs[f.home]))
            if bq.variant_switched(variants[variant(ds, variants, a.hd_scale)], f.child_lod_dist):
                pack[(round(float(e.pos[0]), 1), round(float(e.pos[1]), 1))] = ds
        prev: dict[tuple, tuple] = {}
        rp = Path(a.preview) / pose / "report.txt"
        if rp.is_file():
            for ln in rp.read_text().splitlines():
                m = LOD_LINE.match(ln)
                if m:
                    prev[(round(float(m.group(5)), 1), round(float(m.group(6)), 1))] = (m.group(2), float(m.group(3)), float(m.group(4)))
        both = set(pack) & set(prev)
        only_prev = set(prev) - set(pack)
        only_pack = set(pack) - set(prev)
        # why the preview's extra ones are not switched: a family the pack does not
        # build (no switchable HD children, tree LOD ...) or the variant step
        fam_at = {(round(float(nodes[f.lod].pos[0]), 1), round(float(nodes[f.lod].pos[1]), 1)): f for f in fams.values()}
        not_family = sum(1 for k in only_prev if k not in fam_at)
        summary[pose] = {"preview": len(prev), "pack": len(pack), "both": len(both), "preview_only": len(only_prev),
                         "preview_only_no_family": not_family, "pack_only": len(only_pack),
                         **hd_load(gc)}
        for k in sorted(only_prev):
            nm, d, cld = prev[k]
            f = fam_at.get(k)
            why = "no family (no switchable HD child / tree LOD)" if f is None else (
                f"home sub box {box_dist(gc, *vbox(subs[f.home])):.0f} m -> variant "
                f"{variants[variant(box_dist(gc, *vbox(subs[f.home])), variants, a.hd_scale)]:.0f} < {cld:.0f}")
            rows.append(f"{pose}\tpreview_only\t{nm}\t{d:.1f}\t{cld:.0f}\t{k}\t{why}")
        for k in sorted(only_pack):
            f = fam_at[k]
            rows.append(f"{pose}\tpack_only\t{bs.arch_name(nodes[f.lod].arch, ms.idx)}\t"
                        f"{float(np.linalg.norm(nodes[f.lod].pos - cam)):.1f}\t{f.child_lod_dist:.0f}\t{k}\thome box {pack[k]:.0f}")
    print(json.dumps(summary, indent=1))

    # named placements: drawn as HD from the pose camera?
    sub_of = {nid: s.id for s in subs for nid in s.nodes}
    for what, name, xy, pose, want in PLACEMENTS:
        cam = poses[pose]
        cand = [n for n in nodes if n.level == 0 and n.included and bs.arch_name(n.arch, ms.idx) == name
                and abs(n.pos[0] - xy[0]) < 1.0 and abs(n.pos[1] - xy[1]) < 1.0]
        if not cand:
            print(f"CHECK {what}: placement not found")
            continue
        n = cand[0]
        s = subs[sub_of[n.id]]
        gc = g(cam)
        c = cells[s.cell]
        open_ = box_dist(gc, *c.aabb) < a.open
        vi = variant(box_dist(gc, *vbox(s)), variants, a.hd_scale)
        uids = [s.core, s.units[vi]]
        x, y = float(n.xf[9]), float(n.xf[11])
        drawn = open_ and any(u and any(it[0] == name and abs(it[2][9] - x) < 0.01 and abs(it[2][11] - y) < 0.01
                                        for it in units[u]["items"]) for u in uids)
        f = fams.get(n.parent)
        lod = ""
        if f is not None and open_ and bq.variant_switched(variants[vi], f.child_lod_dist):
            lod = f" (its LOD {bs.arch_name(nodes[f.lod].arch, ms.idx)} drawn, childLodDist {f.child_lod_dist:.0f})"
        ok = drawn == want
        print(f"CHECK {'OK ' if ok else 'BAD'} {what}: d={float(np.linalg.norm(n.pos - cam)):.1f} m, cell open {open_}, "
              f"variant {variants[vi]:.0f}, drawn {drawn}{lod}")

    # Del Perro's far palms: the level-2 cells over the trees_lod entities 500-600 m from the pier
    cam = poses.get("del_perro_pier")
    if cam is not None:
        gc = g(cam)
        par = {cid: c for c in cells for cid in c.children}
        k_open = k_all = k_old = 0
        for c in cells:
            if c.level != 1:
                continue
            for nid in c.nodes:
                n = nodes[nid]
                info_sh = []
                js = bs.MODEL_DIR / f"{bs.arch_name(n.arch, ms.idx)}.json"
                d = float(np.linalg.norm(n.pos[:2] - cam[:2]))
                if not (500.0 <= d <= 600.0):
                    continue
                if js.is_file():
                    info_sh = json.loads(js.read_text()).get("shaders", [])
                if not any(str(s).startswith("trees_lod") for s in info_sh):
                    continue
                pc = par.get(c.id)
                if pc is None or pc.level != 2 or not pc.aabb:
                    continue
                k_all += 1
                r = pc.open_r if pc.open_r > 0 else 400.0
                if box_dist(gc, *pc.aabb) < r:
                    k_open += 1
                if box_dist(gc, *pc.aabb) < 400.0:
                    k_old += 1
        print(f"CHECK Del Perro far palms: {k_open} of {k_all} level-1 trees_lod entities 500-600 m from the pier "
              f"have their level-2 cell open (radius from lodDist x {bq.LOD1_DRAW_SCALE}; {k_old} at the fixed 400 m)")
    if a.out:
        Path(a.out).parent.mkdir(parents=True, exist_ok=True)
        Path(a.out).write_text("pose\tside\tname\td\tchildLodDist\tpos\twhy\n" + "\n".join(rows) + "\n")
        print(f"differences -> {a.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
