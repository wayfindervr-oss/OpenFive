"""The wanted level and police dispatch data (roadmap step 6, combat e) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\wanted_data.py
        -> gamedata/weapons/wanted.json

* ``dispatch.meta`` (CDispatchData; the title update's ``update.rpf common/data`` copy over ``common.rpf data``):
  WantedLevelThresholds (wanted points per star), SingleplayerWantedLevelRadius (the search area), HiddenEvasionTimes
  (ms hidden before the stars go), ImmediateDetectionRange / OnScreenImmediateDetectionRange, ParoleDuration,
  LawSpawnDelayMin / Max (SLOW / MEDIUM / FAST), DispatchOrderDistances, WantedResponses (per star: dispatch
  services with NumPedsToSpawn and their vehicle sets), VehicleSets (per set: conditional sets by zone type with
  vehicle / ped / object models), PedVariations.
* ``crimeinformation.meta`` (CCrimeInformations): per crime, WitnessInformation (MaxDistanceToHear, Flags,
  AdditionalFlagsForSP).
* ``popzone.ipl`` + ``zonebind.ymt`` (round 2): every zone box with its ``lawResponseType`` (0 / 1 / 2 =
  VEHICLE_RESPONSE_DEFAULT / _COUNTRYSIDE / _ARMY_BASE, the dispatch vehicle sets' ZoneType: INFERRED order, the army
  zones are all 2, Sandy / Paleto / Grapeseed 1, the city 0) and ``lawResponseTime`` (0 / 1 / 2 = LawSpawnDelay
  SLOW / MEDIUM / FAST: INFERRED order) -> ``zones``.
* ``carcols`` siren settings (round 2) of the vehicle sets' vehicles (carvariations ``sirenSettings`` id ->
  carcols ``Sirens``, the base ``carcols.ymt`` PSO with its field names restored) -> ``sirens``.

Field names are the files' own; the structure is kept close to the XML (lists for Item / repeated tags).
Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
DISPATCH = [("update/update.rpf", "common/data/dispatch.meta"), ("common.rpf", "data/dispatch.meta")]
CRIMES = ("common.rpf", "data/ai/crimeinformation.meta")
LEVELS = ["WantedLevelClean", "WantedLevel1", "WantedLevel2", "WantedLevel3", "WantedLevel4", "WantedLevel5"]


def _num(v: str) -> Any:
    v = v.strip().rstrip("f")
    try:
        f = float(v)
        return int(f) if re.fullmatch(r"-?\d+", v) else f
    except ValueError:
        return {"true": True, "false": False}.get(v.lower(), v)


def to_obj(e: ET.Element) -> Any:
    """value="" -> number; no children -> text; repeated child tags / Items -> lists; key="" Items -> dict."""
    kids = list(e)
    if not kids:
        if "value" in e.attrib:
            return _num(e.attrib["value"])
        return (e.text or "").strip()
    if all(k.tag == "Item" for k in kids) and all("key" in k.attrib for k in kids):
        return {k.attrib["key"]: to_obj(k) for k in kids}
    tags = [k.tag for k in kids]
    if len(set(tags)) == 1 and len(kids) > 1 or tags and tags[0] == "Item":
        return [to_obj(k) for k in kids]
    d: dict[str, Any] = {}
    for k in kids:
        v = to_obj(k)
        if k.tag in d:
            if not isinstance(d[k.tag], list) or not d.get("_multi_" + k.tag):
                d[k.tag] = [d[k.tag]]
                d["_multi_" + k.tag] = True
            d[k.tag].append(v)
        else:
            d[k.tag] = v
    return {k: v for k, v in d.items() if not k.startswith("_multi_")}


def per_level(d: dict) -> list:
    return [d.get(k) for k in LEVELS]


def parse_dispatch(xml: bytes | str) -> dict:
    root = to_obj(ET.fromstring(xml))
    out = dict(root)
    for k in ("WantedLevelThresholds", "SingleplayerWantedLevelRadius", "MultiplayerWantedLevelRadius",
              "HiddenEvasionTimes", "MultiplayerHiddenEvasionTimes"):
        if isinstance(root.get(k), dict):
            out[k] = per_level(root[k])
    # VehicleSets: <Vehicle><Name>..</Name><ConditionalVehicleSets>...</> -> {name: [conditional sets]}
    vs = root.get("VehicleSets")
    if isinstance(vs, dict) and "Vehicle" in vs:
        vs = vs["Vehicle"] if isinstance(vs["Vehicle"], list) else [vs["Vehicle"]]
    sets = {}
    for v in vs or []:
        cs = v.get("ConditionalVehicleSets", [])
        sets[v.get("Name", "")] = cs if isinstance(cs, list) else [cs]
    out["VehicleSets"] = sets
    wr = root.get("WantedResponses", {})
    out["WantedResponses"] = [None] + [((wr.get(k) or {}).get("DispatchServices") or []) for k in LEVELS[1:]]
    return out


def parse_crimes(xml: bytes | str) -> dict:
    root = to_obj(ET.fromstring(xml))
    ci = root.get("CrimeInformations", {})
    return {k: (v if isinstance(v, dict) else {}) for k, v in ci.items()}


SIREN_NAMES = (
    "id timeMultiplier lightFalloffMax lightFalloffExponent lightInnerConeAngle lightOuterConeAngle lightOffset "
    "textureName sequencerBpm leftHeadLight rightHeadLight leftTailLight rightTailLight leftHeadLightMultiples "
    "rightHeadLightMultiples leftTailLightMultiples rightTailLightMultiples useRealLights sirens sequencer rotation "
    "flashiness corona color intensity lightGroup rotate scale scaleFactor flash light spotLight castShadows delta "
    "start speed multiples direction syncToBpm size pull faceCamera").split()
ZONE_TYPES = ["VEHICLE_RESPONSE_DEFAULT", "VEHICLE_RESPONSE_COUNTRYSIDE", "VEHICLE_RESPONSE_ARMY_BASE"]
LAW_TIMES = ["SLOW", "MEDIUM", "FAST"]


def named(v: Any, names: dict[str, str]) -> Any:
    """A PSO tree with its hashed field names ("0x699DD4D9") put back where the name is known."""
    if isinstance(v, dict):
        return {names.get(f"0x{int(k, 16):08X}" if k.lower().startswith("0x") else k, k): named(x, names)
                for k, x in v.items() if k != "_type"}
    if isinstance(v, list):
        return [named(x, names) for x in v]
    return v


def siren_names() -> dict[str, str]:
    from gta5.hashes import meta_hash
    return {f"0x{meta_hash(n):08X}": n for n in SIREN_NAMES}


def vehicle_models(disp: dict) -> list[str]:
    out: list[str] = []
    for sets in disp.get("VehicleSets", {}).values():
        for cs in sets:
            vm = (cs.get("VehicleModels") or {}) if isinstance(cs, dict) else {}
            vs = vm.get("Vehicle", []) if isinstance(vm, dict) else vm
            for v in vs if isinstance(vs, list) else [vs]:
                if v and v.lower() not in out:
                    out.append(v.lower())
    return out


def exported_vehicles() -> list[str]:
    """The models with a vehicle export (gamedata/vehicles/<model>/vehicle.json)."""
    root = OUT.parent / "vehicles"
    return sorted(p.parent.name for p in root.glob("*/vehicle.json")) if root.is_dir() else []


def sirens_for(models: list[str]) -> dict:
    """model -> its siren settings (named fields), for the models whose variation has some."""
    from gta5.assets import ArchiveCache
    from vehicles import build_database  # type: ignore
    from vehicles_listing import load_listing  # type: ignore
    db, _ = build_database(ArchiveCache(), load_listing())
    names = siren_names()
    out = {}
    for m in models:
        v = db.variations.get(m)
        if v is None or v.siren_settings <= 0 or v.siren_settings not in db.sirens:  # id 0: "0_unused"
            continue
        out[m] = named(db.sirens[v.siren_settings], names)
    return out


def zones(ac: Any) -> list[list]:
    """[[box id, x0, y0, x1, y1, lawResponseType, lawResponseTime]] (GTA world x / y)."""
    from gta5 import population as pop
    from gta5.meta import Pso
    boxes = pop.parse_popzone_ipl(ac.read(("update/update.rpf", "common/data/levels/gta5/popzone.ipl"))
                                  .decode("utf-8", "replace"))
    zb = pop.parse_zonebind(Pso(ac.read(("update/update.rpf", "x64/levels/gta5/zonebind.ymt"))))
    out = []
    for b in boxes:
        z = zb.get(b.id.lower())
        if z is None:
            continue
        out.append([b.id, b.min[0], b.min[1], b.max[0], b.max[1], int(z.values.get("lawResponseType", 0) or 0),
                    int(z.values.get("lawResponseTime", 1) or 0)])
    return out


def main() -> int:
    from gta5.assets import ArchiveCache
    ac = ArchiveCache()
    disp = None
    for loc in DISPATCH:
        try:
            disp = parse_dispatch(ac.read(loc))
            src = "/".join(loc)
            break
        except Exception:  # noqa: BLE001
            continue
    doc = {"dispatch": disp, "crimes": parse_crimes(ac.read(CRIMES)), "source": [src, "/".join(CRIMES)],
           "zones": zones(ac), "zone_types": ZONE_TYPES, "law_times": LAW_TIMES,
           # (vehicle weapons and siren round 11-07: every exported vehicle with sirens, not only the dispatch sets':
           # the player can drive the plain police car, the ambulance ... and switch their sirens on)
           "sirens": sirens_for(sorted(set(vehicle_models(disp)) | set(exported_vehicles())))}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "wanted.json").write_text(json.dumps(doc, indent=1))
    print(f"wanted: thresholds {disp['WantedLevelThresholds']}, {len(disp['VehicleSets'])} vehicle sets, "
          f"{len(doc['crimes'])} crimes, {len(doc['zones'])} zones, sirens for {sorted(doc['sirens'])} -> "
          f"{OUT / 'wanted.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
