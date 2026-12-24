"""Map objects scripts look up by model: where the map places them.

Story scripts find props the map (not the script) placed with
GET_CLOSEST_OBJECT_OF_TYPE / DOES_OBJECT_OF_TYPE_EXIST_AT_COORDS and the door
natives (armenian2's trigger waits for the showroom door v_ilev_fib_door1 and
swaps prop_employee_month_01). The engine answers those from this index:
every placement of the queried models in the active map, outside entities from
the YMAPs and interior entities from their MLO instances (the instance
transform applied as build_scene does it).

    _tools\\py\\Scripts\\python.exe -m gta5.mapobjects [scripts...]   # default: the flow-table missions

Output (derived from the player's files, gitignored): ``gamedata/map_objects.json``
``{"models": {"<hash hex>": {"name": ..., "at": [[x, y, z, heading], ...]}}, "scripts": [...]}``
(GTA world coordinates, heading in degrees). ``--ipls=facelobby[,...]``: those script-requested IPLs' placements
count too (kept by later exports, ``"ipls"``).
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import numpy as np

from .paths import REPO_ROOT

# natives whose arguments name a map object model (nativedb names; the model's slot from the end of
# the pushed arguments is not fixed, so every model-hash constant in the call's argument window counts)
LOOKUP_NATIVES = ("GET_CLOSEST_OBJECT_OF_TYPE", "DOES_OBJECT_OF_TYPE_EXIST_AT_COORDS", "ADD_DOOR_TO_SYSTEM",
                  "DOOR_SYSTEM_FIND_EXISTING_DOOR", "SET_STATE_OF_CLOSEST_DOOR_OF_TYPE",
                  "GET_STATE_OF_CLOSEST_DOOR_OF_TYPE", "CREATE_MODEL_SWAP", "CREATE_MODEL_HIDE",
                  "REMOVE_MODEL_SWAP", "REMOVE_MODEL_HIDE", "SET_ENTITY_COORDS_NO_OFFSET",
                  "PLAY_ENTITY_ANIM", "REGISTER_OBJECT_SCRIPT_BRAIN")
# unnamed in this build, identified by use (pins proposed)
LOOKUP_HASHES = {0xE10356B235A70E70: "DOES_OBJECT_OF_TYPE_EXIST_AT_COORDS"}
OUT = REPO_ROOT / "gamedata" / "map_objects.json"


def queried_models(scripts: list[str]) -> dict[int, set[str]]:
    """model hash -> scripts that pass it to a map-object lookup native."""
    from .assets import AssetIndex
    from .ysc_install import story_scripts
    from .ysc_natives import NativeResolver
    from .ysc_ops import sweep

    idx = AssetIndex.load_or_build()
    r = NativeResolver.load()
    installed = story_scripts()
    out: dict[int, set[str]] = {}
    for sc in scripts:
        if sc not in installed:
            continue
        p = installed[sc].load()
        ins = list(sweep(p.code))
        for k, i in enumerate(ins):
            if i.name != "NATIVE":
                continue
            h = p.natives[i.args[2]]
            nm = (r.name(h) or "").split("::")[-1]
            if nm not in LOOKUP_NATIVES and h not in LOOKUP_HASHES:
                continue
            for x in ins[max(0, k - 14):k]:
                if x.name.startswith("PUSH_CONST") and x.args and isinstance(x.args[0], int):
                    v = x.args[0] & 0xFFFFFFFF
                    if v in idx.archetypes and idx.archetypes[v].get("kind") != "mlo":
                        out.setdefault(v, set()).add(sc)
    return out


def _heading(q) -> float:
    """GTA heading (degrees) of a world rotation quaternion (x, y, z, w)."""
    x, y, z, w = (float(c) for c in q)
    return math.degrees(math.atan2(2.0 * (w * z + x * y), 1.0 - 2.0 * (y * y + z * z))) % 360.0


def placements(models: set[int], ipls: list[str] | None = None) -> dict[int, list[list[float]]]:
    """Every active placement of the models: [x, y, z, heading]. ``ipls``: YMAPs the scripts request at run time
    (REQUEST_IPL) whose placements count too (missions round 23: lester1's prototype case, prop_security_case_01, is
    an entity of Lifeinvader's office, v_faceoffice, which only the facelobby IPL places)."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build_scene as bs  # type: ignore
    from .drawable import quat_matrix

    ms = bs.MapState()
    found: dict[int, list[list[float]]] = {}
    want = np.array(sorted(models), dtype=np.uint32)
    names = {n.lower() for n in (ipls or [])}
    active = set(ms.active)
    extra = [i for i, y in enumerate(ms.ymaps) if str(y["name"]).lower() in names and i not in active]
    for yi in list(ms.active) + extra:
        ents = ms.entities(yi)
        if not len(ents):
            continue
        hit = np.isin(ents["archetype"], want)
        for k in np.nonzero(hit)[0]:
            e = ents[k]
            q = e["rot"].astype(np.float64)
            found.setdefault(int(e["archetype"]), []).append(
                [round(float(c), 3) for c in e["pos"]] + [round(_heading((-q[0], -q[1], -q[2], q[3])), 2)])
        for k in np.nonzero(ents["mlo"])[0]:
            inst = ents[k]
            children = [ce for ce in ms.mlo_entities(int(inst["archetype"])) if (ce.archetype & 0xFFFFFFFF) in models]
            if not children:
                continue
            qi = inst["rot"].astype(np.float64)
            # an MLO instance's rotation applies as stored (not conjugated like plain YMAP entities): the
            # scripts' own coordinates of v_carshowroom's door and frame match it to 0.01 m (armenian2)
            ri = quat_matrix((qi[0], qi[1], qi[2], qi[3]))
            for ce in children:
                wp = inst["pos"] + ri @ np.asarray(ce.position, dtype=np.float64)
                qc = ce.rotation
                rc = quat_matrix((qc[0], qc[1], qc[2], qc[3])) if bs.MLO_CHILD_ROT_DIRECT else \
                    quat_matrix((-qc[0], -qc[1], -qc[2], qc[3]))
                m = ri @ rc
                found.setdefault(ce.archetype & 0xFFFFFFFF, []).append(
                    [round(float(c), 3) for c in wp] + [round(math.degrees(math.atan2(-m[0, 1], m[1, 1])) % 360.0, 2)])
    # the same placement reached twice (an IPL's YMAP listed again by the map index, an interior both active and
    # requested) is kept once
    for h, ps in found.items():
        uniq: list[list[float]] = []
        for p in ps:
            if not any(abs(p[0] - u[0]) < 0.01 and abs(p[1] - u[1]) < 0.01 and abs(p[2] - u[2]) < 0.01 for u in uniq):
                uniq.append(p)
        found[h] = uniq
    return found


def export(scripts: list[str], ipls: list[str] | None = None) -> dict:
    from .assets import AssetIndex

    idx = AssetIndex.load_or_build()
    q = queried_models(scripts)
    old = json.loads(OUT.read_text(encoding="utf-8")) if OUT.is_file() else {}
    ipls = sorted(set(ipls or []) | set(old.get("ipls", [])))   # an earlier export's IPLs are kept
    at = placements(set(q), ipls)
    doc = {"scripts": sorted(scripts), "ipls": ipls, "models": {}}
    if "rayfire" in old:  # the rayfire placements (--rayfire) are kept
        doc["rayfire"] = old["rayfire"]
    for h in sorted(q):
        doc["models"][f"{h:08x}"] = {"name": idx.name(h), "at": at.get(h, []), "scripts": sorted(q[h])}
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, separators=(",", ":")), encoding="utf-8")
    placed = sum(1 for v in doc["models"].values() if v["at"])
    print(f"{len(q)} queried models, {placed} placed by the map, "
          f"{sum(len(v['at']) for v in doc['models'].values())} placements -> {OUT}")
    return doc


