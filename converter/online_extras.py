"""Online map extras: an OPTIONAL MODE layer (not 1:1; user-approved 2026-10-25, FORMATS.md "Optional modes (not 1:1)").

GTA Online's map files are in the player's install but the story save never streams them: the MP yachts, the
aircraft carriers, the port's race ramps, the Drug Wars train crash. This module picks those ymaps (and the story
building states the save has off: the sunk cargo ship, the crashed cargo plane) and builds them, with their
interiors and their own static collision, into a pack of their own with the island's pipeline
(``build_quest_pack.py --region extras`` -> ``gamedata/quest_extras`` -> ``build/questcity_online_extras.pck``).
The runtime (``scripts/world/online_extras.gd``) streams it beside the island only while the mode is on (pause
menu, Display page: "Online map extras", ``--online-extras``), per group; a story script's REQUEST_IPL / REMOVE_IPL
of a group's ymap wins over the mode both ways, and a story-controlled group (``story``) is drawn only when a story
script asks for it (the mode never shows it by itself).

Groups (one per site: what the runtime switches): the key ymap plus every ymap named ``<key>_...`` (``_lod``,
``_slod``, ``_int``, the heist yachts' rooms, the carrier's ``_int1..6`` / ``_ladders``) and the fix-up ymaps a later
DLC added for that site (EXTRA_MEMBERS). Of several copies of a ymap name (``crashed_cargoplane`` is in three
packs) the active one is used, else the highest-priority archive.

    _tools\\py\\Scripts\\python.exe converter\\online_extras.py            # list the groups (names, positions, entities)
    _tools\\py\\Scripts\\python.exe converter\\online_extras.py --plan     # + gather / cells / archetypes (no export)
    _tools\\py\\Scripts\\python.exe converter\\build_quest_pack.py --region extras --bake-jobs 4

Nothing here writes game data to the repository: ymap names and positions only (``extras.json`` goes into the
gitignored gamedata/quest_extras with the pack).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

## Online-only sites (GTA Online DLC map data; no story script names them: the mission scripts' string tables,
## _tools/cache/ysc assets_*.json, have none of these). A group key is the exact ymap name of the site.
ONLINE_KEYS = (
    re.compile(r"^apa_yacht_grp\d\d_\d$"),     # Executives and Other Criminals: the 36 player-yacht spots (12 x 3)
    re.compile(r"^hei_yacht_heist$"),           # Heists: the yacht off Pacific Bluffs (5 rooms)
    re.compile(r"^gr_heist_yacht2$"),           # Gunrunning: the yacht off Paleto (5 rooms)
    re.compile(r"^sf_yacht_0\d$"),              # The Contract
    re.compile(r"^h4_islandx_yacht_0\d$"),      # The Cayo Perico Heist
    re.compile(r"^sum_lost_yacht$"),            # Summer Special
    re.compile(r"^m24_1_carrier$"),             # Bottom Dollar Bounties: the carrier off Fort Zancudo
    re.compile(r"^hei_carrier$"),               # Heists: the older carrier set, east of the port (over North Yankton's site)
    re.compile(r"^po1_01_race$"),               # the port's stunt-race ramps
    re.compile(r"^xm3_train_crash$"),           # Los Santos Drug Wars: the derailed train
)
## Story building states the save has off: the mission scripts' building table (the shared include every mission
## carries: "cargoship" / "sunkcargoship", "crashed_cargoplane") switches them through REQUEST_IPL / REMOVE_IPL.
## Drawn only when a story script requests them; the mode never does.
STORY_KEYS = (
    re.compile(r"^sunkcargoship$"),
    re.compile(r"^crashed_cargoplane$"),
)
## Fix-up ymaps a later DLC placed on a site (same position), by group key.
EXTRA_MEMBERS = {
    "hei_yacht_heist": ("m23_2_hei_yacht_collision_fixes",),
    "h4_islandx_yacht_03": ("m26_1_mp2026_01_additions_yachtfix",),
    "sunkcargoship": ("sunk_ship_fire",),
}
## (left out on purpose: m23_2_cargoship / m24_2_cargoship_overlay, the Chop Shop's freighter at sea, not asked
## for; h4_yacht*, the Music Locker's stream ymaps at the casino, not a yacht)
PAD_M = 40.0   # group box margin (m): LOD meshes and merged cell bounds reach a little past the entities


@dataclass
class Group:
    name: str
    story: bool
    members: list[str] = field(default_factory=list)   # ymap names (the key first)
    yis: list[int] = field(default_factory=list)       # chosen copies (map index rows)
    entities: int = 0
    gta_min: list[float] = field(default_factory=lambda: [1e9, 1e9, 1e9])
    gta_max: list[float] = field(default_factory=lambda: [-1e9, -1e9, -1e9])
    archives: list[str] = field(default_factory=list)
    script_ipls: list[str] = field(default_factory=list)   # members flagged as script IPLs (IS_IPL_ACTIVE names)


def key_kind(name: str) -> str | None:
    """"online" / "story" when the ymap name is a group key, else None."""
    n = name.lower()
    if any(p.match(n) for p in STORY_KEYS):
        return "story"
    if any(p.match(n) for p in ONLINE_KEYS):
        return "online"
    return None


def group_names(names) -> dict[str, tuple[str, list[str]]]:
    """Group key -> (kind, member ymap names) over the install's ymap names (any order, duplicates allowed).
    A name joins the longest key it extends (``<key>_...``), never another key (``sf_yacht_01`` is its own)."""
    uniq = sorted({str(n).lower() for n in names})
    keys = {n: key_kind(n) for n in uniq if key_kind(n)}
    out: dict[str, tuple[str, list[str]]] = {k: (v, [k]) for k, v in keys.items()}
    by_len = sorted(keys, key=len, reverse=True)
    extra = {m: k for k, ms in EXTRA_MEMBERS.items() for m in ms}
    for n in uniq:
        if n in keys:
            continue
        k = extra.get(n)
        if k is None:
            k = next((k for k in by_len if n.startswith(k + "_")), None)
        if k is not None and k in out:
            out[k][1].append(n)
    return out


def godot_box(mn, mx, pad: float = PAD_M) -> list[float]:
    """GTA min / max -> the Godot AABB [x0, y0, z0, x1, y1, z1] (Godot x = GTA x, y = GTA z, z = -GTA y)."""
    return [float(mn[0]) - pad, float(mn[2]) - pad, -float(mx[1]) - pad,
            float(mx[0]) + pad, float(mx[2]) + pad, -float(mn[1]) + pad]


def _pick_copy(ms, rows: list[int], active: set[int]) -> int:
    from gta5.assets import _priority
    act = [i for i in rows if i in active]
    if act:
        return act[0]
    return sorted(rows, key=lambda i: (_priority(str(ms.ymaps[i]["loc"][0])), str(ms.ymaps[i]["loc"][0])))[0]


def groups_for(ms) -> list[Group]:
    """The extras' groups over the map index (build_scene.MapState), copies chosen, boxes from the members' entity
    extents (ymap emin / emax: every entity's bounds, the MLO instances' included)."""
    rows: dict[str, list[int]] = {}
    for i, y in enumerate(ms.ymaps):
        rows.setdefault(str(y["name"]).lower(), []).append(i)
    active = set(ms.active)
    out = []
    for key, (kind, members) in sorted(group_names(rows).items()):
        g = Group(name=key, story=kind == "story")
        for m in [key] + sorted(x for x in members if x != key):
            yi = _pick_copy(ms, rows[m], active)
            y = ms.ymaps[yi]
            g.members.append(m)
            g.yis.append(yi)
            g.archives.append(str(y["loc"][0]))
            if int(y["flags"]) & 1:
                g.script_ipls.append(m)
            ne = int(y["n_entities"])
            g.entities += ne
            if ne:
                for k in range(3):
                    g.gta_min[k] = min(g.gta_min[k], float(y["emin"][k]))
                    g.gta_max[k] = max(g.gta_max[k], float(y["emax"][k]))
        if g.entities:
            out.append(g)
    return out


def region_rect(groups: list[Group], pad: float = 200.0) -> tuple[float, float, float, float]:
    """The pack's GTA x / y rectangle: every group's box (the carrier east of the port lies south of the island's)."""
    return (min(g.gta_min[0] for g in groups) - pad, min(g.gta_min[1] for g in groups) - pad,
            max(g.gta_max[0] for g in groups) + pad, max(g.gta_max[1] for g in groups) + pad)


def ymap_names(groups: list[Group]) -> set[str]:
    return {m for g in groups for m in g.members}


def configure(cfg, ms) -> list[Group]:
    """build_quest_pack.main's ``--region extras``: the Config restricted to the groups' ymaps (built whatever their
    IPL state), every interior they place, no merged time masks (the island's gta_timed_on table is the island's)."""
    import build_quest_pack as bqp
    gs = groups_for(ms)
    cfg.only_ymaps = tuple(yi for g in gs for yi in g.yis)
    cfg.rect = region_rect(gs)
    cfg.far_rect = cfg.rect
    cfg.interiors = ("*",)
    g0 = gs[0]
    cfg.spawn = ((g0.gta_min[0] + g0.gta_max[0]) / 2, (g0.gta_min[1] + g0.gta_max[1]) / 2, g0.gta_max[2])
    bqp.TIMED_MERGE = False
    link_parents(ms, cfg.only_ymaps)
    return gs


def link_parents(ms, yis) -> None:
    """The chosen copies resolvable as LOD parents (MapState.by_hash holds the active map only; the MP ymaps are not
    in it, so a yacht's HD entities would not find their _lod parent)."""
    for yi in yis:
        ms.by_hash[ms.ymaps[yi]["hash"]] = yi


def write_json(groups: list[Group], path: Path) -> dict:
    """extras.json: what the runtime switches. Boxes in Godot axes; ``ipls`` the IS_IPL_ACTIVE names a story script
    may set (any one requested on turns the group on, all removed turn it off)."""
    doc = {"version": 1, "approved": "2026-10-25", "groups": [
        {"name": g.name, "story": g.story, "ipls": g.script_ipls or [g.name], "members": g.members,
         "entities": g.entities, "box": godot_box(g.gta_min, g.gta_max)} for g in groups]}
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(doc, indent=1))
    return doc


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--plan", action="store_true", help="also gather the entities and build the cells (no export)")
    a = ap.parse_args(argv)
    import build_scene as bs
    ms = bs.MapState()
    gs = groups_for(ms)
    tot = 0
    for g in gs:
        c = [(g.gta_min[k] + g.gta_max[k]) / 2 for k in range(3)]
        print(f"{g.name:24s} {'story' if g.story else 'online':6s} {g.entities:5d} entities  at "
              f"({c[0]:7.0f}, {c[1]:7.0f}, {c[2]:5.0f})  {len(g.members)} ymaps: {', '.join(g.members)}")
        print(f"{'':24s} {sorted(set(x.split('/dlc')[0].split('/')[-1] for x in g.archives))}")
        tot += g.entities
    print(f"{len(gs)} groups ({sum(1 for g in gs if g.story)} story-controlled), {tot} entities; rect {region_rect(gs)}")
    if a.plan:
        import build_quest_pack as bqp
        cfg = bqp.Config()
        configure(cfg, ms)
        nodes = bqp.gather(ms, cfg)
        cells, subs = bqp.build_cells(nodes)
        arch = {n.arch for n in nodes if n.included and not n.drop}
        lv = {}
        for n in nodes:
            lv[n.level] = lv.get(n.level, 0) + 1
        print(f"gather: {len(nodes)} entities (levels {dict(sorted(lv.items()))}), {len(arch)} archetypes; "
              f"{len(cells)} cells, {len(subs)} HD sub-chunks; interiors {len(bqp.interior_instances(ms, cfg))}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
