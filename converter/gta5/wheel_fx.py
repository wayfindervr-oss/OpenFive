"""Export the game's tyre effect tables for the runtime (vehicle effects round 11-05: skid marks and tyre smoke,
``scripts/vehicles/vehicle_wheel_fx.gd``).

    cd converter
    ..\\_tools\\py\\Scripts\\python.exe -m gta5.wheel_fx [--delta ..\\build\\vfx1105]

Reads (the player's files, ``update/update.rpf``; nothing of them is committed):

* ``common/data/effects/wheelfx.dat``: per VFX material group (TARMAC, SAND_LOOSE ...) and tyre state (four tables:
  ``VEHFX_INFO`` dry, ``_BURST`` dry and burst, ``_WET``, ``_BURST_WET``) the skid mark (slip and pressure thresholds,
  three decal ids, a colour tint), the friction effects (threshold, three effect names), the displacement effects
  (threshold, three names + a LOD one), the burnout (friction and temperature evolution ranges, three names) and a
  light (on, colour min / max, intensity, range, falloff). The three names / ids are the sets vfxvehicleinfo's
  ``wheelGenericPtFxSet`` / ``wheelGenericDecalSet`` pick (1 cars, 2 bikes, 3 tanks: the file's columns
  ``*_FX_1..3``, its ``_Bike`` / ``_Tank`` names).
* ``common/data/materials/materials.dat``: per collision material row its FX GROUP (column 3): the row the
  footstep / tyre surface grid holds (``gamedata/audio/surfaces``) -> the wheelfx row.
* ``common/data/effects/decals.dat``: the tyre decal ids' texture, atlas grid and cell, and wrap length.
* ``x64/textures/fxdecal.ytd``: the tyre decal textures (``fxdecal_tyre_01`` / ``_02``: 1 x 8 atlases of skid
  strips, ``fxdecal_tyre_slick_01`` / ``_02``), written as PNG.

Writes ``gamedata/ptfx/wheel_fx.json`` and ``gamedata/ptfx/tex/<texture>.png`` (and, with ``--delta DIR``, the same
files under DIR for a small delta pack: ``converter/godot/pack_dir.gd -- --src=DIR --dir=res://gamedata/ptfx``).
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

WHEELFX = ("update/update.rpf", "common/data/effects/wheelfx.dat")
MATERIALS = ("update/update.rpf", "common/data/materials/materials.dat")
DECALS = ("update/update.rpf", "common/data/effects/decals.dat")
FXDECAL = ("update/update.rpf", "x64/textures/fxdecal.ytd")
TABLES = {"dry": "VEHFX_INFO", "burst": "VEHFX_INFO_BURST", "wet": "VEHFX_INFO_WET", "burst_wet": "VEHFX_INFO_BURST_WET"}
## the row layout (the file's two header lines): name, then these fields (count of values each)
ROW_FIELDS: tuple[tuple[str, int, str], ...] = (
    ("slip", 2, "f"), ("pressure", 2, "f"), ("decal", 3, "i"), ("tint", 3, "i"),
    ("fric_thresh", 2, "f"), ("fric_fx", 3, "s"),
    ("disp_thresh", 2, "f"), ("disp_fx", 3, "s"), ("disp_fx_lod", 1, "s"),
    ("burn_fric_evo", 2, "f"), ("burn_temp_evo", 2, "f"), ("burnout_fx", 3, "s"),
    ("light_on", 1, "i"), ("light_col_min", 3, "i"), ("light_col_max", 3, "i"),
    ("light_intensity", 2, "f"), ("light_range", 2, "f"), ("light_falloff", 2, "f"),
)
ROW_LEN = 1 + sum(n for _, n, _ in ROW_FIELDS)
## decals.dat row: id, diffuse, normal, specular, rows, cols, id a, id b, specular time / mult / falloff / intensity /
## fresnel, parallax steep / scale, emissive, wrap length, use aniso, washable, underwater create / fade, rotate camera
DECAL_WRAP_COL = 16


def _num(tok: str, kind: str):
    if kind == "s":
        return "" if tok == "-" else tok.lower()
    if kind == "i":
        return int(float(tok))
    return float(tok)


def parse_row(tokens: list[str]) -> dict:
    """One wheelfx.dat row (name + ROW_LEN - 1 values) -> its fields."""
    if len(tokens) < ROW_LEN:
        raise ValueError(f"wheelfx row {tokens[:1]}: {len(tokens)} values, {ROW_LEN} expected")
    out: dict = {}
    i = 1
    for name, n, kind in ROW_FIELDS:
        vals = [_num(t, kind) for t in tokens[i:i + n]]
        out[name] = vals[0] if n == 1 else vals
        i += n
    return out


def parse_wheelfx(text: str) -> dict[str, dict[str, dict]]:
    """table ("dry", "burst", "wet", "burst_wet") -> VFX group -> row."""
    tables: dict[str, dict[str, dict]] = {}
    cur: str | None = None
    by_start = {v + "_START": k for k, v in TABLES.items()}
    by_end = {v + "_END": k for k, v in TABLES.items()}
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        tok = s.split()
        if tok[0] in by_start:
            cur = by_start[tok[0]]
            tables[cur] = {}
            continue
        if tok[0] in by_end:
            cur = None
            continue
        if cur is not None:
            tables[cur][tok[0]] = parse_row(tok)
    return tables


def parse_materials_fx(text: str) -> list[str]:
    """materials.dat: per material row (after the version line) its FX GROUP (the third column)."""
    rows = [ln.split() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("#")]
    return [r[2] if len(r) > 2 else "" for r in rows[1:]]


def parse_materials_names(text: str) -> list[str]:
    rows = [ln.split() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("#")]
    return [r[0] for r in rows[1:]]


def parse_tyre_decals(text: str, ids: set[int]) -> dict[int, dict]:
    """decals.dat rows of the wanted ids (the first variant of each): texture, grid, cell, wrap length."""
    out: dict[int, dict] = {}
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        tok = s.split()
        try:
            did = int(tok[0])
        except ValueError:
            continue
        if did not in ids or did in out or len(tok) <= DECAL_WRAP_COL:
            continue
        out[did] = {"diffuse": tok[1].lower(), "normal": "" if tok[2] == "-" else tok[2].lower(),
                    "rows": int(tok[4]), "cols": int(tok[5]), "cell": [int(tok[6]), int(tok[7])],
                    "wrap_length": float(tok[DECAL_WRAP_COL])}
    return out


def build(wheelfx_text: str, materials_text: str, decals_text: str, effect_names: set[str] | None = None) -> dict:
    tables = parse_wheelfx(wheelfx_text)
    ids = {d for t in tables.values() for r in t.values() for d in r["decal"] if d > 0}
    decals = parse_tyre_decals(decals_text, ids)
    missing_fx: set[str] = set()
    if effect_names is not None:
        for t in tables.values():
            for r in t.values():
                for k in ("fric_fx", "disp_fx", "burnout_fx"):
                    for n in r[k]:
                        if n and n not in effect_names:
                            missing_fx.add(n)
                if r["disp_fx_lod"] and r["disp_fx_lod"] not in effect_names:
                    missing_fx.add(r["disp_fx_lod"])
    return {
        "source": f"{WHEELFX[0]}: {WHEELFX[1]}, {MATERIALS[1]}, {DECALS[1]}, {FXDECAL[1]}",
        "tables": tables,
        "material_groups": parse_materials_fx(materials_text),
        "material_names": parse_materials_names(materials_text),
        "decals": {str(k): v for k, v in sorted(decals.items())},
        "missing_effects": sorted(missing_fx),
    }


def main(argv: list[str] | None = None) -> int:
    from .assets import ArchiveCache
    from .export import _png
    from .ptfx_export import out_root
    from .ytd import parse_ytd

    ap = argparse.ArgumentParser()
    ap.add_argument("--delta", default="", help="also write the files under this folder (a delta pack's source)")
    a = ap.parse_args(argv)
    ac = ArchiveCache()
    root = out_root()
    names: set[str] | None = None
    idx = root / "index.json"
    if idx.is_file():
        d = json.loads(idx.read_text())
        lists = d.get("lists", d.get("dictionaries", {}))
        names = set()
        if isinstance(lists, dict):
            for v in lists.values():
                eff = v.get("effects", v) if isinstance(v, dict) else v
                names.update(str(e).lower() for e in eff)
    doc = build(ac.read(WHEELFX).decode("utf-8", "replace"), ac.read(MATERIALS).decode("utf-8", "replace"),
                ac.read(DECALS).decode("utf-8", "replace"), names or None)
    want = {v["diffuse"] for v in doc["decals"].values()}
    td = parse_ytd(ac.read(FXDECAL))
    (root / "tex").mkdir(parents=True, exist_ok=True)
    tex: dict[str, str] = {}
    for t in td.textures:
        n = t.name.lower()
        if n in want:
            (root / "tex" / f"{n}.png").write_bytes(_png(t.decode(0)))
            tex[n] = f"tex/{n}.png"
    doc["textures"] = tex
    (root / "wheel_fx.json").write_text(json.dumps(doc, indent=1))
    print(f"wheel_fx: {', '.join(f'{k} {len(v)}' for k, v in doc['tables'].items())} groups, "
          f"{len(doc['material_groups'])} materials, {len(doc['decals'])} decals, textures {sorted(tex)}, "
          f"missing effects {doc['missing_effects']} -> {root / 'wheel_fx.json'}")
    if a.delta:
        dd = Path(a.delta)
        (dd / "tex").mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / "wheel_fx.json", dd / "wheel_fx.json")
        for rel in tex.values():
            shutil.copyfile(root / rel, dd / rel)
        print(f"delta: {1 + len(tex)} files -> {dd}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
