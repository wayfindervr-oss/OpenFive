"""Quest pack: the real map as streamable, merged cells for Meta Quest 3.

    _tools\\py\\Scripts\\python.exe converter\\build_quest_pack.py                 # Legion Square, 1536 m square
    _tools\\py\\Scripts\\python.exe converter\\build_quest_pack.py --center 195 -934 --size 1536 --jobs 8
    _tools\\py\\Scripts\\python.exe converter\\build_quest_pack.py --stage godot      # re-run the Godot import/bake/pack only

Everything written is derived from the player's own files and stays out of
git: ``gamedata/quest/`` (sources, Godot resources, manifest) and
``build/questcity_gamedata.pck`` (the pack pushed to the headset; the APK
carries no game data).

Pipeline (FORMATS.md, "Quest pack"):

1. **Entities.** The ymaps mounted in story mode (``build_scene.MapState``,
   same filters as the desktop scenes: script IPLs, 14:00 time flags,
   reflection-only entities, rayfire composites, no interiors). Each entity
   gets a level from its ``lodLevel``: 0 HD/ORPHANHD, 1 LOD, 2 SLOD1, 3 SLOD2,
   4 SLOD3/SLOD4, and its LOD parent (``parentIndex``).
2. **Cells.** A cell at level L (grid 128/512/2048/8192 m for L = 1..4) groups
   level-L entities by position *under the cell of their LOD parent*, so a
   cell's children hold exactly the descendants of its own entities. Drawing
   a cell either as itself (its level-L meshes) or as its children (one level
   finer) then swaps the same part of the map, like the game's LOD handover,
   with no holes and no doubles. Entities without a parent hang under
   placeholder cells at their own position (drawn only when those open).
   A cell "opens" only when every child entity is in the pack.
3. **HD sub-chunks.** HD entities of a level-1 cell are split by 64 m
   position into sub-chunks, each built at three distances (variants, the
   game's own drawable LODs at that distance; entities whose lodDist is below
   it are left out, as the game does).
4. **Merging.** Each mesh unit (a cell's own meshes or an HD variant) is one
   mesh with up to four surfaces: opaque, cut-out, alpha blend, terrain. All
   textures of a unit's group go into one texture array (one layer per
   texture, layer index per vertex), so a unit costs one draw per surface.
5. **Godot.** Texture arrays are imported by Godot (ETC2 for the Quest, S3TC
   for the desktop proxy) and the meshes are baked to ``.res`` by
   ``converter/godot/quest_bake.gd``, which also writes the ``.pck``.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import traceback
from concurrent.futures import ProcessPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.gltf import accessor_array, read_glb  # noqa: E402
from gta5.paths import REPO_ROOT, build_cache_dir, godot_exe  # noqa: E402

QUEST_DIR = REPO_ROOT / "gamedata" / "quest"          # shipped (.res, manifest) -> the .pck
SRC_DIR = build_cache_dir() / "quest_build"  # intermediates (.qmesh, .png, .hf), never shipped
SRC_MESH = SRC_DIR / "m"
SRC_TEX = QUEST_DIR / "t"                               # array strips + .import (imported, not shipped)
MODEL_DIR = REPO_ROOT / "gamedata" / "models" / "map"
TEX_DIR = REPO_ROOT / "gamedata" / "textures"
BUILD_DIR = REPO_ROOT / "build"
PACK_PATH = BUILD_DIR / "questcity_gamedata.pck"
# (QC_GODOT: the editor binary elsewhere, e.g. a worktree without its own _tools/)
GODOT = godot_exe()
RES_ROOT = "res://gamedata/quest"


def set_pack(region: str) -> None:
    """Paths of a region's pack. The island (every region but North Yankton)
    is gamedata/quest -> build/questcity_gamedata.pck; North Yankton, a world
    of its own (the prologue, far from the island), is gamedata/quest_yankton
    -> build/questcity_yankton.pck, mounted beside it. Workers (spawned
    processes) read the region from QC_PACK_REGION. The Online map extras
    (an optional mode, online_extras.py) are gamedata/quest_extras ->
    build/questcity_online_extras.pck, streamed beside the island. The story-state map layers (story_layers.py) are
    gamedata/quest_story -> build/questcity_story_layers.pck, streamed beside the island, each layer switched by
    the scripts' IPL state."""
    global QUEST_DIR, SRC_DIR, SRC_MESH, SRC_TEX, PACK_PATH, RES_ROOT, DELTA_PATH, LOADING_DIR
    os.environ["QC_PACK_REGION"] = region
    sub = {"yankton": "quest_yankton", "extras": "quest_extras", "story": "quest_story"}.get(region, "quest")
    QUEST_DIR = REPO_ROOT / "gamedata" / sub
    SRC_DIR = build_cache_dir() / {"yankton": "quest_build_yankton", "extras": "quest_build_extras",
                                                "story": "quest_build_story"}.get(region, "quest_build")
    SRC_MESH = SRC_DIR / "m"
    SRC_TEX = QUEST_DIR / "t"
    PACK_PATH = BUILD_DIR / {"yankton": "questcity_yankton.pck", "extras": "questcity_online_extras.pck",
                             "story": "questcity_story_layers.pck"}.get(region, "questcity_gamedata.pck")
    DELTA_PATH = PACK_PATH.with_name(PACK_PATH.stem + "_delta.pck") if region in ("yankton", "extras", "story") else BUILD_DIR / "questcity_delta.pck"
    RES_ROOT = f"res://gamedata/{sub}"
    LOADING_DIR = QUEST_DIR / "loading"
    # test builds (a small --rect beside the real pack): QC_PACK_SUB = the
    # gamedata sub-directory, QC_PACK_SRC = the intermediates, QC_PACK_OUT = the .pck
    if os.environ.get("QC_PACK_SUB"):
        sub = os.environ["QC_PACK_SUB"]
        QUEST_DIR = REPO_ROOT / "gamedata" / sub
        SRC_TEX = QUEST_DIR / "t"
        RES_ROOT = f"res://gamedata/{sub}"
        LOADING_DIR = QUEST_DIR / "loading"
    # perf round 1: QC_PACK_DIR = a res-relative directory outside gamedata/ (e.g. build/quest_proto/quest): a
    # worktree whose gamedata/ is .gdignore'd junctions into the main checkout can import its own test pack
    # there (QC_QUEST_ROOT=res://<dir> streams it on the desktop)
    if os.environ.get("QC_PACK_DIR"):
        sub = os.environ["QC_PACK_DIR"].strip("/\\").replace("\\", "/")
        QUEST_DIR = REPO_ROOT / sub
        SRC_TEX = QUEST_DIR / "t"
        RES_ROOT = f"res://{sub}"
        LOADING_DIR = QUEST_DIR / "loading"
    if os.environ.get("QC_PACK_SRC"):
        SRC_DIR = Path(os.environ["QC_PACK_SRC"])
        SRC_MESH = SRC_DIR / "m"
    if os.environ.get("QC_PACK_OUT"):
        PACK_PATH = Path(os.environ["QC_PACK_OUT"])
        DELTA_PATH = PACK_PATH.with_name(PACK_PATH.stem + "_delta.pck")

# lodLevel -> pack level
HD, LOD, SLOD1, SLOD2, SLOD3, ORPHANHD, SLOD4 = range(7)
LEVEL_OF = {HD: 0, ORPHANHD: 0, LOD: 1, SLOD1: 2, SLOD2: 3, SLOD3: 4, SLOD4: 4}
TOP = 4
GRID = {0: 64.0, 1: 128.0, 2: 256.0, 3: 512.0, 4: 2048.0}

# surface kinds (also the order of surfaces in a unit mesh)
OPAQUE, CUTOUT, BLEND, TERRAIN, WATER, WATER_PROP, SHADOW = range(7)
## shadow: row 15, tree shadow proxies (trees_shadow_proxy), drawn only in the shadow pass
KIND_NAMES = ("opaque", "cutout", "blend", "terrain", "water", "water_prop", "shadow")

## Detail normal maps (pack v8, scripts/world/proposals/pack_v8_env.md item 1):
## the ENV_* textures normal_spec_detail-style shaders name in DetailSampler.
## They are not in the drawables' txd chains (the exporter records them as
## "textures_unresolved"); the pack carries one shared array of them
## (gamedata/quest/detail.png, layer = index here) and each vertex its index + 1
## (CUSTOM1.z), intensity (CUSTOM1.w) and UV scale (UV2). A name not in this
## list draws without detail.
DETAIL_NAMES = ("env_bark", "env_cloth", "env_crusty", "env_noise_concrete", "env_noise_heavy",
                "env_smooth_concrete2", "env_stucco", "env_woodgrain", "env_woodgrain_2")
DETAIL_SIZE = 128
## GTA's small water shaders drawn as a surface kind of their own (item 3):
## parameters by joaat hash (FogColor, SpecularFalloff, SpecularIntensity,
## RippleScale, RippleBumpiness, RippleSpeed) or name.
WATER_PROP_SHADERS = ("water_fountain", "water_poolenv", "water_shallow")
_WP = {"fog": ("FogColor", "0xE9C969FB"), "falloff": ("SpecularFalloff", "0xEBDBA3F6"),
       "spec": ("SpecularIntensity", "0xA95FC535"), "rscale": ("RippleScale", "0xD3CD3E65"),
       "rbump": ("RippleBumpiness", "0xB9470B30"), "rspeed": ("RippleSpeed", "0x45E94323")}
WHITE = "__white"

LOD_NAMES = ("high", "med", "low", "vlow")


# Regions (GTA x/y rectangles: xmin, ymin, xmax, ymax). The far field (SLOD2+)
# always covers the whole island so no horizon is ever empty.
REGIONS = {
    "legion": (195 - 768, -934 - 768, 195 + 768, -934 + 768),
    # phase 2a: Los Santos south of the Vinewood sign: port, airport, beaches
    "ls": (-3500.0, -3900.0, 1900.0, 1100.0),
    # phase 2b: the whole island (Blaine County, Paleto, Chiliad, the coast)
    "island": (-4200.0, -4200.0, 4600.0, 8300.0),
    # North Yankton (the prologue): its own world south-east of the island,
    # only the prologue ymaps (YANKTON_YMAPS); a separate pack and manifest
    "yankton": (2300.0, -6200.0, 6200.0, -3550.0),
    # the Online map extras (optional mode, online_extras.py): only their ymaps; the rect is set from their sites
    "extras": (-4200.0, -5200.0, 4800.0, 8300.0),
    # the story-state map layers (story_layers.py): only their ymaps; the rect is set from their boxes
    "story": (-4200.0, -4200.0, 4600.0, 8300.0),
}
ISLAND = REGIONS["island"]
## The prologue's map: the script-managed (IPL) ymaps the prologue1 script
## requests (`gta5.ysc_assets prologue1`), in their starting state. Left
## out: the grave states of a later mission (prologue03_grv_dug / _grv_fun,
## prologue_grv_torch) and the occluders; prologue03_grv_cov (the covered
## grave) stays. The far field is prologue02 (its own SLOD terrain).
YANKTON_PREFIXES = ("prologue", "des_protree_start")
YANKTON_FAR = (700.0, -8100.0, 10200.0, -2400.0)
YANKTON_EXCLUDE = {"prologue03_grv_dug", "prologue03_grv_dug_lod", "prologue03_grv_fun", "prologue_grv_torch",
                   "prologue_occl", "prologue_lodlights", "prologue_distantlights"}


def yankton_ymap(name: str) -> bool:
    return name.startswith(YANKTON_PREFIXES) and name not in YANKTON_EXCLUDE


## Step 1 round 17 (plan.hd_dropped): past this variant distance (m) a parented
## placement is left out at its lodDist only when its bounding radius (m) is at
## most HD_SMALL_RADIUS; bigger ones (building shells) stay until the cell hands over
HD_SMALL_FROM = 60.0
HD_SMALL_RADIUS = 6.0


@dataclass
class Config:
    rect: tuple = REGIONS["legion"]
    spawn: tuple = (195.0, -934.0, 31.4 - 1.65)
    hour: int = 14
    # entity lodDist scale (the desktop scenes use 2.0, the PC's distance
    # scaling; the Quest budget keeps the data's own distances)
    lod_scale: float = 1.0
    # how far beyond the region each level's entities are kept (the far field)
    margins: dict = field(default_factory=lambda: {0: 300.0, 1: 512.0, 2: 1536.0, 3: 6000.0, 4: 6000.0})
    # HD variant distances (m): drawable LOD picked at this distance, entities
    # past their distance left out (plan.hd_dropped). Step 1 round 17: + 100 and
    # 150 m, where orphans past lodDist x 1.5 and small parented placements past
    # their lodDist go (Legion's far traffic signals and telegraph pole).
    # Step 1 round 19 (lod_families): + 90, 120 and 250 m, bracketing the common
    # childLodDists (level-1 entities: 100, 350, 299, 120, 150, 200, 180, 250, 130,
    # 90 m the most frequent) so a family hands over to its LOD model near its own
    # distance. Island plan: delta units 112 k (0/20/60/100/150) -> 130 k (+ 90 /
    # 120) -> 142 k (+ 250; switchable families 16.0 k -> 21.3 k)
    hd_variants: tuple = (0.0, 20.0, 60.0, 90.0, 100.0, 120.0, 150.0, 250.0)
    # triangle budget per HD variant (heaviest entities step down a drawable LOD first)
    hd_budget: tuple = (1 << 30,) * 8   # no LOD bias: the game's drawable LODs
    # drawable LOD distance for a cell's own (LOD/SLOD) meshes
    level_dist: dict = field(default_factory=lambda: {1: 150.0, 2: 500.0, 3: 1500.0, 4: 4000.0})
    # texture array layer size per group kind
    tex_max: int = 2048   # the game's own resolutions (largest map texture in use)
    allow_failures: bool = False
    ao_power: float = 1.5
    # heightfield collision (sub-chunks): sample spacing (m)
    col_step: float = 1.0
    # the far field (SLOD2+ kept over this whole rectangle) and which ymaps
    # are read: the island's active map, or North Yankton's prologue ymaps
    far_rect: tuple = ISLAND
    yankton: bool = False
    # interiors (MLO archetypes) whose rooms are built into the region's HD
    # sub-chunks: their entities as map entities, their YBN as collision
    interiors: tuple = ()
    # VR-playability approximation (FORMATS.md): where an interior's YBN has
    # no ped surface, its own render floors become collision
    interior_floor_fill: bool = True
    # interior entities in per-room units (Streamer.update_rooms shows the
    # rooms the camera can see through the MLO's portals)
    interior_rooms: bool = True
    # ymaps with CMapDataGroup hour / weather conditions as switchable units
    map_groups: bool = True
    # row 21: tint palette rows from the placements' CEntityDef.tintValue (entity_tints)
    entity_tints: bool = True
    # row 17: normal pages beside the HD pages (NORMAL_SHIFT; high / medium presets)
    normal_maps: bool = True
    # step 1 round 26: per-vertex distance fades of the HD variants (FADE_*, CUSTOM2)
    fades: bool = True
    # the Online map extras (online_extras.configure): only these ymaps (map index rows), whatever their IPL
    # state, their interiors included; empty = the island / North Yankton selection
    only_ymaps: tuple = ()
    # the story-state map layers (story_layers.configure): each layer's nodes in a cell tree of their own (Node.part)
    story_layers: bool = False

    def in_area(self, level: int, x: float, y: float) -> bool:
        if level >= 3:
            fr = self.far_rect
            return fr[0] <= x <= fr[2] and fr[1] <= y <= fr[3]
        m = 0.0 if level == 0 else self.margins[level]
        return self.rect[0] - m <= x <= self.rect[2] + m and self.rect[1] - m <= y <= self.rect[3] + m


def to_godot(p) -> list[float]:
    return [float(p[0]), float(p[2]), float(-p[1])]


def grid_of(level: int, x: float, y: float) -> tuple[int, int]:
    g = GRID[level]
    return int(math.floor(x / g)), int(math.floor(y / g))


# ---------------------------------------------------------------------------
# 1. entities


@dataclass
class Node:
    id: int
    level: int
    lod_level: int
    pos: np.ndarray            # GTA axes
    arch: int
    xf: list                   # Godot Transform3D (basis columns, origin)
    lod_dist: float            # scaled
    num_children: int
    parent: int = -1           # node id (only when the parent is in the pack area)
    kids: list = field(default_factory=list)
    area: bool = False
    drop: bool = False         # present for the LOD tree but draws nothing (time / reflection flags)
    shadow: int = 0            # 0 normal, 1 no shadow, 2 shadow only
    openable: bool = False
    included: bool = False
    key_pos: tuple = (0.0, 0.0)
    hours: int = 0             # time archetype (CTimeArchetypeDef): 24-bit hour mask; 0 = always drawn
    eset: str = ""             # interior entity set ("<interior>:<set hash hex>"): its own unit, toggled at run time
    yi: int = -1               # source ymap (ms.ymaps index; < 0 for interior entities)
    ei: int = -1               # entity index in its ymap
    tint: int = 0              # row 21: CEntityDef.tintValue (tint palette row, entity_tints)
    child_lod_dist: float = 0.0   # CEntityDef.childLodDist (LOD entities: the family hand-over, unscaled)
    optional_cut: bool = False    # row 34: a priority-3 fragment the game never creates (drop is set too)
    part: str = ""                # story-state layer (story_layers.PARTS): its own cell tree; "" = the region's
    shell: str = ""               # a large limbo piece of an interior (walls, floor, ceiling): that interior's id (shell_subs)
    story_cut: bool = False       # island: a story-layer member's placement (drawn by the story pack; drop is set too)


## Interior entities left out: destruction fragments and the prologue's
## scripted door (des_prologue_door), an unnamed piece with no drawable.
INTERIOR_SKIP = {"des_prologue_door", "0xdf8c6e7d"}
INTERIOR_UNRESOLVED: set = set()   # interior entities without an archetype (logged by gather)


def interior_instances(ms, cfg: "Config") -> list:
    """Placed instances of cfg.interiors in the region's ymaps:
    [(archetype hash, GTA position, rotation matrix, ymap name)]. An MLO
    instance's quaternion applies as stored (NOT inverted like other ymap
    entities): armenian2's scripts give v_carshowroom's door and frame world
    positions that this matches to 0.01 m, the inverted one is 7-9 m off
    (FORMATS.md). Its children's rotations are stored inverted, as in ymaps."""
    import build_scene as bs
    from gta5.drawable import quat_matrix
    from gta5.hashes import joaat
    every = "*" in cfg.interiors
    want = {joaat(n) for n in cfg.interiors if n != "*"}
    out = []
    if not want and not every:
        return out
    fr = cfg.far_rect
    for yi in (cfg.only_ymaps or ms.active):
        y = ms.ymaps[yi]
        if cfg.yankton and not yankton_ymap(y["name"]):
            continue
        if not cfg.yankton and y["name"].startswith(YANKTON_PREFIXES):
            continue
        script = bool(y["flags"] & 1)
        in_state = not script or y["name"] in bs.STORY_IPLS or y["name"] in MISSION_INTERIOR_IPLS or bool(cfg.only_ymaps)
        # (named interiors are built whatever their instance ymap's state, e.g.
        # shr_int for v_carshowroom; "*" follows the save's IPL state)
        ents = ms.entities(yi)
        if not len(ents):
            continue
        for k in np.nonzero(ents["mlo"])[0]:
            e = ents[k]
            h = int(e["archetype"])
            px, py = float(e["pos"][0]), float(e["pos"][1])
            if not (fr[0] <= px <= fr[2] and fr[1] <= py <= fr[3]):
                continue
            if h in want or (every and in_state):
                q = e["rot"].astype(np.float64)
                out.append((h, e["pos"].astype(np.float64), quat_matrix((q[0], q[1], q[2], q[3])), y["name"]))
    return out


def mlo_built(cfg: "Config", h: int, ymap: dict) -> bool:
    """Whether the pack builds the interior of an MLO placement (interior_instances' rule, its ymap state)."""
    import build_scene as bs
    from gta5.hashes import joaat
    if not cfg.interiors:
        return False
    if h in {joaat(n) for n in cfg.interiors if n != "*"}:
        return True
    script = bool(ymap["flags"] & 1)
    return "*" in cfg.interiors and (not script or ymap["name"] in bs.STORY_IPLS or ymap["name"] in MISSION_INTERIOR_IPLS
                                     or bool(cfg.only_ymaps))


def interior_story(cfg: "Config"):
    """Story-state interiors (10-30, user OK; story_layers.STORY_INTERIORS): a function of an MLO placement's
    instance ymap -> (cut, part). The island cuts the placements of story-layer members (``cut``: its entities stay
    in its tree as story_cut, drawn by nothing, so cells, sub-chunks and unit ids keep their places; no collision, no
    index entry, no lights); the story pack builds them in their layer (``part``: the member's layer). (False, "")
    elsewhere."""
    import story_layers as sl
    if cfg.story_layers:
        parts = dict(sl.PARTS)
        return lambda yn: (False, parts.get(str(yn).lower(), ""))
    members = set() if (cfg.only_ymaps or cfg.yankton or not sl.STORY_INTERIORS) else sl.layer_members()
    return lambda yn: (str(yn).lower() in members, "")


def interior_id(cfg: "Config", name: str, n: int) -> str:
    """An interior instance's id (interiors.json, the room keys): "<mlo>#<n>", the n-th placement of that MLO in the
    pack; the story pack's "<mlo>#s<n>", so they never collide with the island's (the runtime's room lights, baked
    interiors and tracked rooms key by id across both packs)."""
    return f"{name}#s{n}" if cfg.story_layers else f"{name}#{n}"


def mlo_handover(num_children: int, kids: int, mlo_kids: int, kids_in_area: bool) -> bool:
    """Env round 34: a LOD entity is openable (hidden inside its cell's open radius, its HD children drawn) when every
    child is in the pack. MLO instances count as children when the pack builds their interior (their entities are
    the room / inside units and the limbo sub-chunk meshes): v_franklins' LOD parent 0x27b63484 (ymap sc1_11,
    lodDist 350, one child: the MLO, lodDist 30) had no pack children, so it was never opened and its model, a
    simplified house interior for the window views, drew inside the house: v14's dark hall walls, and the dark
    polygons z-fighting the restored shell v_57_franklin_int (env round 33, critic r33b pair 12)."""
    return num_children > 0 and kids + mlo_kids >= num_children and kids_in_area


def entity_set_hash(name: str) -> int:
    """joaat of an entity set's name ("0x1e387ff0" when the ytyp only has the hash)."""
    from gta5.hashes import joaat
    return int(name, 16) if name.startswith("0x") else joaat(name)


def mlo_rooms(ms, h: int) -> dict:
    """Rooms and portals of an MLO archetype (CMloArchetypeDef), for per-room
    streaming: {"room_of": {entity index: room}, "portals": [{"from", "to",
    "flags", "corners" (4 x GTA xyz, interior frame), "attached": [entity
    index]}], "rooms": room count}. CMloRoomDef.attachedObjects lists a
    room's entities; an entity on a portal (doors, windows: CMloPortalDef.
    attachedObjects) belongs to the portal's inner (non-limbo) room."""
    import interiors as itr
    from gta5.meta import ArrayRef, Meta, Pso, is_pso
    from gta5.hashes import joaat
    a = ms.idx.archetypes.get(h)
    out = {"room_of": {}, "portals": [], "rooms": 0}
    if not a or a["kind"] != "mlo":
        return out
    r = ms.ac.read(tuple(a["ytyp"]))
    c = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
    for sv in c.array(c.root().values["archetypes"]):
        nm = sv.values.get("name")
        if (joaat(nm) if isinstance(nm, str) else nm) != h:
            continue

        def arr(o, k):
            v = itr._f(o, k)
            return list(c.array(v)) if isinstance(v, ArrayRef) else []

        rooms = arr(sv, "rooms")
        out["rooms"] = len(rooms)
        for ri, rm in enumerate(rooms):
            for k in arr(rm, "attachedObjects"):
                out["room_of"].setdefault(int(k), ri)
        for pt in arr(sv, "portals"):
            fr, to = int(itr._f(pt, "roomFrom", 0) or 0), int(itr._f(pt, "roomTo", 0) or 0)
            att = [int(k) for k in arr(pt, "attachedObjects")]
            inner = fr if fr != 0 else to
            for k in att:
                if out["room_of"].get(k, 0) == 0 and inner != 0:
                    out["room_of"][k] = inner
            out["portals"].append({"from": fr, "to": to, "flags": int(itr._f(pt, "flags", 0) or 0),
                                   "corners": [[round(float(v), 3) for v in p[:3]] for p in arr(pt, "corners")],
                                   "attached": att})
        break
    return out


_WEATHER_NAMES = ("EXTRASUNNY", "CLEAR", "CLOUDS", "SMOG", "FOGGY", "OVERCAST", "RAIN", "THUNDER", "CLEARING",
                  "NEUTRAL", "SNOW", "BLIZZARD", "SNOWLIGHT", "XMAS", "HALLOWEEN", "RAIN_HALLOWEEN", "SNOW_HALLOWEEN")


def map_groups(jobs: int = 8) -> dict:
    """Ymaps the engine streams only at some hours / in some weathers: the
    map manifests' (_manifest.ymf) CMapDataGroup HoursOnOff and WeatherTypes
    (gta5.ptfx_export.map_data_groups, the FX builder's parser), e.g.
    vb_36_evening 18-23 h in EXTRASUNNY / CLEAR / CLOUDS / SMOG. -> {ymap key
    (name, lower case, or joaat hex): [hour mask (bit h = on in hour h, 0 = all
    hours), [weather names]]}; cached in _tools/cache/quest_map_groups.json."""
    from gta5.hashes import joaat
    from gta5.paths import cache_dir
    cp = cache_dir() / "quest_map_groups.json"
    if cp.is_file():
        return json.loads(cp.read_text())
    from gta5.ptfx_export import map_data_groups
    wn = {joaat(w): w for w in _WEATHER_NAMES}
    out = {k: [int(v[0]), [wn.get(int(w), f"0x{int(w):08X}") for w in v[1]]] for k, v in map_data_groups(jobs).items()}
    cp.write_text(json.dumps(out))
    return out


def group_key(ymap: str) -> str:
    """Stream-unit key of a clock / weather ymap group ("%<ymap>"): shown while
    the game hour and weather match its CMapDataGroup (Streamer.update_map_groups)."""
    return f"%{ymap}"


## Interior entities this far from their instance origin are a room's view
## backdrop (scenery for its windows), drawn only while the camera is in that room.
INTERIOR_VIEW_M = 150.0


def room_key(iid: str, room: int) -> str:
    """Stream-unit key of an interior room ("@<interior id>:<room>", the id
    as in interiors.json): loaded near the interior, shown while the room is
    visible (Streamer.update_rooms)."""
    return f"@{iid}:{room}"


def interior_entities(ms, h: int, ipos, Ri, kids: list | None = None, with_index: bool = False) -> list:
    """An interior's entities (or ``kids``: an entity set's) as map-entity
    records (mapindex dtype), world space; ``with_index``: [(entity index in
    the MLO, record)]."""
    import build_scene as bs
    from gta5 import mapindex
    from gta5.drawable import quat_matrix
    if kids is None:
        kids = ms.mlo_entities(h)
    rows = []
    for ki, ce in enumerate(kids):
        nm = (ms.idx.names.get(ce.archetype) or f"0x{ce.archetype:08x}").lower()
        if nm in INTERIOR_SKIP or interior_reflection_only(int(ce.flags)):
            continue
        if int(ce.archetype) not in ms.idx.archetypes:
            # no archetype in any YTYP: the game's destruction composites
            # (des_showroom, des_fib_floor ... CCompEntity states the mission
            # scripts drive) and a few unnamed pieces; as outside, drawn nothing
            INTERIOR_UNRESOLVED.add(nm)
            continue
        wp = ipos + Ri @ np.asarray(ce.position, np.float64)
        qc = ce.rotation
        R = Ri @ quat_matrix((-qc[0], -qc[1], -qc[2], qc[3]))
        x, y, z, w = bs._mat_to_quat(R)
        rec = np.zeros(1, dtype=mapindex.ENTITY_DTYPE)[0]
        rec["archetype"] = ce.archetype
        rec["pos"] = wp
        rec["rot"] = (-x, -y, -z, w)   # stored inverted, as in ymaps
        rec["scale_xy"] = ce.scale_xy
        rec["scale_z"] = ce.scale_z
        rec["flags"] = int(ce.flags)
        rec["lod_dist"] = float(ce.lod_dist)
        rec["lod_level"] = ORPHANHD
        rec["num_children"] = 0
        rec["parent_index"] = -1
        rows.append((ki, rec) if with_index else rec)
    return rows


## Interiors built into the island pack: "*" = every MLO instance placed by
## the island's active ymaps (the base map's, and script IPLs as the save has
## them, build_scene.STORY_IPLS) plus MISSION_INTERIOR_IPLS (instance ymaps a
## mission requests that the save does not have active). Names instead of
## "*" build only those (whatever their ymap's state).
ISLAND_INTERIORS = ("*",)
## Script IPLs placing interiors the story missions need although the save
## does not have them active: shr_int (v_carshowroom, armenian1). Mutually
## exclusive states of one place (v_factory1..4, v_sweat / v_sweatempty,
## v_trailer / v_trailertidy) are never added here: the save picks one.
MISSION_INTERIOR_IPLS = {"shr_int"}
## Entity-set names of the built interiors (the ytyps store only their joaat;
## the names are what the scripts and IS_INTERIOR_ENTITY_SET_ACTIVE take).
KNOWN_ENTITY_SETS = {
    "v_carshowroom": ("csr_beforeMission", "csr_inMission", "csr_afterMissionA", "csr_afterMissionB",
                      "shutter_open", "shutter_closed"),
}
## The save's entity-set states: "<interior>:<set name or 0xhash> 0|1" lines
## (bar/reference/interior_sets_live.csv via converter/ipl_states.py; a set
## not listed starts hidden). Next to the save's IPL profile.
ENTITY_SET_PROFILE = Path(__file__).resolve().parent / "ipl_profiles" / "save_trevor_2013-06-15.entity_sets.txt"


def cutscene_hidden() -> dict[int, list]:
    """Map entities story cutscenes hide (the cutscene builder's list,
    _tools/cache/cutscenes/hidden_entities.json, gta5/cuthide.py):
    archetype -> [GTA positions]."""
    from gta5.paths import cache_dir
    p = cache_dir() / "cutscenes" / "hidden_entities.json"
    out: dict[int, list] = {}
    if p.is_file():
        for e in json.loads(p.read_text()).get("entities", []):
            out.setdefault(int(e["archetype"]), []).append(np.asarray(e["pos"], np.float64))
    return out


def hide_key(arch: int, pos) -> str:
    """Stream-unit key of a cutscene-hidden entity ("~<archetype hex>@x,y,z",
    GTA position to 0.01 m): shown by default, QuestWorld.hide_map_entity
    switches it like an entity set."""
    return f"~{arch:08x}@{float(pos[0]):.2f},{float(pos[1]):.2f},{float(pos[2]):.2f}"


def entity_set_defaults(p: dict) -> dict:
    keys = sorted({k for s in p["subs"] for _u, k in getattr(s, "sets", [])})
    on: dict = {}
    if ENTITY_SET_PROFILE.is_file():
        for ln in ENTITY_SET_PROFILE.read_text().splitlines():
            ln = ln.strip()
            if not ln or ln.startswith("#"):
                continue
            k, _, v = ln.rpartition(" ")
            iname, _, sname = k.partition(":")
            on[f"{iname.lower()}:{entity_set_hash(sname.lower()):08x}"] = v.strip() == "1"
    # cutscene-hidden entities ("~..."): shown unless a cutscene hides them
    return {k: True if k.startswith("~") or k.startswith("%") else (False if k.startswith("@") else bool(on.get(k, False)))
            for k in keys}


MAP_GROUPS_USED: dict = {}   # ymap -> [hour mask, [weathers]] (gather; written to the manifest)
STORY_CUT = [0]   # gather: placements of story-layer ymaps the island keeps but draws nothing of (manifest "story_cut")


def interior_reflection_only(flags: int) -> bool:
    """Entities drawn only in reflections (interiors.reflection_only)."""
    return bool(flags & (1 << 25) or flags & (1 << 27) or (flags & (1 << 29) and not flags & (1 << 24)))




SHELL_MIN_M2 = 25.0


def is_shell_piece(arch) -> bool:
    """A limbo entity this large over the ground (SHELL_MIN_M2) is taken for part of its interior's shell."""
    if not arch:
        return False
    d = [float(b) - float(a) for a, b in zip(arch["bb_min"], arch["bb_max"])]
    return d[0] * d[1] >= SHELL_MIN_M2


def shell_subs(nodes: list, subs: list) -> dict[str, list[int]]:
    """Interior id -> the sub-chunks that draw its shell. The limbo pieces hang from the tree like map entities
    (attach_orphans may give them to a neighbouring family), so they are often not in the sub-chunk of the rooms'
    own units: v_ranch's floor and ceiling are in one whose position box is 50 m away. Written per interior
    into interiors.json ("shell_subs") for Streamer._interior_subs."""
    out: dict[str, set] = {}
    for sb in subs:
        for i in sb.nodes:
            n = nodes[i]
            if n.shell and not n.drop and not n.eset:
                out.setdefault(n.shell, set()).add(sb.id)
    return {k: sorted(v) for k, v in out.items()}


def interior_only_entity(flags: int) -> bool:
    """Env round 29 (pack v12, step 1 r29 Forum Drive): MLO entities with flag bits 29 + 24 (and neither 25 nor 27)
    are drawn by the game only while the camera is inside the interior. They are the parts made for the view from
    inside: v_franklins' v_57_frkbedframe (the bedroom window, with os_v_fa_outside, a painted card of the street
    standing outside the window, which read from Forum Drive as an olive blotch with holes), v_57_franklin_int (the
    shell: its light door / window frames poke through the exterior walls as white frames and a white post), the
    French doors and hall door, lamps, chairs. Round 25 restored them (904 entities, 39 MLOs) into the room units,
    which the streamer also shows from outside through the exterior portals."""
    return bool(flags & (1 << 29)) and bool(flags & (1 << 24)) and not flags & ((1 << 25) | (1 << 27))


def inside_key(iid: str, room: int) -> str:
    """Stream-unit key of an interior-only entity ("@<interior id>:<room>^", room 0 for limbo): loaded near the
    interior like its rooms, shown only while the camera is inside one of the interior's rooms."""
    return f"@{iid}:{room}^"


def interior_entity_key(iid: str, room: int, flags: int) -> str:
    """The stream-unit key of an interior-only MLO entity (interior_only_entity), limbo (room 0) included:
    env round 33 keeps the limbo ones (v_franklins' shell v_57_franklin_int) in "@<iid>:0^", shown from inside
    any of the interior's rooms. "" for an entity that is not interior-only (room / sub-chunk units)."""
    return inside_key(iid, room) if interior_only_entity(flags) else ""


def reflection_only_entity(flags: int, interior: bool) -> bool:
    """Env pack row (env round 23, Franklin's hall): whether gather() drops a
    placement as reflection-only. Map placements keep build_scene's rule (any of
    bits 25 / 27 / 29). Interior entities take interior_reflection_only, the rule
    interior_entities already filters with: bit 29 with bit 24 is a normal
    entity. gather() applied the map rule to interior records too, so every MLO
    entity with bits 29 + 24 vanished: v_franklins' glazed French doors
    (v_ilev_fa_dinedoor, 0x21180002), its hall door (v_ilev_fa_roomdoor), its
    shell v_57_franklin_int (the hall skylight, 0x21180000), chairs, lamps,
    bathroom props; the mirror proxies (0x20580000: bit 29 without 24) stay out."""
    import build_scene as bs
    if interior:
        return interior_reflection_only(flags)
    return bool(flags & bs.ONLY_REFLECTIONS)


_TINT_AC = None


