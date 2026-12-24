"""Story-state map layers: the map's building states as switchable layers (user OK 2026-10-29: "rebuild the map pack
so that the world shows correctly from the story changes that havent actually occurred").

GTA V keeps the map's story changes as script-managed ymaps (CMapData.flags bit 0, "IPLs"): the stilt house intact
(des_stilthouse_imapstart) or pulled down (des_stilthouse_imapend), the trailer park before and after Trevor's
rampage (trailerpark{a-e}_grp1 / _grp2), the O'Neil farm, the old and new billboards ... The game's own
building_controller script holds the table of them (its string literals: ``python -m gta5.ysc_assets
building_controller``, 401 names) and REQUESTs / REMOVEs each by the save's building states at every boot; the
missions switch them as they play (family3 pulls the stilt house down). Until now the world pack baked them from
one late-game save's IPL profile (ipl_profiles/save_trevor_2013-06-15.txt), so a new game showed the canyon's house
already destroyed (missions round 21).

This module picks those ymaps and groups them into layers; ``build_quest_pack.py --region story`` builds them into
a pack of their own (gamedata/quest_story -> build/questcity_story_layers.pck) whose units never mix two layers
(Node.part: each layer is its own cell tree), with each layer's own static collision, and the island leaves them
out (drawn nothing, its collision without their YBNs). The runtime (scripts/world/story_layers.gd) shows each layer
while the scripts' IPL state (MapState: REQUEST_IPL / REMOVE_IPL / IS_IPL_ACTIVE) has one of its IPLs on.

Which ymaps (``select_members``): every name of the building table that is an active, script-flagged ymap of the
story-mode map with entities, from the base game or a single-player patch (dlcpacks/patchdayNng; the Online DLC
packs' building states never reach story mode), not North Yankton's (the prologue region), and not one the Online
map extras already switch (sunkcargoship, crashed_cargoplane). Since 10-30 (user OK: "story-state interiors") that
includes the ymaps that place an interior (MLO instances: Trevor's trailer as trevorstrailer / _tidy / _trash, farmint,
the FIB lobby, the showroom's shr_int ...): the story pack builds the interior in its layer (its rooms and portals,
its entity sets, its YBN and floor fill as the layer's collision, its baked lights, an interiors.json entry with the
member ymap) and the island keeps the placement as story_cut. QC_STORY_INTERIORS=0 selects them as before (left in
the island, from the profile).
Each joins with its script-flagged LOD parents (``_lod``: CMapData.parent; the game streams a ymap's parents with
it). A parent shared by two IPLs is a layer of its own, shown while either is on.

    _tools\\py\\Scripts\\python.exe converter\\story_layers.py            # list the layers
    _tools\\py\\Scripts\\python.exe converter\\story_layers.py --write    # (re)write ipl_profiles/story_layers.txt
    _tools\\py\\Scripts\\python.exe converter\\build_quest_pack.py --region story --bake-jobs 4

The profiles hold ymap names only (no game data): ``ipl_profiles/story_layers.txt`` (member ymap -> its IPLs, read
by the island build and hidden_collision) and ``ipl_profiles/new_game.txt`` (the IPLs a new game's boot requests:
scripts/world/tools/ipl_probe.gd; the runtime's state before any script runs).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

PROFILE_DIR = Path(__file__).resolve().parent / "ipl_profiles"
LAYERS_PROFILE = PROFILE_DIR / "story_layers.txt"
NEW_GAME_PROFILE = PROFILE_DIR / "new_game.txt"
NEW_GAME_SETS = PROFILE_DIR / "new_game.entity_sets.txt"
BUILDING_SCRIPT = "building_controller"
## archives whose building states story mode uses: the base game and the single-player patches
SP_PACK = re.compile(r"^(base|patchday\d+ng)$")
## North Yankton's (the prologue region: build_quest_pack.YANKTON_PREFIXES)
EXCLUDE_PREFIXES = ("prologue", "des_protree")
## switched by the Online map extras pack already (online_extras.STORY_KEYS / EXTRA_MEMBERS)
EXTRAS_OWNED = frozenset({"sunkcargoship", "sunkcargoship_lod", "sunk_ship_fire", "crashed_cargoplane"})
PAD_M = 40.0
## (10-30) ymaps placing an interior are layers too; QC_STORY_INTERIORS=0: the island builds them from the profile
STORY_INTERIORS = __import__("os").environ.get("QC_STORY_INTERIORS") != "0"


def pack_of(loc) -> str:
    """The DLC pack an archive path belongs to ("base" outside update/x64/dlcpacks)."""
    s = str(loc[0] if isinstance(loc, (list, tuple)) else loc).replace("\\", "/").lower()
    m = re.search(r"dlcpacks/([^/]+)/", s)
    return m.group(1) if m else "base"


def select_members(rows: list[dict], active: list[int], table: set[str], mlo_count: dict[str, int] | None = None,
                   extras: frozenset = EXTRAS_OWNED, interiors: bool | None = None) -> dict[str, set[str]]:
    """Member ymap name -> the building-table IPLs that show it. ``rows``: the map index's ymaps (name, hash, parent,
    flags, n_entities, loc); ``active``: the active copies' indices (MapState.active); ``table``: the building
    table's names; ``mlo_count``: ymap name -> MLO instances it places; ``interiors``: whether a ymap placing an
    interior is a member (STORY_INTERIORS; its LOD parents join only when they place none themselves)."""
    interiors = STORY_INTERIORS if interiors is None else interiors
    mlo_count = mlo_count or {}
    by_name: dict[str, int] = {}
    by_hash: dict[int, int] = {}
    for i in active:
        by_name.setdefault(str(rows[i]["name"]).lower(), i)
        by_hash.setdefault(int(rows[i]["hash"]), i)
    out: dict[str, set[str]] = {}
    for n in sorted({str(t).lower() for t in table}):
        i = by_name.get(n)
        if i is None:
            continue
        y = rows[i]
        if not int(y["flags"]) & 1 or int(y["n_entities"]) == 0 or (mlo_count.get(n, 0) > 0 and not interiors):
            continue
        if n.startswith(EXCLUDE_PREFIXES) or n in extras or not SP_PACK.match(pack_of(y["loc"])):
            continue
        out.setdefault(n, set()).add(n)
        seen = {n}
        p = by_hash.get(int(y["parent"] or 0))
        while p is not None:
            py = rows[p]
            pn = str(py["name"]).lower()
            if pn in seen or not int(py["flags"]) & 1 or mlo_count.get(pn, 0) > 0 or pn in extras:
                break
            seen.add(pn)
            out.setdefault(pn, set()).add(n)
            p = by_hash.get(int(py["parent"] or 0))
    return out


@dataclass
class Layer:
    name: str                                         # the group key: its IPL, or "a+b" for a shared parent
    ipls: list[str]                                   # shown while any of these is on (IS_IPL_ACTIVE names)
    members: list[str] = field(default_factory=list)  # ymap names
    yis: list[int] = field(default_factory=list)      # map index rows
    entities: int = 0
    gta_min: list[float] = field(default_factory=lambda: [1e9, 1e9, 1e9])
    gta_max: list[float] = field(default_factory=lambda: [-1e9, -1e9, -1e9])
    default: bool = False                             # on in a new game (ipl_profiles/new_game.txt)


def group_members(members: dict[str, set[str]]) -> list[Layer]:
    """Layers: the members with the same IPL set, the IPL's own ymap first. Sorted by name."""
    by: dict[tuple, list[str]] = {}
    for m, ipls in members.items():
        by.setdefault(tuple(sorted(ipls)), []).append(m)
    out = []
    for ipls, ms in by.items():
        name = ipls[0] if len(ipls) == 1 else "+".join(ipls)
        ms = sorted(ms, key=lambda x: (x not in ipls, x))
        out.append(Layer(name=name, ipls=list(ipls), members=ms))
    return sorted(out, key=lambda g: g.name)


