"""Vehicles (roadmap step 4): metadata survey and the merged vehicle database.

    _tools\\py\\Scripts\\python.exe converter\\vehicles.py survey      # parse every vehicle meta file, merge, validate
    _tools\\py\\Scripts\\python.exe converter\\vehicles.py export [--models tailgater,buffalo2,...]
    _tools\\py\\Scripts\\python.exe converter\\vehicles.py trains   # tracks + train make-up -> gamedata/vehicles/trains.json

``survey`` parses every vehicles.meta / handling.meta / carcols / carvariations
/ vehiclelayouts file in the install (active or not), applies the active ones
in the game's order (``gta5.vehmeta``), validates the result and writes
``<cache>/veh/survey.json`` (counts only, no game data).
``export`` (see ``gta5/vehexport.py``) writes the Godot assets of the chosen
models to ``gamedata/vehicles/``.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.assets import ArchiveCache, AssetIndex  # noqa: E402
from gta5.paths import cache_dir  # noqa: E402
from gta5.vehmeta import VehicleDatabase, kind_of, pack_data_files, parse_file  # noqa: E402
from vehicles_listing import load_listing  # noqa: E402

_PACK_RE = re.compile(r"^(?:update/x64/dlcpacks|x64\w?\.rpf/dlcpacks)/([^/]+)/dlc\d*\.rpf$", re.I)

BASE_FILES = [  # (kind, update.rpf copy, base copy)
    ("carcols", ("update/update.rpf", "x64/data/carcols.ymt"), ("x64a.rpf", "data/carcols.ymt")),
    ("carvariations", ("update/update.rpf", "x64/data/carvariations.ymt"), ("x64a.rpf", "data/carvariations.ymt")),
    ("handling", ("update/update.rpf", "common/data/handling.meta"), ("common.rpf", "data/handling.meta")),
    ("layouts", ("update/update.rpf", "common/data/ai/vehiclelayouts.meta"), ("common.rpf", "data/ai/vehiclelayouts.meta")),
    ("vehicles", ("update/update.rpf", "common/data/levels/gta5/vehicles.meta"),
     ("common.rpf", "data/levels/gta5/vehicles.meta")),
]


def dlclist_names(t: str) -> list[str]:
    """The packs of a dlclist.xml in mount order. The first ten (mpBeach .. mpLTS, the packs shipped in
    x64w.rpf) are written ``platform:/dlcPacks/<name>/``, the rest ``dlcpacks:/<name>/`` (before: only the
    second form was read, so mpBusiness / mpBusiness2 / mpHipster / mpValentines / spUpgrade ... and their
    vehicles - alpha, jester, massacro, blista2, panto, dukes, stalion, warrener ... of the story popgroups -
    were missing from the database)."""
    t = re.sub(r"<!--.*?-->", "", t, flags=re.S)
    return [x.lower() for x in re.findall(r"(?:dlcpacks:|platform:/dlcpacks)/([^/<]+)/", t, re.I)]


def dlclist(ac: ArchiveCache) -> list[str]:
    return dlclist_names(ac.read(("update/update.rpf", "common/data/dlclist.xml")).decode("utf-8", "replace"))


def active_files(ac: ArchiveCache, listing: dict) -> tuple[list[tuple[str, tuple[str, str], str]], dict]:
    """[(kind, location, provider)] in apply order, plus pack stats."""
    have = {(a.lower(), e.lower()): (a, e) for a, e, _v, _s in listing["meta"]}
    out = []
    for kind, upd, base in BASE_FILES:
        loc = have.get((upd[0], upd[1])) or have.get((base[0], base[1]))
        if loc is None:
            raise FileNotFoundError(f"base {kind} file")
        out.append((kind, loc, "base"))
    packs: dict[str, str] = {}
    for a, e, _v, _s in listing["meta"]:
        m = _PACK_RE.match(a)
        if m and e.lower() == "content.xml":
            packs.setdefault(m.group(1).lower(), a)
    stats = Counter()
    dl = dlclist(ac)
    for name in dl:
        arch = packs.get(name)
        if arch is None:
            stats["packs_without_content"] += 1
            continue
        content = ac.read((arch, "content.xml")).decode("utf-8", "replace")
        setup = ac.read((arch, "setup2.xml")).decode("utf-8", "replace") if (arch.lower(), "setup2.xml") in have else ""
        for kind, path, active in pack_data_files(content, setup):
            if not active:
                stats["inactive_data_files"] += 1
                continue
            patch = have.get(("update/update.rpf", f"dlc_patch/{name}/{path}"))
            loc = patch or have.get((arch.lower(), path))
            if loc is None:
                stats["missing_data_files"] += 1
                continue
            stats["patched" if patch else "pack_files"] += 1
            out.append((kind, loc, name))
    stats["packs"] = len(dl)
    return out, dict(stats)


def build_database(ac: ArchiveCache, listing: dict) -> tuple[VehicleDatabase, dict]:
    files, stats = active_files(ac, listing)
    db = VehicleDatabase()
    for kind, loc, prov in files:
        pf = parse_file(ac.read(loc), kind, f"{loc[0]}/{loc[1]}")
        db.apply(pf)
        db.files.append({"kind": kind, "source": pf.source, "provider": prov, "container": pf.container,
                         "records": len(pf.vehicles) + len(pf.handling) + len(pf.colours) + len(pf.variations)
                         + len(pf.kits) + len(pf.lights) + len(pf.sirens)})
    return db, stats


def survey() -> dict:
    t0 = time.time()
    ac = ArchiveCache()
    listing = load_listing()
    # 1. every vehicle meta file of the install parses
    per_kind = Counter()
    records = Counter()
    failures = []
    sub_types = Counter()
    for a, e, _v, _s in listing["meta"]:
        kind = kind_of(e)
        if kind is None:
            continue
        try:
            pf = parse_file(ac.read((a, e)), kind, f"{a}/{e}")
        except Exception as ex:  # noqa: BLE001
            failures.append(f"{a}/{e}: {type(ex).__name__}: {ex}")
            continue
        per_kind[f"{kind}:{pf.container}"] += 1
        records["vehicles"] += len(pf.vehicles)
        records["handling"] += len(pf.handling)
        records["colours"] += len(pf.colours)
        records["variations"] += len(pf.variations)
        records["kits"] += len(pf.kits)
        records["lights"] += len(pf.lights)
        records["sirens"] += len(pf.sirens)
        records["layout_items"] += sum(len(v) for v in pf.layouts.values())
        for h in pf.handling:
            for t, _d in h.sub:
                sub_types[t] += 1
    # 2. the merged database the game builds
    db, stats = build_database(ac, listing)
    idx = AssetIndex.load_or_build()
    errs = db.validate(lambda m: idx.locate("yft", m) is not None)
    types = Counter(v.type for v in db.vehicles.values())
    sub_merged = Counter(t for h in db.handling.values() for t, _ in h.sub)
    doc = {
        "files_parsed": sum(per_kind.values()), "failures": failures, "files_by_kind": dict(per_kind),
        "records_in_all_files": dict(records), "sub_handling_in_all_files": dict(sub_types),
        "active_files": len(db.files), "pack_stats": stats,
        "merged": {"vehicles": len(db.vehicles), "handling": len(db.handling), "colours": len(db.colours),
                   "variations": len(db.variations), "kits": len(db.kits), "lights": len(db.lights),
                   "sirens": len(db.sirens), "layouts": len(db.layouts), "txd_parents": len(db.txd_parents)},
        "by_class": db.class_counts(), "by_type": dict(types.most_common()),
        "sub_handling_merged": dict(sub_merged.most_common()),
        "validation_problems": errs, "seconds": round(time.time() - t0, 1),
    }
    out = cache_dir() / "veh" / "survey.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, indent=1))
    return doc


PATHS_RPF = "update/update.rpf/x64/levels/gta5/paths.rpf"


def drive_route(center=(195.0, -934.0), radius: float = 110.0, out: str | None = None) -> dict:
    """A closed loop on the game's vehicle path nodes around ``center`` (GTA
    x, y): the nearest vehicle nodes at four headings ``radius`` out, joined by
    shortest paths. Written to gamedata/vehicles/routes/<name>.json as GTA
    (x, y, z) points (derived from the player's files)."""
    import math

    from gta5.paths import REPO_ROOT
    from gta5.ynd import area_of, nearest, parse_ynd, route

    ac = ArchiveCache()
    a0 = area_of(*center)
    nodes = {}
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            area = a0 + dx + 32 * dy
            try:
                for n in parse_ynd(ac.read((PATHS_RPF, f"nodes{area}.ynd"))):
                    nodes[(n.area, n.id)] = n
            except FileNotFoundError:
                continue
    targets = [nearest(nodes, center[0] + radius * math.cos(a), center[1] + radius * math.sin(a))
               for a in (math.radians(d) for d in (0, 90, 180, 270))]
    pts = []
    for i in range(4):
        seg = route(nodes, targets[i], targets[(i + 1) % 4])
        if not seg:
            raise RuntimeError(f"no path between {targets[i]} and {targets[(i + 1) % 4]}")
        pts.extend(seg if not pts else seg[1:])
    # a target on a side street makes an out-and-back spur at the ends: trim it
    while len(pts) > 3 and pts[1] == pts[-2]:
        pts = pts[1:-1]
    xyz = [list(nodes[k].pos) for k in pts]
    length = sum(math.dist(xyz[i], xyz[i + 1]) for i in range(len(xyz) - 1))
    doc = {"name": "legion_loop", "center": list(center), "points_gta": xyz, "length_m": round(length, 1),
           "nodes": len(xyz), "source": f"{PATHS_RPF}/nodes{a0}.ynd (+ neighbours)"}
    root = Path(out) if out else REPO_ROOT / "gamedata" / "vehicles" / "routes"
    root.mkdir(parents=True, exist_ok=True)
    (root / "legion_loop.json").write_text(json.dumps(doc, indent=1))
    return doc


def freeway_route(start=(260.0, -1260.0), end=(-1150.0, -560.0), name: str = "freeway_west", out: str | None = None) -> dict:
    """A one-way drive on the game's vehicle path nodes from ``start`` to ``end`` (GTA x, y), preferring the
    highway nodes (flag "highway": the freeways): Dijkstra over the vehicle links with a highway link costing
    HIGHWAY_K of its length. For the streaming benchmark (scripts/capture/quest_freeway.gd, quest_bench.gd).
    Written to gamedata/vehicles/routes/<name>.json as GTA (x, y, z) points (derived from the player's files)."""
    import heapq
    import math

    from gta5.paths import REPO_ROOT
    from gta5.ynd import area_of, parse_ynd

    highway_k = 0.3
    ac = ArchiveCache()
    x0, x1 = sorted((start[0], end[0]))
    y0, y1 = sorted((start[1], end[1]))
    areas: set[int] = set()
    step = 256.0
    x = x0 - 600.0
    while x <= x1 + 600.0:
        y = y0 - 600.0
        while y <= y1 + 600.0:
            areas.add(area_of(x, y))
            y += step
        x += step
    nodes = {}
    for area in sorted(areas):
        try:
            for n in parse_ynd(ac.read((PATHS_RPF, f"nodes{area}.ynd"))):
                nodes[(n.area, n.id)] = n
        except FileNotFoundError:
            continue
    ac.close()
    adj: dict = {}
    for k, n in nodes.items():
        if not n.vehicle or n.switched_off:
            continue
        for la, ln, _ in n.links:
            t = (la, ln)
            if t in nodes and nodes[t].vehicle and not nodes[t].switched_off:
                adj.setdefault(k, []).append(t)
                adj.setdefault(t, []).append(k)

    def near_hw(px: float, py: float):
        c = [k for k in adj if nodes[k].highway]
        return min(c, key=lambda k: (nodes[k].pos[0] - px) ** 2 + (nodes[k].pos[1] - py) ** 2)

    a, b = near_hw(*start), near_hw(*end)
    dist = {a: 0.0}
    prev: dict = {}
    q = [(0.0, a)]
    while q:
        d, u = heapq.heappop(q)
        if u == b:
            break
        if d > dist.get(u, math.inf):
            continue
        for t in adj.get(u, []):
            w = math.dist(nodes[u].pos, nodes[t].pos) * (highway_k if nodes[u].highway and nodes[t].highway else 1.0)
            if d + w < dist.get(t, math.inf):
                dist[t] = d + w
                prev[t] = u
                heapq.heappush(q, (d + w, t))
    if b not in dist:
        raise RuntimeError(f"no path between {a} and {b}")
    path = [b]
    while path[-1] != a:
        path.append(prev[path[-1]])
    path.reverse()
    xyz = [list(nodes[k].pos) for k in path]
    length = sum(math.dist(xyz[i], xyz[i + 1]) for i in range(len(xyz) - 1))
    hw = sum(1 for k in path if nodes[k].highway)
    doc = {"name": name, "start": list(start), "end": list(end), "points_gta": xyz, "length_m": round(length, 1),
           "nodes": len(xyz), "highway_nodes": hw, "source": f"{PATHS_RPF}/nodes*.ynd ({len(areas)} areas)"}
    root = Path(out) if out else REPO_ROOT / "gamedata" / "vehicles" / "routes"
    root.mkdir(parents=True, exist_ok=True)
    (root / f"{name}.json").write_text(json.dumps(doc, indent=1))
    return doc


# The Scaleform movies the game draws the script_rt_dials_* render targets with
# (dashboardType in vehicles.meta picks the layout: SET_VEHICLE_TYPE, then
# SET_DASHBOARD_DIALS / SET_DASHBOARD_LIGHTS each frame; aircraft use
# aircraft_dials; VDT_LAZER, the jets: dials_lazer, whose 2048 x 1024 stage is the
# layout of their 1024 x 512 script_rt_dials_lazer, gauges round 11-30). Exported with
# the UI exporter (converter/gta5/gfx_export.py) into gamedata/ui/movies so scripts/ui's
# player runs them.
DIAL_MOVIES = ("dashboard", "aircraft_dials", "dials_lazer")


def export_dials(log=print) -> dict:
    from gta5 import gfx
    from gta5.gfx_export import export_movie, export_textures, mark_raw, movie_locations, ui_out_dir
    from gta5.assets import AssetIndex

    out_root = ui_out_dir()
    (out_root / "movies").mkdir(parents=True, exist_ok=True)
    mark_raw(out_root)
    locs = movie_locations()
    ac = ArchiveCache()
    idx = AssetIndex.load_or_build()
    report = {}
    for n in DIAL_MOVIES:
        loc = locs.get(n + ".gfx")
        if not loc:
            log(f"dials: {n}.gfx not in the install")
            continue
        m = gfx.parse_movie(ac.read(loc), n + ".gfx")
        doc = export_movie(m, out_root)
        doc["source"] = f"{loc[0]}/{loc[1]}"
        doc["textures"] = export_textures(n, out_root, ac, idx, log)
        (out_root / "movies" / f"{n}.json").write_text(json.dumps(doc, separators=(",", ":")))
        report[n] = {"chars": len(doc["chars"]), "blocks": len(doc["blocks"]), "textures": len(doc["textures"])}
        log(f"dials: {n}: {report[n]} <- {doc['source']}")
    ac.close()
    return report


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["survey", "export", "route", "freeway", "trains", "dials", "shared", "chains"])
    ap.add_argument("--models", default="tailgater,buffalo2,bagger,bodhi2,infernus")
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    if a.stage == "survey":
        d = survey()
        print(json.dumps({k: v for k, v in d.items() if k != "validation_problems"}, indent=1))
        print(f"validation problems: {len(d['validation_problems'])}")
        for p in d["validation_problems"][:40]:
            print("  ", p)
    elif a.stage == "trains":
        from gta5 import trains
        from gta5.paths import REPO_ROOT

        d = trains.load(ArchiveCache())
        out = Path(a.out) if a.out else REPO_ROOT / "gamedata" / "vehicles" / "trains.json"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(d))
        models = sorted({k["model"] for c in d["configs"].values() for k in c["carriages"]})
        print(f"trains: {len(d['tracks'])} tracks ({sum(len(t['points']) for t in d['tracks'])} points, "
              f"{sum(t['length'] for t in d['tracks']) / 1000:.1f} km), {len(d['configs'])} configs, "
              f"{len(d['groups'])} groups, carriage models {models} -> {out}")
    elif a.stage == "chains":
        from gta5 import vehchains
        from gta5.paths import REPO_ROOT

        vehchains.export_chains(Path(a.out) if a.out else REPO_ROOT / "gamedata" / "vehicles" / "ambient_chains.json")
    elif a.stage == "shared":
        from gta5.vehexport import export_shared_only

        export_shared_only(a.out)
    elif a.stage == "dials":
        export_dials()
    elif a.stage == "freeway":
        d = freeway_route(out=a.out)
        print(f"freeway route {d['name']}: {d['nodes']} nodes ({d['highway_nodes']} highway), {d['length_m'] / 1000:.2f} km")
    elif a.stage == "route":
        d = drive_route()
        print(f"route: {d['nodes']} nodes, {d['length_m']} m")
    else:
        from gta5.vehexport import export_models

        export_models(a.models.split(","), a.out)


if __name__ == "__main__":
    main()
