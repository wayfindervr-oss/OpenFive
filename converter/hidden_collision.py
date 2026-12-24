"""Static collision of map data the story world does not draw (FORMATS.md "World physics", hidden collision).

A static map YBN (``<ymap>_<n>.ybn``, world space) belongs to the ymap of its name: ``cs3_07_mpgates_1.ybn`` is the
collision of ``cs3_07_mpgates.ymap``, the closed gates GTA Online puts at Fort Zancudo's Route 68 entrance. The game
streams a ymap's bounds with the ymap, so when the ymap is not loaded (a script IPL the story save has off, an MP-only
DLC map pack) its collision is not there either. The pack's collision stage used every static YBN, which left
invisible walls where the pack draws nothing: Zancudo's MP gates, the MP yachts (apa_yacht_grp*, h4_islandx_yacht_*),
the aircraft carrier (m24_1_carrier), xm3_train_crash, the heists' mansion states, the port's race ramps
(po1_01_race), the sunk cargo ship, the crashed cargo plane.

The rule (``hidden_ybns``): a YBN whose name less its ``_<n>`` suffix is a ymap name, and no copy of that ymap is one
the pack draws (``build_quest_pack.gather``'s own selection: active map data, script IPLs only when the save's IPL
profile has them on, the prologue for North Yankton only), is left out. INFERRED: the name link (CodeWalker's and the
game's static bounds carry no ymap reference; the names match on every case checked). ``duplicate`` marks a hidden
DLC copy of a drawn ymap's bounds (``hei_cs3_07_0`` beside ``cs3_07_0``: the same faces, plus the DLC's edits).

CLI (the current pack, without a world-pack rebuild): re-runs the collision of only the HD sub-chunks that held such a
YBN (not the duplicates, see ``--duplicates``) into the converter cache, then ``converter/godot/col_delta.gd`` bakes
them as the pack does and writes ``build/questcity_collision.pck`` (mounted by quest_world over the world pack and its
deltas)::

    _tools\\py\\Scripts\\python.exe converter\\hidden_collision.py --region island
    _tools\\godot\\Godot_v4.7.2-stable_win64_console.exe --headless --path . --script res://converter/godot/col_delta.gd -- --subs=build/collision_delta_subs.txt --pack=build/questcity_collision.pck
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

_SUFFIX = re.compile(r"_\d+$")
_DLC_PREFIX = re.compile(r"^[a-z0-9]+?_")


def ybn_ymap(name: str) -> str:
    """The ymap a static YBN belongs to by its name: ``cs3_07_mpgates_1.ybn`` -> ``cs3_07_mpgates``."""
    n = name.lower()
    if n.endswith(".ybn"):
        n = n[:-4]
    return _SUFFIX.sub("", n)


def ymap_drawn(name: str, flags: int, story_ipls: set[str], yankton: bool, yankton_ymap, yankton_prefixes: tuple,
               story_layers: set[str] = frozenset()) -> bool:
    """build_quest_pack.gather's selection of an active ymap. ``story_layers``: the story-state layers' member ymaps
    (story_layers.layer_members): the island draws none of them (the story pack does, with their own collision)."""
    if yankton:
        return bool(yankton_ymap(name))
    if name.lower() in story_layers:
        return False
    return not ((flags & 1) and name not in story_ipls) and not name.startswith(yankton_prefixes)


def hidden_ybns(ybn_names: list[str], ymaps: list[dict], active: list[int], story_ipls: set[str], yankton: bool = False,
                yankton_ymap=lambda n: n.startswith("prologue"), yankton_prefixes: tuple = ("prologue",),
                story_layers: set[str] = frozenset()) -> dict[str, dict]:
    """YBN name (lower case, no extension) -> {"ymap", "duplicate"} for the static YBNs whose ymap the pack does not
    draw. ``ymaps``: the map index's rows (name, flags); ``active``: the indices of the active copies (MapState.active);
    ``story_layers``: the story-state layers' members (never drawn by the island)."""
    known = {str(y["name"]).lower() for y in ymaps}
    drawn = {str(ymaps[i]["name"]).lower() for i in active
             if ymap_drawn(str(ymaps[i]["name"]), int(ymaps[i]["flags"]), story_ipls, yankton, yankton_ymap, yankton_prefixes,
                           story_layers)}
    out: dict[str, dict] = {}
    for nm in ybn_names:
        n = nm.lower().removesuffix(".ybn")
        base = ybn_ymap(n)
        if base in known and base not in drawn:
            out[n] = {"ymap": base, "duplicate": _DLC_PREFIX.sub("", base, count=1) in drawn}
    return out


