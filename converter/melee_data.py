"""Melee (roadmap step 6, combat f) and the officers' gun clips, from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\melee_data.py
        -> gamedata/weapons/melee.json, gamedata/weapons/anims/<dict>/<clip>.tres

* ``common/data/action/results.meta`` (update.rpf; CActionResult): per result its ClipSet, Anim, DamageAndReaction,
  Sound, ResultAttrs, AnimBlendIn/OutRate -- the strikes (AR_forward_short_knife: melee@knife@streamed_core
  knife_short_range_0, DAR_knife, MELEE_COMBAT_KNIFE) and the hit reactions (AR_hitby_*: hit_heavy_punch_a ...).
* ``common/data/action/damages.meta`` (CDamageAndReaction): OnHitDamageAmountMin / Max, DamageReactionAttrs.
* ``weaponanimations.meta`` (the Default set): each weapon's MeleeClipSetHash (unarmed -> melee@unarmed@streamed_core,
  knife -> melee@knife@streamed_core, bat / golf club -> large_wpn, nightstick / hammer / crowbar -> small_wpn).
* Clips exported (popexport's writer, a story ped's skeleton): the hit-reaction clips of those clip sets' results,
  and the officers' pistol clips (weapons@pistol@ aim_med_loop, fire_med, idle).

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
MELEE_WEAPONS = ["WEAPON_UNARMED", "WEAPON_KNIFE", "WEAPON_NIGHTSTICK", "WEAPON_HAMMER", "WEAPON_BAT", "WEAPON_CROWBAR",
                 "WEAPON_GOLFCLUB"]
GUN_CLIPS = {"weapons@pistol@": ["aim_med_loop", "fire_med", "idle"]}


def _fields(it: ET.Element) -> dict:
    d = {}
    for k in it:
        d[k.tag] = k.get("value") if "value" in k.attrib else (k.text or "").strip()
    return d


def parse_results(xml: bytes | str) -> dict[str, dict]:
    out = {}
    for it in ET.fromstring(xml).iter("Item"):
        if it.get("type") == "CActionResult":
            d = _fields(it)
            out[d.get("Name", "")] = {k: d.get(k, "") for k in ("ClipSet", "Anim", "DamageAndReaction", "Sound", "ResultAttrs",
                                                                "AnimBlendInRate", "AnimBlendOutRate", "Priority")}
    return out


def parse_damages(xml: bytes | str) -> dict[str, dict]:
    out = {}
    for it in ET.fromstring(xml).iter("Item"):
        if it.get("type") == "CDamageAndReaction":
            d = _fields(it)
            out[d.get("Name", "")] = {"min": float(d.get("OnHitDamageAmountMin", 0)), "max": float(d.get("OnHitDamageAmountMax", 0)),
                                      "attrs": str(d.get("DamageReactionAttrs", "")).split()}
    return out


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.popexport import PopData
    from ped_reactions import export_clip_dicts
    from pop_listing import load_listing  # type: ignore
    from weapons import ReloadClips

    ac = ArchiveCache()
    results = parse_results(ac.read(("update/update.rpf", "common/data/action/results.meta")))
    damages = parse_damages(ac.read(("update/update.rpf", "common/data/action/damages.meta")))
    rc = ReloadClips(ac)
    wsets = {w: rc.sets["Default"][1].get(w, {}).get("MeleeClipSetHash", "") for w in MELEE_WEAPONS}
    sets = sorted({s for s in wsets.values() if s})
    keep = {n: r for n, r in results.items() if r["ClipSet"] in sets}
    # the hit reactions' clips (what a struck ped plays); the strikes' own clips are the attacker's (NPC melee: later)
    wanted: dict[str, list[str]] = {}
    for n, r in keep.items():
        if "RA_IS_HIT_REACTION" in r["ResultAttrs"] and r["Anim"]:
            wanted.setdefault(r["ClipSet"], [])
            if r["Anim"] not in wanted[r["ClipSet"]]:
                wanted[r["ClipSet"]].append(r["Anim"])
    for d, cs in GUN_CLIPS.items():
        wanted[d] = list(cs)
    pd = PopData(ac, load_listing())
    loop = {f"weapons@pistol@/{c}": c.endswith("_loop") or c == "idle" for c in GUN_CLIPS["weapons@pistol@"]}
    clips = export_clip_dicts(pd, wanted, loop, OUT)
    doc = {"weapon_clip_sets": wsets, "results": keep, "damages": damages, "clips": clips,
           "source": "update.rpf common/data/action/results.meta, damages.meta; weaponanimations.meta"}
    (OUT / "melee.json").write_text(json.dumps(doc, indent=1))
    print(f"melee: {len(keep)} results in {sets}, {len(damages)} damages, {sum(len(v) for v in clips.values())} clips -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
