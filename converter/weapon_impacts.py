"""Bullet impacts on vehicles (combat round 4): the game's weapon effect tables for the vehicle materials.

Sources (update.rpf):
  common/data/effects/weaponfx.dat   WEAPONFX_TABLE: per surface material (CAR_METAL, CAR_PLASTIC, CAR_GLASS,
                                     GLASS_BULLETPROOF, RUBBER ...) one info id per weapon effect group column
                                     (PISTOL_SMALL ... VEHICLE_MG); WEAPONFX_INFO: per id one or more variants
                                     (decal id, size min / max, life, the impact ptfx FX_SYS with its range and scale)
  common/data/effects/decals.dat     per decal id one or more variants: diffuse / normal / spec texture, the atlas
                                     grid (rows x cols) and the cell (idA..idB), specular, wrap, washable
  x64/textures/fxdecal.ytd           the decal textures the vehicle rows use (fxdecal_bullet_bangs, fxdecal_glass,
                                     fxdecal_glass_resistant ...), written as PNG

Writes gamedata/weapons/impacts.json and gamedata/weapons/decals/<texture>.png (scripts/combat/vehicle_hits.gd).

Run: _tools/py/Scripts/python.exe converter/weapon_impacts.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
WEAPONFX = ("update/update.rpf", "common/data/effects/weaponfx.dat")
DECALS = ("update/update.rpf", "common/data/effects/decals.dat")
FXDECAL = ("update/update.rpf", "x64/textures/fxdecal.ytd")
## the weapon effect group columns of WEAPONFX_TABLE, in order (the table's header comment)
COLUMNS = ["PUNCH_KICK", "MELEE_WOOD", "MELEE_METAL", "MELEE_SHARP", "MELEE_GENERIC", "PISTOL_SMALL", "PISTOL_LARGE",
           "PISTOL_SILENCED", "RUBBER", "SMG", "SHOTGUN", "RIFLE_ASSAULT", "RIFLE_SNIPER", "ROCKET", "GRENADE",
           "MOLOTOV", "FIRE", "EXPLOSION", "LASER", "STUNGUN", "HEAVY_MG", "VEHICLE_MG", "SPARE2"]
## the surface materials a vehicle presents (the vehicle's body, its plastic trim, its glass, its tyres), and the map's
## glass (glass round 11-03: weaponfx.dat GLASS, the doors' GLASS_SHOOT_THROUGH panes: scripts/combat/world_glass.gd)
MATERIALS = ["CAR_METAL", "CAR_PLASTIC", "CAR_GLASS", "GLASS_BULLETPROOF", "RUBBER", "GLASS"]
## the bullet resistant glass decals (decals.dat "BULLET IMPACTS AGAINST BULLET RESISTANT GLASS"; no weaponfx row
## names them: the code picks them for FLAG_HAS_BULLET_RESISTANT_GLASS)
EXTRA_DECALS = [14501, 14502]
## the petrol trail decals (decals.dat "PETROL": fxdecal_petrol_trail, a 1 x 4 atlas, 9050-9059), poured by the jerry
## can (missions round 31: scripts/script_vm/petrol_trail.gd)
PETROL_DECALS = list(range(9050, 9060))
INFO_KEYS = ["decal", "stretch_decal", "stretch_dot", "stretch_mult", "range", "r", "g", "b", "a", "size_min",
             "size_max", "overlay_max_rad", "duplicate_reject", "life_min", "life_max", "fade_in", "exclusive_mtl",
             "shotgun_decal", "shotgun_scale", "fx", "fx_range", "fx_scale", "lod_scale"]
DECAL_KEYS = ["diffuse", "normal", "spec", "rows", "cols", "id_a", "id_b", "spec_time", "spec_mult", "spec_falloff",
              "spec_intensity", "spec_fresnel", "parallax_steep", "parallax_scale", "emissive", "wrap_length",
              "use_aniso", "washable", "underwater", "rotate"]


def _lines(text: str, start: str, end: str) -> list[list[str]]:
    out: list[list[str]] = []
    on = False
    for raw in text.splitlines():
        s = raw.strip()
        if s.startswith(start):
            on = True
            continue
        if s.startswith(end):
            break
        if on and s and not s.startswith("#"):
            out.append(s.split())
    return out


def _num(x: str):
    try:
        return int(x)
    except ValueError:
        try:
            return float(x)
        except ValueError:
            return x


def parse_weaponfx(text: str) -> tuple[dict[str, list[int]], dict[int, list[dict]]]:
    """(material -> info id per column, info id -> its variants)."""
    table = {r[0]: [int(x) for x in r[1:]] for r in _lines(text, "WEAPONFX_TABLE_START", "WEAPONFX_TABLE_END")}
    infos: dict[int, list[dict]] = {}
    for r in _lines(text, "WEAPONFX_INFO_START", "WEAPONFX_INFO_END"):
        if len(r) < len(INFO_KEYS) + 1:
            continue
        rec = {k: _num(v) for k, v in zip(INFO_KEYS, r[1:])}
        if rec.get("fx") == "-":
            rec["fx"] = ""
        infos.setdefault(int(r[0]), []).append(rec)
    return table, infos


def parse_decals(text: str) -> dict[int, list[dict]]:
    out: dict[int, list[dict]] = {}
    for r in _lines(text, "DECAL_DEF_START", "DECAL_DEF_END"):
        if len(r) < 9 or not r[0].isdigit():
            continue
        rec = {k: _num(v) for k, v in zip(DECAL_KEYS, r[1:])}
        for k in ("normal", "spec"):
            if rec.get(k) == "-":
                rec[k] = ""
        out.setdefault(int(r[0]), []).append(rec)
    return out


def select(table: dict, infos: dict, decals: dict) -> dict:
    """The vehicle materials' rows, the infos they name and the decals those name."""
    mats = {m: table[m] for m in MATERIALS if m in table}
    ids = sorted({i for row in mats.values() for i in row if i})
    inf = {i: infos[i] for i in ids if i in infos}
    dids = sorted({int(v[k]) for vs in inf.values() for v in vs for k in ("decal", "shotgun_decal") if int(v[k]) > 0}
                  | set(EXTRA_DECALS) | set(PETROL_DECALS))
    dec = {d: decals[d] for d in dids if d in decals}
    return {"columns": COLUMNS, "materials": mats, "infos": {str(k): v for k, v in inf.items()},
            "decals": {str(k): v for k, v in dec.items()}}


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.export import _png
    from gta5.ytd import parse_ytd

    ac = ArchiveCache()
    table, infos = parse_weaponfx(ac.read(WEAPONFX).decode("utf-8", "replace"))
    decals = parse_decals(ac.read(DECALS).decode("utf-8", "replace"))
    doc = select(table, infos, decals)
    want = sorted({v[k] for vs in doc["decals"].values() for v in vs for k in ("diffuse", "normal", "spec") if v[k]})
    td = parse_ytd(ac.read(FXDECAL))
    (OUT / "decals").mkdir(parents=True, exist_ok=True)
    tex: dict[str, str] = {}
    for t in td.textures:
        if t.name.lower() in want:
            fn = f"decals/{t.name.lower()}.png"
            (OUT / fn).write_bytes(_png(t.decode(0)))
            tex[t.name.lower()] = fn
    doc["textures"] = tex
    doc["source"] = f"{WEAPONFX[0]}: {WEAPONFX[1]}, {DECALS[1]}, {FXDECAL[1]}"
    (OUT / "impacts.json").write_text(json.dumps(doc, indent=1))
    print(f"impacts: {len(doc['materials'])} materials, {len(doc['infos'])} infos, {len(doc['decals'])} decals, "
          f"{len(tex)} / {len(want)} textures -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