def _ymap_tints(job: list) -> dict:
    """Worker: {ymap index: {entity index: tintValue}} (non-zero rows only)."""
    global _TINT_AC
    from gta5.assets import ArchiveCache
    from gta5.ymap import parse_ymap
    if _TINT_AC is None:
        _TINT_AC = ArchiveCache()
    out = {}
    for yi, loc in job:
        try:
            y = parse_ymap(_TINT_AC.read(tuple(loc)))
            out[yi] = {i: int(e.tint_value) for i, e in enumerate(y.entities) if e.tint_value}
        except Exception:  # noqa: BLE001
            out[yi] = {}
    return out


def entity_tints(ms, yis: list, jobs: int = 8, log=print) -> dict[int, dict[int, int]]:
    """Row 21 (step 1 round 9 finding): the tint palette row of each placement
    is its CEntityDef.tintValue (CodeWalker: v = (tintValue + 0.5) / palette
    height), which the entity index (gta5_ymap_entities.npy, shared by every
    builder) does not keep. Read from the ymaps ``yis`` and cached by ymap in
    _tools/cache/quest_entity_tints.json (rebuilt when the entity index
    changes). -> {ymap index: {entity index: row}}, non-zero rows only."""
    from gta5 import mapindex
    from gta5.paths import cache_dir
    cp = cache_dir() / "quest_entity_tints.json"
    stamp = mapindex.index_paths()[1].stat().st_mtime if mapindex.index_paths()[1].is_file() else 0.0
    doc = json.loads(cp.read_text()) if cp.is_file() else {}
    if doc.get("stamp") != stamp or doc.get("version") != 1:
        doc = {"version": 1, "stamp": stamp, "ymaps": {}}
    have: dict = doc["ymaps"]
    need = [yi for yi in yis if str(yi) not in have]
    if need:
        t0 = time.time()
        jobl = [(yi, ms.ymaps[yi]["loc"]) for yi in need]
        parts = [jobl[i:i + 64] for i in range(0, len(jobl), 64)]
        with ProcessPoolExecutor(max_workers=max(1, jobs)) as ex:
            for res in ex.map(_ymap_tints, parts):
                for yi, d in res.items():
                    have[str(yi)] = {str(i): t for i, t in d.items()}
        tmp = cp.with_suffix(".tmp")
        tmp.write_text(json.dumps(doc))
        tmp.replace(cp)
        log(f"entity tints: {len(need)} ymaps read ({time.time() - t0:.0f}s)")
    want = set(yis)
    return {int(k): {int(i): int(t) for i, t in v.items()} for k, v in have.items() if int(k) in want}


def gather(ms, cfg: Config, log=print) -> list[Node]:
    import build_scene as bs

    if cfg.only_ymaps:
        act = list(cfg.only_ymaps)   # the Online map extras (online_extras.configure)
    elif cfg.yankton:
        act = [i for i in ms.active if yankton_ymap(ms.ymaps[i]["name"])]
    else:
        # the island: the active map without script IPLs (and never the prologue's)
        act = [i for i in ms.active
               if not ((ms.ymaps[i]["flags"] & 1) and ms.ymaps[i]["name"] not in bs.STORY_IPLS)
               and not ms.ymaps[i]["name"].startswith(YANKTON_PREFIXES)]
    FR = cfg.far_rect
    fx0, fy0 = min(cfg.rect[0], FR[0]) - 500, min(cfg.rect[1], FR[1]) - 500
    fx1, fy1 = max(cfg.rect[2], FR[2]) + 500, max(cfg.rect[3], FR[3]) + 500
    by_key: dict[tuple[int, int], Node] = {}
    nodes: list[Node] = []
    comps = bs.composite_types(ms)
    tf_cache: dict[int, int | None] = {}
    # story-state map layers (story_layers.py, user OK 2026-10-29): the island keeps their placements in its tree
    # (the cells, sub-chunks and unit ids stay as they were) but draws none of them (story_cut); the story pack
    # draws them, each layer in a cell tree of its own (Node.part). QC_STORY_LAYERS=0: the old bake.
    import story_layers as sl
    story_members = set() if (cfg.only_ymaps or cfg.yankton) else sl.layer_members()
    story_parts = sl.PARTS if cfg.story_layers else {}
    ymap_names: dict[int, str] = {}

    def ymap_name(yi: int) -> str:
        if yi not in ymap_names:
            ymap_names[yi] = str(ms.ymaps[yi]["name"]).lower()
        return ymap_names[yi]

    def lod_dist_of(e) -> float:
        d = float(e["lod_dist"])
        if d <= 0:
            a = ms.idx.archetypes.get(int(e["archetype"]))
            d = float(a["lod_dist"]) if a else 100.0
        return d * cfg.lod_scale

    def add(yi: int, k: int, e, lvl: int) -> Node:
        n = Node(id=len(nodes), level=lvl, lod_level=int(e["lod_level"]), pos=e["pos"].astype(np.float64),
                 arch=int(e["archetype"]), xf=bs.godot_transform(e), lod_dist=lod_dist_of(e),
                 num_children=int(e["num_children"]), yi=yi, ei=int(e["index"]) if yi >= 0 else -1,
                 child_lod_dist=float(e["child_lod_dist"]))
        fl = int(e["flags"])
        if reflection_only_entity(fl, interior=yi < 0):
            n.drop = True
        n.shadow = 2 if fl & bs.FLAG_ONLY_RENDER_IN_SHADOWS else (1 if fl & bs.FLAG_DONT_RENDER_IN_SHADOWS else 0)
        if n.shadow == 2:
            n.drop = True  # shadow-only casters: the Quest shadows come from the visible meshes
        if yi >= 0 and story_members and ymap_name(yi) in story_members:
            n.drop = True
            n.story_cut = True
        if yi >= 0 and story_parts:
            n.part = story_parts.get(ymap_name(yi), "")
        if yi >= 0 and bs.optional_skipped(e, ms.idx.archetypes.get(n.arch)):
            # queue row 34 (step 1 round 14): a priority-3 fragment without
            # archetype flag bit 27 is never created (map placements, as
            # optional_preview.py; interior entities keep theirs)
            n.drop = True
            n.optional_cut = True
        h = n.arch
        if h not in tf_cache:
            tf_cache[h] = ms.time_flags(h)
        tfl = tf_cache[h]
        if tfl is not None and tfl and (tfl & 0xFFFFFF) != 0xFFFFFF:
            # time archetypes (night-only lit-window overlays, ground / wall
            # light sources, day-only variants) go into their own units, shown
            # by the streamer at the hours of their mask
            n.hours = tfl & 0xFFFFFF
        nodes.append(n)
        by_key[(yi, k)] = n
        return n

    pending_parent: list[tuple[Node, tuple[int, int]]] = []
    composite_hits: list[Node] = []
    mlo_kids: dict[tuple[int, int], int] = {}   # LOD parent (ymap, index) -> built MLO instances under it
    for yi in act:
        y = ms.ymaps[yi]
        if y["n_entities"] == 0:
            continue
        if y["emax"][0] < fx0 or y["emin"][0] > fx1 or y["emax"][1] < fy0 or y["emin"][1] > fy1:
            continue
        ents = ms.entities(yi)
        lvl = np.array([LEVEL_OF.get(int(v), 0) for v in ents["lod_level"]])
        marg = np.array([0.0 if v == 0 else cfg.margins.get(v, 0.0) for v in lvl])
        marg[lvl == 0] += cfg.margins[0]
        px, py = ents["pos"][:, 0], ents["pos"][:, 1]
        near = (px >= cfg.rect[0] - marg) & (px <= cfg.rect[2] + marg) & (py >= cfg.rect[1] - marg) & (py <= cfg.rect[3] + marg)
        isl = (px >= FR[0]) & (px <= FR[2]) & (py >= FR[1]) & (py <= FR[3])
        sel = np.where(lvl >= 3, isl, near) & (ents["mlo"] == 0)
        idx = np.nonzero(sel)[0]
        mlo_idx = np.nonzero(near & (ents["mlo"] != 0))[0] if cfg.interiors else []
        if not len(idx) and not len(mlo_idx):
            continue
        ph = y["parent"]
        pyi = ms.by_hash.get(ph) if ph else None
        pents = ms.entities(pyi) if pyi is not None else None
        # env round 34: an MLO instance the pack builds is its LOD parent's HD child (mlo_handover)
        for k in mlo_idx:
            par = bs.parent_of(ents, int(k), yi, pents, pyi)
            if par is not None and mlo_built(cfg, int(ents[k]["archetype"]), y):
                mlo_kids[par] = mlo_kids.get(par, 0) + 1
        for k in idx:
            e = ents[k]
            n = add(yi, int(k), e, int(lvl[k]))
            par = bs.parent_of(ents, int(k), yi, pents, pyi)
            if par is not None:
                pending_parent.append((n, par))
            if n.arch in comps and n.arch not in ms.idx.archetypes:
                composite_hits.append(n)
    if composite_hits and (story_members or cfg.story_layers):
        # a composite whose start ymap is a story layer: that layer draws it, not its placement's expansion below
        every = story_members or sl.layer_members()
        names_by_hash = {int(ms.ymaps[i].get("hash", 0)): str(ms.ymaps[i]["name"]).lower() for i in ms.active}
        skip = [n for n in composite_hits if cfg.story_layers
                or names_by_hash.get(int(comps[n.arch]["start_imap"]), "") in every]
        if skip:
            log(f"story layers: {len(skip)} composite placements not expanded (their start ymap is a layer)")
            ids = {n.id for n in skip}
            composite_hits = [n for n in composite_hits if n.id not in ids]
            for n in skip:
                n.drop = True

    # interiors (cfg.interiors): every placed instance's entities become HD
    # nodes in world space (the instance transform applied, as interiors.py)
    # ymaps streamed only at some hours / weathers (CMapDataGroup): their HD
    # entities become switchable units ("%<ymap>"), toggled by the runtime
    from gta5.hashes import joaat as _joaat
    mg = map_groups() if cfg.map_groups else {}
    used_groups: dict = {}
    if mg:
        for n in nodes:
            if n.level != 0 or n.eset or n.drop or n.yi < 0:
                continue
            ym = ms.ymaps[n.yi]["name"].lower()
            g = mg.get(ym) or mg.get(f"{_joaat(ym):08x}")
            if g:
                n.eset = group_key(ym)
                used_groups[ym] = g
        log(f"clock / weather ymap groups: {len(used_groups)} of {len(mg)} in the pack, "
            f"{sum(1 for n in nodes if n.eset.startswith('%'))} entities")
    MAP_GROUPS_USED.clear()
    MAP_GROUPS_USED.update(used_groups)
    seen_names: dict = {}
    nroom = 0
    nview = 0
    story_of = interior_story(cfg)
    ncut = 0
    for ii, (h, ipos, Ri, _yn) in enumerate(interior_instances(ms, cfg)):
        iname = ms.idx.names.get(h, f"0x{h:08x}").lower()
        iid = interior_id(cfg, iname, seen_names.get(iname, 0))   # as interior_index's ids
        seen_names[iname] = seen_names.get(iname, 0) + 1
        # story-state interiors: the island keeps a layer member's interior as story_cut, the story pack builds it
        # in its layer's tree (every node of it below, entity sets included, is marked after the loop)
        i_cut, i_part = story_of(_yn)
        i_first = len(nodes)
        rinfo = mlo_rooms(ms, h) if cfg.interior_rooms else {"room_of": {}}
        rows = interior_entities(ms, h, ipos, Ri, with_index=True)
        mkids = ms.mlo_entities(h)
        for k, (ki, rec) in enumerate(rows):
            n = add(-1000 - ii, k, rec, 0)
            n.tint = int(getattr(mkids[ki], "tint_value", 0) or 0)
            # per-room streaming: an entity of a room (not limbo, the exterior
            # part) goes into that room's own units, shown while the room is
            # visible; limbo entities stay in the merged sub-chunk meshes
            room = rinfo["room_of"].get(ki, 0)
            if room == 0 and is_shell_piece(ms.idx.archetypes.get(int(rec["archetype"]))):
                n.shell = iid
            if interior_only_entity(int(rec["flags"])):
                # env round 29: an entity the map rule would drop as reflection-only (bits 29 + 24) is drawn
                # only from inside its interior (inside_key; Streamer.update_rooms). Env round 33: limbo ones
                # too (":0^"), no longer dropped (round 30): v_franklins' v_57_franklin_int is the house's only
                # shell (walls, floors, ceiling and the hall skylight; the MLO's other entities are props,
                # decals and the *normal / *shad overlays), so pack v14's hall had no skylight, dark walls and
                # floating dirt decals (critic env r33a pair 07); in the v12 limbo sub-chunk it was drawn
                # without the interior's lights (no ROOM_LAYER: "cream, unshaded"), which an inside unit has
                n.eset = interior_entity_key(iid, room, int(rec["flags"]))
                nroom += 1
            elif room > 0:
                n.eset = room_key(iid, room)
                # a view backdrop (v_psycheoffice's v_65_main_ext1-3: 400-660 m
                # low-detail meshes of Vespucci and Del Perro for its windows,
                # 290-600 m from the instance): shown only from inside its room
                if float(np.linalg.norm(rec["pos"] - ipos)) > INTERIOR_VIEW_M:
                    n.eset += "!"
                    nview += 1
                nroom += 1
        # entity sets (story states: csr_beforeMission ...): units of their own
        nset = 0
        for si, (sname, sents) in enumerate(ms.mlo_entity_sets(h)):
            key = f"{iname}:{entity_set_hash(sname):08x}"
            for k, (ki, rec) in enumerate(interior_entities(ms, h, ipos, Ri, sents, with_index=True)):
                n = add(-2000 - ii * 64 - si, k, rec, 0)
                n.eset = key
                n.tint = int(getattr(sents[ki], "tint_value", 0) or 0)
                nset += 1
        for n in nodes[i_first:]:
            if i_cut:
                n.drop = True
                n.story_cut = True
            n.part = i_part
        ncut += i_cut
        log(f"interior {iname} @ {[round(float(x), 2) for x in ipos]}: {len(rows)} entities, "
            f"{len(ms.mlo_entity_sets(h))} entity sets ({nset} entities)"
            + (" (a story layer's: drawn by the story pack)" if i_cut else (f" (story layer {i_part})" if i_part else "")))
    if ncut:
        log(f"story layers: {ncut} interior placements kept in the tree, drawn by the story pack")

    if cfg.interiors:
        log(f"interior room entities (per-room units): {nroom}, of which view backdrops (inside only): {nview}")
    if INTERIOR_UNRESOLVED:
        log(f"interior entities without an archetype (destruction composites, drawn nothing): "
            f"{sorted(INTERIOR_UNRESOLVED)}")

    # entities story cutscenes hide: HD nodes of their own (a "set" unit
    # each, shown by default), so QuestWorld.hide_map_entity can switch them
    hidden = cutscene_hidden()
    nh = 0
    if hidden:
        for n in nodes:
            if n.level != 0 or (n.eset and not n.eset.startswith("@")) or n.drop or n.arch not in hidden:
                continue
            if any(float(np.abs(n.pos - q).max()) < 0.05 for q in hidden[n.arch]):
                n.eset = hide_key(n.arch, n.pos)
                nh += 1
        log(f"cutscene-hidden entities: {nh} placements kept as separate units "
            f"({sum(len(v) for v in hidden.values())} listed)")

    # parents (only links to nodes in the pack's area survive)
    for n, par in pending_parent:
        p = by_key.get(par)
        if p is not None and p.level > n.level:
            n.parent = p.id
            p.kids.append(n.id)
        elif p is None:
            # parent outside every area: remember its position for the HD key
            pe = ms.entities(par[0])[par[1]]
            if n.level == 0 and cfg.story_layers:
                n.parent = -1  # a story layer's HD placement under a base LOD entity: a root of its layer
            elif n.level == 0:
                n.key_pos = (float(pe["pos"][0]), float(pe["pos"][1]))
                n.parent = -2  # has a parent that is not in the pack: never shown
    # rayfire composites: their start-state ymap's HD entities, as roots
    for n in composite_hits:
        n.drop = True
        syi = ms.by_hash.get(comps[n.arch]["start_imap"])
        if syi is None:
            continue
        ents = ms.entities(syi)
        for k, e in enumerate(ents):
            if LEVEL_OF.get(int(e["lod_level"]), 0) != 0:
                continue
            add(syi, k, e, 0)

    # row 21: the entities' own tint palette rows (CEntityDef.tintValue)
    if cfg.entity_tints:
        tints = entity_tints(ms, sorted({n.yi for n in nodes if n.yi >= 0}), log=log)
        nt = 0
        for n in nodes:
            if n.yi >= 0:
                n.tint = tints.get(n.yi, {}).get(n.ei, 0)
                nt += n.tint != 0
        log(f"entity tint rows (tintValue): {nt} placements with a non-zero row")

    # area flags
    for n in nodes:
        if n.level == 0:
            if n.parent >= 0:
                p = nodes[n.parent]
                n.key_pos = (float(p.pos[0]), float(p.pos[1]))
            elif n.parent == -1:
                n.key_pos = (float(n.pos[0]), float(n.pos[1]))
            n.area = n.parent != -2 and cfg.in_area(0, *n.key_pos)
        else:
            n.key_pos = (float(n.pos[0]), float(n.pos[1]))
            n.area = cfg.in_area(n.level, *n.key_pos)
    # openable: every child of the entity is in the pack
    # env round 34: MLO instances count as children (mlo_handover; mlo_kids is keyed as by_key)
    nmlo = {by_key[k].id: v for k, v in mlo_kids.items() if k in by_key}
    if nmlo:
        log(f"LOD entities handing over to MLO instances: {len(nmlo)}")
    for n in nodes:
        if n.level == 0:
            continue
        n.openable = mlo_handover(n.num_children, len(n.kids), nmlo.get(n.id, 0),
                                  all(nodes[c].area for c in n.kids))
    # inclusion, top-down
    order = sorted(nodes, key=lambda n: -n.level)
    for n in order:
        if not n.area:
            continue
        if n.parent >= 0:
            p = nodes[n.parent]
            if p.area:
                n.included = p.included and p.openable
            else:
                n.parent = -1  # parent not in the pack: a root here
                n.included = True
        else:
            n.included = n.parent != -2
    inc = [n for n in nodes if n.included]
    by_level = {}
    for n in inc:
        by_level[n.level] = by_level.get(n.level, 0) + 1
    STORY_CUT[0] = sum(1 for n in inc if n.story_cut)
    if story_members:
        log(f"story layers: {STORY_CUT[0]} placements of {len(story_members)} layer ymaps kept in the tree, drawn by "
            f"the story pack")
    log(f"entities: {len(nodes)} considered, {len(inc)} in the pack, by level {dict(sorted(by_level.items()))}, "
        f"drawing nothing (time/reflection/shadow-only/composite/optional) {sum(1 for n in inc if n.drop)}, "
        f"of which optional priority-3 fragments (row 34) {sum(1 for n in inc if n.optional_cut)}")
    return nodes


# ---------------------------------------------------------------------------
# 2. cells


@dataclass
class Cell:
    id: int
    level: int
    key: tuple
    parent: int
    grid: tuple
    openable: bool
    nodes: list = field(default_factory=list)      # level-L entity ids (own meshes)
    children: list = field(default_factory=list)   # cell ids (level L-1)
    subs: list = field(default_factory=list)       # sub-chunk ids (level 1 only)
    self_unit: str | None = None
    aabb: list | None = None
    timed: list = field(default_factory=list)      # [[unit id, hour mask]] (time archetypes)
    open_r: float = 0.0                            # level 2: open radius from its LOD entities (level2_open_radius); level 4: top_open_radius
    part: str = ""                                 # story-state layer whose tree it is in ("" = the region's)


def group_sets(nodes: list, ids: list) -> dict[str, list[int]]:
    """Interior entity-set entities of a sub-chunk grouped by set."""
    out: dict[str, list[int]] = {}
    for nid in ids:
        n = nodes[nid]
        if n.eset and not n.drop:
            out.setdefault(n.eset, []).append(nid)
    return dict(sorted(out.items()))


## Env round 34 (night draws): time-archetype entities are merged into their cell's / sub-chunk's own unit (the
## self unit, the sub-chunk's core) with the index of their hour mask per vertex (CUSTOM1.z = -(TIMED_Z0 + index),
## exact in the halves), collapsed by the map shaders when bit index of gta_timed_on (streamer: mask index on at the
## hour) is 0. Before, each (cell / sub-chunk, mask) was a unit of its own: one more mesh per mask wherever time
## archetypes stand, Legion on fast 166 draws at 12:00 -> 216 at 23:00 (the real lights not involved). The island has
## 30 distinct masks in 2,364 timed units (pack v14): the MAX_TIMED_MASKS most common get an index (gta_timed_on is
## one int), the others keep their own units.
TIMED_MERGE = os.environ.get("QC_TIMED_MERGE", "1") != "0"   # QC_TIMED_MERGE=0: one unit per mask as before
MAX_TIMED_MASKS = 31
TIMED_Z0 = 16


def timed_mask_table(nodes: list) -> list[int]:
    """The hour masks of the pack's time archetypes, most placements first (ties by mask), at most MAX_TIMED_MASKS."""
    count: dict[int, int] = {}
    for n in nodes:
        if n.hours and not n.drop and not n.eset and n.included:
            count[n.hours] = count.get(n.hours, 0) + 1
    return [m for m, _ in sorted(count.items(), key=lambda kv: (-kv[1], kv[0]))][:MAX_TIMED_MASKS]


def timed_on_bits(masks: list[int], hour: int) -> int:
    """gta_timed_on at an hour: bit i set when masks[i] has bit hour (the runtime's streamer.timed_on_bits)."""
    return sum(1 << i for i, m in enumerate(masks) if (m >> (hour % 24)) & 1)


def timed_z(index: int) -> float:
    """CUSTOM1.z of a merged time archetype's vertices."""
    return -float(TIMED_Z0 + index)


def group_timed(nodes: list, ids: list) -> dict[int, list[int]]:
    """Time-archetype entities of a cell / sub-chunk grouped by hour mask
    (one timed unit per mask: 0xF0003F, 0xE0007F ... at Legion Square)."""
    out: dict[int, list[int]] = {}
    for nid in ids:
        n = nodes[nid]
        if n.hours and not n.drop and not n.eset:
            out.setdefault(n.hours, []).append(nid)
    return dict(sorted(out.items()))


@dataclass
class Sub:
    id: int
    cell: int
    grid: tuple
    nodes: list = field(default_factory=list)
    units: list = field(default_factory=list)      # delta unit id per variant
    core: str | None = None                        # entities drawn the same in every variant
    aabb: list | None = None
    timed: list = field(default_factory=list)      # [[unit id, hour mask]] (time archetypes)
    sets: list = field(default_factory=list)       # [[unit id, entity set key]] (interior entity sets)
    pbox: list | None = None                       # variant box: its placements' positions (position_box)
    part: str = ""                                 # story-state layer (its cell's); its collision is that layer's only


def position_box(points: list) -> list | None:
    """Step 1 round 19 (pack): the box (Godot axes) of ``points``: a sub-chunk's
    variant box (manifest sub "pbox"), the positions of the LOD entities of the
    families homed there (``lod_families``), else of its placements. The
    streamer picks the sub-chunk's HD variant by the camera's distance to it (the
    game measures lodDist and childLodDist from the entity's position), so a
    family hands over close to its LOD entity's own distance; every other
    placement is held back by its reach out of the box (``plan``: the distance
    cuts at v - its position's distance to the box, its drawable LOD at v - its
    bounds' reach). The drawn bounds (s_aabb) put a whole sub-chunk at 0 m
    whenever a large piece (terrain, road) is under the camera, which kept
    Sandy's sign family (childLodDist 50, 86 m) HD."""
    if not points:
        return None
    a = np.asarray(points, np.float64)
    return [a.min(0).tolist(), a.max(0).tolist()]


def box_reach(lo, hi, box: list | None) -> float:
    """How far the box [lo, hi] reaches out of ``box`` (the largest distance of
    any of its points to ``box``; 0 inside). A camera d m from ``box`` is at
    least d - reach from [lo, hi] (triangle inequality): ``plan`` picks an
    entity's drawable LOD at the variant distance minus its reach, so a large
    piece that extends past the position box (a road under the camera) keeps the
    detail its own distance calls for."""
    if box is None:
        return float("inf")
    lo, hi = np.asarray(lo, np.float64), np.asarray(hi, np.float64)
    blo, bhi = np.asarray(box[0], np.float64), np.asarray(box[1], np.float64)
    out = np.maximum(np.maximum(blo - lo, hi - bhi), 0.0)   # per axis, the farther corner's excess
    return float(np.linalg.norm(out))


def hd_dropped(n: Node, v: float, arch: dict | None) -> bool:
    """Step 1 round 17: whether the HD variant at distance ``v`` leaves the
    placement out. An orphan (no LOD parent) is drawn to lodDist x
    ORPHAN_LOD_SCALE; a parented one to its lodDist within the HD_SMALL_FROM
    variant, and past it until its cell hands over. Step 1 round 19: round
    17's "small parented placements past their lodDist" cut is gone: the game
    draws the LOD parent there (Sandy's sign, Legion's fire escapes and
    telegraph pole), which the open cell does not; the per-LOD-entity switch
    (``lod_switched``, PACK_REBUILD_QUEUE) is what replaces such children."""
    import build_scene as bs
    if n.parent == -1:
        return n.lod_dist * bs.ORPHAN_LOD_SCALE < v
    if n.lod_dist * bs.PARENTED_LOD_SCALE >= v:
        return False
    return v <= HD_SMALL_FROM


def lod_switched(d: float, child_lod_dist: float) -> bool:
    """Step 1 round 19: a LOD entity at distance ``d`` draws its own LOD model
    instead of its children past its childLodDist (CodeWalker's tree walk,
    build_scene.resolve; no PC scale: Legion's dt1_23 LOD 0x8316f021,
    childLodDist 90, is the game's blurred shopfront at 124 m)."""
    return child_lod_dist > 0.0 and d > child_lod_dist


def variant_switched(v: float, child_lod_dist: float) -> bool:
    """Step 1 round 19 (pack): whether the HD variant at distance ``v`` (shown
    from ``v`` m to the sub-chunk's box onwards) draws a family as its LOD
    model: every distance it is shown at is past the childLodDist."""
    return v > 0.0 and child_lod_dist > 0.0 and v >= child_lod_dist


@dataclass
class Family:
    """A LOD entity whose HD children hand over to it per variant (``lod_families``)."""
    lod: int                 # the LOD entity's node id
    child_lod_dist: float
    home: int                # the sub-chunk that holds the whole family
    kids: list               # HD children switched with it (node ids, all in ``home``)
    moved: int = 0           # of them, moved in from other sub-chunks of the cell
    attached: list = field(default_factory=list)   # orphans drawn with the family (``attach_orphans``)


def _shaders(info: dict | None) -> list:
    return [str(x) for x in (info or {}).get("shaders", [])]


ATTACH_MARGIN = 1.0   # m: an orphan whose bounds come this close to a family child's is part of the structure


def attach_orphans(fams: dict, nodes: list, subs: list, info: dict, aabb_of, log=print) -> int:
    """Post step 1 round 26 (headset drive + reference bar/reference/zancudo_tower_150 / 220 / 290):
    orphan HD pieces of a structure whose main piece is a family child (Fort Zancudo's water tower:
    the cab cs3_07_wtowermain01 child of LOD 0x762c02bc, childLodDist 299; the legs
    cs3_07_wtowermain02, lodDist 90, and the platforms cs3_07_wtower01-03, lodDist 60, orphans) stay
    in the game until the family hands over: at 220 m the reference draws the legs. Orphans of the
    family's level-1 cell whose bounds touch a child's (ATTACH_MARGIN) join the family: moved to its
    home, never cut by their own lodDist (``hd_dropped``), switched and faded with the children.
    World-pack round (the Grove Street flyer / dirt decal of perf round 1, Legion's road overlay, traffic light and
    bins on fast / low): an orphan the game draws at least as far as the family's hand-over (lodDist x
    ORPHAN_LOD_SCALE >= childLodDist) is not a piece the hand-over removes: the game keeps drawing it on the LOD
    model, to its own distance. Attaching it hid it at the hand-over, and on the presets with an HD scale under 1
    (fast 0.4, low 0.5) at the variant shown from the family's distant LOD-entity box (sc1_props_flyers12, lodDist
    100, at 39 m: its family's box 56 m away, handed over at 48 m). Those stay in their own sub-chunk now."""
    import build_scene as bs
    sub_of: dict[int, int] = {}
    for s in subs:
        for nid in s.nodes:
            sub_of[nid] = s.id
    boxes: dict[int, tuple] = {}

    def box(nid: int):
        if nid not in boxes:
            b = aabb_of(nodes[nid])
            boxes[nid] = None if b is None else (np.asarray(b[0], float) - ATTACH_MARGIN, np.asarray(b[1], float) + ATTACH_MARGIN)
        return boxes[nid]

    taken: set = set()
    n = 0
    for f in fams.values():
        home = subs[f.home]
        cell_subs = [s for s in subs if s.cell == home.cell]
        kb = [b for b in (box(k) for k in f.kids) if b is not None]
        if not kb:
            continue
        lo = np.min([b[0] for b in kb], 0)
        hi = np.max([b[1] for b in kb], 0)
        for s in cell_subs:
            for nid in list(s.nodes):
                m = nodes[nid]
                if (nid in taken or m.parent != -1 or m.level != 0 or m.drop or m.hours or m.eset
                        or m.arch not in info or any(x.startswith("trees") for x in _shaders(info.get(m.arch)))):
                    continue
                if float(getattr(m, "lod_dist", 0.0)) * bs.ORPHAN_LOD_SCALE >= f.child_lod_dist:
                    continue   # drawn past the hand-over by the game: independent (see above)
                b = box(nid)
                if b is None or np.any(b[0] > hi) or np.any(b[1] < lo):
                    continue
                if not any(np.all(b[0] <= kb_[1]) and np.all(b[1] >= kb_[0]) for kb_ in kb):
                    continue
                taken.add(nid)
                f.attached.append(nid)
                if s.id != f.home:
                    s.nodes.remove(nid)
                    home.nodes.append(nid)
                n += 1
    log(f"orphans attached to LOD families: {n}")
    return n


def lod_families(nodes: list, cells: list, subs: list, info: dict, max_v: float, log=print) -> dict[int, Family]:
    """Step 1 round 19 (PACK_REBUILD_QUEUE): the LOD hand-over per LOD entity.
    The game draws a LOD entity's own model instead of its HD children once the
    camera is past its childLodDist (no PC scale; ``lod_switched``); the pack
    opens a whole level-1 cell (1-35 LOD entities) and drew only HD. Each family
    (LOD entity E of a level-1 cell + its HD children) is gathered into one HD
    sub-chunk of that cell, its *home*, so one variant pick switches the whole
    family together; children in other sub-chunks of the cell move there. The
    home's variant follows the distance to the box of the LOD entities homed
    there (``plan``: position_box), so families are spread over the cell's
    sub-chunks to keep those boxes small: the home is the sub-chunk whose box
    grows least (5 m steps), then the one holding most of the children, then
    the one at E's grid square. ``plan`` then draws, in each variant of the home at
    distance v with ``variant_switched(v, childLodDist)``, E's LOD model in place
    of the children (merged into the variant's delta unit; E's textures join its
    pages). A sub-chunk keeps its grid square, so its collision (YBN by grid) is
    unchanged; its box grows by the moved children.
    As the round-19 preview (lod_switch_preview.py), tree LOD entities (trees_lod*
    models: billboards) do not switch their family and HD trees (trees* shaders)
    are never cut for a family (Del Perro's far palms: the families' LOD models
    hold no crowns). Families that can never switch (childLodDist past ``max_v``,
    or at / past E's own lodDist) are left alone. Returns {E id: Family}."""
    out: dict[int, Family] = {}
    tree_cache: dict[tuple, bool] = {}

    def has_prefix(arch: int, prefix: str) -> bool:
        k = (arch, prefix)
        if k not in tree_cache:
            tree_cache[k] = any(s.startswith(prefix) for s in _shaders(info.get(arch)))
        return tree_cache[k]

    sub_of: dict[int, int] = {}
    for s in subs:
        for nid in s.nodes:
            sub_of[nid] = s.id
    moved = 0
    for c in cells:
        if c.level != 1 or not c.subs:
            continue
        cell_subs = set(c.subs)
        by_grid = {subs[si].grid: si for si in c.subs}
        ebox: dict[int, tuple] = {}   # sub-chunk -> box of the LOD entities homed there (GTA axes)
        for eid in c.nodes:
            e = nodes[eid]
            cld = float(e.child_lod_dist)
            if (e.drop or e.hours or e.eset or e.arch not in info or cld <= 0.0 or cld > max_v
                    or cld >= e.lod_dist or has_prefix(e.arch, "trees_lod")):
                continue
            kids = [k for k in e.kids if nodes[k].level == 0 and nodes[k].included and not nodes[k].drop
                    and not nodes[k].hours and not nodes[k].eset and sub_of.get(k) in cell_subs
                    and not has_prefix(nodes[k].arch, "trees")]
            if not kids:
                continue
            count: dict[int, int] = {}
            for k in kids:
                count[sub_of[k]] = count.get(sub_of[k], 0) + 1
            eg = by_grid.get(grid_of(0, float(e.pos[0]), float(e.pos[1])))

            def growth(si: int) -> float:
                # how much the sub-chunk's box of family LOD entities would grow (5 m steps)
                b = ebox.get(si)
                if b is None:
                    return 0.0
                lo, hi = np.minimum(b[0], e.pos), np.maximum(b[1], e.pos)
                return round((float(np.linalg.norm(hi - lo)) - float(np.linalg.norm(b[1] - b[0]))) / 5.0)

            home = min(c.subs, key=lambda si: (growth(si), -count.get(si, 0), si != eg, si))
            b = ebox.get(home)
            ebox[home] = (e.pos.copy(), e.pos.copy()) if b is None else (np.minimum(b[0], e.pos), np.maximum(b[1], e.pos))
            fam = Family(lod=eid, child_lod_dist=cld, home=home, kids=sorted(kids))
            for k in kids:
                si = sub_of[k]
                if si != home:
                    subs[si].nodes.remove(k)
                    subs[home].nodes.append(k)
                    sub_of[k] = home
                    fam.moved += 1
            moved += fam.moved
            out[eid] = fam
    log(f"LOD families switched per variant: {len(out)} LOD entities, {sum(len(f.kids) for f in out.values())} HD "
        f"children ({moved} moved into their family's sub-chunk)")
    return out


## Step 1 round 20 (PACK_REBUILD_QUEUE): a level-1 LOD entity is drawn to its
## lodDist x this (the PC distance scaling of the reference session, the same
## x1.5 as orphan HD: build_scene.ORPHAN_LOD_SCALE); the level-2 cell above it
## opens (draws its level-1 children instead of the SLOD1) within that radius
LOD1_DRAW_SCALE = 1.5


def level2_open_radius(cells: list, nodes: list) -> None:
    """Step 1 round 20: each level-2 cell's open radius (m, to its box) from its
    level-1 entities, lodDist x LOD1_DRAW_SCALE (the largest of them), instead
    of the streamer's fixed 400 m: Del Perro's far Vespucci palms (trees_lod,
    lodDist 400, 510-570 m from the pier) are drawn by the game to 600 m where
    the fixed radius showed the SLOD1's sparser cards. Written as the manifest
    cell's "r"; the streamer scales it with the preset's level-2 factor."""
    for c in cells:
        if c.level != 2:
            continue
        r = 0.0
        for ch in c.children:
            for nid in cells[ch].nodes:
                n = nodes[nid]
                if not n.drop:
                    r = max(r, float(n.lod_dist) * LOD1_DRAW_SCALE)
        c.open_r = round(r, 1)