def filter_boxes(boxes: list, hidden: dict[str, dict], duplicates: bool = True) -> list:
    """ybn_boxes rows ([loc, min, max]) less the hidden YBNs (``duplicates`` False: their DLC copies stay)."""
    def keep(b) -> bool:
        h = hidden.get(str(b[0][1]).lower().removesuffix(".ybn"))
        return h is None or (h["duplicate"] and not duplicates)
    return [b for b in boxes if keep(b)]


def hidden_for_pack(boxes: list, region: str = "island") -> dict[str, dict]:
    """hidden_ybns for the map state the pack is built from (the map index, MapState.active, the save's IPL profile)."""
    import build_quest_pack as bqp
    import build_scene as bs
    import story_layers as sl
    ms = bs.MapState()
    return hidden_ybns([b[0][1] for b in boxes], ms.ymaps, ms.active, bs.STORY_IPLS, region == "yankton",
                       bqp.yankton_ymap, bqp.YANKTON_PREFIXES, sl.layer_members() if region == "island" else frozenset())


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="island")
    ap.add_argument("--duplicates", action="store_true",
                    help="also the hidden DLC copies of drawn bounds (most sub-chunks: a world-pack sized delta)")
    ap.add_argument("--dry-run", action="store_true", help="report the hidden YBNs and the sub-chunks, write nothing")
    ap.add_argument("--subs-out", default="build/collision_delta_subs.txt")
    ap.add_argument("--jobs", type=int, default=8)
    a = ap.parse_args(argv)
    import build_quest_pack as bqp
    bqp.set_pack(a.region)
    t0 = time.time()
    boxes = bqp.ybn_boxes(a.jobs)
    hidden = hidden_for_pack(boxes, a.region)
    n_dup = sum(1 for h in hidden.values() if h["duplicate"])
    print(f"hidden collision: {len(hidden)} of {len(boxes)} static YBNs ({n_dup} DLC copies of drawn bounds)")
    for n, h in sorted(hidden.items()):
        if not h["duplicate"]:
            print(f"  {n}  ({h['ymap']})")
    man = json.loads((bqp.QUEST_DIR / "manifest.json").read_text())
    cfg = bqp.Config(rect=bqp.REGIONS[a.region])
    if a.region == "yankton":
        cfg.yankton = True
        cfg.interiors = ("v_cashdepot",)
    else:
        cfg.interiors = bqp.ISLAND_INTERIORS
    interior_boxes = bqp.interior_ybns(cfg, lambda *x, **k: None)
    fills = bqp.interior_floor_fill(cfg, lambda *x, **k: None)
    before = {j[0]: j for j in bqp.collision_jobs(man, boxes, interior_boxes, fills)}
    after = bqp.collision_jobs(man, filter_boxes(boxes, hidden, a.duplicates), interior_boxes, fills)
    changed = [j for j in after if j[4] != before[j[0]][4]]
    import os
    ids = {f"s{j[0]}" for j in changed}
    mb = 0.0
    if (bqp.QUEST_DIR / "m").is_dir():
        with os.scandir(bqp.QUEST_DIR / "m") as it:
            mb = sum(e.stat().st_size for e in it if "_col" in e.name and e.name.split("_col")[0] in ids) / 1e6
    print(f"sub-chunks whose collision changes: {len(changed)} of {len(after)} (their collision now {mb:.0f} MB)")
    if a.dry_run:
        return 0
    out = []
    with ProcessPoolExecutor(max_workers=a.jobs) as ex:
        for sid, n in ex.map(bqp._sub_collision, changed, chunksize=2):
            if n == 0:
                # (nothing left: the cached .col of the old list goes; col_delta.gd writes empty parts over the pack's)
                for suf in (".col", ".colkey"):
                    p = bqp.SRC_MESH / f"s{sid}{suf}"
                    if p.is_file():
                        p.unlink()
            out.append(f"{sid} {n}")
    p = bqp.REPO_ROOT / a.subs_out
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text("\n".join(out) + "\n")
    print(f"wrote {p} ({len(out)} sub-chunks, {sum(int(s.split()[1]) for s in out)} triangles; {time.time() - t0:.0f} s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