def read_profile(path: Path = LAYERS_PROFILE) -> dict[str, set[str]]:
    """ipl_profiles/story_layers.txt: "<member ymap> <ipl>[,<ipl>...]" lines -> member -> IPLs ({} when missing)."""
    out: dict[str, set[str]] = {}
    if not path.is_file():
        return out
    for ln in path.read_text().splitlines():
        ln = ln.strip()
        if not ln or ln.startswith("#"):
            continue
        m, _, ipls = ln.partition(" ")
        out[m.lower()] = {x for x in ipls.strip().split(",") if x}
    return out


def write_profile(members: dict[str, set[str]], path: Path = LAYERS_PROFILE) -> None:
    lines = ["# Story-state map layers (converter/story_layers.py --write): the script-managed ymaps the game's",
             "# building_controller switches by the story's building states, each with the IPLs that show it.",
             "# The island pack draws none of them; build_quest_pack.py --region story packs them as layers.",
             "# ymap names only (no game data)."]
    lines += [f"{m} {','.join(sorted(ipls))}" for m, ipls in sorted(members.items())]
    path.write_text("\n".join(lines) + "\n")


def read_new_game(path: Path = NEW_GAME_PROFILE) -> set[str]:
    """The IPLs a new game's boot requests (ipl_profiles/new_game.txt; empty when missing)."""
    if not path.is_file():
        return set()
    return {ln.strip().lower() for ln in path.read_text().splitlines() if ln.strip() and not ln.startswith("#")}


