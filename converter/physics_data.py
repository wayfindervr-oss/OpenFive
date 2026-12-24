"""World physics data (run-overs, ragdolls, breakable props), from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\physics_data.py [--ragdolls] [--clips] [--props] [--region <name>]
        -> gamedata/physics/ragdoll_fred.json, ragdoll_wilma.json (x64a.rpf models/z_z_fred.yft, z_z_wilma.yft +
           common.rpf data/naturalmotion/fred.xml, wilma.xml),
           gamedata/weapons/physics.json + gamedata/weapons/anims/<dict>/<clip>.tres (the car-avoidance dives,
           the get-ups, the balance recoveries),
           gamedata/physics/props.json + gamedata/physics/props/<archetype>/<group>.glb (breakable / movable
           fragment props of the map: groups, children, bounds; one mesh per break group)
    With no flag: everything. Formats: gta5/fragphys.py, FORMATS.md "World physics".

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "physics"
WEAPONS = REPO_ROOT / "gamedata" / "weapons"
RAGDOLLS = {"fred": ("x64a.rpf", "models/z_z_fred.yft", "data/naturalmotion/fred.xml"),
            "wilma": ("x64a.rpf", "models/z_z_wilma.yft", "data/naturalmotion/wilma.xml")}
## the clip dictionaries of the run-overs and the ragdolls (all of their clips): CTaskComplexEvasiveStep's
## dives (move_avoidance@generic_m), the get-ups from lying on the back / front (get_up@standard), the
## balance recoveries (nm: balance_recover_*; nm@recover@normal@), the fall from a height (dead@fall)
CLIP_DICTS = ["move_avoidance@generic_m", "get_up@standard", "nm@recover@normal@", "dead@fall"]
CLIP_SUBSETS = {"nm": ["balance_recover_narrow_centre", "balance_recover_narrow_left", "balance_recover_narrow_right",
                       "balance_recover_wide_centre", "balance_recover_wide_left", "balance_recover_wide_right"]}


def export_ragdolls(ac) -> list[str]:
    from gta5.charexport import unique_bone_names
    from gta5.drawable import parse_yft
    from gta5.fragphys import parse_nm_character, ragdoll_doc, read_frag_physics
    from gta5.rsc7 import ResourceReader
    OUT.mkdir(parents=True, exist_ok=True)
    done = []
    for name, (arc, yft, xml) in RAGDOLLS.items():
        res = ac.read((arc, yft))
        fp = read_frag_physics(ResourceReader.of(res))
        frag = parse_yft(res)
        if fp is None or frag.drawable is None or frag.drawable.skeleton is None:
            print("ragdoll: no physics in", yft)
            continue
        nm = parse_nm_character(bytes(ac.read(("common.rpf", xml))))
        sk = frag.drawable.skeleton
        doc = ragdoll_doc(fp, sk, unique_bone_names(sk), nm, f"{arc}/{yft}; common.rpf {xml}")
        (OUT / f"ragdoll_{name}.json").write_text(json.dumps(doc, indent=1))
        done.append(name)
        print(f"ragdoll {name}: {len(doc['bodies'])} bodies, {len(doc['joints'])} joints, {doc['mass']} kg")
    return done


def export_clips(ac) -> int:
    from gta5.popexport import PopData
    from ped_reactions import clip_names, export_clip_dicts
    from pop_listing import load_listing  # type: ignore
    pd = PopData(ac, load_listing())
    wanted: dict[str, list[str]] = {d: [] for d in CLIP_DICTS}
    wanted.update(CLIP_SUBSETS)
    loop: dict[str, bool] = {}
    for d, cs in wanted.items():
        for c in (cs or clip_names(pd, d)):
            loop[f"{d}/{c}"] = False
    clips = export_clip_dicts(pd, wanted, loop, WEAPONS)
    WEAPONS.mkdir(parents=True, exist_ok=True)
    (WEAPONS / "physics.json").write_text(json.dumps({"clips": clips, "source": "the install's clip dictionaries"}, indent=1))
    n = sum(len(v) for v in clips.values())
    print(f"physics clips: {n} clips in {len(clips)} dictionaries -> {WEAPONS}")
    return n


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ragdolls", action="store_true")
    ap.add_argument("--clips", action="store_true")
    ap.add_argument("--props", action="store_true")
    ap.add_argument("--region", default="island")
    a = ap.parse_args(argv)
    every = not (a.ragdolls or a.clips or a.props)
    from gta5.assets import ArchiveCache
    ac = ArchiveCache()
    if every or a.ragdolls:
        export_ragdolls(ac)
    if every or a.clips:
        export_clips(ac)
    if every or a.props:
        import prop_physics
        prop_physics.export_props(ac, a.region)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