## Perf round 1: one level-4 cell per SLOD3 / SLOD4 entity instead of per 2 km
## square (7.8 entities per cell on the island). The game hands each SLOD3 entity
## over to its SLOD2 children on its own; a 2 km cell opened as a whole put the
## SLOD2 children of every SLOD3 in it on screen, 2-3 km out, where the game
## still draws their SLOD3 (island: 148 entities, 30 cells -> 148). Far field
## (levels 2-4, all directions, Low radii): Forum Drive 731 k -> 474 k triangles,
## Grove Street 744 k -> 486 k, Legion 655 k -> 519 k, the freeway 726 k -> 535 k.
## The streamer is unchanged (cells are generic); placeholder cells of parentless
## lower-level entities stay on the 2 km grid.
## OFF by default (QC_TOP_PER_ENTITY=1 turns it on): the cells below are keyed
## under their parent cell, so finer level-4 cells split every level under them
## (test area: 1,623 -> 2,543 cells, 5,966 -> 6,982 units) and the draws rose
## more than the primitives fell (FORMATS.md "Perf round 1").
TOP_PER_ENTITY = os.environ.get("QC_TOP_PER_ENTITY", "0") == "1"


def top_open_radius(cells: list, nodes: list) -> None:
    """Perf round 1: a level-4 cell of one SLOD3 / SLOD4 entity (TOP_PER_ENTITY)
    opens at that entity's childLodDist (the game's hand-over to its SLOD2
    children, island median 2,500 m) instead of the streamer's fixed 1,500 m;
    the streamer scales it as the preset scales level 4 (manifest "r")."""
    for c in cells:
        if c.level != TOP or len(c.nodes) != 1:
            continue
        cl = float(nodes[c.nodes[0]].child_lod_dist)
        if cl > 0.0:
            c.open_r = round(cl, 1)


def build_cells(nodes: list[Node], top_per_entity: bool | None = None) -> tuple[list[Cell], list[Sub]]:
    if top_per_entity is None:
        top_per_entity = TOP_PER_ENTITY
    cells: list[Cell] = []
    by_key: dict[tuple, Cell] = {}
    subs: list[Sub] = []
    sub_by_key: dict[tuple, Sub] = {}

    def cell(level: int, parent_key, grid, openable: bool) -> Cell:
        key = (parent_key, level, grid, openable)
        c = by_key.get(key)
        if c is None:
            # (a story layer's tree hangs from its root key ("part", name): no cell of its own)
            pc = by_key[parent_key] if parent_key is not None and parent_key[0] != "part" else None
            c = Cell(id=len(cells), level=level, key=key, parent=pc.id if pc else -1, grid=grid, openable=openable,
                     part=parent_key[1] if parent_key is not None and parent_key[0] == "part" else (pc.part if pc else ""))
            cells.append(c)
            by_key[key] = c
            if pc is not None:
                pc.children.append(c.id)
        return c

    def chain(from_key, from_level: int, to_level: int, x: float, y: float):
        """Placeholder cells from below ``from_level`` down to ``to_level`` at (x, y)."""
        k = from_key
        for lv in range(from_level - 1, to_level - 1, -1):
            k = cell(lv, k, grid_of(lv, x, y), True).key
        return k

    memo: dict[int, tuple] = {}

    def root(n: Node):
        """The tree a root node hangs from: the region's (None), or its story layer's own (story_layers.PARTS)."""
        return ("part", n.part) if n.part else None

    def node_cell(n: Node) -> tuple:
        if n.id in memo:
            return memo[n.id]
        x, y = n.key_pos
        if n.parent >= 0:
            p = nodes[n.parent]
            pk = node_cell(p)
            pl = p.level
        else:
            pk, pl = root(n), TOP + 1
        pk = chain(pk, pl, n.level + 1, x, y)
        g = ("e", n.id) if top_per_entity and n.level == TOP else grid_of(n.level, x, y)
        c = cell(n.level, pk, g, n.openable)
        memo[n.id] = c.key
        return c.key

    for n in sorted((n for n in nodes if n.included and n.level >= 1), key=lambda n: -n.level):
        k = node_cell(n)
        by_key[k].nodes.append(n.id)
    for n in nodes:
        if not n.included or n.level != 0:
            continue
        x, y = n.key_pos
        if n.parent >= 0:
            p = nodes[n.parent]
            pk = node_cell(p)
            pk = chain(pk, p.level, 1, x, y) if p.level > 1 else pk
        else:
            pk = chain(root(n), TOP + 1, 1, x, y)
        c1 = by_key[pk]
        g = grid_of(0, float(n.pos[0]), float(n.pos[1]))
        sk = (pk, g)
        s = sub_by_key.get(sk)
        if s is None:
            s = Sub(id=len(subs), cell=c1.id, grid=g, part=c1.part)
            subs.append(s)
            sub_by_key[sk] = s
            c1.subs.append(s.id)
        s.nodes.append(n.id)
    return cells, subs


# ---------------------------------------------------------------------------
# archetype data (glb exported by build_scene's exporter, cached)


def load_arch_info(names: dict[int, str]) -> dict[int, dict]:
    out = {}
    for h, n in names.items():
        p = MODEL_DIR / f"{n}.json"
        if p.is_file():
            try:
                out[h] = json.loads(p.read_text())
            except Exception:  # noqa: BLE001
                pass
    return out


def pick_lod(info: dict, dist: float) -> str | None:
    """The drawable LOD the game draws at ``dist`` (gta_world._pick_lod)."""
    lods = []
    for l in info.get("lods", {}):
        b = l.split(":")[0]
        if b not in lods:
            lods.append(b)
    if not lods:
        return None
    dists = info.get("lod_dists") or []
    want = "high"
    if len(dists) >= 4:
        want = "vlow"
        for i in range(4):
            if dist <= float(dists[i]):
                want = LOD_NAMES[i]
                break
    wi = LOD_NAMES.index(want)
    for j in range(wi, -1, -1):
        if LOD_NAMES[j] in lods:
            return LOD_NAMES[j]
    for j in range(wi, 4):
        if LOD_NAMES[j] in lods:
            return LOD_NAMES[j]
    return None


def entity_aabb(xf: list, bmin, bmax) -> tuple[np.ndarray, np.ndarray]:
    """World AABB (Godot axes) of a GTA-space box placed by a Godot transform."""
    B = np.array([xf[0:3], xf[3:6], xf[6:9]], dtype=np.float64)  # rows = basis columns
    o = np.array(xf[9:12], dtype=np.float64)
    corners = np.array([[x, y, z] for x in (bmin[0], bmax[0]) for y in (bmin[1], bmax[1]) for z in (bmin[2], bmax[2])])
    g = np.stack([corners[:, 0], corners[:, 2], -corners[:, 1]], 1)  # GTA model -> Godot model axes
    w = g @ B + o
    return w.min(0), w.max(0)


# ---------------------------------------------------------------------------
# DDS -> RGBA (textures written by worldexport.texture_to_dds)


_DDS_FMT = {b"DXT1": "DXT1", b"DXT3": "DXT3", b"DXT5": "DXT5", b"ATI1": "ATI1", b"ATI2": "ATI2"}


def dds_levels(data: bytes) -> tuple[int, int, int, int]:
    """-> (gta format code, width, height, data offset)."""
    from gta5.ytd import _fourcc
    if data[:4] != b"DDS ":
        raise ValueError("not a DDS file")
    h, w = struct.unpack_from("<II", data, 12)
    pf_flags = struct.unpack_from("<I", data, 80)[0]
    fcc = data[84:88]
    off = 128
    if pf_flags & 0x4:
        if fcc == b"DX10":
            dxgi = struct.unpack_from("<I", data, 128)[0]
            off += 20
            fmt = _fourcc("BC7 ") if dxgi == 98 else _fourcc("BC6H")
        else:
            fmt = _fourcc(_DDS_FMT[fcc])
    else:
        fmt = 32  # RGBA8 (A8B8G8R8)
    return fmt, w, h, off


def dds_rgba(path: Path, want: int | None, smallest: bool = False) -> np.ndarray | None:
    """Decodes the mip level closest to ``want`` (not smaller unless the
    texture is) -> RGBA (h, w, 4). ``smallest``: the last stored level."""
    from gta5.ytd import decode_level, level_size
    try:
        data = path.read_bytes()
        fmt, w, h, off = dds_levels(data)
    except Exception:  # noqa: BLE001
        return None
    level = 0
    lw, lh = w, h
    while True:
        nw, nh = max(1, lw >> 1), max(1, lh >> 1)
        if (smallest and (nw >= 4 and nh >= 4) and (lw > 4 or lh > 4)) or                 (not smallest and want is not None and min(nw, nh) >= want):
            off += level_size(fmt, lw, lh)
            lw, lh = nw, nh
            level += 1
            if off >= len(data):
                return None
            continue
        break
    try:
        return decode_level(fmt, data[off: off + level_size(fmt, lw, lh)], lw, lh)
    except Exception:  # noqa: BLE001
        return None


# ---------------------------------------------------------------------------
# 4. merging (worker side)


def _p(params: dict, name: str, i: int, default: float) -> float:
    v = params.get(name)
    if isinstance(v, list) and len(v) > i:
        return float(v[i])
    return default


# decal_normal_only / decal_amb_only only change the normal / ambient of what is below
# them (their texture is a normal map or an AO mask): never drawn as colour.
# Step 1 round 17: spec_decal / decal_spec_only change only the specular of what
# is below (CodeWalker BasicShader gives them their own decal mode, 4, beside
# decal_normal_only / mirror_decal / reflect_decal's 3; the Quest path draws no
# per-pixel specular map, so they draw nothing): Paleto's window fly-screens
# (cs1_04_apt_decals, spec_decal rnbj_aprtscreen_0001) drew as a pale grid
## Row 25 (step 2 round 10): mirror_decal is a planar reflection (v_57_mirrorfloor:
## its DiffuseSampler is the floor's normal map, drawn as a lavender blend over
## Franklin's dining-room floor); the reflection is beyond the Quest budget.
## Row 15: trees_shadow_proxy is no longer skipped (SHADOW surfaces); row 26:
## decal_amb_only is drawn as an ambient multiply where it names its mask.
SKIP_SHADERS = ("cable", "decal_shadow_only", "decal_normal_only", "spec_decal", "decal_spec_only", "reflect_decal",
                "mirror_decal")


## Row 51 (step 2 round 17, step 1 round 19): decals the game draws as a multiply
## (wall x texture: Forum's sc1_11_plasterpeel on sc1_11_det_000, Paleto's
## im_wall_plaster34 show faint dark cracks where our alpha blend drew pale
## patches). The shader list is inferred from those two frames (CodeWalker's
## BasicShader has no multiply mode).
MULTIPLY_DECAL_SHADERS = ("normal_decal_tnt", "normal_spec_decal")
## Narrowed by diffuse name (the row's fallback): on the exported map these two
## shaders carry 722 diffuse textures, mostly road markings, drains, litter,
## road damage and hedges (white paint and light litter would vanish under a
## multiply) and signs / logos (Paleto's im_cs1_04_sign_01, a gas station sign,
## dc_bh1_16_logos_*). The plaster / peel overlays are 14 textures (im_wall_plaster
## 33 / 34 / 41, dc_wall_plaster51_alt_det, cm_wall_plaster_det, ah_plasterdamage,
## sc1_11_plasterpeel, the ranch's plaster decals); Sandy's salvation*paint (a
## painted plaster, green) stays a blend. None: every decal of the shaders.
MULTIPLY_DECAL_NAMES: tuple | None = ("plaster", "peel")
MULTIPLY_DECAL_EXCLUDE = ("paint",)


## step 1 round 29: the label of gta5.clothsim.SWAY_PARAM in the exported material params
CLOTH_SWAY_KEY = "0x0CD86304"   # joaat("qc_cloth_sway")


def multiply_decal(sh: str, diffuse: str | None) -> bool:
    if sh not in MULTIPLY_DECAL_SHADERS:
        return False
    if MULTIPLY_DECAL_NAMES is None:
        return True
    d = (diffuse or "").lower()
    return any(k in d for k in MULTIPLY_DECAL_NAMES) and not any(k in d for k in MULTIPLY_DECAL_EXCLUDE)


def _pv(params: dict, names: tuple) -> list | None:
    """A shader parameter by name or joaat hex ("0x3E95FA90"), any case."""
    low = {k.lower(): v for k, v in params.items()}
    for nm in names:
        v = low.get(nm.lower())
        if isinstance(v, list) and v:
            return [float(x) for x in v]
    return None


## Rows 24 / 26: derived texture layers. A texture key "<name>|a=<r>,<g>,<b>,<a>"
## is the texture as white with alpha = its channels weighted by the four values
## (decal_dirt: DirtDecalMask picks the channel); "<name>|l=..." is grey = the
## weighted channels with alpha 255 (decal_amb_only: AmbientDecalMask). Each is
## a layer of its own in the pages (write_page applies it to the game's texels).
DIRT_MASK = ("DirtDecalMask", "0x3E95FA90")
AMB_MASK = ("AmbientDecalMask", "0xDBB6BF5B")
## World-pack sign text (distance_map): "<name>|d=<r>,<g>,<b>,<centre>" is the text colour (linear, as the shader
## parameter; stored sRGB) with alpha = (field - centre) x DIST_MAP_SHARPNESS + 0.5 of the distance map's red
## channel: the glyph edge (distMapCenterVal, 0.5 by default) at alpha 0.5, a ~2-texel ramp across it (the font's
## strokes peak ~0.59: vehicles round 14), drawn by the blend decal path as before. 0xB3A79C9A is the only parameter
## the world's distance_map materials carry (0.82 / 0.79 / 0.73 on the green boards, 0.11 / 0.10 / 0.09 on the
## white ones): read as the text colour, INFERRED from those values.
DIST_MAP_COLOUR = ("0xB3A79C9A",)
DIST_MAP_CENTRE = ("distMapCenterVal", "0x601E5D15")
DIST_MAP_SHARPNESS = 6.0


def derived_key(name: str, op: str, mask: list) -> str:
    m = (list(mask) + [0.0, 0.0, 0.0, 0.0])[:4]
    return f"{name}|{op}=" + ",".join(f"{float(x):g}" for x in m)


def tex_file(key: str) -> str:
    """The texture file of a (possibly derived) key."""
    return key.split("|", 1)[0]


def derive_texels(img: np.ndarray, key: str) -> np.ndarray:
    """Applies a derived key's operation to RGBA8 texels (see derived_key)."""
    if "|" not in key:
        return img
    op, _, vals = key.split("|", 1)[1].partition("=")
    m = np.array(([float(x) for x in vals.split(",")] + [0.0] * 4)[:4], np.float32)
    if op == "d":
        out = np.empty_like(img)
        out[..., :3] = linear_to_srgb8(np.clip(m[:3], 0.0, 1.0) * 255.0)
        g = img[..., 0].astype(np.float32) / 255.0
        out[..., 3] = np.clip(((g - m[3]) * DIST_MAP_SHARPNESS + 0.5) * 255.0 + 0.5, 0, 255).astype(np.uint8)
        return out
    w = np.clip((img.astype(np.float32) * m).sum(-1), 0, 255).astype(np.uint8)
    out = np.empty_like(img)
    if op == "a":
        out[..., :3] = 255
        out[..., 3] = w
    else:
        out[..., 0] = out[..., 1] = out[..., 2] = w
        out[..., 3] = 255
    return out


def linear_to_srgb8(c: np.ndarray) -> np.ndarray:
    """Vertex colour bytes (linear, as the game's shaders read them) -> sRGB bytes
    (the map shaders turn COLOR.rgb from sRGB to linear)."""
    x = np.clip(np.asarray(c, np.float64) / 255.0, 0.0, 1.0)
    s = np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1.0 / 2.4) - 0.055)
    return np.clip(s * 255.0 + 0.5, 0, 255).astype(np.uint8)


_MAGENTA: dict = {}


def solid_magenta(key: str | None) -> bool:
    """The game's solid-magenta placeholder textures (gz_v_ducttape on
    v_franklins' v_57_ducttape: the porch door jambs, the hall skylight):
    the game draws nothing there (env builder, against the real game), so a
    material whose diffuse is nearly all magenta is not drawn. Test (the env
    prototype's, tightened to pure magenta): an 8x8 level, r, b > 0.9 and
    g < 0.1 on >= 58 of 64 texels. The looser r, b > 2 g + 0.15 also caught
    pink neon, pool balls and office signs; of 41,077 colour textures only
    gz_v_ducttape is pure magenta."""
    if not key:
        return False
    if key not in _MAGENTA:
        p = TEX_DIR / f"{key}.dds"
        px = dds_rgba(p, 8) if p.is_file() else None
        hit = False
        if px is not None and px.size:
            a = px[..., :3].reshape(-1, 3).astype(np.float64)
            a = a / 255.0 if a.max() > 1.0 else a
            r, g, b = a[:, 0], a[:, 1], a[:, 2]
            hit = float(((r > 0.9) & (b > 0.9) & (g < 0.1)).mean()) >= 58 / 64
        _MAGENTA[key] = hit
    return _MAGENTA[key]


def classify(extras: dict) -> tuple[int, dict] | None:
    """GTA shader (material extras) -> (surface kind, parameters) or None when
    the Quest path does not draw it."""
    sh = extras.get("shader", "default")
    texs = extras.get("textures", {})
    params = extras.get("params", {})
    if sh in WATER_PROP_SHADERS:
        def wp(k, i, d):
            for nm in _WP[k]:
                if nm in params:
                    return _p(params, nm, i, d)
            return d
        return WATER_PROP, {"shader": sh, "fog": [wp("fog", i, d) for i, d in enumerate((0.65, 0.76, 0.78))],
                            "falloff": wp("falloff", 0, 2000.0), "spec": wp("spec", 0, 10.0),
                            "rscale": wp("rscale", 0, 0.2), "rbump": wp("rbump", 0, 0.5), "rspeed": wp("rspeed", 0, 1.0)}
    if sh in SKIP_SHADERS or sh.startswith("water") or not texs:
        return None
    info: dict = {"shader": sh}
    # rows 30 / 39: night-only emissive geometry (the Del Perro pier's terrace
    # string-light bulbs and lamp heads): drawn only in the emissive night window
    # (CUSTOM1.z = -2: the map shaders collapse it while gta_night is 0)
    if "geomnightonly" in sh:
        info["night_only"] = True
    # detail normal map (DetailSampler: resolved, or recorded unresolved by the exporter)
    dname = texs.get("DetailSampler") or extras.get("textures_unresolved", {}).get("DetailSampler")
    if dname and "detailSettings" in params:
        dn = dname.lower()
        if dn in DETAIL_NAMES and _p(params, "detailSettings", 0, 0.0) > 0.0:
            info["detail"] = (DETAIL_NAMES.index(dn), _p(params, "detailSettings", 0, 0.0),
                              _p(params, "detailSettings", 2, 1.0), _p(params, "detailSettings", 3, 1.0))
    # grass_fur*: the colour map on UV1 (DiffuseHfSampler) multiplies the base (item 5)
    if sh.startswith("grass_fur") and texs.get("DiffuseHfSampler"):
        info["hf"] = texs["DiffuseHfSampler"]
    if sh.startswith("terrain_"):
        info["layers"] = [texs.get(f"TextureSampler_layer{i}") for i in range(4)]
        info["lookup"] = texs.get("lookupSampler")
        info["spec"] = _p(params, "specularIntensityMult", 0, 0.0)
        info["falloff"] = _p(params, "specularFalloffMult", 0, 20.0)
        return TERRAIN, info
    diff = next((texs[p] for p in ("DiffuseSampler", "DiffuseTexSampler", "DiffuseSampler2", "DiffuseHfSampler")
                 if p in texs), None)
    if sh == "distance_map" and texs.get("DistanceMapSampler"):
        # the freeway / road sign lettering (fwy_*_fwysign_text_*, *_roadsb_sign_*: the hgdalphabet4096_dm font atlas,
        # bucket 2 decals). It has no DiffuseSampler: the pack drew it as a WHITE layer, solid white blocks where the
        # text is (the 10-20 headset screenshot; the desktop the same). The layer is the font's distance map coloured
        # with the material's text colour (0xB3A79C9A, linear), alpha = the field around its edge (distance_map_key)
        dm = texs["DistanceMapSampler"]
        col = _pv(params, DIST_MAP_COLOUR) or [1.0, 1.0, 1.0]
        centre = (_pv(params, DIST_MAP_CENTRE) or [0.5])[0]
        diff = derived_key(dm, "d", [col[0], col[1], col[2], centre])
    if solid_magenta(diff):
        return None
    info["diffuse"] = diff
    if sh == "decal_dirt" and diff:
        # row 24 (step 2 round 10, Franklin's hall v_57_frntshad): colour = the vertex
        # colour's RGB, alpha = the DiffuseSampler channel DirtDecalMask picks x the
        # vertex alpha (the pack drew the grey mask as colour, opaque grey circles)
        info["diffuse"] = derived_key(diff, "a", _pv(params, DIRT_MASK) or [1.0, 0.0, 0.0, 0.0])
        info["vertex_rgb"] = True
    elif sh == "decal_amb_only":
        # row 26: the game multiplies the ambient by the AmbientDecalMask channel
        # (baked room occlusion, gz_V_FA_shadowmap); drawn here as a multiply decal of
        # that channel (Quest: one multiply of what is below, not of its ambient alone)
        m = _pv(params, AMB_MASK)
        if not diff or m is None or not any(m):
            return None
        info["diffuse"] = derived_key(diff, "l", m)
        info["amb_only"] = True
    info["spec"] = _p(params, "specularIntensityMult", 0, 0.0)
    info["falloff"] = _p(params, "specularFalloffMult", 0, 20.0)
    info["spec_tex"] = texs.get("SpecSampler")
    if "emissive" in sh:
        # emissive* shaders light themselves: diffuse x emissiveMultiplier; the
        # *emissivenight* ones only between visualsettings emissive.night.start/end
        info["emissive"] = _p(params, "emissiveMultiplier", 0, 1.0)
        info["night"] = "night" in sh
    info["spec_mask"] = [_p(params, "specMapIntMask", i, d) for i, d in enumerate((1.0, 0.0, 0.0))]
    if texs.get("BumpSampler") and not info.get("vertex_rgb") and not info.get("amb_only"):
        # row 17: the base normal map (normal pages, high / medium presets)
        info["bump"] = texs["BumpSampler"]
        info["bumpiness"] = _p(params, "bumpiness", 0, 1.0)
    if "TintPaletteSampler" in texs:
        info["tint"] = texs["TintPaletteSampler"]
        info["tint_sel"] = _p(params, "tintPaletteSelector", 0, 0.0)
        # step 1 round 14: the trees*_tnt shaders take the palette column from the
        # *second* vertex colour's blue (CodeWalker BasicShader: trees_tnt,
        # trees_normal_spec_tnt, trees_normal_diffspec_tnt set tintflag 2, "use 2nd
        # vertex colour channel for tint"; BasicVS: ColourTint(Colour0.b, Colour1.b)).
        # The pack had left tree tints out (colour0.b = 0 picked the palette's
        # near-black first column); untinted, the palms' dead-frond skirts
        # (NXG_IM_Plam_06, colour1.b 5-14 / 255) drew cream instead of grey-brown.
        info["tint_c1"] = sh.startswith("trees")
    bucket = int(extras.get("bucket", 0))
    if sh == "trees_shadow_proxy":
        # row 15 (env round 7): the crowns' shadow casters (render mask 226, shadow
        # pass only): SHADOW surfaces (quest_shadow_proxy.gdshader), cut at the
        # game's own AlphaTest x AlphaScale, no vertex alpha (gta_materials.gd)
        at = _p(params, "AlphaTest", 0, -1.0)
        cut = min(max(at / 255.0 if at > 1.0 else (at if at > 0.0 else 0.5), 0.05), 0.95)
        info["alpha_mult"] = _p(params, "AlphaScale", 0, 1.0) * 0.5 / cut
        info["vertex_alpha"] = False
        return SHADOW, info
    if info.get("amb_only") or info.get("vertex_rgb"):
        bucket = 2   # decal_amb_only / decal_dirt: always decals
    # step 1 round 29: cloth settled with a sway weight in colour0's blue (gta5.clothsim, param qc_cloth_sway)
    info["cloth_sway"] = _p(params, CLOTH_SWAY_KEY, 0, 0.0) > 0.5
    if bucket == 3 or sh.startswith("cloth"):
        if sh.startswith("trees"):
            info["alpha_mult"] = 0.5 / 0.35
            info["vertex_alpha"] = False
        else:
            at = _p(params, "AlphaTest", 0, -1.0)
            cut = min(max(at / 255.0 if at > 1.0 else (at if at > 0.0 else 0.5), 0.05), 0.95)
            info["alpha_mult"] = _p(params, "AlphaScale", 0, 1.0) * 0.5 / cut
            info["vertex_alpha"] = True
        return CUTOUT, info
    if bucket in (1, 2):
        info["alpha_mult"] = 1.0
        info["vertex_alpha"] = True
        info["decal"] = bucket == 2
        # row 51 (step 2 round 17): the plaster / peel overlays draw as a multiply
        # (quest_blend: CUSTOM1.z < -0.5); see multiply_decal
        info["multiply"] = bool(info["decal"]) and (multiply_decal(sh, diff) or bool(info.get("amb_only")))
        return BLEND, info
    return OPAQUE, info


class TexBase:
    """Texture lookups for merging (sizes, small levels for spec maps and tint
    palettes, full levels for terrain masks), from the DDS cache."""

    def __init__(self, max_size: int) -> None:
        self.max_size = max_size
        self._small: dict = {}
        self._native: dict[str, int] = {}
        # row 17: diffuse texture key -> [BumpSampler texture, bumpiness] (first material wins)
        self.bumps: dict[str, list] = {}

    def bump(self, diffuse: str | None, bump: str, bumpiness: float) -> None:
        k = self.norm(diffuse)
        if k != WHITE and k not in self.bumps and self.native(bump):
            self.bumps[k] = [bump, float(bumpiness)]

    def norm(self, key: str | None) -> str:
        """A texture key, or WHITE for none / missing (white layer)."""
        return key if key and self.native(key) else WHITE

    def native(self, key: str | None) -> int:
        k = key or WHITE
        if k not in self._native:
            n = 0
            p = TEX_DIR / f"{tex_file(k)}.dds"
            if p.is_file():
                try:
                    with open(p, "rb") as f:
                        _fmt, w, h, _off = dds_levels(f.read(148))
                    n = min(max(w, h, 4), self.max_size)
                except Exception:  # noqa: BLE001
                    n = 0
            self._native[k] = n
        return self._native[k]

    def small(self, key: str | None) -> np.ndarray | None:
        """Smallest stored level of a texture (spec maps, terrain lookups)."""
        if not key:
            return None
        if key not in self._small:
            p = TEX_DIR / f"{key}.dds"
            self._small[key] = dds_rgba(p, 0, smallest=True) if p.is_file() else None
        return self._small[key]

    def top(self, key: str | None) -> np.ndarray | None:
        """Level 0 (tint palettes: one texel per column)."""
        if not key:
            return None
        if ("top", key) not in self._small:
            p = TEX_DIR / f"{key}.dds"
            self._small[("top", key)] = dds_rgba(p, None) if p.is_file() else None
        return self._small[("top", key)]

    def full(self, key: str | None, want: int) -> np.ndarray | None:
        if not key:
            return None
        p = TEX_DIR / f"{tex_file(key)}.dds"
        img = dds_rgba(p, want) if p.is_file() else None
        return derive_texels(img, key) if img is not None else None


class Recorder(TexBase):
    """Scan pass: records which texture layers a unit needs."""

    def __init__(self, max_size: int) -> None:
        super().__init__(max_size)
        self.refs: set = set()

    def layer(self, arr: int, key: str | None) -> tuple[str, int]:
        self.refs.add(("t", arr, self.norm(key)))
        return "", 0

    def terrain(self, keys: list) -> tuple[str, list]:
        self.refs.add(("T", tuple(self.norm(k) for k in keys)))
        return "", [0, 0, 0, 0]


class PageMap(TexBase):
    """Merge pass: every texture's global page and layer (one copy of each
    texture in the whole pack, see assign_pages)."""

    def __init__(self, max_size: int, mapping: dict) -> None:
        super().__init__(max_size)
        self.mapping = mapping

    def layer(self, arr: int, key: str | None) -> tuple[str, int]:
        return self.mapping[("t", arr, self.norm(key))]

    def terrain(self, keys: list) -> tuple[str, list]:
        return self.mapping[("T", tuple(self.norm(k) for k in keys))]


## HD pages: small (at most 8 layers / ~2 MB of Quest VRAM) and homed by the
## 128 m tile that uses a texture first, so a view loads little it does not
## draw. With 128-layer / 24 MB pages homed by 512 m tile (pack v6), a HD mesh
## pulled whole pages for one texture: 2.7 GB of pages resident at Paleto Bay
## for 0.3 GB of textures in view, and the app was killed for memory there.
## Smaller pages cost surfaces: 7.7 pages per HD unit instead of 5.6.
PAGE_LAYERS = 8   # layers per texture page at most
PAGE_BYTES = 2 << 20   # and about this much Quest VRAM (ETC2 RGB + mips): the streaming granularity
## distant rings (sparse, few textures per mesh): the earlier large pages
DISTANT_PAGE_LAYERS = 128
DISTANT_PAGE_BYTES = 24 << 20


def page_layers(size: int, layers: int | None = None, nbytes: int | None = None) -> int:
    layers = PAGE_LAYERS if layers is None else layers
    nbytes = PAGE_BYTES if nbytes is None else nbytes
    return max(4, min(layers, max_layers(size), int(nbytes / (size * size * 0.5 * 4 / 3))))


PAGE_TILE = 128.0   # textures are paged by where they are first used (m)


## Distant rings (Quest memory, FORMATS.md "Quest budget simplifications"):
## the LOD / SLOD cells' own meshes (pack level -> top mips dropped) use pages
## of their own, holding only the textures those meshes use, at reduced
## resolution. Before, a SLOD mesh far away pulled the full-resolution HD
## pages its textures were homed in (24 MB each), and the far field alone
## kept 1.0-1.4 GB of textures resident on the Quest (OOM kill at 4.5 GB).
## HD sub-chunks keep the game's full resolution.
DISTANT_SHIFT = {1: 1, 2: 2, 3: 2, 4: 2}
DISTANT_TILE = 2048.0   # distant pages are homed by 2 km tile (the far field is sparse)


class ShiftTex(TexBase):
    """Texture sizes with ``shift`` top mips dropped (4 x 4 at least)."""

    def __init__(self, max_size: int, shift: int) -> None:
        super().__init__(max_size)
        self.shift = shift

    def native(self, key: str | None) -> int:
        n = super().native(key)
        return max(4, n >> self.shift) if n else 0


def assign_pages(units_refs: list, tex: TexBase, prefix: str = "g", layers: int | None = None,
                 nbytes: int | None = None) -> tuple[dict, dict]:
    """units_refs: [(tile, refs)] in streaming order. Each texture (each terrain
    layer set) gets one layer of one page: pages are keyed by the tile that
    first uses it, opaque/alpha and the texture's native size (terrain: the
    largest of its four), at most PAGE_LAYERS layers each. ``prefix`` names
    the page set ("g": the global full-resolution pages; "d<shift>_": a
    distant ring's reduced pages).
    -> (ref -> (page, layer | [4 layers]), page -> {"arr", "size", "keys"})."""
    mapping: dict = {}
    pages: dict = {}
    open_page: dict = {}

    def slot(tile, arr: int, size: int, n: int) -> tuple[str, int]:
        k = (tile, arr, size)
        name = open_page.get(k)
        per = page_layers(size, layers, nbytes)
        if name is None or len(pages[name]["keys"]) + n > per:
            i = sum(1 for nm in pages if nm.startswith(f"{prefix}{tile[0]}_{tile[1]}_{'oa'[arr]}{size}k"))
            name = f"{prefix}{tile[0]}_{tile[1]}_{'oa'[arr]}{size}k{i}"
            pages[name] = {"arr": arr, "size": size, "keys": []}
            open_page[k] = name
        first = len(pages[name]["keys"])
        return name, first

    for tile, refs in units_refs:
        for ref in sorted(refs, key=str):
            if ref in mapping:
                continue
            if ref[0] == "t":
                _t, arr, key = ref
                size = tex.native(key) or 4
                name, li = slot(tile, arr, size, 1)
                pages[name]["keys"].append(key)
                mapping[ref] = (name, li)
            else:
                keys = ref[1]
                size = max(tex.native(k) for k in keys) or 4
                name, li = slot(tile, 0, size, 4)
                pages[name]["keys"].extend(keys)
                mapping[ref] = (name, [li, li + 1, li + 2, li + 3])
    return mapping, pages


def _keep_coverage(alpha0: np.ndarray, tile: np.ndarray) -> np.ndarray:
    """Alpha-tested layers shrunk for the distant rings keep the share of
    texels passing the 0.5 cut-out test they have at full resolution (box
    filtering thins foliage until it disappears): alpha is rescaled so the
    same fraction of the smaller layer passes."""
    want = float((alpha0 >= 128).mean())
    a = tile[:, :, 3].astype(np.float32)
    if want <= 0.0 or want >= 1.0 or a.max() <= 0:
        return tile
    t = float(np.quantile(a, 1.0 - want))   # the alpha that `want` of the texels reach
    if t <= 0.0:
        return tile
    out = tile.copy()
    out[:, :, 3] = np.clip(a * (127.5 / t), 0, 255).astype(np.uint8)
    return out


def write_page(job: tuple) -> tuple[str, dict]:
    """Worker: one page strip ``t/<page>.png`` + its Godot import settings."""
    from PIL import Image
    name, arr, sz, keys, max_size = job
    import hashlib
    png = SRC_TEX / f"{name}.png"
    kp = png.with_suffix(".key")
    # distant pages (reduced): every layer is box-filtered from the game's
    # level 0, never taken from the game's own smaller levels: those of some
    # SLOD textures have no alpha at all (slod_prop_palm_*: DXT3, levels 1+
    # fully transparent), and the distant palms vanished
    reduced = name.startswith("d")
    key = hashlib.md5(json.dumps([arr, sz, keys] + (["box0"] if reduced else [])).encode()).hexdigest()
    if png.is_file() and kp.is_file():
        old = json.loads(kp.read_text())
        if old.get("key") == key:
            return name, old["stats"]
    tex = TexBase(max_size)
    strip = np.empty((sz * len(keys), sz, 4), np.uint8)
    any_alpha = False
    for j, tk in enumerate(keys):   # (not ``key``: that is the cache key stored below)
        img = None if tk == WHITE else tex.full(tk, None if reduced else sz)
        if img is None:
            tile = np.full((sz, sz, 4), 255, np.uint8)
        else:
            im = Image.fromarray(np.ascontiguousarray(img), "RGBA")
            if im.size != (sz, sz):
                im = im.resize((sz, sz), Image.BILINEAR if max(im.size) <= sz else Image.BOX)
            tile = np.asarray(im)
            if reduced and arr == 1:
                tile = _keep_coverage(img[:, :, 3], tile)
        if arr == 0:
            tile = tile.copy()
            tile[:, :, 3] = 255
        elif tile[:, :, 3].min() < 255:
            any_alpha = True
        strip[j * sz:(j + 1) * sz] = tile
    Image.fromarray(strip, "RGBA").save(png, compress_level=4)
    write_import(png, len(keys))
    # VRAM on the Quest: ETC2 RGB 4 bpp (opaque), ETC2 RGBA 8 bpp, + 1/3 for mips
    bpp = 4 if (arr == 0 or not any_alpha) else 8
    st = {"layers": len(keys), "size": sz, "vram": int(sz * sz * len(keys) * bpp / 8 * 4 / 3)}
    kp.write_text(json.dumps({"key": key, "stats": st}))
    return name, st


## Row 17 (user decision 2026-10-11): the base normal maps (BumpSampler) for the
## high and medium presets. Each HD page "g<tile>_<o|a><size>k<n>" holding a
## normal-mapped texture gets a parallel normal page "n<tile>_..." (same layers,
## same per-vertex layer and slot: no vertex data), each layer the normal map
## of the first material met with that diffuse (flat where none), x / y
## scaled by its bumpiness, at NORMAL_SHIFT mips below the albedo (Quest
## memory: ETC2 RGB 4 bpp at half size = 1/4 of an opaque page). The bake binds
## them as normal_tex .. normal_tex7 (bit i of normal_mask); the fast / low
## presets swap them for a stub at load (scripts/world/normal_page_stub.gd).
NORMAL_SHIFT = 1


def normal_page_name(page: str) -> str:
    return "n" + page[1:]


