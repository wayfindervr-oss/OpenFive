"""Exports the protagonists and their on-foot clips for Godot (roadmap step 3).

    _tools\\py\\Scripts\\python.exe converter\\export_chars.py [--peds player_zero,...] [--no-clips]

Output (derived from the player's files, gitignored): ``gamedata/chars/``

* ``<ped>/<ped>.glb``: skeleton (glTF skin) + default-outfit component meshes
* ``<ped>/ped.json``: components, materials (ped shader parameters, texture
  files), bones (name, tag, parent), root height
* ``<ped>/tex/*.png``: diffuse (variation YTD), normal (Z rebuilt), spec maps
* ``anims/<dictionary>/<clip>.tres``: Godot Animation resources (bone tracks
  ``Skeleton3D:<bone>``), metadata ``mover_speed`` (m/s from root motion)
* ``anims/index.json``: per ped the locomotion set (idle / walk / run /
  sprint) with clip lengths and mover speeds

Clips: each protagonist's own movement dictionary (``move_p_m_zero`` /
``move_p_m_one`` / ``move_p_m_two``: the ``MovementClipSet`` the ped
metadata gives them) and ``move_m@generic`` (the generic male set).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from chars_listing import load_listing  # noqa: E402
from gta5.assets import ArchiveCache  # noqa: E402
from gta5.charexport import clip_to_tres, ped_to_gltf, unique_bone_names, write_json, write_png, write_texture_import  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402
from gta5.peds import PROTAGONISTS, dlc_rank, load_ped, ped_files  # noqa: E402
from gta5.ycd import parse_ycd  # noqa: E402
from gta5.yed import parse_yed  # noqa: E402
from gta5.facial import bake_facial  # noqa: E402
from gta5.charexport import facial_to_tres  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "chars"
MOVE_SETS = {"player_zero": "move_p_m_zero", "player_one": "move_p_m_one", "player_two": "move_p_m_two"}
GENERIC = "move_m@generic"
EXPR_DICTS = {"player_zero": "p_m_zero", "player_one": "p_m_one", "player_two": "p_m_two"}
FACIAL_CLIP = "mood_normal_1"  # the facial idle (facials@<expr dict>@base)


def ik_limits(ac: ArchiveCache) -> dict:
    """pediksettings.meta STANDARD_PED_IK: head / neck / torso delta limits
    (degrees, min and max per axis, 5 levels; the last is the widest)."""
    t = ac.read(("common.rpf", "data/pediksettings.meta")).decode("utf-8", "replace")
    item = t.split("<Name>STANDARD_PED_IK</Name>", 1)[1].split("</Item>\n\n", 1)[0]
    out = {}
    for part in ("Torso", "Head", "Neck"):
        blk = item.split(f"<{part}DeltaLimits>", 1)[1].split(f"</{part}DeltaLimits>", 1)[0]
        levels = []
        for v in re.findall(r'content="vector3_array">([^<]+)<', blk):
            n = [float(x) for x in v.split()]
            levels.append({"min": n[:3], "max": n[3:6]})
        out[part.lower()] = levels
    return out


def find_yed(name: str, dl: list[str]) -> tuple[str, str] | None:
    import json
    from gta5.paths import cache_dir
    p = cache_dir() / "chars" / "yed_listing.json"
    if not p.is_file():
        return None
    best = None
    for a, e, _v in json.loads(p.read_text()):
        if e.lower().rsplit("/", 1)[-1] == name + ".yed":
            r = dlc_rank(a, dl) + (500000 if "/patch/" in a.lower() else 0)
            if best is None or r > best[0]:
                best = (r, (a, e))
    return best[1] if best else None
LOCO = ("idle", "walk", "run", "sprint")


def dlclist(ac: ArchiveCache) -> list[str]:
    t = ac.read(("update/update.rpf", "common/data/dlclist.xml")).decode("utf-8", "replace")
    return [x.lower() for x in re.findall(r"dlcpacks:/([^/<]+)/", t, re.I)]


def find_ycd(listing: dict, name: str, dl: list[str]) -> tuple[str, str] | None:
    best = None
    for a, e, _v, _s in listing["ycd"]:
        if e.lower().rsplit("/", 1)[-1] == name + ".ycd":
            r = dlc_rank(a, dl)
            if best is None or r > best[0]:
                best = (r, (a, e))
    return best[1] if best else None


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--peds", default=",".join(PROTAGONISTS))
    ap.add_argument("--no-clips", action="store_true")
    args = ap.parse_args()
    t0 = time.time()
    ac = ArchiveCache()
    listing = load_listing()
    dl = dlclist(ac)
    tag_to_name: dict[int, str] = {}
    index: dict = {"peds": {}, "dictionaries": {}}
    for ped in args.peds.split(","):
        pf = ped_files(listing["player"], ped, dl)
        p = load_ped(ac.read, pf)
        ex = ped_to_gltf(p)
        d = OUT / ped
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{ped}.glb").write_bytes(ex.glb)
        for fn, img in ex.textures.items():
            write_png(d / "tex" / fn, img)
            write_texture_import(d / "tex" / fn)
        ex.manifest["character"] = PROTAGONISTS.get(ped, ped)
        ex.manifest["ymt"] = list(pf.get(f"{ped}.ymt"))
        write_json(d / "ped.json", ex.manifest)
        for b, n in zip(p.skeleton.bones, unique_bone_names(p.skeleton)):
            tag_to_name.setdefault(b.tag, n)
        print(f"{ped}: {len(ex.manifest['components'])} components, {ex.manifest['stats']}, "
              f"{len(ex.textures)} textures, glb {len(ex.glb) / 1e6:.1f} MB, skipped {p.skipped}")
    # facial idles: the ped's component expressions driven by its facial clip
    for ped in args.peds.split(","):
        ed = EXPR_DICTS.get(ped)
        yloc = find_yed(ed, dl) if ed else None
        floc = find_ycd(listing, f"facials@{ed}@base", dl) if ed else None
        if not yloc or not floc:
            print(f"{ped}: no expression dictionary / facial clips")
            continue
        pf = ped_files(listing["player"], ped, dl)
        p = load_ped(ac.read, pf)
        exprs = parse_yed(ac.read(yloc))
        mine = [e for e in exprs.values()
                if e.name.rsplit("/", 1)[-1].split(".")[0] in {c.name for c in p.components}]
        clip = parse_ycd(ac.read(floc)).clip(FACIAL_CLIP)
        bake = bake_facial(p.skeleton, mine, clip)
        text, nt = facial_to_tres(bake, "facial_idle")
        fn = OUT / "anims" / "facial" / f"{ped}.tres"
        fn.parent.mkdir(parents=True, exist_ok=True)
        fn.write_text(text)
        from gta5.facial import gaze_rig
        from gta5.charexport import gaze_rig_to_y_up
        rig = gaze_rig_to_y_up(gaze_rig(p.skeleton, mine))
        import json as _json
        mp = OUT / ped / "ped.json"
        man = _json.loads(mp.read_text())
        man["gaze"] = rig
        man["ik_limits"] = ik_limits(ac)
        mp.write_text(_json.dumps(man, indent=1))
        print(f"{ped}: gaze rig {len(rig['bones'])} bones, eye deg/unit {rig.get('deg_per_unit')}")
        index.setdefault("facial", {})[ped] = {"file": str(fn.relative_to(OUT)).replace("\\", "/"),
                                                "expressions": [e.name for e in mine], "inputs": bake.inputs,
                                                "bones": len(bake.bones), "tracks": nt, "clip": FACIAL_CLIP,
                                                "source": list(floc), "yed": list(yloc), "stacks_ok": bake.depths_ok}
        print(f"{ped}: facial idle from {yloc[1]} {[e.name for e in mine]}: {bake.inputs} inputs -> "
              f"{len(bake.bones)} bones, {nt} tracks, {len(bake.times)} frames, stacks ok {bake.depths_ok}")
    if not args.no_clips:
        for ped in args.peds.split(","):
            index["peds"][ped] = {"own": MOVE_SETS.get(ped), "generic": GENERIC}
        for dname in sorted({*MOVE_SETS.values(), GENERIC}):
            loc = find_ycd(listing, dname, dl)
            if loc is None:
                print("missing", dname)
                continue
            cd = parse_ycd(ac.read(loc))
            info = {"source": list(loc), "clips": {}}
            for cn in LOCO:
                c = cd.clip(cn)
                if c is None:
                    continue
                ce = clip_to_tres(c, tag_to_name, loop=True)
                fn = OUT / "anims" / dname.replace("@", "_") / f"{cn}.tres"
                fn.parent.mkdir(parents=True, exist_ok=True)
                fn.write_text(ce.text)
                info["clips"][cn] = {"file": str(fn.relative_to(OUT)).replace("\\", "/"), "length": ce.length,
                                     "tracks": ce.tracks, "mover_speed": ce.mover_speed}
                print(f"  {dname}/{cn}: {ce.tracks} tracks, {ce.length:.2f} s, mover {ce.mover_speed:.2f} m/s")
            index["dictionaries"][dname] = info
        write_json(OUT / "anims" / "index.json", index)
    print(f"done in {time.time() - t0:.0f} s -> {OUT}")


if __name__ == "__main__":
    main()
