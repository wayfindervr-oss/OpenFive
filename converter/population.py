"""Peds and traffic (roadmap step 5): data survey and the runtime export.

    _tools\\py\\Scripts\\python.exe converter\\pop_listing.py              # file list (cache/peds/listing.json)
    _tools\\py\\Scripts\\python.exe converter\\population.py survey        # parse every file, counts -> cache/peds/survey.json
    _tools\\py\\Scripts\\python.exe converter\\population.py export [--areas legion,grove,vespucci,sandy,airport] [--no-models]
    _tools\\py\\Scripts\\python.exe converter\\population.py lamps [--out <dir>]   # every traffic-light junction -> lamps.json
    _tools\\py\\Scripts\\python.exe converter\\population.py scenario-delta --tiles build\\pop_tiles --out <dir> [--scope country|all]
        # the base-only scenario regions' people points added to the existing tiles (changed tiles only)

``survey`` parses every path / navmesh / population / scenario / ped
variation file of the install (active or not) and reports counts and
failures (no game data in the report). ``export`` writes the runtime data
of the chosen areas to ``gamedata/population/`` (see ``gta5/popexport.py``).
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import cache_dir  # noqa: E402
from pop_listing import load_listing  # noqa: E402


def _chunks(seq: list, n: int) -> list[list]:
    k = max(1, len(seq) // n + 1)
    return [seq[i:i + k] for i in range(0, len(seq), k)]


def _survey_paths(locs: list[tuple[str, str]]) -> dict:
    """YND / YNV files (worker)."""
    import numpy as np

    from gta5.assets import ArchiveCache
    from gta5.ynd import parse_ynd_file
    from gta5.ynv import F0_FOOTPATH, F1_ROAD, parse_ynv

    ac = ArchiveCache()
    c: Counter = Counter()
    fails = []
    for a, e in locs:
        try:
            r = ac.read((a, e))
            if e.endswith(".ynd"):
                f = parse_ynd_file(r)
                c["ynd_files"] += 1
                c["ynd_nodes"] += len(f.nodes)
                c["ynd_vehicle_nodes"] += f.vehicle_count
                c["ynd_ped_nodes"] += f.ped_count
                c["ynd_links"] += f.link_count
                c["ynd_junctions"] += len(f.junctions)
                c["ynd_junction_refs"] += len(f.junction_refs)
                for n in f.nodes:
                    if n.special == 15:
                        c["ynd_traffic_light_stop_nodes"] += 1
                    elif n.special == 16:
                        c["ynd_stop_sign_nodes"] += 1
                    elif n.special in (10, 18):
                        c["ynd_ped_crossing_nodes"] += 1
            else:
                nm = parse_ynv(r)
                c["ynv_files"] += 1
                c["ynv_vehicle_meshes" if nm.is_vehicle else "ynv_grid_meshes"] += 1
                c["ynv_vertices"] += len(nm.vertices)
                c["ynv_polys"] += len(nm.polys)
                c["ynv_points"] += len(nm.points)
                c["ynv_portals"] += nm.portal_count
                if len(nm.polys):
                    c["ynv_footpath_polys"] += int(np.count_nonzero(nm.polys["flags0"] & F0_FOOTPATH))
                    c["ynv_road_polys"] += int(np.count_nonzero(nm.polys["flags1"] & F1_ROAD))
                if len(nm.vertices) and not np.isfinite(nm.vertices).all():
                    raise ValueError("non-finite vertex")
        except Exception as ex:  # noqa: BLE001
            fails.append(f"{a}/{e}: {type(ex).__name__}: {ex}")
    ac.close()
    return {"counts": dict(c), "failures": fails}


def _survey_pedvars(locs: list[tuple[str, str]]) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.meta import Meta, Pso, is_pso
    from gta5.peds import parse_ped_variation

    ac = ArchiveCache()
    c: Counter = Counter()
    fails = []
    for a, e in locs:
        try:
            r = ac.read((a, e))
            m = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
            root = m.root()
            if root.type_name != "CPedVariationInfo":
                c[f"other_ymt:{root.type_name}"] += 1
                continue
            v = parse_ped_variation(m)
            c["ped_variation_files"] += 1
            c["components"] += len(v.components)
            c["drawables"] += sum(len(d) for d in v.components.values())
            c["textures"] += sum(len(dv.textures) for d in v.components.values() for dv in d)
        except Exception as ex:  # noqa: BLE001
            fails.append(f"{a}/{e}: {type(ex).__name__}: {ex}")
    ac.close()
    return {"counts": dict(c), "failures": fails}


def _survey_ytyps(locs: list[tuple[str, str]]) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.meta import Meta, Pso, is_pso
    from gta5.population import ytyp_spawn_points

    ac = ArchiveCache()
    c: Counter = Counter()
    fails = []
    types: Counter = Counter()
    for a, e in locs:
        try:
            r = ac.read((a, e))
            m = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
            sp, n_ext = ytyp_spawn_points(m)
            c["ytyp_files"] += 1
            c["archetype_extensions"] += n_ext
            c["spawn_point_extensions"] += len(sp)
            for s in sp:
                types[s.spawn_type] += 1
        except Exception as ex:  # noqa: BLE001
            fails.append(f"{a}/{e}: {type(ex).__name__}: {ex}")
    ac.close()
    return {"counts": dict(c), "failures": fails, "types": dict(types)}


def survey(jobs: int | None = None) -> dict:
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.meta import Meta, Pso, is_pso
    from gta5 import population as pop

    t0 = time.time()
    listing = load_listing()
    jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
    doc: dict = {"failures": [], "counts": {}}
    counts: Counter = Counter()

    # 1. paths and navmeshes
    locs = [(a, e) for a, e, _v, _s in listing["paths"]]
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_survey_paths, _chunks(locs, jobs * 4)):
            counts.update(part["counts"])
            doc["failures"] += part["failures"]
    print(f"paths: {dict(counts)} ({time.time() - t0:.0f} s)")

    # 2. population / scenario metadata
    ac = ArchiveCache()
    meta_files: Counter = Counter()
    sc_types: Counter = Counter()

    def fail(a: str, e: str, ex: Exception) -> None:
        doc["failures"].append(f"{a}/{e}: {type(ex).__name__}: {ex}")

    def container(r):
        if isinstance(r, (bytes, bytearray)):
            return Pso(r) if is_pso(r) else None
        return Meta(r.system, r.graphics)

    from gta5.hashes import joaat

    sc_info = pop.parse_scenarios_meta(ac.read(("common.rpf", "data/ai/scenarios.meta")).decode("utf-8", "replace"))
    vtypes = {joaat(n) for n, s in sc_info.items() if "Vehicle" in s.kind}
    for a, e, _v, _s in listing["meta"]:
        base = e.lower().rsplit("/", 1)[-1]
        if base in ("content.xml", "setup2.xml", "dlclist.xml"):
            continue
        try:
            r = ac.read((a, e))
            c = container(r) if not base.endswith((".meta", ".xml", ".ipl", ".dat")) else None
            text = r.decode("utf-8", "replace") if isinstance(r, (bytes, bytearray)) and c is None else None
            if base == "popzone.ipl":
                z = pop.parse_popzone_ipl(text)
                meta_files["popzone"] += 1
                counts["popzone_boxes"] = max(counts["popzone_boxes"], len(z))
                counts["popzone_labels"] = max(counts["popzone_labels"], len({b.label for b in z}))
            elif base.startswith("popcycle"):
                s = pop.parse_popcycle(text)
                meta_files["popcycle"] += 1
                counts["popcycle_schedules"] = max(counts["popcycle_schedules"], len(s))
            elif base.startswith("zonebind"):
                zb = pop.parse_zonebind(c)
                meta_files["zonebind"] += 1
                counts["zonebind_zones"] = max(counts["zonebind_zones"], len(zb))
            elif base.startswith("popgroups"):
                g = pop.parse_popgroups(c)
                meta_files["popgroups"] += 1
                counts["popgroups_ped_groups"] = max(counts["popgroups_ped_groups"], len(g.peds))
                counts["popgroups_vehicle_groups"] = max(counts["popgroups_vehicle_groups"], len(g.vehicles))
            elif base in ("peds.ymt", "peds.meta"):
                p = pop.parse_peds_pso(c) if c is not None else pop.parse_peds_xml(text)
                meta_files["peds"] += 1
                counts["ped_model_records"] += len(p)
            elif base.startswith("pedpersonality"):
                if c is not None:
                    root = c.root()
                    n = sum(len(c.array(v)) for v in root.values.values() if hasattr(v, "count"))
                else:
                    import xml.etree.ElementTree as ET
                    n = sum(len(list(ch)) for ch in ET.fromstring(text))
                meta_files["pedpersonality"] += 1
                counts["pedpersonality_records"] += n
            elif base.endswith("modelsets.meta"):
                ms = pop.parse_model_sets(text)
                meta_files[base] += 1
                counts[base.replace(".meta", "")] += len(ms)
            elif base == "scenarios.meta":
                si = pop.parse_scenarios_meta(text)
                meta_files["scenarios"] += 1
                counts["scenario_types"] += len(si)
                counts["scenario_conditional_anims"] += sum(len(s.anims) for s in si.values())
            elif base == "conditionalanims.meta":
                ca = pop.parse_conditional_anims(text)
                meta_files["conditionalanims"] += 1
                counts["conditional_anim_groups"] += len(ca)
            elif base.startswith("clip_sets"):
                cs = pop.parse_clip_sets(c) if c is not None else pop.parse_clip_sets_xml(text)
                meta_files["clip_sets"] += 1
                counts["clip_sets"] += len(cs)
            elif base == "sp_manifest.ymt":
                md = pop.parse_sp_manifest(c)
                meta_files["sp_manifest"] += 1
                counts["sp_manifest_regions"] = max(counts["sp_manifest_regions"], len(md))
            elif "/scenario/" in e.lower() and base.endswith(".ymt"):
                if c is None:
                    meta_files["scenario_region_empty"] += 1
                    if len(r) > 16:
                        raise ValueError(f"unrecognised scenario region container ({len(r)} bytes)")
                    continue
                reg = pop.parse_scenario_region(c, vtypes)
                meta_files["scenario_regions"] += 1
                counts["scenario_points"] += len(reg.points)
                counts["scenario_cluster_points"] += reg.cluster_points
                counts["scenario_entity_overrides"] += reg.entity_overrides
                counts["scenario_chain_nodes"] += reg.chain_nodes
                counts["scenario_chain_edges"] += reg.chain_edges
                for p in reg.points:
                    sc_types[p.type] += 1
                    if p.vehicle:
                        counts["scenario_vehicle_points"] += 1
                    if p.type not in {joaat(n) for n in sc_info} and p.type:
                        counts["scenario_points_unknown_type"] += 1
            elif base == "scenariotasks.ymt":
                root = c.root()
                meta_files["scenariotasks"] += 1
                counts["scenariotasks_fields"] += len(root.values)
            elif base in ("scenariotriggers.meta", "taskdata.meta", "mapzones.xml"):
                import xml.etree.ElementTree as ET
                ET.fromstring(text)
                meta_files[base] += 1
            else:
                meta_files["unhandled:" + base] += 1
        except Exception as ex:  # noqa: BLE001
            fail(a, e, ex)
    # base-game text files outside the listing's patterns
    for loc in [("common.rpf", "data/ai/scenarios.meta"), ("common.rpf", "data/levels/gta5/popzone.ipl"),
                ("common.rpf", "data/levels/gta5/popcycle.dat"), ("common.rpf", "data/ai/ambientpedmodelsets.meta"),
                ("common.rpf", "data/ai/vehiclemodelsets.meta"), ("common.rpf", "data/ai/conditionalanims.meta")]:
        try:
            text = ac.read(loc).decode("utf-8", "replace")
            b = loc[1].rsplit("/", 1)[-1]
            if b == "scenarios.meta":
                si = pop.parse_scenarios_meta(text)
                meta_files["scenarios"] += 1
                counts["scenario_types"] = max(counts["scenario_types"], len(si))
            elif b == "popzone.ipl":
                pop.parse_popzone_ipl(text)
                meta_files["popzone"] += 1
            elif b == "popcycle.dat":
                pop.parse_popcycle(text)
                meta_files["popcycle"] += 1
            elif b.endswith("modelsets.meta"):
                pop.parse_model_sets(text)
                meta_files[b] += 1
            else:
                pop.parse_conditional_anims(text)
                meta_files["conditionalanims"] += 1
        except Exception as ex:  # noqa: BLE001
            fail(*loc, ex)
    print(f"meta: {dict(meta_files)} ({time.time() - t0:.0f} s)")

    # 3. ped variations (every CPedVariationInfo .ymt next to ped models)
    ymts = [(a, e) for a, e, _v, _s in listing["pedmodels"] if e.lower().endswith(".ymt")]
    pv: Counter = Counter()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_survey_pedvars, _chunks(ymts, jobs * 4)):
            pv.update(part["counts"])
            doc["failures"] += part["failures"]
    counts.update({f"pedvar_{k}": v for k, v in pv.items()})
    print(f"ped variations: {dict(pv)} ({time.time() - t0:.0f} s)")

    # 4. archetype spawn points (every YTYP copy)
    idx = AssetIndex.load_or_build()
    ylocs = [tuple(l) for locs_ in idx.files.get("ytyp", {}).values() for l in locs_]
    yt: Counter = Counter()
    sp_types: Counter = Counter()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_survey_ytyps, _chunks(ylocs, jobs * 4)):
            yt.update(part["counts"])
            sp_types.update({int(k): v for k, v in part["types"].items()})
            doc["failures"] += part["failures"]
    counts.update(yt)
    print(f"ytyp spawn points: {dict(yt)} ({time.time() - t0:.0f} s)")

    # 5. traffic light props placed in the active story-mode map
    counts.update(traffic_light_props_count())

    doc["counts"] = dict(sorted(counts.items()))
    doc["meta_files"] = dict(sorted(meta_files.items()))
    doc["files"] = {"paths": len(listing["paths"]), "meta": len(listing["meta"]), "ped_variation_ymts": len(ymts),
                    "ytyps": len(ylocs)}
    doc["seconds"] = round(time.time() - t0, 1)
    out = cache_dir() / "peds" / "survey.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, indent=1))
    return doc


TRAFFIC_LIGHT_ARCHETYPES = ("prop_traffic_01a", "prop_traffic_01b", "prop_traffic_01d", "prop_traffic_02a",
                            "prop_traffic_02b", "prop_traffic_03a", "prop_traffic_03b", "prop_traffic_lightset_01")


def traffic_light_entities(active_only: bool = True):
    """(archetype name, GTA position, rotation (stored quaternion)) of every
    traffic light prop in the map index (story-mode active ymaps)."""
    import numpy as np

    from gta5.hashes import joaat

    ents = np.load(cache_dir() / "gta5_ymap_entities.npy")
    ymaps = json.loads((cache_dir() / "gta5_ymaps.json").read_text())
    ylist = ymaps["ymaps"] if isinstance(ymaps, dict) else ymaps
    active = None
    ap = cache_dir() / "gta5_active_ymaps.json"
    if active_only and ap.is_file():
        act = json.loads(ap.read_text())
        active = {int(n) for n in (act.get("active", []) if isinstance(act, dict) else act)}
    want = {joaat(n): n for n in TRAFFIC_LIGHT_ARCHETYPES}
    sel = np.isin(ents["archetype"], np.array(list(want), dtype=np.uint32))
    out = []
    seen = set()
    for e in ents[sel]:
        if active is not None and int(e["ymap"]) not in active:
            continue
        key = (int(e["archetype"]), round(float(e["pos"][0]), 1), round(float(e["pos"][1]), 1))
        if key in seen:
            continue
        seen.add(key)
        out.append((want[int(e["archetype"])], tuple(float(x) for x in e["pos"]), tuple(float(x) for x in e["rot"])))
    return out


def traffic_light_props_count() -> dict:
    try:
        tl = traffic_light_entities()
    except FileNotFoundError:
        return {}
    c = Counter(n for n, _p, _r in tl)
    return {"traffic_light_props": len(tl), **{f"traffic_light_props:{k}": v for k, v in c.items()}}


def audit(out: str | None = None) -> dict[str, list[str]]:
    """Exported ambient outfits (gamedata/population/peds) against each model's
    YMT: every outfit the population can spawn must be a combination the game
    assembles, with all its body components exported."""
    from gta5.assets import ArchiveCache
    from gta5.meta import Meta, Pso, is_pso
    from gta5.peds import parse_ped_variation, ped_files
    from gta5.popexport import _ped_listing, audit_outfits
    from export_chars import dlclist

    root = Path(out) if out else Path(__file__).resolve().parents[1] / "gamedata" / "population"
    ac = ArchiveCache()
    listing = load_listing()
    dl = dlclist(ac)

    def variation_of(model: str):
        loc = ped_files(_ped_listing(listing), model, dl).get(f"{model}.ymt")
        if loc is None:
            return None
        r = ac.read(loc)
        return parse_ped_variation(Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r)
                                   else Meta(r.system, r.graphics))

    bad = audit_outfits(root, variation_of)
    n = len(list((root / "peds").glob("*/*/ped.json")))
    print(f"{n} outfits, {len(bad)} with problems")
    for k, v in bad.items():
        print(f"  {k}: {'; '.join(v)}")
    return bad


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["survey", "export", "lamps", "tiles", "junctions", "scenario-delta", "audit"])
    ap.add_argument("--tiles", default=None, help="scenario-delta: the island tiles to add to (population.py tiles' out)")
    ap.add_argument("--scope", default=None, choices=["country", "all", "update"],
                    help="tiles / scenario-delta: the base-only scenario regions' people points (default country)")
    ap.add_argument("--base", default=None, help="tiles: the gamedata/population whose models the tiles use")
    ap.add_argument("--box", default=None, help="tiles: x0,y0,x1,y1 (GTA) instead of the island")
    ap.add_argument("--jobs", type=int, default=None)
    ap.add_argument("--areas", default="legion,grove,vespucci,sandy,airport")
    ap.add_argument("--no-models", action="store_true")
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    if a.stage == "survey":
        d = survey(a.jobs)
        print(json.dumps({k: v for k, v in d.items() if k != "failures"}, indent=1))
        print(f"failures: {len(d['failures'])}")
        for f in d["failures"][:40]:
            print("  ", f)
    elif a.stage == "audit":
        sys.exit(1 if audit(a.out) else 0)
    elif a.stage == "lamps":
        from gta5.popexport import export_lamps

        export_lamps(a.out)
    elif a.stage == "junctions":
        from gta5.popexport import export_junctions

        if not a.out:
            ap.error("junctions: --out <dir> (packed over res://gamedata/population)")
        export_junctions(a.out)
    elif a.stage == "tiles":
        from gta5.popexport import export_tiles

        if not a.out:
            ap.error("tiles: --out <dir> (a delta over gamedata/population)")
        box = tuple(float(v) for v in a.box.split(",")) if a.box else None
        from gta5.popexport import PEOPLE_BASE_SCOPE

        export_tiles(a.out, a.base, box, scope=a.scope or PEOPLE_BASE_SCOPE)
    elif a.stage == "scenario-delta":
        from gta5.popexport import PEOPLE_BASE_SCOPE, export_scenario_delta

        if not a.tiles or not a.out:
            ap.error("scenario-delta: --tiles <population.py tiles out> --out <dir>")
        export_scenario_delta(a.tiles, a.out, a.scope or PEOPLE_BASE_SCOPE)
    else:
        from gta5.popexport import export

        export(a.areas.split(","), a.out, models=not a.no_models)


if __name__ == "__main__":
    main()