def normal_page_jobs(pages: dict, written: dict, bumps: dict, max_size: int) -> list:
    """Normal page jobs (write_normal_page) for the written HD pages with a normal-mapped layer."""
    out = []
    for name in sorted(written):
        if not name.startswith("g"):
            continue
        pg = pages[name]
        lay = [bumps.get(k) for k in pg["keys"]]
        if any(lay):
            out.append((normal_page_name(name), max(4, int(pg["size"]) >> NORMAL_SHIFT), lay, max_size))
    return out


def encode_normal(img: np.ndarray, bumpiness: float) -> np.ndarray:
    """A game normal map (tangent-space x, y in R, G) -> RGBA8: x, y x bumpiness
    (clamped to the unit disc) in R, G, z in B, alpha 255."""
    a = img[..., :2].astype(np.float32) / 255.0 * 2.0 - 1.0
    a *= float(bumpiness)
    ln = np.sqrt((a * a).sum(-1, keepdims=True))
    a = np.where(ln > 1.0, a / np.maximum(ln, 1e-6), a)
    z = np.sqrt(np.clip(1.0 - (a * a).sum(-1), 0.0, 1.0))
    out = np.empty(img.shape[:2] + (4,), np.uint8)
    out[..., 0] = np.clip(a[..., 0] * 127.5 + 127.5 + 0.5, 0, 255)
    out[..., 1] = np.clip(a[..., 1] * 127.5 + 127.5 + 0.5, 0, 255)
    out[..., 2] = np.clip(z * 127.5 + 127.5 + 0.5, 0, 255)
    out[..., 3] = 255
    return out


def write_normal_page(job: tuple) -> tuple[str, dict]:
    """Worker: one normal page strip ``t/n<...>.png`` + its import (see NORMAL_SHIFT)."""
    from PIL import Image
    import hashlib
    name, sz, layers, max_size = job
    png = SRC_TEX / f"{name}.png"
    kp = png.with_suffix(".key")
    key = hashlib.md5(json.dumps(["n1", sz, layers]).encode()).hexdigest()
    if png.is_file() and kp.is_file():
        old = json.loads(kp.read_text())
        if old.get("key") == key:
            return name, old["stats"]
    tex = TexBase(max_size)
    flat = np.empty((sz, sz, 4), np.uint8)
    flat[...] = (128, 128, 255, 255)
    strip = np.empty((sz * len(layers), sz, 4), np.uint8)
    for j, b in enumerate(layers):
        tile = flat
        img = tex.full(b[0], sz) if b else None
        if img is not None:
            im = Image.fromarray(np.ascontiguousarray(img), "RGBA")
            if im.size != (sz, sz):
                im = im.resize((sz, sz), Image.BILINEAR if max(im.size) <= sz else Image.BOX)
            tile = encode_normal(np.asarray(im), b[1])
        strip[j * sz:(j + 1) * sz] = tile
    Image.fromarray(strip, "RGBA").save(png, compress_level=4)
    write_import(png, len(layers))
    st = {"layers": len(layers), "size": sz, "vram": int(sz * sz * len(layers) * 4 / 8 * 4 / 3)}
    kp.write_text(json.dumps({"key": key, "stats": st}))
    return name, st