def read_new_game_sets(path: Path = NEW_GAME_SETS) -> set[str]:
    """The interior entity sets a new game's boot activates (ipl_profiles/new_game.entity_sets.txt, "<interior>:<set>"
    names) as the manifest's keys "<interior>:<set joaat hex>" (build_quest_pack.entity_set_hash); empty when missing."""
    from gta5.hashes import joaat
    out: set[str] = set()
    if not path.is_file():
        return out
    for ln in path.read_text().splitlines():
        ln = ln.strip()
        if not ln or ln.startswith("#") or ":" not in ln:
            continue
        i, _, st = ln.partition(":")
        st = st.strip().lower()
        out.add(f"{i.strip().lower()}:{int(st, 16) if st.startswith('0x') else joaat(st):08x}")
    return out


def layer_members() -> set[str]:
    """Every member ymap of the profile (the island leaves them out). QC_STORY_LAYERS=0: none (the old bake)."""
    import os
    if os.environ.get("QC_STORY_LAYERS") == "0":
        return set()
    return set(read_profile())


def building_table() -> set[str]:
    """The building table's IPL names: building_controller's map-file strings (gta5.ysc_assets' cache)."""
    from gta5.paths import cache_dir
    p = cache_dir() / "ysc" / f"assets_{BUILDING_SCRIPT}.json"
    if not p.is_file():
        import subprocess
        subprocess.run([sys.executable, "-m", "gta5.ysc_assets", BUILDING_SCRIPT], cwd=Path(__file__).resolve().parent,
                       check=True, capture_output=True)
    return set(json.loads(p.read_text()).get("map files (IPL / ymap)", {}))


def mlo_counts(ms, names) -> dict[str, int]:
    out = {}
    for i in ms.active:
        n = str(ms.ymaps[i]["name"]).lower()
        if n in names and n not in out:
            e = ms.entities(i)
            out[n] = int((e["mlo"] != 0).sum()) if len(e) else 0
    return out


def members_for(ms) -> dict[str, set[str]]:
    """select_members over the install's map (MapState) and building table."""
    table = building_table()
    names = {str(ms.ymaps[i]["name"]).lower() for i in ms.active}
    return select_members(ms.ymaps, ms.active, table, mlo_counts(ms, names))


def layers_for(ms, members: dict[str, set[str]] | None = None, new_game: set[str] | None = None) -> list[Layer]:
    """The layers with their map rows, entity counts and boxes (members from the profile unless given)."""
    members = read_profile() if members is None else members
    new_game = read_new_game() if new_game is None else new_game
    rows: dict[str, int] = {}
    for i in ms.active:
        rows.setdefault(str(ms.ymaps[i]["name"]).lower(), i)
    out = []
    for g in group_members(members):
        for m in g.members:
            yi = rows.get(m)
            if yi is None:
                continue
            y = ms.ymaps[yi]
            g.yis.append(yi)
            ne = int(y["n_entities"])
            g.entities += ne
            if ne:
                for k in range(3):
                    g.gta_min[k] = min(g.gta_min[k], float(y["emin"][k]))
                    g.gta_max[k] = max(g.gta_max[k], float(y["emax"][k]))
        g.default = any(i in new_game for i in g.ipls)
        if g.yis:
            out.append(g)
    return out


def region_rect(layers: list[Layer], pad: float = 300.0) -> tuple[float, float, float, float]:
    return (min(g.gta_min[0] for g in layers) - pad, min(g.gta_min[1] for g in layers) - pad,
            max(g.gta_max[0] for g in layers) + pad, max(g.gta_max[1] for g in layers) + pad)