def rayfire_placements() -> dict:
    """Rayfire composite entities (missions round 20): every placement of a ``compositeEntityTypes`` item
    (build_scene.composite_types) in the active map, outside and in interiors, keyed by the composite's name
    hash: ``{"<hash hex>": {"name", "start_imap", "end_imap", "at": [[x, y, z, heading], ...]}}``.
    GET_RAYFIRE_MAP_OBJECT(x, y, z, radius, name) answers from it (scripts/script_vm/natives/natives_rope.gd)."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import build_scene as bs  # type: ignore
    from .assets import AssetIndex

    idx = AssetIndex.load_or_build()
    comps = bs.composite_types(bs.MapState())
    at = placements(set(comps))
    out = {}
    for h in sorted(comps):
        c = comps[h]
        name = idx.name(h) or ""
        if not name or name.startswith("0x"):
            # the composite's ytyp is named after it (des_stilthouse.ytyp holds des_stilthouse)
            name = Path(str(c.get("ytyp", ["", ""])[-1])).stem
        out[f"{h:08x}"] = {"name": name.lower(), "start_imap": idx.name(int(c.get("start_imap", 0))) or "",
                           "end_imap": idx.name(int(c.get("end_imap", 0))) or "", "at": at.get(h, [])}
    return out


def export_rayfire() -> None:
    """Merge the rayfire placements into gamedata/map_objects.json (key ``rayfire``; ``models`` is kept)."""
    doc = json.loads(OUT.read_text(encoding="utf-8")) if OUT.is_file() else {"scripts": [], "models": {}}
    doc["rayfire"] = rayfire_placements()
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, separators=(",", ":")), encoding="utf-8")
    placed = sum(1 for v in doc["rayfire"].values() if v["at"])
    print(f"{len(doc['rayfire'])} rayfire composites, {placed} placed by the map -> {OUT}")


def main() -> None:
    ipls = [x for a in sys.argv[1:] if a.lower().startswith("--ipls=") for x in a.split("=", 1)[1].split(",") if x]
    args = [a.lower() for a in sys.argv[1:] if not a.lower().startswith("--ipls=")]
    if args == ["--rayfire"]:
        export_rayfire()
        return
    if not args:
        from .ysc_flow import table

        doc = json.loads((REPO_ROOT / "build" / "flow_table.json").read_text())
        names = sorted(p.stem for p in (REPO_ROOT / "gamedata" / "scripts").glob("*.qsc"))
        args = sorted({m["script"].lower() for m in table(doc, names) if not m["script"].startswith("0x")})
        args += ["mission_triggerer_a", "mission_triggerer_b", "mission_triggerer_c", "mission_triggerer_d"]
        # the object script brains' models (ATMs, vending machines, TVs...: REGISTER_OBJECT_SCRIPT_BRAIN)
        args += ["standard_global_init"]
        # the shops (shops round 2: the tattoo parlours seat their intro on the stool, v_ret_ta_stool)
        args += ["shop_controller", "carmod_shop", "clothes_shop_sp", "hairdo_shop_sp", "tattoo_shop", "gunclub_shop"]
        if OUT.is_file():  # keep the scripts an earlier export was asked for (the shops...)
            args = sorted(set(args) | set(json.loads(OUT.read_text(encoding="utf-8")).get("scripts", [])))
    export(args, ipls)


if __name__ == "__main__":
    main()
