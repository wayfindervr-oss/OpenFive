"""Interiors (MLO): survey of the story-mode interiors and a prototype
conversion of one of them for the Quest path.

    _tools\\py\\Scripts\\python.exe converter\\interiors.py --survey
    _tools\\py\\Scripts\\python.exe converter\\interiors.py --build v_franklins [--near -14 -1438]

How the game stores an interior (FORMATS.md, "Interiors"):

* the shell and contents are a ``CMloArchetypeDef`` in a YTYP: ``entities``
  (CEntityDef, in the interior's frame, rotations stored inverted like YMAP
  entities), ``rooms`` (CMloRoomDef: name, box, timecycle names, flags,
  floorId, portalCount, attachedObjects = entity indices), ``portals``
  (CMloPortalDef: roomFrom, roomTo, flags, four corners, attachedObjects),
  ``entitySets`` (CMloEntitySet: name hash, locations = room per entity,
  entities: optional props switched by scripts, e.g. Franklin's moving boxes)
  and ``timeCycleModifiers`` (spheres that swap the timecycle inside);
* each placement is a ``CMloInstanceDef`` in a YMAP (``mlo`` flag in the map
  index): position, rotation, groupId, floorId, defaultEntitySets, MLOInstflags;
* lights come from the drawables of the interior's props (CLightAttr).

The prototype exports one instance: its base entities (no entity sets) as
.glb (worldexport, high LOD), their diffuse textures as PNG (raw files,
loaded at runtime), the props' own lights in world space, and an index
entry for scripts/world/quest_interiors.gd. Output (gitignored):
``gamedata/env/interiors/`` (index.json, glb/, tex/) and ``survey.json``.
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.hashes import joaat, meta_hash  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "env" / "interiors"
MAX_TEX = 512   # Quest budget for the prototype's textures (the game's are up to 2048)

# Story-mode interiors of interest (archetype -> role). Names from the YTYPs.
STORY = {
    "v_franklins": "Franklin's aunt's house, Forum Drive, Strawberry (start of the story)",
    "v_franklinshouse": "Franklin's house, Whispymound Drive, Vinewood Hills",
    "v_michael": "Michael's house, Rockford Hills (patchday3ng copy)",
    "v_michael_garage": "Michael's garage",
    "v_trailer": "Trevor's trailer, Sandy Shores (normal)",
    "v_trailertidy": "Trevor's trailer (tidy state)",
    "v_trailertrash": "Trevor's trailer (trashed state)",
    "v_trevors": "Floyd's apartment, Vespucci Beach",
    "v_lesters": "Lester's house, El Burro Heights",
    "v_shop_247": "24/7 stores",
    "v_gen_liquor": "liquor stores (Rob's Liquor ...)",
    "v_gasstation": "LTD gas stations",
    "v_gun": "Ammu-Nation (with range)",
    "v_gun2": "Ammu-Nation",
    "v_clotheslo": "Binco / discount clothes",
    "v_clothesmid": "Suburban",
    "v_clotheshi": "Ponsonbys",
    "v_barbers": "barbers",
    "v_tattoo": "tattoo parlours",
    "v_tattoo2": "tattoo parlours (2)",
    "v_carmod": "Los Santos Customs",
    "v_carmod3": "Los Santos Customs (Beeker's / Benny's style)",
    "v_strip3": "Vanilla Unicorn",
    "v_psycheoffice": "Dr Friedlander's office",
    "v_faceoffice": "Lifeinvader office",
    "v_bahama": "Bahama Mamas",
    "v_ranch": "Trevor's / O'Neil-adjacent ranch house",
    "v_farmhouse": "O'Neil farm house",
    "v_methlab": "Trevor's meth lab",
    "v_janitor": "janitor's apartment (Bureau Raid)",
    "v_lab": "Humane Labs",
    "v_jewel2": "Vangelico jewellery store",
    "v_cinema": "cinemas",
    "v_hospital": "hospital",
    "v_sheriff": "Sandy Shores sheriff",
    "v_policehub": "Mission Row police station",
    "v_firedept": "fire station",
}


def reflection_only(flags: int) -> bool:
    """Entities drawn only in reflections. Observed on v_franklins: bit 29 is
    on almost every interior entity (the shell v_57_franklin_int, doors,
    chairs: bits 24 + 29), so it cannot mean "only in mirrors" alone; the
    mirror proxies carry 22 + 29 without 24, the reflection mesh v_57_reflect
    bit 25. Reflection-only = bit 25 or 27, or bit 29 without bit 24."""
    return bool(flags & (1 << 25) or flags & (1 << 27) or (flags & (1 << 29) and not flags & (1 << 24)))


def to_godot(p) -> list[float]:
    return [float(p[0]), float(p[2]), float(-p[1])]


def _f(sv, name: str, default=None):
    from gta5.meta import label
    v = sv.values.get(name)
    if v is None:
        v = sv.values.get(label(meta_hash(name)), default)
    return v


def mlo_details(ac, idx, arch_hash: int) -> dict | None:
    """Rooms, portals, entity sets, timecycle modifiers of an MLO archetype."""
    from gta5.meta import ArrayRef, Meta, Pso, is_pso
    a = idx.archetypes.get(arch_hash)
    if not a or a["kind"] != "mlo":
        return None
    r = ac.read(tuple(a["ytyp"]))
    c = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
    for sv in c.array(c.root().values["archetypes"]):
        nm = sv.values.get("name")
        if (joaat(nm) if isinstance(nm, str) else nm) != arch_hash:
            continue

        def arr(k):
            v = _f(sv, k)
            return c.array(v) if isinstance(v, ArrayRef) else []

        rooms = []
        for rm in arr("rooms"):
            ao = _f(rm, "attachedObjects")
            rooms.append({"name": rm.values.get("name"), "bb_min": list(_f(rm, "bbMin", (0, 0, 0))[:3]),
                          "bb_max": list(_f(rm, "bbMax", (0, 0, 0))[:3]), "flags": _f(rm, "flags", 0),
                          "floor": _f(rm, "floorId", 0), "portals": _f(rm, "portalCount", 0),
                          "timecycle": _f(rm, "timecycleName", 0), "timecycle2": _f(rm, "secondaryTimecycleName", 0),
                          "objects": ao.count if isinstance(ao, ArrayRef) else 0})
        portals = []
        for pt in arr("portals"):
            ao = _f(pt, "attachedObjects")
            portals.append({"from": _f(pt, "roomFrom", -1), "to": _f(pt, "roomTo", -1), "flags": _f(pt, "flags", 0),
                            "objects": ao.count if isinstance(ao, ArrayRef) else 0})
        sets = []
        for es in arr("entitySets"):
            ents = _f(es, "entities")
            n = es.values.get("name")
            sets.append({"name": idx.names.get(n, f"0x{n:08x}") if isinstance(n, int) else n,
                         "entities": ents.count if isinstance(ents, ArrayRef) else 0})
        ents = arr("entities")
        return {"name": idx.names.get(arch_hash, f"0x{arch_hash:08x}"), "ytyp": a["ytyp"], "entities": len(ents),
                "rooms": rooms, "portals": portals, "entity_sets": sets, "tc_modifiers": len(arr("timeCycleModifiers")),
                "bb_min": list(a.get("bb_min", (0, 0, 0))), "bb_max": list(a.get("bb_max", (0, 0, 0)))}
    return None


def instances(ms) -> dict[int, list]:
    """Active MLO placements: archetype -> [(ymap name, GTA position, rotation (stored))]."""
    out: dict[int, list] = {}
    for yi in ms.active:
        ents = ms.entities(yi)
        if not len(ents):
            continue
        for k in np.nonzero(ents["mlo"])[0]:
            e = ents[k]
            out.setdefault(int(e["archetype"]), []).append(
                (ms.ymaps[yi]["name"], [round(float(x), 2) for x in e["pos"]], [float(x) for x in e["rot"]], bool(ms.ymaps[yi]["flags"] & 1)))
    return out


def survey(ms, log=print) -> dict:
    inst = instances(ms)
    mlos = {h: a for h, a in ms.idx.archetypes.items() if a["kind"] == "mlo"}
    rows = []
    for h in mlos:
        nm = ms.idx.names.get(h, f"0x{h:08x}")
        pl = inst.get(h, [])
        rows.append({"name": nm, "story": STORY.get(nm, ""), "instances": len(pl),
                     "script_ymap_instances": sum(1 for p in pl if p[3]),
                     "places": [{"ymap": p[0], "pos": p[1]} for p in pl[:6]], "ytyp": mlos[h]["ytyp"]})
    rows.sort(key=lambda r: (r["story"] == "", r["name"]))
    det = {}
    for r in rows:
        if r["story"]:
            d = mlo_details(ms.ac, ms.idx, joaat(r["name"]))
            if d:
                det[r["name"]] = {k: d[k] for k in ("entities", "tc_modifiers")} | {
                    "rooms": len(d["rooms"]), "portals": len(d["portals"]), "entity_sets": d["entity_sets"],
                    "room_names": [x["name"] for x in d["rooms"]]}
    placed = sum(1 for r in rows if r["instances"])
    doc = {"mlo_archetypes": len(rows), "placed_in_story_map": placed,
           "instances": sum(r["instances"] for r in rows), "story": det, "all": rows}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT.parent / "interiors_survey.json").write_text(json.dumps(doc, indent=1))
    log(f"interiors: {len(rows)} MLO archetypes, {placed} placed in the story-mode map, {doc['instances']} placements")
    for r in rows:
        if r["story"]:
            d = det.get(r["name"], {})
            log(f"  {r['name']:18s} x{r['instances']:<2d} {d.get('entities', '?'):>4} ents {d.get('rooms', '?'):>3} rooms "
                f"{d.get('portals', '?'):>3} portals {len(d.get('entity_sets', [])):>2} sets  {r['story']}"
                + (f"  @ {r['places'][0]['pos']} ({r['places'][0]['ymap']})" if r["places"] else ""))
    return doc


def _png_of(dds: Path, out: Path) -> bool:
    from PIL import Image
    import build_quest_pack as q
    if out.is_file():
        return True
    a = q.dds_rgba(dds, MAX_TEX)
    if a is None:
        return False
    out.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(a, "RGBA").save(out)
    return True


def build(ms, name: str, near=None, jobs: int = 6, log=print) -> dict:
    """Prototype: one instance of MLO ``name`` (the one nearest ``near``, GTA x/y)."""
    import build_scene as bs
    from gta5.drawable import light_local_position, quat_matrix
    h = joaat(name)
    det = mlo_details(ms.ac, ms.idx, h)
    if det is None:
        raise SystemExit(f"{name}: not an MLO archetype")
    places = instances(ms).get(h, [])
    if not places:
        raise SystemExit(f"{name}: not placed in the story-mode map")
    if near is not None:
        places.sort(key=lambda p: math.hypot(p[1][0] - near[0], p[1][1] - near[1]))
    ymap_name, ipos, irot, _scr = places[0]
    ipos = np.array(ipos, np.float64)
    Ri = quat_matrix(irot)   # MLO instance rotation applies as stored (armenian2 v_carshowroom door / frame match to 0.01 m; quest-pack 7c486b5)
    kids = ms.mlo_entities(h)
    rows = []
    for ce in kids:
        wp = ipos + Ri @ np.asarray(ce.position, np.float64)
        qc = ce.rotation
        R = Ri @ quat_matrix((-qc[0], -qc[1], -qc[2], qc[3]))
        if reflection_only(int(ce.flags)):
            continue
        rows.append((ce.archetype, wp, R, ce.scale_xy, ce.scale_z))
    hashes = sorted({r[0] for r in rows})
    log(f"{name} @ {ipos.tolist()} ({ymap_name}): {len(rows)} entities, {len(hashes)} archetypes, "
        f"{len(det['rooms'])} rooms, {len(det['portals'])} portals, {len(det['entity_sets'])} entity sets")
    exp = bs.export_all(hashes, jobs)
    ok = {hh: v for hh, v in exp.items() if "error" not in v}
    glb_dir = OUT / "glb"
    tex_dir = OUT / "tex"
    glb_dir.mkdir(parents=True, exist_ok=True)
    tex_dir.mkdir(parents=True, exist_ok=True)
    from gta5.gltf import read_glb
    ntex = 0
    for hh, v in ok.items():
        src = bs.MODEL_DIR / v["glb"]
        dst = glb_dir / v["glb"]
        shutil.copyfile(src, dst)
        doc, _b = read_glb(src.read_bytes())
        for m in doc.get("materials", []):
            for key in m.get("extras", {}).get("textures", {}).values():
                if key and _png_of(bs.TEX_DIR / f"{key}.dds", tex_dir / f"{key}.png"):
                    ntex += 1
    # the props' own lights (CLightAttr), world space
    lights = []
    res = bs.HdResolver()
    by_arch: dict[int, list] = {}
    for hh in hashes:
        try:
            d, _arch, _notes = bs.drawable_by_hash(res, hh)
            by_arch[hh] = [(light_local_position(d, la), la) for la in d.lights]
        except Exception:  # noqa: BLE001
            by_arch[hh] = []
    ents = []
    for hh, wp, R, sxy, sz in rows:
        if hh not in ok:
            continue
        M = R @ np.diag([sxy, sxy, sz])
        B = bs.C @ M @ bs.C.T
        o = bs.C @ wp
        ents.append({"glb": f"res://gamedata/env/interiors/glb/{ok[hh]['glb']}",
                     "xf": [round(float(x), 5) for x in (*B[:, 0], *B[:, 1], *B[:, 2], *o)]})
        for lp, la in by_arch.get(hh, []):
            p = wp + M @ lp
            dv = R @ np.asarray(la.direction, np.float64)
            lights.append({"pos": to_godot(p), "dir": to_godot(dv), "type": la.light_type,
                           "colour": [c / 255.0 for c in la.colour], "intensity": la.intensity,
                           "falloff": la.falloff, "falloff_exponent": la.falloff_exponent,
                           "cone_inner": la.cone_inner, "cone_outer": la.cone_outer, "hours": la.time_flags & 0xFFFFFF})
    lo = np.array(det["rooms"][0]["bb_min"]) if det["rooms"] else np.zeros(3)
    hi = np.array(det["rooms"][0]["bb_max"]) if det["rooms"] else np.zeros(3)
    for rm in det["rooms"]:
        lo = np.minimum(lo, rm["bb_min"])
        hi = np.maximum(hi, rm["bb_max"])
    centre_l = (lo + hi) / 2
    centre = ipos + Ri @ centre_l
    radius = float(np.linalg.norm(hi - lo)) / 2 + 25.0
    entry = {"name": name, "ymap": ymap_name, "gta_position": ipos.tolist(), "centre": to_godot(centre),
             "radius": round(radius, 1), "entities": ents, "lights": lights,
             "rooms": [{"name": r["name"], "floor": r["floor"], "portals": r["portals"]} for r in det["rooms"]],
             "portals": len(det["portals"]), "entity_sets": det["entity_sets"],
             "failed": {ms.idx.names.get(hh, hex(hh)): v.get("error") for hh, v in exp.items() if "error" in v}}
    idx_path = OUT / "index.json"
    index = json.loads(idx_path.read_text()) if idx_path.is_file() else {"interiors": []}
    index["interiors"] = [e for e in index["interiors"] if e["name"] != name] + [entry]
    idx_path.write_text(json.dumps(index, separators=(",", ":")))
    log(f"  {len(ents)} entities placed ({len(exp) - len(ok)} archetypes failed), {ntex} textures, {len(lights)} lights, "
        f"centre {entry['centre']}, radius {entry['radius']} m -> {idx_path}")
    return entry


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--survey", action="store_true")
    ap.add_argument("--build")
    ap.add_argument("--near", nargs=2, type=float)
    ap.add_argument("--jobs", type=int, default=6)
    a = ap.parse_args()
    import build_scene as bs
    ms = bs.MapState()
    if a.survey:
        survey(ms)
    if a.build:
        build(ms, a.build, a.near, a.jobs)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
