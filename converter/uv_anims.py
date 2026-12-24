"""The map's UV animations (headset round 11-02: the Del Perro ferris wheel's lights were dark at night), from the
player's install, for the headset pack:

    _tools\\py\\Scripts\\python.exe converter\\uv_anims.py [--names p_ferris_wheel_amo_p,...]

What the game has (CodeWalker's public renderer and the data): an archetype's CBaseArchetypeDef.clipDictionary names a
clip dictionary (.ycd, here in the same archive as the archetype's .ytyp); a clip named ``<archetype>_uv_<n>`` in it
animates shader ``n`` of the archetype's drawable (the glTF material index of our exports): tracks 17 / 18 are the
shader's globalAnimUV0 / globalAnimUV1 rows, so uv' = (UV0.xy . uv + UV0.z, UV1.xy . uv + UV1.z). The ferris wheel's
LED sheet (sm_22_dc_ferris_sheet_001, emissivestrong x12) is a 16 x 16 sheet of light patterns stepped through by
``p_ferris_wheel_amo_p_uv_2`` (and the LODs' ``_l_uv_2`` / ``_l2_uv_2``) over 47.4 s; at rest (UV identity) it shows
the sheet's unlit cell. The clips run on the game clock, looped (INFERRED: every instance in step).

Output (derived from the player's files, gitignored): ``gamedata/quest/uv_anims.json``:

    {"version": 1, "slots": [{"clip", "duration", "frames", "uv0": [a, b] (constant), "uv1": [c, d],
                              "u": [UV0.z per frame], "v": [UV1.z per frame]}],
     "surfaces": {"<archetype>": {"<material index>": slot}}}

build_quest_pack marks those surfaces' vertices (CUSTOM1.z = -(UVANIM_Z0 + slot)); the map shaders apply the slot's
offsets from the gta_uv_anim texture that scripts/world/quest_uv_anims.gd fills from this table each frame.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

REPO_ROOT = Path(__file__).resolve().parents[1]
OUT = REPO_ROOT / "gamedata" / "quest" / "uv_anims.json"
MODEL_DIR = REPO_ROOT / "gamedata" / "models" / "map"
UV0_TRACK = 17
UV1_TRACK = 18
MAX_SHADERS = 32       ## shader indices tried per archetype
MAX_SLOTS = 1900       ## build_quest_pack UVANIM_Z0 + slot stays exact in the halves (< 2048)


def uv_clip_name(archetype: str, shader_index: int) -> str:
    return f"{archetype.lower()}_uv_{shader_index}"


def clip_tracks(anim) -> dict | None:
    """A UV clip's animation -> {"frames", "uv0" (a, b), "uv1" (c, d), "u" [..], "v" [..]} or None without UV tracks.
    The rows' x / y (scale and shear) are taken from frame 0 (every UV clip checked keeps them constant)."""
    rows = {}
    for i, b in enumerate(anim.bone_ids):
        if b.track in (UV0_TRACK, UV1_TRACK):
            rows[b.track] = anim.evaluate(i, normalize=False)
    if not rows:
        return None
    n = max(len(r) for r in rows.values())
    r0 = rows.get(UV0_TRACK, np.tile([1.0, 0.0, 0.0], (n, 1)))
    r1 = rows.get(UV1_TRACK, np.tile([0.0, 1.0, 0.0], (n, 1)))
    return {"frames": int(n), "uv0": [round(float(r0[0][0]), 5), round(float(r0[0][1]), 5)],
            "uv1": [round(float(r1[0][0]), 5), round(float(r1[0][1]), 5)],
            "u": [round(float(x), 5) for x in r0[:, 2]], "v": [round(float(x), 5) for x in r1[:, 2]]}


def build_table(found: list[tuple[str, int, str, float, dict]]) -> dict:
    """[(archetype, shader index, clip name, duration, clip_tracks)] -> the uv_anims.json document (one slot per clip,
    shared by every archetype that names the same clip)."""
    slots: list[dict] = []
    by_clip: dict[str, int] = {}
    surfaces: dict[str, dict[str, int]] = defaultdict(dict)
    for arch, si, clip, dur, tr in sorted(found):
        if clip not in by_clip:
            if len(slots) >= MAX_SLOTS:
                continue
            by_clip[clip] = len(slots)
            slots.append({"clip": clip, "duration": round(float(dur), 4), **tr})
        surfaces[arch][str(si)] = by_clip[clip]
    return {"version": 1, "slots": slots, "surfaces": dict(surfaces)}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--names", default="", help="only these archetypes (comma separated)")
    ap.add_argument("--out", default=str(OUT))
    a = ap.parse_args()
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.hashes import joaat
    from gta5.ycd import parse_ycd
    from gta5.ytyp import parse_ytyp

    t0 = time.time()
    idx = AssetIndex.load_or_build()
    ac = ArchiveCache()
    names = [n.strip().lower() for n in a.names.split(",") if n.strip()] or sorted(p.stem.lower() for p in MODEL_DIR.glob("*.glb"))
    by_hash = {joaat(n): n for n in names}
    by_ytyp: dict[tuple, list[int]] = defaultdict(list)
    for h in by_hash:
        ar = idx.archetype(h)
        if ar and ar.get("ytyp"):
            by_ytyp[tuple(ar["ytyp"])].append(h)
    # the archetypes' clip dictionaries (from their YTYPs)
    want: dict[tuple[str, int], list[str]] = defaultdict(list)   # (archive, clip dict hash) -> archetypes
    for loc, hs in by_ytyp.items():
        try:
            y = parse_ytyp(ac.read(loc))
        except Exception:  # noqa: BLE001
            continue
        hs_set = set(hs)
        for ar in y.archetypes:
            if ar.name in hs_set and ar.clip_dictionary:
                want[(loc[0], ar.clip_dictionary)].append(by_hash[ar.name])
    found = []
    missing = 0
    for (archive, cdh), archs in sorted(want.items()):
        cd_name = idx.name(cdh).lower()
        try:
            arch = ac.get(archive)
            ent = next((e for e in arch.entries if e.name_lower == f"{cd_name}.ycd"), None)
            if ent is None:
                missing += 1
                continue
            cd = parse_ycd(ac.read((archive, ent.name)))
        except Exception:  # noqa: BLE001
            missing += 1
            continue
        by_short = {c.short_name: c for c in cd.clips.values()}   # (the dictionary keys hash the clip's path name)
        for an in archs:
            for si in range(MAX_SHADERS):
                c = by_short.get(uv_clip_name(an, si))
                if c is None or c.animation is None:
                    continue
                tr = clip_tracks(c.animation)
                if tr is not None:
                    found.append((an, si, c.short_name, c.duration, tr))
    doc = build_table(found)
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, separators=(",", ":")), encoding="utf-8")
    print(f"uv anims: {len(doc['slots'])} clips on {len(doc['surfaces'])} archetypes ({len(want)} clip dictionaries, "
          f"{missing} not found next to their ytyp) -> {out} in {time.time() - t0:.0f} s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
