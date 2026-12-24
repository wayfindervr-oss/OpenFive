"""The police dispatch's ped models (roadmap step 6, combat e2) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\police_peds.py [--models s_m_y_cop_01,...]
        -> gamedata/weapons/peds/<model>/<outfit>/ (the population exporter's ped format: glb + med / low LODs,
           atlases, textures, ped.json), gamedata/weapons/police_peds.json (model -> outfits, female, movement)

The models are the ped models of dispatch.meta's vehicle sets for the story-mode police responses (gamedata/
weapons/wanted.json, converter/wanted_data.py), by default the POLICE_CAR / POLICE_ROAD_BLOCK_CARS / SWAT sets
(S_M_Y_Cop_01, S_M_Y_Sheriff_01, S_M_Y_Swat_01). Exported with gta5/popexport.export_peds (the same LODs and
atlases the ambient peds use), so the runtime loads them through AmbientPed.

Round 2: also the sets' vehicle models that gamedata/vehicles lacks (the countryside SHERIFF / sheriff2), through
the vehicles exporter (gta5/vehexport.export_models, the same format and index.json as converter/vehicles.py
export) -- ``--vehicles-out`` for another folder, ``--no-vehicles`` to skip.

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
SETS = ["POLICE_CAR", "POLICE_ROAD_BLOCK_CARS", "SWAT_JEEP"]


def models_from_wanted(path: Path) -> list[str]:
    doc = json.loads(path.read_text())
    out: list[str] = []
    for name in SETS:
        for cs in doc["dispatch"]["VehicleSets"].get(name, []):
            if not isinstance(cs, dict) or cs.get("ZoneType") == "VEHICLE_RESPONSE_ARMY_BASE":
                continue
            peds = (cs.get("PedModels") or {}).get("Ped", [])
            for p in peds if isinstance(peds, list) else [peds]:
                if p and p.lower() not in out:
                    out.append(p.lower())
    return out


def vehicles_from_wanted(path: Path) -> list[str]:
    doc = json.loads(path.read_text())
    out: list[str] = []
    for name in SETS:
        for cs in doc["dispatch"]["VehicleSets"].get(name, []):
            if not isinstance(cs, dict) or cs.get("ZoneType") == "VEHICLE_RESPONSE_ARMY_BASE":
                continue
            vm = cs.get("VehicleModels") or {}
            vs = vm.get("Vehicle", []) if isinstance(vm, dict) else vm
            for v in vs if isinstance(vs, list) else [vs]:
                if v and v.lower() not in out:
                    out.append(v.lower())
    return out


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.popexport import PopData, export_peds
    from pop_listing import load_listing  # type: ignore

    ap = argparse.ArgumentParser()
    ap.add_argument("--models", default="")
    ap.add_argument("--vehicles-out", default="")
    ap.add_argument("--no-vehicles", action="store_true")
    a = ap.parse_args()
    if not a.no_vehicles:
        vroot = Path(a.vehicles_out) if a.vehicles_out else REPO_ROOT / "gamedata" / "vehicles"
        missing = [v for v in vehicles_from_wanted(OUT / "wanted.json") if not (vroot / v / "vehicle.json").is_file()]
        if missing:
            from gta5.vehexport import export_models
            export_models(missing, str(vroot))
        print(f"police vehicles: exported {missing or 'none missing'} -> {vroot}")
    models = [m.strip().lower() for m in a.models.split(",") if m.strip()] or models_from_wanted(OUT / "wanted.json")
    pd = PopData(ArchiveCache(), load_listing())
    info, _tags = export_peds(pd, models, OUT)
    doc = {}
    for m, i in info.items():
        mv = i.get("movement_clip_set", 0)
        doc[m] = {"outfits": [o["dir"] for o in i.get("outfits", [])], "female": bool(i.get("female", False)),
                  "movement": pd.name(mv).lower() if mv else ""}
    (OUT / "police_peds.json").write_text(json.dumps(doc, indent=1))
    print(f"police peds: {list(doc)} -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