def godot_box(mn, mx, pad: float = PAD_M) -> list[float]:
    """GTA min / max -> Godot AABB [x0, y0, z0, x1, y1, z1] (Godot x = GTA x, y = GTA z, z = -GTA y)."""
    return [float(mn[0]) - pad, float(mn[2]) - pad, -float(mx[1]) - pad,
            float(mx[0]) + pad, float(mx[2]) + pad, -float(mn[1]) + pad]


## build_quest_pack: member ymap -> its layer's name (Node.part, the collision's per-layer filter)
PARTS: dict[str, str] = {}


def configure(cfg, ms) -> list[Layer]:
    """build_quest_pack.main's ``--region story``: the Config restricted to the layers' ymaps (built whatever the
    profile's state), the interiors they place (every MLO instance of a member: build_quest_pack.interior_instances
    over cfg.only_ymaps), no merged time masks (gta_timed_on is the island's), each member's nodes in their layer's
    own cell tree (PARTS; an interior's entities, rooms and entity sets in its instance ymap's layer)."""
    import build_quest_pack as bqp
    gs = layers_for(ms)
    if not gs:
        raise SystemExit(f"no story layers: write {LAYERS_PROFILE} first (converter/story_layers.py --write)")
    cfg.only_ymaps = tuple(yi for g in gs for yi in g.yis)
    cfg.rect = region_rect(gs)
    cfg.far_rect = cfg.rect
    cfg.interiors = ("*",) if STORY_INTERIORS else ()
    cfg.map_groups = False
    cfg.story_layers = True
    g0 = gs[0]
    cfg.spawn = ((g0.gta_min[0] + g0.gta_max[0]) / 2, (g0.gta_min[1] + g0.gta_max[1]) / 2, g0.gta_max[2])
    bqp.TIMED_MERGE = False
    PARTS.clear()
    for g in gs:
        for m in g.members:
            PARTS[m] = g.name
    return gs


def composites(ms) -> dict[str, dict]:
    """Rayfire composites whose start or end ymap is a layer member: name -> {start, end, anims}: each anim
    {dict, clip, model, punch_in, punch_out} (CCompositeEntityType.Animations: the animated model is drawn
    between its punch-in and punch-out phases; the start ymap until the animation starts, the end ymap after)."""
    import build_scene as bs
    from gta5.hashes import joaat
    from gta5.meta import ArrayRef, Meta, Pso, is_pso
    names = {int(y["hash"]): str(y["name"]).lower() for y in ms.ymaps}
    members = set(read_profile())
    out: dict[str, dict] = {}
    for h, c in bs.composite_types(ms).items():
        st, en = names.get(int(c["start_imap"])), names.get(int(c["end_imap"]))
        if st not in members and en not in members:
            continue
        nm = ms.idx.names.get(int(h), f"0x{int(h):08x}").lower()
        anims = []
        try:
            r = ms.ac.read(tuple(c["ytyp"]))
            cm = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
            ce = cm.root().values.get("compositeEntityTypes")
            for it in cm.array(ce) if isinstance(ce, ArrayRef) else []:
                v = it.values
                n0 = v.get("Name", v.get("0xACEC22BE"))
                if (joaat(n0) if isinstance(n0, str) else int(n0 or 0)) != int(h):
                    continue
                arr = v.get("Animations", v.get("0x0CA3D3E3"))
                for a in cm.array(arr) if isinstance(arr, ArrayRef) else []:
                    av = a.values
                    anims.append({"dict": str(av.get("AnimDict", av.get("0x3D43C5D0", ""))).lower(),
                                  "clip": str(av.get("AnimName", av.get("0x4D7E742B", ""))).lower(),
                                  "model": str(av.get("AnimatedModel", av.get("0x5C15B4C6", ""))).lower(),
                                  "punch_in": float(av.get("punchInPhase", av.get("0xBB4CDFBF", 0.0)) or 0.0),
                                  "punch_out": float(av.get("punchOutPhase", av.get("0x80FF5DEA", 1.0)) or 1.0)})
        except Exception:  # noqa: BLE001 - a composite without readable animations keeps the swap only
            pass
        out[nm] = {"start": st or "", "end": en or "", "anims": anims}
    return out


