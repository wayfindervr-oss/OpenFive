"""Map objects that cutscenes hide (HIDE_OBJECTS / SHOW_OBJECTS events, ``rage__cutfHiddenModelObject``).

    _tools\\py\\Scripts\\python.exe -m gta5.cuthide [--all]        (from converter/)

A hidden object names an archetype (``cName``), a world position and a radius: the game hides the
map entity of that archetype found within the radius while the cutscene plays (usually because the
cutscene brings its own animated copy: armenian_1_int hides the office door v_ilev_fib_door1 and
plays v_ilev_fib_door1_s). Every story cutscene's hidden objects are matched here against the map
index (gta5.mapindex: every YMAP entity placement) by archetype within the radius (+0.25 m).
Objects with no YMAP match are usually interior (MLO) entities, placed by the interior's instance
transform; they are listed as ``mlo_or_unmatched`` for the interior builder to resolve.

Output (cache, derived from the player's files): ``<cache>/cutscenes/hidden_entities.json``:
``{"entities": [{archetype, name, pos, radius, ymap, index, cutscenes: [...]}], "unmatched": [...]}``.
The Quest pack builder keeps the matched entities out of its merged meshes as separately placed
nodes (proposal: scripts/cutscene/proposals/), so the runtime can hide them
(QuestWorld.hide_map_entities, CutsceneRuntime HIDE_OBJECTS / SHOW_OBJECTS).
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import defaultdict
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

import numpy as np  # noqa: E402

from .cutfile import parse_cut, resolve  # noqa: E402
from .paths import cache_dir  # noqa: E402

MARGIN = 0.25


def hidden_objects(names: list[str], log=print) -> list[dict]:
    from .assets import ArchiveCache
    from .cutsurvey import index, load_listing

    win, _swin, _c = index(load_listing(4))
    ac = ArchiveCache()
    out = []
    for n in names:
        if n not in win:
            continue
        try:
            cf = parse_cut(bytes(ac.read((win[n][0], win[n][1]))), n)
        except Exception as ex:  # noqa: BLE001
            log(f"{n}: {ex}")
            continue
        hide_t = defaultdict(list)
        for e in cf.events:
            if e.id in (14, 15):
                hide_t[e.object_id].append([round(e.time, 4), e.id == 14])
        for o in cf.objects.values():
            if o.kind not in ("hidden", "fixup"):
                continue
            out.append({"cutscene": n, "object": o.id, "kind": o.kind, "archetype": int(o.fields.get("cName") or 0),
                        "pos": list(o.fields.get("vPosition") or (0, 0, 0)), "radius": float(o.fields.get("fRadius") or 0.0),
                        "events": hide_t.get(o.id, [])})
    ac.close()
    return out


def match(objs: list[dict], strings: dict | None) -> dict:
    from .mapindex import load

    ymaps, ent, _df = load()
    by_arch: dict[int, np.ndarray] = {}
    arch = ent["archetype"]
    order = np.argsort(arch, kind="stable")
    sa = arch[order]
    matched: dict[tuple, dict] = {}
    unmatched = []
    for o in objs:
        a = o["archetype"] & 0xFFFFFFFF
        if a not in by_arch:
            lo, hi = np.searchsorted(sa, a, "left"), np.searchsorted(sa, a, "right")
            by_arch[a] = order[lo:hi]
        cand = by_arch[a]
        hit = []
        if len(cand):
            d = np.linalg.norm(ent["pos"][cand] - np.array(o["pos"], dtype=np.float32), axis=1)
            hit = [int(cand[k]) for k in np.flatnonzero(d <= o["radius"] + MARGIN)]
        nm = resolve(a, strings).lower()
        if not hit:
            unmatched.append({**o, "name": nm})
            continue
        for i in hit:
            e = ent[i]
            key = (ymaps[int(e["ymap"])]["name"], int(e["index"]))  # patch / DLC copies of one ymap: once
            m = matched.setdefault(key, {"archetype": a, "name": nm, "pos": [float(x) for x in e["pos"]],
                                         "ymap": ymaps[int(e["ymap"])]["name"], "index": int(e["index"]),
                                         "radius": o["radius"], "cutscenes": []})
            if [o["cutscene"], o["object"]] not in m["cutscenes"]:
                m["cutscenes"].append([o["cutscene"], o["object"]])
    return {"entities": list(matched.values()), "unmatched": unmatched}


MLO_REACH = 200.0  # an interior instance's entities lie within this of its origin


def match_mlo(res: dict, log=print) -> dict:
    """Resolves the hidden objects no YMAP places against interior (MLO) entities, base and entity
    sets: world position = instance position + R(instance quaternion, as stored) x entity position,
    the transform build_quest_pack.interior_entities applies to build the interiors, so the pack's
    hidden-entity keys (5 cm match) find them (armenian_1_int: the therapist's office door
    v_ilev_fib_door1, the easy chair and the sofa, which the cutscene replaces with its own copies)."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build_scene as bs
    from .drawable import quat_matrix

    ms = bs.MapState()
    mlo = np.flatnonzero(ms.ents["mlo"] != 0)
    mpos = ms.ents["pos"][mlo].astype(np.float64)
    kids_cache: dict[int, list] = {}
    still = []
    seen: dict[tuple, dict] = {}
    for o in res["unmatched"]:
        a = o["archetype"] & 0xFFFFFFFF
        p = np.asarray(o["pos"], np.float64)
        hit = False
        for i in mlo[np.linalg.norm(mpos - p, axis=1) < MLO_REACH]:
            e = ms.ents[i]
            h = int(e["archetype"])
            if h not in kids_cache:
                kids = [("", ce) for ce in ms.mlo_entities(h)]
                for sn, sents in ms.mlo_entity_sets(h):
                    kids += [(sn, ce) for ce in sents]
                kids_cache[h] = kids
            q = e["rot"].astype(np.float64)
            Ri = quat_matrix((q[0], q[1], q[2], q[3]))
            ipos = e["pos"].astype(np.float64)
            for k, (sn, ce) in enumerate(kids_cache[h]):
                if int(ce.archetype) & 0xFFFFFFFF != a:
                    continue
                wp = ipos + Ri @ np.asarray(ce.position, np.float64)
                if np.linalg.norm(wp - p) > o["radius"] + MARGIN:
                    continue
                iname = (ms.idx.names.get(h) or f"0x{h:08x}").lower()
                key = (iname, round(float(wp[0]), 2), round(float(wp[1]), 2), round(float(wp[2]), 2))
                m = seen.setdefault(key, {"archetype": a, "name": o["name"], "pos": [float(x) for x in wp],
                                          "ymap": f"mlo:{iname}" + (f":{sn}" if sn else ""), "index": k,
                                          "radius": o["radius"], "cutscenes": []})
                if [o["cutscene"], o["object"]] not in m["cutscenes"]:
                    m["cutscenes"].append([o["cutscene"], o["object"]])
                hit = True
        if not hit:
            still.append(o)
    ms.ac.close()
    log(f"interior entities: {len(seen)} matched for {len(res['unmatched']) - len(still)} hidden objects, "
        f"{len(still)} still unmatched")
    return {"entities": res["entities"] + list(seen.values()), "unmatched": still}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--all", action="store_true", help="every cutscene, not only the story set")
    a = ap.parse_args()
    from . import ysc_strings

    sv = json.loads((cache_dir() / "cutscenes" / "survey.json").read_text())["cutscenes"]
    names = sorted(n for n, r in sv.items() if a.all or r.get("story"))
    objs = hidden_objects(names)
    res = match_mlo(match(objs, ysc_strings.load()))
    p = cache_dir() / "cutscenes" / "hidden_entities.json"
    p.write_text(json.dumps(res, indent=0))
    cuts = {o["cutscene"] for o in objs}
    print(f"{len(names)} cutscenes, {len(cuts)} hide map objects: {len(objs)} hidden objects -> "
          f"{len(res['entities'])} YMAP entities matched, {len(res['unmatched'])} not in any YMAP (interior / MLO) -> {p}")


if __name__ == "__main__":
    main()
