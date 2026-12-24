"""Export the world particle tables for the runtime (``scripts/fx/``): vehicle effects and weather
ground systems.

    cd converter
    ..\\_tools\\py\\Scripts\\python.exe -m gta5.ptfx_world

Writes (derived from the player's files, gitignored):

* ``gamedata/ptfx/vehicle_fx.json``: ``x64/data/effects/vfxvehicleinfo.ymt`` (PSO): per vehicle effect
  info (``vfxInfoName`` of ``vehicles.meta``) the exhaust, engine start, misfire, backfire, damage, leak,
  wheel, fire, boat and plane settings. Field names are the case-sensitive joaat of the public field
  names (``meta.meta_hash``); the effect-name hashes are resolved against the exported effect names
  (``gamedata/ptfx/index.json``). Keyed by info name where a known name hashes to the map key, else
  ``0x%08X``.
* ``gamedata/ptfx/weather_ground.json``: the GPU ground systems of ``weather.xml`` (``*_GROUND``: rain
  splashes, blowing snow, ground mist): their emitter and render settings
  (``common:/data/levels/gta5/weather/<name>_emitter_ground.xml`` / ``_render_ground.xml``).
* ``gamedata/ptfx/tex/<name>.png``: the weather textures the ground systems draw (``x64a.rpf
  textures/fxweather.ytd``: ``rain_anim`` (a 5 x 5 splash sheet), ``mist``).
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .ptfx_export import out_root  # noqa: E402

VFX_VEHICLE = ("update/update.rpf", "x64/data/effects/vfxvehicleinfo.ymt")
WEATHER_DIR = ("common.rpf", "data/levels/gta5/weather/")
FXWEATHER = ("x64a.rpf", "textures/fxweather.ytd")
WEATHER_TEXTURES = ("rain_anim", "mist")

# the public field names of CVfxVehicleInfo (vfxvehicleinfo.ymt as CodeWalker / OpenIV export it):
# a prefix x a suffix; only the combinations that hash to a field of the file are used
_PREFIX = ("exhaust", "engineStartup", "misfire", "backfire", "engineDamage", "overturnedSmoke", "leak",
           "wheelFire", "wreckedFire", "wreckedFire2", "wreckedFire3", "petrolTankFire", "wheelPuncture",
           "wheelBurst", "boatEntry", "boatExit", "boatBow", "boatWash", "boatPropeller", "boatLowLod", "boatLowLodWake",
           "planeAfterburner", "planeWingTip", "planeDamageFire", "planeGroundDisturb", "trainSpark",
           "mtlBang", "mtlScrape")
_SUFFIX = ("PtFxEnabled", "PtFxName", "PtFxCutOffSpeed", "PtFxRange", "PtFxScale", "PtFxSpeedEvoMin",
           "PtFxSpeedEvoMax", "PtFxTempEvoMin", "PtFxTempEvoMax", "PtFxThrottleEvoOnGearChange", "PtFxNoPanelName",
           "PtFxPanelOpenName", "PtFxPanelShutName", "PtFxHasPanel", "PtFxHasRotorEvo", "PtFxSpeedThresh",
           "PtFxDurationMin", "PtFxDurationMax", "PtFxRadius", "PtFxOilName", "PtFxPetrolName",
           "PtFxVehicleEvo", "PtFxVehicleScale",
           # boats round 11-04: the bow and low-LOD wake fields (boatBowPtFxForwardName ..., boatLowLodWakePtFxRangeMin ...)
           "PtFxForwardName", "PtFxReverseName", "PtFxForwardMountedName", "PtFxKeelEvoMin", "PtFxKeelEvoMax",
           "PtFxRangeMin", "PtFxRangeMax")
_EXTRA = ("wheelGenericPtFxSet", "wheelGenericDecalSet", "wheelGenericRange", "wheelSkidmarkRearOnly",
          "wheelSkidmarkSlipMult", "wheelSkidmarkPressureMult", "wheelFrictionPtFxFricMult",
          "wheelDisplacementPtFxDispMult", "wheelBurnoutPtFxFricMult", "wheelBurnoutPtFxTempMult",
          "wheelLowLodPtFxScale")
# vfxInfoName values of the story vehicles (vehicles.meta); others stay keyed by hash
INFO_NAMES = ("CAR_GENERIC", "CAR_OFFROAD", "CAR_BULLET", "CAR_HIDDEN_EXHAUST", "CAR_ELECTRIC", "CAR_SPORTS",
              "MOTORBIKE_GENERIC", "BICYCLE_GENERIC", "QUAD_GENERIC", "TRUCK_RIG", "TRUCK_GENERIC",
              "TRUCK_HIDDEN_EXHAUST", "TRUCK_TWIN_EXHAUST", "TRAIN_GENERIC", "TRAILER_GENERIC", "TRAILER_TANKER",
              "TRAILER_HOME", "HELI_GENERIC", "HELI_SKYLIFT", "HELI_FROGGER", "HELI_CARGOBOB", "PLANE_GENERIC",
              "PLANE_CUBAN800", "PLANE_JET", "PLANE_LAZER", "JETSKI_GENERIC", "BOAT_GENERIC", "BOAT_MARQUIS",
              "BOAT_JETMAX", "BOAT_DINGHY", "BOAT_SQUALO", "BOAT_TROPIC", "BOAT_SUBMERSIBLE", "BUS_GENERIC",
              "TANK_GENERIC", "BLIMP_GENERIC", "AMBULANCE_GENERIC", "FIRETRUCK_GENERIC")


def _plain(v):
    from .meta import StructValue

    if isinstance(v, StructValue):
        return {k: _plain(x) for k, x in v.values.items()}
    if isinstance(v, tuple):
        return [round(float(x), 6) for x in v]
    if isinstance(v, float):
        return round(v, 6)
    return v


def vehicle_fx(ac, effect_names: list[str]) -> dict:
    from .hashes import joaat
    from .meta import Pso

    m = Pso(bytes(ac.read(VFX_VEHICLE)))
    root = m.root()
    infos = next(iter(root.values.values()))  # vfxVehicleInfos: a map, joaat(vfxInfoName) -> CVfxVehicleInfo
    fields = {f"0x{joaat(p + s, lower=False):08X}": p + s for p in _PREFIX for s in _SUFFIX}
    fields.update({f"0x{joaat(n, lower=False):08X}": n for n in _EXTRA})
    fx = {}
    for n in effect_names:
        fx[joaat(n)] = n
    keyname = {}
    for n in INFO_NAMES:
        full = "VFXVEHICLEINFO_" + n
        keyname[joaat(full)] = full
        keyname[joaat(full, lower=False)] = full
    out: dict = {}
    unnamed = set()
    for k, sv in infos.items():
        h = int(k, 16) if isinstance(k, str) else int(k)
        row: dict = {}
        for fk, v in _plain(sv).items():
            nm = fields.get(fk)
            if nm is None:
                unnamed.add(fk)
                continue
            if nm.endswith("Name") and isinstance(v, int):
                v = fx.get(v, "" if v == 0 else f"0x{v:08X}")
            row[nm] = v
        out[keyname.get(h, f"0x{h:08X}")] = row
    return {"infos": out, "unnamed_fields": len(unnamed)}


_NUM = re.compile(r"-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?")


def parse_gpufx_xml(text: str) -> dict:
    """``rage__ptxgpuDrop{Emitter,Render}Settings``: ``<name x=".." y=".." z=".." w=".." />`` vectors and
    ``<name value=".." />`` scalars."""
    out: dict = {}
    for m in re.finditer(r"<(\w+)\s+([^>]*?)/>", text):
        name, attrs = m.group(1), dict(re.findall(r'(\w+)="([^"]*)"', m.group(2)))
        if "value" in attrs:
            v = attrs["value"]
            out[name] = (v == "true") if v in ("true", "false") else float(v)
        else:
            out[name] = [float(attrs[c]) for c in ("x", "y", "z", "w") if c in attrs]
    return out


def weather_ground(ac) -> dict:
    a = ac.get(WEATHER_DIR[0])
    out = {}
    for e in a.files():
        p = a.entry_path(e).lower()
        if not p.startswith(WEATHER_DIR[1]) or not p.endswith(".xml"):
            continue
        stem = p.rsplit("/", 1)[-1][:-4]
        if "_ground" not in stem:
            continue
        out[stem] = parse_gpufx_xml(bytes(a.read(e)).decode("latin-1"))
    return out


def main(argv: list[str] | None = None) -> int:
    from PIL import Image

    from .assets import ArchiveCache
    from .ytd import parse_ytd

    out = out_root()
    idx = json.loads((out / "index.json").read_text())
    names = sorted({e for v in idx["lists"].values() for e in v["effects"]})
    ac = ArchiveCache()
    veh = vehicle_fx(ac, names)
    (out / "vehicle_fx.json").write_text(json.dumps(veh, indent=0))
    ground = weather_ground(ac)
    (out / "weather_ground.json").write_text(json.dumps(ground, indent=1))
    td = parse_ytd(ac.read(FXWEATHER)).by_name()
    (out / "tex").mkdir(parents=True, exist_ok=True)
    for n in WEATHER_TEXTURES:
        t = td.get(n)
        if t is not None:
            Image.fromarray(t.decode(0), "RGBA").save(out / "tex" / f"{n}.png")
    ac.close()
    ex = {k: v.get("exhaustPtFxName") for k, v in veh["infos"].items() if v.get("exhaustPtFxEnabled")}
    print(f"vehicle fx: {len(veh['infos'])} infos ({sum(not k.startswith('0x') for k in veh['infos'])} named), "
          f"{veh['unnamed_fields']} unnamed fields; exhausts {ex}")
    print(f"weather ground settings: {sorted(ground)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