def export_composite_models(comps: dict, out_dir: Path, res_root: str, log=print) -> dict:
    """The rayfire composites' animated models (des_stilthouse_root ... root9): each a rigged glTF whose bone nodes
    carry the bones' names (the exported clips' "Skeleton3D:<bone>" tracks: gamedata/anims/<dict>), the geometry
    under the bone that moves it (gta5.cutprops.rigged_gltf). Written raw into ``out_dir`` (a .gdignore'd folder of
    the pack: the runtime reads them with GLTFDocument) and recorded in each composite's anim as "glb". Returns
    {model: info}."""
    from export_gltf import Resolver  # type: ignore

    from gta5.cutprops import rigged_gltf
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / ".gdignore").write_text("")
    from gta5.paths import REPO_ROOT
    anims = REPO_ROOT / "gamedata" / "anims"
    res = Resolver()
    done: dict = {}
    for c in comps.values():
        for a in c.get("anims", []):
            m = a.get("model", "")
            # (only composites whose clips are exported: the mission scripts' clip dictionaries, gamedata/anims)
            if not m or not (anims / a.get("dict", "") / f"{a.get('clip', '')}.tres").is_file():
                continue
            if m not in done:
                try:
                    d, arch, notes = res.drawable(m)
                    if d.skeleton is None or len(d.skeleton.bones) < 2:
                        done[m] = {"error": "no skeleton"}
                    else:
                        g, info = rigged_gltf(d, res.texture_lookup(d, arch, notes), m, by_name=True)
                        (out_dir / f"{m}.glb").write_bytes(g.to_glb())
                        done[m] = {"glb": f"{res_root}/{out_dir.name}/{m}.glb", **info}
                        log(f"  composite model {m}: {info['bones']} bones, {info['groups']} moving parts, "
                            f"{info['triangles']} triangles")
                except Exception as ex:  # noqa: BLE001 - the composite keeps its start / end swap
                    done[m] = {"error": f"{type(ex).__name__}: {ex}"}
                    log(f"  composite model {m}: {done[m]['error']}")
            if "glb" in done[m]:
                a["glb"] = done[m]["glb"]
    for f in out_dir.glob("*.glb"):
        if f.stem not in done:
            f.unlink()   # (a model no longer drawn: its clips are not exported)
    # the clips again with the models' own bone names: the shared export (gamedata/anims) named the object's bone
    # tags after the ped skeleton's where they collide (MH_R_WingPusherInnerROOT for a stilt-house beam), so the
    # composite's clips go into the pack as <out>/clips/<dict>/<clip>.tres, every tag named as its model's bone
    from gta5.assets import ArchiveCache
    from gta5.missionclips import export_dictionary
    from gta5.ycd import parse_ycd
    index = json.loads((anims / "index.json").read_text()).get("dictionaries", {}) if (anims / "index.json").is_file() else {}
    ac = ArchiveCache()
    for cname, c in comps.items():
        mods = [a for a in c.get("anims", []) if a.get("glb")]
        if not mods:
            continue
        dname = mods[0].get("dict", cname)
        src = (index.get(dname) or {}).get("source")
        if not src:
            log(f"  composite {cname}: no source of clip dictionary {dname}: models drawn unposed")
            continue
        names: dict[int, str] = {}
        for a in mods:
            d, _arch, _notes = res.drawable(a["model"])
            for b in d.skeleton.bones:
                names.setdefault(int(b.tag), b.name or f"tag_{b.tag}")
        cd = parse_ycd(ac.read(tuple(src)))
        export_dictionary(dname, cd, {}, out_dir / "clips", object_names=names)
        for a in mods:
            p = out_dir / "clips" / dname / f"{a.get('clip', '')}.tres"
            if p.is_file():
                a["tres"] = f"{res_root}/{out_dir.name}/clips/{dname}/{p.name}"
    return done