def max_layers(size: int) -> int:
    """Layers per array: Godot imports one image of at most 2^28 pixels."""
    return max(1, min(1024, (1 << 28) // (size * size) - 1))


def write_import(png: Path, slices: int) -> None:
    """Godot import settings: 2D texture array, VRAM compressed (S3TC on the
    desktop, ETC2 on the Quest), mipmaps, one slice per layer."""
    want = (
        '[remap]\n\nimporter="2d_array_texture"\ntype="CompressedTexture2DArray"\n\n[params]\n\n'
        "compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\ncompress/hdr_compression=1\n"
        f"compress/channel_pack=0\nmipmaps/generate=true\nmipmaps/limit=-1\nslices/horizontal=1\nslices/vertical={slices}\n"
    )
    imp = png.with_name(png.name + ".import")
    if imp.is_file():
        old = imp.read_text()
        if f"slices/vertical={slices}\n" in old and "compress/mode=2" in old:
            return  # Godot keeps its own remap/deps sections; same parameters: leave it
    imp.write_text(want)


_GLB_CACHE: dict[str, tuple | None] = {}


def load_glb(name: str):
    if name not in _GLB_CACHE:
        if len(_GLB_CACHE) > 400:
            _GLB_CACHE.clear()
        p = MODEL_DIR / f"{name}.glb"
        try:
            _GLB_CACHE[name] = read_glb(p.read_bytes()) if p.is_file() else None
        except Exception:  # noqa: BLE001
            _GLB_CACHE[name] = None
    return _GLB_CACHE[name]


def terrain_weights(doc: dict, binary: bytes, at: dict, c0: np.ndarray, lk: np.ndarray | None, shader: str) -> np.ndarray:
    """(g, b) layer weights per vertex of a terrain_cb_* primitive.

    CodeWalker TerrainPS_Deferred: m = the lookupSampler mask on UV1 when the
    shader has one, else vertex colour 1; then, for every variant but the _cm
    ones (vc1 = m) and terrain_cb_w_4lyr_lod (vc1 as is), vc1 = m x (1 - vc0.a)
    + vc1 x vc0.a. Step 1 round 14: the packs used the mask alone wherever there
    was one, so vertex colour 1's painted weights (vc0.a mostly 0.8-1 on the
    terrain LODs) were lost: Sandy's hillside mural (cs4_11 SLOD,
    terrain_cb_w_4lyr_2tex_blend_lod, paint layers) drew washed out."""
    n = len(c0)
    c1 = np.zeros((n, 2), np.float32)
    has_c1 = "TEXCOORD_2" in at and "TEXCOORD_3" in at
    if has_c1:
        c1[:, 0] = accessor_array(doc, binary, at["TEXCOORD_2"])[:, 1]
        c1[:, 1] = accessor_array(doc, binary, at["TEXCOORD_3"])[:, 0]
    if lk is None or "TEXCOORD_1" not in at:
        return np.nan_to_num(c1)
    u1 = np.nan_to_num(accessor_array(doc, binary, at["TEXCOORD_1"]), nan=0.0, posinf=0.0, neginf=0.0)
    h, ww = lk.shape[:2]
    px = np.mod(np.floor(u1[:, 0] * ww).astype(np.int64), ww)
    py = np.mod(np.floor(u1[:, 1] * h).astype(np.int64), h)
    m = np.stack([lk[py, px, 1], lk[py, px, 2]], 1).astype(np.float32) / 255.0
    if not has_c1:
        return m
    return mix_terrain_weights(m, c1, c0[:, 3].astype(np.float32) / 255.0, shader)


def mix_terrain_weights(mask: np.ndarray, c1: np.ndarray, a0: np.ndarray, shader: str) -> np.ndarray:
    """CodeWalker TerrainPS_Deferred: vc1 = m x (1 - vc0.a) + vc1 x vc0.a; the _cm variants take the mask alone."""
    if "_cm" in shader:
        return mask
    a = np.asarray(a0, np.float32)[:, None]
    return np.nan_to_num(mask * (1.0 - a) + c1 * a)


def tint_column(doc: dict, binary: bytes, at: dict, c0: np.ndarray, info: dict) -> np.ndarray:
    """Palette column per vertex (0..255): colour0.b, or colour1.b for the trees*_tnt
    shaders (worldexport writes colour1's b, a as TEXCOORD_3)."""
    if info.get("tint_c1"):
        if "TEXCOORD_3" not in at:
            return np.zeros(len(c0), np.int64)
        c1b = accessor_array(doc, binary, at["TEXCOORD_3"])[:, 0].astype(np.float64)
        return np.clip(np.floor(np.nan_to_num(c1b) * 255.0 + 0.5), 0, 255).astype(np.int64)
    return c0[:, 2].astype(np.int64)


def components(idx: np.ndarray, n: int) -> np.ndarray:
    """Connected-component label per vertex of a triangle list (vertices
    sharing a triangle are joined; unreferenced vertices are their own)."""
    lab = np.arange(n, dtype=np.int64)
    t = np.asarray(idx, np.int64).reshape(-1, 3)
    if not len(t):
        return lab
    while True:
        m = lab[t].min(1)
        new = lab.copy()
        for j in range(3):
            np.minimum.at(new, t[:, j], m)
        new = new[new]   # pointer jumping
        if np.array_equal(new, lab):
            return lab
        lab = new


## Row 59 (step 1 round 20): the up bias of the trees_lod / trees_lod2 crown
## normals (INFERRED: the game's far trees read sunlit from every side)
TREE_LOD_UP = 0.3


def crown_normals(wp: np.ndarray, idx: np.ndarray, up_bias: float = TREE_LOD_UP) -> np.ndarray:
    """Row 59: trees_lod / trees_lod2 normals. Their stored normals are
    horizontal and point either way (0xfbaa328b: ny mean 0.00, 41 % away from
    the viewer), so far LOD / SLOD trees seen toward the sun drew as dark
    silhouettes. Each tree card (a connected piece of the primitive: a
    billboard or one of two crossed quads, which share the crown's axis) gets
    per vertex the direction from its centre, tilted up: normalize(normalize(v
    - c) with its y clamped to >= 0, + up_bias x up). Godot axes (y up)."""
    wp = np.asarray(wp, np.float64)
    n = len(wp)
    lab = components(idx, n)
    _u, inv = np.unique(lab, return_inverse=True)
    k = int(inv.max()) + 1 if n else 0
    lo = np.full((k, 3), np.inf)
    hi = np.full((k, 3), -np.inf)
    np.minimum.at(lo, inv, wp)
    np.maximum.at(hi, inv, wp)
    c = (lo + hi) * 0.5
    d = wp - c[inv]
    ln = np.linalg.norm(d, axis=1, keepdims=True)
    d = np.where(ln > 1e-6, d / np.maximum(ln, 1e-12), 0.0)
    # never down: a card's lower half faces outward and up (0x01d1768f's crown
    # pieces had ny -1 at their bottoms with the plain sphere direction)
    d[:, 1] = np.maximum(d[:, 1], 0.0) + up_bias
    ln = np.linalg.norm(d, axis=1, keepdims=True)
    out = np.where(ln > 1e-6, d / np.maximum(ln, 1e-12), np.array([0.0, 1.0, 0.0]))
    return out


def _srgb_tint(pal: np.ndarray | None, sel: float, col: np.ndarray) -> np.ndarray:
    if pal is None:
        return np.full((len(col), 3), 255, np.uint8)
    row = int(min(max(math.floor(sel), 0), pal.shape[0] - 1))
    c = np.clip(col, 0, pal.shape[1] - 1)
    return pal[row, c, :3]


class SurfaceAcc:
    """One surface kind of a unit, filled primitive by primitive.
    Per vertex: position, normal, colour (RGBA8: tint / terrain weights, alpha
    multiplier), uv, extra (RGBA8: AO, roughness, specular, decal flag) and the
    texture array layer(s) (half floats: 1, or 4 for terrain)."""

    def __init__(self, kind: int, array: str = "", arrays: list[str] | None = None) -> None:
        self.kind = kind
        self.array = array          # texture array of the group, e.g. "o512"
        # pack v9 grouped surface (group_pages): its pages by slot (arrays[0] == array)
        self.arrays = arrays
        self.prims: list[tuple] = []
        self.n = 0

    def add(self, pos, nrm, col, uv, extra, layers, idx, uv2=None, fade=None) -> None:
        if uv2 is None:
            uv2 = np.zeros((len(pos), 2), np.float32)
        else:
            self.has_uv2 = True
        if fade is not None:
            self.has_fade = True
            fade = np.asarray(fade, np.float16)
        self.prims.append((pos.astype(np.float32), nrm.astype(np.float32), col.astype(np.uint8),
                           uv.astype(np.float32), extra.astype(np.uint8), layers.astype(np.float16),
                           idx.astype(np.uint32), uv2.astype(np.float32), fade))
        self.n += len(pos)

    has_uv2 = False
    has_fade = False   # step 1 round 26: some primitive carries a distance fade (custom2)

    def tris(self) -> int:
        return int(sum(len(p[6]) for p in self.prims) // 3)

    def chunks(self, limit: int = 65533):
        """Primitive runs of at most ``limit`` vertices (16-bit indices, with
        the bake's two box vertices, quest_bake._pad); a single larger
        primitive becomes a chunk of its own."""
        cur, n = [], 0
        for p in self.prims:
            if cur and n + len(p[0]) > limit:
                yield cur
                cur, n = [], 0
            cur.append(p)
            n += len(p[0])
        if cur:
            yield cur


## Step 1 round 26 (PACK_REBUILD_QUEUE "distance fades"): the game fades an
## entity out with a screen-door dither over lod.fadedist m (visualsettings
## lod.fadedist.orphanhd / hd / lod / slod1 20 m, slod2-4 25 m) and cross-fades a
## LOD family the same way. Where the band lies (step 1 round 26, reference frames):
## past the distance, not before it: Forum's bucket (prop_bucket_02a, lodDist 10)
## is whole at 9.5 m, Vinewood's hydrants (lodDist 40) gone at 74-78 m, Legion's
## WISDAHL sign family (childLodDist 135) still HD at 148 m (open exception:
## Grove's sc1_27_res01_det03 grille, lodDist 40, nearly gone at 37.4 m). A merged
## unit cannot fade per entity at run time, so each faded placement's vertices
## carry CUSTOM2 (RGBA half floats): xyz = the entity position minus the vertex
## (world, Godot axes; the shader adds the vertex back, so every vertex of the
## entity measures the camera distance to the same point, as the game does), w =
## the fade code: w >= FADE_MIN fades out over [w - FADE_BAND, w] (an orphan HD
## placement over the FADE_BAND m past its lodDist, a family child over the
## FADE_BAND m past the family's childLodDist: family_fade),
## w <= -FADE_MIN fades in over [|w| - FADE_BAND, |w|] (the family's LOD model),
## |w| < FADE_MIN draws as before. The shaders use the complementary 4 x 4
## ordered dither, so a child and its LOD parent never overlap nor leave a hole
## inside the band. Surfaces without any faded placement carry no CUSTOM2 (the
## vertex size of the other units is unchanged; their merge keys too).
FADE_BAND = 20.0
FADE_MIN = 2.0
FADE_MAX = 2000.0   # beyond: no fade (the cells hand over long before)


def fade_far(n: "Node") -> float:
    """Fade code of an HD placement that nothing replaces when it stops drawing:
    orphans (no LOD parent) fade out over the FADE_BAND m past their lodDist
    (hd_dropped still cuts them at lodDist x ORPHAN_LOD_SCALE by variant: past it
    the dither hides them; for lodDist < 40 the cut comes first, as before);
    parented placements stay until their cell or family hands over (0)."""
    if n.parent != -1 or n.lod_dist <= 0.0:
        return 0.0
    import build_scene as bs
    # pack v11 fix (step 1 r27): from lodDist x ORPHAN_LOD_SCALE (round 17: the game's orphans show to
    # x 1.21-1.46; with the band at lodDist + 20 Legion's orphan dt1 tower vanished at ~150 m)
    far = n.lod_dist * bs.ORPHAN_LOD_SCALE + FADE_BAND
    return float(far) if FADE_MIN <= far <= FADE_MAX else 0.0


def fade_array(wp: np.ndarray, pivot, code: float) -> np.ndarray:
    """CUSTOM2 of one placement's vertices: (pivot - vertex, code), half floats."""
    out = np.empty((len(wp), 4), np.float32)
    out[:, :3] = np.asarray(pivot, np.float64)[None, :] - np.asarray(wp, np.float64)
    out[:, 3] = code
    return out.astype(np.float16)


def fade_decode(c2: np.ndarray, wp: np.ndarray, cam, band: float = FADE_BAND) -> np.ndarray:
    """Reference of the shaders' coverage per vertex (tests): 1 drawn, 0 gone."""
    piv = np.asarray(wp, np.float64) + c2[:, :3].astype(np.float64)
    d = np.linalg.norm(piv - np.asarray(cam, np.float64)[None, :], axis=1)
    w = c2[:, 3].astype(np.float64)
    a = np.ones(len(w))
    out = w >= FADE_MIN
    a[out] = np.clip((w[out] - d[out]) / band, 0.0, 1.0)
    inn = w <= -FADE_MIN
    a[inn] = np.clip((d[inn] - (-w[inn] - band)) / band, 0.0, 1.0)
    return a


VARIANT_HYSTERESIS = 3.0   # streamer.gd _variant_for keeps a variant 3 m past its boundary


def family_fade(lo: float, hi: float, child_lod_dist: float) -> tuple[bool, float, bool, float]:
    """A LOD family in an HD variant that is shown while its LOD entity is between
    ``lo`` and ``hi`` m away -> (children drawn, their fade code, LOD model drawn,
    its fade code). The family cross-fades over [childLodDist, childLodDist +
    FADE_BAND]: the children wherever the entity can be nearer than the band's
    end, the LOD model wherever it can be past childLodDist; where both are, the
    complementary codes; one alone draws solid (no hole whatever the exact distance)."""
    cld = float(child_lod_dist)
    if cld <= 0.0:
        return True, 0.0, False, 0.0
    end = cld + FADE_BAND
    kids = lo < end
    model = hi > cld
    if kids and model:
        return True, end, True, -end
    return kids, 0.0, model, 0.0


def lone_fade_codes(picks: list, pick_fam: list) -> int:
    """Paleto shop-row hole (10-30, FORMATS): a family's cross-fade codes only where its model and at least one of
    its children are both in the variant. ``family_fade`` gives both their codes when both can be there, but a child
    can still be cut afterwards (its own lodDist in the 20 / 60 m variants, no drawable LOD at that distance) and the
    model can lack a drawable: the one left alone kept a fade code, so it faded out with nothing fading in (fades on),
    or, as a fade-in model with the fades off, was collapsed by the shaders: a hole (s21711d2, Paleto's shops). Its
    code is set to 0 (drawn solid, as family_fade means). ``picks``: [id, lod, code, ...] lists, changed in place;
    ``pick_fam``: per pick (family LOD id, is its model) or None. Returns the codes cleared."""
    have = {True: set(), False: set()}
    for p, f in zip(picks, pick_fam):
        if f is not None and p[2] != 0.0:
            have[f[1]].add(f[0])
    n = 0
    for p, f in zip(picks, pick_fam):
        if f is not None and p[2] != 0.0 and f[0] not in have[not f[1]]:
            p[2] = 0.0
            if len(p) > 3:
                p[3] = None
            n += 1
    return n


def _var_blob(type_id: int, count: int, arr: np.ndarray) -> bytes:
    """Godot ``var_to_bytes`` encoding of a packed array (type, count, data)."""
    return struct.pack("<II", type_id, count) + np.ascontiguousarray(arr).tobytes()


# Godot Variant type ids (4.x)
V_BYTES, V_INT32, V_FLOAT32, V_VEC2, V_VEC3, V_COLOR = 29, 30, 32, 35, 36, 37


## Step 2 round 12 (row 31): positions on a world-aligned grid. Godot's
## compressed vertex format stores a position as trunc((v - box.position) /
## box.size x 65535) (16 bits, checked on 4.7.2: 7.9 q -> 7 q). Each unit used
## its own box, so two units sharing an edge put the same vertex on different
## grids (1-4 mm apart): dotted seams along Legion's tile rows. Now every
## surface of a unit is padded (quest_bake._pad) to the box ``qbox``: origin a
## multiple of q, size 65535 q on every axis, q a power of two (POS_Q0 = 1/256 m
## covers 256 m; a unit too large for it takes 2q, 4q ...), and the positions
## are written at their grid cell's centre ((k + 0.5) q), so the truncation
## gives k q in every unit whatever its origin: shared vertices meet exactly.
POS_Q0 = 1.0 / 256.0
POS_STEPS = 65535


def pos_grid(lo, hi, q0: float = POS_Q0) -> tuple[np.ndarray, float]:
    """-> (box origin, q): the finest power-of-two q >= q0 whose 65535 q box,
    origin floor(lo / q) q, holds every grid cell from lo to hi."""
    lo = np.asarray(lo, np.float64)
    hi = np.asarray(hi, np.float64)
    q = q0
    while True:
        o = np.floor(lo / q)
        if float((np.floor(hi / q) - o).max()) <= POS_STEPS - 1:
            return o * q, q
        q *= 2.0


def snap_positions(pos: np.ndarray, q: float) -> np.ndarray:
    """Positions moved to their grid cell's centre, computed in float64 (exact in
    float32 for |v| < 2^23 q). merge_unit snaps the world positions in float64
    already, so a vertex two placements share lands in the same cell unless the
    game's own data puts the copies across a cell boundary (a share ~ their
    distance / q of them, against every vertex with per-unit boxes)."""
    return ((np.floor(np.asarray(pos, np.float64) / q) + 0.5) * q).astype(np.float32)


def degenerate_mask(pos: np.ndarray, idx: np.ndarray) -> np.ndarray:
    """Frame-rate round: triangles of zero area on the snapped grid (two equal indices, or three collinear
    vertices: the cross product of the float64 edge vectors of the float32 grid positions is exactly zero).
    The bake's 16-bit positions are the same grid (one q on every axis, an affine map), so such a triangle
    covers no sample on the GPU either: dropping it changes no pixel. -> bool mask over the triangles."""
    t = idx.reshape(-1, 3)
    if len(t) == 0:
        return np.zeros(0, dtype=bool)
    p = np.asarray(pos, np.float64)
    a, b, c = p[t[:, 0]], p[t[:, 1]], p[t[:, 2]]
    cr = np.cross(b - a, c - a)
    return (cr == 0.0).all(axis=1) | (t[:, 0] == t[:, 1]) | (t[:, 1] == t[:, 2]) | (t[:, 0] == t[:, 2])


## Frame-rate round: the cell selves' (LOD / SLOD units, ids "c...") zero-area triangles are dropped at merge time
## (degenerate_mask). SLOD2-4 units carry 4-12 % of them (the game's strips and the grid snap of their far
## geometry), HD units 0-3 %. Only the cell selves take it (their key gains DEGEN_VERSION): no HD unit is
## re-merged, so a delta re-bakes the ~12 k self units and not the island's 183 k.
DEGEN_VERSION = 1


def write_qmesh(path: Path, surfaces: list[SurfaceAcc], drop_degenerate: bool = False) -> dict:
    """Unit mesh for the Godot bake: JSON header + Godot-encoded packed arrays.
    The bake stores it with Godot's compressed vertex format: 16-bit positions
    (on the world grid of ``qbox``, see pos_grid), octahedral normals, 16-bit
    UVs; custom channels as written. ``drop_degenerate``: zero-area triangles
    on that grid are left out (degenerate_mask)."""
    blobs = []
    head = {"surfaces": []}
    off = 0
    vb = 0
    dropped = 0
    allp = [p[0] for s in surfaces for p in s.prims if len(p[0])]
    qo, qq = (None, POS_Q0)
    if allp:
        lo = np.min([a.min(0) for a in allp], 0)
        hi = np.max([a.max(0) for a in allp], 0)
        if np.isfinite(lo).all() and np.isfinite(hi).all():
            qo, qq = pos_grid(lo, hi)
            head["qbox"] = [float(qo[0]), float(qo[1]), float(qo[2]), qq]
    for s in surfaces:
        for ch in s.chunks():
            pos = np.concatenate([p[0] for p in ch])
            if qo is not None:
                pos = snap_positions(pos, qq)
            nrm = np.concatenate([p[1] for p in ch])
            col = np.concatenate([p[2] for p in ch]).astype(np.float32) / 255.0
            uv = np.concatenate([p[3] for p in ch])
            extra = np.concatenate([p[4] for p in ch])
            lay = np.concatenate([p[5] for p in ch])
            idx, base = [], 0
            for p in ch:
                idx.append(p[6].astype(np.int64) + base)
                base += len(p[0])
            idx = np.concatenate(idx).astype(np.int32)
            if drop_degenerate and len(idx):
                dm = degenerate_mask(pos, idx)
                if dm.any():
                    dropped += int(dm.sum())
                    idx = np.ascontiguousarray(idx.reshape(-1, 3)[~dm].reshape(-1))
                if len(idx) == 0:
                    continue
            uv2 = np.concatenate([p[7] for p in ch]) if s.has_uv2 else None
            # step 1 round 26: the distance fade (absent when no primitive of the chunk fades)
            fd = None
            if s.has_fade and any(len(p) > 8 and p[8] is not None for p in ch):
                fd = np.concatenate([p[8] if len(p) > 8 and p[8] is not None else np.zeros((len(p[0]), 4), np.float16)
                                     for p in ch]).astype(np.float16)
            for nm, a in (("position", pos), ("normal", nrm), ("uv", uv)):
                if not np.isfinite(a).all():
                    raise ValueError(f"non-finite {nm} in {path.name}")
            ent = {"kind": KIND_NAMES[s.kind], "array": s.array, "verts": int(len(pos)), "tris": int(len(idx) // 3), "arrays": {},
                   "layers": int(lay.shape[1])}
            if s.arrays and len(s.arrays) > 1:
                ent["pages"] = list(s.arrays)   # pack v9: slot -> page (group_pages)
            arrays = [("vertex", V_VEC3, pos, len(pos)), ("normal", V_VEC3, nrm, len(pos)), ("color", V_COLOR, col, len(pos)),
                      ("uv", V_VEC2, uv, len(pos)), ("custom0", V_BYTES, extra, extra.size),
                      ("custom1", V_BYTES, lay, lay.nbytes), ("index", V_INT32, idx, len(idx))]
            if uv2 is not None:
                arrays.append(("uv2", V_VEC2, uv2, len(uv2)))   # detail UV scale (pack v8)
            if fd is not None:
                arrays.append(("custom2", V_BYTES, fd, fd.nbytes))   # step 1 round 26: distance fade
            for name, tid, a, cnt in arrays:
                bts = _var_blob(tid, cnt, a)
                bts += b"\0" * ((-len(bts)) % 4)
                ent["arrays"][name] = [off, len(bts)]
                blobs.append(bts)
                off += len(bts)
            mn, mx = pos.min(0), pos.max(0)
            ent["aabb"] = [mn.tolist(), mx.tolist()]
            # GPU: compressed position+normal 8 + uv 4, colour 4, custom0 4, custom1 4/8; 16-bit indices
            vb += len(pos) * (20 + 2 * lay.shape[1] + (4 if uv2 is not None else 0) + (8 if fd is not None else 0)) \
                + len(idx) * (2 if len(pos) <= 65535 else 4)
            head["surfaces"].append(ent)
    import zlib
    raw = b"".join(blobs)
    head["raw"] = len(raw)
    hj = json.dumps(head).encode()
    # zlib (fast level): the intermediates of the whole island are tens of GB raw
    data = struct.pack("<4sI", b"QMSZ", len(hj)) + hj + zlib.compress(raw, 1)
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)
    st = {"tris": sum(s["tris"] for s in head["surfaces"]), "verts": sum(s["verts"] for s in head["surfaces"]),
          "gpu_bytes": vb, "file_bytes": len(data),
          "aabb": _merge_aabb([s["aabb"] for s in head["surfaces"]])}
    if dropped:
        st["degenerate_dropped"] = dropped
    return st


def _merge_aabb(boxes):
    boxes = [b for b in boxes if b]
    if not boxes:
        return None
    mn = np.min([b[0] for b in boxes], 0)
    mx = np.max([b[1] for b in boxes], 0)
    return [mn.tolist(), mx.tolist()]


SANITIZED: dict = {}   # archetype -> vertices with non-finite data replaced / dropped (per worker)


def emissive_code(mult: float, night: bool) -> float:
    """Pack v3 emissive marker in CUSTOM1.y (otherwise a copy of the layer,
    >= 0): -(1 + q + 1024 * night), q = emissiveMultiplier x 8 in 0..1023;
    exact in half floats (integers up to 2048)."""
    q = int(min(max(round(mult * 8.0), 1), 1023))
    return -float(1 + q + (1024 if night else 0))


## Headset round 11-02: the map's UV animations (converter/uv_anims.py -> gamedata/quest/uv_anims.json): a surface of
## an archetype with a "<archetype>_uv_<material>" clip carries CUSTOM1.z = -(UVANIM_Z0 + slot) (exact in the halves up
## to 2047; above the timed masks' -(16 + i), the night-only -2 and the multiply decals' -1); the map shaders apply the
## slot's globalAnimUV rows (gta_uv_anim.gdshaderinc, filled by scripts/world/quest_uv_anims.gd). A surface that already
## carries a z code (detail map, night-only, timed, multiply decal) keeps it (none of the UV-animated ones checked does).
UVANIM_Z0 = 64
UVANIM_VERSION = 1
UVANIM_PATH = REPO_ROOT / "gamedata" / "quest" / "uv_anims.json"
_UVANIM: dict | None = None


def uv_anim_surfaces() -> dict[str, dict[str, int]]:
    """archetype -> {material index (str): slot} from uv_anims.json ({} without it)."""
    global _UVANIM
    if _UVANIM is None:
        try:
            _UVANIM = json.loads(UVANIM_PATH.read_text(encoding="utf-8")).get("surfaces", {}) if UVANIM_PATH.is_file() else {}
        except (OSError, ValueError):
            _UVANIM = {}
    return _UVANIM


def uv_anim_z(slot: int) -> float:
    return -float(UVANIM_Z0 + slot)


def merge_unit(gb, items: list, ao_power: float, collect_ground: bool = False, shadows: bool = False):
    """items: [(archetype name, drawable lod, xf (12 floats)[, tint row])] -> (surfaces,
    ground triangles or None). ``shadows``: the unit casts shadows (row 15: its
    shadow-only models become SHADOW surfaces, its colour-only cut-outs cast none)."""
    surfs: dict[tuple[int, str], SurfaceAcc] = {}
    ground = [] if collect_ground else None
    for it in items:
        name, lod, xf = it[0], it[1], it[2]
        # row 21: the placement's tint palette row (CEntityDef.tintValue); items
        # without it (previews) keep the material's tintPaletteSelector
        etint = it[3] if len(it) > 3 else None
        # step 1 round 26: the placement's distance-fade code (FADE_*; absent / 0: none)
        fcode = float(it[4]) if len(it) > 4 else 0.0
        # (6th element: the fade pivot; a family child measures its LOD entity's distance, as the
        # LOD model fading in does, so the two complementary dithers cover each other exactly)
        fpiv = it[5] if len(it) > 5 and it[5] is not None else xf[9:12]
        # env round 34: a merged time archetype's hour-mask index (TIMED_Z0; -1: none)
        tidx = int(it[6]) if len(it) > 6 else -1
        g = load_glb(name)
        if g is None:
            continue
        doc, binary = g
        mats = doc.get("materials", [])
        B = np.array([xf[0:3], xf[3:6], xf[6:9]], dtype=np.float64)
        o = np.array(xf[9:12], dtype=np.float64)
        try:
            NB = np.linalg.inv(B)
        except np.linalg.LinAlgError:
            continue
        # glTF front faces are counter-clockwise, Godot's clockwise (its glTF
        # importer reverses them too); a mirroring transform reverses once more
        flip = np.linalg.det(B) > 0
        for mesh in doc.get("meshes", []):
            mname = mesh.get("name", "")
            base, _, var = mname.partition(":")
            # row 15: the shadow-only models (":so", render mask 2: trees_shadow_proxy
            # crowns) as SHADOW surfaces, in units that cast shadows
            if base != lod or var not in (("", "ns", "so") if shadows else ("", "ns")):
                continue
            for prim in mesh["primitives"]:
                if "material" not in prim:
                    continue
                c = classify(mats[prim["material"]].get("extras", {}))
                if c is None:
                    continue
                kind, info = c
                if var == "so" or kind == SHADOW:
                    if var != "so" or kind not in (OPAQUE, CUTOUT, SHADOW):
                        continue   # (a proxy shader in a visible model; shadow-only blends / water / terrain)
                    if kind == OPAQUE:
                        info = dict(info, alpha_mult=4.0, vertex_alpha=False, shadow_arr=0)
                    kind = SHADOW
                # row 15: the colour-only cut-outs (":ns", render mask 253: the trees' leaf
                # cards) cast no shadow where the unit has the proxies (CUSTOM1.w = -1)
                no_cast = shadows and var == "ns" and kind == CUTOUT and not info.get("detail")
                at = prim["attributes"]
                pos = accessor_array(doc, binary, at["POSITION"]).astype(np.float64)
                n = len(pos)
                if n == 0:
                    continue
                nrm = accessor_array(doc, binary, at["NORMAL"]).astype(np.float64) if "NORMAL" in at else np.tile([0.0, 1.0, 0.0], (n, 1))
                uv = accessor_array(doc, binary, at["TEXCOORD_0"]) if "TEXCOORD_0" in at else np.zeros((n, 2), np.float32)
                c0 = accessor_array(doc, binary, at["COLOR_0"]) if "COLOR_0" in at else np.full((n, 4), 255, np.uint8)
                idx = accessor_array(doc, binary, prim["indices"]).astype(np.uint32)
                # non-finite input (seen: NaN UVs / normals in a few game meshes):
                # triangles touching a bad position are dropped, bad normals and
                # UVs replaced; counted per archetype
                badp = ~np.isfinite(pos).all(1)
                if badp.any():
                    t3 = idx.reshape(-1, 3)
                    idx = t3[~badp[t3].any(1)].reshape(-1)
                    pos = np.nan_to_num(pos)
                    SANITIZED[name] = SANITIZED.get(name, 0) + int(badp.sum())
                if not np.isfinite(nrm).all():
                    bad = ~np.isfinite(nrm).all(1)
                    nrm = np.where(bad[:, None], np.array([0.0, 1.0, 0.0]), nrm)
                    SANITIZED[name] = SANITIZED.get(name, 0) + int(bad.sum())
                if not np.isfinite(uv).all():
                    SANITIZED[name] = SANITIZED.get(name, 0) + int((~np.isfinite(uv).all(1)).sum())
                    uv = np.nan_to_num(uv, nan=0.0, posinf=0.0, neginf=0.0)
                if len(idx) == 0:
                    continue
                if kind == WATER_PROP:
                    wp = pos @ B + o
                    wn = np.tile([0.0, 1.0, 0.0], (n, 1))
                    if flip:
                        idx = idx.reshape(-1, 3)[:, [0, 2, 1]].reshape(-1)
                    ex = np.empty((n, 4), np.uint8)
                    ex[:, :3] = np.clip(np.array(info["fog"]) * 255 + 0.5, 0, 255).astype(np.uint8)
                    ex[:, 3] = int(min(max(info["spec"] / 16.0, 0.0), 1.0) * 255 + 0.5)
                    lw = np.tile(np.array([info["rscale"], info["rbump"], info["falloff"], info["rspeed"]], np.float32), (n, 1))
                    acc = surfs.get((WATER_PROP, ""))
                    if acc is None:
                        acc = surfs[(WATER_PROP, "")] = SurfaceAcc(WATER_PROP, "")
                    acc.add(wp, wn, np.full((n, 4), 255, np.uint8), np.nan_to_num(uv), ex, lw, idx)
                    continue
                # row 31: on the world grid's cell centres while still in float64 (the
                # float32 copy in SurfaceAcc then keeps them exactly; write_qmesh
                # re-snaps to its own q, the same cells where q = POS_Q0)
                wp = snap_positions(pos @ B + o, POS_Q0).astype(np.float64)
                # normals take the inverse transpose of the placement: positions are
                # row vectors (p @ B, i.e. M = B^T), so n' = n @ (B^-1)^T. Packs
                # before MERGE_VERSION 9 used n @ B^-1, the inverse rotation: every
                # entity turned by theta had its normals turned by -theta (2 theta
                # off; facades facing away from the sun lit, step 2 round 7)
                wn = nrm @ NB.T
                ln = np.linalg.norm(wn, axis=1, keepdims=True)
                ln[ln < 1e-8] = 1
                wn /= ln
                if info["shader"].startswith("trees_lod"):
                    wn = crown_normals(wp, idx)   # row 59
                if flip:
                    idx = idx.reshape(-1, 3)[:, [0, 2, 1]].reshape(-1)
                ao = np.power(c0[:, 0].astype(np.float32) / 255.0, ao_power)
                col = np.full((n, 4), 255, np.uint8)
                # integer shift of the primitive's UVs (tiling unchanged): keeps the
                # range small for the 16-bit compressed UVs
                uv = uv - np.floor(uv.mean(0)) if n else uv
                spec, falloff = info.get("spec", 0.0), info.get("falloff", 20.0)
                uv2 = None
                if kind == TERRAIN:
                    array, lay = gb.terrain(info["layers"])
                    lk = gb.full(info["lookup"], 64) if info.get("lookup") else None
                    w = terrain_weights(doc, binary, at, c0, lk, info["shader"])
                    # blend_mode 1 (gta_terrain): pa = b, pb = g
                    col[:, 0] = np.clip(w[:, 1] * 255 + 0.5, 0, 255)
                    col[:, 1] = np.clip(w[:, 0] * 255 + 0.5, 0, 255)
                    layers = np.tile(np.array(lay, np.float32), (n, 1))
                else:
                    arr = 0 if kind == OPAQUE else int(info.get("shadow_arr", 1))
                    array, li = gb.layer(arr, info.get("diffuse"))
                    if info.get("bump") and kind in (OPAQUE, CUTOUT, BLEND):
                        gb.bump(info.get("diffuse"), info["bump"], info.get("bumpiness", 1.0))   # row 17
                    # pack v8: x layer, y emissive code, z detail index + 1 (0: none), w detail intensity
                    # (z < 0: -1 multiply decal (row 51), -2 night-only geometry (rows 30 / 39);
                    # w = -1: casts no shadow (row 15))
                    layers = np.zeros((n, 4), np.float32)
                    layers[:, 0] = li
                    if info.get("emissive", 0.0) > 0.0:
                        layers[:, 1] = emissive_code(info["emissive"], info.get("night", False))
                    if kind == BLEND and info.get("multiply"):
                        layers[:, 2] = -1.0   # row 51: multiply decal (quest_blend v_mul)
                    if info.get("detail") and kind in (OPAQUE, CUTOUT) and not info.get("night_only"):
                        di, dk, su, sv = info["detail"]
                        layers[:, 2] = di + 1
                        layers[:, 3] = dk
                        uv2 = np.tile(np.array([su, sv], np.float32), (n, 1))
                    if info.get("night_only") and kind in (OPAQUE, CUTOUT, BLEND):
                        layers[:, 2] = -2.0   # rows 30 / 39: collapsed by the map shaders while gta_night is 0
                    if tidx >= 0 and kind in (OPAQUE, CUTOUT, BLEND):
                        layers[:, 2] = timed_z(tidx)   # env round 34: collapsed while its mask is off (gta_timed_on)
                    uvs = uv_anim_surfaces().get(name.lower(), {}).get(str(prim["material"]))
                    if uvs is not None and kind in (OPAQUE, CUTOUT, BLEND) and not layers[:, 2].any():
                        layers[:, 2] = uv_anim_z(int(uvs))   # headset round 11-02: its UV clip (gta_uv_anim)
                    if no_cast:
                        layers[:, 3] = -1.0
                    elif info.get("cloth_sway") and kind == CUTOUT and not info.get("detail"):
                        # step 1 round 29: w = 2 + sway weight (quest_cutout: w >= 2 sways with the wind)
                        layers[:, 3] = 2.0 + c0[:, 2].astype(np.float32) / 255.0
                    if info.get("spec_tex"):
                        sm = gb.small(info["spec_tex"])
                        if sm is not None:
                            m = np.asarray(info["spec_mask"], np.float32)
                            s = sm[:, :, :3].reshape(-1, 3).astype(np.float32).mean(0) / 255.0
                            spec *= float(s @ m)
                            falloff *= max(float(sm[:, :, 3].mean()) / 255.0, 0.05)
                    if info.get("tint"):
                        col[:, :3] = _srgb_tint(gb.top(info["tint"]), info["tint_sel"] if etint is None else float(etint),
                                                tint_column(doc, binary, at, c0, info))
                    elif info.get("vertex_rgb"):
                        col[:, :3] = linear_to_srgb8(c0[:, :3])   # row 24: decal_dirt's colour
                    elif info.get("hf") and "TEXCOORD_1" in at:
                        # grass_fur: DiffuseHfSampler on UV1, sampled per vertex as the tint (sRGB)
                        hf = gb.full(info["hf"], 64)
                        if hf is not None:
                            u1 = np.nan_to_num(accessor_array(doc, binary, at["TEXCOORD_1"]), nan=0.0, posinf=0.0, neginf=0.0)
                            h, ww = hf.shape[:2]
                            px = np.mod(np.floor(u1[:, 0] * ww).astype(np.int64), ww)
                            py = np.mod(np.floor(u1[:, 1] * h).astype(np.int64), h)
                            col[:, :3] = hf[py, px, :3]
                    am = info.get("alpha_mult", 1.0)
                    va = c0[:, 3].astype(np.float32) / 255.0 if info.get("vertex_alpha", True) else np.ones(n, np.float32)
                    col[:, 3] = np.clip(va * am / 4.0 * 255 + 0.5, 0, 255)
                specular = min(max(spec * 0.5, 0.0), 1.0)
                rough = min(max((2.0 / (max(falloff, 1.0) + 2.0)) ** 0.25, 0.05), 1.0)
                extra = np.empty((n, 4), np.uint8)
                extra[:, 0] = np.clip(ao * 255 + 0.5, 0, 255)
                extra[:, 1] = int(rough * 255 + 0.5)
                extra[:, 2] = int(specular * 255 + 0.5)
                # 255 = decal; otherwise the artificial ambient occlusion (vertex colour g) x 254
                extra[:, 3] = 255 if info.get("decal") else np.clip(c0[:, 1].astype(np.float32) * (254.0 / 255.0) + 0.5, 0, 254)
                acc = surfs.get((kind, array))
                if acc is None:
                    acc = surfs[(kind, array)] = SurfaceAcc(kind, array)
                fd = fade_array(wp, fpiv, fcode) if abs(fcode) >= FADE_MIN and kind != SHADOW else None
                acc.add(wp, wn, col, uv, extra, layers, idx, uv2, fd)
                if ground is not None and kind in (OPAQUE, TERRAIN):
                    t = idx.reshape(-1, 3)
                    ground.append(wp[t].astype(np.float32))
    return surfs, ground


def heightfield(tris: list[np.ndarray], x0: float, z0: float, size: float, step: float) -> np.ndarray | None:
    """Max height of upward-facing surfaces on a grid (Godot x/z from (x0, z0)),
    for the walkable test's collision. Walls come out as steep steps."""
    if not tris:
        return None
    t = np.concatenate(tris)  # (n, 3, 3) Godot coords
    e1 = t[:, 1] - t[:, 0]
    e2 = t[:, 2] - t[:, 0]
    nrm = np.cross(e1, e2)
    ln = np.linalg.norm(nrm, axis=1)
    ok = ln > 1e-9
    t, nrm, ln = t[ok], nrm[ok], ln[ok]
    up = np.abs(nrm[:, 1] / ln) > 0.5
    t = t[up]
    nn = int(round(size / step)) + 1
    hf = np.full((nn, nn), -np.inf, np.float32)
    if len(t) == 0:
        return None
    xmin = np.floor((t[:, :, 0].min(1) - x0) / step).astype(np.int64)
    xmax = np.ceil((t[:, :, 0].max(1) - x0) / step).astype(np.int64)
    zmin = np.floor((t[:, :, 2].min(1) - z0) / step).astype(np.int64)
    zmax = np.ceil((t[:, :, 2].max(1) - z0) / step).astype(np.int64)
    small = ((xmax - xmin) <= 1) & ((zmax - zmin) <= 1)
    # small triangles: splat their vertices
    sv = t[small].reshape(-1, 3)
    ix = np.round((sv[:, 0] - x0) / step).astype(np.int64)
    iz = np.round((sv[:, 2] - z0) / step).astype(np.int64)
    m = (ix >= 0) & (ix < nn) & (iz >= 0) & (iz < nn)
    np.maximum.at(hf, (iz[m], ix[m]), sv[m, 1])
    # larger triangles: grid points inside (barycentric)
    for tri, a, b, c, d in zip(t[~small], xmin[~small], xmax[~small], zmin[~small], zmax[~small]):
        a, b, c, d = max(a, 0), min(b, nn - 1), max(c, 0), min(d, nn - 1)
        if a > b or c > d:
            continue
        gx, gz = np.meshgrid(np.arange(a, b + 1) * step + x0, np.arange(c, d + 1) * step + z0)
        p0, p1, p2 = tri
        den = (p1[2] - p2[2]) * (p0[0] - p2[0]) + (p2[0] - p1[0]) * (p0[2] - p2[2])
        if abs(den) < 1e-9:
            continue
        l0 = ((p1[2] - p2[2]) * (gx - p2[0]) + (p2[0] - p1[0]) * (gz - p2[2])) / den
        l1 = ((p2[2] - p0[2]) * (gx - p2[0]) + (p0[0] - p2[0]) * (gz - p2[2])) / den
        l2 = 1 - l0 - l1
        inside = (l0 >= -1e-4) & (l1 >= -1e-4) & (l2 >= -1e-4)
        if not inside.any():
            continue
        hy = l0 * p0[1] + l1 * p1[1] + l2 * p2[1]
        sub = hf[c:d + 1, a:b + 1]
        np.maximum(sub, np.where(inside, hy, -np.inf).astype(np.float32), out=sub)
    valid = np.isfinite(hf)
    if not valid.any():
        return None
    hf[~valid] = float(hf[valid].min())
    return hf


def scan_units(job: dict) -> dict:
    """Worker, pass 1: the texture layers each unit needs."""
    out = {}
    for u in job["units"]:
        rec = Recorder(job["tex_max"])
        try:
            merge_unit(rec, u["items"], job["ao_power"], shadows=bool(u.get("shadow")))
        except Exception as ex:  # noqa: BLE001
            out[u["id"]] = {"error": f"{type(ex).__name__}: {ex}"}
            continue
        out[u["id"]] = sorted(rec.refs, key=str)
    return out


MERGE_VERSION = 14   # bump when merge_unit / write_qmesh output changes (5: pack v3 emissive + artificial AO; 6: normal-only / AO-only decals skipped; 7: pack v8 detail maps / water props / grass colour, 4 custom1 halves; 8: pack v9 grouped pages; 9: placement normals by the inverse transpose; 10: trees*_tnt tints from colour1.b, terrain weights mask x (1 - a0) + colour1 x a0, blend surfaces in first-use order; 11: spec_decal / decal_spec_only / reflect_decal not drawn; 12 (PACK_REBUILD_QUEUE builder A): world-grid positions + qbox (row 31), plaster / peel multiply decals (51), entity tint rows (21), decal_dirt / decal_amb_only / no mirror_decal (24-26), trees_lod crown normals (59), SHADOW proxies + leaf no-cast (15), night-only geometry (30 / 39), normal-map records (17); 13: perf round 1, blend surfaces grouped in first-use order (GROUP_BLEND); 14: world-pack round, every unit re-merged and re-baked once so none keeps a surface baked without a material (stability round 7: v13 variant units such as s4485d7), with the attach_orphans rule and the manifest "merge" field)

## Pack v9: a unit's surfaces of one kind share up to GROUP_PAGES texture
## pages (one draw instead of one per page; at Forum Drive 5-80 surfaces per
## unit). The map shaders bind the pages as albedo_tex, albedo_tex1 ..
## albedo_tex7 and read the slot from the layer: layer + SLOT_STRIDE x slot
## (exact in half floats: at most 127 + 128 x 7 = 1023 < 2048). 1 = v8 surfaces.
GROUP_PAGES = 8
SLOT_STRIDE = 128
GROUP_KINDS = (OPAQUE, CUTOUT, TERRAIN, SHADOW)
## Perf round 1 (MERGE_VERSION 13): alpha-blended surfaces are grouped too, but
## only page runs that are consecutive in first-use order, each bundle's
## primitives page by page in that order: a surface draws its triangles in index
## order, so the decals stack exactly as the separate per-page surfaces did (grouped
## by kind and sorted, the planter shadows at Forum Drive were lost; pack v9).
## 2-31 blend surfaces per HD unit (Forum Drive's s14991d0: 16 + 12 others) -> 1-4.
GROUP_BLEND = True


def _bundle(kind: int, bundle: list[str], surfs: dict) -> SurfaceAcc:
    g = SurfaceAcc(kind, bundle[0], list(bundle))
    cols = slice(0, 4) if kind == TERRAIN else slice(0, 1)
    for slot, array in enumerate(bundle):
        src = surfs[(kind, array)]
        g.has_uv2 = g.has_uv2 or src.has_uv2
        g.has_fade = g.has_fade or src.has_fade
        for p in src.prims:
            lay = p[5].astype(np.float32)
            if lay.size and float(lay[:, cols].max()) >= SLOT_STRIDE:
                raise ValueError(f"layer {lay[:, cols].max():.0f} of page {array} >= {SLOT_STRIDE}")
            if slot:
                lay[:, cols] += SLOT_STRIDE * slot
            g.prims.append(p[:5] + (lay.astype(np.float16),) + p[6:])
        g.n += src.n
    return g


def group_pages(surfs: dict, per: int = GROUP_PAGES, group_blend: bool | None = None) -> list[SurfaceAcc]:
    """(kind, page) surfaces -> grouped surfaces: per kind, its pages in bundles
    of at most ``per``; each primitive's layer(s) get ``SLOT_STRIDE x slot``.
    Surfaces without a page (water, water props) stay as they are. Blend
    surfaces come first, in the order merge_unit met their pages, bundled
    in that order (``group_blend``, GROUP_BLEND) or one per page."""
    if group_blend is None:
        group_blend = GROUP_BLEND
    out: list[SurfaceAcc] = []
    by_kind: dict[int, list[str]] = {}
    # step 1 round 14: the blend surfaces keep the order in which merge_unit met
    # their pages (the dict's insertion order: placement by placement, each
    # drawable's geometries in their own order, the order GTA draws a drawable's
    # decals in). Sorted by page name, a later decal could draw under an earlier
    # one: Sandy's graffiti (cs4_10_decal_store rnbj_rivgraf_0002 / rnos_graf_0002,
    # geometries 5-6) went under the wall overlay of geometry 0 and Paleto's
    # APARTMENT FOR RENT sign under the plaster patch; the game shows them on top.
    blend_first = [k for k in surfs if k[0] == BLEND and k[1]]
    if group_blend and per > 1:
        pages = [k[1] for k in blend_first]
        for b in range(0, len(pages), per):
            out.append(_bundle(BLEND, pages[b:b + per], surfs) if len(pages[b:b + per]) > 1 else surfs[(BLEND, pages[b])])
        rest = sorted(k for k in surfs if not (k[0] == BLEND and k[1]))
    else:
        rest = blend_first + sorted(k for k in surfs if not (k[0] == BLEND and k[1]))
    for kind, array in rest:
        if not array or per <= 1 or kind not in GROUP_KINDS:
            out.append(surfs[(kind, array)])
        else:
            by_kind.setdefault(kind, []).append(array)
    for kind, arrays in sorted(by_kind.items()):
        for b in range(0, len(arrays), per):
            out.append(_bundle(kind, arrays[b:b + per], surfs))
    return out


_CLOTH_MTIMES: dict | None = None


def _cloth_mtimes() -> dict:
    """step 1 round 29: cloth archetype -> its glb's mtime (cloth_reexport.py writes the list,
    _tools/cache/cloth_archetypes.json); the merge cache does not key on glbs otherwise."""
    global _CLOTH_MTIMES
    if _CLOTH_MTIMES is None:
        _CLOTH_MTIMES = {}
        from gta5.paths import cache_dir
        lp = cache_dir() / "cloth_archetypes.json"
        if lp.is_file():
            import build_scene as bs
            for n in json.loads(lp.read_text()):
                g = bs.MODEL_DIR / f"{n}.glb"
                if g.is_file():
                    _CLOTH_MTIMES[n] = g.stat().st_mtime_ns
    return _CLOTH_MTIMES


def _unit_key(u: dict, mapping: dict, refs: list) -> str:
    import hashlib
    h = hashlib.md5()
    cm = _cloth_mtimes()
    cloth = sorted({(it[0], cm[it[0]]) for it in u["items"] if it[0] in cm})
    # headset round 11-02: a unit with UV-animated surfaces re-merges when their slots change (the others keep their key)
    uva = uv_anim_surfaces()
    uvk = sorted({(it[0], json.dumps(uva[it[0].lower()], sort_keys=True)) for it in u["items"] if it[0].lower() in uva})
    h.update(json.dumps([MERGE_VERSION, u["items"], bool(u.get("shadow")), refs,
                         [mapping[tuple(r) if r[0] == "t" else ("T", tuple(r[1]))] for r in refs]]
                        + ([cloth] if cloth else [])
                        + ([["uvanim", UVANIM_VERSION, uvk]] if uvk else [])
                        + ([["degen", DEGEN_VERSION]] if drops_degenerate(u) else []), default=str).encode())
    return h.hexdigest()


def drops_degenerate(u: dict) -> bool:
    """Frame-rate round: the units whose zero-area triangles are dropped (DEGEN_VERSION): cell selves."""
    return DROP_DEGENERATE and str(u.get("id", "")).startswith("c")


# QC_DEGENERATE=0: keep every unit's triangles (and keys) as before
DROP_DEGENERATE = os.environ.get("QC_DEGENERATE", "1") != "0"


def merge_units(job: dict) -> dict:
    """Worker, pass 2: merges units with the global page map -> qmesh files.
    Incremental: a unit whose key (items, texture slots, merge version) matches
    the one stored next to its qmesh is not rebuilt."""
    res = {}
    pm = PageMap(job["tex_max"], job["mapping"])
    for u in job["units"]:
        try:
            qp = SRC_MESH / f"{u['id']}.qmesh"
            kp = qp.with_suffix(".key")
            key = _unit_key(u, job["mapping"], u.get("refs", []))
            # unchanged: same key, and its qmesh still there (or, when the bake
            # consumed it on a low disk, its baked .res)
            if (qp.is_file() or (QUEST_DIR / "m" / f"{u['id']}.res").is_file()) and kp.is_file():
                old = json.loads(kp.read_text())
                if old.get("key") == key:
                    res[u["id"]] = dict(old["stats"], cached=True)
                    continue
            SANITIZED.clear()
            pm.bumps = {}
            surfs, _ground = merge_unit(pm, u["items"], job["ao_power"], shadows=bool(u.get("shadow")))
            st = write_qmesh(qp, group_pages(surfs), drop_degenerate=drops_degenerate(u))
            st["pages"] = sorted({k[1] for k in surfs if k[1]})   # (water props: no page)
            if pm.bumps:
                st["bumps"] = dict(sorted(pm.bumps.items()))   # row 17: diffuse -> [normal map, bumpiness]
            if SANITIZED:
                st["sanitized"] = dict(SANITIZED)
            kp.write_text(json.dumps({"key": key, "stats": st}))
            res[u["id"]] = st
        except Exception as ex:  # noqa: BLE001
            res[u["id"]] = {"error": f"{type(ex).__name__}: {ex}\n{traceback.format_exc()[-800:]}"}
    return res


# ---------------------------------------------------------------------------
# driver


def plan(ms, cfg: Config, jobs: int, log=print) -> dict:
    import build_scene as bs

    t_g = time.time()
    nodes = gather(ms, cfg, log)
    cells, subs = build_cells(nodes)
    STAGE_TIMES["gather_cells"] = round(time.time() - t_g, 1)
    log(f"cells: {len(cells)} ({', '.join(f'L{l} {sum(1 for c in cells if c.level == l)}' for l in range(1, TOP + 1))}), "
        f"HD sub-chunks {len(subs)}")
    need = sorted({n.arch for n in nodes if n.included and not n.drop})
    log(f"archetypes needed: {len(need)}; exporting the missing ones ...")
    t0 = time.time()
    exp = bs.export_all(need, jobs)
    failed = [h for h, v in exp.items() if "error" in v]
    if failed:
        # exports that failed in the pool are retried one at a time (seen: 41 of
        # 59,812 failed in parallel and all exported cleanly when retried)
        bs._worker_init()
        for h in failed:
            exp[h] = bs.export_one(h)
        failed = [h for h, v in exp.items() if "error" in v]
    for h in failed:
        log(f"  EXPORT FAILED {bs.arch_name(h, ms.idx)}: {exp[h]['error']}")
    log(f"  export done in {time.time() - t0:.0f}s, {len(failed)} archetypes failed")
    if failed and not cfg.allow_failures:
        raise SystemExit(f"{len(failed)} archetypes failed to export (see above); --allow-failures to continue")
    STAGE_TIMES["export"] = round(time.time() - t0, 1)
    names = {h: (v.get("name") or bs.arch_name(h, ms.idx)) for h, v in exp.items() if "error" not in v}
    info = load_arch_info(names)
    # step 1 round 19: LOD families switched per variant (children gathered in one sub-chunk)
    fams = lod_families(nodes, cells, subs, info, max(cfg.hd_variants), log)

    def _aabb(n: Node):
        a = ms.idx.archetypes.get(n.arch)
        return entity_aabb(n.xf, a["bb_min"], a["bb_max"]) if a else None

    attach_orphans(fams, nodes, subs, info, _aabb, log)
    fam_of = {k: f for f in fams.values() for k in f.kids + f.attached}
    attached_ids = {k for f in fams.values() for k in f.attached}
    home_lods: dict[int, list] = {}
    for f in fams.values():
        home_lods.setdefault(f.home, []).append(f)
    # step 1 round 20: level-2 cells open by their LOD entities' lodDist x 1.5
    level2_open_radius(cells, nodes)
    if TOP_PER_ENTITY:
        top_open_radius(cells, nodes)

    def aabb_of(n: Node):
        a = ms.idx.archetypes.get(n.arch)
        if not a:
            return None
        return entity_aabb(n.xf, a["bb_min"], a["bb_max"])

    units: dict[str, dict] = {}

    def lod_tris(h: int, lod: str) -> int:
        return sum(v for k, v in info[h].get("lods", {}).items() if k.split(":")[0] == lod and not k.endswith(":so"))

    def add_unit(uid: str, gid: str, size: int, picks, shadow: bool, **extra) -> str | None:
        """picks: [(node id, drawable lod)]"""
        # (row 21: + the placement's tint palette row)
        # (step 1 round 26: + the distance-fade code when it is not 0; the other items keep their key)
        items = [(names[nodes[nid].arch], p[1], nodes[nid].xf, nodes[nid].tint) + ((float(p[2]),) if len(p) > 2 and p[2] else ())
                 + ((list(p[3]),) if len(p) > 3 and p[3] is not None and len(p) > 2 and p[2] else ())
                 for p in picks for nid in (p[0],)]
        if not items:
            return None
        # env round 34: a 5-element pick (node, lod, fade, pivot, timed mask index) keeps the index as the 7th item field
        items = [it if len(p) < 5 else (it[:4] + ((float(p[2] or 0.0)), (list(p[3]) if p[3] is not None else None), int(p[4])))
                 for it, p in zip(items, picks)]
        u = {"id": uid, "items": items, "shadow": shadow, **extra}
        units[uid] = u
        return uid

    # env round 34: the time archetypes' hour masks merged into their owner's unit (timed_mask_table); the others keep
    # their own timed units (one per mask) as before
    tmasks = timed_mask_table(nodes) if TIMED_MERGE else []
    tindex = {m: i for i, m in enumerate(tmasks)}

    def timed_picks(ids: list, dist: float) -> list:
        out = []
        for mask, tids in group_timed(nodes, ids).items():
            if mask not in tindex:
                continue
            for nid in tids:
                if nodes[nid].arch in info:
                    lod = pick_lod(info[nodes[nid].arch], dist)
                    if lod is not None:
                        out.append((nid, lod, 0.0, None, tindex[mask]))
        return out

    def budgeted(ns: list[int], dist: float, drop_below: float, budget: int, families: list | None = None,
                 reach: dict | None = None, preach: dict | None = None, fades: bool = False,
                 next_v: float = float("inf"), box_diag: float = 0.0) -> list:
        """The game's drawable LOD per entity at ``dist``; while the sum is over
        ``budget`` triangles, the entity whose next coarser LOD saves the most
        steps down (Quest budget: LOD bias on the heaviest pieces first).
        ``families`` (an HD sub-chunk's, ``lod_families``): past a family's
        childLodDist its LOD model is drawn instead of its children.
        ``reach`` (node id -> m, ``box_reach``): the drawable LOD is picked at
        ``dist`` minus the entity's reach out of the variant box; ``preach``
        (node id -> m): its position's distance to that box, taken off
        ``drop_below`` for the distance cuts and the family switch (a camera v
        from the box is at least v - preach from the position).
        ``fades`` (step 1 round 26, the HD variants): each pick gets its distance-
        fade code (FADE_*, family_fade): orphans fade out over the FADE_BAND m past
        their lodDist; a family cross-fades over the FADE_BAND m past its
        childLodDist in every variant whose distance range (``drop_below`` minus
        the LOD entity's distance to the box .. ``next_v`` + ``box_diag``: the next
        variant's distance plus the box diagonal) can reach that band, its
        children and its LOD model both drawn there."""
        import heapq
        picks = []
        pick_fam = []   # per pick: (family LOD id, is its model) or None (Paleto shop-row hole: lone_fade_codes)
        pr = preach or {}
        for nid in ns:
            n = nodes[nid]
            v = drop_below - pr.get(nid, 0.0)
            if n.drop or n.hours or n.eset or n.arch not in info or (
                    v > 0 and nid not in attached_ids and hd_dropped(n, v, ms.idx.archetypes.get(n.arch))):
                continue
            f = fam_of.get(nid)
            code = 0.0
            piv = None
            if f is not None:
                vf = drop_below - pr.get(f.lod, 0.0)
                if fades:
                    kids_in, kcode, _p_in, _pcode = family_fade(vf, next_v + box_diag, f.child_lod_dist)
                    if not kids_in:
                        continue
                    code = kcode
                    piv = tuple(float(v) for v in nodes[f.lod].xf[9:12]) if kcode else None
                elif variant_switched(vf, f.child_lod_dist):
                    continue
            elif fades:
                code = fade_far(n)
            lod = pick_lod(info[n.arch], max(0.0, dist - reach.get(nid, 0.0)) if reach else dist)
            if lod is not None:
                picks.append([nid, lod, code, piv])
                pick_fam.append((f.lod, False) if f is not None else None)
        for f in families or ():
            vf = drop_below - pr.get(f.lod, 0.0)
            if fades:
                _k_in, _kcode, p_in, pcode = family_fade(vf, next_v + box_diag, f.child_lod_dist)
            else:
                p_in, pcode = variant_switched(vf, f.child_lod_dist), 0.0
            if p_in:
                lod = pick_lod(info[nodes[f.lod].arch], max(0.0, dist - reach.get(f.lod, 0.0)) if reach else dist)
                if lod is not None:
                    picks.append([f.lod, lod, pcode])
                    pick_fam.append((f.lod, True))
        if fades:
            lone_fade_codes(picks, pick_fam)
        total = sum(lod_tris(nodes[p[0]].arch, p[1]) for p in picks)
        heap = []

        def push(i: int) -> None:
            nid, lod = picks[i][0], picks[i][1]
            h = nodes[nid].arch
            have = [l for l in LOD_NAMES if lod_tris(h, l) > 0]
            j = LOD_NAMES.index(lod)
            nxt = next((l for l in LOD_NAMES[j + 1:] if l in have), None)
            if nxt is not None:
                save = lod_tris(h, lod) - lod_tris(h, nxt)
                if save > 0:
                    heapq.heappush(heap, (-save, i, nxt))

        for i in range(len(picks)):
            push(i)
        while total > budget and heap:
            neg, i, nxt = heapq.heappop(heap)
            picks[i][1] = nxt
            total += neg
            push(i)
        return [tuple(x) if fades else (x[0], x[1]) for x in picks]

    last = len(cfg.hd_variants) - 1
    for s in subs:
        x0 = s.grid[0] * GRID[0]
        # Godot z = -GTA y: the sub-chunk spans z in [-(gy+1)*g, -gy*g]
        z0 = -(s.grid[1] + 1) * GRID[0]
        col = (x0, z0, GRID[0])
        # HD arrays per level-1 cell: shared by its sub-chunks; only open cells' textures are resident
        c1 = cells[s.cell]
        gid = f"h{c1.id}"
        # step 1 round 19: the variant is picked by the distance to the placements'
        # positions (and the families' LOD entities'), each entity's drawable LOD
        # at that distance minus its reach out of the box
        # (the box of the families' LOD entities where the sub-chunk is a family's
        # home: their hand-over follows the game's distance to the LOD entity;
        # everything else is held back by its own reach out of that box)
        hl = home_lods.get(s.id) or []
        s.pbox = position_box([nodes[f.lod].xf[9:12] for f in hl] if hl else [nodes[i].xf[9:12] for i in s.nodes])
        reach, preach = {}, {}
        for i in list(s.nodes) + [f.lod for f in hl]:
            b = aabb_of(nodes[i])
            reach[i] = box_reach(b[0], b[1], s.pbox) if b is not None else float("inf")
            q = nodes[i].xf[9:12]
            preach[i] = box_reach(q, q, s.pbox)
        diag = float(np.linalg.norm(np.subtract(s.pbox[1], s.pbox[0]))) if s.pbox else 0.0
        nxt = list(cfg.hd_variants[1:]) + [float("inf")]
        picks = [set(budgeted(s.nodes, d, d, cfg.hd_budget[vi], hl, reach, preach, fades=cfg.fades,
                              next_v=nxt[vi] + VARIANT_HYSTERESIS, box_diag=diag))
                 for vi, d in enumerate(cfg.hd_variants)]
        # entities drawn the same in every variant are stored once (core); each
        # variant adds only what differs (delta)
        core = set.intersection(*picks)
        s.core = add_unit(f"s{s.id}c", gid, cfg.tex_max, sorted(core) + timed_picks(s.nodes, 0.0), shadow=True, sub=s.id,
                          ground=True, collision=col)
        s.units = []
        prev, prev_uid = None, None
        for vi in range(len(picks)):
            delta = sorted(picks[vi] - core)
            if delta == prev:
                s.units.append(prev_uid)
                if vi == last and prev_uid in units:
                    units[prev_uid].update(sub=s.id, ground=True, collision=col)
                continue
            uid = add_unit(f"s{s.id}d{vi}", gid, cfg.tex_max, delta, shadow=True,
                           **({"sub": s.id, "ground": True, "collision": col} if vi == last else {}))
            s.units.append(uid)
            prev, prev_uid = delta, uid
        s.timed = []
        for k, (mask, ids) in enumerate(group_timed(nodes, s.nodes).items()):
            tp = [(nid, pick_lod(info[nodes[nid].arch], 0.0)) for nid in ids if nodes[nid].arch in info]
            if mask in tindex:
                continue   # env round 34: merged into the core unit (timed_picks)
            uid = add_unit(f"s{s.id}t{k}", gid, cfg.tex_max, [x for x in tp if x[1] is not None], shadow=False)
            if uid:
                s.timed.append([uid, mask])
        s.sets = []
        for k, (key, ids) in enumerate(group_sets(nodes, s.nodes).items()):
            sp = [(nid, pick_lod(info[nodes[nid].arch], 0.0)) for nid in ids if nodes[nid].arch in info]
            uid = add_unit(f"s{s.id}e{k}", gid, cfg.tex_max, [x for x in sp if x[1] is not None], shadow=True)
            if uid:
                s.sets.append([uid, key])
        boxes = [aabb_of(nodes[i]) for i in s.nodes]
        s.aabb = _merge_aabb([[b[0].tolist(), b[1].tolist()] for b in boxes if b is not None])
    for c in cells:
        if c.nodes:
            picks = budgeted(c.nodes, cfg.level_dist[c.level], 0.0, 1 << 30)
            # a cell's own (LOD/SLOD) meshes share one array with its siblings: LOD
            # texture atlases cover whole blocks
            size = cfg.tex_max
            c.self_unit = add_unit(f"c{c.id}", f"p{c.parent if c.parent >= 0 else c.id}", size,
                                   list(picks) + timed_picks(c.nodes, cfg.level_dist[c.level]), shadow=False)
            c.timed = []
            for k, (mask, ids) in enumerate(group_timed(nodes, c.nodes).items()):
                if mask in tindex:
                    continue   # env round 34: merged into the self unit
                tp = [(nid, pick_lod(info[nodes[nid].arch], cfg.level_dist[c.level])) for nid in ids if nodes[nid].arch in info]
                uid = add_unit(f"c{c.id}t{k}", f"p{c.parent if c.parent >= 0 else c.id}", size,
                               [x for x in tp if x[1] is not None], shadow=False)
                if uid:
                    c.timed.append([uid, mask])
    # bounds bottom-up
    for c in sorted(cells, key=lambda c: c.level):
        boxes = []
        for nid in c.nodes:
            b = aabb_of(nodes[nid])
            if b is not None:
                boxes.append([b[0].tolist(), b[1].tolist()])
        boxes += [subs[i].aabb for i in c.subs if subs[i].aabb]
        boxes += [cells[i].aabb for i in c.children if cells[i].aabb]
        c.aabb = _merge_aabb(boxes)
    return {"nodes": nodes, "cells": cells, "subs": subs, "units": units, "families": fams, "timed_masks": tmasks}


def unit_tile(u: dict, size: float = PAGE_TILE) -> tuple[int, int]:
    """Streaming tile of a unit (texture page home): mean placement position."""
    xs = [it[2][9] for it in u["items"]]
    zs = [it[2][11] for it in u["items"]]
    x, y = (sum(xs) / len(xs), -sum(zs) / len(zs)) if xs else (0.0, 0.0)
    return int(math.floor(x / size)), int(math.floor(y / size))


def run_units(units: dict, cfg: Config, jobs: int, levels: dict | None = None, log=print) -> dict:
    """Scan -> global texture pages -> merge -> page strips. Every texture is
    stored once in the full-resolution pages (its page is chosen by the tile
    that uses it first, in streaming order from the spawn outwards); the
    distant rings' meshes (``levels``: unit -> pack level, DISTANT_SHIFT) use
    their own reduced pages instead."""
    levels = levels or {}
    SRC_MESH.mkdir(parents=True, exist_ok=True)
    SRC_TEX.mkdir(parents=True, exist_ok=True)
    sx, sy = cfg.spawn[0], cfg.spawn[1]
    order = sorted(units.values(), key=lambda u: (abs(unit_tile(u)[0] * PAGE_TILE - sx) + abs(unit_tile(u)[1] * PAGE_TILE - sy),
                                                   unit_tile(u), u["id"]))
    batches: dict = {}   # work batches (512 m: workers reuse their model cache)
    for u in order:
        batches.setdefault(unit_tile(u, 512.0), []).append(u)
    t0 = time.time()
    refs: dict = {}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        futs = [ex.submit(scan_units, {"units": [{"id": u["id"], "items": u["items"], "shadow": u.get("shadow", False)} for u in b],
                                       "tex_max": cfg.tex_max, "ao_power": cfg.ao_power}) for b in batches.values()]
        for f in as_completed(futs):
            refs.update(f.result())
    bad = [k for k, v in refs.items() if isinstance(v, dict)]
    log(f"  scanned {len(refs)} units ({time.time() - t0:.0f}s), {len(bad)} failed")
    STAGE_TIMES["scan"] = round(time.time() - t0, 1)
    tex = TexBase(cfg.tex_max)
    shift_of = {u["id"]: DISTANT_SHIFT.get(levels.get(u["id"], 0), 0) for u in order}
    mapping, pages = assign_pages([(unit_tile(u), [tuple(r) if r[0] == "t" else ("T", tuple(r[1])) for r in refs.get(u["id"], [])])
                                   for u in order if not isinstance(refs.get(u["id"]), dict) and shift_of[u["id"]] == 0], tex)
    log(f"  texture pages: {len(pages)}, {sum(len(p['keys']) for p in pages.values())} layers, "
        f"{len({r[2] for r in mapping if r[0] == 't'})} distinct textures")

    def rlist(u):
        return [tuple(r) if r[0] == "t" else ("T", tuple(r[1])) for r in refs.get(u["id"], [])]

    # distant rings: their own reduced pages (one page set per mip shift)
    maps = {0: mapping}
    for s in sorted(set(DISTANT_SHIFT.values())):
        group = [u for u in order if shift_of[u["id"]] == s and not isinstance(refs.get(u["id"]), dict)]
        maps[s], dp = assign_pages([(unit_tile(u, DISTANT_TILE), rlist(u)) for u in group],
                                   ShiftTex(cfg.tex_max, s), prefix=f"d{s}_",
                                   layers=DISTANT_PAGE_LAYERS, nbytes=DISTANT_PAGE_BYTES)
        pages.update(dp)
        log(f"  distant pages (levels {sorted(k for k, v in DISTANT_SHIFT.items() if v == s)}, {s} mip(s) dropped): "
            f"{len(dp)} pages, {sum(len(p['keys']) for p in dp.values())} layers for {len(group)} units")
    t0 = time.time()
    results: dict = {}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        futs = []
        groups: dict = {}
        for t, bb in batches.items():
            for u in bb:
                groups.setdefault((t, shift_of[u["id"]]), []).append(u)
        for (_t, s), b in groups.items():
            need = {}
            for u in b:
                for rr in rlist(u) if not isinstance(refs.get(u["id"]), dict) else []:
                    need[rr] = maps[s][rr]
            futs.append(ex.submit(merge_units, {"units": [{"id": u["id"], "items": u["items"], "shadow": u.get("shadow", False),
                                                           "refs": refs.get(u["id"], []) if not isinstance(refs.get(u["id"]), dict) else []}
                                                          for u in b],
                                                "mapping": need, "tex_max": cfg.tex_max, "ao_power": cfg.ao_power}))
        for i, f in enumerate(as_completed(futs)):
            results.update(f.result())
            if (i + 1) % 50 == 0:
                log(f"  merged {i + 1}/{len(futs)} tiles ({time.time() - t0:.0f}s)")
    errs = {k: v["error"] for k, v in results.items() if "error" in v}
    for k, e in list(errs.items())[:10]:
        log(f"  unit {k} FAILED: {e}")
    san: dict = {}
    for v in results.values():
        for a, n in v.get("sanitized", {}).items():
            san[a] = san.get(a, 0) + n
    if san:
        log(f"  non-finite vertex data replaced/dropped in {len(san)} archetypes: " +
            ", ".join(f"{a} ({n})" for a, n in sorted(san.items(), key=lambda kv: -kv[1])[:20]))
    cached = sum(1 for v in results.values() if v.get("cached"))
    log(f"  merged {len(results)} units ({cached} unchanged, reused) in {time.time() - t0:.0f}s, {len(errs)} failed")
    STAGE_TIMES["merge"] = round(time.time() - t0, 1)
    if errs and not cfg.allow_failures:
        raise SystemExit(f"{len(errs)} units failed to merge")
    t0 = time.time()
    pstats = {}
    # only pages some mesh uses (full-resolution pages that only distant meshes
    # used before keep their slot in the layout but are not written or shipped)
    used = {pg for v in results.values() if "error" not in v for pg in v.get("pages", [])}
    log(f"  pages used: {len(used)} of {len(pages)}")
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for name, st in ex.map(write_page, [(n, pg["arr"], pg["size"], pg["keys"], cfg.tex_max)
                                            for n, pg in pages.items() if n in used],
                               chunksize=4):
            pstats[name] = st
    log(f"  wrote {len(pstats)} page strips ({time.time() - t0:.0f}s)")
    # row 17: normal pages beside the HD (g) pages that hold a normal-mapped texture
    nstats: dict = {}
    if cfg.normal_maps:
        t1 = time.time()
        bumps: dict = {}
        for v in results.values():
            for k, b in sorted(v.get("bumps", {}).items()) if "error" not in v else []:
                bumps.setdefault(k, b)
        njobs = normal_page_jobs(pages, pstats, bumps, cfg.tex_max)
        with ProcessPoolExecutor(max_workers=jobs) as ex:
            for name, st in ex.map(write_normal_page, njobs, chunksize=4):
                nstats[name] = st
        log(f"  wrote {len(nstats)} normal pages for {len(bumps)} normal-mapped textures, "
            f"{sum(s['vram'] for s in nstats.values()) / 2**20:.0f} MB Quest VRAM ({time.time() - t1:.0f}s)")
    # strips of pages no longer in the layout (their imports go in godot_stage)
    import re
    page_re = re.compile(r"^(g|n|d\d+_)-?\d+_-?\d+_[oa]\d+k\d+$")
    stale = 0
    for f in SRC_TEX.glob("*.png"):
        if page_re.match(f.stem) and f.stem not in pstats and f.stem not in nstats:
            for g in (f, f.with_suffix(".key"), f.with_name(f.name + ".import")):
                g.unlink(missing_ok=True)
            for mat in SRC_TEX.glob(f"*_{f.stem}.tres"):
                mat.unlink(missing_ok=True)
            stale += 1
    if stale:
        log(f"  removed {stale} stale page strips")
    STAGE_TIMES["pages"] = round(time.time() - t0, 1)
    return {"units": results, "pages": pstats, "normal_pages": nstats}




def _detail_scan(loc) -> tuple[list, dict]:
    """Worker: names of the wanted detail textures a ytd holds."""
    global _AC
    from gta5.assets import ArchiveCache
    from gta5.ytd import parse_ytd
    if _AC is None:
        _AC = ArchiveCache()
    try:
        td = parse_ytd(_AC.read(tuple(loc)), with_data=False)
    except Exception:  # noqa: BLE001
        return list(loc), {}
    return list(loc), {t.name.lower(): True for t in td.textures if t.name.lower() in DETAIL_NAMES}


def detail_array(jobs: int, log=print) -> None:
    """The shared detail-normal array of pack v8 (DETAIL_NAMES): each texture
    from the first ytd found holding it (road / district dictionaries first,
    as the game's own copies are the same 128 x 128 BC5 everywhere), level 0
    resized to DETAIL_SIZE -> gamedata/<pack>/detail.png (+ lossless 2D-array
    import: linear R / G normal). Locations cached in
    _tools/cache/gta5_detail_textures.json."""
    from PIL import Image
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.paths import cache_dir
    from gta5.ytd import parse_ytd
    cp = cache_dir() / "gta5_detail_textures.json"
    found: dict = json.loads(cp.read_text()) if cp.is_file() else {}
    if any(n not in found for n in DETAIL_NAMES):
        idx = AssetIndex.load_or_build()
        locs = [l for ls in idx.files.get("ytd", {}).values() for l in ls if "levels/gta5" in l[0].lower()]

        def rank(l):
            n = l[1].lower()
            return (0 if ("road" in n or "rd" in n) else 1 if ("txd" in n or "detail" in n or "shared" in n) else 2, l[0], l[1])
        locs.sort(key=rank)
        t0 = time.time()
        with ProcessPoolExecutor(max_workers=jobs) as ex:
            for i in range(0, len(locs), 512):
                for loc, names in ex.map(_detail_scan, locs[i:i + 512], chunksize=16):
                    for n in names:
                        found.setdefault(n, loc)
                if all(n in found for n in DETAIL_NAMES):
                    break
        log(f"  detail textures located in {time.time() - t0:.0f}s: {sorted(found)}")
        cp.write_text(json.dumps(found))
    ac = ArchiveCache()
    strip = np.full((DETAIL_SIZE * len(DETAIL_NAMES), DETAIL_SIZE, 4), 128, np.uint8)
    strip[:, :, 2:] = 255
    for i, n in enumerate(DETAIL_NAMES):
        loc = found.get(n)
        if not loc:
            log(f"  detail texture {n} not found: flat")
            continue
        t = parse_ytd(ac.read(tuple(loc))).get(n)
        img = Image.fromarray(np.ascontiguousarray(t.decode(0)), "RGBA")
        if img.size != (DETAIL_SIZE, DETAIL_SIZE):
            img = img.resize((DETAIL_SIZE, DETAIL_SIZE), Image.BOX)
        strip[i * DETAIL_SIZE:(i + 1) * DETAIL_SIZE] = np.asarray(img)
    png = QUEST_DIR / "detail.png"
    Image.fromarray(strip, "RGBA").save(png)
    imp = png.with_name("detail.png.import")
    want = ('[remap]\n\nimporter="2d_array_texture"\ntype="CompressedTexture2DArray"\n\n[params]\n\n'
            f"compress/mode=0\ncompress/channel_pack=0\nmipmaps/generate=true\nmipmaps/limit=-1\n"
            f"slices/horizontal=1\nslices/vertical={len(DETAIL_NAMES)}\n")
    if not imp.is_file() or f"slices/vertical={len(DETAIL_NAMES)}" not in imp.read_text() or "compress/mode=0" not in imp.read_text():
        imp.write_text(want)
    (QUEST_DIR / "detail.json").write_text(json.dumps({"names": list(DETAIL_NAMES), "size": DETAIL_SIZE,
                                                        "sources": {n: found.get(n) for n in DETAIL_NAMES}}))
    log(f"detail array: {len(DETAIL_NAMES)} layers ({sum(1 for n in DETAIL_NAMES if n in found)} found) -> {png}")


WATER_TILE = 2048.0


_TC_NAMES: dict = {}


def _tc_name(ms, v) -> str:
    """A timecycle modifier name field (string or joaat hash) -> its name
    (timecycle_mods_*.xml's modifier names, as environment.json's
    tc_modifiers keys), or "0x%08x"."""
    if isinstance(v, str):
        return v.lower()
    v = int(v or 0)
    if not v:
        return ""
    if not _TC_NAMES:
        import re
        import environment as envc
        from gta5.hashes import joaat
        _TC_NAMES[0] = ""
        for i in range(1, 8):
            loc = envc._find(ms.data_files, f"timecycle_mods_{i}.xml")
            if loc:
                for nm in re.findall(r'<modifier name="([^"]+)"', ms.ac.read(loc).decode("utf-8", "replace")):
                    _TC_NAMES[joaat(nm.lower())] = nm.lower()
    nm = _TC_NAMES.get(v) or ms.idx.names.get(v)
    return nm.lower() if nm else f"0x{v:08x}"


## A room's stored box (CMloRoomDef bbMin / bbMax) taken as the size of its objects' extent when it agrees with it on
## every axis within ROOM_FIT_M metres or ROOM_FIT_K of the size
ROOM_FIT_M = 0.5
ROOM_FIT_K = 0.05


def _door_miss(lo, hi, doors) -> float:
    """How far (m) the farthest doorway corner lies outside a box."""
    if not len(doors):
        return 0.0
    d = np.asarray(doors, np.float64)
    return float(np.maximum(np.maximum(lo - d, d - hi), 0).max())


def placed_room_box(lo, hi, objects: list, doors: list = ()) -> tuple[np.ndarray, np.ndarray]:
    """A room's box where the room is (interior frame, GTA axes). CMloRoomDef's bbMin / bbMax have the room's size but,
    in most MLOs, not its place: in v_cashdepot (the prologue's bank) all seven boxes lie around the interior's origin
    while the rooms reach 24 m from it, so the camera was in no room and the bank took the street's light (12-23). The
    extent of the room's own objects (``objects``: [(lo, hi)] in the interior's frame) has the stored size to the
    centimetre there. The stored size is kept and placed axis by axis: centred on the objects' extent where the sizes
    agree; around the objects and the doorways (``doors``: the corners of the room's portals, interior frame) where the
    objects fill less than the room (v_cashdepot's corridor); inside the objects' extent, nearest the doorways, where
    objects reach past the room (tunnels, kitchens). The stored box stays when the doorways fit it better."""
    lo, hi = np.asarray(lo, np.float64), np.asarray(hi, np.float64)
    size = hi - lo
    if not objects or not np.all(size > 0):
        return lo, hi
    ul = np.min([o[0] for o in objects], axis=0)
    uh = np.max([o[1] for o in objects], axis=0)
    d = np.asarray(doors, np.float64).reshape(-1, 3)
    c = (ul + uh) / 2
    for i in range(3):
        s, e = size[i], uh[i] - ul[i]
        if abs(e - s) <= max(ROOM_FIT_M, ROOM_FIT_K * s):
            continue
        if not len(d):
            return lo, hi   # nothing to place it by
        dl, dh = d[:, i].min(), d[:, i].max()
        if e < s:      # the box holds the objects and the doorways
            a, b = min(ul[i], dl), max(uh[i], dh)
            c[i] = (a + b) / 2
        else:          # the box lies within the objects' extent, by the doorways
            c[i] = min(max((dl + dh) / 2, ul[i] + s / 2), uh[i] - s / 2)
    nlo, nhi = c - size / 2, c + size / 2
    if _door_miss(nlo, nhi, d) > _door_miss(lo, hi, d) + ROOM_FIT_M:
        return lo, hi
    return nlo, nhi


def room_object_boxes(ms, h: int, rinfo: dict) -> dict[int, list]:
    """Room -> the extents (interior frame) of the objects attached to it, the portals' own (doors, windows) left out."""
    from gta5.drawable import quat_matrix
    ents = ms.mlo_entities(h)
    on_portal = {k for pt in rinfo["portals"] for k in pt["attached"]}
    out: dict[int, list] = {}
    for k, ri in rinfo["room_of"].items():
        if k in on_portal or k >= len(ents):
            continue
        e = ents[k]
        a = ms.idx.archetypes.get(int(e.archetype)) or {}
        lo, hi = a.get("bb_min"), a.get("bb_max")
        if lo is None or hi is None:
            continue
        qc = e.rotation
        M = quat_matrix((-qc[0], -qc[1], -qc[2], qc[3])) @ np.diag([e.scale_xy, e.scale_xy, e.scale_z])
        cs = np.array([[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])], np.float64)
        w = cs @ M.T + np.asarray(e.position, np.float64)
        out.setdefault(ri, []).append((w.min(0), w.max(0)))
    return out


def room_doors(rinfo: dict, ri: int) -> list:
    """The corners of a room's doorways (its portals but the mirrors', flag 4: quads on the floor)."""
    return [c for pt in rinfo["portals"] if ri in (pt["from"], pt["to"]) and not pt["flags"] & 4 for c in pt["corners"]]


def interior_index(ms, cfg: "Config", log=print, shells: dict | None = None) -> list:
    """The runtime's interior index for every interior built into the pack
    (gamedata/<pack>/interiors.json; Streamer.interior_entry_at, used by
    GET_INTERIOR_AT_COORDS, indoor occlusion and room lighting). Per placed
    instance: name, id (name#n), instance ymap, GTA position, "xf" (the
    instance transform, Godot basis columns + origin), "aabb" (Godot world,
    rooms' union), "centre" / "radius" (rooms' extent + 25 m: the rule of
    quest_interiors.entry_at), rooms (name, floor, flags, portal count,
    timecycle / timecycle2 modifier names, local GTA box "box" and Godot world
    "aabb"), the MLO's timecycle modifier spheres (Godot world), entity sets
    ("<interior>:<joaat hex>" keys as the manifest's entity_sets, with the
    save's default) and the props' own lights (CLightAttr, Godot world; "set"
    names the entity set a light's prop belongs to). "streamed": the entities
    are in the pack's stream units (quest_interiors must not load them)."""
    import build_scene as bs
    from gta5.drawable import light_local_position, quat_matrix
    from gta5.meta import ArrayRef, Meta, Pso, is_pso, label
    from gta5.hashes import meta_hash
    import interiors as itr
    out = []
    if not cfg.interiors:
        (QUEST_DIR / "interiors.json").write_text(json.dumps({"version": 1, "interiors": []}))
        return out
    C = bs.C
    res = bs.HdResolver()
    lights_of: dict = {}

    def arch_lights(hh: int) -> list:
        if hh not in lights_of:
            try:
                d, _a, _n = bs.drawable_by_hash(res, hh)
                lights_of[hh] = [(light_local_position(d, la), la) for la in d.lights]
            except Exception:  # noqa: BLE001
                lights_of[hh] = []
        return lights_of[hh]

    def g3(v) -> list:
        return [round(float(v[0]), 3), round(float(v[2]), 3), round(float(-v[1]), 3)]

    def fval(sv, k, d=None):
        v = sv.values.get(k)
        return sv.values.get(label(meta_hash(k)), d) if v is None else v

    def mlo_tcm(h: int) -> list:
        a = ms.idx.archetypes.get(h)
        if not a or a["kind"] != "mlo":
            return []
        r = ms.ac.read(tuple(a["ytyp"]))
        c = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
        for sv in c.array(c.root().values["archetypes"]):
            nm = sv.values.get("name")
            if (bs.joaat(nm) if isinstance(nm, str) else nm) != h:
                continue
            v = fval(sv, "timeCycleModifiers")
            return [{"name": fval(m, "name", 0), "sphere": list(fval(m, "sphere", (0, 0, 0, 0))[:4]),
                     "percentage": float(fval(m, "percentage", 100.0)), "range": float(fval(m, "range", 0.0)),
                     "hours": [int(fval(m, "startHour", 0)), int(fval(m, "endHour", 24))]}
                    for m in (c.array(v) if isinstance(v, ArrayRef) else [])]
        return []

    defaults = {}
    if ENTITY_SET_PROFILE.is_file():
        for ln in ENTITY_SET_PROFILE.read_text().splitlines():
            ln = ln.strip()
            if ln and not ln.startswith("#"):
                k, _, v = ln.rpartition(" ")
                iname, _, sname = k.partition(":")
                defaults[f"{iname.lower()}:{entity_set_hash(sname.lower()):08x}"] = v.strip() == "1"
    count: dict = {}
    nl = 0
    story_of = interior_story(cfg)
    for h, ipos, Ri, yn in interior_instances(ms, cfg):
        name = ms.idx.names.get(h, f"0x{h:08x}").lower()
        if story_of(yn)[0]:
            count[name] = count.get(name, 0) + 1   # (the story pack's: the ids of the others stay)
            continue
        det = itr.mlo_details(ms.ac, ms.idx, h) or {"rooms": [], "portals": []}
        n = count.get(name, 0)
        count[name] = n + 1
        B = C @ Ri @ C.T
        o = C @ ipos
        rooms = []
        wlo = whi = llo = lhi = None
        # a room box over 300 m is not a room shell: v_psycheoffice's
        # V_65_Main (1,217 x 1,135 m) holds the office's window view (palms,
        # poles, beach fences 25-90 m out, drawn while the room is visible).
        # For inside tests such a room's shell is its portals' extent + 8 m.
        rinfo = mlo_rooms(ms, h)
        pbox: dict = {}
        for pt in rinfo["portals"]:
            if len(pt["corners"]) != 4:
                continue
            cs = np.asarray(pt["corners"], np.float64)
            for rr in (pt["from"], pt["to"]):
                if rr in pbox:
                    pbox[rr] = (np.minimum(pbox[rr][0], cs.min(0)), np.maximum(pbox[rr][1], cs.max(0)))
                else:
                    pbox[rr] = (cs.min(0), cs.max(0))
        obox = room_object_boxes(ms, h, rinfo)
        for ri, rm in enumerate(det["rooms"]):
            lo, hi = np.array(rm["bb_min"], np.float64), np.array(rm["bb_max"], np.float64)
            slo, shi = lo, hi   # as stored: the real lights are picked from its centre (light_centre)
            if ri != 0:
                lo, hi = placed_room_box(lo, hi, obox.get(ri, []), room_doors(rinfo, ri))
            if ri != 0 and (hi - lo).max() > 300.0 and ri in pbox:
                plo, phi = pbox[ri][0] - 8.0, pbox[ri][1] + 8.0
                log(f"  interior {name}: room {rm['name']} box {np.round(hi - lo).tolist()} m -> its portals' "
                    f"{np.round(phi - plo).tolist()} m (inside tests)")
                lo, hi = plo, phi
                slo, shi = plo, phi
            corners = np.array([[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])])
            gw = (corners @ Ri.T + ipos) @ C.T
            gl, gh = gw.min(0), gw.max(0)
            rn = str(rm["name"] or "")
            limbo = ri == 0 or rn.lower() == "limbo"
            if not limbo and np.all(hi > lo):
                wlo = gl if wlo is None else np.minimum(wlo, gl)
                whi = gh if whi is None else np.maximum(whi, gh)
                sc = np.array([[x, y, z] for x in (slo[0], shi[0]) for y in (slo[1], shi[1]) for z in (slo[2], shi[2])])
                sw = (sc @ Ri.T + ipos) @ C.T
                llo = sw.min(0) if llo is None else np.minimum(llo, sw.min(0))
                lhi = sw.max(0) if lhi is None else np.maximum(lhi, sw.max(0))
            r_sv_tc2 = rm.get("timecycle2", 0)
            rooms.append({"name": rn, "limbo": limbo, "floor": int(rm["floor"] or 0), "flags": int(rm["flags"] or 0),
                          "portals": int(rm["portals"] or 0), "timecycle": _tc_name(ms, rm["timecycle"]),
                          "timecycle2": _tc_name(ms, r_sv_tc2),
                          "box": [[round(float(x), 3) for x in lo], [round(float(x), 3) for x in hi]],
                          "aabb": [[round(float(x), 3) for x in gl], [round(float(x), 3) for x in gh]]})
        if wlo is None:
            wlo = whi = o.copy()
        centre = (wlo + whi) / 2
        lcentre = centre if llo is None else (llo + lhi) / 2
        radius = float(np.linalg.norm(whi - wlo)) / 2 + 25.0
        tcm = []
        for m in mlo_tcm(h):
            s = m["sphere"]
            wp = ipos + Ri @ np.array(s[:3], np.float64)
            tcm.append({"name": _tc_name(ms, m["name"]), "centre": g3(wp), "radius": round(float(s[3]), 3),
                        "percentage": m["percentage"], "range": m["range"], "hours": m["hours"]})
        sets = []
        groups = [("", ms.mlo_entities(h))]
        for sname, sents in ms.mlo_entity_sets(h):
            key = f"{name}:{entity_set_hash(sname):08x}"
            sets.append({"name": sname, "key": key, "default": bool(defaults.get(key, False)), "entities": len(sents)})
            groups.append((key, sents))
        lights = []
        for key, ents in groups:
            for ce in ents:
                if interior_reflection_only(int(ce.flags)):
                    continue
                hh = int(ce.archetype)
                ls = arch_lights(hh)
                if not ls:
                    continue
                qc = ce.rotation
                R = Ri @ quat_matrix((-qc[0], -qc[1], -qc[2], qc[3]))
                M = R @ np.diag([ce.scale_xy, ce.scale_xy, ce.scale_z])
                wp = ipos + Ri @ np.asarray(ce.position, np.float64)
                for lp, la in ls:
                    lw = {"pos": g3(wp + M @ lp), "dir": g3(R @ np.asarray(la.direction, np.float64)),
                          "type": la.light_type, "colour": [round(c / 255.0, 4) for c in la.colour],
                          "intensity": round(float(la.intensity), 4), "falloff": round(float(la.falloff), 3),
                          "falloff_exponent": round(float(la.falloff_exponent), 3),
                          "cone_inner": round(float(la.cone_inner), 2), "cone_outer": round(float(la.cone_outer), 2),
                          "hours": la.time_flags & 0xFFFFFF}
                    if key:
                        lw["set"] = key
                    if la.light_type == 4:   # a capsule's length (CLightAttr extent.x; bakedlights.interior_light_set)
                        lw["extent"] = round(float(la.extent[0]) * float(ce.scale_xy), 3)
                    lights.append(lw)
        nl += len(lights)
        rinfo = mlo_rooms(ms, h)
        portals = [{"from": pt["from"], "to": pt["to"], "flags": pt["flags"], "corners": pt["corners"]}
                   for pt in rinfo["portals"] if len(pt["corners"]) == 4]
        iid = interior_id(cfg, name, n)
        out.append({"name": name, "id": iid, "ymap": yn, "streamed": True, "portal_list": portals,
                    "gta_position": [round(float(x), 3) for x in ipos],
                    "xf": [round(float(x), 5) for x in (*B[:, 0], *B[:, 1], *B[:, 2], *o)],
                    "aabb": [[round(float(x), 3) for x in wlo], [round(float(x), 3) for x in whi]],
                    "centre": [round(float(x), 3) for x in centre], "light_centre": [round(float(x), 3) for x in lcentre], "radius": round(radius, 1),
                    "rooms": rooms, "portals": len(det["portals"]), "tc_modifiers": tcm,
                    "entity_sets": sets, "lights": lights, **({"shell_subs": shells[iid]} if shells and iid in shells else {})})
    (QUEST_DIR / "interiors.json").write_text(json.dumps({"version": 1, "interiors": out}, separators=(",", ":")))
    log(f"  interior index: {len(out)} instances of {len(count)} interiors, {nl} lights -> {QUEST_DIR / 'interiors.json'}")
    return out


def water_units(ms, cfg: "Config | None" = None, log=print) -> list[str]:
    """water.xml quads (visible ones) of the whole island, one mesh per 2 km
    tile -> ``<src>/m/w<x>_<y>.qmesh``; drawn with the Quest water shader
    wherever they are within the far distance (the ocean edge is never void)."""
    import build_scene as bs
    fr = cfg.far_rect if cfg else ISLAND
    cx, cy = (fr[0] + fr[2]) / 2, (fr[1] + fr[3]) / 2
    r = 20000.0 if not (cfg and cfg.yankton) else 0.5 * math.hypot(fr[2] - fr[0], fr[3] - fr[1]) + 500.0
    quads = bs.water_quads(ms, np.array([cx, cy, 0.0]), r)
    # the quads themselves, for the run-time water height (QuestWorld.water_height_at:
    # boats, swimming, splashes): GTA min x, max x, min y, max y, surface z
    # (in the pack: gamedata/<pack>/water_quads.json, read by QuestWorld.water_height_at)
    QUEST_DIR.mkdir(parents=True, exist_ok=True)
    (QUEST_DIR / "water_quads.json").write_text(json.dumps([[round(v, 2) for v in q[:5]] for q in quads]))
    tiles: dict = {}
    for q in quads:
        x0, x1, y0, y1, z = q[:5]
        t = (int(math.floor((x0 + x1) / 2 / WATER_TILE)), int(math.floor((y0 + y1) / 2 / WATER_TILE)))
        tiles.setdefault(t, []).append((x0, x1, y0, y1, z))
    SRC_MESH.mkdir(parents=True, exist_ok=True)
    out = []
    for (tx, ty), qs in tiles.items():
        acc = SurfaceAcc(WATER, "")
        for x0, x1, y0, y1, z in qs:
            # GTA (x, y, z) -> Godot (x, z, -y); clockwise front faces seen from above
            pos = np.array([[x0, z, -y0], [x1, z, -y0], [x1, z, -y1], [x0, z, -y1]], np.float64)
            acc.add(pos, np.tile([0.0, 1.0, 0.0], (4, 1)), np.full((4, 4), 255, np.uint8), np.zeros((4, 2)),
                    np.zeros((4, 4), np.uint8), np.zeros((4, 2)), np.array([0, 1, 2, 0, 2, 3], np.uint32))
        uid = f"w{tx}_{ty}"
        out.append((uid, write_qmesh(SRC_MESH / f"{uid}.qmesh", [acc])))
    log(f"water: {len(quads)} quads in {len(out)} tiles")
    return out


def _poses_csv() -> Path:
    """The fidelity poses (fast-travel landmarks, the tours' camera poses):
    converter/fidelity_poses.csv, tracked (camera positions only, our
    choice), or QC_POSES_CSV. Not bar/reference/poses.csv: the game-side
    capture rewrites that with each session's rows (it did at 2026-10-08
    16:29, and the rooms build lost the 8 poses)."""
    if os.environ.get("QC_POSES_CSV"):
        return Path(os.environ["QC_POSES_CSV"])
    return Path(__file__).resolve().parent / "fidelity_poses.csv"


POSES_CSV = _poses_csv()


## North Yankton's fast-travel landmark and tour pose: Ludendorff's main
## street looking east to the Pollock theatre, falling snow (the prologue's weather; the time
## and weather are the tour's choice until a reference capture of the game
## exists).
YANKTON_LANDMARKS = [
    {"name": "yankton_ludendorff", "gta": (3110.0, -4831.0, 112.7), "rot_z": 275.0, "pitch": -3.0, "fov": 50.0,
     "weather": "SNOWLIGHT", "hour": 10, "minute": 0},
]


def landmarks(region: str = "island") -> list:
    """Fast-travel landmarks: the spawn and the fidelity poses (GTA camera
    position, heading), as Godot positions of the feet and a yaw. Each has
    the region whose pack holds it."""
    import csv
    if region == "yankton":
        out = []
        for lm in YANKTON_LANDMARKS:
            x, y, z = lm["gta"]
            out.append({"name": lm["name"], "region": "yankton", "pos": to_godot((x, y, z - 1.65)), "yaw": lm["rot_z"],
                        "camera": to_godot((x, y, z)), "pitch": lm["pitch"], "fov": lm["fov"],
                        "weather": lm["weather"], "hour": lm["hour"], "minute": lm["minute"]})
        return out
    out = [{"name": "spawn", "region": "island", "pos": to_godot((195.0, -934.0, 31.4 - 1.65)), "yaw": 160.0}]
    if POSES_CSV.is_file():
        with open(POSES_CSV, newline="") as f:
            for r in csv.DictReader(f):
                out.append({"name": r["name"], "region": "island", "pos": to_godot((float(r["x"]), float(r["y"]), float(r["z"]) - 1.65)),
                            "yaw": float(r["rot_z"]), "camera": to_godot((float(r["x"]), float(r["y"]), float(r["z"]))),
                            "pitch": float(r["rot_x"]), "fov": float(r["fov"])})
    return out


def write_manifest(p: dict, results: dict, cfg: Config) -> dict:
    cells, subs, units = p["cells"], p["subs"], p["units"]
    ustats = {k: v for k, v in results["units"].items() if "error" not in v}
    cols: set = set()
    gstats = results["pages"]

    def unit_entry(uid):
        if uid is None or uid not in ustats or ustats[uid]["tris"] == 0:
            return None
        return uid

    man = {
        # 3: CUSTOM0.a = artificial AO (255 decal), CUSTOM1.y < 0 = emissive (emissive_code);
        #    cells / subs carry "timed" units (time archetypes, shown at the hours of their mask)
        "version": 3,
        # world-pack round: the merge layout the units were built with (the runtime logs it; 13 = grouped blend
        # surfaces; packs before 14 carry no field)
        "merge": MERGE_VERSION,
        # env round 34: the hour masks of the time archetypes merged into their cell / sub-chunk units (per-vertex
        # index, CUSTOM1.z = -(TIMED_Z0 + i)); the runtime sets bit i of gta_timed_on when mask i is on at the hour
        "timed_masks": list(p.get("timed_masks", [])),
        "rect": list(cfg.rect), "hour": cfg.hour, "lod_scale": cfg.lod_scale,
        # interior entity sets: "<interior>:<set joaat hex>" -> shown at start (the save's state)
        "entity_sets": entity_set_defaults(p),
        # clock / weather ymap groups: "%<ymap>" -> {"hours": mask (bit h = hour h; 0 = all), "weathers": [names]}
        "map_groups": {group_key(k): {"hours": v[0], "weathers": v[1]} for k, v in sorted(MAP_GROUPS_USED.items())},
        "grids": GRID, "hd_variants": list(cfg.hd_variants),
        "spawn": to_godot(cfg.spawn),
        "cells": [], "subs": [], "units": {}, "pages": {},
        "landmarks": [] if cfg.only_ymaps else landmarks("yankton" if cfg.yankton else "island"),
        "region": "story" if cfg.story_layers else ("extras" if cfg.only_ymaps else ("yankton" if cfg.yankton else "island")),
        # story-state map layers: the island's placements drawn by the story pack instead (the runtime streams the
        # story pack only over an island built this way)
        "story_cut": STORY_CUT[0],
    }
    for c in cells:
        man["cells"].append({"id": c.id, "level": c.level, "parent": c.parent, "open": c.openable,
                             "aabb": c.aabb, "self": unit_entry(c.self_unit), "children": c.children, "subs": c.subs,
                             "timed": [[unit_entry(u), m] for u, m in c.timed if unit_entry(u)],
                             **({"r": c.open_r} if c.open_r > 0 else {}), **({"part": c.part} if c.part else {})})
    for s in subs:
        man["subs"].append({"id": s.id, "cell": s.cell, "aabb": s.aabb, "grid": list(s.grid), "pbox": s.pbox,
                            "core": unit_entry(s.core), "variants": [unit_entry(u) for u in s.units],
                            "timed": [[unit_entry(u), m] for u, m in s.timed if unit_entry(u)],
                            "sets": [[unit_entry(u), k] for u, k in s.sets if unit_entry(u)],
                            "collision": f"{RES_ROOT}/m/s{s.id}_col.res" if s.id in cols else None,
                            **({"part": s.part} if s.part else {})})
    for uid, u in units.items():
        st = ustats.get(uid)
        if not st or st["tris"] == 0:
            continue
        man["units"][uid] = {"res": f"{RES_ROOT}/m/{uid}.res", "tris": st["tris"], "verts": st["verts"],
                             "gpu_bytes": st["gpu_bytes"], "file_bytes": st["file_bytes"], "pages": st["pages"],
                             "shadow": u["shadow"], "aabb": st["aabb"]}
    man["pages"] = gstats
    # row 17: normal page -> stats (it parallels the HD page named with "g" for its "n")
    man["normal_pages"] = results.get("normal_pages", {})
    man["water"] = sorted(u for u in man["units"] if u.startswith("w"))
    (QUEST_DIR / "manifest.json").write_text(json.dumps(man, separators=(",", ":")))
    return man


MIN_FREE_GB = 10.0


def disk_guard(stage: str, need_gb: float = 0.0) -> None:
    """Stop cleanly before a stage when the disk would drop under MIN_FREE_GB."""
    free = shutil.disk_usage(REPO_ROOT).free / 2**30
    print(f"[disk] {free:.1f} GB free before {stage}" + (f" (needs ~{need_gb:.1f} GB)" if need_gb else ""), flush=True)
    if free - need_gb < MIN_FREE_GB:
        raise SystemExit(f"stopping before {stage}: {free:.1f} GB free, ~{need_gb:.1f} GB needed, "
                         f"{MIN_FREE_GB:.0f} GB must stay free")


DELTA_PATH = BUILD_DIR / "questcity_delta.pck"


def godot_stage(keep: bool, pack_only: bool = False, delta: bool = False, log=print, bake_jobs: int = 1,
                bare: bool = True) -> None:
    """Import the texture arrays (ETC2 for the Quest, S3TC for the desktop),
    bake meshes, materials and collision to .res (converter/godot/quest_bake.gd)
    and write the .pck. Mesh intermediates live in _tools/cache/quest_build and
    are removed afterwards unless ``keep``; the array strips stay next to their
    .import (Godot reimports from them) and are not packed.
    ``delta``: build/questcity_delta.pck with only what changed since the full
    pack was written (and the manifest), mounted over it on the device, so a
    change to part of the pack needs no 25 GB re-push."""
    tc = REPO_ROOT / "gamedata" / "scenes" / "timecycle_clear_1400.json"
    if tc.is_file():
        shutil.copyfile(tc, QUEST_DIR / tc.name)  # the streamer's sky/sun/fog, shipped in the pack
    else:
        log("WARNING: gamedata/scenes/timecycle_clear_1400.json missing (run converter/timecycle.py)")
    # imported arrays whose strip is gone (pages of an earlier region) take disk only
    imp_dir = REPO_ROOT / ".godot" / "imported"
    # (the strips of every region's pack: the island's, North Yankton's and the Online extras' share .godot/imported)
    live = {f.name for d in {REPO_ROOT / "gamedata" / "quest", REPO_ROOT / "gamedata" / "quest_yankton",
                             REPO_ROOT / "gamedata" / "quest_extras", REPO_ROOT / "gamedata" / "quest_story", QUEST_DIR}
            for f in (d / "t").glob("*.png")}
    gone = 0
    import re
    page_re = re.compile(r"^(g|n|d\d+_)-?\d+_-?\d+_[oa]\d+k\d+\.png-")   # page strips (+ row 17 normal pages) only
    for f in imp_dir.glob("*.png-*") if imp_dir.exists() else []:
        if page_re.match(f.name) and f.name.split(".png-")[0] + ".png" not in live:
            f.unlink()
            gone += 1
    for f in SRC_TEX.glob("*.png.import") if SRC_TEX.exists() else []:
        if not f.with_suffix("").is_file():
            f.unlink()
    if gone:
        log(f"removed {gone} imported arrays of stale pages")
    t0 = time.time()
    r = subprocess.run([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--import"],
                       capture_output=True, text=True, errors="replace")
    errs = [ln for ln in (r.stdout + r.stderr).splitlines() if "ERROR" in ln and "quest" in ln]
    log(f"godot import (texture arrays): exit {r.returncode} in {time.time() - t0:.0f}s, {len(errs)} errors in quest files")
    STAGE_TIMES["godot_import"] = round(time.time() - t0, 1)
    for e in errs[:10]:
        log("  " + e)
    t0 = time.time()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    # low disk: the bake deletes each mesh intermediate once its .res is written
    free = shutil.disk_usage(REPO_ROOT).free
    consume = SRC_DIR / "CONSUME"
    if free < 40 * 2**30:
        consume.write_text("")
        log(f"only {free / 2**30:.0f} GB free: mesh intermediates are dropped as they are baked")
    elif consume.exists():
        consume.unlink()
    # the pack is written to a temporary name and only renamed when complete
    # (a stopped run never leaves a half-written pack under the real name)
    out_pack = DELTA_PATH if delta else PACK_PATH
    since = []
    if delta == "delta2":
        # frame-rate round: a second delta over the first (build/questcity_delta2.pck: only what changed since
        # build/questcity_delta.pck was written, + the manifest / index), mounted after it (quest_world
        # DELTA2_PACK_CANDIDATES): a small push instead of re-sending the 19 GB delta
        if not DELTA_PATH.is_file():
            raise SystemExit("--delta2 needs the delta pack (build/questcity_delta.pck) it applies over")
        out_pack = DELTA_PATH.with_name(DELTA_PATH.stem + "2.pck")
        since = [f"--since={int(DELTA_PATH.stat().st_mtime)}"]
    elif delta:
        if not PACK_PATH.is_file():
            raise SystemExit("--delta needs the full pack (build/questcity_gamedata.pck) it applies to")
        since = [f"--since={int(PACK_PATH.stat().st_mtime)}"]
    tmp_pack = out_pack.with_suffix(".pck.part")
    tmp_pack.unlink(missing_ok=True)
    res_gb = sum(f.stat().st_size for f in QUEST_DIR.rglob("*.res")) / 2**30 if QUEST_DIR.exists() else 0.0
    disk_guard("bake + pack", need_gb=max(res_gb, 1.0) * 1.1)
    if not pack_only:
        pieces_pass(json.loads((QUEST_DIR / "manifest.json").read_text()), SRC_MESH, SRC_DIR, bake_jobs, log)
    # step 1 round 26: ``bake_jobs`` > 1 bakes the meshes in that many Godot processes
    # first (quest_bake --shard=i/n: every n-th unit each, no index / collision / pack);
    # the run below then finds them unchanged and writes the collision and the pack
    if bake_jobs > 1 and not pack_only:
        t1 = time.time()
        start = int(time.time()) - 2   # pack v11 fix: shards reuse only materials written in this bake
        # (each shard writes its own log: pipes read one after another could fill and stall a shard)
        logs = [SRC_DIR / f"bake_shard_{i}.log" for i in range(bake_jobs)]
        procs = []
        for i in range(bake_jobs):
            with open(logs[i], "w", encoding="utf-8") as lf:
                procs.append(subprocess.Popen([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script",
                                               "res://converter/godot/quest_bake.gd", "--", f"--src={SRC_DIR.as_posix()}",
                                               f"--root={RES_ROOT}", f"--shard={i}/{bake_jobs}", f"--bake-start={start}"],
                                              stdout=lf, stderr=subprocess.STDOUT))
        for i, p in enumerate(procs):
            p.wait()
            for ln in logs[i].read_text(encoding="utf-8", errors="replace").splitlines():
                if "shard" in ln and "[quest_bake]" in ln or ("ERROR" in ln and "XR" not in ln and "quest" in ln):
                    log("  " + ln)
            log(f"godot bake shard {i}/{bake_jobs}: exit {p.returncode}")
        STAGE_TIMES["godot_bake_shards"] = round(time.time() - t1, 1)
        # a shard's material copy whose rename lost the race stays under its own name: never packed
        for f in (QUEST_DIR / "t").glob("*.shard*.tres"):
            f.unlink(missing_ok=True)
        # pack v12 fix: every live single-page material rewritten from the final manifest (v12 left 32 with a
        # stale normal-page binding: files no shard of this bake wrote); ~9 min
        t2 = time.time()
        rr = subprocess.run([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script", "res://converter/godot/quest_bake.gd",
                             "--", f"--src={SRC_DIR.as_posix()}", f"--root={RES_ROOT}", "--refresh-materials"],
                            capture_output=True, text=True, errors="replace")
        for ln in (rr.stdout + rr.stderr).splitlines():
            if "[quest_bake] refresh" in ln or ("ERROR" in ln and "quest" in ln and "XR" not in ln):
                log("  " + ln)
        STAGE_TIMES["godot_refresh_materials"] = round(time.time() - t2, 1)
    if bare and not pack_only:
        # (headers only: 11 s for the 6,000-unit test area, ~9 min for the island; --no-bare-audit skips it)
        bare_audit(log)
    fade_solo_pass(bake_jobs, log)
    # streamed: the bake's progress lines reach the log while it runs
    r = subprocess.Popen([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script", "res://converter/godot/quest_bake.gd",
                          "--", f"--pack={tmp_pack}", f"--src={SRC_DIR.as_posix()}", f"--root={RES_ROOT}"] + (["--pack-only"] if pack_only else []) + since,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", bufsize=1)
    for ln in r.stdout:
        ln = ln.rstrip()
        if "[quest_bake]" in ln or ("ERROR" in ln and "XR" not in ln):
            log("  " + ln)
            sys.stdout.flush()
    r.wait()
    log(f"godot bake: exit {r.returncode} in {time.time() - t0:.0f}s")
    STAGE_TIMES["godot_bake_and_pack"] = round(time.time() - t0, 1)
    if r.returncode != 0 or not tmp_pack.is_file():
        tmp_pack.unlink(missing_ok=True)
        raise SystemExit("quest_bake failed")
    os.replace(tmp_pack, out_pack)
    if not keep and not pack_only:
        shutil.rmtree(SRC_DIR, ignore_errors=True)
        log(f"removed intermediates {SRC_DIR}")


def fade_solo_pass(jobs: int = 1, log=print) -> int:
    """The pack's fade_solo.json (FORMATS 'Paleto shop-row hole'): the HD variant units whose LOD family model is
    alone with its cross-fade code (converter/godot/fade_solo.gd; the streamer draws those codes whole). lone_fade_codes
    already clears such codes at build time, so a rebuilt pack should list none; the scan is the check, and its file
    goes into the pack (quest_bake _pack) either way. ``jobs`` Godot processes (QC_SHARD=i/n), merged. Returns the
    number of units listed."""
    t0 = time.time()
    n = max(1, jobs)
    outs = [SRC_DIR / f"fade_solo_{i}.json" for i in range(n)]
    logs = [SRC_DIR / f"fade_solo_{i}.log" for i in range(n)]
    SRC_DIR.mkdir(parents=True, exist_ok=True)
    procs = []
    for i in range(n):
        outs[i].unlink(missing_ok=True)
        env = dict(os.environ, QC_PACK=RES_ROOT, QC_OUT=outs[i].as_posix(), QC_SHARD=f"{i}/{n}")
        env.pop("QC_ONLY", None)
        with open(logs[i], "w", encoding="utf-8") as lf:
            procs.append(subprocess.Popen([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script",
                                           "res://converter/godot/fade_solo.gd"], env=env, stdout=lf, stderr=subprocess.STDOUT))
    units: dict = {}
    scanned = 0
    for i, p in enumerate(procs):
        p.wait()
        text = logs[i].read_text(encoding="utf-8", errors="replace")
        m = re.search(r"\[fade_solo\] (\d+) units scanned", text)
        if p.returncode != 0 or not m or not outs[i].is_file():
            raise SystemExit(f"fade_solo shard {i}/{n} failed (exit {p.returncode}; log {logs[i]})")
        scanned += int(m.group(1))
        units.update(json.loads(outs[i].read_text(encoding="utf-8")).get("units", {}))
        outs[i].unlink(missing_ok=True)
    (QUEST_DIR / "fade_solo.json").write_text(json.dumps({"version": 1, "units": dict(sorted(units.items()))}),
                                              encoding="utf-8")
    STAGE_TIMES["fade_solo"] = round(time.time() - t0, 1)
    log(f"[fade_solo] {scanned} units scanned, {len(units)} with a model alone -> {QUEST_DIR / 'fade_solo.json'} "
        f"({time.time() - t0:.0f} s, {n} processes)")
    if scanned == 0:
        raise SystemExit("fade_solo scanned no units (no pack manifest?)")
    return len(units)


PIECES_VERSION = 1   # frame-rate round 2: bump when the bake's cut into pieces (scripts/world/unit_pieces.gd) changes
PIECES_MIN_TRIS = 8000   # = unit_pieces.gd MIN_TRIS (QC_PIECE_MIN default; test_unit_pieces checks they agree)
_PIECE_UNIT = re.compile(r"^(c\d+|s\d+(c|d\d+))$")


def pieces_candidates(units: dict, src_mesh: Path, min_tris: int = PIECES_MIN_TRIS,
                      only: set[str] | None = None) -> list[str]:
    """Units the bake may cut into pieces (UnitPieces.wants: cell selves and the HD sub-chunks' core / variant units)
    holding at least two pieces' worth of triangles (2 x ``min_tris``), with their intermediate present (and in
    ``only`` when given)."""
    return sorted(uid for uid, u in units.items()
                  if _PIECE_UNIT.match(uid) and int(u.get("tris", 0)) >= 2 * min_tris
                  and (only is None or uid in only) and (src_mesh / f"{uid}.qmesh").is_file())


@dataclass
class PieceSettings:
    """GPU vertex round (11-04): the bake's cut into pieces (scripts/world/unit_pieces.gd, read there from QC_PIECE_*);
    None = the script's default."""
    tps: int | None = None      # triangles a piece keeps per surface it holds (TRIS_PER_SURFACE)
    min_tris: int | None = None  # and in all (MIN_TRIS)
    size: float | None = None   # no cut across a side shorter than this, m (MIN_SIZE)
    depth: int | None = None    # at most 2^depth pieces (MAX_DEPTH)
    # the HD sub-chunk units' own (HD_TPS / HD_MIN / HD_SIZE / HD_DEPTH; None = the setting above)
    hd_tps: int | None = None
    hd_min_tris: int | None = None
    hd_size: float | None = None
    hd_depth: int | None = None

    def env(self) -> dict[str, str]:
        out = {}
        for k, v in (("QC_PIECE_TPS", self.tps), ("QC_PIECE_MIN", self.min_tris), ("QC_PIECE_SIZE", self.size),
                     ("QC_PIECE_DEPTH", self.depth), ("QC_PIECE_HD_TPS", self.hd_tps),
                     ("QC_PIECE_HD_MIN", self.hd_min_tris), ("QC_PIECE_HD_SIZE", self.hd_size),
                     ("QC_PIECE_HD_DEPTH", self.hd_depth)):
            if v is not None:
                out[k] = str(v)
        return out

    def candidate_min(self) -> int:
        """The smallest MIN_TRIS of either kind (a unit under twice it is never cut)."""
        base = self.min_tris if self.min_tris is not None else PIECES_MIN_TRIS
        return min(base, self.hd_min_tris if self.hd_min_tris is not None else base)

    def label(self) -> str:
        vals = (self.tps, self.min_tris, self.size, self.depth)
        hd = (self.hd_tps, self.hd_min_tris, self.hd_size, self.hd_depth)
        s = ":".join("-" if v is None else str(v) for v in vals)
        return s + ("" if all(v is None for v in hd) else " hd " + ":".join("-" if v is None else str(v) for v in hd))


def res_path(p: Path) -> str:
    """A directory as the bake's Godot sees it: res://... inside the project, else its absolute path."""
    p = p.resolve()
    try:
        return "res://" + p.relative_to(REPO_ROOT.resolve()).as_posix()
    except ValueError:
        return p.as_posix()


def pieces_pass(man: dict, src_mesh: Path, src_dir: Path, jobs: int, log=print, settings: PieceSettings | None = None,
                out_dir: Path | None = None, only: set[str] | None = None) -> int:
    """Frame-rate round 2: once per PIECES_VERSION (marker ``<src_dir>/PIECES_V<n>``), re-bake the units the bake cuts
    into pieces (quest_bake.gd --pieces-only: a candidate is written only when UnitPieces cuts it, the others keep
    their .res), so a delta pack carries only those. The normal bake keeps cutting them from then on. Returns the
    number of candidates checked (0: already done).
    GPU vertex round (11-04): ``settings`` = the cut's thresholds for this pass (QC_PIECE_* in the bake's
    environment); ``out_dir`` = write the cut units there instead of the pack (quest_bake --out-dir: nothing under
    gamedata/ or the converter cache is written, no marker; `pieces_pack` then packs them); ``only`` = these unit ids
    only. Looser thresholds cut every unit the defaults cut (the root's median cut is the same), so the units written
    are all the pack's cut units that change."""
    settings = settings or PieceSettings()
    marker = src_dir / f"PIECES_V{PIECES_VERSION}"
    if out_dir is None and marker.exists():
        return 0
    cand = pieces_candidates(man.get("units", {}), src_mesh, settings.candidate_min(), only)
    if not cand:
        if out_dir is None:
            marker.write_text("0\n")
        return 0
    work = src_dir if out_dir is None else out_dir.parent / (out_dir.name + "_logs")
    work.mkdir(parents=True, exist_ok=True)
    if out_dir is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
    lst = work / "PIECES_UNITS"
    lst.write_text("\n".join(cand))
    n = max(2, jobs)
    t0 = time.time()
    logs = [work / f"pieces_shard_{i}.log" for i in range(n)]
    env = dict(os.environ, **settings.env())
    procs = []
    for i in range(n):
        with open(logs[i], "w", encoding="utf-8") as lf:
            procs.append(subprocess.Popen([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script",
                                           "res://converter/godot/quest_bake.gd", "--", f"--src={src_dir.as_posix()}",
                                           f"--root={RES_ROOT}", f"--shard={i}/{n}", f"--units={lst.as_posix()}",
                                           "--pieces-only", f"--bake-start={int(t0) - 2}"]
                                          + ([f"--out-dir={res_path(out_dir)}"] if out_dir is not None else []),
                                          stdout=lf, stderr=subprocess.STDOUT, env=env))
    ok = True
    for i, pr in enumerate(procs):
        pr.wait()
        ok = ok and pr.returncode == 0
        for ln in logs[i].read_text(encoding="utf-8", errors="replace").splitlines():
            if "[quest_bake] shard" in ln or "[quest_bake] --out-dir" in ln:
                log("  " + ln)
    STAGE_TIMES["godot_pieces"] = round(time.time() - t0, 1)
    log(f"unit pieces v{PIECES_VERSION} ({settings.label()}): {len(cand)} candidates checked in {time.time() - t0:.0f}s"
        + (f" -> {out_dir}" if out_dir is not None else "") + ("" if ok else " (a shard failed: re-run to finish)"))
    if ok and out_dir is None:
        marker.write_text(f"{len(cand)}\n")
    return len(cand)


def pieces_pack(out_dir: Path, pack: Path, log=print) -> int:
    """GPU vertex round (11-04): the units a ``pieces_pass(out_dir=...)`` wrote, packed at their pack paths
    (<RES_ROOT>/m/<unit>.res) into ``pack`` (build/questcity_pieces.pck: quest_world mounts it last, over the deltas;
    `--no-pieces-pack` skips it). Returns the number of units packed."""
    stray = [f.name for f in out_dir.iterdir() if f.suffix != ".res"]
    if stray:
        raise SystemExit(f"{out_dir} holds files that are not units: {stray[:5]}")
    n = sum(1 for _ in out_dir.glob("*.res"))
    tmp = pack.with_suffix(".pck.part")
    tmp.unlink(missing_ok=True)
    r = subprocess.run([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script", "res://converter/godot/pack_dir.gd",
                        "--", f"--src={out_dir.resolve().as_posix()}", f"--dir={RES_ROOT}/m", f"--pack={tmp.resolve().as_posix()}"],
                       capture_output=True, text=True, errors="replace")
    for ln in (r.stdout + r.stderr).splitlines():
        if "[pack_dir]" in ln:
            log("  " + ln)
    if r.returncode != 0 or not tmp.is_file():
        tmp.unlink(missing_ok=True)
        raise SystemExit("pack_dir failed")
    os.replace(tmp, pack)
    log(f"pieces pack: {n} units -> {pack} ({pack.stat().st_size / 2**30:.2f} GB)")
    return n


def bare_audit(log=print) -> int:
    """World-pack round (stability round 7's white hillsides): units holding a surface baked without a material
    (check_pack_deps.gd --bare-only: its material file is not among the .res's dependencies; v13 had them in
    variant units such as s4485d7, from the shards' material race) get their qmesh touched, so the bake that
    follows re-bakes them (quest_bake never bakes a null material now). Returns how many."""
    t0 = time.time()
    lst = SRC_DIR / "BARE_UNITS"
    lst.unlink(missing_ok=True)
    r = subprocess.run([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script", "res://converter/godot/check_pack_deps.gd",
                        "--", f"--root={RES_ROOT}", f"--src={SRC_DIR.as_posix()}", "--bare-only", f"--bare-list={lst.as_posix()}"],
                       capture_output=True, text=True, errors="replace")
    for ln in (r.stdout + r.stderr).splitlines():
        if "material-less" in ln:
            log("  " + ln)
    ids = [x.strip() for x in lst.read_text().splitlines() if x.strip()] if lst.is_file() else []
    n = 0
    for uid in ids:
        qp = SRC_MESH / f"{uid}.qmesh"
        if qp.is_file():
            qp.touch()
            n += 1
    log(f"bare-surface audit: {len(ids)} units with a material-less surface, {n} marked for re-bake "
        f"({time.time() - t0:.0f}s)")
    STAGE_TIMES["bare_audit"] = round(time.time() - t0, 1)
    return n


# ---------------------------------------------------------------------------
# collision: the game's own static map bounds (YBN), what peds collide with


_AC = None
STAGE_TIMES: dict = {}


def _ybn_box(loc) -> tuple | None:
    global _AC
    from gta5.assets import ArchiveCache
    from gta5.ybn import header_box
    if _AC is None:
        _AC = ArchiveCache()
    try:
        r = _AC.read(tuple(loc))
        sysdata = r.system if hasattr(r, "system") else r
        mn, mx = header_box(sysdata)
        return list(loc), list(mn), list(mx)
    except Exception:  # noqa: BLE001
        return None


def ybn_boxes(jobs: int, log=print) -> list:
    """Box of every static map YBN (cached in _tools/cache/gta5_ybn_boxes.json).
    The ``hi@`` (vehicle detail) and ``ma@`` copies are left out; the highest
    priority copy of each name is used (update / DLC overrides first)."""
    from gta5.assets import AssetIndex, _priority
    from gta5.paths import cache_dir
    cp = cache_dir() / "gta5_ybn_boxes_v2.json"
    if cp.is_file():
        return json.loads(cp.read_text())
    idx = AssetIndex.load_or_build()
    # Only world-space map collision: YBNs used as an archetype's physics
    # dictionary (props, buildings) and interior (MLO) bounds are in their
    # object's own frame (found piled up around the world origin: 1.17 M
    # triangles in one sub-chunk at 0,-64). DLC copies of a block's bounds
    # (e.g. hei_hw1_06_0 next to hw1_06_0) are both kept: double faces only.
    local = {a.get("physics_dictionary") for a in idx.archetypes.values() if a.get("physics_dictionary")}
    local |= {h for h, a in idx.archetypes.items() if a.get("kind") == "mlo"}
    locs = []
    for h, ls in idx.files.get("ybn", {}).items():
        n = (idx.names.get(h) or "").lower()
        if n.startswith(("hi@", "ma@")) or h in local:
            continue
        ls = [l for l in ls if ("levels/gta5" in l[0].lower() or "/levels/" in l[0].lower())
              and "/interiors/" not in l[0].lower()]
        if ls:
            locs.append(sorted(ls, key=lambda l: (_priority(l[0]), l[0]))[0])
    out = []
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for r in ex.map(_ybn_box, locs, chunksize=32):
            if r:
                out.append(r)
    cp.write_text(json.dumps(out))
    log(f"ybn index: {len(out)} static bounds")
    return out


def _sub_collision(job) -> tuple[int, int]:
    """Worker: the ped-collidable triangles of the YBNs overlapping one HD
    sub-chunk -> ``<src>/m/s<id>.col`` (a Godot-encoded PackedVector3Array of
    triangle corners, Godot axes)."""
    global _AC
    from gta5.assets import ArchiveCache
    from gta5.ybn import parse_ybn
    sid, x0, y0, size, locs = job
    import hashlib
    cp = SRC_MESH / f"s{sid}.col"
    kp = cp.with_suffix(".colkey")
    key = hashlib.md5(json.dumps([3, x0, y0, size, locs]).encode()).hexdigest()
    if cp.is_file() and kp.is_file() and kp.read_text().startswith(key):
        return sid, int(kp.read_text().split(":")[1])
    if _AC is None:
        _AC = ArchiveCache()
    tris = []
    for loc in locs:
        m = None
        if loc[0] == "@npy":   # interior floor fill (already GTA world space)
            try:
                t = np.load(loc[1])
            except Exception:  # noqa: BLE001
                continue
        else:
            if len(loc) == 2 and isinstance(loc[1], list):   # interior: [loc, 3x4 world matrix]
                loc, m = loc
            try:
                r = _AC.read(tuple(loc))
                b = parse_ybn(r.system if hasattr(r, "system") else r)
            except Exception:  # noqa: BLE001
                continue
            if not b.tris:
                continue
            t = np.concatenate(b.tris)
        if m is not None:
            M = np.asarray(m, np.float64)
            t = (t.reshape(-1, 3) @ M[:, :3].T + M[:, 3]).reshape(t.shape).astype(t.dtype)
        mn = t.min(1)
        mx = t.max(1)
        m = (mx[:, 0] >= x0 - 1) & (mn[:, 0] <= x0 + size + 1) & (mx[:, 1] >= y0 - 1) & (mn[:, 1] <= y0 + size + 1)
        if m.any():
            tris.append(t[m])
    if not tris:
        return sid, 0
    t = np.concatenate(tris).astype(np.float32)
    g = np.empty_like(t)
    g[..., 0], g[..., 1], g[..., 2] = t[..., 0], t[..., 2], -t[..., 1]   # GTA -> Godot
    import zlib
    raw = _var_blob(V_VEC3, len(g) * 3, g.reshape(-1, 3))
    cp.write_bytes(struct.pack("<4sI", b"QCLZ", len(raw)) + zlib.compress(raw, 1))
    kp.write_text(f"{key}:{len(g)}")
    return sid, len(g)


def interior_ybns(cfg: "Config", log=print) -> list:
    """The YBN of each cfg.interiors instance, placed: [(loc, 3x4 matrix as a
    list, world box min, max, story layer)]. Interior bounds are in the interior's frame
    (left out of ybn_boxes); the ``hi@`` copy is the vehicles' detail. Story-state interiors: the island leaves out
    a layer member's (the story pack carries it), the story pack tags each with its layer (interior_story)."""
    if not cfg.interiors:
        return []
    import build_scene as bs
    from gta5.assets import ArchiveCache
    from gta5.hashes import joaat
    from gta5.ybn import header_box
    ms = bs.MapState()
    ac = ArchiveCache()
    out = []
    story_of = interior_story(cfg)
    for h, ipos, Ri, yn in interior_instances(ms, cfg):
        cut, part = story_of(yn)
        if cut:
            continue
        nm = ms.idx.names.get(h, "")
        loc = ms.idx.locate("ybn", joaat(nm)) if nm else None
        if loc is None:
            log(f"  interior {nm}: no ybn")
            continue
        r = ac.read(tuple(loc))
        mn, mx = header_box(r.system if hasattr(r, "system") else r)
        corners = np.array([[a, b, c] for a in (mn[0], mx[0]) for b in (mn[1], mx[1]) for c in (mn[2], mx[2])], np.float64)
        w = corners @ Ri.T + ipos
        m = np.hstack([Ri, ipos.reshape(3, 1)])
        out.append((list(loc), m.tolist(), w.min(0).tolist(), w.max(0).tolist(), part))
        log(f"  interior {nm} ({yn}): collision {loc[1]}, box {np.round(w.min(0), 1).tolist()} .. {np.round(w.max(0), 1).tolist()}")
    return out


def _tri_cover(t: np.ndarray, pts: np.ndarray) -> np.ndarray:
    """For each 2D point: the z values of the triangles (n, 3, 3) above / below it -> list of arrays."""
    out = []
    a, b, c = t[:, 0, :2], t[:, 1, :2], t[:, 2, :2]
    v0, v1 = c - a, b - a
    d00, d01, d11 = (v0 * v0).sum(1), (v0 * v1).sum(1), (v1 * v1).sum(1)
    den = d00 * d11 - d01 * d01
    ok = np.abs(den) > 1e-12
    zc = t[:, :, 2].mean(1)
    lo, hi = t[:, :, :2].min(1), t[:, :, :2].max(1)
    for p in pts:
        m = ok & (lo[:, 0] <= p[0]) & (hi[:, 0] >= p[0]) & (lo[:, 1] <= p[1]) & (hi[:, 1] >= p[1])
        if not m.any():
            out.append(np.zeros(0))
            continue
        v2 = p - a[m]
        d20, d21 = (v2 * v0[m]).sum(1), (v2 * v1[m]).sum(1)
        u = (d11[m] * d20 - d01[m] * d21) / den[m]
        w = (d00[m] * d21 - d01[m] * d20) / den[m]
        inside = (u >= 0) & (w >= 0) & (u + w <= 1)
        out.append(zc[m][inside])
    return out


def _faces_up(t: np.ndarray, n: np.ndarray) -> np.ndarray:
    """Which (horizontal) triangles face up. The merged meshes' winding is
    flipped for Godot, so the geometric normal can point either way: a face
    counts as up when the room's open space is above it, i.e. the normal of
    the winding as exported (GTA counter-clockwise) has +z."""
    return n[:, 2] > 0


## doors round 10-27: archetype flag bit 26 marks doors (converter/doors.py); a door's render faces are no floor
## (the 24/7's push-bar tops 1.3 m up became fill triangles across its doorway: the player could not walk through)
DOOR_FLAG = 1 << 26


def fill_source(arch: dict | None) -> bool:
    """Whether an interior entity's render faces may become floor fill: not a door (DoorSystem moves those)."""
    return arch is not None and not (int(arch.get("flags", 0)) & DOOR_FLAG)


def interior_floor_fill(cfg: "Config", log=print) -> list:
    """VR-playability approximation for interiors whose YBN leaves rooms
    without ped collision (seen: v_cashdepot, the prologue's corridors): the
    upward-facing triangles of the interior's own render meshes at its floor
    levels, kept only where the YBN has no ped surface under them (none from
    5 m below to 0.6 m above: a hole in the floor, not a table or shelf top
    whose collision is the prop's own). One
    .npy of GTA-space triangles per instance (SRC_MESH/ifill_<name>_<i>.npy)
    -> [(path, world box min, max, story layer)]; the area filled is logged per interior (story-state interiors as
    interior_ybns: the island leaves out a layer member's, the story pack tags it with its layer)."""
    if not cfg.interiors or not cfg.interior_floor_fill:
        return []
    import build_scene as bs
    from gta5.assets import ArchiveCache
    from gta5.hashes import joaat
    from gta5.ybn import parse_ybn
    ms = bs.MapState()
    ac = ArchiveCache()
    out = []
    total = 0.0
    story_of = interior_story(cfg)
    for ii, (h, ipos, Ri, yn) in enumerate(interior_instances(ms, cfg)):
        cut, part = story_of(yn)
        if cut:
            continue
        nm = ms.idx.names.get(h, f"0x{h:08x}")
        loc = ms.idx.locate("ybn", joaat(nm))
        if loc is None:
            continue
        r = ac.read(tuple(loc))
        b = parse_ybn(r.system if hasattr(r, "system") else r)
        if not b.tris:
            continue
        yt = np.concatenate(b.tris).astype(np.float64)
        yt = (yt.reshape(-1, 3) @ Ri.T + ipos).reshape(-1, 3, 3)
        # the interior's floor levels: heights of its upward ped surfaces covering >= 2 m2
        nrm = np.cross(yt[:, 1] - yt[:, 0], yt[:, 2] - yt[:, 0])
        area = 0.5 * np.linalg.norm(nrm, axis=1)
        up = nrm[:, 2] / (2 * area + 1e-12) > 0.9
        lv = np.round(yt[up][:, :, 2].mean(1), 1)
        levels = [z for z in np.unique(lv) if area[up][lv == z].sum() >= 2.0]
        if not levels:
            continue
        cand = []
        for rec in interior_entities(ms, h, ipos, Ri):
            if not fill_source(ms.idx.archetypes.get(int(rec["archetype"]))):
                continue
            g = load_glb(ms.idx.names.get(int(rec["archetype"]), ""))
            if g is None:
                continue
            doc, binary = g
            xf = bs.godot_transform(rec)
            B = np.array([xf[0:3], xf[3:6], xf[6:9]], np.float64)
            o = np.array(xf[9:12], np.float64)
            for mesh in doc.get("meshes", []):
                if mesh.get("name", "").partition(":")[0] != "high":
                    continue
                for prim in mesh["primitives"]:
                    pos = accessor_array(doc, binary, prim["attributes"]["POSITION"]).astype(np.float64)
                    idx = accessor_array(doc, binary, prim["indices"]).astype(np.int64).reshape(-1, 3)
                    if not len(idx) or not np.isfinite(pos).all():
                        continue
                    gp = pos @ B + o                       # Godot world
                    wp = np.stack([gp[:, 0], -gp[:, 2], gp[:, 1]], 1)   # GTA world
                    t = wp[idx]
                    n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
                    ln = np.linalg.norm(n, axis=1)
                    # upward faces only (Godot's clockwise front faces: GTA-space normal +z)
                    keep = (ln > 1e-9) & (np.abs(n[:, 2]) / np.maximum(ln, 1e-12) > 0.9)
                    keep &= _faces_up(t, n)
                    zc = t[:, :, 2].mean(1)
                    keep &= np.min(np.abs(zc[:, None] - np.array(levels)[None, :]), axis=1) < 0.35
                    if keep.any():
                        cand.append(t[keep])
        if not cand:
            continue
        cand = np.concatenate(cand)
        # only where the YBN has no ped surface under the candidate (5 m below
        # .. 0.6 m above): the first version filled every up-facing render
        # surface 0.6 m or more over the floor (table, counter, shelf tops:
        # 447 of 452 interiors), though the YBN floors are there
        cz = _tri_cover(yt, cand.mean(1)[:, :2])
        zc = cand[:, :, 2].mean(1)
        fill = np.array([not (len(z) and ((z - zc[i] > -5.0) & (z - zc[i] < 0.6)).any()) for i, z in enumerate(cz)], bool)
        if not fill.any():
            continue
        ft = cand[fill].astype(np.float32)
        a2 = float((0.5 * np.linalg.norm(np.cross(ft[:, 1] - ft[:, 0], ft[:, 2] - ft[:, 0]), axis=1)).sum())
        total += a2
        SRC_MESH.mkdir(parents=True, exist_ok=True)
        path = SRC_MESH / f"ifill_{nm}_{ii}.npy"
        np.save(path, ft)
        flat = ft.reshape(-1, 3)
        out.append((str(path), flat.min(0).tolist(), flat.max(0).tolist(), part))
        log(f"  interior floor fill {nm} ({yn}): {len(ft)} triangles, {a2:.0f} m2 where its YBN has no ped floor")
    if out:
        log(f"  interior floor fill: {len(out)} interiors, {total:.0f} m2 (VR approximation, FORMATS.md)")
    return out


## Pre-baked night lighting (FORMATS "Pre-baked night lighting", gta5/bakedlights.py): the fixed map lights' light per
## vertex (CUSTOM3) of every static unit up to BAKED_LIGHTS_MAX_LEVEL (HD and LOD cells: the coarser SLOD meshes' vertices
## are tens of metres apart, a lamp's few metres of light would land on them as blotches), and
## <pack>/baked_lights.bin (one byte per lights.bin light: 1 = its whole reach inside the pack's rect, baked; quest_lights
## then shades it on the map no more; 2 = baked, but a downward lamp whose floor no vertex samples (bakedlights
## FLOOR_PROBE_R): its pool card stays). Incremental: <src>/baked_lights.json keeps each unit's light key, so only units
## whose lights changed (or whose qmesh was re-merged: no key in its header) are rewritten and re-baked by Godot.
## QC_BAKED_LIGHTS=0 skips the stage (and removes baked_lights.bin: the runtime shades every light live).
BAKED_LIGHTS_MAX_LEVEL = 1
ENV_LIGHTS = REPO_ROOT / "gamedata" / "env" / "lights.bin"
ENV_LIGHTS_HD = REPO_ROOT / "gamedata" / "env" / "lights_hd.bin"
_BL_SET = None


def unit_levels(man: dict) -> dict[str, int]:
    """Unit id -> pack level (cell selves / timed units: their cell's; sub-chunk units: 0)."""
    lv: dict[str, int] = {}
    for c in man.get("cells", []):
        if c.get("self"):
            lv[c["self"]] = int(c["level"])
        for t in c.get("timed", []) or []:
            lv[t[0] if isinstance(t, list) else t] = int(c["level"])
    for uid in man.get("units", {}):
        lv.setdefault(uid, 0)
    return lv


## Interiors round 2 (FORMATS "Interiors round 2: baked interior lights"): the units of a sealed interior (bakedlights
## sealed_interiors) take its own lights (interiors.json), cut finer where they reach (bakedlights.tessellate); the
## runtime reads <pack>/baked_interiors.json (beside baked_lights.bin) to stop shading those lights on the map live.
## QC_BAKED_INTERIORS=0: interior units bake the map lights as before (and no baked_interiors.json).
ENV_JSON = REPO_ROOT / "gamedata" / "env" / "environment.json"
_BL_INT: dict = {}        # worker: interior id -> its lights (interiors.json dicts)
_BL_INT_SETS: dict = {}   # worker: interior id -> LightSet (built on first use)


def _bl_init(lights: str, lights_hd: str, interiors: dict | None = None) -> None:
    global _BL_SET, _BL_INT
    from gta5 import bakedlights as bl
    _BL_SET = bl.load_lights(Path(lights), Path(lights_hd))
    _BL_INT = interiors or {}
    _BL_INT_SETS.clear()


def _bl_job(job: tuple) -> tuple:
    uid, path, prev = job[:3]
    iid = job[3] if len(job) > 3 else None
    from gta5 import bakedlights as bl
    try:
        iset = None
        if iid is not None:
            if iid not in _BL_INT_SETS:
                _BL_INT_SETS[iid] = bl.interior_light_set(_BL_INT.get(iid, []))
            iset = _BL_INT_SETS[iid]
        return uid, bl.bake_qmesh(Path(path), _BL_SET, prev_key=prev, interior=iset), None
    except Exception as e:  # noqa: BLE001 - one bad unit must not stop the stage
        return uid, None, f"{type(e).__name__}: {e}"


def interior_units(man: dict) -> dict[str, str]:
    """Unit id -> the interior id ("name#n", as interiors.json) of the room / inside-only units of the manifest's
    sub-chunk sets ("@<interior id>:<room>" and "@<interior id>:<room>^")."""
    out: dict[str, str] = {}
    for s in man.get("subs", []):
        for ent in s.get("sets", []) or []:
            if len(ent) >= 2 and isinstance(ent[1], str) and ent[1].startswith("@"):
                out[ent[0]] = ent[1][1:].rsplit(":", 1)[0]
    return out


def sealed_interior_lights(interiors_json: Path, env_json: Path, log=print) -> dict[str, list]:
    """Interior id -> its lights, for every sealed interior of the pack's interiors.json (bakedlights
    sealed_interiors on environment.json's timecycle modifiers); {} when either file is missing."""
    from gta5 import bakedlights as bl
    if os.environ.get("QC_BAKED_INTERIORS") == "0":
        return {}
    if not interiors_json.is_file() or not env_json.is_file():
        log(f"baked interior lights: {interiors_json if not interiors_json.is_file() else env_json} missing: off")
        return {}
    ints = json.loads(interiors_json.read_text()).get("interiors", [])
    mods = json.loads(env_json.read_text()).get("tc_modifiers", {})
    sealed = bl.sealed_interiors(ints, mods)
    return {str(e["id"]): e.get("lights", []) for e in ints if str(e.get("id")) in sealed}


def baked_light_flags(ls, rect, floor: set | None = None) -> np.ndarray:
    """1 per light whose whole reach lies inside the pack's rect (GTA x0 y0 x1 y1): every static unit it lights is
    in the pack, so it is baked; 2 for such a downward lamp (dir.y < -0.3) not in ``floor`` (no floor vertex under it)."""
    x0, y0, x1, y1 = rect
    gx, gy = ls.pos[:, 0], -ls.pos[:, 2]
    r = ls.reach
    f = ((gx - r >= x0) & (gx + r <= x1) & (gy - r >= y0) & (gy + r <= y1)).astype(np.uint8)
    if floor is not None:
        down = ls.dir[:, 1] < -0.3
        sampled = np.zeros(len(f), bool)
        sampled[np.fromiter(floor, np.int64, len(floor))] = True
        f[(f == 1) & down & ~sampled] = 2
    return f


def lights_stage(man: dict, jobs: int, src_mesh: Path | None = None, out_bin: Path | None = None,
                 units: list | None = None, max_level: int | None = None, rect=None, log=print,
                 interiors_json: Path | None = None, man_path: Path | None = None) -> dict:
    """Bakes the map lights into the units' qmesh files (see above), and the sealed interiors' own lights into
    their units (interiors_json: the pack's interiors.json). ``man_path``: the manifest file to update with the
    interior units' new triangle / vertex counts (their cut). Returns the stage's numbers."""
    from gta5 import bakedlights as bl
    src_mesh = src_mesh or SRC_MESH
    out_bin = out_bin or (QUEST_DIR / "baked_lights.bin")
    out_int = out_bin.with_name("baked_interiors.json")
    max_level = BAKED_LIGHTS_MAX_LEVEL if max_level is None else max_level
    if os.environ.get("QC_BAKED_LIGHTS") == "0":
        out_bin.unlink(missing_ok=True)
        out_int.unlink(missing_ok=True)
        log("baked lights: off (QC_BAKED_LIGHTS=0)")
        return {}
    if not ENV_LIGHTS.is_file():
        log(f"baked lights: {ENV_LIGHTS} missing (converter/environment.py --stage lights): skipped")
        return {}
    t0 = time.time()
    cache_p = src_mesh.parent / "baked_lights.json"
    try:
        cache = json.loads(cache_p.read_text()) if cache_p.is_file() else {}
    except (OSError, ValueError):
        cache = {}
    if cache.get("_version") != bl.BAKE_VERSION + 100:
        cache = {"_version": bl.BAKE_VERSION + 100}   # (+100: entries {"k": stamp, "f": floor-sampled lights})
    lv = unit_levels(man)
    want = units if units is not None else [u for u in man["units"] if lv.get(u, 0) <= max_level]
    ilights = sealed_interior_lights(interiors_json or (QUEST_DIR / "interiors.json"), ENV_JSON, log)
    iunit = {u: i for u, i in interior_units(man).items() if i in ilights}
    todo = [(u, str(src_mesh / f"{u}.qmesh"), (cache.get(u) or {}).get("k"), iunit.get(u))
            for u in want if (src_mesh / f"{u}.qmesh").is_file()]
    st = {"units": len(todo), "baked": 0, "cleared": 0, "unchanged": 0, "none": 0, "failed": 0, "verts": 0, "lit_verts": 0,
          "interior_units": sum(1 for t in todo if t[3] is not None), "interior_tris_added": 0}
    baked_int: dict[str, int] = {}
    man_changed = False
    with ProcessPoolExecutor(max_workers=max(1, jobs), initializer=_bl_init,
                             initargs=(str(ENV_LIGHTS), str(ENV_LIGHTS_HD), ilights)) as ex:
        for i, (uid, r, err) in enumerate(ex.map(_bl_job, todo, chunksize=16)):
            if err is not None or r is None:
                st["failed"] += 1
                log(f"  baked lights: {uid} failed: {err}")
                continue
            st[r["state"]] += 1
            st["verts"] += r["verts"]
            st["lit_verts"] += max(r["lit_verts"], 0)
            cache[uid] = {"k": r["key"], "f": r["floor"] if "floor" in r else (cache.get(uid) or {}).get("f", [])}
            iid = iunit.get(uid)
            if iid is not None:
                baked_int[iid] = len(ilights[iid])
                st["interior_tris_added"] += int(r.get("tris_added", 0))
            else:
                st["pool_tris_added"] = st.get("pool_tris_added", 0) + int(r.get("tris_added", 0))
            # the cut units' new triangle / vertex counts (sealed interiors; the exterior pool lights' cut)
            if "tris_after" in r and uid in man["units"]:
                man["units"][uid]["tris"] = r["tris_after"]
                man["units"][uid]["verts"] = r["verts_after"]
                man_changed = True
            if (i + 1) % 20000 == 0:
                log(f"  baked lights: {i + 1} / {len(todo)} units ({time.time() - t0:.0f}s)")
                cache_p.write_text(json.dumps(cache))
    cache_p.write_text(json.dumps(cache))
    if man_changed and man_path is not None:
        man_path.write_text(json.dumps(man, separators=(",", ":")))
    # the sealed interiors whose units carry their own lights: quest_lights / quest_interiors stop shading those
    # lights on the map (they still light peds and vehicles)
    out_int.parent.mkdir(parents=True, exist_ok=True)
    out_int.write_text(json.dumps({"version": 1, "interiors": dict(sorted(baked_int.items()))}, separators=(",", ":")))
    st["interiors_baked"] = len(baked_int)
    ls = bl.load_lights(ENV_LIGHTS, ENV_LIGHTS_HD)
    floor = {int(i) for u in want for i in (cache.get(u) or {}).get("f", [])}
    flags = baked_light_flags(ls, rect if rect is not None else man.get("rect", [-1e9, -1e9, 1e9, 1e9]), floor)
    out_bin.parent.mkdir(parents=True, exist_ok=True)
    out_bin.write_bytes(flags.tobytes())
    st["lights_baked"] = int((flags > 0).sum())
    st["lights_keep_pool"] = int((flags == 2).sum())
    st["seconds"] = round(time.time() - t0, 1)
    STAGE_TIMES["baked_lights"] = st["seconds"]
    log("baked lights: " + json.dumps(st))
    return st


INTERIOR_CFG: "Config | None" = None


def collision_stage(jobs: int, log=print) -> None:
    """Per HD sub-chunk: the game's static collision (YBN children whose include
    flags have PED: walkable geometry incl. the MAP_STAIRS ramps), as trimesh
    collision for the rig; interiors' bounds placed by their instance. Updates
    the manifest."""
    man = json.loads((QUEST_DIR / "manifest.json").read_text())
    boxes = ybn_boxes(jobs, log)
    # only the bounds of ymaps the pack draws (hidden_collision.py: the MP gates at Fort Zancudo, MP yachts ...);
    # their DLC copies of drawn bounds too when DROP_DUPLICATE_COLLISION (the next world pack: about half the faces)
    import hidden_collision as hc
    n0 = len(boxes)
    if ONLY_YMAP_NAMES:
        # the Online map extras: only their own ymaps' bounds (the island pack leaves exactly these out)
        boxes = [b for b in boxes if hc.ybn_ymap(str(b[0][1])) in ONLY_YMAP_NAMES]
        log(f"collision: {len(boxes)} of {n0} static YBNs are the extras' own")
    else:
        hidden = hc.hidden_for_pack(boxes, os.environ.get("QC_PACK_REGION", "island"))
        boxes = hc.filter_boxes(boxes, hidden, DROP_DUPLICATE_COLLISION)
        log(f"collision: {n0 - len(boxes)} of {n0} static YBNs left out (their ymaps are not drawn)")
    # water round 10-27: squares with the game's collision but no HD sub-chunk (open sea floor, lake and river beds)
    interior_boxes = interior_ybns(INTERIOR_CFG, log) if INTERIOR_CFG else []
    fills = interior_floor_fill(INTERIOR_CFG, log) if INTERIOR_CFG else []
    added = add_collision_only_subs(man, boxes, layer_interior_boxes(interior_boxes, fills))
    log(f"collision: {added} collision-only sub-chunks (squares with static bounds and nothing drawn: sea and lake beds)")
    SRC_MESH.mkdir(parents=True, exist_ok=True)
    jobs_l = collision_jobs(man, boxes, interior_boxes, fills)
    n_t = 0
    have = {}
    t0 = time.time()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for sid, n in ex.map(_sub_collision, jobs_l, chunksize=4):
            have[sid] = n
            n_t += n
    for s in man["subs"]:
        s["collision"] = f"{RES_ROOT}/m/s{s['id']}_col.res" if have.get(s["id"]) else None
    (QUEST_DIR / "manifest.json").write_text(json.dumps(man, separators=(",", ":")))
    log(f"collision: {sum(1 for v in have.values() if v)} of {len(man['subs'])} sub-chunks, {n_t} triangles "
        f"({time.time() - t0:.0f}s)")
    STAGE_TIMES["collision"] = round(time.time() - t0, 1)


## the Online map extras (--region extras): the ymap names whose static YBNs are the pack's collision
ONLY_YMAP_NAMES: set = set()

## hidden_collision.py: the hidden DLC copies of drawn bounds (hei_cs3_07_0 beside cs3_07_0) left out too. On since
## the batched full world rebuild (PACK_REBUILD_QUEUE.md "Full rebuild 10-25"): it changes most sub-chunks' collision,
## so it ships only in a fresh base pack (questcity_collision.pck deleted from the headset with it)
DROP_DUPLICATE_COLLISION = True


def collision_only_squares(subs: list, boxes: list, grid: float, rect: list | None) -> list[tuple[int, int]]:
    """The grid squares (GTA x, y index at ``grid`` m) that a static YBN's box overlaps (collision_jobs' 1 m margin)
    but no sub-chunk covers, inside ``rect`` (min x, min y, max x, max y) when given. Sorted.

    Water round 10-27: sub-chunks were made only where the map draws HD entities, and the collision stage bakes per
    sub-chunk, so the game's bounds of open-sea squares (the seabed off the west coast, lake and river beds) were
    never baked: 6,599 of the 21,970 squares the static bounds cover in the 10-25 pack, 5,442 of them under the
    water quads. The 10-26 headset session walked off the beach at the Zancudo river mouth (-2338, 2603) into such
    a square and fell for ever."""
    have = {(int(s["grid"][0]), int(s["grid"][1])) for s in subs}
    out: set[tuple[int, int]] = set()
    for b in boxes:
        mn, mx = b[1], b[2]
        if rect is not None and (mx[0] < rect[0] or mn[0] > rect[2] or mx[1] < rect[1] or mn[1] > rect[3]):
            continue
        for gx in range(math.floor((mn[0] - 1) / grid), math.floor((mx[0] + 1) / grid) + 1):
            for gy in range(math.floor((mn[1] - 1) / grid), math.floor((mx[1] + 1) / grid) + 1):
                if rect is not None and ((gx + 1) * grid < rect[0] or gx * grid > rect[2] or (gy + 1) * grid < rect[1]
                                         or gy * grid > rect[3]):
                    continue
                if (gx, gy) not in have:
                    out.add((gx, gy))
    return sorted(out)


def layer_interior_boxes(interior_boxes: list, fills: list) -> dict[str, list]:
    """Story-state interiors: each layer's interior YBN and floor-fill boxes as (source, min, max) like ybn_boxes'
    rows (add_collision_only_subs: a layer's squares its interiors cover need its collision too). {} on the island."""
    out: dict[str, list] = {}
    for ib in interior_boxes:
        if _ipart(ib, 4):
            out.setdefault(_ipart(ib, 4), []).append((ib[0], ib[2], ib[3]))
    for f in fills:
        if _ipart(f, 3):
            out.setdefault(_ipart(f, 3), []).append((f[0], f[1], f[2]))
    return out


def add_collision_only_subs(man: dict, boxes: list, extra_parts: dict | None = None) -> int:
    """Appends a sub-chunk with nothing drawn (aabb / pbox / core null, no variants, ``col_only``) for every
    collision_only_squares square; the collision stage then bakes its bounds like any other (streamer.gd already
    streams a sub-chunk's collision by its grid square when it draws nothing). Idempotent: earlier collision-only
    sub-chunks (always the manifest's last) are dropped first. Returns how many were added."""
    subs = man["subs"]
    while subs and subs[-1].get("col_only"):
        subs.pop()
    nv = len(subs[0]["variants"]) if subs else len(Config.hd_variants)
    by_part = part_boxes(boxes)
    for part, pb in (extra_parts or {}).items():
        by_part[part] = list(by_part.get(part, [])) + list(pb)
    if by_part:
        # story-state layers: per layer, the squares its own YBNs cover and none of its sub-chunks does
        n = 0
        for part, pb in sorted(by_part.items()):
            own = [s for s in subs if s.get("part") == part]
            for gx, gy in collision_only_squares(own, pb, GRID[0], man.get("rect")):
                subs.append({"id": len(subs), "cell": -1, "aabb": None, "grid": [gx, gy], "pbox": None, "core": None,
                             "variants": [None] * nv, "timed": [], "sets": [], "collision": None, "col_only": True,
                             "part": part})
                n += 1
        return n
    squares = collision_only_squares(subs, boxes, GRID[0], man.get("rect"))
    for gx, gy in squares:
        subs.append({"id": len(subs), "cell": -1, "aabb": None, "grid": [gx, gy], "pbox": None, "core": None,
                     "variants": [None] * nv, "timed": [], "sets": [], "collision": None, "col_only": True})
    return len(squares)


def part_boxes(boxes: list, parts: dict | None = None) -> dict[str, list]:
    """Story-state layers (story_layers.PARTS: member ymap -> layer): each layer's static YBN boxes (by the YBN's
    ymap name, hidden_collision.ybn_ymap). {} outside the story pack."""
    import hidden_collision as hc
    import story_layers as sl
    parts = sl.PARTS if parts is None else parts
    out: dict[str, list] = {}
    if not parts:
        return out
    for b in boxes:
        p = parts.get(hc.ybn_ymap(str(b[0][1])))
        if p:
            out.setdefault(p, []).append(b)
    return out


def _ipart(t, k: int) -> str:
    """The story layer of an interior_ybns / interior_floor_fill tuple (element ``k``; "" when untagged)."""
    return str(t[k]) if len(t) > k and t[k] else ""


def collision_jobs(man: dict, boxes: list, interior_boxes: list, fills: list) -> list:
    """_sub_collision's job per HD sub-chunk: (id, x0, y0, size, the YBN locations overlapping it)."""
    g = GRID[0]
    jobs_l = []
    by_part = part_boxes(boxes)
    for s in man["subs"]:
        gx, gy = s["grid"]
        x0, y0 = gx * g, gy * g
        # (a story layer's sub-chunk: that layer's own YBNs only, whatever else lies in its square)
        sb = by_part.get(s["part"], []) if s.get("part") else boxes
        locs = [b[0] for b in sb if b[2][0] >= x0 - 1 and b[1][0] <= x0 + g + 1 and b[2][1] >= y0 - 1 and b[1][1] <= y0 + g + 1]
        # interiors: [loc, 3x4 world matrix] (their bounds are in the interior's frame); a story layer's sub-chunk
        # takes its own layer's interiors only, the region's the untagged ones
        sp = s.get("part") or ""
        locs += [[ib[0], ib[1]] for ib in interior_boxes
                 if _ipart(ib, 4) == sp and ib[3][0] >= x0 - 1 and ib[2][0] <= x0 + g + 1 and ib[3][1] >= y0 - 1
                 and ib[2][1] <= y0 + g + 1]
        # interior floor fill: ["@npy", path] (GTA-space triangles)
        locs += [["@npy", f[0], int(os.path.getmtime(f[0]))] for f in fills
                 if _ipart(f, 3) == sp and f[2][0] >= x0 - 1 and f[1][0] <= x0 + g + 1 and f[2][1] >= y0 - 1
                 and f[1][1] <= y0 + g + 1]
        jobs_l.append((s["id"], x0, y0, g, locs))
    return jobs_l


# ---------------------------------------------------------------------------
# loading screen (the game's own story-mode loading artwork and text)

LOADING_DIR = QUEST_DIR / "loading"


def gxt2_strings(data: bytes) -> dict[int, str]:
    """GXT2 text table: ``2TXG``, u32 count, count x (u32 label hash, u32
    offset), then NUL-terminated UTF-8 strings at those offsets."""
    if data[:4] != b"2TXG":
        return {}
    n = struct.unpack_from("<I", data, 4)[0]
    out = {}
    for i in range(n):
        h, off = struct.unpack_from("<II", data, 8 + i * 8)
        end = data.find(b"\0", off)
        out[h] = data[off:end if end >= 0 else len(data)].decode("utf-8", "replace")
    return out


def find_text(labels: list[str]) -> dict[str, str]:
    """Looks the labels up in the American global text (base game, then the
    update's copy overrides)."""
    from gta5.hashes import joaat
    from gta5.keys import load_keys
    from gta5.paths import gta5_dir
    from gta5.rpf import BinaryEntry, RpfArchive
    keys = load_keys()
    want = {joaat(l): l for l in labels}
    out: dict[str, str] = {}

    def visit(a, depth: int) -> None:
        for e in a.files():
            ep = a.entry_path(e).lower()
            if isinstance(e, BinaryEntry) and e.ext == "rpf" and depth < 3 and ("data" in ep or "lang" in ep or "american" in ep):
                try:
                    visit(a.open_nested(e), depth + 1)
                except Exception:  # noqa: BLE001
                    pass
            elif ep.endswith("global.gxt2") and "american" in (a.path + ep).lower():
                for h, txt in gxt2_strings(a.read(e)).items():
                    if h in want:
                        out[want[h]] = txt

    for top in ("x64b.rpf", "update/update.rpf"):
        f = gta5_dir() / top
        if f.is_file():
            with RpfArchive.open(str(f), keys, display_path=top) as a:
                visit(a, 0)
    return out


def loading_assets(log=print) -> dict:
    """The story-mode loading screen from the player's files:
    ``scaleform_platform_pc.rpf/loadingscreen<N>.ytd`` (a background panel and
    one or more foreground cut-outs per screen), the GTA V logo
    (``loadingscreen_newgame.ytd``), the spinner (``loadingscreen_startup.ytd``
    gtav_savingspinner_ib) and the spinner label LOADING_SPLAYER_L from
    global.gxt2. Written as PNG (+ Godot import) to gamedata/quest/loading/."""
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.hashes import joaat
    from gta5.ytd import parse_ytd
    idx = AssetIndex.load_or_build()
    ac = ArchiveCache()
    LOADING_DIR.mkdir(parents=True, exist_ok=True)

    def ytd(name):
        loc = idx.locate("ytd", joaat(name))
        return parse_ytd(ac.read(loc)) if loc else None

    def save(t, fname: str) -> str:
        t.save_png(LOADING_DIR / fname)
        imp = LOADING_DIR / (fname + ".import")
        if not imp.is_file():
            imp.write_text('[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\n\n[params]\n\n'
                           "compress/mode=0\nmipmaps/generate=true\n")
        return f"{RES_ROOT}/loading/{fname}"

    doc: dict = {"screens": [], "source": "scaleform_platform_pc.rpf/loadingscreen<N>.ytd"}
    for i in range(64):
        td = ytd(f"loadingscreen{i}")
        if td is None:
            continue
        scr = {"background": None, "foreground": []}
        for t in td.textures:
            if t.name.lower() == "background":
                scr["background"] = save(t, f"ls{i}_background.png")
            elif t.name.lower().startswith("foreground"):
                scr["foreground"].append(save(t, f"ls{i}_{t.name.lower()}.png"))
        if scr["background"]:
            doc["screens"].append(scr)
    td = ytd("loadingscreen_newgame")
    for t in (td.textures if td else []):
        if "logo" in t.name.lower():
            doc["logo"] = save(t, "gtav_logo.png")
    td = ytd("loadingscreen_startup")
    for t in (td.textures if td else []):
        if t.name.lower() == "gtav_savingspinner_ib":
            doc["spinner"] = save(t, "spinner.png")
    try:
        doc["text"] = find_text(["LOADING_SPLAYER_L"])
    except Exception as ex:  # noqa: BLE001
        log(f"loading text not found: {ex}")
        doc["text"] = {}
    (LOADING_DIR / "loading.json").write_text(json.dumps(doc, indent=1))
    log(f"loading screen: {len(doc['screens'])} screens, logo {'logo' in doc}, spinner {'spinner' in doc}, "
        f"text {doc['text']}")
    return doc


def report(man: dict, log=print) -> dict:
    units = man["units"]
    groups = man.get("pages", {})
    rep: dict = {}
    tex_total = sum(g.get("vram", 0) for g in groups.values())
    rep["pages"] = len(groups)
    geo_total = sum(u["gpu_bytes"] for u in units.values())
    files = list(QUEST_DIR.rglob("*.res"))
    rep["res_by_dir_mb"] = {d: round(sum(f.stat().st_size for f in (QUEST_DIR / d).glob("*.res")) / 2**20, 1)
                            for d in ("m", "t")}
    rep["units"] = len(units)
    rep["tris_total"] = sum(u["tris"] for u in units.values())
    rep["geometry_gpu_mb"] = round(geo_total / 2**20, 1)
    rep["texture_vram_mb_quest"] = round(tex_total / 2**20, 1)
    rep["res_files_mb"] = round(sum(f.stat().st_size for f in files) / 2**20, 1)
    if PACK_PATH.is_file():
        rep["pack_mb"] = round(PACK_PATH.stat().st_size / 2**20, 1)
    # per level-1 cell: everything its HD view needs (sub-chunk variants + its groups)
    per_cell = []
    for c in man["cells"]:
        if c["level"] != 1 or not c["subs"]:
            continue
        gids = set()
        geo = 0
        for si in c["subs"]:
            for uid in [man["subs"][si].get("core")] + man["subs"][si]["variants"]:
                if uid and uid in units:
                    geo += units[uid]["gpu_bytes"]
                    gids |= set(units[uid]["pages"])
        tex = sum(groups.get(g, {}).get("vram", 0) for g in gids)
        per_cell.append((geo + tex) / 2**20)
    if per_cell:
        a = np.array(per_cell)
        rep["level1_cell_hd_mb"] = {"mean": round(float(a.mean()), 1), "p95": round(float(np.percentile(a, 95)), 1),
                                    "max": round(float(a.max()), 1), "cells": len(a)}
    by_kind = {}
    for uid, u in units.items():
        k = ("hd_core" if uid.endswith("c") else "hd_delta" + uid[-1]) if uid.startswith("s") else "self"
        b = by_kind.setdefault(k, {"units": 0, "tris": 0, "gpu_mb": 0.0})
        b["units"] += 1
        b["tris"] += u["tris"]
        b["gpu_mb"] += u["gpu_bytes"] / 2**20
    for b in by_kind.values():
        b["gpu_mb"] = round(b["gpu_mb"], 1)
    rep["by_kind"] = by_kind
    log(json.dumps(rep, indent=1))
    (QUEST_DIR / "report.json").write_text(json.dumps(rep, indent=1))
    return rep


set_pack(os.environ.get("QC_PACK_REGION", "island"))   # workers: the parent's region


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--region", choices=sorted(REGIONS), default="legion", help="named region (see REGIONS)")
    ap.add_argument("--rect", nargs=4, type=float, help="custom region: GTA xmin ymin xmax ymax")
    ap.add_argument("--hour", type=int, default=14)
    ap.add_argument("--lod-scale", type=float, default=1.0)
    ap.add_argument("--tex-max", type=int, default=2048, help="largest texture layer (the game's full resolution by default)")
    ap.add_argument("--stage", choices=("all", "data", "occluders", "collision", "loading", "lights", "pieces", "pieces-pack",
                                        "godot", "pack", "report"), default="all")
    # GPU vertex round (11-04): the cut into pieces (unit_pieces.gd's settings for this run) and a side output
    ap.add_argument("--piece-tps", type=int, help="pieces: triangles a piece keeps per surface (unit_pieces TRIS_PER_SURFACE)")
    ap.add_argument("--piece-min", type=int, help="pieces: triangles a piece keeps at least (MIN_TRIS)")
    ap.add_argument("--piece-size", type=float, help="pieces: no cut across a side shorter than this, m (MIN_SIZE)")
    ap.add_argument("--piece-depth", type=int, help="pieces: at most 2^depth pieces (MAX_DEPTH)")
    ap.add_argument("--piece-hd-tps", type=int, help="pieces: the HD sub-chunk units' own TRIS_PER_SURFACE (HD_TPS)")
    ap.add_argument("--piece-hd-min", type=int, help="pieces: the HD units' own MIN_TRIS (HD_MIN)")
    ap.add_argument("--piece-hd-size", type=float, help="pieces: the HD units' own MIN_SIZE, m (HD_SIZE)")
    ap.add_argument("--piece-hd-depth", type=int, help="pieces: the HD units' own MAX_DEPTH (HD_DEPTH)")
    ap.add_argument("--pieces-out", type=Path,
                    help="--stage pieces: write the cut units to this directory (not the pack, no marker); "
                         "--stage pieces-pack: pack that directory into build/questcity_pieces.pck")
    ap.add_argument("--pieces-units", type=Path, help="--stage pieces: only the unit ids listed in this file")
    ap.add_argument("--pieces-pck", type=Path, default=BUILD_DIR / "questcity_pieces.pck",
                    help="--stage pieces-pack: the pack written")
    ap.add_argument("--clean", action="store_true", help="remove gamedata/quest and the intermediates first")
    ap.add_argument("--keep", action="store_true", help="keep the intermediates (default: kept for incremental re-runs)")
    ap.add_argument("--drop-intermediates", action="store_true", help="delete _tools/cache/quest_build after the bake")
    ap.add_argument("--allow-failures", action="store_true", help="continue when archetypes / units fail (not for releases)")
    ap.add_argument("--no-interior-floor-fill", action="store_true",
                    help="no render-floor collision where an interior's YBN has no ped floor (FORMATS.md)")
    ap.add_argument("--delta", action="store_true",
                    help="godot/pack stage: write build/questcity_delta.pck (only files changed since the full pack)")
    ap.add_argument("--delta2", action="store_true",
                    help="frame-rate round: write build/questcity_delta2.pck (only files changed since build/questcity_delta.pck), "
                         "mounted over the delta")
    ap.add_argument("--no-normal-maps", action="store_true", help="row 17: no normal pages beside the HD pages")
    ap.add_argument("--no-fades", action="store_true", help="step 1 round 26: no per-vertex distance fades (CUSTOM2)")
    ap.add_argument("--no-bare-audit", action="store_true",
                    help="world-pack round: skip the audit that, before the final bake, re-bakes units whose .res holds "
                         "a surface without a material (check_pack_deps.gd --bare-only)")
    ap.add_argument("--bake-jobs", type=int, default=1,
                    help="step 1 round 26: Godot processes baking the meshes in parallel before the pack (quest_bake --shard)")
    ap.add_argument("--jobs", type=int, default=max(1, min(12, (os.cpu_count() or 2) - 2)))
    a = ap.parse_args()
    cfg = Config(rect=tuple(a.rect) if a.rect else REGIONS[a.region], hour=a.hour, lod_scale=a.lod_scale,
                 tex_max=a.tex_max, allow_failures=a.allow_failures, fades=not a.no_fades)
    set_pack(a.region)
    if a.region == "yankton":
        cfg.yankton = True
        cfg.far_rect = YANKTON_FAR   # prologue02: the far terrain around the town (its own SLOD field)
        x, y, z = YANKTON_LANDMARKS[0]["gta"]
        cfg.spawn = (x, y, z - 1.65)
        # the prologue's cash depot (prologue06_int, PRO_IG_1): floors / collision and rooms
        cfg.interiors = ("v_cashdepot",)
    else:
        cfg.interiors = ISLAND_INTERIORS
    cfg.interior_floor_fill = not a.no_interior_floor_fill
    cfg.normal_maps = not a.no_normal_maps
    global INTERIOR_CFG
    INTERIOR_CFG = cfg
    extras_ms = None
    extras_groups: list = []
    if a.region == "extras":
        # the Online map extras (optional mode, online_extras.py): their ymaps only, a pack of their own
        import build_scene as bs
        import online_extras as oe
        extras_ms = bs.MapState()
        extras_groups = oe.configure(cfg, extras_ms)
        ONLY_YMAP_NAMES.update(oe.ymap_names(extras_groups))
        print(f"online extras: {len(extras_groups)} groups, {len(cfg.only_ymaps)} ymaps, rect {cfg.rect}", flush=True)
    story_layers: list = []
    if a.region == "story":
        # the story-state map layers (story_layers.py, user OK 2026-10-29): their ymaps only, one cell tree each
        import build_scene as bs
        import story_layers as sl
        extras_ms = bs.MapState()
        story_layers = sl.configure(cfg, extras_ms)
        ONLY_YMAP_NAMES.update(m for g in story_layers for m in g.members)
        print(f"story layers: {len(story_layers)} layers, {len(cfg.only_ymaps)} ymaps, rect {cfg.rect}", flush=True)
    t0 = time.time()
    if a.stage in ("all", "data"):
        disk_guard("data")
        import build_scene as bs
        if a.clean:
            shutil.rmtree(QUEST_DIR, ignore_errors=True)
            shutil.rmtree(SRC_DIR, ignore_errors=True)
        QUEST_DIR.mkdir(parents=True, exist_ok=True)
        ms = extras_ms or bs.MapState()
        p = plan(ms, cfg, a.jobs)
        if extras_groups:
            import online_extras as oe
            oe.write_json(extras_groups, QUEST_DIR / "extras.json")
        print(f"units: {len(p['units'])}; scanning, paging textures, merging ...", flush=True)
        # stale outputs of a previous plan
        keep = {f"{u}.qmesh" for u in p["units"]}
        for f in SRC_MESH.glob("*.qmesh") if SRC_MESH.exists() else []:
            if f.name not in keep:
                f.unlink()
        levels = {}
        for c in p["cells"]:
            if c.self_unit:
                levels[c.self_unit] = c.level
            for uid, _m in c.timed:
                levels[uid] = c.level
        results = run_units(p["units"], cfg, a.jobs, levels)
        detail_array(a.jobs)
        interior_index(ms, cfg, shells=shell_subs(p["nodes"], p["subs"]))
        for uid, st in ([] if cfg.only_ymaps else water_units(ms, cfg)):   # (the extras: the island's sea)
            st["pages"] = []
            results["units"][uid] = st
            p["units"][uid] = {"id": uid, "items": [], "shadow": False}
        # pack v11 fix: a unit's grouped materials (embedded in its .res) bind the normal
        # page beside each HD page; when a page gains or loses its normal page the unit
        # must be re-baked though its mesh is unchanged (v11: units baked against
        # normal pages that no longer exist failed to load). Its qmesh is touched.
        old_np: set = set()
        if (QUEST_DIR / "manifest.json").is_file():
            try:
                old_np = set(json.loads((QUEST_DIR / "manifest.json").read_text()).get("normal_pages", {}))
            except (OSError, ValueError):
                old_np = set()
        man = write_manifest(p, results, cfg)
        flipped = old_np ^ set(man.get("normal_pages", {}))
        if flipped:
            n_touch = 0
            for uid, u in man["units"].items():
                if any(pg.startswith("g") and ("n" + pg[1:]) in flipped for pg in u.get("pages", [])):
                    qp = SRC_MESH / f"{uid}.qmesh"
                    if qp.is_file():
                        qp.touch()
                        n_touch += 1
            print(f"normal pages added / removed: {len(flipped)}; {n_touch} units marked for re-bake", flush=True)
        print(f"manifest: {len(man['cells'])} cells, {len(man['subs'])} sub-chunks, {len(man['units'])} units "
              f"({time.time() - t0:.0f}s)", flush=True)
    if a.stage in ("all", "data", "occluders") and a.region not in ("yankton", "extras", "story"):
        # frame-rate round: GTA V's own occluders (boxOccluders / occludeModels) -> occluders.bin (~5 MB, seconds)
        import build_quest_occluders as bqo
        ob, om, _st = bqo.gather(cfg.rect)
        print(f"occluders.bin: {bqo.write_occluders(QUEST_DIR / 'occluders.bin', bqo.build_tiles(ob, om))}", flush=True)
    if a.stage in ("all", "data", "collision"):
        disk_guard("collision")
        collision_stage(a.jobs)
    if story_layers and a.stage in ("all", "data", "collision"):
        # (after the collision stage: its collision-only sub-chunks belong to their layers too)
        import story_layers as sl
        comps = sl.composites(extras_ms)
        sl.export_composite_models(comps, QUEST_DIR / "composites", RES_ROOT)
        ip = QUEST_DIR / "interiors.json"
        doc = sl.write_json(story_layers, json.loads((QUEST_DIR / "manifest.json").read_text()),
                            QUEST_DIR / "story_layers.json", comps,
                            interiors=json.loads(ip.read_text()).get("interiors", []) if ip.is_file() else [])
        print(f"story_layers.json: {len(doc['layers'])} layers, {sum(len(g['units']) for g in doc['layers'])} units, "
              f"{sum(len(g['subs']) for g in doc['layers'])} sub-chunks, {len(doc['composites'])} composites", flush=True)
    if a.stage in ("all", "data", "loading") and a.region not in ("yankton", "extras", "story"):   # the loading screen ships in the island pack
        loading_assets()
    if a.stage in ("all", "data", "lights") and a.region != "yankton":   # pre-baked night lighting (the island's lights)
        lights_stage(json.loads((QUEST_DIR / "manifest.json").read_text()), a.jobs, man_path=QUEST_DIR / "manifest.json")
    pset = PieceSettings(a.piece_tps, a.piece_min, a.piece_size, a.piece_depth,
                         a.piece_hd_tps, a.piece_hd_min, a.piece_hd_size, a.piece_hd_depth)
    if pset.env() and a.stage in ("all", "godot"):
        os.environ.update(pset.env())   # (the whole bake cuts with them: every Godot process inherits them)
    if a.stage == "pieces":   # frame-rate round 2: the pieces pass alone (then --stage pack [--delta...])
        only = set(a.pieces_units.read_text().split()) if a.pieces_units else None
        pieces_pass(json.loads((QUEST_DIR / "manifest.json").read_text()), SRC_MESH, SRC_DIR, a.bake_jobs,
                    settings=pset, out_dir=a.pieces_out, only=only)
    if a.stage == "pieces-pack":   # GPU vertex round: the side output of `--stage pieces --pieces-out` as one pack
        if a.pieces_out is None:
            raise SystemExit("--stage pieces-pack needs --pieces-out <dir>")
        pieces_pack(a.pieces_out, a.pieces_pck)
        return 0
    if a.stage in ("all", "godot", "pack"):
        disk_guard("godot")
        godot_stage(not a.drop_intermediates, pack_only=a.stage == "pack", delta="delta2" if a.delta2 else a.delta, bake_jobs=a.bake_jobs,
                    bare=not a.no_bare_audit)
    man = json.loads((QUEST_DIR / "manifest.json").read_text())
    report(man)
    print("stage wall times (s): " + json.dumps(STAGE_TIMES))
    print(f"done in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
