"""The weapons' spent cases (combat round 2): the casing models of the shell ejection effects.

weapons.meta gives each weapon its ShellFx / ShellFxFP (``eject_auto``, ``eject_pistol_fp`` ...), effects of the
``core`` particle list (core.ypt). Their case emitters draw a model (the particle rule's drawables:
``ptfx_model_rifle_casing_hi`` ...) from core.ypt's drawable dictionary, which the particle export leaves out (the
runtime draws sprites only). This writes those drawables as glTF under gamedata/weapons/models/ and a table
gamedata/weapons/shells.json: drawable name -> {"glb", "hash", "bound" (the particle rule's drawable bound: its
longest side is the length the Size behaviour's width scales to)}; the casing shader's specular rides on the
materials (casing_extras); the effect's motion (domains, life, speed,
acceleration, spin) is read at run time from the exported effect (gamedata/ptfx/core/<effect>.json) by
scripts/combat/shell_eject.gd.

Run: _tools/py/Scripts/python.exe converter/weapon_shells.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
PTFX = REPO_ROOT / "gamedata" / "ptfx"   # the particle export (gta5/ptfx_export.py)


def shell_effects(weapons: dict) -> list[str]:
    out: list[str] = []
    for w in weapons.values():
        for k in ("ShellFx", "ShellFxFP"):
            e = str((w.get("fx") or {}).get(k, "")).lower()
            if e and e not in out:
                out.append(e)
    return out


def drawable_names(effects: list[str], bounds: dict[str, list[float]] | None = None) -> dict[str, int]:
    """name -> hash of the drawables the effects' particle rules draw (from the exported effect bundles); `bounds`
    (when given) collects each one's bound (the particle rule's drawable entry: w, h, d)."""
    out: dict[str, int] = {}
    for e in effects:
        p = PTFX / "core" / f"{e}.json"
        if not p.is_file():
            print("no exported effect", e)
            continue
        b = json.loads(p.read_text())
        for pr in b.get("particles", {}).values():
            for d in pr.get("drawables", []):
                n = str(d["name"]).split("/")[0].lower()
                out[n] = int(str(d["hash"]), 16)
                if bounds is not None and d.get("bound"):
                    bounds[n] = [float(x) for x in d["bound"]]
    return out


def casing_extras(g, sh, lookup) -> dict:
    """The casing shader's own specular (combat round 4): specularIntensityMult / specularFalloffMult /
    specularFresnel as the material's glTF extras "qc_spec" without a spec map (scripts/combat/weapon_materials.gd
    reads a missing map as white). The brass cases carry 1.0 / 200 / 0.25 (a tight highlight), the shotgun shells'
    plastic 0.2 / 20 / 0.75; without them the exporter's flat roughness 0.75 drew the brass as a dull yellow."""
    p = {q.name: (q.values[0].tolist() if q.values is not None else None) for q in sh.params if q.type}

    def f(name: str, default: float) -> float:
        v = p.get(name)
        return float(v[0]) if v else default

    return {"qc_spec": {"texture": -1, "intensity": f("specularIntensityMult", 1.0),
                        "falloff": f("specularFalloffMult", 40.0), "fresnel": f("specularFresnel", 0.75),
                        "bumpiness": 1.0, "mask": [1.0, 0.0, 0.0]}}


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.export import drawable_to_gltf
    from gta5.ptfx import parse_ypt
    from gta5.ptfx_survey import load_listing, winners

    doc = json.loads((OUT / "weapons.json").read_text())
    effects = shell_effects(doc["weapons"])
    bounds: dict[str, list[float]] = {}
    want = drawable_names(effects, bounds)
    print(f"{len(effects)} shell effects, drawables: {sorted(want)}")
    win = winners(load_listing(4))
    loc = win["core"]
    ac = ArchiveCache()
    fx = parse_ypt(ac.read((loc[0], loc[1])), with_textures=True, with_drawables=True)

    def lookup(tex: str):
        for d in fx.drawables.values():
            if d is not None and d.embedded_textures is not None and d.embedded_textures.get(tex) is not None:
                return d.embedded_textures.get(tex)
        return fx.textures.get(tex) if fx.textures is not None else None

    table: dict[str, dict] = {}
    (OUT / "models").mkdir(parents=True, exist_ok=True)
    for name, h in sorted(want.items()):
        d = fx.drawables.get(h)
        if d is None:
            print("missing drawable", name, f"{h:08x}")
            continue
        g, rep = drawable_to_gltf(d, lookup, lod="high", name=name, material_extras=casing_extras)
        fn = f"models/{name}.glb"
        (OUT / fn).write_bytes(g.to_glb())
        table[name] = {"glb": fn, "hash": f"{h:08x}", "bb": [list(map(float, d.bb_min)), list(map(float, d.bb_max))],
                       "bound": bounds.get(name, []),
                       "missing_textures": sorted(set(rep.textures_missing))}
        print(name, fn, "textures missing:", table[name]["missing_textures"])
    (OUT / "shells.json").write_text(json.dumps({"source": f"{loc[0]}/{loc[1]} drawables", "effects": effects,
                                                 "drawables": table}, indent=1))
    print(f"{len(table)} casing models -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