def write_json(layers: list[Layer], man: dict, path: Path, comps: dict | None = None,
               new_game: set[str] | None = None, interiors: list | None = None,
               new_game_sets: set[str] | None = None) -> dict:
    """story_layers.json: what the runtime switches. Per layer its IPLs, members, the new-game default, the units
    and sub-chunks (manifest ids) of its own cell tree (cells / subs tagged with its ``part``), its box (Godot), and
    the ids of the interiors its members place (``interiors``: the pack's interiors.json entries; their ``ymap``).
    ``new_game_sets``: the entity-set keys a new game activates (read_new_game_sets), kept for the pack's interiors."""
    ints: dict[str, list] = {}
    for e in interiors or []:
        ints.setdefault(str(e.get("ymap", "")).lower(), []).append(str(e.get("id", "")))
    units: dict[str, list] = {g.name: [] for g in layers}
    subs: dict[str, list] = {g.name: [] for g in layers}
    for c in man.get("cells", []):
        p = c.get("part")
        if p in units:
            if c.get("self"):
                units[p].append(c["self"])
            units[p] += [u for u, _m in c.get("timed", []) if u]
    for s in man.get("subs", []):
        p = s.get("part")
        if p not in subs:
            continue
        subs[p].append(int(s["id"]))
        units[p] += [u for u in [s.get("core")] + list(s.get("variants", [])) if u]
        units[p] += [u for u, _m in s.get("timed", []) if u]
        units[p] += [u for u, _k in s.get("sets", []) if u]
    doc = {"version": 1, "approved": "2026-10-29", "layers": [
        {"name": g.name, "ipls": g.ipls, "members": g.members, "default": g.default, "entities": g.entities,
         "units": sorted(set(units[g.name])), "subs": sorted(set(subs[g.name])), "box": godot_box(g.gta_min, g.gta_max),
         "interiors": sorted(i for m in g.members for i in ints.get(m, []))}
        for g in layers], "composites": comps or {},
        # the layer IPLs a new game's boot requests (the runtime's state before any script runs: MapState.defaults)
        "new_game": sorted({i for g in layers for i in g.ipls} & (read_new_game() if new_game is None else new_game)),
        # the story interiors' entity sets a new game's boot activates (MapState.default_sets: before any script)
        "new_game_sets": sorted(k for k in (read_new_game_sets() if new_game_sets is None else new_game_sets)
                                if k.partition(":")[0] in {str(e.get("name", "")).lower() for e in interiors or []})}
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(doc, indent=1))
    return doc


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--write", action="store_true", help=f"(re)write {LAYERS_PROFILE.name} from the install")
    ap.add_argument("--json", action="store_true",
                    help="(re)write gamedata/quest_story/story_layers.json and the composites' models from the built "
                         "pack's manifest (then build_quest_pack.py --region story --stage pack)")
    a = ap.parse_args(argv)
    import build_scene as bs
    ms = bs.MapState()
    if a.json:
        import build_quest_pack as bqp
        bqp.set_pack("story")
        gs = layers_for(ms)
        comps = composites(ms)
        export_composite_models(comps, bqp.QUEST_DIR / "composites", bqp.RES_ROOT)
        ip = bqp.QUEST_DIR / "interiors.json"
        doc = write_json(gs, json.loads((bqp.QUEST_DIR / "manifest.json").read_text()),
                         bqp.QUEST_DIR / "story_layers.json", comps,
                         interiors=json.loads(ip.read_text()).get("interiors", []) if ip.is_file() else [])
        print(f"{bqp.QUEST_DIR / 'story_layers.json'}: {len(doc['layers'])} layers, {len(doc['composites'])} composites, "
              f"{len(doc['new_game'])} IPLs on in a new game")
        return 0
    if a.write:
        members = members_for(ms)
        write_profile(members)
        print(f"{len(members)} member ymaps -> {LAYERS_PROFILE}")
    gs = layers_for(ms)
    ng = read_new_game()
    prof = bs.load_ipl_profile()
    for g in gs:
        c = [(g.gta_min[k] + g.gta_max[k]) / 2 for k in range(3)]
        was = any(m in prof for m in g.members)
        print(f"{g.name:28s} new game {'on ' if g.default else 'off'}  baked before {'yes' if was else 'no '}  "
              f"{g.entities:4d} entities at ({c[0]:7.0f}, {c[1]:7.0f}, {c[2]:5.0f})  {', '.join(g.members)}")
    wrong = [g.name for g in gs if g.default != any(m in prof for m in g.members)]
    print(f"{len(gs)} layers, {sum(g.entities for g in gs)} entities; new-game state differs from the old bake in "
          f"{len(wrong)}: {', '.join(wrong)}" + ("" if ng else f"  (no {NEW_GAME_PROFILE.name}: every default off)"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
